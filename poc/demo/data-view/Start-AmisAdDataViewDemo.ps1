<#PSScriptInfo
.VERSION 2026.12.20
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
param(
    [int]$Port = 8092,
    [string]$YurunaRoot,
    [string]$CoreIP = '',
    [string]$EdgeAIP = '',
    [string]$EdgeBIP = '',
    # 'any' (default) for every interface, 'localhost' for this machine only,
    # or one hostname/IP to bind a single NIC.
    [string]$BindAddress = 'any',
    [switch]$SharePersonaPasswords,
    # Skip the inbound-port firewall rule (and, on Windows, the http.sys
    # reservation) when the port is already open or policy forbids it.
    [switch]$SkipFirewall
)
$ErrorActionPreference = 'Stop'
$demoRoot = $PSScriptRoot
# Forward slashes in every framework-relative path: a literal '..\components\art'
# is one filename containing backslashes on Linux/macOS, and a 'c:\...' root is
# read as a PSDrive name there ("Cannot find drive").
$artRoot = [IO.Path]::GetFullPath((Join-Path $demoRoot '../../components/art'))
Import-Module ([IO.Path]::GetFullPath((Join-Path $demoRoot '../AmisAd.DemoHost.psm1'))) -Force

# Resolve-YurunaRoot discovers the framework checkout (explicit param ->
# YURUNA_ROOT -> YURUNA_CONFIG_PATH -> the clone layout -> a per-platform
# conventional path); Initialize-AmisAdHost imports the host driver so the
# unqualified Get-VMIP and Get-VMState below reach whichever hypervisor runs.
. ([IO.Path]::GetFullPath((Join-Path $demoRoot '../../../test/Import-AmisAdHostHelper.ps1')))
try {
    $YurunaRoot = Resolve-YurunaRoot -Explicit $YurunaRoot
} catch {
    # Not fatal: both windows, the deck and the proxy all work without the
    # framework. Only the vault passwords, the VM power states and the
    # IP address file fallback need it.
    Write-Warning "$($_.Exception.Message) Persona passwords will show as unavailable."
    $YurunaRoot = ''
}
if ($YurunaRoot) {
    try { $null = Initialize-AmisAdHost -YurunaRoot $YurunaRoot }
    catch { Write-Warning "Host driver unavailable ($($_.Exception.Message)); VM IPs fall back to the IP address files." }
}

$vmNames = 'amisad-core', 'amisad-edge-a', 'amisad-edge-b'

# VM IP resolution: explicit param -> the host driver's guest report -> the
# host service's IP address file (the edges' boot-time IP reporter posts
# <hostname>.ip.txt there).
if (-not $CoreIP) { $CoreIP = Resolve-DemoVMIP -Name 'amisad-core' -YurunaRoot $YurunaRoot }
if (-not $EdgeAIP) { $EdgeAIP = Resolve-DemoVMIP -Name 'amisad-edge-a' -YurunaRoot $YurunaRoot }
if (-not $EdgeBIP) { $EdgeBIP = Resolve-DemoVMIP -Name 'amisad-edge-b' -YurunaRoot $YurunaRoot }

# Power state comes from the host driver contract, which reports the same four
# values (absent/stopped/running/unknown) on KVM, Hyper-V and UTM - so the VM
# cards stay hypervisor-portable. Cached briefly because the browser polls it
# and the IP fallback chain can be slow when a guest has no lease.
$script:vmCache = $null
$script:vmCacheAt = [DateTime]::MinValue
# --- REGION: Get-VMReport
function Get-VMReport {
    if ($script:vmCache -and ((Get-Date) - $script:vmCacheAt).TotalSeconds -lt 5) {
        return $script:vmCache
    }
    $haveState = [bool](Get-Command -Name 'Get-VMState' -ErrorAction SilentlyContinue)
    $ips = @{ 'amisad-core' = $CoreIP; 'amisad-edge-a' = $EdgeAIP; 'amisad-edge-b' = $EdgeBIP }
    $list = foreach ($n in $vmNames) {
        $vmState = 'unknown'
        if ($haveState) {
            try { $vmState = [string](Get-VMState -VMName $n) }
            catch { $vmState = 'unknown' }
        }
        [ordered]@{ name = $n; state = $vmState; ip = [string]$ips[$n] }
    }
    $script:vmCache = @($list)
    $script:vmCacheAt = Get-Date
    return $script:vmCache
}

