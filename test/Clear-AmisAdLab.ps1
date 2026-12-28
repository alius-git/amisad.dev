<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42daade2-e753-4aa3-a38e-967850d79682
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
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
.PARAMETER yuruna_root
    Path to the Yuruna checkout that contains operate/. Optional.
    The runner exports YURUNA_ROOT for in-cycle discovery. See
    Resolve-YurunaRoot for the rest of the discovery order.
.EXAMPLE
    pwsh test/Clear-AmisAdLab.ps1
.EXAMPLE
    # Use -yuruna_root when the framework checkout is not in the workspace
    # of this project.
    pwsh test/Clear-AmisAdLab.ps1 -yuruna_root /srv/lab/yuruna-checkout
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
param(
    [string]$yuruna_root
)

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1')

$yuruna_root = Resolve-YurunaRoot -Explicit $yuruna_root
$host_platform   = Initialize-AmisAdHost -yuruna_root $yuruna_root
Write-Information -MessageData "Lab teardown on '$host_platform' (framework: $yuruna_root)." -InformationAction Continue

# --- REGION: Validate host requirements
# If this host cannot control its hypervisor, stop here. Test-HostRequirement
# gives the missing item and the correction. Without this check, the first VM
# operation stops with a hypervisor message that does not give the correction.
if (-not (Test-HostRequirement -host_platform $host_platform)) { exit 1 }

# Every lab VM is named amisad-<role> (amisad-build, amisad-core,
# amisad-edge-a/b, and the amisad-core-k8s intermediate), so one prefix
# selects the whole topology -- including a remnant from a renamed or
# half-created VM that no hard-coded name list would know about.
$lab_vm_prefix = 'amisad-'

# --- REGION: Refuse concurrent runner
# See https://yuruna.link/42010605-00af
if (-not $env:YURUNA_CYCLE_CONTEXT) {
    $runner_pid_file = Join-Path (Resolve-AmisAdLocation -yuruna_root $yuruna_root -Name 'work/runtime') 'runner.pid'
    if (Test-Path -LiteralPath $runner_pid_file) {
        $runner_pid = 0
        try { $runner_pid = [int]((Get-Content -LiteralPath $runner_pid_file -Raw).Trim()) } catch { $runner_pid = 0 }
        if ($runner_pid -gt 0 -and (Get-Process -Id $runner_pid -ErrorAction SilentlyContinue)) {
            throw "A Yuruna test runner (PID $runner_pid) is active; stop it before clearing the lab."
        }
    }
}

Stop-LabConsole -host_platform $host_platform

# --- REGION: Clean start
# Remove-TestVM.ps1 already force-stops and removes each matching VM
# through the host contract and finishes with the orphaned-file sweep, so
# this is the whole teardown. Its non-zero exit means a VM survived; that
# is propagated rather than swallowed, because the next stage would then be
# building on top of a stale VM whose disk no longer matches its definition.
$sweep_script = Join-Path $yuruna_root 'operate/Remove-TestVM.ps1'
if (-not (Test-Path -LiteralPath $sweep_script)) {
    throw "Remove-TestVM.ps1 not found at '$sweep_script' (set -yuruna_root)."
}

$exit_code = 0
if ($PSCmdlet.ShouldProcess("VMs named $lab_vm_prefix*", 'Stop, remove, and sweep files')) {
    # Child process isolates the framework script's own `exit`; elevation is
    # inherited from this (already elevated) session.
    pwsh -NoProfile -File $sweep_script -Prefix $lab_vm_prefix
    $exit_code = $LASTEXITCODE
}

exit $exit_code
