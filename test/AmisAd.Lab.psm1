<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42e962ea-ac03-454b-a154-0916ff193eb4
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad lab process host
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
#>

#requires -version 7
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1')

# --- REGION: Invoke-AmisAdScript
function Invoke-AmisAdScript {
    <#
    .SYNOPSIS
        Run a child PowerShell script, preserve scalar arguments, and stream its logs to disk.
    .DESCRIPTION
        The child isolates scripts that use exit. ArgumentList preserves spaces and empty
        arguments without shell quoting. Both pipes drain concurrently, so verbose stages
        cannot deadlock or accumulate their entire output in memory.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$script_path,
        [string[]]$script_arguments = @(),
        [Parameter(Mandatory)][string]$output_path,
        [Parameter(Mandatory)][string]$error_path
    )
    $start_info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $start_info.UseShellExecute = $false
    $start_info.WorkingDirectory = (Get-Location).ProviderPath
    $start_info.CreateNoWindow = $true
    $start_info.RedirectStandardOutput = $true
    $start_info.RedirectStandardError = $true
    foreach ($argument in (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script_path) + $script_arguments)) {
        $start_info.ArgumentList.Add($argument)
    }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start_info
    $output_stream = $null
    $error_stream = $null
    try {
        $output_stream = [IO.File]::Create($output_path)
        $error_stream = [IO.File]::Create($error_path)
        [void]$process.Start()
        $output_copy = $process.StandardOutput.BaseStream.CopyToAsync($output_stream)
        $error_copy = $process.StandardError.BaseStream.CopyToAsync($error_stream)
        $process.WaitForExit()
        [void]$output_copy.GetAwaiter().GetResult()
        [void]$error_copy.GetAwaiter().GetResult()
        return $process.ExitCode
    } finally {
        if ($output_stream) { $output_stream.Dispose() }
        if ($error_stream) { $error_stream.Dispose() }
        $process.Dispose()
    }
}

# --- REGION: Invoke-AmisAdStage
function Invoke-AmisAdStage {
    <#
    .SYNOPSIS
        Run one framework sequence with its own logs and return only its exit code.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$name,
        [Parameter(Mandatory)][string]$sequence,
        [Parameter(Mandatory)][string]$host_platform,
        [Parameter(Mandatory)][string]$sequence_script,
        [Parameter(Mandatory)][string]$log_dir,
        [switch]$skip_pre_cycle_config_check,
        [switch]$no_project_clone
    )
    Stop-LabConsole -host_platform $host_platform
    $out = Join-Path $log_dir "$name.out.log"
    $err = Join-Path $log_dir "$name.err.log"
    $stage_args = @($sequence)
    if ($no_project_clone) { $stage_args += '-no_project_clone' }
    if ($skip_pre_cycle_config_check) { $stage_args += '-skip_pre_cycle_config_check' }
    Write-Information "===== [$name] $sequence  $([DateTime]::Now.ToString('s'))  (log: $out) =====" -InformationAction Continue
    $exit_code = Invoke-AmisAdScript -script_path $sequence_script -script_arguments $stage_args -output_path $out -error_path $err
    Write-Information "===== [$name] exited $exit_code  $([DateTime]::Now.ToString('s')) =====" -InformationAction Continue
    if ($exit_code -ne 0) {
        Get-Content -LiteralPath $out -Tail 25 -ErrorAction SilentlyContinue | Out-Host
        Get-Content -LiteralPath $err -Tail 10 -ErrorAction SilentlyContinue | Out-Host
    }
    return $exit_code
}

# --- REGION: Invoke-AmisAdCleanup
function Invoke-AmisAdCleanup {
    <#
    .SYNOPSIS
        Sweep each literal VM prefix in a child and stop on the first failure.
    .DESCRIPTION
        Native pwsh -File cannot bind a PowerShell array to the child's array parameter.
        A scalar prefix per invocation keeps each selection literal and independently checked.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$sweep_script,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string[]]$prefix,
        [Parameter(Mandatory)][string]$log_dir
    )
    foreach ($value in $prefix) {
        if ([string]::IsNullOrWhiteSpace($value)) { throw 'A cleanup prefix cannot be empty.' }
    }
    $index = 0
    foreach ($value in $prefix) {
        $out = Join-Path $log_dir "cleanup-$index.out.log"
        $err = Join-Path $log_dir "cleanup-$index.err.log"
        $exit_code = Invoke-AmisAdScript -script_path $sweep_script -script_arguments @('-Prefix', $value) -output_path $out -error_path $err
        Get-Content -LiteralPath $out, $err -ErrorAction SilentlyContinue | Out-Host
        if ($exit_code -ne 0) { return $exit_code }
        $index++
    }
    return 0
}