# --- REGION: Get-ActorPseudonym
# The coordinator derives a buyer's pseudonymous subject as
# sha256("<actor>|<class>|subject") truncated to 16 hex chars. Computing it
# here rather than in the browser keeps the Data window working over plain http
# on a LAN address, where WebCrypto is unavailable outside a secure context.
function Get-ActorPseudonym([string]$Actor) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$Actor|person|subject"))
        $hex = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        return $hex.Substring(0, 16)
    } finally { $sha.Dispose() }
}

# Persona passwords come from the same vault the deploy chain rendered into
# chpasswd. After a green end-to-end run every entry exists, so Get-Password is
# a pure read here; a missing entry would mean the VM account never got that
# password either.
$personaUsers = 'maya', 'elena', 'tom', 'marcel', 'kai', 'priya', 'ingrid', 'dana', 'alex', 'sam', 'pat'
# See https://yuruna.link/42010605-0009
$script:journal = [System.Collections.Generic.List[object]]::new()
$script:journalSeq = 0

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
$proxyHandler = [System.Net.Http.SocketsHttpHandler]::new()
$proxyHandler.ConnectTimeout = [TimeSpan]::FromSeconds(3)
$http = [System.Net.Http.HttpClient]::new($proxyHandler)
$http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
# VM address -> the time (UTC) before which Invoke-DemoProxyRequest answers 502 for it
# without dialing.
$proxyDownUntil = @{}

# --- REGION: Read-RequestBody
function Read-RequestBody($Request) {
    if (-not $Request.HasEntityBody) { return '' }
    $reader = [IO.StreamReader]::new($Request.InputStream, $Request.ContentEncoding)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

# --- REGION: Invoke-DemoProxyRequest
# Forward one browser request to a lab endpoint, body and method intact, and
# relay the upstream status and body verbatim, non-2xx included.
# See poc/demo/data-view/README.md, "How it works".
function Invoke-DemoProxyRequest($Request, $Response, [string]$TargetBase, [string]$Rest) {
    $uri = $TargetBase + $Rest + $Request.Url.Query
    $vm = ([Uri]$TargetBase).Host
    $quietUntil = $proxyDownUntil[$vm]
    if ($quietUntil -and $quietUntil -gt [DateTime]::UtcNow) {
        Write-DemoJsonResponse -Response $Response -Status 502 -Object @{
            error = "$vm did not answer a connection attempt; asking again after $($quietUntil.ToLocalTime().ToString('HH:mm:ss'))"
            target = $uri
        }
        return
    }
    $msg = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($Request.HttpMethod), $uri)
    $up = $null
    $cts = $null
    try {
        $body = Read-RequestBody $Request
        if ($body) {
            $msg.Content = [System.Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, 'application/json')
        }
        $deadline = if ($Request.HttpMethod -eq 'GET') { 8 } else { 30 }
        $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds($deadline))
        $up = $http.SendAsync($msg, $cts.Token).GetAwaiter().GetResult()
        $text = $up.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $ct = if ($up.Content.Headers.ContentType) { $up.Content.Headers.ContentType.ToString() } else { 'application/json' }
        $Response.Headers['Cache-Control'] = 'no-store'
        $bytes = [Text.Encoding]::UTF8.GetBytes($text)
        Write-DemoResponse -Response $Response -Status ([int]$up.StatusCode) -Bytes $bytes -ContentType $ct
    } catch {
        for ($cause = $_.Exception; $cause; $cause = $cause.InnerException) {
            if ($cause -is [TimeoutException] -or ($cause -is [System.Net.Sockets.SocketException] -and
                    $cause.SocketErrorCode -in 'HostUnreachable', 'HostDown', 'NetworkUnreachable', 'TimedOut')) {
                $proxyDownUntil[$vm] = [DateTime]::UtcNow.AddSeconds(30)
                break
            }
        }
        Write-DemoJsonResponse -Response $Response -Status 502 -Object @{ error = $_.Exception.Message; target = $uri }
    } finally {
        if ($cts) { $cts.Dispose() }
        if ($up) { $up.Dispose() }
        $msg.Dispose()
    }
}

