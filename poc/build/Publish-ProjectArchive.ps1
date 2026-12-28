<#PSScriptInfo
.VERSION 2027.01.01
.GUID 4293d062-596a-48e4-adf5-92844ed6854c
.AUTHOR Alisson Sol et al.
.Copyright (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad poc lab archive
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

# Publish a manual HEAD archive; see ../test.md#project-archive-helper.
#
# .PARAMETER yuruna_root
#   Yuruna framework checkout to publish into. Optional -- see
#   Resolve-YurunaRoot for the discovery order.
[CmdletBinding()]
param([string]$yuruna_root)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repo 'test/Import-AmisAdHostHelper.ps1')
$yuruna_root = Resolve-YurunaRoot -Explicit $yuruna_root
# The framework gives the archive folder in its data folder. The name of the
# data folder is different on macOS. The host service does not give this file.
$archive_dir = Resolve-AmisAdLocation -yuruna_root $yuruna_root -Name 'work/transfer/archive'
$null = New-Item -ItemType Directory -Path $archive_dir -Force
$out = Join-Path $archive_dir 'project-poc.tar.gz'
git -C $repo archive --format=tar.gz -o $out HEAD
if ($LASTEXITCODE -ne 0) { throw 'git archive failed' }
Write-Information "published $(git -C $repo rev-parse --short HEAD) -> $out" -InformationAction Continue
