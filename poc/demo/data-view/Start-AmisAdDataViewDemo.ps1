<#PSScriptInfo
.VERSION 2026.12.25
.GUID 42c2b555-847e-4c19-aa8b-30f1de83053b
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
.TAGS amisad poc demo data view serve
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

# AmisAd data-view demo server (host-side): serves both synchronized browser
# windows and the deck, and proxies browser calls to the lab. Full behavior,
# including the journal and vault password gating:
# README.md#how-it-works
[CmdletBinding()]
param(
    [int]$port = 8092,
    [string]$yuruna_root,
    [string]$core_ip = '',
    [string]$edge_aip = '',
    [string]$edge_bip = '',
    # 'any' (default) for every interface, 'localhost' for this machine only,
    # or one hostname/IP to bind a single NIC.
    [string]$bind_address = 'any',
    [switch]$share_persona_passwords,
    # Skip the inbound-port firewall rule (and, on Windows, the http.sys
    # reservation) when the port is already open or policy forbids it.
    [switch]$skip_firewall
)
$ErrorActionPreference = 'Stop'
$demo_root = $PSScriptRoot
# Forward slashes in every framework-relative path: a literal '..\components\art'
# is one filename containing backslashes on Linux/macOS, and a 'c:\...' root is
# read as a PSDrive name there ("Cannot find drive").
$art_root = [IO.Path]::GetFullPath((Join-Path $demo_root '../../components/art'))
Import-Module ([IO.Path]::GetFullPath((Join-Path $demo_root '../AmisAd.DemoHost.psm1'))) -Force

# Resolve-YurunaRoot finds the framework checkout from the explicit parameter,
# then YURUNA_ROOT, then the workspace of this project. Initialize-AmisAdHost
# imports the host driver. Thus the unqualified Get-VMIP and Get-VMState below
# use the hypervisor of this host.
. ([IO.Path]::GetFullPath((Join-Path $demo_root '../../../test/Import-AmisAdHostHelper.ps1')))
try {
    $yuruna_root = Resolve-YurunaRoot -Explicit $yuruna_root
} catch {
    # Not fatal: both windows, the deck and the proxy all work without the
    # framework. Only the vault passwords, the VM power states and the
    # IP address file fallback need it.
    Write-Warning "$($_.Exception.Message) Persona passwords will show as unavailable."
    $yuruna_root = ''
}
if ($yuruna_root) {
    try { $null = Initialize-AmisAdHost -yuruna_root $yuruna_root }
    catch { Write-Warning "Host driver unavailable ($($_.Exception.Message)); VM IPs fall back to the IP address files." }
}

$vm_names = 'amisad-core', 'amisad-edge-a', 'amisad-edge-b'

# VM IP resolution: explicit param -> the host driver's guest report -> the
# host service's IP address file (the edges' boot-time IP reporter posts
# <hostname>.ip.txt there).
if (-not $core_ip) { $core_ip = Resolve-DemoVMIP -Name 'amisad-core' -yuruna_root $yuruna_root }
if (-not $edge_aip) { $edge_aip = Resolve-DemoVMIP -Name 'amisad-edge-a' -yuruna_root $yuruna_root }
if (-not $edge_bip) { $edge_bip = Resolve-DemoVMIP -Name 'amisad-edge-b' -yuruna_root $yuruna_root }

# Power state comes from the host driver contract, which reports the same four
# values (absent/stopped/running/unknown) on KVM, Hyper-V and UTM - so the VM
# cards stay hypervisor-portable. Cached briefly because the browser polls it
# and the IP fallback chain can be slow when a guest has no lease.
$script:vm_cache = $null
$script:vm_cache_at = [DateTime]::MinValue
# --- REGION: Get-VMReport
function Get-VMReport {
    if ($script:vm_cache -and ((Get-Date) - $script:vm_cache_at).TotalSeconds -lt 5) {
        return $script:vm_cache
    }
    $have_state = [bool](Get-Command -Name 'Get-VMState' -ErrorAction SilentlyContinue)
    $ips = @{ 'amisad-core' = $core_ip; 'amisad-edge-a' = $edge_aip; 'amisad-edge-b' = $edge_bip }
    $list = foreach ($n in $vm_names) {
        $vm_state = 'unknown'
        if ($have_state) {
            try { $vm_state = [string](Get-VMState -vm_name $n) }
            catch { $vm_state = 'unknown' }
        }
        [ordered]@{ name = $n; state = $vm_state; ip = [string]$ips[$n] }
    }
    $script:vm_cache = @($list)
    $script:vm_cache_at = Get-Date
    return $script:vm_cache
}

