<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42c2b555-847e-4c19-aa8b-30f1de83053b
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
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

# The two windows and the slides use the same server as the proxy for lab
# requests. See read.more.md#how-it-works for the journal and the access to
# passwords.
[CmdletBinding()]
param(
    [int]$port = 8092,
    [string]$yuruna_root,
    [string]$core_ip = '',
    [string]$edge_aip = '',
    [string]$edge_bip = '',
    # 'any' (default) for all network interfaces, 'localhost' for this machine
    # only, or one hostname/IP to bind a single NIC.
    [string]$bind_address = 'any',
    [switch]$share_persona_passwords,
    # Skip the inbound-port firewall rule (and, on Windows, the http.sys
    # reservation) when the port is open or policy forbids it.
    [switch]$skip_firewall
)
$ErrorActionPreference = 'Stop'
$demo_root = $PSScriptRoot
# Use forward slashes in all framework-relative paths. On Linux/macOS, a literal
# '..\components\art' is one filename with backslashes, and a 'c:\...' root reads
# as a PSDrive name ("Cannot find drive").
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
    # Not fatal: the two windows, the deck and the proxy all work without the
    # framework. Only the vault passwords, the VM power states and the IP
    # address file fallback use it.
    Write-Warning "$($_.Exception.Message) Persona passwords will show as unavailable."
    $yuruna_root = ''
}
if ($yuruna_root) {
    try { $null = Initialize-AmisAdHost -yuruna_root $yuruna_root }
    catch { Write-Warning "The host driver is not available ($($_.Exception.Message)). The VM IPs come from the IP address files." }
}

$vm_names = 'amisad-core', 'amisad-edge-a', 'amisad-edge-b'

# VM IP resolution: explicit param -> the host driver's guest report -> the
# host service's IP address file (the edges' boot-time IP reporter posts
# <hostname>.ip.txt there).
if (-not $core_ip) { $core_ip = Resolve-DemoVMIP -Name 'amisad-core' -yuruna_root $yuruna_root }
if (-not $edge_aip) { $edge_aip = Resolve-DemoVMIP -Name 'amisad-edge-a' -yuruna_root $yuruna_root }
if (-not $edge_bip) { $edge_bip = Resolve-DemoVMIP -Name 'amisad-edge-b' -yuruna_root $yuruna_root }

# The power state comes from the host driver contract, which reports the same
# four values (absent/stopped/running/unknown) on KVM, Hyper-V and UTM. Thus
# the VM cards are hypervisor-portable. The cache time is short: the browser
# polls, and the IP fallback chain can be slow if a guest has no lease.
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
# sha256("<actor>|<class>|subject") truncated to 16 hex chars. Calculate it
# here and not in the browser. Then the Data window works with plain http on a
# LAN address, where WebCrypto is unavailable outside a secure context.
function Get-ActorPseudonym([string]$actor) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$actor|person|subject"))
        $hex = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        return $hex.Substring(0, 16)
    } finally { $sha.Dispose() }
}

