<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42e65f7e-5360-4e88-88af-67fa7c3b5d6f
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc demo host serve
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

<#
.SYNOPSIS
Shared host plumbing for the AmisAd demo servers.

.DESCRIPTION
The two demo servers in this folder present from the lab host to a laptop,
tablet or projector on the same network. Thus they share the parts that are
about the HOST. These are the address to advertise, the firewall rule for the
port, a listener that accepts off-box connections, and a clean stop from the
keyboard.

Each serve script imports this with -Force. No code here touches the lab.
#>

$script:persona_cache = $null
$script:persona_cache_key = ''

# Resolve-DemoVMIP gets the hand-off folder from the shared helper. The
# helper sets strict mode for this module. The functions of this module
# do not use strict mode. Thus the next line sets strict mode to off.
. (Join-Path $PSScriptRoot '../../test/Import-AmisAdHostHelper.ps1')
Set-StrictMode -Off

# --- REGION: Get-DemoHostAddress
function Get-DemoHostAddress {
    <#
    .SYNOPSIS
    The routable address to advertise for this host, or localhost when it has none.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    # The address to PRINT. A loopback address is of no use on a projector or
    # to a person with a tablet. Thus the banner starts with a routable
    # address and uses localhost only if there is no interface.
    $candidates = @()
    try {
        foreach ($a in [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName())) {
            if ($a.AddressFamily -eq 'InterNetwork' -and -not [System.Net.IPAddress]::IsLoopback($a)) {
                $candidates += [string]$a
            }
        }
    } catch {
        Write-Verbose "Host address lookup failed: $($_.Exception.Message)"
    }
    if (-not $candidates) { return 'localhost' }
    # A host that also runs the hypervisor has a virtual-bridge address for
    # the guests, but the audience is on the physical LAN. Thus prefer an
    # address outside the usual virtual ranges.
    $physical = @($candidates | Where-Object {
        $_ -notmatch '^(192\.168\.122\.|172\.1[6-9]\.|172\.2[0-9]\.|172\.3[01]\.|169\.254\.)'
    })
    if ($physical.Count) { return $physical[0] }
    return $candidates[0]
}

# --- REGION: Get-DemoHostIPv4Address
function Get-DemoHostIPv4Address {
    <#
    .SYNOPSIS
    All non-loopback IPv4 addresses of this host.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $list = @()
    try {
        foreach ($a in [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName())) {
            if ($a.AddressFamily -eq 'InterNetwork' -and -not [System.Net.IPAddress]::IsLoopback($a)) {
                $list += [string]$a
            }
        }
    } catch {
        Write-Verbose "Host address lookup failed: $($_.Exception.Message)"
    }
    return [string[]]$list
}

# --- REGION: Test-DemoAdministrator
function Test-DemoAdministrator {
    <#
    .SYNOPSIS
    Tells if this process can change firewall state without elevation.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if ($IsWindows) {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    return ((id -u) -eq '0')
}

# --- REGION: Add-DemoFirewallRule
function Add-DemoFirewallRule {
    <#
    .SYNOPSIS
    Opens the demo port inbound on the firewall of this platform.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][int]$port,
        [Parameter(Mandatory)][string]$rule_name
    )
    # This function changes the firewall of the host. A second call gives the same
    # result. An error gives a warning and does not stop the demo, because some
    # clients can have access to the port without the rule.
    if ($IsWindows) { return Add-DemoFirewallRuleWindows -Port $port -rule_name $rule_name }
    if ($IsMacOS) { return Add-DemoFirewallRuleMacOS }
    return Add-DemoFirewallRuleLinux -Port $port
}

# --- REGION: Invoke-DemoNativeCommand
function Invoke-DemoNativeCommand {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([string]$file_path, [string[]]$argument_list, [switch]$elevated)
    $program = $file_path
    $native_args = $argument_list
    if ($elevated -and -not (Test-DemoAdministrator)) {
        $program = 'sudo'
        $native_args = @($file_path) + $argument_list
    }
    $global:LASTEXITCODE = 0
    $output = @(& $program @native_args 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "$file_path exited $LASTEXITCODE`: $($output -join ' ')" }
    return $output
}

