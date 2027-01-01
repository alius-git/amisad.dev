<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42fa58fd-5d9d-4319-8816-8b5fe971bdbe
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026-2027 by Alisson Sol et al.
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
    the end-to-end pass). Clear-AmisAdLab.ps1 is the teardown half, which runs
    first. Runs on all host platforms (Hyper-V, KVM, UTM).
.DESCRIPTION
    See https://yuruna.link/42010605-00b3.
.PARAMETER yuruna_root
    Yuruna framework checkout that holds operate/Debug-TestSequence.ps1. Optional --
    see Resolve-YurunaRoot for the discovery order.
.PARAMETER log_dir
    Per-stage Debug-TestSequence logs. In a cycle, the default is a folder of
    that cycle. Thus the logs stay with the other artifacts of the cycle. Outside
    a cycle, the default is the amisad-tests folder in work/tmp of the Yuruna
    data folder.
.PARAMETER skip_pre_cycle_config_check
    Forwarded to each guest build (skip the pre-cycle Test-RunnerConfig.ps1 gate).
.PARAMETER stash_service_host
    Pins the stash service without discovery. Empty (the default) runs the
    discovery sequence in Resolve-StashService. If the pin and the discovery
    give no address that answers /healthz, the pass stops.
.EXAMPLE
    pwsh test/Initialize-AmisAdLab.ps1
#>

[CmdletBinding()]
param(
    [string]$yuruna_root,
    [string]$log_dir = '',
    [switch]$skip_pre_cycle_config_check,
    [string]$stash_service_host = ''
)

$ErrorActionPreference = 'Continue'
# Progress goes to the information stream (displayed through InformationPreference), not
# the success stream -- Invoke-AmisAdStage returns an exit code for the caller.
$InformationPreference = 'Continue'