# --- REGION: Get-AmisAdStorageAdmission
function Get-AmisAdStorageAdmission {
    <#
    .SYNOPSIS
        Check the topology's actual storage volumes and retain the admission evidence.
    .DESCRIPTION
        The optional driver helper allows this project to run with older frameworks.
        An unavailable probe is recorded explicitly; a measured shortage stops the
        stage. Disk growth is reserved before provisioning, not charged again after
        the disks and checkpoints already exist.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [Parameter(Mandatory)][string]$host_platform,
        [Parameter(Mandatory)][string]$log_dir,
        [Parameter(Mandatory)][ValidateSet('BeforeProvisioning', 'BeforeStart')][string]$stage,
        [switch]$include_disk_growth
    )
    if ($host_platform -ne 'host.windows.hyper-v') { return @{ allowed = $true; status = 'not-applicable'; reason = '' } }
    $evidence = @{ allowed = $true; status = 'unknown'; reason = 'Storage admission is unavailable: the host driver has no Test-VMStorageCapacity helper.';
                   timestamp = [DateTime]::UtcNow.ToString('o') }
    $capacity_command = Get-Command Test-VMStorageCapacity -ErrorAction SilentlyContinue
    if ($capacity_command) {
        $requirements = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'host-storage.requirements.json') -Raw -ErrorAction Stop |
            ConvertFrom-Json -AsHashtable -ErrorAction Stop
        $memory = @{}
        $growth = @{}
        foreach ($vm in $requirements.virtual_machines) {
            if (-not $include_disk_growth -and [long]$vm.startup_memory_bytes -eq 0) { continue }
            $memory[$vm.name] = [long]$vm.startup_memory_bytes
            if ($include_disk_growth) { $growth[$vm.name] = [long]$vm.additional_storage_bytes }
        }
        try {
            $capacity_args = @{ vm_name = [string[]]$memory.Keys; startup_memory_bytes = $memory;
                additional_storage_bytes = $growth; reserve_bytes = [long]$requirements.reserve_bytes }
            if ($include_disk_growth -and $capacity_command.Parameters.ContainsKey('provisioning_memory_bytes')) {
                $capacity_args.provisioning_memory_bytes = [long]$requirements.provisioning_memory_bytes
            }
            $evidence = Test-VMStorageCapacity @capacity_args
        } catch {
            $evidence = @{ allowed = $true; status = 'unknown'; reason = "Storage admission is unavailable: $($_.Exception.Message)";
                           timestamp = [DateTime]::UtcNow.ToString('o') }
        }
    }
    try {
        New-Item -ItemType Directory -Path $log_dir -Force -ErrorAction Stop | Out-Null
        $evidence | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $log_dir "storage-admission.$stage.json") -Encoding utf8 -ErrorAction Stop
    } catch { Write-Warning "Could not save storage admission evidence: $($_.Exception.Message)" }
    if ($evidence.status -eq 'unknown') { Write-Warning $evidence.reason }
    if (-not $evidence.allowed) {
        $null = Write-AmisAdLabFailure -yuruna_root $yuruna_root -host_platform $host_platform -Stage "StorageAdmission-$stage" `
            -failure_class 'provisioning_failure' -error_message "Topology storage admission refused: $($evidence.reason)" `
            -startup_failure @{ kind = 'storage-capacity'; host_storage = $evidence }
    }
    return $evidence
}

# --- REGION: Remove-InstallMedia
function Remove-InstallMedia {
    <#
    .SYNOPSIS
        Remove Hyper-V install DVDs and retake the checkpoint without their absolute paths.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$name, [string]$snapshot_name, [Parameter(Mandatory)][string]$host_platform)
    if ($host_platform -ne 'host.windows.hyper-v') {
        Write-Verbose "Remove-InstallMedia: not applicable on '$host_platform'."
        return
    }
    if (-not $PSCmdlet.ShouldProcess($name, 'Remove install media + retake checkpoint')) { return }
    Hyper-V\Get-VMDvdDrive -VMName $name -ErrorAction SilentlyContinue |
        Hyper-V\Remove-VMDvdDrive -ErrorAction SilentlyContinue
    if ($snapshot_name) {
        $cp = Hyper-V\Get-VMCheckpoint -VMName $name -Name $snapshot_name -ErrorAction SilentlyContinue
        if ($cp) {
            Hyper-V\Remove-VMCheckpoint -VMName $name -Name $snapshot_name -Confirm:$false
            Hyper-V\Checkpoint-VM -Name $name -SnapshotName $snapshot_name -Confirm:$false
            Write-Information "Retook checkpoint '$snapshot_name' on $name without install media." -InformationAction Continue
        }
    }
}

# --- REGION: Set-EdgeVMRam
function Set-EdgeVMRam {
    <#
    .SYNOPSIS
        Shrink Hyper-V edges before checkpointing; KVM/UTM memory is set during provisioning.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$name, [Parameter(Mandatory)][string]$host_platform)
    if ($host_platform -ne 'host.windows.hyper-v') {
        Write-Verbose "Set-EdgeVMRam: guest memory is a provisioning-time property on '$host_platform'; leaving $name as built."
        return
    }
    if (-not $PSCmdlet.ShouldProcess($name, 'Set static memory to 4GB')) { return }
    Hyper-V\Set-VM -Name $name -StaticMemory -MemoryStartupBytes 4GB
    Write-Information "$name memory set to 4GB (slice-runtime only)." -InformationAction Continue
}

# --- REGION: Start-AmisAdVM
function Start-AmisAdVM {
    <#
    .SYNOPSIS
        Start through the host contract and confirm that the VM reached running state.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([hashtable])]
    param([string]$name, [int]$running_timeout_seconds = 60)
    if (-not $PSCmdlet.ShouldProcess($name, 'Start VM and confirm running')) {
        return @{ started = $false; vm_startup_error = 'WhatIf' }
    }
    try {
        $record = @(Start-YurunaVM -vm_name $name -ErrorAction Stop) | Select-Object -Last 1
    } catch {
        return @{ started = $false; vm_startup_error = $_.Exception.Message; kind = 'error'; control_hung = $false; vm_name = $name }
    }
    if ($record -isnot [hashtable]) { return @{ started = $false; vm_startup_error = 'Start-YurunaVM returned no status record'; kind = 'error'; control_hung = $false; vm_name = $name } }
    # The host contract's record may name the failure kind and whether the
    # hypervisor's control channel stopped acting; a driver that does not
    # report them reads as 'none', so the caller's retry policy is unchanged.
    $kind = if ($record.Contains('kind') -and -not [string]::IsNullOrWhiteSpace("$($record['kind'])")) { [string]$record['kind'] } else { 'none' }
    $control_hung = $record.Contains('control_hung') -and [bool]$record['control_hung']
    $result = @{ started = $false; vm_startup_error = "$($record.error_message)"; kind = $kind; control_hung = $control_hung; vm_name = $name }
    foreach ($field in 'host_memory', 'host_storage', 'error_code') {
        if ($record.Contains($field)) { $result[$field] = $record[$field] }
    }
    # Older drivers expose the numeric disk-full code only in their message.
    # Preserve compatibility without treating unrelated English text as a code.
    if ($result.vm_startup_error -match '(?i)\b0x800700(?:70|27)\b') {
        $result.error_code = $Matches[0].ToLowerInvariant()
        if ($kind -eq 'none') { $result.kind = 'storage-capacity' }
    }
    if (-not $record.success) { return $result }
    $deadline = (Get-Date).AddSeconds($running_timeout_seconds)
    while ((Get-Date) -lt $deadline) {
        if ((Get-VMState -vm_name $name) -eq 'running') {
            $result.started = $true; $result.vm_startup_error = $null; $result.kind = 'none'; $result.control_hung = $false
            return $result
        }
        Start-Sleep -Seconds 2
    }
    $result.vm_startup_error = "start reported success but the VM is '$(Get-VMState -vm_name $name)' after ${running_timeout_seconds}s"
    $result.kind = 'not-running'; $result.control_hung = $false
    return $result
}