# --- REGION: Add-DemoFirewallRuleWindows
function Add-DemoFirewallRuleWindows {
    <#
    .SYNOPSIS
    Adds the inbound rule and the http.sys reservation, elevating if
    necessary.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([int]$port, [string]$rule_name)

    if (-not $PSCmdlet.ShouldProcess("port $port", 'open inbound firewall port and reserve listener URL')) { return $false }
    $quoted_rule = $rule_name.Replace("'", "''")
    $quoted_user = "$env:USERDOMAIN\$env:USERNAME".Replace("'", "''")
    $inner = @"
`$ErrorActionPreference = 'Stop'
if (-not (Get-NetFirewallRule -DisplayName '$quoted_rule' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName '$quoted_rule' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow -Profile Any -ErrorAction Stop | Out-Null
}
`$reservation = @(& netsh http show urlacl 'url=http://+:$port/' 2>&1) -join ' '
if (`$LASTEXITCODE -ne 0 -or `$reservation -notmatch [regex]::Escape('http://+:$port/')) {
    & netsh http add urlacl 'url=http://+:$port/' 'user=$quoted_user' | Out-Null
    if (`$LASTEXITCODE -ne 0) { throw 'Listener URL reservation failed.' }
}
"@
    try {
        if (Test-DemoAdministrator) {
            & ([scriptblock]::Create($inner))
        } else {
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
            $process = Start-Process -FilePath (Get-Process -Id $PID).Path `
                -ArgumentList '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded `
                -Verb RunAs -Wait -PassThru -WindowStyle Hidden
            if ($process.ExitCode -ne 0) { throw "Elevated helper exited $($process.ExitCode)." }
        }
        Write-Information "Firewall: opened inbound TCP $port." -InformationAction Continue
        return $true
    } catch {
        Write-Warning "Firewall: could not open TCP $port ($($_.Exception.Message))."
        return $false
    }
}

# --- REGION: Add-DemoFirewallRuleMacOS
function Add-DemoFirewallRuleMacOS {
    <#
    .SYNOPSIS
    Lets this PowerShell accept incoming connections through the macOS firewall.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param()

    $fw = '/usr/libexec/ApplicationFirewall/socketfilterfw'
    if (-not (Test-Path -LiteralPath $fw)) { return $true }
    try {
        $global_state = (Invoke-DemoNativeCommand -file_path $fw -argument_list '--getglobalstate') -join ' '
        if ($global_state -notmatch 'enabled') { return $true }
        $pwsh_path = (Get-Process -Id $PID).Path
        if (-not $PSCmdlet.ShouldProcess($pwsh_path, 'allow incoming connections')) { return $false }
        Invoke-DemoNativeCommand -file_path $fw -argument_list @('--add', $pwsh_path) -Elevated | Out-Null
        Invoke-DemoNativeCommand -file_path $fw -argument_list @('--unblockapp', $pwsh_path) -Elevated | Out-Null
        Write-Information 'Firewall: this PowerShell can accept incoming connections.' -InformationAction Continue
        return $true
    } catch {
        Write-Warning "Firewall: could not update the application firewall ($($_.Exception.Message))."
        return $false
    }
}