# Persona passwords come from the vault that the deploy chain rendered into
# chpasswd. After a green end-to-end run, it has all entries, thus Get-Password
# is a pure read here. If an entry is missing, the VM account also did not get
# that password.
$persona_users = 'maya', 'elena', 'tom', 'marcel', 'kai', 'priya', 'ingrid', 'dana', 'alex', 'sam', 'pat'
# See https://yuruna.link/42010605-00d5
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
# A connection has its own limit of 3 s, thus an address without an answer is different
# from a slow reply. Each request's deadline is its own token in
# Invoke-DemoProxyRequest, and the client has no timeout. Thus a timeout in a failure
# can only be the connect timeout.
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
# See poc/demo/data-view/read.more.md, "How it works".
function Invoke-DemoProxyRequest($request, $response, [string]$target_base, [string]$rest) {
    $uri = $target_base + $rest + $request.Url.Query
    $vm = ([Uri]$target_base).Host
    $quiet_until = $proxy_down_until[$vm]
    if ($quiet_until -and $quiet_until -gt [DateTime]::UtcNow) {
        Write-DemoJsonResponse -Response $response -Status 502 -Object @{
            error = "$vm did not answer a connection attempt. The next attempt is after $($quiet_until.ToLocalTime().ToString('HH:mm:ss'))"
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
                    $cause.SocketErrorCode -in 'HostUnreachable', 'HostDown', 'NetworkUnreachable', 'TimedOut')) {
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
# '' serves the Actions window and '/data' the Data window. The two are usual
# files in ui/, thus all other paths resolve as normal static paths.
function Send-DemoStaticFile($response, [string]$url_path) {
    $rel = $url_path.TrimStart('/')
    if ($rel -eq '') { $rel = 'ui/actions.html' }
    elseif ($rel -eq 'data') { $rel = 'ui/data.html' }
    # common/ is the scenario script of the two demos, adjacent to the folder
    # of this demo.
    if ($rel -like 'art/*') { $root = $art_root; $rel = $rel.Substring(4) }
    elseif ($rel -like 'common/*') { $root = [IO.Path]::GetFullPath((Join-Path $demo_root '../common')); $rel = $rel.Substring(7) }
    else { $root = $demo_root }
    $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
    # Compare with the root plus a separator: a bare prefix also admits a
    # sibling whose name starts with that of the root (common-x adjacent to
    # common).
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

# First show the address that a person can type on a different machine. A
# localhost URL is of no use on a projector or to a person with a tablet.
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
    Write-Warning "-share_persona_passwords: the vault passwords on /api/personas are served without encryption to ALL machines that can connect to port $port."
}
Write-Information "Topology: core=$(if ($core_ip) { $core_ip } else { '<unresolved>' })  edge-a=$(if ($edge_aip) { $edge_aip } else { '<unresolved>' })  edge-b=$(if ($edge_bip) { $edge_bip } else { '<unresolved>' })" -InformationAction Continue
Write-Information "Framework: $(if ($yuruna_root) { $yuruna_root } else { '<not located>' })" -InformationAction Continue
if (-not $core_ip) {
    Write-Warning 'amisad-core IP not resolved (the host driver and the IP address file gave no address). Give -core_ip. Without it, API calls are not successful.'
}
$key_stop = Enable-DemoStopKey
Write-Information $(if ($key_stop) { 'Press Ctrl+C, End or Q to stop.' } else { 'Press Ctrl+C to stop.' }) -InformationAction Continue
try {
    # Use GetContextAsync and not GetContext. A thread in the blocking call
    # cannot be interrupted, thus only a killed terminal stops such a
    # listener. A poll of the task lets the loop find a stop key, and lets
    # PowerShell act on Ctrl+C, between requests.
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
                Write-DemoJsonResponse -Response $res -Status 421 -Object @{ error = 'this demo answers only to its hostnames' }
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
                # The sequence continues to increase. Thus a client that missed
                # the reset sees a sequence above its cursor, and not the same
                # number again.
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
                # Only the ten service NodePorts that the deploy step exposes. Other
                # ports of amisad-core (SSH, PostgreSQL, NATS monitoring) are not
                # proxied. Their paths go to the static files, which answer 404.
                if ($core_ip) { Invoke-DemoProxyRequest -Request $req -Response $res -target_base "http://${core_ip}:$($Matches[1])" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = 'The IP address of amisad-core is unknown. Start the server again with -core_ip <ip>.' } }
            } elseif ($path -match '^/api/(edge-a|edge-b)(/.*)$') {
                $ip = if ($Matches[1] -eq 'edge-a') { $edge_aip } else { $edge_bip }
                if ($ip) { Invoke-DemoProxyRequest -Request $req -Response $res -target_base "http://${ip}:8080" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = "The IP address of $($Matches[1]) is unknown. Start the server again with -edge_$($Matches[1][5])ip <ip>." } }
            } else {
                Send-DemoStaticFile -Response $res -url_path $path
            }
        } catch {
            # This second write throws if the handler wrote (or closed) the
            # response stream before. The loss of the 500 must not stop the
            # listener loop.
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