# --- REGION: Get-ActorPseudonym
# The coordinator derives a buyer's pseudonymous subject as
# sha256("<actor>|<class>|subject") truncated to 16 hex chars. Computing it
# here rather than in the browser keeps the Data window working over plain http
# on a LAN address, where WebCrypto is unavailable outside a secure context.
function Get-ActorPseudonym([string]$actor) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$actor|person|subject"))
        $hex = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        return $hex.Substring(0, 16)
    } finally { $sha.Dispose() }
}

# Persona passwords come from the same vault the deploy chain rendered into
# chpasswd. After a green end-to-end run every entry exists, so Get-Password is
# a pure read here; a missing entry would mean the VM account never got that
# password either.
$persona_users = 'maya', 'elena', 'tom', 'marcel', 'kai', 'priya', 'ingrid', 'dana', 'alex', 'sam', 'pat'
# See https://yuruna.link/42010605-0009
$script:journal = [System.Collections.Generic.List[object]]::new()
$script:journal_seq = 0

$mime = @{
    '.html' = 'text/html; charset=utf-8'
    '.js'   = 'text/javascript; charset=utf-8'
    '.css'  = 'text/css; charset=utf-8'
    '.json' = 'application/json'
    '.svg'  = 'image/svg+xml'
    '.png'  = 'image/png'
    '.md'   = 'text/plain; charset=utf-8'
    '.ico'  = 'image/x-icon'
}
# A connection gets 3 s of its own, which tells an address that answers
# nothing apart from a slow reply. Every request's deadline is its own token in
# Invoke-DemoProxyRequest, so the client itself never times out: a timeout in a failure
# can then only be the connect timeout.
$proxy_handler = [System.Net.Http.SocketsHttpHandler]::new()
$proxy_handler.ConnectTimeout = [TimeSpan]::FromSeconds(3)
$http = [System.Net.Http.HttpClient]::new($proxy_handler)
$http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
# VM address -> the time (UTC) before which Invoke-DemoProxyRequest answers 502 for it
# without dialing.
$proxy_down_until = @{}

# --- REGION: Read-RequestBody
function Read-RequestBody($request) {
    if (-not $request.HasEntityBody) { return '' }
    $reader = [IO.StreamReader]::new($request.InputStream, $request.ContentEncoding)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

# --- REGION: Invoke-DemoProxyRequest
# Forward one browser request to a lab endpoint, body and method intact, and
# relay the upstream status and body verbatim, non-2xx included.
# See poc/demo/data-view/README.md, "How it works".
function Invoke-DemoProxyRequest($request, $response, [string]$target_base, [string]$rest) {
    $uri = $target_base + $rest + $request.Url.Query
    $vm = ([Uri]$target_base).Host
    $quiet_until = $proxy_down_until[$vm]
    if ($quiet_until -and $quiet_until -gt [DateTime]::UtcNow) {
        Write-DemoJsonResponse -Response $response -Status 502 -Object @{
            error = "$vm did not answer a connection attempt; asking again after $($quiet_until.ToLocalTime().ToString('HH:mm:ss'))"
            target = $uri
        }
        return
    }
    $msg = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($request.HttpMethod), $uri)
    $up = $null
    $cts = $null
    try {
        $body = Read-RequestBody $request
        if ($body) {
            $msg.Content = [System.Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, 'application/json')
        }
        $deadline = if ($request.HttpMethod -eq 'GET') { 8 } else { 30 }
        $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds($deadline))
        $up = $http.SendAsync($msg, $cts.Token).GetAwaiter().GetResult()
        $text = $up.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $ct = if ($up.Content.Headers.ContentType) { $up.Content.Headers.ContentType.ToString() } else { 'application/json' }
        $response.Headers['Cache-Control'] = 'no-store'
        $bytes = [Text.Encoding]::UTF8.GetBytes($text)
        Write-DemoResponse -Response $response -Status ([int]$up.StatusCode) -Bytes $bytes -content_type $ct
    } catch {
        for ($cause = $_.Exception; $cause; $cause = $cause.InnerException) {
            if ($cause -is [TimeoutException] -or ($cause -is [System.Net.Sockets.SocketException] -and
                    $cause.SocketErrorCode -in 'HostUnreachable', 'HostDown', 'NetworkUnreachable', 'timed_out')) {
                $proxy_down_until[$vm] = [DateTime]::UtcNow.AddSeconds(30)
                break
            }
        }
        Write-DemoJsonResponse -Response $response -Status 502 -Object @{ error = $_.Exception.Message; target = $uri }
    } finally {
        if ($cts) { $cts.Dispose() }
        if ($up) { $up.Dispose() }
        $msg.Dispose()
    }
}

