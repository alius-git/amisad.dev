<#PSScriptInfo
.VERSION 2027.01.01
.GUID 423b0429-a6bf-4b76-884e-a2931b3a7781
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc test host contracts
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The contracts shadow Start-Process and Test-Path with recording doubles.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The doubles stand in for cmdlets and external tools and only record the call.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'A double accepts the parameters of the command it replaces and ignores them.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'firewall-cmd is an external tool that the contracts double by name.')]
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root=Split-Path $PSScriptRoot -Parent
# --- REGION: Read-FunctionDefinition
function Read-FunctionDefinition($path,$names) {
    $ast=[Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$null)
    ($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $names}.GetNewClosure(),$true) | ForEach-Object {$_.Extent.Text}) -join "`n"
}
$count=0
# --- REGION: Assert-Contract
function Assert-Contract($condition,$message) { if (-not $condition) {throw $message};$script:count++ }
. ([scriptblock]::Create((Read-FunctionDefinition (Join-Path $root 'demo/AmisAd.DemoHost.psm1') @('Invoke-DemoNativeCommand','Add-DemoFirewallRuleLinux','Add-DemoFirewallRuleWindows','Add-DemoFirewallRuleMacOS'))))
# --- REGION: Test-DemoAdministrator
function Test-DemoAdministrator { $script:admin }
# --- REGION: ufw
function ufw { $script:native_calls+=,@($args);$global:LASTEXITCODE=$script:native_exit; if ($args[0] -eq 'status') {'Status: active'} }
# --- REGION: sudo
function sudo { $script:sudo_calls++;$program=$args[0];$rest=$args[1..($args.Count-1)]; & $program @rest }
foreach ($admin in @($true,$false)) {
    $script:admin=$admin
    foreach ($exit_code in @(0,13)) {
        $script:native_exit=$exit_code;$script:native_calls=@();$script:sudo_calls=0
        $actual=Add-DemoFirewallRuleLinux -Port 18080 -Confirm:$false
        Assert-Contract ($actual -eq ($exit_code -eq 0)) 'ufw failure reported success'
        Assert-Contract ($admin -or $script:sudo_calls -gt 0) 'Nonroot status was not elevated'
        if ($exit_code -ne 0) { Assert-Contract ($script:native_calls.Count -eq 1) 'Mutation attempted after failed status' }
    }
}
# --- REGION: ufw
function ufw { $global:LASTEXITCODE=0;'Status: inactive' }
# --- REGION: firewall-cmd
function firewall-cmd { $global:LASTEXITCODE=$script:native_exit;if ($args[0] -eq '--state') {'running'} }
$script:admin=$true
foreach ($exit_code in @(0,13)) {
    $script:native_exit=$exit_code
    Assert-Contract ((Add-DemoFirewallRuleLinux -Port 18080 -Confirm:$false) -eq ($exit_code -eq 0)) 'firewalld exit ignored'
}
Remove-Item function:firewall-cmd
# --- REGION: Get-NetFirewallRule
function Get-NetFirewallRule { param($DisplayName,$ErrorAction) @{DisplayName=$DisplayName} }
# --- REGION: New-NetFirewallRule
function New-NetFirewallRule { throw 'Existing rule must not be recreated' }
# --- REGION: netsh
function netsh { if ($args[1] -eq 'show') {$global:LASTEXITCODE=1} else {$script:reserved++;$global:LASTEXITCODE=$script:native_exit} }
foreach ($exit_code in @(0,5)) {
    $script:reserved=0;$script:native_exit=$exit_code
    Assert-Contract ((Add-DemoFirewallRuleWindows -Port 18080 -rule_name 'fixture' -Confirm:$false) -eq ($exit_code -eq 0)) 'URL ACL failure ignored'
    Assert-Contract ($script:reserved -eq 1) 'Existing firewall rule prevented URL reservation'
}
# --- REGION: Start-Process
function Start-Process { param($FilePath,$ArgumentList,$verb,[switch]$wait,[switch]$PassThru,$WindowStyle) @{ExitCode=5} }
$script:admin=$false
Assert-Contract (-not (Add-DemoFirewallRuleWindows -Port 18080 -rule_name 'fixture' -Confirm:$false)) 'Elevation failure ignored'
# --- REGION: Test-Path
function Test-Path { param($LiteralPath) $true }
# --- REGION: Invoke-DemoNativeCommand
function Invoke-DemoNativeCommand { param($file_path,[string[]]$argument_list,[switch]$elevated) if ($argument_list[0] -eq '--getglobalstate') {'Firewall is enabled'} elseif ($script:native_exit -ne 0) {throw 'native denied'} }
foreach ($exit_code in @(0,5)) {
    $script:native_exit=$exit_code
    Assert-Contract ((Add-DemoFirewallRuleMacOS -Confirm:$false) -eq ($exit_code -eq 0)) 'macOS exit ignored'
}
. ([scriptblock]::Create((Read-FunctionDefinition (Join-Path $root 'build/Test-AmisAdToolchain.ps1') @('Test-Tool'))))
# --- REGION: fakeBad
function fakeBad { $global:LASTEXITCODE=8;'tool 99.0.0' }
# --- REGION: fakeThrow
function fakeThrow { throw 'not executable' }
# --- REGION: fakeGood
function fakeGood { $global:LASTEXITCODE=0;$script:version_text }
foreach ($probe in @(
    @{Name='bazel';Candidates=@('fakeBad','fakeThrow','fakeGood');Version='tool 9.3.0';Fails=0},
    @{Name='bazel';Candidates=@('fakeBad');Version='tool 9.3.0';Fails=1},
    @{Name='bazel';Candidates=@('fakeGood');Version='tool 8.8.1';Fails=1},
    @{Name='rust';Candidates=@('fakeGood');Version='cargo 1.98.1';Fails=1},
    @{Name='rust';Candidates=@('fakeGood');Version='cargo 1.99.0';Fails=0},
    @{Name='node';Candidates=@('fakeGood');Version='v22.11.0';Fails=1},
    @{Name='node';Candidates=@('fakeGood');Version='v22.12.0';Fails=0},
    @{Name='node';Candidates=@('fakeGood');Version='v20.19.0';Fails=0}
)) {
    $script:failures=@();$script:version_text=$probe.Version
    Test-Tool -Name $probe.Name -Candidates $probe.Candidates -version_args '--version' -Required $true -Hint 'fixture'
    Assert-Contract ($script:failures.Count -eq $probe.Fails) 'Test-AmisAdToolchain accepted an unusable tool'
}
"Host contracts: $count assertions passed; all platform commands are fixtures."