# --- REGION: Add-DemoFirewallRuleLinux
function Add-DemoFirewallRuleLinux {
    <#
    .SYNOPSIS
    Opens the port in the active firewall, ufw or firewalld.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([int]$port)

    try {
        if (Get-Command ufw -ErrorAction SilentlyContinue) {
            $status = (Invoke-DemoNativeCommand -file_path 'ufw' -argument_list 'status' -Elevated) -join ' '
            if ($status -match 'Status:\s*active') {
                if ($status -match "\b$port/tcp\s+ALLOW") { return $true }
                if (-not $PSCmdlet.ShouldProcess("$port/tcp", 'ufw allow')) { return $false }
                Invoke-DemoNativeCommand -file_path 'ufw' -argument_list @('allow', "$port/tcp") -Elevated | Out-Null
                return $true
            }
        }
        if (Get-Command firewall-cmd -ErrorAction SilentlyContinue) {
            $state = (Invoke-DemoNativeCommand -file_path 'firewall-cmd' -argument_list '--state' -Elevated) -join ' '
            if ($state -match '^running$') {
                if (-not $PSCmdlet.ShouldProcess("$port/tcp", 'firewall-cmd --add-port')) { return $false }
                Invoke-DemoNativeCommand -file_path 'firewall-cmd' -argument_list "--add-port=$port/tcp" -Elevated | Out-Null
                return $true
            }
        }
        Write-Information "Firewall: no active ufw or firewalld was found. No change is necessary for inbound $port." -InformationAction Continue
        return $true
    } catch {
        Write-Warning "Firewall: could not open TCP $port ($($_.Exception.Message))."
        return $false
    }
}

# --- REGION: New-DemoListener
function New-DemoListener {
    <#
    .SYNOPSIS
    Binds and starts an HttpListener that accepts connections from other machines.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Net.HttpListener])]
    param(
        [Parameter(Mandatory)][int]$port,
        [string]$bind_address = 'any'
    )
    # 'localhost' as an HttpListener prefix binds loopback alone
    # - not "every interface, addressed by name". Thus, for access from a
    # different machine, use the wildcard or the address of that NIC.
    $listener = [System.Net.HttpListener]::new()
    $wildcard = $bind_address -in @('any', '*', '+', '0.0.0.0', '::')
    if ($wildcard) {
        $listener.Prefixes.Add("http://+:$port/")
    } else {
        $listener.Prefixes.Add("http://${bind_address}:$port/")
        # Without this prefix, a single-NIC binding locks out the host's
        # browser. Loopback clients are the ones that can see vault passwords.
        if ($bind_address -ne 'localhost') { $listener.Prefixes.Add("http://localhost:$port/") }
    }
    if (-not $PSCmdlet.ShouldProcess(($listener.Prefixes -join ', '), 'start HTTP listener')) { return $null }
    try {
        $listener.Start()
    } catch [System.Net.HttpListenerException] {
        # Windows reserves non-loopback prefixes in http.sys. Linux and macOS
        # use the managed listener without a reservation.
        if ($_.Exception.ErrorCode -eq 5) {
            throw ("Access denied for the bind of $($listener.Prefixes -join ', '). On Windows, a non-loopback prefix " +
                "must have a reservation. Run again from an elevated shell (this script can add it). As an " +
                "alternative, run this one time as admin: netsh http add urlacl url=http://+:$port/ " +
                "user=$env:USERDOMAIN\$env:USERNAME")
        }
        throw
    }
    return $listener
}

# --- REGION: Enable-DemoStopKey
function Enable-DemoStopKey {
    <#
    .SYNOPSIS
    Routes Ctrl+C to the request loop. Thus the server can stop and the terminal stays
    open.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    # Ctrl+C cannot interrupt a thread that waits in
    # HttpListener.GetContext(). Thus only a closed terminal stops such a
    # server. If the console is read as input, the request loop finds Ctrl+C,
    # End or Q between polls and stops correctly.
    try {
        [Console]::TreatControlCAsInput = $true
        return $true
    } catch {
        Write-Verbose "Console key input unavailable: $($_.Exception.Message)"
        return $false
    }
}

# --- REGION: Disable-DemoStopKey
function Disable-DemoStopKey {
    <#
    .SYNOPSIS
    Restores normal Ctrl+C handling on exit.
    #>
    [CmdletBinding()]
    param()
    try { [Console]::TreatControlCAsInput = $false } catch { Write-Verbose 'Console restore skipped.' }
}