# --- REGION: Send-DemoStaticFile
# '' serves the Actions window and '/data' the Data window; both are ordinary
# files under ui/, so everything else resolves as a normal static path.
function Send-DemoStaticFile($response, [string]$url_path) {
    $rel = $url_path.TrimStart('/')
    if ($rel -eq '') { $rel = 'ui/actions.html' }
    elseif ($rel -eq 'data') { $rel = 'ui/data.html' }
    # common/ is the scenario script both demos run, beside this demo's folder.
    if ($rel -like 'art/*') { $root = $art_root; $rel = $rel.Substring(4) }
    elseif ($rel -like 'common/*') { $root = [IO.Path]::GetFullPath((Join-Path $demo_root '../common')); $rel = $rel.Substring(7) }
    else { $root = $demo_root }
    $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
    # Compare against the root plus a separator: a bare prefix would also admit
    # a sibling whose name starts with the root's (common-x beside common).
    $inside = [IO.Path]::GetFullPath($root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) +
        [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($inside, [StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $full -PathType Leaf)) {
        Write-DemoJsonResponse -Response $response -Status 404 -Object @{ error = "not found: $url_path" }
        return
    }
    $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
    $type = if ($mime.Contains($ext)) { $mime[$ext] } else { 'application/octet-stream' }
    Write-DemoResponse -Response $response -Status 200 -Bytes ([IO.File]::ReadAllBytes($full)) -content_type $type
}

$serves_network = $bind_address -ne 'localhost'
if ($serves_network -and -not $skip_firewall) {
    $null = Add-DemoFirewallRule -Port $port -rule_name "AmisAd data-view demo ($port)"
}
$listener = New-DemoListener -Port $port -bind_address $bind_address

# Lead with the address someone can actually type on another machine: a
# localhost URL is unusable on a projector or read out to a person holding a
# tablet.
$host_ip = if ($serves_network) { Get-DemoHostAddress } else { 'localhost' }
$base = "http://${host_ip}:$port"
Write-Information 'AmisAd data-view demo' -InformationAction Continue
Write-Information "  actions: $base/     data: $base/data     slides: $base/slides.html" -InformationAction Continue
if ($serves_network) {
    $others = @(Get-DemoHostIPv4Address | Where-Object { $_ -ne $host_ip })
    if ($others) {
        Write-Information "  also on: $(($others | ForEach-Object { "http://${_}:$port/" }) -join '  ')" -InformationAction Continue
    }
    Write-Information "  on this machine: http://localhost:$port/" -InformationAction Continue
} else {
    Write-Information '  loopback only - drop -bind_address localhost to serve the network.' -InformationAction Continue
}
if ($serves_network -and $share_persona_passwords) {
    Write-Warning "-share_persona_passwords: the vault passwords on /api/personas are served in the clear to ANY machine that can reach port $port."
}
Write-Information "Topology: core=$(if ($core_ip) { $core_ip } else { '<unresolved>' })  edge-a=$(if ($edge_aip) { $edge_aip } else { '<unresolved>' })  edge-b=$(if ($edge_bip) { $edge_bip } else { '<unresolved>' })" -InformationAction Continue
Write-Information "Framework: $(if ($yuruna_root) { $yuruna_root } else { '<not located>' })" -InformationAction Continue
if (-not $core_ip) {
    Write-Warning 'amisad-core IP not resolved (host driver and IP address file both empty) - pass -core_ip; API calls will fail until then.'
}
$key_stop = Enable-DemoStopKey
Write-Information $(if ($key_stop) { 'Press Ctrl+C, End or Q to stop.' } else { 'Press Ctrl+C to stop.' }) -InformationAction Continue
try {
    # GetContextAsync rather than GetContext: a thread parked in the blocking
    # call cannot be interrupted, which is what makes a naive listener
    # stoppable only by killing the terminal. Polling the task leaves room to
    # notice a stop key - and lets PowerShell act on a real Ctrl+C - between
    # requests.
    $pending = $listener.GetContextAsync()
    while ($listener.IsListening) {
        if ($key_stop -and (Test-DemoStopKey)) {
            Write-Information 'Stopping.' -InformationAction Continue
            break
        }
        try {
            if (-not $pending.Wait(250)) { continue }
        } catch {
            break   # the listener was stopped underneath us
        }
        $ctx = $pending.Result
        $pending = $listener.GetContextAsync()
        $req = $ctx.Request
        $res = $ctx.Response
        try {
            $path = $req.Url.AbsolutePath
            if (-not (Test-DemoRequestHost -Request $req -bind_address $bind_address)) {
                Write-DemoJsonResponse -Response $res -Status 421 -Object @{ error = 'this demo answers only to its own host names' }
            } elseif ($req.HttpMethod -notin @('GET', 'HEAD') -and -not (Test-DemoSameOrigin -Request $req)) {
                Write-DemoJsonResponse -Response $res -Status 403 -Object @{ error = 'a page from another origin cannot change demo state' }
            } elseif ($path -eq '/api/personas') {
                if ($share_persona_passwords -or (Test-DemoLoopbackClient $req)) {
                    Write-DemoJsonResponse -Response $res -Status 200 -Object (Get-DemoPersonaSecret -yuruna_root $yuruna_root -Usernames $persona_users)
                } else {
                    Write-DemoJsonResponse -Response $res -Status 200 -Object @($persona_users | ForEach-Object {
                        [ordered]@{ username = $_; password = '<withheld: remote viewer>' } })
                }
            } elseif ($path -eq '/api/topology') {
                Write-DemoJsonResponse -Response $res -Status 200 -Object ([ordered]@{ core = $core_ip; edge_a = $edge_aip; edge_b = $edge_bip })
            } elseif ($path -eq '/api/vms') {
                Write-DemoJsonResponse -Response $res -Status 200 -Object (Get-VMReport)
            } elseif ($path -eq '/api/subjects') {
                Write-DemoJsonResponse -Response $res -Status 200 -Object ([ordered]@{ maya = (Get-ActorPseudonym 'maya'); pat = (Get-ActorPseudonym 'pat') })
            } elseif ($path -eq '/api/journal/reset' -and $req.HttpMethod -ne 'POST') {
                Write-DemoJsonResponse -Response $res -Status 405 -Object @{ error = 'reset the journal with POST' }
            } elseif ($path -eq '/api/journal/reset') {
                # The sequence keeps climbing so a client that missed the reset
                # still sees its cursor overtaken rather than silently reused.
                $script:journal.Clear()
                $seq = ++$script:journal_seq
                $entry = [ordered]@{
                    kind = 'reset'
                    seq  = $seq
                    ts   = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                }
                $script:journal.Add([pscustomobject]$entry)
                Write-DemoJsonResponse -Response $res -Status 200 -Object @{ ok = $true; seq = $seq }
            } elseif ($path -eq '/api/journal') {
                if ($req.HttpMethod -eq 'POST') {
                    $raw = Read-RequestBody $req
                    $obj = $null
                    try { $obj = $raw | ConvertFrom-Json } catch { $obj = $null }
                    if ($null -eq $obj) {
                        Write-DemoJsonResponse -Response $res -Status 400 -Object @{ error = 'journal event must be a JSON object' }
                    } else {
                        $seq = ++$script:journal_seq
                        $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                        $obj | Add-Member -NotePropertyName 'seq' -NotePropertyValue $seq -Force
                        $obj | Add-Member -NotePropertyName 'ts' -NotePropertyValue $ts -Force
                        $script:journal.Add($obj)
                        Write-DemoJsonResponse -Response $res -Status 201 -Object @{ seq = $seq; ts = $ts }
                    }
                } else {
                    $since = 0
                    $since_raw = $req.QueryString['since']
                    if ($since_raw) { [void][int]::TryParse($since_raw, [ref]$since) }
                    $events = @($script:journal | Where-Object { $_.seq -gt $since })
                    Write-DemoJsonResponse -Response $res -Status 200 -Depth 12 -Object ([ordered]@{ latest = $script:journal_seq; events = $events })
                }
            } elseif ($path -match '^/api/core/(3008[0-9])(/.*)$') {
                # Only the ten service NodePorts the deploy step exposes; any other
                # port of amisad-core (SSH, PostgreSQL, NATS monitoring) is not
                # proxied: its path falls through to the static files, which answer 404.
                if ($core_ip) { Invoke-DemoProxyRequest -Request $req -Response $res -target_base "http://${core_ip}:$($Matches[1])" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = 'amisad-core IP unresolved; restart with -core_ip <ip>' } }
            } elseif ($path -match '^/api/(edge-a|edge-b)(/.*)$') {
                $ip = if ($Matches[1] -eq 'edge-a') { $edge_aip } else { $edge_bip }
                if ($ip) { Invoke-DemoProxyRequest -Request $req -Response $res -target_base "http://${ip}:8080" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = "$($Matches[1]) IP unresolved; restart with -Edge$(($Matches[1][5]).ToString().ToUpper())IP <ip>" } }
            } else {
                Send-DemoStaticFile -Response $res -url_path $path
            }
        } catch {
            # Best effort: a handler that already wrote (or closed) the response
            # stream makes this second write throw, and losing the 500 must not
            # take the listener loop down with it.
            $failure = $_.Exception.Message
            try { Write-DemoJsonResponse -Response $res -Status 500 -Object @{ error = $failure } }
            catch { Write-Verbose "500 for $($req.Url.AbsolutePath) could not be sent: $($_.Exception.Message)" }
            Write-Warning "$($req.HttpMethod) $($req.Url.AbsolutePath) failed: $failure"
        }
    }
} finally {
    Disable-DemoStopKey
    $listener.Stop()
    $listener.Close()
    $http.Dispose()
    Write-Information 'AmisAd data-view demo stopped.' -InformationAction Continue
}
