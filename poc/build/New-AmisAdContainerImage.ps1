<#PSScriptInfo
.VERSION 2027.01.01
.GUID 4225655c-d88f-4930-8ec3-2289c3674595
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc docker images
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

# AmisAd POC container images. Not part of the `bazel build //...` gate -
# Docker can be absent on dev machines. Builds each service image from the
# workspace root (mandatory for the Dockerfiles) and optionally pushes.
[CmdletBinding()]
param(
    [string]$registry = 'localhost:5000',
    [switch]$push
)
$ErrorActionPreference = 'Stop'
$poc = Split-Path -Parent $PSScriptRoot

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Error 'docker not found - install Docker to build images'
    exit 1
}

$services = @(
    'seller-svc', 'resource-svc', 'ads-svc', 'insights-svc', 'platform-svc',
    'audit-svc', 'connect-svc', 'fabric-coordinator', 'identity-mock', 'ledger-svc'
)

Push-Location $poc
try {
    foreach ($svc in $services) {
        $tag = "$registry/amisad/${svc}:latest"
        docker build -f "components/services/$svc/Dockerfile" -t $tag .
        if ($LASTEXITCODE -ne 0) { throw "docker build failed for $svc" }
        if ($push) {
            docker push $tag
            if ($LASTEXITCODE -ne 0) { throw "docker push failed for $svc" }
        }
    }
    # slice-runtime image (runs on edge VMs, not in the cluster)
    $tag = "$registry/amisad/slice-runtime:latest"
    docker build -f 'components/edge/slice-runtime/Dockerfile' -t $tag .
    if ($LASTEXITCODE -ne 0) { throw 'docker build failed for slice-runtime' }
    if ($push) {
        docker push $tag
        if ($LASTEXITCODE -ne 0) { throw 'docker push failed for slice-runtime' }
    }

    Write-Information "New-AmisAdContainerImage OK - 11 images built$(if ($push) { ' and pushed' })" -InformationAction Continue
}
finally {
    Pop-Location
}
