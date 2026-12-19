<#PSScriptInfo
.VERSION 2026.12.20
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
    Per-stage Debug-TestSequence logs. Defaults to a folder inside the running
    cycle so the logs travel with the cycle's other artifacts, and to
    <temp>/amisad-tests when this runs outside a cycle.
.PARAMETER SkipPreCycleConfigCheck
    Forwarded to each guest build (skip the pre-cycle Test-RunnerConfig.ps1 gate).
.PARAMETER StashServiceHost
    Pins the stash service instead of discovering it. Empty (the default) runs
    the discovery order in Resolve-StashService; when neither a pin nor
    discovery produces an address that answers /healthz, the pass stops.
.EXAMPLE
    pwsh test/Initialize-AmisAdLab.ps1
#>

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
# Fail fast on a host that cannot drive its own hypervisor (Administrator on
# Hyper-V, virsh + /dev/kvm on KVM, utmctl + UTM.app on macOS). Without this
# gate the first provisioning stage burns its startup time before dying inside
# the hypervisor with a raw message that names the computer but not the fix.
if (-not (Test-HostRequirement -HostPlatform $HostPlatform)) { exit 1 }

$sequenceScript = Join-Path $YurunaRoot 'operate/Debug-TestSequence.ps1'
if (-not (Test-Path -LiteralPath $sequenceScript)) { Write-Error "Debug-TestSequence.ps1 not found at $sequenceScript"; exit 1 }

# --- REGION: Resolve-StageLogDirectory
function Resolve-StageLogDirectory {
    <# See https://yuruna.link/42010605-00b2. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Explicit)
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
            Write-Verbose "Resolve-StageLogDirectory: unreadable cycle context, falling back to temp: $($_.Exception.Message)"
        }
    }
    return (Join-Path ([IO.Path]::GetTempPath()) 'amisad-tests')
}

$LogDir = Resolve-StageLogDirectory -Explicit $LogDir
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stageContext = @{ HostPlatform = $HostPlatform; SequenceScript = $sequenceScript; LogDir = $LogDir; NoProjectClone = $true }
Write-Information "Per-stage logs: $LogDir"

$storage = Get-AmisAdStorageAdmission -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -LogDir $LogDir -Stage 'BeforeProvisioning' -IncludeDiskGrowth
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# Opt-in virtual display for headless keystroke/OCR reliability on the cold
# provisioning chains (no-op unless YURUNA_VIRTUAL_DISPLAY is truthy). The host
# platform is the DETECTED one -- hard-coding Hyper-V would leave KVM/UTM (headless
# servers, the likeliest to need it) without the virtual display.
Import-Module (Join-Path $YurunaRoot 'framework/runner/modules/Test.HostCondition.psm1') -Force -DisableNameChecking -ErrorAction SilentlyContinue
if (Get-Command Initialize-HostDisplay -ErrorAction SilentlyContinue) {
    Initialize-HostDisplay -HostPlatform $HostPlatform
}

# --- REGION: Remove legacy demo key
# The core->edge keypair is generated INSIDE the cluster VM and its private half never
# leaves it (Authorize demo public key moves only the public half). A host that ran an older
# version of this lab holds a pair under test/status/handoff, which the host
# service serves to the whole LAN; it is deleted and said so.
foreach ($line in (Remove-LegacyDemoKey -YurunaRoot $YurunaRoot -Confirm:$false)) { Write-Warning $line }

# --- REGION: Resolve stash service
# A stash is a requirement of this pass, not an optimization, and the project
# states no address of its own to fall back to -- so "none found" stops here,
# where it costs seconds, rather than an hour later inside a guest chain.
$stash = Resolve-StashService -YurunaRoot $YurunaRoot -StashServiceHost $StashServiceHost
foreach ($line in $stash.Lines) { Write-Information $line }
if (-not $stash.Address) {
    Write-AmisAdStashFailure -YurunaRoot $YurunaRoot -Result $stash -HostPlatform $HostPlatform
    Write-Error ("No stash service answered /healthz; the build has nowhere to upload binaries and the cluster VM has nowhere to fetch them - stopping before the provisioning stages. " +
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
# The scenarios resolve amisad-edge-a/-b from these boot-time reports; a stale
# file from a prior run must not count, so delete first and anchor freshness to
# THIS start. Only s004.failover needs region-B live; the rest ignore it.
Write-Information "Starting amisad-edge-a + amisad-edge-b."
$logRoot = if ($env:YURUNA_LOG_DIR) { $env:YURUNA_LOG_DIR } else { Join-Path $YurunaRoot 'data/log' }
$edges = 'amisad-edge-a', 'amisad-edge-b'
$edgeStartup = Start-AmisAdEdge -Name $edges -LogRoot $logRoot -Confirm:$false
foreach ($line in $edgeStartup.Lines) { Write-Information $line }
if (-not $edgeStartup.Ok) {
    # The classified record is what the cycle keeps: the orchestrator reads
    # its class and description back, where this script's exit code alone
    # would leave the failure as "exited 1". The control snapshot keeps what
    # the hypervisor looked like while it still looks that way.
    $edgeFailure = Get-AmisAdEdgeFailure -EdgeStartup $edgeStartup
    $null = Write-AmisAdLabFailure -YurunaRoot $YurunaRoot -HostPlatform $HostPlatform -Stage 'Start-AmisAdEdge' `
        -FailureClass $edgeFailure.FailureClass -ErrorMessage $edgeFailure.ErrorMessage -DependencyFailures $edgeFailure.DependencyFailures
    $evidence = Save-AmisAdEdgeAddressEvidence -EdgeVM $edges -AdditionalVM 'amisad-core' -LogDir $LogDir
    foreach ($line in $evidence.Lines) { Write-Information $line }
    $snapshot = Save-AmisAdControlSnapshot -EdgeStartup $edgeStartup -LogDir $LogDir
    if ($snapshot -and $snapshot.Written) { Write-Information "Hypervisor control snapshot: $($snapshot.Path)" }
    Write-Error "$($edgeFailure.ErrorMessage). Stopping before the scenarios; VMs are left as-is for debugging."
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
    Write-Error "$($keyHandoff.Stage): $($keyHandoff.Reason). Stopping lab initialization before the scenarios."
    exit 1
}

Write-Information "Warm-up complete. Live: amisad-core + $($edges -join ' + ')."
exit 0
