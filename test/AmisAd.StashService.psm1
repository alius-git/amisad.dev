<#PSScriptInfo
.VERSION 2027.01.02
.GUID 42c943f7-5e9b-4ffc-b5f2-bdac82550e11
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc lab stash discovery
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
    Stash service preflight shared by the AmisAd entry points that build the
    topology (test/Initialize-AmisAdLab.ps1, poc/build/Invoke-AmisAdScenarioSuite.ps1).
.DESCRIPTION
    See https://yuruna.link/42010605-00ae.
#>

Set-StrictMode -Version Latest

# --- REGION: Resolve-StashService
function Resolve-StashService {
    <#
    .SYNOPSIS
        Find the stash service, verify it answers, and publish the address for
        the rest of the cycle to resolve without re-probing.
    .DESCRIPTION
        See https://yuruna.link/42010605-00ad.
    .PARAMETER yuruna_root
        Yuruna framework checkout supplying the stash extension and the
        extension-host lookup.
    .PARAMETER stash_service_host
        Address to use without discovery, or '' for discovery.
    .OUTPUTS
        [hashtable] @{ Address [string] ('' if there was no answer),
                       Lines [string[]] (the caller prints them without changes),
                       Failures [hashtable[]] (service/discovery evidence) }
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [AllowEmptyString()][string]$stash_service_host = ''
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $failures = [System.Collections.Generic.List[hashtable]]::new()
    $result = @{ address = ''; lines = @(); failures = $failures }

    $module = Join-Path $yuruna_root 'framework/runner/extension/stash-service/default.psm1'
    Import-Module $module -Force -Global -DisableNameChecking -ErrorAction Stop
    if (-not (Get-Command Test-StashServiceHost -ErrorAction SilentlyContinue) -or
        -not (Get-Command Publish-StashServiceHost -ErrorAction SilentlyContinue)) {
        $lines.Add("The stash-service extension at $module has no reachability/publish verbs, thus the preflight cannot examine a stash.")
        Write-Warning $lines[-1]
        $failures.Add(@{ area = 'stash-service'; address = ''; endpoint = ''; outcome = 'extension-unavailable'
            detail = 'The stash-service extension has no reachability/publish verbs'; attempt = 0 })
        $result.lines = $lines.ToArray()
        $result.failures = $failures.ToArray()
        return $result
    }
    # The framework's extension-host lookup: with no address of our own, this is
    # how an unpinned pass finds a stash at all.
    $extension_module = Join-Path $yuruna_root 'framework/runner/modules/Test.Extension.psm1'
    if (Test-Path -LiteralPath $extension_module) {
        Import-Module $extension_module -Force -Global -DisableNameChecking -ErrorAction SilentlyContinue
    }

    $lines.Add('== Resolving the stash service ==')

    # See https://yuruna.link/42010605-00ac
    $retry_delay_seconds = @(2, 5, 10)
    $attempt_count = $retry_delay_seconds.Count + 1
    $can_discover = [bool](Get-Command Get-ExtensionHostAddress -ErrorAction SilentlyContinue)
    $has_pin = (-not [string]::IsNullOrWhiteSpace($stash_service_host)) -or
              (-not [string]::IsNullOrWhiteSpace($env:YURUNA_STASH_SERVICE_HOST))
    if (-not $has_pin -and -not $can_discover) {
        # A retry is not useful: a missing framework verb is not a transient
        # condition, and a wait gives only the same answer.
        Write-Warning "The framework at $yuruna_root has no Get-ExtensionHostAddress, thus it cannot discover a stash service. Upgrade the framework checkout, or pin an address with `$env:YURUNA_STASH_SERVICE_HOST."
        $attempt_count = 1
    }

    for ($attempt = 1; $attempt -le $attempt_count; $attempt++) {
        $candidates = [System.Collections.Generic.List[hashtable]]::new()
        $discovery_error = ''
        if (-not [string]::IsNullOrWhiteSpace($stash_service_host)) {
            $candidates.Add(@{ address = $stash_service_host.Trim(); source = 'pinned' })
        } elseif (-not [string]::IsNullOrWhiteSpace($env:YURUNA_STASH_SERVICE_HOST)) {
            $candidates.Add(@{ address = $env:YURUNA_STASH_SERVICE_HOST.Trim(); source = '$env:YURUNA_STASH_SERVICE_HOST' })
        } elseif ($can_discover) {
            # @(): a single discovered address unrolls to a scalar string, and
            # iterating THAT walks its characters.
            $discovered = @()
            try { $discovered = @(Get-ExtensionHostAddress -extension_area 'stash-service') } catch {
                $discovery_error = $_.Exception.Message
                Write-Verbose "Get-ExtensionHostAddress stash-service: $discovery_error"
            }
            foreach ($address in $discovered) {
                $candidates.Add(@{ address = $address; source = 'discovered (this host, or the pool)' })
            }
        }

        foreach ($candidate in $candidates) {
            if (Test-StashServiceHost -Address $candidate.address) {
                $lines.Add(("  [PASS] {0} ({1}) answered /healthz" -f $candidate.address, $candidate.source))
                $null = Publish-StashServiceHost -Address $candidate.address
                $lines.Add("Stash service: $($candidate.address) -- published for this cycle.")
                $result.address = $candidate.address
                $result.lines = $lines.ToArray()
                $result.failures = $failures.ToArray()
                return $result
            }
            $lines.Add(("  [FAIL] {0} ({1}) did not answer /healthz" -f $candidate.address, $candidate.source))
            $authority = [string]$candidate.address
            if ($authority.Contains(':') -and -not $authority.StartsWith('[') -and ($authority -split ':').Count -gt 2) {
                $authority = "[$authority]"
            }
            $failures.Add(@{ area = 'stash-service'; address = [string]$candidate.address
                endpoint = "http://$authority/healthz"; source = [string]$candidate.source
                outcome = 'unreachable'; detail = 'No HTTP 200 from /healthz'; attempt = $attempt })
        }
        if ($candidates.Count -eq 0) {
            # "found none" has two causes with different corrections. If the
            # pool answered but knows no stash, the problem is the registration.
            # If the pool did not answer, it is the link of this host. Show the
            # applicable cause.
            $why = ''
            $pool_outcome = @{ outcome = 'discovery-unavailable'; detail = 'No pool lookup outcome available'; uri = '' }
            if ($discovery_error) {
                $pool_outcome = @{ outcome = 'discovery-error'; detail = $discovery_error; uri = '' }
                $why = ' [discovery-error: ' + $discovery_error + ']'
            } elseif (Get-Command Get-ExtensionHostLastOutcome -ErrorAction SilentlyContinue) {
                $lookup_outcome = Get-ExtensionHostLastOutcome
                if ($lookup_outcome.area -eq 'stash-service') { $pool_outcome = $lookup_outcome }
                $why = ' [pool: ' + $pool_outcome.outcome
                if ($pool_outcome.detail) { $why += ' -- ' + $pool_outcome.detail }
                $why += ']'
            } elseif (Get-Command Get-PoolExtensionHostLastOutcome -ErrorAction SilentlyContinue) {
                $pool_outcome = Get-PoolExtensionHostLastOutcome
                $why = ' [pool: ' + $pool_outcome.outcome
                if ($pool_outcome.detail) { $why += ' -- ' + $pool_outcome.detail }
                $why += ']'
            }
            $lines.Add('  [FAIL] no candidate: no pinned address, and discovery (this host, the pool) found none.' + $why)
            $failures.Add(@{ area = 'stash-service'; address = ''; endpoint = [string]$pool_outcome.uri
                source = 'discovery'; outcome = [string]$pool_outcome.outcome; detail = [string]$pool_outcome.detail
                attempt = $attempt })
        }

        if ($attempt -lt $attempt_count) {
            $delay = $retry_delay_seconds[$attempt - 1]
            $lines.Add(("  .. no address answered, next request in {0}s (attempt {1} of {2})." -f $delay, ($attempt + 1), $attempt_count))
            Start-Sleep -Seconds $delay
        }
    }
    # No service answered. Clear the address of a previous cycle to prevent
    # its use by the sequences.
    $null = Publish-StashServiceHost -Address ''
    $result.lines = $lines.ToArray()
    $result.failures = $failures.ToArray()
    return $result
}