# --- REGION: Test-DemoStopKey
function Test-DemoStopKey {
    <#
    .SYNOPSIS
    Drains the console buffer and tells if Ctrl+C, End or Q was pressed.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq [ConsoleKey]::End -or $k.Key -eq [ConsoleKey]::Q -or
                ($k.Key -eq [ConsoleKey]::C -and ($k.Modifiers -band [ConsoleModifiers]::Control))) {
                return $true
            }
        }
    } catch {
        Write-Verbose "Console key poll unavailable: $($_.Exception.Message)"
    }
    return $false
}


# --- REGION: HTTP request/response helpers shared by the demo servers
# Shared by Start-AmisAdByActDemo.ps1 and Start-AmisAdDataViewDemo.ps1. The two servers use the -Depth
# default of 8 of Write-DemoJsonResponse. Send-DemoStaticFile and Invoke-DemoProxyRequest stay
# per-server by design -- their differences are the routing and proxy policy of each app, not drift.

# --- REGION: Resolve-DemoVMIP
function Resolve-DemoVMIP([string]$name, [string]$yuruna_root) {
    <#
    .SYNOPSIS
    Resolve the demo VM's reachable IP, then try the explicitly supplied root's IP address file.
    .DESCRIPTION
    The IP address file is in log/cycle/handoff of the data folder of the root.
    #>
    if (Get-Command -Name 'Get-VMIP' -ErrorAction SilentlyContinue) {
        try {
            $ip = Get-VMIP -vm_name $name
            if ($ip) { return [string]$ip }
        } catch {
            Write-Verbose "Get-VMIP '$name' was not successful ($($_.Exception.Message)). The IP address file is next."
        }
    }
    if (-not $yuruna_root) { return '' }
    try {
        $handoff = Resolve-AmisAdLocation -yuruna_root $yuruna_root -Name 'log/cycle/handoff'
    } catch {
        Write-Warning "The hand-off folder of '$yuruna_root' is not available: $($_.Exception.Message)"
        return ''
    }
    $ip_file = Join-Path $handoff "$name.ip.txt"
    if (Test-Path -LiteralPath $ip_file) { return (Get-Content -LiteralPath $ip_file -Raw).Trim() }
    return ''
}

# --- REGION: Get-DemoPersonaSecret
function Get-DemoPersonaSecret {
    <#
    .SYNOPSIS
    The demo personas and their shared secrets, read one time from the Yuruna
    authentication vault.
    .DESCRIPTION
    The root and usernames are explicit, because a module cannot read the
    importing script's local variables. Cache only matching inputs in this
    module. A different root or persona set must resolve its own values.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [AllowEmptyString()][string]$yuruna_root,
        [Parameter(Mandatory)][string[]]$usernames
    )
    $cache_key = ConvertTo-Json -InputObject ([ordered]@{ root = $yuruna_root; users = @($usernames) }) -Compress
    if ($null -ne $script:persona_cache -and $script:persona_cache_key -ceq $cache_key) { return ,$script:persona_cache }
    $vault_error = ''
    if (-not $yuruna_root) {
        $vault_error = 'framework checkout not located. Give -yuruna_root or set YURUNA_ROOT'
    } else {
        try { Import-Module (Join-Path $yuruna_root 'framework/runner/extension/authentication/default.psm1') -Force -ErrorAction Stop }
        catch { $vault_error = $_.Exception.Message }
    }
    $list = foreach ($u in $usernames) {
        $pw = ''
        if ($vault_error) { $pw = "<vault error: $vault_error>" }
        else { try { $pw = Get-Password -Username $u } catch { $pw = "<vault error: $($_.Exception.Message)>" } }
        [ordered]@{ username = $u; password = $pw }
    }
    $script:persona_cache = @($list)
    $script:persona_cache_key = $cache_key
    return ,$script:persona_cache
}