# --- REGION: Start-AmisAdEdge
function Start-AmisAdEdge {
    <#
    .SYNOPSIS
        Start all region edges, then require a fresh valid address from each.
    .DESCRIPTION
        See https://yuruna.link/42010605-0006.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([hashtable])]
    param(
        [string[]]$name = @('amisad-edge-a', 'amisad-edge-b'),
        [Parameter(Mandatory)][string]$log_root,
        [ValidateRange(0, 3600)][int]$ready_timeout_seconds = 480,
        [ValidateRange(0, 300)][int]$poll_seconds = 10
    )
    $state = @{}
    $address = @{}
    $reported_at = @{}
    $lines = [System.Collections.Generic.List[string]]::new()
    # Once a start reports that the hypervisor's control channel stopped
    # acting, every further start would wait out the same timeout against the
    # same hung channel: the remaining attempts and edges are skipped, and the
    # verdict names the edge that saw it.
    $control_hung = $false
    $hung_edge = ''
    $storage_blocked = ''
    foreach ($edge in $name) {
        $report = Join-Path $log_root "handoff/$edge.ip.txt"
        $state[$edge] = @{ ip_address_file = $report; start = (Get-Date); started = $false; ready = $false; vm_startup_error = 'not attempted'; kind = 'none'; attempts = 0 }
        if (-not $PSCmdlet.ShouldProcess($edge, 'Remove stale IP address file and start VM')) { continue }
        if ($control_hung) {
            $state[$edge].vm_startup_error = "not attempted: the hypervisor control channel stopped acting on start requests (reported for $hung_edge)"
            $state[$edge].kind = 'apple-event'
            $lines.Add("Start-YurunaVM $edge skipped: $($state[$edge].vm_startup_error)")
            continue
        }
        if ($storage_blocked) {
            $state[$edge].vm_startup_error = "not attempted: storage capacity must improve before further starts (reported for $storage_blocked)"
            $state[$edge].kind = 'storage-capacity'
            $lines.Add("Start-YurunaVM $edge skipped: $($state[$edge].vm_startup_error)")
            continue
        }
        Remove-Item -LiteralPath $report -Force -ErrorAction SilentlyContinue
        $state[$edge].start = Get-Date
        foreach ($attempt in 1..3) {
            $started = Start-AmisAdVM -Name $edge -Confirm:$false
            $state[$edge].vm_startup_error = $started.vm_startup_error
            $state[$edge].attempts = $attempt
            if ($started.Contains('kind') -and $started.kind) { $state[$edge].kind = [string]$started.kind }
            foreach ($field in 'host_memory', 'host_storage', 'error_code') {
                if ($started.Contains($field)) { $state[$edge][$field] = $started[$field] }
            }
            if ($started.started) {
                $state[$edge].started = $true
                break
            }
            $lines.Add("Start-YurunaVM $edge attempt ${attempt}/3 failed: $($started.vm_startup_error)")
            if ($state[$edge].kind -eq 'storage-capacity' -or ($started.Contains('error_code') -and $started.error_code -in @('0x80070070', '0x80070027'))) {
                $storage_blocked = $edge
                $lines.Add("Start-YurunaVM $edge`: storage capacity must improve before retrying; no further start is attempted.")
                break
            }
            if ($started.Contains('control_hung') -and [bool]$started.control_hung) {
                $control_hung = $true
                $hung_edge = $edge
                $lines.Add("Start-YurunaVM $edge`: the hypervisor control channel is not acting on start requests; no further start is attempted.")
                break
            }
            if ($attempt -lt 3) { Start-Sleep -Seconds $poll_seconds }
        }
    }
    $deadline = (Get-Date).AddSeconds($ready_timeout_seconds)
    foreach ($edge in $name) {
        if (-not $state[$edge].started) { continue }
        do {
            $report = $state[$edge].ip_address_file
            $written = if (Test-Path -LiteralPath $report -PathType Leaf) { (Get-Item -LiteralPath $report).LastWriteTime } else { $null }
            if ($written -and $written -gt $state[$edge].start) {
                $reported = Get-Content -LiteralPath $report -Raw -ErrorAction SilentlyContinue
                $parsed = $null
                if ($reported -and [Net.IPAddress]::TryParse($reported.Trim(), [ref]$parsed)) {
                    $address[$edge] = $reported.Trim()
                    # When the report was written is what later evidence is
                    # read against: an address can be fresh at the report and
                    # still not be one the host's own discovery can find.
                    $reported_at[$edge] = $written.ToUniversalTime().ToString('o')
                    $lines.Add("$edge reported $($address[$edge]) at $($reported_at[$edge]).")
                    $state[$edge].ready = $true
                    $state[$edge].vm_startup_error = $null
                    break
                }
            }
            if ((Get-Date) -ge $deadline) { break }
            Start-Sleep -Seconds $poll_seconds
        } while ((Get-Date) -lt $deadline)
        if (-not $state[$edge].ready) { $state[$edge].vm_startup_error = 'started but never reported a fresh valid IP address' }
    }
    $missing = @($name | Where-Object { -not $state[$_].ready })
    return @{ Ok = $missing.Count -eq 0; State = $state; Address = $address; reported_at = $reported_at; Missing = $missing
              Lines = [string[]]$lines; control_hung = $control_hung; hung_edge = $hung_edge }
}

