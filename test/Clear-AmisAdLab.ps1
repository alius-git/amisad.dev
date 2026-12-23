<#PSScriptInfo
.VERSION 2026.12.23
.GUID 42daade2-e753-4aa3-a38e-967850d79682
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
.TAGS amisad poc lab cleanup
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
    Tear down the AmisAd POC lab to a known-clean host: remove every amisad-*
    VM (and its storage), then sweep orphaned VM files. Runs on any Yuruna
    host platform (Hyper-V, KVM, UTM).
.DESCRIPTION
    See https://yuruna.link/42010605-00b0.
.PARAMETER YurunaRoot
    Path to the Yuruna checkout that contains operate/. Optional.
    The runner exports YURUNA_ROOT for in-cycle discovery. See
    Resolve-YurunaRoot for the rest of the discovery order.
.EXAMPLE
    pwsh test/Clear-AmisAdLab.ps1
.EXAMPLE
    # Use -YurunaRoot when the framework checkout is not in the workspace
    # of this project.
    pwsh test/Clear-AmisAdLab.ps1 -YurunaRoot /srv/lab/yuruna-checkout
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
param(
    [string]$YurunaRoot
)

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1')

$YurunaRoot = Resolve-YurunaRoot -Explicit $YurunaRoot
$HostPlatform   = Initialize-AmisAdHost -YurunaRoot $YurunaRoot
Write-Information -MessageData "Lab teardown on '$HostPlatform' (framework: $YurunaRoot)." -InformationAction Continue

# --- REGION: Validate host requirements
# Fail fast on a host that cannot drive its own hypervisor (Administrator on
# Hyper-V, virsh + /dev/kvm on KVM, utmctl + UTM.app on macOS). Without this
# gate the sweep dies inside the hypervisor with its own raw
# message, which names the computer but not the fix.
if (-not (Test-HostRequirement -HostPlatform $HostPlatform)) { exit 1 }

# Every lab VM is named amisad-<role> (amisad-build, amisad-core,
# amisad-edge-a/b, and the amisad-core-k8s intermediate), so one prefix
# selects the whole topology -- including a remnant from a renamed or
# half-created VM that no hard-coded name list would know about.
$LabVMPrefix = 'amisad-'

# --- REGION: Refuse concurrent runner
# See https://yuruna.link/42010605-00af
if (-not $env:YURUNA_CYCLE_CONTEXT) {
    $runnerPidFile = Join-Path (Resolve-AmisAdLocation -YurunaRoot $YurunaRoot -Name 'work/runtime') 'runner.pid'
    if (Test-Path -LiteralPath $runnerPidFile) {
        $runnerPid = 0
        try { $runnerPid = [int]((Get-Content -LiteralPath $runnerPidFile -Raw).Trim()) } catch { $runnerPid = 0 }
        if ($runnerPid -gt 0 -and (Get-Process -Id $runnerPid -ErrorAction SilentlyContinue)) {
            throw "A Yuruna test runner (PID $runnerPid) is active; stop it before clearing the lab."
        }
    }
}

Stop-LabConsole -HostPlatform $HostPlatform

# --- REGION: Clean start
# Remove-TestVM.ps1 already force-stops and removes each matching VM
# through the host contract and finishes with the orphaned-file sweep, so
# this is the whole teardown. Its non-zero exit means a VM survived; that
# is propagated rather than swallowed, because the next stage would then be
# building on top of a stale VM whose disk no longer matches its definition.
$sweepScript = Join-Path $YurunaRoot 'operate/Remove-TestVM.ps1'
if (-not (Test-Path -LiteralPath $sweepScript)) {
    throw "Remove-TestVM.ps1 not found at '$sweepScript' (set -YurunaRoot)."
}

$exitCode = 0
if ($PSCmdlet.ShouldProcess("VMs named $LabVMPrefix*", 'Stop, remove, and sweep files')) {
    # Child process isolates the framework script's own `exit`; elevation is
    # inherited from this (already elevated) session.
    pwsh -NoProfile -File $sweepScript -Prefix $LabVMPrefix
    $exitCode = $LASTEXITCODE
}

exit $exitCode