# --- REGION: Send-DemoStaticFile
# '' serves the Actions window and '/data' the Data window; both are ordinary
# files under ui/, so everything else resolves as a normal static path.
function Send-DemoStaticFile($Response, [string]$UrlPath) {
    $rel = $UrlPath.TrimStart('/')
    if ($rel -eq '') { $rel = 'ui/actions.html' }
    elseif ($rel -eq 'data') { $rel = 'ui/data.html' }
    # common/ is the scenario script both demos run, beside this demo's folder.
    if ($rel -like 'art/*') { $root = $artRoot; $rel = $rel.Substring(4) }
    elseif ($rel -like 'common/*') { $root = [IO.Path]::GetFullPath((Join-Path $demoRoot '../common')); $rel = $rel.Substring(7) }
    else { $root = $demoRoot }
    $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
    # Compare against the root plus a separator: a bare prefix would also admit
    # a sibling whose name starts with the root's (common-x beside common).
    $inside = [IO.Path]::GetFullPath($root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) +
        [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($inside, [StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $full -PathType Leaf)) {
        Write-DemoJsonResponse -Response $Response -Status 404 -Object @{ error = "not found: $UrlPath" }
        return
    }
    $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
    $type = if ($mime.Contains($ext)) { $mime[$ext] } else { 'application/octet-stream' }
    Write-DemoResponse -Response $Response -Status 200 -Bytes ([IO.File]::ReadAllBytes($full)) -ContentType $type
}

$servesNetwork = $BindAddress -ne 'localhost'
if ($servesNetwork -and -not $SkipFirewall) {
    $null = Add-DemoFirewallRule -Port $Port -RuleName "AmisAd data-view demo ($Port)"
}
$listener = New-DemoListener -Port $Port -BindAddress $BindAddress

# Lead with the address someone can actually type on another machine: a
# localhost URL is unusable on a projector or read out to a person holding a
# tablet.
$hostIP = if ($servesNetwork) { Get-DemoHostAddress } else { 'localhost' }
$base = "http://${hostIP}:$Port"
Write-Information 'AmisAd data-view demo' -InformationAction Continue
Write-Information "  actions: $base/     data: $base/data     slides: $base/slides.html" -InformationAction Continue
if ($servesNetwork) {
    $others = @(Get-DemoHostIPv4Address | Where-Object { $_ -ne $hostIP })
    if ($others) {
        Write-Information "  also on: $(($others | ForEach-Object { "http://${_}:$Port/" }) -join '  ')" -InformationAction Continue
    }
    Write-Information "  on this machine: http://localhost:$Port/" -InformationAction Continue
} else {
    Write-Information '  loopback only - drop -BindAddress localhost to serve the network.' -InformationAction Continue
}
if ($servesNetwork -and $SharePersonaPasswords) {
    Write-Warning "-SharePersonaPasswords: the vault passwords on /api/personas are served in the clear to ANY machine that can reach port $Port."
}
Write-Information "Topology: core=$(if ($CoreIP) { $CoreIP } else { '<unresolved>' })  edge-a=$(if ($EdgeAIP) { $EdgeAIP } else { '<unresolved>' })  edge-b=$(if ($EdgeBIP) { $EdgeBIP } else { '<unresolved>' })" -InformationAction Continue
Write-Information "Framework: $(if ($YurunaRoot) { $YurunaRoot } else { '<not located>' })" -InformationAction Continue
if (-not $CoreIP) {
    Write-Warning 'amisad-core IP not resolved (host driver and IP address file both empty) - pass -CoreIP; API calls will fail until then.'
}
$keyStop = Enable-DemoStopKey
Write-Information $(if ($keyStop) { 'Press Ctrl+C, End or Q to stop.' } else { 'Press Ctrl+C to stop.' }) -InformationAction Continue
try {
    # GetContextAsync rather than GetContext: a thread parked in the blocking
    # call cannot be interrupted, which is what makes a naive listener
    # stoppable only by killing the terminal. Polling the task leaves room to
    # notice a stop key - and lets PowerShell act on a real Ctrl+C - between
    # requests.
    $pending = $listener.GetContextAsync()
    while ($listener.IsListening) {
        if ($keyStop -and (Test-DemoStopKey)) {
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
            if (-not (Test-DemoRequestHost -Request $req -BindAddress $BindAddress)) {
                Write-DemoJsonResponse -Response $res -Status 421 -Object @{ error = 'this demo answers only to its own host names' }
            } elseif ($req.HttpMethod -notin @('GET', 'HEAD') -and -not (Test-DemoSameOrigin -Request $req)) {
                Write-DemoJsonResponse -Response $res -Status 403 -Object @{ error = 'a page from another origin cannot change demo state' }
            } elseif ($path -eq '/api/personas') {
                if ($SharePersonaPasswords -or (Test-DemoLoopbackClient $req)) {
                    Write-DemoJsonResponse -Response $res -Status 200 -Object (Get-DemoPersonaSecret -YurunaRoot $YurunaRoot -Usernames $personaUsers)
                } else {
                    Write-DemoJsonResponse -Response $res -Status 200 -Object @($personaUsers | ForEach-Object {
                        [ordered]@{ username = $_; password = '<withheld: remote viewer>' } })
                }
            } elseif ($path -eq '/api/topology') {
                Write-DemoJsonResponse -Response $res -Status 200 -Object ([ordered]@{ core = $CoreIP; edgeA = $EdgeAIP; edgeB = $EdgeBIP })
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
                $seq = ++$script:journalSeq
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
                        $seq = ++$script:journalSeq
                        $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                        $obj | Add-Member -NotePropertyName 'seq' -NotePropertyValue $seq -Force
                        $obj | Add-Member -NotePropertyName 'ts' -NotePropertyValue $ts -Force
                        $script:journal.Add($obj)
                        Write-DemoJsonResponse -Response $res -Status 201 -Object @{ seq = $seq; ts = $ts }
                    }
                } else {
                    $since = 0
                    $sinceRaw = $req.QueryString['since']
                    if ($sinceRaw) { [void][int]::TryParse($sinceRaw, [ref]$since) }
                    $events = @($script:journal | Where-Object { $_.seq -gt $since })
                    Write-DemoJsonResponse -Response $res -Status 200 -Depth 12 -Object ([ordered]@{ latest = $script:journalSeq; events = $events })
                }
            } elseif ($path -match '^/api/core/(3008[0-9])(/.*)$') {
                # Only the ten service NodePorts the deploy step exposes; any other
                # port of amisad-core (SSH, PostgreSQL, NATS monitoring) is not
                # proxied: its path falls through to the static files, which answer 404.
                if ($CoreIP) { Invoke-DemoProxyRequest -Request $req -Response $res -TargetBase "http://${CoreIP}:$($Matches[1])" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = 'amisad-core IP unresolved; restart with -CoreIP <ip>' } }
            } elseif ($path -match '^/api/(edge-a|edge-b)(/.*)$') {
                $ip = if ($Matches[1] -eq 'edge-a') { $EdgeAIP } else { $EdgeBIP }
                if ($ip) { Invoke-DemoProxyRequest -Request $req -Response $res -TargetBase "http://${ip}:8080" -Rest $Matches[2] }
                else { Write-DemoJsonResponse -Response $res -Status 503 -Object @{ error = "$($Matches[1]) IP unresolved; restart with -Edge$(($Matches[1][5]).ToString().ToUpper())IP <ip>" } }
            } else {
                Send-DemoStaticFile -Response $res -UrlPath $path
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
