<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42c943f7-5e9b-4ffc-b5f2-bdac82550e11
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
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
        Address to use INSTEAD of discovery, or '' to discover.
    .OUTPUTS
        [hashtable] @{ Address [string] ('' when nothing answered);
                       Lines [string[]] (the caller prints them verbatim);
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
    $result = @{ Address = ''; Lines = @(); Failures = $failures }

    $module = Join-Path $yuruna_root 'framework/runner/extension/stash-service/default.psm1'
    Import-Module $module -Force -Global -DisableNameChecking -ErrorAction Stop
    if (-not (Get-Command Test-StashServiceHost -ErrorAction SilentlyContinue) -or
        -not (Get-Command Publish-StashServiceHost -ErrorAction SilentlyContinue)) {
        $lines.Add("The stash-service extension at $module has no reachability/publish verbs; the preflight cannot verify a stash.")
        Write-Warning $lines[-1]
        $failures.Add(@{ area = 'stash-service'; address = ''; endpoint = ''; outcome = 'extension-unavailable'
            detail = 'The stash-service extension has no reachability/publish verbs'; attempt = 0 })
        $result.Lines = $lines.ToArray()
        $result.Failures = $failures.ToArray()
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
        # Nothing to retry: a missing framework verb is not a transient state,
        # and sleeping through the window would only delay the same answer.
        Write-Warning "The framework at $yuruna_root has no Get-ExtensionHostAddress, so nothing can discover a stash service. Upgrade the framework checkout, or pin an address with `$env:YURUNA_STASH_SERVICE_HOST."
        $attempt_count = 1
    }

    for ($attempt = 1; $attempt -le $attempt_count; $attempt++) {
        $candidates = [System.Collections.Generic.List[hashtable]]::new()
        $discovery_error = ''
        if (-not [string]::IsNullOrWhiteSpace($stash_service_host)) {
            $candidates.Add(@{ Address = $stash_service_host.Trim(); Source = 'pinned' })
        } elseif (-not [string]::IsNullOrWhiteSpace($env:YURUNA_STASH_SERVICE_HOST)) {
            $candidates.Add(@{ Address = $env:YURUNA_STASH_SERVICE_HOST.Trim(); Source = '$env:YURUNA_STASH_SERVICE_HOST' })
        } elseif ($can_discover) {
            # @(): a single discovered address unrolls to a scalar string, and
            # iterating THAT walks its characters.
            $discovered = @()
            try { $discovered = @(Get-ExtensionHostAddress -extension_area 'stash-service') } catch {
                $discovery_error = $_.Exception.Message
                Write-Verbose "Get-ExtensionHostAddress stash-service: $discovery_error"
            }
            foreach ($address in $discovered) {
                $candidates.Add(@{ Address = $address; Source = 'discovered (this host, or the pool)' })
            }
        }

        foreach ($candidate in $candidates) {
            if (Test-StashServiceHost -Address $candidate.Address) {
                $lines.Add(("  [PASS] {0} ({1}) answered /healthz" -f $candidate.Address, $candidate.Source))
                $null = Publish-StashServiceHost -Address $candidate.Address
                $lines.Add("Stash service: $($candidate.Address) -- published for this cycle.")
                $result.Address = $candidate.Address
                $result.Lines = $lines.ToArray()
                $result.Failures = $failures.ToArray()
                return $result
            }
            $lines.Add(("  [FAIL] {0} ({1}) did not answer /healthz" -f $candidate.Address, $candidate.Source))
            $authority = [string]$candidate.Address
            if ($authority.Contains(':') -and -not $authority.StartsWith('[') -and ($authority -split ':').Count -gt 2) {
                $authority = "[$authority]"
            }
            $failures.Add(@{ area = 'stash-service'; address = [string]$candidate.Address
                endpoint = "http://$authority/healthz"; source = [string]$candidate.Source
                outcome = 'unreachable'; detail = 'No HTTP 200 from /healthz'; attempt = $attempt })
        }
        if ($candidates.Count -eq 0) {
            # "found none" covers two very different situations and the operator
            # acts differently on each: a pool that answered and knows no stash
            # is a registration problem, one that could not be reached at all is
            # this host's link. Name whichever it was.
            $why = ''
            $pool_outcome = @{ Outcome = 'discovery-unavailable'; Detail = 'No pool lookup outcome available'; Uri = '' }
            if ($discovery_error) {
                $pool_outcome = @{ Outcome = 'discovery-error'; Detail = $discovery_error; Uri = '' }
                $why = ' [discovery-error: ' + $discovery_error + ']'
            } elseif (Get-Command Get-ExtensionHostLastOutcome -ErrorAction SilentlyContinue) {
                $lookup_outcome = Get-ExtensionHostLastOutcome
                if ($lookup_outcome.Area -eq 'stash-service') { $pool_outcome = $lookup_outcome }
                $why = ' [pool: ' + $pool_outcome.Outcome
                if ($pool_outcome.Detail) { $why += ' -- ' + $pool_outcome.Detail }
                $why += ']'
            } elseif (Get-Command Get-PoolExtensionHostLastOutcome -ErrorAction SilentlyContinue) {
                $pool_outcome = Get-PoolExtensionHostLastOutcome
                $why = ' [pool: ' + $pool_outcome.Outcome
                if ($pool_outcome.Detail) { $why += ' -- ' + $pool_outcome.Detail }
                $why += ']'
            }
            $lines.Add('  [FAIL] no candidate at all: nothing pinned, and discovery (this host, the pool) found none.' + $why)
            $failures.Add(@{ area = 'stash-service'; address = ''; endpoint = [string]$pool_outcome.Uri
                source = 'discovery'; outcome = [string]$pool_outcome.Outcome; detail = [string]$pool_outcome.Detail
                attempt = $attempt })
        }

        if ($attempt -lt $attempt_count) {
            $delay = $retry_delay_seconds[$attempt - 1]
            $lines.Add(("  .. nothing answered; re-asking in {0}s (attempt {1} of {2})." -f $delay, ($attempt + 1), $attempt_count))
            Start-Sleep -Seconds $delay
        }
    }
    # Nothing answered: clear any address a previous cycle left behind so the
    # sequences cannot resolve one this cycle never confirmed.
    $null = Publish-StashServiceHost -Address ''
    $result.Lines = $lines.ToArray()
    $result.Failures = $failures.ToArray()
    return $result
}

