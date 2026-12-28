<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42db3be5-9299-4386-ab00-b638128e3389
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc lab host portability
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

#requires -version 7

<#
.SYNOPSIS
    Shared host-portability helpers for the AmisAd host scripts, lab module
    and demo servers. Dot-sourced, not invoked.
.DESCRIPTION
    See https://yuruna.link/42010605-00a9.
#>

Set-StrictMode -Version Latest

# --- REGION: Test-AmisAdFrameworkCheckout
function Test-AmisAdFrameworkCheckout {
    <#
    .SYNOPSIS
        Tell if a folder is a Yuruna framework checkout that the host actions can use.
    .DESCRIPTION
        The host actions import the host contract. The functions that get a path
        use the location function of the framework. Thus a checkout must have the
        2 modules.
    .OUTPUTS
        [bool]
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$path)

    # Join-Path with forward slashes operates on all platforms. On Linux and
    # macOS, a path with backslashes is one file name, and the test always
    # fails without an error.
    foreach ($marker in 'framework/runner/modules/Test.HostContract.psm1', 'framework/automation/Yuruna.Common.psm1') {
        if (-not (Test-Path -LiteralPath (Join-Path $path $marker) -PathType Leaf)) { return $false }
    }
    return $true
}

# --- REGION: Resolve-YurunaRoot
function Resolve-YurunaRoot {
    <#
    .SYNOPSIS
        Locate the Yuruna framework checkout, without hard-coding a path.
    .DESCRIPTION
        See https://yuruna.link/42010605-00a8.
    .OUTPUTS
        [string] absolute path; throws when nothing validates.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$explicit)

    # An explicit root, then YURUNA_ROOT, selects the checkout. The search stops
    # at a value that is not a checkout. The location function of the framework
    # does not accept a YURUNA_ROOT that is different from its checkout.
    foreach ($selected in @($explicit, $env:YURUNA_ROOT)) {
        if ([string]::IsNullOrWhiteSpace($selected)) { continue }
        if (Test-AmisAdFrameworkCheckout -Path $selected) { return (Resolve-Path -LiteralPath $selected).Path }
        throw "The folder '$selected' is not a Yuruna framework checkout. Pass -yuruna_root with the checkout, or set YURUNA_ROOT to it."
    }

    # The workspace has 2 locations. A runner clones this project into
    # data/work/project of its checkout, or data.nosync/work/project on macOS.
    # An operator checkout of this project can have the framework checkout
    # yuruna in the same parent folder.
    $project = [IO.Path]::GetDirectoryName($PSScriptRoot)
    $parent = [IO.Path]::GetDirectoryName($project)
    $data_folder = [IO.Path]::GetDirectoryName($parent)
    $candidates = [System.Collections.Generic.List[string]]::new()
    if ([IO.Path]::GetFileName($project) -ceq 'project' -and [IO.Path]::GetFileName($parent) -ceq 'work' -and
        [IO.Path]::GetFileName($data_folder) -cin @('data', 'data.nosync')) {
        $candidates.Add([IO.Path]::GetDirectoryName($data_folder))
    }
    $candidates.Add((Join-Path $parent 'yuruna'))
    $found = @($candidates | Where-Object { $_ -and (Test-AmisAdFrameworkCheckout -Path $_) } |
        ForEach-Object { (Resolve-Path -LiteralPath $_).Path } | Sort-Object -Unique)
    if ($found.Count -gt 1) {
        throw "The workspace has more than one Yuruna framework checkout: $($found -join ', '). Pass -yuruna_root, or set YURUNA_ROOT."
    }
    if ($found.Count -eq 1) { return $found[0] }
    throw ("Could not locate the Yuruna framework checkout. Tried: {0}. " -f ($candidates -join ', ')) +
          "Pass -yuruna_root, or set YURUNA_ROOT."
}

# --- REGION: Resolve-AmisAdLocation
function Resolve-AmisAdLocation {
    <#
    .SYNOPSIS
        Get a location in the data folder of a Yuruna framework checkout.
    .DESCRIPTION
        The function loads framework/automation/Yuruna.Common.psm1 of the
        checkout and uses the location function in that module. Thus a module
        with the same name from a different checkout cannot supply the path.
        The location function stops at a location variable with a different
        value. It gives the path and makes no folder.
    .PARAMETER yuruna_root
        The framework checkout from Resolve-YurunaRoot.
    .PARAMETER Name
        A location of the framework, for example work/runtime or log/cycle.
    .OUTPUTS
        [string] absolute path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [Parameter(Mandatory)][string]$name
    )

    $common = Import-Module -Name (Join-Path $yuruna_root 'framework/automation/Yuruna.Common.psm1') -DisableNameChecking -PassThru -ErrorAction Stop
    return (& $common { param($location_name, $root) Resolve-YurunaProcessLocation -Name $location_name -repo_root $root } $name $yuruna_root)
}

# --- REGION: Initialize-AmisAdHost
function Initialize-AmisAdHost {
    <#
    .SYNOPSIS
        Import the framework's host contract + the driver for THIS host, and
        return the detected host platform.
    .DESCRIPTION
        After this returns, the unqualified New-YurunaVM / Start-YurunaVM / Stop-YurunaVMForce /
        Remove-YurunaVM / Get-VMState / Save-VMDiskSnapshot names resolve to the
        implementation for the running hypervisor -- the drivers deliberately
        shadow Hyper-V's same-named cmdlets, so a caller never needs a
        `Hyper-V\` prefix, which would pin the script to Windows.
    .OUTPUTS
        [string] host platform, e.g. 'host.ubuntu.kvm'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$yuruna_root)

    Import-Module (Join-Path $yuruna_root 'framework/runner/modules/Test.HostContract.psm1') -Global -Force -DisableNameChecking
    $host_platform = Get-HostPlatform
    if (-not $host_platform) { throw "Could not detect a supported host platform." }
    $null = Initialize-YurunaHost -repo_root $yuruna_root -host_platform $host_platform
    return $host_platform
}

# --- REGION: Stop-LabConsole
function Stop-LabConsole {
    <#
    .SYNOPSIS
        Close leftover LAB VM consoles that would steal GUI keystroke focus.
    .DESCRIPTION
        This is a Hyper-V/vmconnect problem specifically: vmconnect grabs
        keyboard focus during a VM's first login and the framework drives that
        login by synthesizing keystrokes. KVM and UTM are driven over VNC
        (vm_start.vnc_port) with no separate console process to fight, so there
        is nothing to close there -- the no-op is the correct behavior, not a
        gap. Only consoles whose window title names a lab VM are touched; an
        operator's console to an unrelated VM is left alone.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$host_platform)

    if ($host_platform -ne 'host.windows.hyper-v') {
        Write-Verbose "Stop-LabConsole: no separate console process on '$host_platform' (VNC-driven); nothing to close."
        return
    }
    if ($PSCmdlet.ShouldProcess('lab vmconnect consoles', 'Stop process')) {
        Get-Process vmconnect -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowTitle -match 'amisad|test-' } |
            Stop-Process -Force -ErrorAction SilentlyContinue
    }
}
