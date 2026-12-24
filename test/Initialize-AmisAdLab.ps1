<#PSScriptInfo
.VERSION 2026.12.23
.GUID 42fa58fd-5d9d-4319-8816-8b5fe971bdbe
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
.TAGS amisad poc lab build warmup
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
    Build + start the AmisAd POC topology on a clean host (the "warm-up" half of
    the end-to-end pass; Clear-AmisAdLab.ps1 is the teardown half that runs first).
    Runs on any Yuruna host platform (Hyper-V, KVM, UTM).
.DESCRIPTION
    See https://yuruna.link/42010605-00b3.
.PARAMETER YurunaRoot
    Yuruna framework checkout that holds operate/Debug-TestSequence.ps1. Optional --
    see Resolve-YurunaRoot for the discovery order.
.PARAMETER LogDir
    Per-stage Debug-TestSequence logs. In a cycle, the default is a folder of
    that cycle. Thus the logs stay with the other artifacts of the cycle. Outside
    a cycle, the default is the amisad-tests folder in work/tmp of the Yuruna
    data folder.
.PARAMETER SkipPreCycleConfigCheck
    Forwarded to each guest build (skip the pre-cycle Test-RunnerConfig.ps1 gate).
.PARAMETER StashServiceHost
    Pins the stash service instead of discovering it. Empty (the default) runs
    the discovery order in Resolve-StashService; when neither a pin nor
    discovery produces an address that answers /healthz, the pass stops.
.EXAMPLE
    pwsh test/Initialize-AmisAdLab.ps1
#>

[CmdletBinding()]
param(
    [string]$YurunaRoot,
    [string]$LogDir = '',
    [switch]$SkipPreCycleConfigCheck,
    [string]$StashServiceHost = ''
)

$ErrorActionPreference = 'Continue'
# Progress goes to the information stream (displayed via InformationPreference),
# never the success stream -- Invoke-AmisAdStage returns an exit code the caller checks.
$InformationPreference = 'Continue'

. (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1')
# Resolve-StashService lives in a module, not here: poc/build/Invoke-AmisAdScenarioSuite.ps1 runs
# the same preflight, and the address a pass uploads its binaries to must not
# depend on which entry point started it.
Import-Module (Join-Path $PSScriptRoot 'AmisAd.StashService.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'AmisAd.Lab.psm1') -Force -DisableNameChecking

$YurunaRoot = Resolve-YurunaRoot -Explicit $YurunaRoot
$HostPlatform   = Initialize-AmisAdHost -YurunaRoot $YurunaRoot
Write-Information "Warm-up on '$HostPlatform' (framework: $YurunaRoot)."

# --- REGION: Validate host requirements
# If this host cannot control its hypervisor, stop here. Test-HostRequirement
# gives the missing item and the correction. Without this check, the first VM
# operation stops with a hypervisor message that does not give the correction.
if (-not (Test-HostRequirement -HostPlatform $HostPlatform)) { exit 1 }

$sequenceScript = Join-Path $YurunaRoot 'operate/Debug-TestSequence.ps1'
if (-not (Test-Path -LiteralPath $sequenceScript)) { Write-Error "Debug-TestSequence.ps1 not found at $sequenceScript"; exit 1 }

# --- REGION: Resolve-StageLogDirectory
function Resolve-StageLogDirectory {
    <# See https://yuruna.link/42010605-00b2. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Explicit, [Parameter(Mandatory)][string]$YurunaRoot)
    if (-not [string]::IsNullOrWhiteSpace($Explicit)) { return $Explicit }
    if (-not [string]::IsNullOrWhiteSpace($env:YURUNA_CYCLE_CONTEXT)) {
        try {
            $root = ($env:YURUNA_CYCLE_CONTEXT | ConvertFrom-Json -AsHashtable).rootCycleFolder
            # A cycle folder recorded but no longer on disk means the cycle is
            # over; writing it back would recreate a folder nothing collects.
            if (-not [string]::IsNullOrWhiteSpace($root) -and (Test-Path -LiteralPath $root -PathType Container)) {
                return (Join-Path $root 'Initialize-AmisAdLab.stage-logs')
            }
        } catch {
            Write-Verbose "Resolve-StageLogDirectory: unreadable cycle context, falling back to work/tmp: $($_.Exception.Message)"
        }
    }
    return (Join-Path (Resolve-AmisAdLocation -YurunaRoot $YurunaRoot -Name 'work/tmp') 'amisad-tests')
}

$LogDir = Resolve-StageLogDirectory -Explicit $LogDir -YurunaRoot $YurunaRoot
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stageContext = @{ HostPlatform = $HostPlatform; SequenceScript = $sequenceScript; LogDir = $LogDir; NoProjectClone = $true }
Write-Information "Per-stage logs: $LogDir"

$storage = Get-AmisAdStorageAdmission -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -LogDir $LogDir -Stage 'BeforeProvisioning' -IncludeDiskGrowth
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# If YURUNA_VIRTUAL_DISPLAY is true, attach a virtual display before the guest
# installations. Only the Hyper-V provider has this function. On KVM and UTM,
# the call has no effect.
Import-Module (Join-Path $YurunaRoot 'framework/runner/modules/Test.HostCondition.psm1') -Force -DisableNameChecking -ErrorAction SilentlyContinue
if (Get-Command Initialize-HostDisplay -ErrorAction SilentlyContinue) {
    Initialize-HostDisplay -HostPlatform $HostPlatform
}

# --- REGION: Resolve stash service
# The build guest sends its binaries to the stash service, and amisad-core
# downloads them. The project has no default address for this service. If no
# service is available, stop here. Without this check, the build guest stops
# for the same cause after approximately one hour.
$stash = Resolve-StashService -YurunaRoot $YurunaRoot -StashServiceHost $StashServiceHost
foreach ($line in $stash.Lines) { Write-Information $line }
if (-not $stash.Address) {
    Write-AmisAdStashFailure -YurunaRoot $YurunaRoot -Result $stash -HostPlatform $HostPlatform
    Write-Error ("No stash service gave a correct response to /healthz. The build cannot upload its binaries, and amisad-core cannot download them. The provisioning stages did not start. " +
        "Start one on this host (Start-StashVM.ps1), join a pool that runs one, or pin an address with -StashServiceHost / `$env:YURUNA_STASH_SERVICE_HOST.")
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

Write-Information "--- VM inventory ---"
foreach ($vm in @('amisad-core', 'amisad-edge-a', 'amisad-edge-b', 'amisad-build')) {
    Write-Information ("  {0,-16} {1}" -f $vm, (Get-VMState -VMName $vm))
}

# --- REGION: Authorize demo public key
# See https://yuruna.link/42010605-00b1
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

Write-Information "Warm-up complete. Live: amisad-core + $($edges -join ' + ')."
exit 0
