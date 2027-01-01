<#PSScriptInfo
.VERSION 2027.01.01
.GUID 4216f4d7-1557-4e7a-b03c-530e2a763249
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad pssa-settings
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
.PRIVATEDATA
#>

@{
    # Use the framework rules for the analyzer. Keep the metadata for this repository.
    # See https://yuruna.link/4255e584-0003
    # tools/Analyzer.SilentCatch.psm1 is a copy of the framework rule for catch
    # blocks that discard the error. The analyzer uses the current directory to
    # resolve CustomRulePath. Run the analyzer from the repository root.

    IncludeDefaultRules = $true
    CustomRulePath = @('tools/Analyzer.SilentCatch.psm1')

    Rules = @{
        PSUseBOMForUnicodeEncodedFile = @{ Enable = $true }
    }
}