# --- REGION: Get-AmisAdEdgeFailure
function Get-AmisAdEdgeFailure {
    <#
    .SYNOPSIS
        Turn a failed Start-AmisAdEdge result into the classified failure the
        cycle record and the remediation loop can route on.
    .DESCRIPTION
        A hypervisor whose control channel stopped acting on start requests is
        `hypervisor_unresponsive`: nothing about the edges is wrong, retrying
        waits out the same timeouts, and only restarting the hypervisor
        application repairs it. Every other way an edge fails to come up --
        a refused start, a VM that never reached running, a boot that never
        reported its address -- is `provisioning_failure`, the class the
        framework's own Start-YurunaVM stage uses. One row per missing edge carries
        what was observed, so the record names the edge and its VM startup error rather
        than only the stage.
    .OUTPUTS
        [hashtable] failure_class, error_message, dependency_failures ([hashtable[]]).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][hashtable]$edge_startup)
    $control_hung = $edge_startup.Contains('control_hung') -and [bool]$edge_startup['control_hung']
    $rows = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($edge in @($edge_startup['Missing'])) {
        $edge_state = $edge_startup['State'][$edge]
        $kind = if ($edge_state -and $edge_state.Contains('kind')) { [string]$edge_state['kind'] } else { 'none' }
        $outcome = if ($edge_state -and $edge_state['started']) { 'no-ip-report' }
                   elseif ($kind -eq 'apple-event') { 'start-not-acted' }
                   else { 'start-failed' }
        $row = @{
            area     = 'amisad-edge'
            vm_name   = [string]$edge
            outcome  = $outcome
            detail   = [string]$edge_state['vm_startup_error']
            kind     = $kind
            attempts = [int]$(if ($edge_state -and $edge_state.Contains('attempts')) { $edge_state['attempts'] } else { 0 })
        }
        foreach ($field in 'host_memory', 'host_storage', 'error_code') {
            if ($edge_state.Contains($field)) { $row[$field] = $edge_state[$field] }
        }
        $rows.Add($row)
    }
    $detail = (@($edge_startup['Missing'] | ForEach-Object { "$_ ($($edge_startup['State'][$_]['vm_startup_error']))" })) -join '; '
    $failure_class = if ($control_hung) { 'hypervisor_unresponsive' } else { 'provisioning_failure' }
    $message = if ($control_hung) {
        "The hypervisor control channel stopped acting on start requests while bringing up the region edges (first seen on $($edge_startup['hung_edge'])): $detail"
    } else {
        "Region edges are not live: $detail"
    }
    return @{ failure_class = $failure_class; error_message = $message; dependency_failures = [hashtable[]]$rows.ToArray() }
}

# --- REGION: Write-AmisAdLabFailure
function Write-AmisAdLabFailure {
    <#
    .SYNOPSIS
        Preserve a failed warm-up stage as a classified cycle failure record.
    .DESCRIPTION
        Initialize-AmisAdLab runs as a host action in a child process: its exit code
        reaches the orchestrator, its Write-Error text reaches only the
        transcript, and the cycle's failure record would otherwise say no more
        than "exited 1". The framework's infra-stage writer puts a schema-v2
        last_failure.json and a step_failure event in place, and the
        orchestrator inherits the class and description from that file. The
        same path the stash preflight uses; nothing here can fail the stage.
    .PARAMETER yuruna_root
        Framework checkout providing the shared failure record writer.
    .PARAMETER host_platform
        Detected host platform for the failure record.
    .PARAMETER Stage
        The warm-up stage that failed, recorded as the action.
    .PARAMETER failure_class
        A canonical class from the framework's failure taxonomy.
    .PARAMETER error_message
        What the stage saw, as the record's description.
    .PARAMETER dependency_failures
        Per-item evidence rows, kept under context.dependency_failures.
    .PARAMETER vm_name
        The VM whose startup or guest operation failed.
    .PARAMETER startup_failure
        Structured driver evidence retained through the startup wrappers.
    .PARAMETER Address
        The address used by a failed SSH readiness probe.
    .PARAMETER probe_failure
        The result of a failed SSH readiness probe running only 'true'.
    .OUTPUTS
        [bool] $true when the record was handed to the framework writer.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes diagnostic evidence for a stage that has already failed; no lab resource is modified.')]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [Parameter(Mandatory)][string]$host_platform,
        [Parameter(Mandatory)][string]$stage,
        [Parameter(Mandatory)][string]$failure_class,
        [Parameter(Mandatory)][string]$error_message,
        [hashtable[]]$dependency_failures = @(),
        [string]$vm_name = '',
        [hashtable]$startup_failure = @{},
        [string]$address = '',
        [hashtable]$probe_failure = @{}
    )
    if ([string]::IsNullOrWhiteSpace($env:YURUNA_LOG_DIR)) { return $false }
    try {
        # Host actions run in a child process, so the parent's loaded builders
        # are not inherited even though its log directory is.
        foreach ($module_name in 'Test.SequenceFailureState.psm1', 'Test.StateFile.psm1', 'Test.InnerRunner.psm1') {
            Import-Module (Join-Path $yuruna_root "framework/runner/modules/$module_name") -Global -DisableNameChecking -ErrorAction Stop
        }
        $rows = @($dependency_failures)
        if ($startup_failure.Count) {
            $row = @{ area = 'vm-start'; vm_name = $vm_name; outcome = 'start-failed'; detail = $error_message }
            if ($stage -like 'StorageAdmission-*') { $row.area = 'host-storage'; $row.outcome = 'admission-refused' }
            foreach ($field in 'host_memory', 'host_storage', 'error_code', 'kind') {
                if ($startup_failure.Contains($field)) { $row[$field] = $startup_failure[$field] }
            }
            $rows += $row
        }
        if ($probe_failure.Count) {
            $rows += @{ area = 'guest-ssh'; vm_name = $vm_name; address = $address; outcome = 'probe-failed';
                exit_code = $probe_failure.exit_code; output = $probe_failure.output }
        }
        $write_args = @{ Stage = $stage; failure_class = $failure_class; Severity = 'hard'; guest_key = '(orchestration)';
            vm_name = $vm_name; error_message = $error_message; host_platform = $host_platform; dependency_failures = [hashtable[]]$rows }
        $writer = Get-Command Write-CycleInfraFailure -ErrorAction Stop
        foreach ($field in 'host_memory', 'host_storage') {
            if ($startup_failure.Contains($field) -and $writer.Parameters.ContainsKey($field)) { $write_args[$field] = $startup_failure[$field] }
        }
        Write-CycleInfraFailure @write_args
        return $true
    } catch {
        Write-Verbose "Write-AmisAdLabFailure: $($_.Exception.Message)"
        return $false
    }
}