# --- REGION: Write-AmisAdStashFailure
function Write-AmisAdStashFailure {
    <#
    .SYNOPSIS
        Record a stash preflight failure as a classified cycle dependency failure.
    .PARAMETER yuruna_root
        Framework checkout providing the shared failure record writer.
    .PARAMETER Result
        The unsuccessful Resolve-StashService result, with discovery and health
        evidence.
    .PARAMETER host_platform
        Detected host platform for the failure record.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes diagnostic evidence for a failed preflight. It does not change a lab resource.')]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [Parameter(Mandatory)][hashtable]$result,
        [Parameter(Mandatory)][string]$host_platform
    )
    if ($result.address -or [string]::IsNullOrWhiteSpace($env:YURUNA_LOG_DIR)) { return }
    try {
        # Host actions run in a child process. The child gets the log
        # directory of the parent, but not its loaded builders.
        foreach ($module_name in 'Test.SequenceFailureState.psm1', 'Test.StateFile.psm1', 'Test.InnerRunner.psm1') {
            Import-Module (Join-Path $yuruna_root "framework/runner/modules/$module_name") -Global -DisableNameChecking -ErrorAction Stop
        }
        $message = if ($result.failures.Count -gt 0) {
            $last = $result.failures[-1]
            "$($last.area): $($last.outcome) -- $($last.detail)"
        } else { $result.lines -join [Environment]::NewLine }
        Write-CycleInfraFailure -Stage 'Resolve-StashService' -failure_class 'lab_dependency_down' -Severity 'hard' `
            -guest_key '(orchestration)' -error_message $message -host_platform $host_platform -dependency_failures @($result.failures)
    } catch {
        Write-Verbose "Write-AmisAdStashFailure: $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Resolve-StashService, Write-AmisAdStashFailure
