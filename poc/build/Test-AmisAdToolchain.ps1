<#PSScriptInfo
.VERSION 2026.12.23
.GUID 42ceee91-345a-49f5-b965-7d6dcadce756
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026 by Alisson Sol et al.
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
# fails fast with a clear message before any build starts.
# Optional tools (docker, helm, kubectl) are reported but do not fail the check.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$failures = @()

# --- REGION: Test-Tool
function Test-Tool {
    param(
        [string]$Name,
        [string[]]$Candidates,
        [string]$VersionArgs,
        [bool]$Required,
        [string]$Hint
    )
    foreach ($c in $Candidates) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if ($cmd) {
            try {
                $global:LASTEXITCODE = 0
                $versionOutput = @(& $c $VersionArgs.Split(' ') 2>&1)
                if ($LASTEXITCODE -ne 0 -or $versionOutput.Count -eq 0) { continue }
                $v = [string]$versionOutput[0]
                if ($Name -in @('bazel', 'rust', 'node')) {
                    if ($v -notmatch '(\d+\.\d+\.\d+)') { continue }
                    $version = [version]$Matches[1]
                    if ($Name -eq 'bazel' -and $version -lt [version]'9.3.0') { continue }
                    if ($Name -eq 'rust' -and $version -lt [version]'1.99.0') { continue }
                    if ($Name -eq 'node' -and -not (($version.Major -eq 20 -and $version -ge [version]'20.19.0') -or $version -ge [version]'22.12.0')) { continue }
                }
            } catch { Write-Verbose "$c version probe failed: $_"; continue }
            Write-Information ("  OK       {0,-10} {1}" -f $Name, $v)
            return
        }
    }
    if ($Required) {
        Write-Information ("  MISSING  {0,-10} REQUIRED - {1}" -f $Name, $Hint)
        $script:failures += $Name
    } else {
        Write-Information ("  missing  {0,-10} optional - {1}" -f $Name, $Hint)
    }
}

$InformationPreference = 'Continue'
Write-Information "AmisAd POC toolchain check - required toolchains:"
Test-Tool -Name 'bazel'   -Candidates @('bazelisk', 'bazel') -VersionArgs '--version' -Required $true  -Hint 'install bazelisk (https://github.com/bazelbuild/bazelisk); .bazelversion pins Bazel'
Test-Tool -Name 'rust'    -Candidates @('cargo')             -VersionArgs '--version' -Required $true  -Hint 'install rustup (https://rustup.rs)'
Test-Tool -Name 'node'    -Candidates @('node')              -VersionArgs '--version' -Required $true  -Hint 'install Node.js LTS (https://nodejs.org)'
Test-Tool -Name 'npm'     -Candidates @('npm')               -VersionArgs '--version' -Required $true  -Hint 'ships with Node.js'
Test-Tool -Name 'flutter' -Candidates @('flutter')           -VersionArgs '--version' -Required $true  -Hint 'install the Flutter SDK (https://flutter.dev)'
Write-Information 'Optional (needed for images/deploys, not for bazel build):'
Test-Tool -Name 'docker'  -Candidates @('docker')            -VersionArgs '--version' -Required $false -Hint 'needed by build/New-AmisAdContainerImage.ps1'
Test-Tool -Name 'helm'    -Candidates @('helm')              -VersionArgs 'version --short' -Required $false -Hint 'needed to lint/deploy workloads/'
Test-Tool -Name 'kubectl' -Candidates @('kubectl')           -VersionArgs 'version --client' -Required $false -Hint 'needed for cluster deploys'

if ($failures.Count -gt 0) {
    Write-Error ("Test-AmisAdToolchain FAILED - missing or unusable required toolchains: {0}" -f ($failures -join ', '))
    exit 1
}
Write-Information "Test-AmisAdToolchain OK - all required toolchains present"
