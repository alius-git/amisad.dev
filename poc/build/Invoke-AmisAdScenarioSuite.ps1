<#PSScriptInfo
.VERSION 2026.12.23
.GUID 422575f2-b59c-4bf6-92c5-a76bc5b529bb
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
.TAGS amisad poc lab test automation
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
#>

#requires -version 7

<#
.SYNOPSIS
    AmisAd POC test automation driver: builds the design topology and runs every
    scenario against a shared amisad-core (stages [0]-[5]; see poc/test.md).
    Runs on any Yuruna host platform (Hyper-V, KVM, UTM).
.DESCRIPTION
    See https://yuruna.link/42010605-00b7.
.PARAMETER YurunaRoot
    Yuruna framework checkout that holds operate/Debug-TestSequence.ps1. Optional
    -- see Resolve-YurunaRoot for the discovery order.
.PARAMETER LogDir
    Per-stage Debug-TestSequence logs. Default: the amisad-tests folder in
    work/tmp of the Yuruna data folder.
.PARAMETER SkipPreCycleConfigCheck
    Forwarded to each stage (skip the pre-cycle Test-RunnerConfig.ps1 gate).
.EXAMPLE
    pwsh poc/build/Invoke-AmisAdScenarioSuite.ps1
#>

[CmdletBinding()]
param(
    [string]$YurunaRoot,
    [string]$LogDir = '',
    [switch]$SkipPreCycleConfigCheck
)
$ErrorActionPreference = 'Continue'
# Progress goes to the information stream (displayed via InformationPreference),
# never the success stream -- Invoke-AmisAdStage returns an exit code the caller checks.
$InformationPreference = 'Continue'

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $ProjectRoot 'test/Import-AmisAdHostHelper.ps1')
# Resolve-StashService lives in a module, not here: test/Initialize-AmisAdLab.ps1 runs
# the same preflight, and the address a pass uploads its binaries to must not
# depend on which entry point started it.
Import-Module (Join-Path $ProjectRoot 'test/AmisAd.StashService.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $ProjectRoot 'test/AmisAd.Lab.psm1') -Force -DisableNameChecking

$YurunaRoot = Resolve-YurunaRoot -Explicit $YurunaRoot
$HostPlatform   = Initialize-AmisAdHost -YurunaRoot $YurunaRoot
Write-Information "Test driver on '$HostPlatform' (framework: $YurunaRoot)."

# --- REGION: Validate host requirements
# If this host cannot control its hypervisor, stop here. Test-HostRequirement
# gives the missing item and the correction. Without this check, the first VM
# operation stops with a hypervisor message that does not give the correction.
if (-not (Test-HostRequirement -HostPlatform $HostPlatform)) { exit 1 }

$sequenceScript = Join-Path $YurunaRoot 'operate/Debug-TestSequence.ps1'
if (-not (Test-Path -LiteralPath $sequenceScript)) { Write-Error "Debug-TestSequence.ps1 not found at $sequenceScript"; exit 1 }
if (-not $LogDir) { $LogDir = Join-Path (Resolve-AmisAdLocation -YurunaRoot $YurunaRoot -Name 'work/tmp') 'amisad-tests' }
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stageContext = @{ HostPlatform = $HostPlatform; SequenceScript = $sequenceScript; LogDir = $LogDir }

# This list and test/amisad.end-to-end.yml must have the same scenarios.
$Scenarios = @(
    'workload.guest.ubuntu.server.24.amisad-core.s001.fulfillment'
    'workload.guest.ubuntu.server.24.amisad-core.s002.fitting'
    'workload.guest.ubuntu.server.24.amisad-core.s003.silence'
    'workload.guest.ubuntu.server.24.amisad-core.s004.failover'
    'workload.guest.ubuntu.server.24.amisad-core.s005.attribution'
    'workload.guest.ubuntu.server.24.amisad-core.s006.mandate'
    'workload.guest.ubuntu.server.24.amisad-core.s007.inventory'
    'workload.guest.ubuntu.server.24.amisad-core.s008.mediation'
    'workload.guest.ubuntu.server.24.amisad-core.s009.suppression'
    'workload.guest.ubuntu.server.24.amisad-core.s010.certification'
)

# If YURUNA_VIRTUAL_DISPLAY is true, attach a virtual display before the guest
# installations. Only the Hyper-V provider has this function. On KVM and UTM,
# the call has no effect.
Import-Module (Join-Path $YurunaRoot 'framework/runner/modules/Test.HostCondition.psm1') -Force -DisableNameChecking -ErrorAction SilentlyContinue
if (Get-Command Initialize-HostDisplay -ErrorAction SilentlyContinue) {
    Initialize-HostDisplay -HostPlatform $HostPlatform
}

# --- REGION: Refuse concurrent runner
# Refuse to sweep VMs out from under an active Yuruna test runner.
$runnerPidFile = Join-Path (Resolve-AmisAdLocation -YurunaRoot $YurunaRoot -Name 'work/runtime') 'runner.pid'
if (Test-Path -LiteralPath $runnerPidFile) {
    $runnerPid = 0
    try { $runnerPid = [int]((Get-Content -LiteralPath $runnerPidFile -Raw).Trim()) } catch { $runnerPid = 0 }
    if ($runnerPid -gt 0 -and (Get-Process -Id $runnerPid -ErrorAction SilentlyContinue)) {
        Write-Error "A Yuruna test runner (PID $runnerPid) is active; stop it before running the test driver."
        exit 1
    }
}

# --- REGION: Clean start
# See https://yuruna.link/42010605-00b6
Stop-LabConsole -HostPlatform $HostPlatform
$sweepScript = Join-Path $YurunaRoot 'operate/Remove-TestVM.ps1'
if (-not (Test-Path -LiteralPath $sweepScript)) {
    Write-Error "Remove-TestVM.ps1 not found at '$sweepScript' (set -YurunaRoot)."
    exit 1
}
# Child process isolates the framework script's own `exit`.
$sweepExit = Invoke-AmisAdCleanup -SweepScript $sweepScript -Prefix @('amisad-', 'amisad.', 'test-') -LogDir $LogDir
if ($sweepExit -ne 0) {
    Write-Error "Clean-start sweep failed (exit $sweepExit); a lab VM survived - stopping before provisioning on top of it."
    exit 1
}
Stop-LabConsole -HostPlatform $HostPlatform

$storage = Get-AmisAdStorageAdmission -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -LogDir $LogDir -Stage 'BeforeProvisioning' -IncludeDiskGrowth
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# --- REGION: Resolve stash service
# The build guest sends its binaries to the stash service, and amisad-core
# downloads them. The project has no default address for this service. If no
# service is available, stop here. Without this check, the build guest stops
# for the same cause after approximately one hour.
$stash = Resolve-StashService -YurunaRoot $YurunaRoot
foreach ($line in $stash.Lines) { Write-Information $line }
if (-not $stash.Address) {
    Write-AmisAdStashFailure -YurunaRoot $YurunaRoot -Result $stash -HostPlatform $HostPlatform
    Write-Error ("No stash service gave a correct response to /healthz. The build cannot upload its binaries, and amisad-core cannot download them. The provisioning stages did not start. " +
        "Start one on this host (Start-StashVM.ps1), join a pool that runs one, or pin an address with `$env:YURUNA_STASH_SERVICE_HOST.")
    exit 1
}

# --- REGION: Build binaries
if ((Invoke-AmisAdStage @stageContext -Name 'amisad-build' -Sequence 'workload.guest.ubuntu.server.24.amisad-build.compile' -SkipPreCycleConfigCheck:$SkipPreCycleConfigCheck) -ne 0) {
    Write-Error "Build stage failed; no binaries in the stash - stopping."
    exit 1
}
try { $null = Stop-YurunaVMForce -VMName 'amisad-build' } catch { Write-Verbose "Stop-YurunaVMForce amisad-build: $($_.Exception.Message)" }
Remove-InstallMedia -Name 'amisad-build' -SnapshotName 'amisad-build' -Confirm:$false -HostPlatform $HostPlatform
Write-Information "amisad-build stopped (kept on disk)."

# --- REGION: Provision edges
foreach ($edge in 'amisad-edge-a', 'amisad-edge-b') {
    if ((Invoke-AmisAdStage @stageContext -Name $edge -Sequence "workload.guest.ubuntu.server.24.$edge.baseline" -SkipPreCycleConfigCheck:$SkipPreCycleConfigCheck) -ne 0) {
        Write-Error "$edge provisioning failed - stopping."
        exit 1
    }
    Set-EdgeVMRam -Name $edge -Confirm:$false -HostPlatform $HostPlatform
    Remove-InstallMedia -Name $edge -SnapshotName $edge -Confirm:$false -HostPlatform $HostPlatform
}

# --- REGION: Deploy core
if ((Invoke-AmisAdStage @stageContext -Name 'amisad-core' -Sequence 'workload.guest.ubuntu.server.24.amisad-core.deploy' -SkipPreCycleConfigCheck:$SkipPreCycleConfigCheck) -ne 0) {
    Write-Error "amisad-core deploy failed - stopping."
    exit 1
}
Remove-InstallMedia -Name 'amisad-core' -SnapshotName 'amisad-core' -Confirm:$false -HostPlatform $HostPlatform

$storage = Get-AmisAdStorageAdmission -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -LogDir $LogDir -Stage 'BeforeStart'
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# --- REGION: Start edges and wait for addresses
# At startup, each edge sends its address to the host service, which writes a
# file in log/cycle/handoff. The scenarios use this file to find the edge. Do
# not use a file from before this start.
# Start the 2 edges together. If one start waits for the other, this stage is
# longer. Only s004.failover uses amisad-edge-b.
Write-Information "Starting amisad-edge-a + amisad-edge-b."
$logRoot = Resolve-AmisAdLocation -YurunaRoot $YurunaRoot -Name 'log/cycle'
$edges = 'amisad-edge-a', 'amisad-edge-b'
$edgeStartup = Start-AmisAdEdge -Name $edges -LogRoot $logRoot -Confirm:$false
foreach ($line in $edgeStartup.Lines) { Write-Information $line }
if (-not $edgeStartup.Ok) {
    # The failure record gives the cause to the cycle. The control snapshot
    # records the state of the hypervisor before that state changes.
    $edgeFailure = Get-AmisAdEdgeFailure -EdgeStartup $edgeStartup
    $null = Write-AmisAdLabFailure -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -Stage 'Start-AmisAdEdge' `
        -FailureClass $edgeFailure.FailureClass -ErrorMessage $edgeFailure.ErrorMessage -DependencyFailures $edgeFailure.DependencyFailures
    $evidence = Save-AmisAdEdgeAddressEvidence -EdgeVM $edges -AdditionalVM 'amisad-core' -LogDir $LogDir
    foreach ($line in $evidence.Lines) { Write-Information $line }
    $snapshot = Save-AmisAdControlSnapshot -EdgeStartup $edgeStartup -LogDir $LogDir
    if ($snapshot -and $snapshot.Written) { Write-Information "Hypervisor control snapshot: $($snapshot.Path)" }
    Write-Error "$($edgeFailure.ErrorMessage). The scenarios did not start. The script did not remove the VMs. Examine them to find the cause."
    exit 1
}

# --- REGION: Authorize demo public key
# See https://yuruna.link/42010605-00b5
$edgeAddress = $edgeStartup.Address
$keyHandoff = Sync-AmisAdDemoKey -YurunaRoot $YurunaRoot -CoreVM 'amisad-core' -EdgeVM $edges -EdgeAddress $edgeAddress -Confirm:$false
foreach ($line in $keyHandoff.Lines) { Write-Information $line }
if (-not $keyHandoff.Ok) {
    $evidence = Save-AmisAdEdgeAddressEvidence -EdgeVM $edges -AdditionalVM 'amisad-core' -EdgeAddress $edgeAddress -ReportedAt $edgeStartup.ReportedAt -LogDir $LogDir
    foreach ($line in $evidence.Lines) { Write-Information $line }
    $null = Write-AmisAdLabFailure -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -Stage $keyHandoff.Stage -FailureClass $keyHandoff.FailureClass `
        -ErrorMessage $keyHandoff.Reason -VMName $keyHandoff.VMName -StartupFailure $keyHandoff.StartupFailure `
        -Address $keyHandoff.Address -ProbeFailure $keyHandoff.ProbeFailure
    Write-Error "$($keyHandoff.Stage): $($keyHandoff.Reason). The scenarios did not start. The script did not remove the VMs. Examine them to find the cause."
    exit 1
}

# --- REGION: Run scenarios
foreach ($s in $Scenarios) {
    $name = ($s -split '\.')[-2..-1] -join '.'
    if ((Invoke-AmisAdStage @stageContext -Name $name -Sequence $s -SkipPreCycleConfigCheck:$SkipPreCycleConfigCheck) -ne 0) {
        Write-Error "Scenario $s FAILED - stopping the run; VMs are left as-is for debugging."
        exit 1
    }
}

Write-Information "ALL SCENARIOS PASSED. Demo environment live: amisad-core + amisad-edge-a + amisad-edge-b."
Write-Information "--- final VM inventory ---"
foreach ($vm in @('amisad-core', 'amisad-edge-a', 'amisad-edge-b', 'amisad-build')) {
    Write-Information ("  {0,-16} {1}" -f $vm, (Get-VMState -VMName $vm))
}
exit 0