# --- REGION: Test-DemoLoopbackClient
function Test-DemoLoopbackClient($request) {
    <#
    .SYNOPSIS
    Tells if a request came from this machine and used a loopback name. Thus
    loopback-only routes can reject all others.
    .DESCRIPTION
    The hostname of a different site can resolve to 127.0.0.1 (DNS rebinding).
    The requests of its page then come from a loopback peer but name that site
    in Host. Thus the peer alone does not identify a local caller.
    #>
    $addr = $request.RemoteEndPoint.Address
    # A dual-stack listener reports IPv4 peers as ::ffff:127.0.0.1, which
    # IsLoopback does not recognize in its mapped form.
    if ($addr.IsIPv4MappedToIPv6) { $addr = $addr.MapToIPv4() }
    if (-not [System.Net.IPAddress]::IsLoopback($addr)) { return $false }
    $name = [string]$request.Url.DnsSafeHost
    $literal = $null
    return ($name -eq 'localhost' -or ([System.Net.IPAddress]::TryParse($name, [ref]$literal) -and [System.Net.IPAddress]::IsLoopback($literal)))
}

# --- REGION: Test-DemoRequestHost
function Test-DemoRequestHost {
    <#
    .SYNOPSIS
    Tells if a request names this machine in its Host header.
    .DESCRIPTION
    The demo answers to loopback names, to the addresses and name of this
    machine, and to its bind address. A different name is a page on another
    site whose name was made to resolve here (DNS rebinding), and is rejected
    before a route runs.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$request, [string]$bind_address = 'any')
    $name = [string]$request.Url.DnsSafeHost
    if (-not $name) { return $false }
    if ($name -eq 'localhost' -or $name -eq [Environment]::MachineName -or $name -eq $bind_address) { return $true }
    $literal = $null
    if ([System.Net.IPAddress]::TryParse($name, [ref]$literal)) {
        if ([System.Net.IPAddress]::IsLoopback($literal)) { return $true }
        return ($name -in @(Get-DemoHostIPv4Address))
    }
    return $false
}

# --- REGION: Test-DemoSameOrigin
function Test-DemoSameOrigin {
    <#
    .SYNOPSIS
    Tells if the source of a request is permitted to change demo state.
    .DESCRIPTION
    Browsers send Origin on each cross-origin request that is not a GET, also
    on a plain form post or a no-cors fetch. Thus a request from a different
    page names that page here and is rejected. The demo's pages send their own
    origin, and a client that is not a browser sends none.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$request)
    $origin = [string]$request.Headers['Origin']
    if (-not $origin) { return $true }
    $own = '{0}://{1}' -f $request.Url.Scheme, $request.Url.Authority
    return [string]::Equals($origin.TrimEnd('/'), $own, [StringComparison]::OrdinalIgnoreCase)
}

# --- REGION: Write-DemoResponse
function Write-DemoResponse($response, [int]$status, [byte[]]$bytes, [string]$content_type) {
    <#
    .SYNOPSIS
    Write a byte payload to an HttpListener response and close it.
    #>
    $response.StatusCode = $status
    $response.ContentType = $content_type
    $response.ContentLength64 = $bytes.Length
    $response.OutputStream.Write($bytes, 0, $bytes.Length)
    $response.OutputStream.Close()
}

# --- REGION: Write-DemoJsonResponse
function Write-DemoJsonResponse($response, [int]$status, $object, [int]$depth = 8) {
    <#
    .SYNOPSIS
    Write an object as a JSON response body. The default -Depth is 8, the depth for the two demo
    servers.
    #>
    $response.Headers['Cache-Control'] = 'no-store'
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $object -Depth $depth))
    Write-DemoResponse -Response $response -Status $status -Bytes $bytes -content_type 'application/json'
}

Export-ModuleMember -Function Get-DemoHostAddress, Get-DemoHostIPv4Address, Test-DemoAdministrator,
    Add-DemoFirewallRule, New-DemoListener, Enable-DemoStopKey, Disable-DemoStopKey, Test-DemoStopKey, `
    Resolve-DemoVMIP, Get-DemoPersonaSecret, Test-DemoLoopbackClient, Test-DemoRequestHost, Test-DemoSameOrigin, Write-DemoResponse, Write-DemoJsonResponse