# --- REGION: Save-AmisAdControlSnapshot
function Save-AmisAdControlSnapshot {
    <#
    .SYNOPSIS
        Record the hypervisor's control-channel state beside the stage logs
        when the edges failed to come up, on a host whose driver can.
    .DESCRIPTION
        The macOS driver records UTM's process census, its listing, recent
        crash reports and a unified-log excerpt; the screenshot is of the edge
        that was started but never reported, the one whose console is the
        only remaining witness. Drivers without the verb record nothing, and
        nothing here can fail the stage.
    .OUTPUTS
        The driver's snapshot result, or $null when no driver verb exists.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes diagnostic evidence for a stage that has already failed; no lab resource is modified.')]
    param(
        [Parameter(Mandatory)][hashtable]$edge_startup,
        [Parameter(Mandatory)][string]$log_dir
    )
    if (-not (Get-Command -Name Save-UtmControlSnapshot -ErrorAction SilentlyContinue)) { return $null }
    $witness = ''
    foreach ($edge in @($edge_startup['Missing'])) {
        $edge_state = $edge_startup['State'][$edge]
        if ($edge_state -and $edge_state['started'] -and -not $edge_state['ready']) { $witness = [string]$edge; break }
    }
    try {
        return (Save-UtmControlSnapshot -output_directory $log_dir -Trigger 'amisad-edge-start' -vm_name $witness -Confirm:$false)
    } catch {
        Write-Verbose "Save-AmisAdControlSnapshot: $($_.Exception.Message)"
        return $null
    }
}