. (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1')
# Resolve-StashService is in a module, because poc/build/Invoke-AmisAdScenarioSuite.ps1 runs the
# same preflight. The upload address for the binaries of a pass must not depend on the entry
# point that started it.
Import-Module (Join-Path $PSScriptRoot 'AmisAd.StashService.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'AmisAd.Lab.psm1') -Force -DisableNameChecking

$yuruna_root = Resolve-YurunaRoot -Explicit $yuruna_root
$host_platform   = Initialize-AmisAdHost -yuruna_root $yuruna_root
Write-Information "Warm-up on '$host_platform' (framework: $yuruna_root)."

# --- REGION: Validate host requirements
# If this host cannot control its hypervisor, stop here. Test-HostRequirement
# gives the missing item and the correction. Without this check, the first VM
# operation stops with a hypervisor message that does not give the correction.
if (-not (Test-HostRequirement -host_platform $host_platform)) { exit 1 }

$sequence_script = Join-Path $yuruna_root 'operate/Debug-TestSequence.ps1'
if (-not (Test-Path -LiteralPath $sequence_script)) { Write-Error "Debug-TestSequence.ps1 not found at $sequence_script"; exit 1 }

# --- REGION: Resolve-StageLogDirectory
function Resolve-StageLogDirectory {
    <# See https://yuruna.link/42010605-00b2. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$explicit, [Parameter(Mandatory)][string]$yuruna_root)
    if (-not [string]::IsNullOrWhiteSpace($explicit)) { return $explicit }
    if (-not [string]::IsNullOrWhiteSpace($env:YURUNA_CYCLE_CONTEXT)) {
        try {
            $root = ($env:YURUNA_CYCLE_CONTEXT | ConvertFrom-Json -AsHashtable).root_cycle_folder
            # If the recorded cycle folder is not on disk, the cycle is
            # complete. A write makes the folder again, and no process
            # collects it.
            if (-not [string]::IsNullOrWhiteSpace($root) -and (Test-Path -LiteralPath $root -PathType Container)) {
                return (Join-Path $root 'Initialize-AmisAdLab.stage-logs')
            }
        } catch {
            Write-Verbose "Resolve-StageLogDirectory: unreadable cycle context, falling back to work/tmp: $($_.Exception.Message)"
        }
    }
    return (Join-Path (Resolve-AmisAdLocation -yuruna_root $yuruna_root -Name 'work/tmp') 'amisad-tests')
}

$log_dir = Resolve-StageLogDirectory -Explicit $log_dir -yuruna_root $yuruna_root
New-Item -ItemType Directory -Force -Path $log_dir | Out-Null
$stage_context = @{ host_platform = $host_platform; sequence_script = $sequence_script; log_dir = $log_dir; no_project_clone = $true }
Write-Information "Per-stage logs: $log_dir"

$storage = Get-AmisAdStorageAdmission -yuruna_root $yuruna_root -host_platform $host_platform -log_dir $log_dir -Stage 'BeforeProvisioning' -include_disk_growth
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# If YURUNA_VIRTUAL_DISPLAY is true, attach a virtual display before the guest
# installations. Only the Hyper-V provider has this function. On KVM and UTM,
# the call has no effect.
Import-Module (Join-Path $yuruna_root 'framework/runner/modules/Test.HostCondition.psm1') -Force -DisableNameChecking -ErrorAction SilentlyContinue
if (Get-Command Initialize-HostDisplay -ErrorAction SilentlyContinue) {
    Initialize-HostDisplay -host_platform $host_platform
}

# --- REGION: Resolve stash service
# The build guest sends its binaries to the stash service, and amisad-core
# downloads them. The project has no default address for this service. If no
# service is available, stop here. Without this check, the build guest stops
# for the same cause after approximately one hour.
$stash = Resolve-StashService -yuruna_root $yuruna_root -stash_service_host $stash_service_host
foreach ($line in $stash.lines) { Write-Information $line }
if (-not $stash.address) {
    Write-AmisAdStashFailure -yuruna_root $yuruna_root -Result $stash -host_platform $host_platform
    Write-Error ("No stash service gave a correct response to /healthz. The build cannot upload its binaries, and amisad-core cannot download them. The provisioning stages did not start. " +
        "Start one on this host (Start-StashVM.ps1), join a pool that runs one, or pin an address with -stash_service_host / `$env:YURUNA_STASH_SERVICE_HOST.")
    exit 1
}

# --- REGION: Build binaries
if ((Invoke-AmisAdStage @stage_context -Name 'amisad-build' -Sequence 'workload.guest.ubuntu.server.24.amisad-build.compile' -skip_pre_cycle_config_check:$skip_pre_cycle_config_check) -ne 0) {
    Write-Error "The build stage was not successful, thus the stash has no binaries. The script stops."
    exit 1
}
try { $null = Stop-YurunaVMForce -vm_name 'amisad-build' } catch { Write-Verbose "Stop-YurunaVMForce amisad-build: $($_.Exception.Message)" }
Remove-InstallMedia -Name 'amisad-build' -snapshot_name 'amisad-build' -Confirm:$false -host_platform $host_platform
Write-Information "amisad-build stopped (kept on disk)."

# --- REGION: Provision edges
foreach ($edge in 'amisad-edge-a', 'amisad-edge-b') {
    if ((Invoke-AmisAdStage @stage_context -Name $edge -Sequence "workload.guest.ubuntu.server.24.$edge.baseline" -skip_pre_cycle_config_check:$skip_pre_cycle_config_check) -ne 0) {
        Write-Error "$edge provisioning failed - stopping."
        exit 1
    }
    Set-EdgeVMRam -Name $edge -Confirm:$false -host_platform $host_platform
    Remove-InstallMedia -Name $edge -snapshot_name $edge -Confirm:$false -host_platform $host_platform
}

# --- REGION: Deploy core
if ((Invoke-AmisAdStage @stage_context -Name 'amisad-core' -Sequence 'workload.guest.ubuntu.server.24.amisad-core.deploy' -skip_pre_cycle_config_check:$skip_pre_cycle_config_check) -ne 0) {
    Write-Error "amisad-core deploy failed - stopping."
    exit 1
}
Remove-InstallMedia -Name 'amisad-core' -snapshot_name 'amisad-core' -Confirm:$false -host_platform $host_platform

$storage = Get-AmisAdStorageAdmission -yuruna_root $yuruna_root -host_platform $host_platform -log_dir $log_dir -Stage 'BeforeStart'
if (-not $storage.allowed) { Write-Error "Topology storage admission refused: $($storage.reason)"; exit 1 }

# --- REGION: Start edges and wait for addresses
# At startup, each edge sends its address to the host service, which writes a
# file in log/cycle/handoff. The scenarios use this file to find the edge. Do
# not use a file from before this start.
# Start the 2 edges together. If one start waits for the other, this stage is
# longer. Only s004.failover uses amisad-edge-b.
Write-Information "Starting amisad-edge-a + amisad-edge-b."
$log_root = Resolve-AmisAdLocation -yuruna_root $yuruna_root -Name 'log/cycle'
$edges = 'amisad-edge-a', 'amisad-edge-b'
$edge_startup = Start-AmisAdEdge -Name $edges -log_root $log_root -Confirm:$false
foreach ($line in $edge_startup.lines) { Write-Information $line }
if (-not $edge_startup.ok) {
    # The failure record gives the cause to the cycle. The control snapshot
    # records the state of the hypervisor before that state changes.
    $edge_failure = Get-AmisAdEdgeFailure -edge_startup $edge_startup
    $null = Write-AmisAdLabFailure -yuruna_root $yuruna_root -host_platform $host_platform -Stage 'Start-AmisAdEdge' `
        -failure_class $edge_failure.failure_class -error_message $edge_failure.error_message -dependency_failures $edge_failure.dependency_failures
    $evidence = Save-AmisAdEdgeAddressEvidence -edge_vm $edges -additional_vm 'amisad-core' -log_dir $log_dir
    foreach ($line in $evidence.lines) { Write-Information $line }
    $snapshot = Save-AmisAdControlSnapshot -edge_startup $edge_startup -log_dir $log_dir
    if ($snapshot -and $snapshot.written) { Write-Information "Hypervisor control snapshot: $($snapshot.path)" }
    Write-Error "$($edge_failure.error_message). The scenarios did not start. The script did not remove the VMs. Examine them to find the cause."
    exit 1
}

Write-Information "--- VM inventory ---"
foreach ($vm in @('amisad-core', 'amisad-edge-a', 'amisad-edge-b', 'amisad-build')) {
    Write-Information ("  {0,-16} {1}" -f $vm, (Get-VMState -vm_name $vm))
}

# --- REGION: Authorize demo public key
# See https://yuruna.link/42010605-00b1
$edge_address = $edge_startup.address
$key_handoff = Sync-AmisAdDemoKey -yuruna_root $yuruna_root -core_vm 'amisad-core' -edge_vm $edges -edge_address $edge_address -Confirm:$false
foreach ($line in $key_handoff.lines) { Write-Information $line }
if (-not $key_handoff.ok) {
    $evidence = Save-AmisAdEdgeAddressEvidence -edge_vm $edges -additional_vm 'amisad-core' -edge_address $edge_address -reported_at $edge_startup.reported_at -log_dir $log_dir
    foreach ($line in $evidence.lines) { Write-Information $line }
    $null = Write-AmisAdLabFailure -yuruna_root $yuruna_root -host_platform $host_platform -Stage $key_handoff.stage -failure_class $key_handoff.failure_class `
        -error_message $key_handoff.reason -vm_name $key_handoff.vm_name -startup_failure $key_handoff.startup_failure `
        -Address $key_handoff.address -probe_failure $key_handoff.probe_failure
    Write-Error "$($key_handoff.stage): $($key_handoff.reason). The scenarios did not start. The script did not remove the VMs. Examine them to find the cause."
    exit 1
}

Write-Information "Warm-up complete. Live: amisad-core + $($edges -join ' + ')."
exit 0