# --- REGION: Write-AmisAdStashFailure
function Write-AmisAdStashFailure {
    <#
    .SYNOPSIS
        Preserve a failed stash preflight as a classified cycle dependency failure.
    .PARAMETER yuruna_root
        Framework checkout providing the shared failure record writer.
    .PARAMETER Result
        Failed Resolve-StashService result, including discovery and health evidence.
    .PARAMETER host_platform
        Detected host platform for the failure record.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes diagnostic evidence for a preflight that has already failed; no lab resource is modified.')]
    param(
        [Parameter(Mandatory)][string]$yuruna_root,
        [Parameter(Mandatory)][hashtable]$result,
        [Parameter(Mandatory)][string]$host_platform
    )
    if ($result.Address -or [string]::IsNullOrWhiteSpace($env:YURUNA_LOG_DIR)) { return }
    try {
        # Host actions run in a child process, so the parent's loaded builders
        # are not inherited even though its log directory is.
        foreach ($module_name in 'Test.SequenceFailureState.psm1', 'Test.StateFile.psm1', 'Test.InnerRunner.psm1') {
            Import-Module (Join-Path $yuruna_root "framework/runner/modules/$module_name") -Global -DisableNameChecking -ErrorAction Stop
        }
        $message = if ($result.Failures.Count -gt 0) {
            $last = $result.Failures[-1]
            "$($last.area): $($last.outcome) -- $($last.detail)"
        } else { $result.Lines -join [Environment]::NewLine }
        Write-CycleInfraFailure -Stage 'Resolve-StashService' -failure_class 'lab_dependency_down' -Severity 'hard' `
            -guest_key '(orchestration)' -error_message $message -host_platform $host_platform -dependency_failures @($result.Failures)
    } catch {
        Write-Verbose "Write-AmisAdStashFailure: $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Resolve-StashService, Write-AmisAdStashFailure