# --- REGION: Save-AmisAdEdgeAddressEvidence
function Save-AmisAdEdgeAddressEvidence {
    <#
    .SYNOPSIS
        Record, beside the stage logs, which address each edge was reached at
        and what the host's own discovery says about it now, when the demo key
        hand-off failed.
    .DESCRIPTION
        A failed hand-off is read against three facts that are gone a minute
        later: the address the edge reported and when, what the host driver's
        discovery returns at failure time (an empty answer is the case where
        dialing the bare VM name fails in DNS), and the hypervisor's view of
        the guest's network. edge-address-evidence.json keeps the first two;
        a driver with Save-VMNetworkState (Hyper-V) adds its network-state
        capture. Serial readers and passive console frames, where supported,
        keep the guest's remaining evidence when it no longer answers SSH.
        Each optional capture has an independent outcome; nothing here can
        fail the stage.
    .PARAMETER edge_vm
        The edge VM names.
    .PARAMETER edge_address
        Name -> address the edge reported (Start-AmisAdEdge's Address).
    .PARAMETER reported_at
        Name -> UTC time of that report (Start-AmisAdEdge's reported_at).
    .PARAMETER log_dir
        Where the evidence is written.
    .PARAMETER additional_vm
        Other VMs involved in the failure, including a core that could not start.
    .OUTPUTS
        [pscustomobject] Written, Path, Lines (to print).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes diagnostic evidence for a stage that has already failed; no lab resource is modified.')]
    param(
        [Parameter(Mandatory)][string[]]$edge_vm,
        [hashtable]$edge_address = @{},
        [hashtable]$reported_at = @{},
        [Parameter(Mandatory)][string]$log_dir,
        [string[]]$additional_vm = @()
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    $records = [System.Collections.Generic.List[object]]::new()
    $can_discover = [bool](Get-Command -Name Get-VMIP -ErrorAction SilentlyContinue)
    $can_capture = [bool](Get-Command -Name Save-VMNetworkState -ErrorAction SilentlyContinue)
    $can_save_serial = [bool](Get-Command -Name Save-VMSerialCapture -ErrorAction SilentlyContinue)
    $can_save_frame = [bool](Get-Command -Name Get-VMScreenshot -ErrorAction SilentlyContinue)
    $diagnostics = @{}
    foreach ($vm in (@($edge_vm) + @($additional_vm) | Select-Object -Unique)) {
        # Driver filenames are fixed. Each VM needs its own directory so a
        # later snapshot cannot overwrite the machine that failed first.
        $directory = Join-Path $log_dir ([Uri]::EscapeDataString($vm))
        $captured = $null
        if ($can_capture) {
            try { $captured = [bool](Save-VMNetworkState -vm_name $vm -output_directory $directory) }
            catch { $captured = $false; Write-Verbose "Save-VMNetworkState ${vm}: $($_.Exception.Message)" }
        }
        $serial = @{ outcome = 'unavailable' }
        if ($can_save_serial) {
            try {
                $saved = [bool](Save-VMSerialCapture -vm_name $vm -output_directory $directory)
                $serial = @{ outcome = if ($saved) { 'saved' } else { 'not-saved' } }
            } catch {
                $serial = @{ outcome = 'error'; reason = $_.Exception.Message }
                Write-Verbose "Save-VMSerialCapture ${vm}: $($_.Exception.Message)"
            }
        }
        $screenshot = @{ outcome = 'unavailable' }
        if ($can_save_frame) {
            try {
                New-Item -ItemType Directory -Force -Path $directory -ErrorAction Stop | Out-Null
                $frame_path = Join-Path $directory 'console.png'
                $captured_frame = Get-VMScreenshot -vm_name $vm -Source frame -out_file $frame_path
                $saved = -not [string]::IsNullOrWhiteSpace($captured_frame) -and
                    (Test-Path -LiteralPath $captured_frame -PathType Leaf) -and (Get-Item -LiteralPath $captured_frame -ErrorAction Stop).Length -gt 0
                $screenshot = @{ outcome = if ($saved) { 'saved' } else { 'not-saved' } }
                if ($saved) { $screenshot.path = $captured_frame }
            } catch {
                $screenshot = @{ outcome = 'error'; reason = $_.Exception.Message }
                Write-Verbose "Get-VMScreenshot ${vm}: $($_.Exception.Message)"
            }
        }
        $storage = @{ status = 'unknown'; reason = 'The host driver does not expose storage capacity evidence.' }
        if (Get-Command Test-VMStorageCapacity -ErrorAction SilentlyContinue) {
            try { $storage = Test-VMStorageCapacity -vm_name $vm }
            catch { $storage = @{ status = 'unknown'; reason = $_.Exception.Message } }
        }
        $diagnostics[$vm] = @{ directory = $directory; network_state_saved = $captured; host_storage = $storage;
            serial_capture = $serial; screenshot = $screenshot }
    }
    foreach ($edge in $edge_vm) {
        $discovered = $null
        $discovery_error = $null
        if ($can_discover) {
            try { $discovered = [string](Get-VMIP -vm_name $edge) } catch { $discovery_error = $_.Exception.Message }
        }
        $reported = if ($edge_address.ContainsKey($edge)) { [string]$edge_address[$edge] } else { $null }
        $records.Add([ordered]@{
            vm                = $edge
            reported_address   = $reported
            reported_at_utc     = if ($reported_at.ContainsKey($edge)) { [string]$reported_at[$edge] } else { $null }
            discovery_checked  = $can_discover
            discovered_address = if ($discovered) { $discovered } else { $null }
            discovery_error    = $discovery_error
            network_state_saved = $diagnostics[$edge].network_state_saved
        })
        $seen = if (-not $can_discover) { 'no discovery verb on this host' }
                elseif ($discovery_error) { "discovery failed: $discovery_error" }
                elseif ($discovered) { "discovery now returns $discovered" }
                else { 'discovery now returns nothing' }
        $lines.Add("${edge}: reported $(if ($reported) { $reported } else { 'no address' }); $seen.")
    }
    $path = Join-Path $log_dir 'edge-address-evidence.json'
    try {
        New-Item -ItemType Directory -Force -Path $log_dir | Out-Null
        [ordered]@{ captured_at_utc = [DateTime]::UtcNow.ToString('o'); edges = $records.ToArray(); vm_diagnostics = $diagnostics } |
            ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $path -Encoding utf8
        $lines.Add("Edge address evidence: $path")
        return [pscustomobject]@{ Written = $true; Path = $path; Lines = [string[]]$lines }
    } catch {
        Write-Verbose "Save-AmisAdEdgeAddressEvidence: $($_.Exception.Message)"
        return [pscustomobject]@{ Written = $false; Path = $path; Lines = [string[]]$lines }
    }
}

# --- REGION: ConvertTo-AmisAdDemoPublicKey
function ConvertTo-AmisAdDemoPublicKey {
    <#
    .SYNOPSIS
        Reduce text read from a guest to one canonical ed25519 public-key line,
        or refuse it.
    .DESCRIPTION
        The text comes out of a VM and is about to be written into another VM's
        authorized_keys through a shell command line, so it is not trusted:
        exactly one OpenSSH ed25519 public key is accepted, rebuilt with the
        fixed comment 'amisad-demo' (the marker an edge uses to replace an older
        key). Anything else -- a private key block, several lines, another key
        type, shell metacharacters -- throws, and nothing is built from it.
    .PARAMETER Text
        What 'cat ~/.ssh/amisad-demo-key.pub' printed.
    .OUTPUTS
        [string] 'ssh-ed25519 <base64> amisad-demo'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$text)

    $lines = @(([string]$text) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -ne 1) {
        throw "Expected exactly one public-key line from the core, got $($lines.Count)."
    }
    # AAAAC3NzaC1lZDI1NTE5AAAAI is the wire header of an ed25519 key (type
    # string, then a 32-byte length); 43 characters finish its 68-character body.
    $match = [regex]::Match($lines[0], '^ssh-ed25519 (AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43})(?: .*)?$')
    if (-not $match.Success) {
        throw 'The core did not return an ssh-ed25519 public key (is amisad-demo-key.pub the file that was read?).'
    }
    return "ssh-ed25519 $($match.Groups[1].Value) amisad-demo"
}

# --- REGION: Get-AmisAdKeyFingerprint
function Get-AmisAdKeyFingerprint {
    <#
    .SYNOPSIS
        The SHA256 fingerprint ssh-keygen -l prints for a canonical public-key line.
    .PARAMETER public_key
        A line returned by ConvertTo-AmisAdDemoPublicKey.
    .OUTPUTS
        [string] 'SHA256:<unpadded base64>'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$public_key)

    $blob = [Convert]::FromBase64String(($public_key -split ' ')[1])
    $digest = [Security.Cryptography.SHA256]::HashData($blob)
    return 'SHA256:' + [Convert]::ToBase64String($digest).TrimEnd('=')
}

# --- REGION: Get-AmisAdAuthorizeKeyCommand
function Get-AmisAdAuthorizeKeyCommand {
    <#
    .SYNOPSIS
        The shell command that makes an edge trust exactly one demo public key.
    .DESCRIPTION
        Idempotent by construction: it rewrites authorized_keys without any line
        whose last field is 'amisad-demo', then appends the given key, so a
        re-run leaves one entry and a rotated key invalidates the previous one
        instead of sitting beside it for good. Other keys (the harness's) are
        kept. The new file is written beside the old one and moved over it, so
        a failure part-way leaves the previous authorized_keys intact, and the
        mode is 0600 throughout.
    .PARAMETER public_key
        A line from ConvertTo-AmisAdDemoPublicKey. It is validated again here:
        this is the only place it enters a command line.
    .OUTPUTS
        [string] a single-line command for the edge's login shell.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$public_key)

    $line = ConvertTo-AmisAdDemoPublicKey -Text $public_key
    $template = @'
umask 077; d="$HOME/.ssh"; f="$d/authorized_keys"; mkdir -p "$d" && chmod 700 "$d" && touch "$f" && t=$(mktemp "$d/.authorized_keys.XXXXXX") && awk '$NF != "amisad-demo"' "$f" > "$t" && printf '%s\n' '__PUBLIC_KEY__' >> "$t" && chmod 600 "$t" && mv -f "$t" "$f" && sync
'@
    return $template.Trim().Replace('__PUBLIC_KEY__', $line)
}

# --- REGION: Get-AmisAdEdgeLoginCommand
function Get-AmisAdEdgeLoginCommand {
    <#
    .SYNOPSIS
        The command, run ON the cluster VM, that proves it can log in to an edge with
        the demo key.
    .PARAMETER edge_user
        The edge's administrator account (<hostname>-admin).
    .PARAMETER edge_address
        The edge's IP address.
    .OUTPUTS
        [string] a single-line command for the cluster VM's login shell.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$edge_user,
        [Parameter(Mandatory)][string]$edge_address
    )
    if ($edge_user -cnotmatch '^[a-z][a-z0-9-]*$') { throw "'$edge_user' is not an acceptable account name." }
    if ($edge_address -cnotmatch '^[0-9A-Fa-f:.]+$') { throw "'$edge_address' is not an IP address." }
    return 'ssh -i "$HOME/.ssh/amisad-demo-key" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 {0}@{1} true' -f $edge_user, $edge_address
}

# --- REGION: Sync-AmisAdDemoKey
function Sync-AmisAdDemoKey {
    <#
    .SYNOPSIS
        Authorize the PUBLIC half of the cluster VM's demo key on the edge VMs, over
        the harness SSH channel, and prove the login works.
    .DESCRIPTION
        See https://yuruna.link/42010605-00aa.
    .PARAMETER yuruna_root
        Yuruna framework checkout; supplies the SSH helper when -invoke_guest is
        not given.
    .PARAMETER core_vm
        The name of the cluster VM. Its administrator is <name>-admin.
    .PARAMETER edge_vm
        The edge VM names. Each administrator is <name>-admin.
    .PARAMETER edge_address
        Optional name -> IP map of the addresses the edges just reported. Every
        SSH call to an edge (readiness, key install) dials that address, and the
        login proof targets it; an edge without an entry falls back to the host
        driver's discovery. A fresh report is the stronger evidence: discovery
        can come back empty while the guest is reachable at the address it
        reported.
    .PARAMETER invoke_guest
        Test seam: a scriptblock taking (vm_name, User, Command, timeout_seconds,
        Address) and returning @{ success; exit_code; output }. Address is empty
        when no reported address is known. The default wraps the framework's
        Invoke-GuestSsh, passing a known address as -resolved_address.
    .PARAMETER ready_seconds
        How long to wait for the cluster VM's SSH after starting it, and for each
        edge's SSH before the key is installed there (an address report proves
        the network is up, not that sshd is accepting logins yet).
    .PARAMETER poll_seconds
        Pause between attempts.
    .OUTPUTS
        [pscustomobject] Ok, Lines (to print), Fingerprint, Reason (when not Ok).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [string]$core_vm = 'amisad-core',
        [string[]]$edge_vm = @('amisad-edge-a', 'amisad-edge-b'),
        [hashtable]$edge_address = @{},
        [scriptblock]$invoke_guest,
        [int]$ready_seconds = 300,
        [int]$poll_seconds = 10
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $fail = {
        param([string]$reason, [string]$stage = 'Sync-AmisAdDemoKey', [string]$vm_name = '', [hashtable]$startup_failure = @{},
            [string]$address = '', [hashtable]$probe_failure = @{})
        $label = if ($stage -eq 'Start-AmisAdCore') { "$vm_name startup failed" } else { 'Demo key hand-off failed' }
        $lines.Add("${label}: $reason")
        $failure_class = if ($startup_failure.Contains('control_hung') -and $startup_failure.control_hung) { 'hypervisor_unresponsive' } else { 'provisioning_failure' }
        return [pscustomobject]@{ Ok = $false; Lines = [string[]]$lines; Fingerprint = ''; Reason = $reason;
            Stage = $stage; vm_name = $vm_name; startup_failure = $startup_failure; failure_class = $failure_class;
            Address = $address; probe_failure = $probe_failure }
    }
    if (-not $PSCmdlet.ShouldProcess("$core_vm -> $($edge_vm -join ', ')", 'Authorize the demo public key on the edges')) {
        return [pscustomobject]@{ Ok = $true; Lines = [string[]]@(); Fingerprint = ''; Reason = '' }
    }

    if (-not $invoke_guest) {
        if (-not (Get-Command Invoke-GuestSsh -ErrorAction SilentlyContinue)) {
            Import-Module (Join-Path $yuruna_root 'framework/runner/modules/Test.Ssh.psm1') -Global -DisableNameChecking -Verbose:$false
        }
        $invoke_guest = {
            param([string]$vm_name, [string]$user, [string]$command, [int]$timeout_seconds, [string]$address)
            if ($address) {
                Invoke-GuestSsh -vm_name $vm_name -User $user -Command $command -timeout_seconds $timeout_seconds -resolved_address $address
            } else {
                Invoke-GuestSsh -vm_name $vm_name -User $user -Command $command -timeout_seconds $timeout_seconds
            }
        }
    }

    # --- REGION: Wait for core SSH
    if ((Get-Command Get-VMState -ErrorAction SilentlyContinue) -and ((Get-VMState -vm_name $core_vm) -ne 'running')) {
        $lines.Add("Starting $core_vm to read its demo public key.")
        $started = Start-AmisAdVM -Name $core_vm -Confirm:$false
        if (-not $started.started) { return (& $fail "$core_vm did not start: $($started.vm_startup_error)" 'Start-AmisAdCore' $core_vm $started) }
    }
    $core_user = "$core_vm-admin"
    $deadline = (Get-Date).AddSeconds($ready_seconds)
    $answering = $false
    do {
        $probe = & $invoke_guest $core_vm $core_user 'true' 30
        if ($probe.success) { $answering = $true; break }
        Start-Sleep -Seconds $poll_seconds
    } while ((Get-Date) -lt $deadline)
    if (-not $answering) { return (& $fail "$core_vm did not answer SSH within ${ready_seconds}s ($($probe.output))" -vm_name $core_vm -probe_failure $probe) }

    # --- REGION: Read demo public key
    $read = & $invoke_guest $core_vm $core_user 'cat "$HOME/.ssh/amisad-demo-key.pub"' 60
    if (-not $read.success) {
        return (& $fail "could not read $core_vm's demo public key (exit $($read.exit_code)); did the users step of the deploy run? $($read.output)" -vm_name $core_vm)
    }
    try { $public_key = ConvertTo-AmisAdDemoPublicKey -Text $read.output }
    catch { return (& $fail "$core_vm's demo public key is unusable: $($_.Exception.Message)" -vm_name $core_vm) }
    $fingerprint = Get-AmisAdKeyFingerprint -public_key $public_key
    $lines.Add("$core_vm demo key: $fingerprint")

    # --- REGION: Authorize demo public key
    $authorize = Get-AmisAdAuthorizeKeyCommand -public_key $public_key
    foreach ($edge in $edge_vm) {
        $edge_user = "$edge-admin"
        $edge_target = if ($edge_address.ContainsKey($edge)) { ([string]$edge_address[$edge]).Trim() } else { '' }
        $where = if ($edge_target) { "at $edge_target" } else { "at its discovered address" }
        if ($edge_target) { $lines.Add("Reaching $edge at $edge_target, the address it reported.") }
        else { $lines.Add("No reported address for $edge; the host driver's discovery chooses one.") }
        $edge_deadline = (Get-Date).AddSeconds($ready_seconds)
        $edge_probe = $null
        do {
            $edge_probe = & $invoke_guest $edge $edge_user 'true' 30 $edge_target
            if ($edge_probe.success) { break }
            Start-Sleep -Seconds $poll_seconds
        } while ((Get-Date) -lt $edge_deadline)
        if (-not $edge_probe.success) {
            return (& $fail "$edge did not answer SSH $where within ${ready_seconds}s (exit $($edge_probe.exit_code)): $($edge_probe.output)" -vm_name $edge -Address $edge_target -probe_failure $edge_probe)
        }
        $done = $null
        foreach ($attempt in 1..3) {
            $done = & $invoke_guest $edge $edge_user $authorize 120 $edge_target
            if ($done.success) { break }
            if ($attempt -lt 3) { Start-Sleep -Seconds $poll_seconds }
        }
        if (-not $done.success) { return (& $fail "could not authorize the demo key on $edge $where (exit $($done.exit_code)): $($done.output)" -vm_name $edge -Address $edge_target) }
        $lines.Add("$edge now trusts $fingerprint (any earlier amisad-demo entry replaced).")
    }

    # --- REGION: Verify core-to-edge login
    foreach ($edge in $edge_vm) {
        $address = if ($edge_address.ContainsKey($edge)) { [string]$edge_address[$edge] }
                   elseif (Get-Command Get-VMIP -ErrorAction SilentlyContinue) { [string](Get-VMIP -vm_name $edge) }
                   else { '' }
        if ([string]::IsNullOrWhiteSpace($address)) {
            $lines.Add("Skipped the login check for ${edge}: no address is known for it yet.")
            continue
        }
        $login = Get-AmisAdEdgeLoginCommand -edge_user "$edge-admin" -edge_address $address.Trim()
        $proved = $null
        foreach ($attempt in 1..6) {
            $proved = & $invoke_guest $core_vm $core_user $login 60
            if ($proved.success) { break }
            if ($attempt -lt 6) { Start-Sleep -Seconds $poll_seconds }
        }
        if (-not $proved.success) {
            return (& $fail "$core_vm cannot log in to $edge at $address with the demo key (exit $($proved.exit_code)): $($proved.output)" -vm_name $edge -Address $address.Trim())
        }
        $lines.Add("$core_vm logs in to $edge at $address with the demo key.")
    }

    return [pscustomobject]@{ Ok = $true; Lines = [string[]]$lines; Fingerprint = $fingerprint; Reason = '' }
}

Export-ModuleMember -Function Invoke-AmisAdScript, Invoke-AmisAdStage, Invoke-AmisAdCleanup,
    Get-AmisAdStorageAdmission,
    Remove-InstallMedia, Set-EdgeVMRam, Start-AmisAdVM, Start-AmisAdEdge, Get-AmisAdEdgeFailure, Write-AmisAdLabFailure, Save-AmisAdControlSnapshot,
    Save-AmisAdEdgeAddressEvidence,
    ConvertTo-AmisAdDemoPublicKey, Get-AmisAdKeyFingerprint, Get-AmisAdAuthorizeKeyCommand,
    Get-AmisAdEdgeLoginCommand, Sync-AmisAdDemoKey
