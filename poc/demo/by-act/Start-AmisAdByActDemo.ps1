<#PSScriptInfo
.VERSION 2026.12.25
.GUID 42b0ff39-ab6e-4de5-a099-664979112a02
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
.TAGS amisad poc demo serve
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

# AmisAd by-act demo console server (host-side): serves the mock UI and slide
# deck and proxies browser calls to the lab. Full behavior, including the
# CORS/proxy design and vault password gating: README.md#how-it-works
[CmdletBinding()]
param(
    [int]$port = 8091,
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
# imports the host driver. Thus the unqualified Get-VMIP below uses the
# hypervisor of this host.
. ([IO.Path]::GetFullPath((Join-Path $demo_root '../../../test/Import-AmisAdHostHelper.ps1')))
try {
    $yuruna_root = Resolve-YurunaRoot -Explicit $yuruna_root
} catch {
    # Not fatal: the UI, the deck and the proxy all work without the framework.
    # Only the vault passwords and the IP address file fallback need it.
    Write-Warning "$($_.Exception.Message) Persona passwords will show as unavailable."
    $yuruna_root = ''
}
if ($yuruna_root) {
    try { $null = Initialize-AmisAdHost -yuruna_root $yuruna_root }
    catch { Write-Warning "Host driver unavailable ($($_.Exception.Message)); VM IPs fall back to the IP address files." }
}

# VM IP resolution: explicit param -> the host driver's guest report -> the
# host service's IP address file (the edges' boot-time IP reporter posts
# <hostname>.ip.txt there; see poc/usernames.md "Core->edge access").
if (-not $core_ip) { $core_ip = Resolve-DemoVMIP -Name 'amisad-core' -yuruna_root $yuruna_root }
if (-not $edge_aip) { $edge_aip = Resolve-DemoVMIP -Name 'amisad-edge-a' -yuruna_root $yuruna_root }
if (-not $edge_bip) { $edge_bip = Resolve-DemoVMIP -Name 'amisad-edge-b' -yuruna_root $yuruna_root }

# Persona passwords come from the same vault the deploy chain rendered into
# chpasswd (poc/usernames.md). After a green end-to-end run every entry
# exists, so Get-Password is a pure read here; a missing entry would mean the
# VM account never got that password either.
$persona_users = 'maya', 'elena', 'tom', 'marcel', 'kai', 'priya', 'ingrid', 'dana', 'alex', 'sam', 'pat'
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
$http = [System.Net.Http.HttpClient]::new()
$http.Timeout = [TimeSpan]::FromSeconds(60)

# --- REGION: Invoke-DemoProxyRequest
# Forward one browser request to a lab endpoint, body and method intact,
# and relay the upstream status + body verbatim (non-2xx included: refusal
# statuses like 403/410 are demo evidence, not proxy errors).
function Invoke-DemoProxyRequest($request, $response, [string]$target_base, [string]$rest) {
    $uri = $target_base + $rest + $request.Url.Query
    $msg = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($request.HttpMethod), $uri)
    $up = $null
    try {
        if ($request.HasEntityBody) {
            $reader = [IO.StreamReader]::new($request.InputStream, $request.ContentEncoding)
            try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $msg.Content = [System.Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, 'application/json')
        }
        $up = $http.SendAsync($msg).GetAwaiter().GetResult()
        $text = $up.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $ct = if ($up.Content.Headers.ContentType) { $up.Content.Headers.ContentType.ToString() } else { 'application/json' }
        $response.Headers['Cache-Control'] = 'no-store'
        $bytes = [Text.Encoding]::UTF8.GetBytes($text)
        Write-DemoResponse -Response $response -Status ([int]$up.StatusCode) -Bytes $bytes -content_type $ct
    } catch {
        Write-DemoJsonResponse -Response $response -Status 502 -Object @{ error = $_.Exception.Message; target = $uri }
    } finally {
        if ($up) { $up.Dispose() }
        $msg.Dispose()
    }
}

# --- REGION: Send-DemoStaticFile
function Send-DemoStaticFile($response, [string]$url_path) {
    $rel = $url_path.TrimStart('/')
    if ($rel -eq '') { $rel = 'ui/index.html' }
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
    $null = Add-DemoFirewallRule -Port $port -rule_name "AmisAd demo console ($port)"
}
$listener = New-DemoListener -Port $port -bind_address $bind_address

# Lead with the address someone can actually type on another machine: a
# localhost URL is unusable on a projector or read out to a person holding a
# tablet.
$host_ip = if ($serves_network) { Get-DemoHostAddress } else { 'localhost' }
$base = "http://${host_ip}:$port"
Write-Information "AmisAd demo console (by act)" -InformationAction Continue
Write-Information "  console: $base/     slides: $base/slides.html" -InformationAction Continue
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
            Write-Information "$($req.HttpMethod) $path -> $($res.StatusCode)" -InformationAction Continue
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
    Write-Information 'AmisAd demo console stopped.' -InformationAction Continue
}
