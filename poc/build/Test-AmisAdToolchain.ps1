<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42ceee91-345a-49f5-b965-7d6dcadce756
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc toolchain check
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

# AmisAd POC toolchain check. All three toolchains are REQUIRED (plus Bazel):
# stops with a clear message before a build starts. Optional tools (docker,
# helm, kubectl) are reported but do not stop the check.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$failures = @()

# --- REGION: Test-Tool
function Test-Tool {
    param(
        [string]$name,
        [string[]]$candidates,
        [string]$version_args,
        [bool]$required,
        [string]$hint
    )
    foreach ($c in $candidates) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if ($cmd) {
            try {
                $global:LASTEXITCODE = 0
                $version_output = @(& $c $version_args.Split(' ') 2>&1)
                if ($LASTEXITCODE -ne 0 -or $version_output.Count -eq 0) { continue }
                $v = [string]$version_output[0]
                if ($name -in @('bazel', 'rust', 'node')) {
                    if ($v -notmatch '(\d+\.\d+\.\d+)') { continue }
                    $version = [version]$Matches[1]
                    if ($name -eq 'bazel' -and $version -lt [version]'9.3.0') { continue }
                    if ($name -eq 'rust' -and $version -lt [version]'1.99.0') { continue }
                    if ($name -eq 'node' -and -not (($version.Major -eq 20 -and $version -ge [version]'20.19.0') -or $version -ge [version]'22.12.0')) { continue }
                }
            } catch { Write-Verbose "$c version probe failed: $_"; continue }
            Write-Information ("  OK       {0,-10} {1}" -f $name, $v)
            return
        }
    }
    if ($required) {
        Write-Information ("  MISSING  {0,-10} REQUIRED - {1}" -f $name, $hint)
        $script:failures += $name
    } else {
        Write-Information ("  missing  {0,-10} optional - {1}" -f $name, $hint)
    }
}

$InformationPreference = 'Continue'
Write-Information "AmisAd POC toolchain check - required toolchains:"
Test-Tool -Name 'bazel'   -Candidates @('bazelisk', 'bazel') -version_args '--version' -Required $true  -Hint 'install bazelisk (https://github.com/bazelbuild/bazelisk). The file .bazelversion pins Bazel'
Test-Tool -Name 'rust'    -Candidates @('cargo')             -version_args '--version' -Required $true  -Hint 'install rustup (https://rustup.rs)'
Test-Tool -Name 'node'    -Candidates @('node')              -version_args '--version' -Required $true  -Hint 'install Node.js LTS (https://nodejs.org)'
Test-Tool -Name 'npm'     -Candidates @('npm')               -version_args '--version' -Required $true  -Hint 'ships with Node.js'
Test-Tool -Name 'flutter' -Candidates @('flutter')           -version_args '--version' -Required $true  -Hint 'install the Flutter SDK (https://flutter.dev)'
Write-Information 'Optional (necessary for images/deploys, not for bazel build):'
Test-Tool -Name 'docker'  -Candidates @('docker')            -version_args '--version' -Required $false -Hint 'needed by build/New-AmisAdContainerImage.ps1'
Test-Tool -Name 'helm'    -Candidates @('helm')              -version_args 'version --short' -Required $false -Hint 'necessary to lint/deploy workloads/'
Test-Tool -Name 'kubectl' -Candidates @('kubectl')           -version_args 'version --client' -Required $false -Hint 'necessary for cluster deploys'

if ($failures.Count -gt 0) {
    Write-Error ("Test-AmisAdToolchain FAILED - missing or unusable required toolchains: {0}" -f ($failures -join ', '))
    exit 1
}
Write-Information "Test-AmisAdToolchain OK - all required toolchains present"
