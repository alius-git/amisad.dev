<#PSScriptInfo
.VERSION 2027.01.01
.GUID 42f1c95a-01eb-4f37-88ea-de8b8892d23d
.AUTHOR Alisson Sol et al.
.COPYRIGHT (c) 2026-2027 by Alisson Sol et al.
.TAGS amisad regression host demo
.LICENSEURI https://yuruna.link/license
.PROJECTURI https://amisad.com
#>

#requires -version 7
# Run with Invoke-Pester -Path test/AmisAd.Regression.Tests.ps1 (PowerShell 7, Pester 6).
# Fixtures do not import a real vault or run Docker/VM commands.

BeforeAll {
    $script:repo_root = Split-Path -Parent $PSScriptRoot
    $script:demo_script = @{
        'by-act' = 'Start-AmisAdByActDemo.ps1'
        'data-view' = 'Start-AmisAdDataViewDemo.ps1'
    }
    Import-Module (Join-Path $PSScriptRoot 'AmisAd.Lab.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $script:repo_root 'poc/demo/AmisAd.DemoHost.psm1') -Force -DisableNameChecking
    $script:fixture_root = Join-Path $TestDrive "framework with spaces and 'quotes'"
    [void](New-Item -ItemType Directory -Path $script:fixture_root)
    $script:logs = Join-Path $script:fixture_root 'logs'
    [void](New-Item -ItemType Directory -Path $script:logs)
    # A stand-in for the location function of the framework. It gives the
    # folders that the AmisAd host scripts use in the fixture checkout. It does
    # not accept other locations.
    $script:location_stand_in = @'
function Resolve-YurunaProcessLocation {
    param([string]$name, [string]$repo_root)
    if ($name -cnotin @('work/runtime', 'work/tmp', 'log/cycle', 'log/cycle/handoff')) { throw "unexpected location $name" }
    return (Join-Path $repo_root "data/$name")
}
Export-ModuleMember -Function Resolve-YurunaProcessLocation
'@
}

Describe 'Yuruna checkout discovery' {
    BeforeAll {
        # A framework checkout for discovery has the host contract and the
        # module with the location function.
        function Initialize-DiscoveryCheckout {
            param([Parameter(Mandatory)][string]$path)
            foreach ($marker in 'framework/runner/modules/Test.HostContract.psm1', 'framework/automation/Yuruna.Common.psm1') {
                New-Item -ItemType File -Path (Join-Path $path $marker) -Force | Out-Null
            }
            return (Resolve-Path -LiteralPath $path).Path
        }
        function Copy-DiscoveryHelper {
            param([Parameter(Mandatory)][string]$project_root)
            $helper = Join-Path $project_root 'test/Import-AmisAdHostHelper.ps1'
            New-Item -ItemType Directory -Path (Split-Path -Parent $helper) -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Import-AmisAdHostHelper.ps1') -Destination $helper
            return $helper
        }
    }
    BeforeEach {
        $script:saved_root = $env:YURUNA_ROOT
        $script:saved_config = $env:YURUNA_CONFIG_PATH
        $env:YURUNA_ROOT = $null
        $env:YURUNA_CONFIG_PATH = $null
        $script:workspace = Join-Path $TestDrive ('discovery ' + [guid]::NewGuid().ToString('N'))
    }
    AfterEach {
        $env:YURUNA_ROOT = $script:saved_root
        $env:YURUNA_CONFIG_PATH = $script:saved_config
    }

    It 'finds the checkout that contains this project in <data_folder>/work/project without a variable' -ForEach @(
        @{ data_folder = 'data' }
        @{ data_folder = 'data.nosync' }
    ) {
        $root = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'lab checkout')
        . (Copy-DiscoveryHelper -project_root (Join-Path $root "$data_folder/work/project"))
        Resolve-YurunaRoot | Should -Be $root
    }

    It 'finds the yuruna checkout next to this project without a variable' {
        $root = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'yuruna')
        . (Copy-DiscoveryHelper -project_root (Join-Path $script:workspace 'amisad.dev'))
        Resolve-YurunaRoot | Should -Be $root
    }

    It 'stops at a workspace with more than one framework checkout' {
        $nested = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'lab checkout')
        $null = Initialize-DiscoveryCheckout -Path (Join-Path $nested 'data/work/yuruna')
        . (Copy-DiscoveryHelper -project_root (Join-Path $nested 'data/work/project'))
        { Resolve-YurunaRoot } | Should -Throw '*more than one Yuruna framework checkout*'
    }

    It 'uses the explicit root before YURUNA_ROOT and the workspace' {
        $explicit = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'explicit checkout')
        $env:YURUNA_ROOT = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'variable checkout')
        $null = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'yuruna')
        . (Copy-DiscoveryHelper -project_root (Join-Path $script:workspace 'amisad.dev'))
        Resolve-YurunaRoot -Explicit $explicit | Should -Be $explicit
        Resolve-YurunaRoot | Should -Be $env:YURUNA_ROOT
    }

    It 'stops at an explicit root or a YURUNA_ROOT that is not a framework checkout' {
        $null = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'yuruna')
        $incomplete = Join-Path $script:workspace 'incomplete checkout'
        New-Item -ItemType File -Path (Join-Path $incomplete 'framework/runner/modules/Test.HostContract.psm1') -Force | Out-Null
        . (Copy-DiscoveryHelper -project_root (Join-Path $script:workspace 'amisad.dev'))
        { Resolve-YurunaRoot -Explicit $incomplete } | Should -Throw '*is not a Yuruna framework checkout*'
        $env:YURUNA_ROOT = $incomplete
        { Resolve-YurunaRoot } | Should -Throw '*is not a Yuruna framework checkout*'
    }

    It 'does not find the checkout from YURUNA_CONFIG_PATH' {
        $root = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace 'lab checkout')
        $env:YURUNA_CONFIG_PATH = Join-Path $root 'data/host/config/current/test.config.yml'
        New-Item -ItemType File -Path $env:YURUNA_CONFIG_PATH -Force | Out-Null
        . (Copy-DiscoveryHelper -project_root (Join-Path $script:workspace 'separate/amisad.dev'))
        { Resolve-YurunaRoot } | Should -Throw '*Could not locate the Yuruna framework checkout*'
    }

    It 'uses the location function of the given checkout when a module with the same name is loaded' {
        $roots = foreach ($name in 'first checkout', 'second checkout') {
            $root = Initialize-DiscoveryCheckout -Path (Join-Path $script:workspace $name)
            Set-Content -LiteralPath (Join-Path $root 'framework/automation/Yuruna.Common.psm1') -Value $script:location_stand_in
            $root
        }
        . (Copy-DiscoveryHelper -project_root (Join-Path $script:workspace 'amisad.dev'))
        $loaded = Import-Module (Join-Path $roots[0] 'framework/automation/Yuruna.Common.psm1') -PassThru -DisableNameChecking
        try {
            Resolve-AmisAdLocation -yuruna_root $roots[1] -Name 'work/runtime' | Should -Be (Join-Path $roots[1] 'data/work/runtime')
            Resolve-AmisAdLocation -yuruna_root $roots[0] -Name 'log/cycle' | Should -Be (Join-Path $roots[0] 'data/log/cycle')
        } finally {
            Remove-Module -ModuleInfo $loaded -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'AmisAd guest deployment contracts' {
    BeforeAll {
        $script:contract_python = $null
        foreach ($candidate in @(Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue)) {
            if ($candidate.Source -match '[\\/]WindowsApps[\\/]') { continue }
            $probe = [Diagnostics.Process]::new()
            $started = $false
            try {
                $probe.StartInfo = [Diagnostics.ProcessStartInfo]::new()
                $probe.StartInfo.FileName = $candidate.Source
                $probe.StartInfo.UseShellExecute = $false
                $probe.StartInfo.RedirectStandardOutput = $true
                $probe.StartInfo.RedirectStandardError = $true
                $probe.StartInfo.ArgumentList.Add('-c')
                $probe.StartInfo.ArgumentList.Add('import sys; print(sys.version_info[0])')
                $started = $probe.Start()
                if ($started -and $probe.WaitForExit(5000) -and $probe.ExitCode -eq 0 -and
                    $probe.StandardOutput.ReadToEnd().Trim() -eq '3') {
                    $script:contract_python = $candidate.Source
                    break
                }
            } catch {
                # A launcher or unavailable alias is not a usable interpreter.
                $script:contract_python = $null
            } finally {
                if ($started -and -not $probe.HasExited) { $probe.Kill($true) }
                $probe.Dispose()
            }
        }
    }

    It 'passes the native <suite> contracts' -TestCases @(
        @{ suite = 'bash_contracts.py' }
        @{ suite = 'build_contracts.py' }
        @{ suite = 'check_messages.py' }
        @{ suite = 'cluster_ready_contracts.py' }
        @{ suite = 'database_secret_contracts.py' }
        @{ suite = 'download_contracts.py' }
        @{ suite = 'http_shutdown_contracts.py' }
        @{ suite = 'image_import_contracts.py' }
        @{ suite = 'nats_installer_contracts.py' }
        @{ suite = 'slice_runtime_stop_contracts.py' }
        @{ suite = 'workload_contracts.py' }
    ) {
        param($suite)
        if (-not $script:contract_python) {
            Set-ItResult -Skipped -Because 'A runnable Python 3 interpreter is required.'
            return
        }
        $output = & $script:contract_python -B (Join-Path $script:repo_root "poc/test/$suite") -v 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    # These tests start the services that cargo builds. Without the build, they
    # skip with this cause and do not stop the suite.
    It 'passes the <suite> contracts against the built services' -TestCases @(
        @{ suite = 'service_contracts.py'; binary = 'seller-svc' }
        @{ suite = 'slice_runtime_http_contracts.py'; binary = 'slice-runtime' }
    ) {
        param($suite, $binary)
        $bin = if ($env:AMISAD_BIN_DIR) { $env:AMISAD_BIN_DIR } else { Join-Path $script:repo_root 'poc/target/debug' }
        if (-not $script:contract_python) {
            Set-ItResult -Skipped -Because 'A runnable Python 3 interpreter is required.'
            return
        }
        $binary_name = if ($IsWindows) { "$binary.exe" } else { $binary }
        if (-not (Test-Path -LiteralPath (Join-Path $bin $binary_name))) {
            Set-ItResult -Skipped -Because "the services are not built: run cargo build --workspace --locked in poc/ (or set AMISAD_BIN_DIR)"
            return
        }
        $output = & $script:contract_python -B (Join-Path $script:repo_root "poc/test/$suite") -v 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    It 'passes the database policy contracts against a live policy endpoint' {
        if (-not $env:DATABASE_POLICY_URL -or -not $script:contract_python) {
            Set-ItResult -Skipped -Because 'set DATABASE_POLICY_URL to a running database policy service to run these contracts'
            return
        }
        $output = & $script:contract_python -B (Join-Path $script:repo_root 'poc/test/database_policy_contracts.py') -v 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    It 'passes the <program> Node contracts' -TestCases @(
        @{ program = 'poc/test/deep_find_contracts.cjs' }
        @{ program = 'poc/test/demo_script_contracts.cjs' }
        @{ program = 'poc/test/demo_polling_contracts.cjs' }
    ) {
        param($program)
        if (-not (Get-Command node -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because 'Node.js is required.'
            return
        }
        $output = & node (Join-Path $script:repo_root $program) 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    It 'passes the browser contracts against the built web SPA' {
        $chrome = if ($env:CHROME_PATH) { $env:CHROME_PATH } else { (Get-Command chromium, google-chrome, chrome -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
        $dist = Join-Path $script:repo_root 'poc/components/apps/web-spa/dist'
        if (-not (Get-Command node -CommandType Application -ErrorAction SilentlyContinue) -or -not $chrome -or -not (Test-Path -LiteralPath $dist)) {
            Set-ItResult -Skipped -Because 'needs Node.js, Chrome or Chromium, and the web SPA built into poc/components/apps/web-spa/dist'
            return
        }
        $output = & node (Join-Path $script:repo_root 'poc/test/low_browser_contracts.cjs') 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }

    # On Linux, Chrome writes crash reports below the configuration folder of
    # the user. When the home folder has no .pki/nssdb folder, Chrome also
    # makes a certificate database below the data folder of the user. This
    # occurs also with --user-data-dir. The browser check must keep these
    # files in its profile, which it removes. A host can have .pki/nssdb.
    # Thus the test gives a home folder without it.
    It 'keeps the browser files out of the configuration folder and the data folder of the user' -Skip:(-not $IsLinux) {
        $chrome = if ($env:CHROME_PATH) { $env:CHROME_PATH } else { (Get-Command chromium, google-chrome, chrome -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
        $dist = Join-Path $script:repo_root 'poc/components/apps/web-spa/dist'
        if (-not (Get-Command node -CommandType Application -ErrorAction SilentlyContinue) -or -not $chrome -or -not (Test-Path -LiteralPath $dist)) {
            Set-ItResult -Skipped -Because 'needs Node.js, Chrome or Chromium, and the web SPA built into poc/components/apps/web-spa/dist'
            return
        }
        $user_config = Join-Path $TestDrive 'user-config'
        $user_data = Join-Path $TestDrive 'user-data'
        $user_home = Join-Path $TestDrive 'user-home'
        [void](New-Item -ItemType Directory -Path $user_config, $user_data, $user_home)
        $saved = @{ XDG_CONFIG_HOME = $env:XDG_CONFIG_HOME; XDG_DATA_HOME = $env:XDG_DATA_HOME; HOME = $env:HOME }
        try {
            $env:XDG_CONFIG_HOME = $user_config
            $env:XDG_DATA_HOME = $user_data
            $env:HOME = $user_home
            $output = & node (Join-Path $script:repo_root 'poc/test/low_browser_contracts.cjs') 2>&1
            $exit_code = $LASTEXITCODE
        } finally {
            foreach ($name in $saved.Keys) { Set-Item -LiteralPath "Env:$name" -Value $saved[$name] }
        }
        $exit_code | Should -Be 0 -Because ($output -join "`n")
        @(Get-ChildItem -LiteralPath $user_config, $user_data -Recurse -Force).FullName | Should -BeNullOrEmpty -Because 'the browser must write its files only in its profile'
    }

    It 'gives the browser a TMPDIR folder in a short profile and keeps TMPDIR for a long profile' -Skip:(-not $IsLinux) {
        if (-not (Get-Command node -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because 'Node.js is required.'
            return
        }
        $check = @'
const { browserEnvironment } = require(process.argv[1]);
const short = browserEnvironment('short-profile');
const long = browserEnvironment(process.argv[2]);
console.log(JSON.stringify({ temp: short.TMPDIR, data: short.XDG_DATA_HOME, made: require('node:fs').existsSync('short-profile/t'), kept: long.TMPDIR === process.env.TMPDIR }));
'@
        $long_profile = Join-Path $TestDrive ('amisad-browser-' + ('x' * 60))
        # The path of a suite TestDrive is too long for the TMPDIR of a browser.
        # Thus a relative path gives the short profile.
        Push-Location -LiteralPath $TestDrive
        try {
            $output = & node -e $check (Join-Path $script:repo_root 'poc/test/low_browser_contracts.cjs') $long_profile 2>&1
            $exit_code = $LASTEXITCODE
        } finally {
            Pop-Location
        }
        $exit_code | Should -Be 0 -Because ($output -join "`n")
        $result = ($output -join "`n") | ConvertFrom-Json
        $result.temp | Should -BeExactly 'short-profile/t'
        $result.data | Should -BeExactly 'short-profile/xdg-data'
        $result.made | Should -BeTrue
        $result.kept | Should -BeTrue
    }

    It 'gives exit code <code> from the translation check after a change of <change>' -ForEach @(
        @{ change = 'the first copyright years'; from = '(c) 2001 by'; to = '(c) 2001-2002 by'; code = 0 }
        @{ change = 'the copyright owner'; from = 'by the owner'; to = 'by a new owner'; code = 1 }
        @{ change = 'the years in a sentence'; from = 'from 2001 to 2002'; to = 'from 2001 to 2003'; code = 1 }
    ) {
        if (-not $script:contract_python) {
            Set-ItResult -Skipped -Because 'A runnable Python 3 interpreter is required.'
            return
        }
        # The check compares the copyright lines of the two files. Thus, each change is in the two files.
        $root = Join-Path $TestDrive "translation-$($change -replace '\W', '-')"
        $files = 'poc/test.md', 'docs/pt-BR/poc/test.md' | ForEach-Object { Join-Path $root $_ }
        $body = "# Test`n`nThe record is from 2001 to 2002.`n`nCopyright (c) 2001 by the owner.`n"
        foreach ($file in $files) {
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $file))
            [IO.File]::WriteAllText($file, $body)
        }
        $check = @('-B', (Join-Path $script:repo_root 'tools/Test-DocTranslation.py'), '--root', $root, '--source', 'poc/test.md')
        $output = & $script:contract_python @check --record-machine 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")

        foreach ($file in $files) { [IO.File]::WriteAllText($file, $body.Replace($from, $to)) }
        $output = & $script:contract_python @check 2>&1
        $LASTEXITCODE | Should -Be $code -Because ($output -join "`n")
        if ($code) { $output -join "`n" | Should -BeExactly 'poc/test.md: recorded source is not current' }
    }

    It 'passes the host helper contracts' {
        $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $script:repo_root 'poc/test/Invoke-AmisAdHostContractTest.ps1') 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
    }
}

Describe 'AmisAd build wrappers' {
    It 'installs the web SPA from its lock file with dependency scripts disabled' {
        $build = Get-Content -LiteralPath (Join-Path $script:repo_root 'poc/components/apps/web-spa/build.sh')
        $installs = @($build | Where-Object { $_ -match '^\s*npm\s+(install|i|ci)\b' })
        $installs.Count | Should -Be 1
        $installs[0] | Should -Match '^\s*npm ci\b' -Because 'npm install rewrites the lock when package.json disagrees'
        $installs[0] | Should -Match '--ignore-scripts\b' -Because 'transitive lifecycle scripts would run on the build host'
    }
}

Describe 'AmisAd host commands with an unknown parameter name' {
    # A script without [CmdletBinding()] puts an unknown name in $args and continues.
    # Thus a misspelled option has no effect and gives no error.
    It '<command> refuses a misspelled option' -ForEach @(
        foreach ($path in 'test/Initialize-AmisAdLab.ps1', 'test/Clear-AmisAdLab.ps1', 'poc/build/Invoke-AmisAdBuild.ps1',
            'poc/build/Invoke-AmisAdScenarioSuite.ps1', 'poc/build/New-AmisAdContainerImage.ps1', 'poc/build/Publish-ProjectArchive.ps1',
            'poc/build/Test-AmisAdToolchain.ps1',
            'poc/demo/by-act/Start-AmisAdByActDemo.ps1', 'poc/demo/data-view/Start-AmisAdDataViewDemo.ps1') { @{ command = $path } }
    ) {
        $block = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repo_root $command), [ref]$null, [ref]$null).ParamBlock
        $block | Should -Not -BeNullOrEmpty -Because 'without a parameter block, the script ignores the option'
        # The parameter block without the operation. The call uses the PowerShell binder.
        $binder = [scriptblock]::Create((@($block.Attributes) + $block | ForEach-Object { $_.Extent.Text }) -join "`n")
        { & $binder -YurunaRot 'value' } | Should -Throw -ExceptionType ([Management.Automation.ParameterBindingException]) -ExpectedMessage "*'YurunaRot'*"
    }
}

Describe 'AmisAd project archive publisher' {
    It 'writes the archive in work/transfer/archive of the data folder, not in the checkout root' {
        $framework = Join-Path $TestDrive 'archive framework'
        $project = Join-Path $TestDrive 'archive project'
        New-Item -ItemType File -Path (Join-Path $framework 'framework/runner/modules/Test.HostContract.psm1') -Force | Out-Null
        # The stand-in gives the archive folder of the fixture checkout and
        # rejects all other locations.
        $common = Join-Path $framework 'framework/automation/Yuruna.Common.psm1'
        New-Item -ItemType Directory -Path (Split-Path -Parent $common) -Force | Out-Null
        Set-Content -LiteralPath $common -Value @'
function Resolve-YurunaProcessLocation {
    param([string]$name, [string]$repo_root)
    if ($name -cne 'work/transfer/archive') { throw "unexpected location $name" }
    return (Join-Path $repo_root 'data/work/transfer/archive')
}
Export-ModuleMember -Function Resolve-YurunaProcessLocation
'@
        foreach ($file in 'test/Import-AmisAdHostHelper.ps1', 'poc/build/Publish-ProjectArchive.ps1') {
            $target = Join-Path $project $file
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $script:repo_root $file) -Destination $target
        }
        & git -C $project init --quiet 2>&1 | Out-Null
        & git -C $project add -A 2>&1 | Out-Null
        & git -C $project -c user.name=fixture -c user.email=fixture@example.invalid commit --quiet -m fixture 2>&1 | Out-Null
        $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $project 'poc/build/Publish-ProjectArchive.ps1') -yuruna_root $framework 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output | Out-String)
        $archive = Join-Path $framework 'data/work/transfer/archive/project-poc.tar.gz'
        $archive | Should -Exist
        Join-Path $framework 'project-poc.tar.gz' | Should -Not -Exist
        # GNU tar reads the colon of a drive letter as a remote host.
        Push-Location -LiteralPath (Split-Path -Parent $archive)
        try { $names = @(& tar -tzf 'project-poc.tar.gz') } finally { Pop-Location }
        $names | Should -Contain 'poc/build/Publish-ProjectArchive.ps1'
    }

    It 'names no URL for the archive' {
        foreach ($file in 'poc/test.md', 'docs/pt-BR/poc/test.md', 'poc/build/Publish-ProjectArchive.ps1') {
            Get-Content -Raw -LiteralPath (Join-Path $script:repo_root $file) | Should -Not -Match '/yuruna-repo/project-poc\.tar\.gz' -Because "$file must not name a URL that the host service does not give"
        }
    }
}

Describe 'AmisAd changelog' {
    It 'gives each release one heading, with the newest release first' {
        $text = Get-Content -LiteralPath (Join-Path $script:repo_root 'docs/CHANGELOG.md') -Raw
        $releases = @([regex]::Matches($text, '(?m)^## (\d+(?:\.\d+){2,3})\r?$') | ForEach-Object { [version]$_.Groups[1].Value })
        $releases | Should -Not -BeNullOrEmpty
        $releases -join ' ' | Should -BeExactly (($releases | Sort-Object -Descending -Unique) -join ' ')
    }
}

Describe 'AmisAd analyzer settings' {
    It 'report a catch block that discards the error through the repository''s own rule' {
        if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            Set-ItResult -Skipped -Because 'PSScriptAnalyzer is not installed on this host'
            return
        }
        # The analyzer resolves CustomRulePath against the current location.
        Push-Location -LiteralPath $script:repo_root
        try {
            $found = @(Invoke-ScriptAnalyzer -ScriptDefinition "try { Get-Item -LiteralPath x } catch { `$null = `$_ }`n" `
                    -Settings (Join-Path $script:repo_root 'PSScriptAnalyzerSettings.psd1') -ErrorAction Stop)
        } finally {
            Pop-Location
        }
        @($found | ForEach-Object RuleName) | Should -Contain 'Measure-SilentCatch'
    }
}

Describe 'AmisAd child process boundaries' {
    BeforeAll {
        $script:sweep = Join-Path $script:fixture_root 'sweep.ps1'
        @'
param([string[]]$prefix)
ConvertTo-Json -InputObject ([ordered]@{ prefix = $prefix; extra = $args }) -Compress |
    Add-Content -LiteralPath (Join-Path $PSScriptRoot 'prefixes.jsonl')
if ($prefix[0] -eq 'fail-') { exit 17 }
exit 0
'@ | Set-Content -LiteralPath $script:sweep
        $script:sequence = Join-Path $script:fixture_root 'sequence.ps1'
        @'
param([string]$sequence, [switch]$no_project_clone, [switch]$skip_pre_cycle_config_check)
ConvertTo-Json -InputObject ([ordered]@{ sequence = $sequence; no_project_clone = [bool]$no_project_clone; skip_pre_cycle_config_check = [bool]$skip_pre_cycle_config_check }) -Compress
for ($i = 0; $i -lt 2000; $i++) {
    [Console]::Out.WriteLine('out:' + ('x' * 100))
    [Console]::Error.WriteLine('err:' + ('y' * 100))
}
exit 23
'@ | Set-Content -LiteralPath $script:sequence
    }

    It 'delivers every cleanup prefix literally rather than as comma-bearing native arguments' {
        $result = @(Invoke-AmisAdCleanup -sweep_script $script:sweep -Prefix @('amisad-', 'amisad.', 'test-') -log_dir $script:logs)
        $result.Count | Should -Be 1
        $result[0] | Should -Be 0
        $records = @(Get-Content -LiteralPath (Join-Path $script:fixture_root 'prefixes.jsonl') | ConvertFrom-Json)
        ($records.prefix -join '|') | Should -Be 'amisad-|amisad.|test-'
        foreach ($record in $records) {
            $record.prefix.Count | Should -Be 1
            $record.extra.Count | Should -Be 0
        }
    }

    It 'stops cleanup on child failure without invoking the remaining prefix' {
        $path = Join-Path $script:fixture_root 'prefixes.jsonl'
        Clear-Content -LiteralPath $path
        Invoke-AmisAdCleanup -sweep_script $script:sweep -Prefix @('first-', 'fail-', 'never-') -log_dir $script:logs | Should -Be 17
        $records = @(Get-Content -LiteralPath $path | ConvertFrom-Json)
        ($records.prefix -join '|') | Should -Be 'first-|fail-'
    }

    It 'refuses an empty prefix before any sweep starts' {
        $path = Join-Path $script:fixture_root 'prefixes.jsonl'
        Clear-Content -LiteralPath $path
        { Invoke-AmisAdCleanup -sweep_script $script:sweep -Prefix @('first-', ' ') -log_dir $script:logs } | Should -Throw
        (Get-Content -LiteralPath $path -Raw) | Should -BeNullOrEmpty
    }

    It 'preserves paths and arguments with spaces while draining both output pipes' {
        $result = @(Invoke-AmisAdStage -Name 'test stage' -Sequence 'sequence with spaces' -host_platform 'host.ubuntu.kvm' `
            -sequence_script $script:sequence -log_dir $script:logs -no_project_clone -skip_pre_cycle_config_check)
        $result.Count | Should -Be 1
        $result[0] | Should -Be 23
        $output = @(Get-Content -LiteralPath (Join-Path $script:logs 'test stage.out.log'))
        $record = $output[0] | ConvertFrom-Json
        $record.sequence | Should -Be 'sequence with spaces'
        $record.no_project_clone | Should -BeTrue
        $record.skip_pre_cycle_config_check | Should -BeTrue
        $output.Count | Should -Be 2001
        @(Get-Content -LiteralPath (Join-Path $script:logs 'test stage.err.log')).Count | Should -Be 2000
    }

    It 'keeps project cloning enabled when the caller has not opted out' {
        Invoke-AmisAdStage -Name 'default stage' -Sequence 'default' -host_platform 'host.macos.utm' `
            -sequence_script $script:sequence -log_dir $script:logs | Should -Be 23
        $record = Get-Content -LiteralPath (Join-Path $script:logs 'default stage.out.log') -TotalCount 1 | ConvertFrom-Json
        $record.no_project_clone | Should -BeFalse
        $record.skip_pre_cycle_config_check | Should -BeFalse
    }
}

Describe 'AmisAd shared VM start helper' {
    BeforeAll {
        $fixture_module = Join-Path $script:fixture_root 'AmisAdFixtureHost.psm1'
        @'
$script:accept = $true
$script:state = 'running'
$script:kind = ''
$script:control_hung = $false
function Start-YurunaVM {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$vm_name)
    if ($PSCmdlet.ShouldProcess($vm_name, 'fixture start')) {
        $record = @{ success = $script:accept; error_message = 'fixture refused' }
        if ($script:kind) { $record['kind'] = $script:kind; $record['control_hung'] = $script:control_hung }
        return $record
    }
}
function Get-VMState {
    param([string]$vm_name)
    $null = $vm_name
    return $script:state
}
Export-ModuleMember -Function Start-YurunaVM, Get-VMState
'@ | Set-Content -LiteralPath $fixture_module
        Import-Module $fixture_module -Global -Force
    }

    AfterAll { Remove-Module AmisAdFixtureHost -Force }

    It 'finds the explicitly initialized global host contract from module scope' {
        $result = Start-AmisAdVM -Name 'fixture-vm' -Confirm:$false
        $result.started | Should -BeTrue
        $result.vm_startup_error | Should -BeNullOrEmpty
    }

    It 'propagates a refused start rather than treating a status record as success' {
        & (Get-Module AmisAdFixtureHost) { $script:accept = $false }
        $result = Start-AmisAdVM -Name 'fixture-vm' -Confirm:$false
        $result.started | Should -BeFalse
        $result.vm_startup_error | Should -Be 'fixture refused'
        $result.ContainsKey('reason') | Should -BeFalse
    }

    It 'requires observed running state even when the start request succeeds' {
        & (Get-Module AmisAdFixtureHost) { $script:accept = $true; $script:state = 'stopped' }
        $result = Start-AmisAdVM -Name 'fixture-vm' -running_timeout_seconds 0 -Confirm:$false
        $result.started | Should -BeFalse
        $result.vm_startup_error | Should -Match "VM is 'stopped'"
        $result.kind | Should -Be 'not-running'
        $result.control_hung | Should -BeFalse
    }

    It 'reads the failure kind and the control verdict a driver puts in its record' {
        & (Get-Module AmisAdFixtureHost) { $script:accept = $false; $script:state = 'stopped'; $script:kind = 'apple-event'; $script:control_hung = $true }
        try {
            $result = Start-AmisAdVM -Name 'fixture-vm' -Confirm:$false
            $result.started | Should -BeFalse
            $result.kind | Should -Be 'apple-event'
            $result.control_hung | Should -BeTrue
        } finally {
            & (Get-Module AmisAdFixtureHost) { $script:kind = ''; $script:control_hung = $false }
        }
    }

    It 'reads a record without those fields as an ordinary refusal' {
        & (Get-Module AmisAdFixtureHost) { $script:accept = $false; $script:state = 'stopped' }
        $result = Start-AmisAdVM -Name 'fixture-vm' -Confirm:$false
        $result.kind | Should -Be 'none'
        $result.control_hung | Should -BeFalse
    }

    It 'preserves the VM identity, numeric error and capacity evidence from a refused start' {
        Mock Start-YurunaVM -ModuleName AmisAd.Lab -MockWith {
            @{ success = $false; error_message = 'C: cannot allocate 12 GiB'; kind = 'storage-capacity';
               error_code = '0x80070070'; host_storage = @{ status = 'insufficient'; required_bytes = 12GB; free_bytes = 9GB };
               host_memory = @{ available_bytes = 24GB } }
        }
        $result = Start-AmisAdVM -Name 'amisad-core' -Confirm:$false
        $result.started | Should -BeFalse
        $result.vm_name | Should -Be 'amisad-core'
        $result.error_code | Should -Be '0x80070070'
        $result.host_storage.required_bytes | Should -Be 12GB
        $result.host_storage.free_bytes | Should -Be 9GB
        $result.host_memory.available_bytes | Should -Be 24GB
    }

    It 'recognizes older driver <error_code> without requiring new result fields' -ForEach @(
        @{ error_code = '0x80070070' }
        @{ error_code = '0x80070027' }
    ) {
        $script:driver_disk_full_code = $error_code
        Mock Start-YurunaVM -ModuleName AmisAd.Lab -MockWith {
            @{ success = $false; error_message = "The system could not allocate VMRS ($script:driver_disk_full_code)." }
        }
        $result = Start-AmisAdVM -Name 'amisad-core' -Confirm:$false
        $result.started | Should -BeFalse
        $result.error_code | Should -Be $error_code
        $result.kind | Should -Be 'storage-capacity'
    }
}

Describe 'AmisAd edge admission' {
    It 'stops after numeric disk-full <error_code> without a classified failure kind' -ForEach @(
        @{ error_code = '0x80070070' }
        @{ error_code = '0x80070027' }
    ) {
        $script:driver_disk_full_code = $error_code
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -MockWith {
            @{ started = $false; vm_startup_error = 'VMRS volume full'; kind = 'none'; error_code = $script:driver_disk_full_code }
        }
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.state['amisad-edge-a'].attempts | Should -Be 1
        $result.state['amisad-edge-a'].error_code | Should -Be $error_code
        $result.state['amisad-edge-b'].attempts | Should -Be 0
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -Times 1 -Exactly
        Should -Invoke Start-Sleep -ModuleName AmisAd.Lab -Times 0 -Exactly
    }

    It 'stops after a storage refusal and preserves its evidence without blind retries' {
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -MockWith {
            @{ started = $false; vm_startup_error = 'VMRS volume full'; kind = 'storage-capacity'; error_code = '0x80070070';
               vm_name = 'amisad-edge-a'; host_storage = @{ status = 'insufficient'; free_bytes = 1GB } }
        }
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.state['amisad-edge-a'].attempts | Should -Be 1
        $result.state['amisad-edge-a'].host_storage.free_bytes | Should -Be 1GB
        $result.state['amisad-edge-b'].attempts | Should -Be 0
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -Times 1 -Exactly
        Should -Invoke Start-Sleep -ModuleName AmisAd.Lab -Times 0 -Exactly
        $failure = Get-AmisAdEdgeFailure -edge_startup $result
        $failure.failure_class | Should -Be 'provisioning_failure'
        $failure.dependency_failures[0].error_code | Should -Be '0x80070070'
        $failure.dependency_failures[0].host_storage.free_bytes | Should -Be 1GB
    }

    BeforeEach {
        $script:edge_trace = [System.Collections.Generic.List[string]]::new()
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -MockWith {
            param($name)
            $script:edge_trace.Add("start:$name")
            return @{ started = $true; vm_startup_error = $null }
        }
        Mock Remove-Item -ModuleName AmisAd.Lab -MockWith { }
        Mock Start-Sleep -ModuleName AmisAd.Lab -MockWith { }
        Mock Test-Path -ModuleName AmisAd.Lab -MockWith { $true }
        Mock Get-Item -ModuleName AmisAd.Lab -MockWith {
            param($LiteralPath)
            $script:edge_trace.Add("report:$LiteralPath")
            return [pscustomobject]@{ LastWriteTime = (Get-Date).AddMinutes(1) }
        }
        Mock Get-Content -ModuleName AmisAd.Lab -MockWith {
            param($LiteralPath)
            if ($LiteralPath -like '*edge-b*') { return '192.0.2.12' }
            return '192.0.2.11'
        }
    }

    It 'starts both edges before waiting and returns their fresh addresses' {
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeTrue
        $result.address['amisad-edge-a'] | Should -Be '192.0.2.11'
        $result.address['amisad-edge-b'] | Should -Be '192.0.2.12'
        # When each report was written is kept for the failure evidence.
        $result.reported_at['amisad-edge-a'] | Should -Match 'Z$' -Because 'the report time is recorded in UTC'
        ($result.lines -join "`n") | Should -Match 'amisad-edge-a reported 192\.0\.2\.11 at '
        $script:edge_trace[0] | Should -Be 'start:amisad-edge-a'
        $script:edge_trace[1] | Should -Be 'start:amisad-edge-b'
    }

    It 'retains the start failure and refuses admission when an edge never starts' {
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-b' } -MockWith {
            return @{ started = $false; vm_startup_error = 'fixture start denied' }
        }
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.missing | Should -Contain 'amisad-edge-b'
        $result.state['amisad-edge-b'].vm_startup_error | Should -Be 'fixture start denied'
        $result.address.ContainsKey('amisad-edge-b') | Should -BeFalse
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-b' } -Times 3 -Exactly
    }

    It 'rejects a stale, blank, or malformed report (<case>)' -TestCases @(
        @{ case = 'stale'; stale = $true; address = '192.0.2.11' }
        @{ case = 'blank'; stale = $false; address = '' }
        @{ case = 'malformed'; stale = $false; address = 'not an address' }
    ) {
        param($case, $stale, $address)
        $null = @($case, $stale, $address)
        Mock Get-Item -ModuleName AmisAd.Lab -MockWith {
            return [pscustomobject]@{ LastWriteTime = if ($stale) { (Get-Date).AddHours(-1) } else { (Get-Date).AddMinutes(1) } }
        }.GetNewClosure()
        Mock Get-Content -ModuleName AmisAd.Lab -MockWith { return $address }.GetNewClosure()
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.missing.Count | Should -Be 2
        $result.address.Count | Should -Be 0
    }

    It 'does not remove reports or start VMs during a rehearsal' {
        $null = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -WhatIf
        Should -Invoke Remove-Item -ModuleName AmisAd.Lab -Times 0 -Exactly
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -Times 0 -Exactly
    }

    It 'stops at a start that reports the control channel hung and skips the remaining edge' {
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-a' } -MockWith {
            return @{ started = $false; vm_startup_error = 'UTM control channel stopped acting'; kind = 'apple-event'; control_hung = $true }
        }
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.control_hung | Should -BeTrue
        $result.hung_edge | Should -Be 'amisad-edge-a'
        $result.missing | Should -Contain 'amisad-edge-a'
        $result.missing | Should -Contain 'amisad-edge-b'
        $result.state['amisad-edge-a'].kind | Should -Be 'apple-event'
        $result.state['amisad-edge-a'].attempts | Should -Be 1
        $result.state['amisad-edge-b'].vm_startup_error | Should -Match 'not attempted.*amisad-edge-a'
        $result.state['amisad-edge-b'].attempts | Should -Be 0
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-a' } -Times 1 -Exactly
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-b' } -Times 0 -Exactly
        ($result.lines -join "`n") | Should -Match 'no further start is attempted'
    }

    It 'keeps retrying a refusal that does not report the channel hung' {
        Mock Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-b' } -MockWith {
            return @{ started = $false; vm_startup_error = 'denied'; kind = 'apple-event'; control_hung = $false }
        }
        $result = Start-AmisAdEdge -log_root $script:logs -ready_timeout_seconds 0 -Confirm:$false
        $result.ok | Should -BeFalse
        $result.control_hung | Should -BeFalse
        $result.state['amisad-edge-b'].kind | Should -Be 'apple-event'
        $result.state['amisad-edge-b'].attempts | Should -Be 3
        Should -Invoke Start-AmisAdVM -ModuleName AmisAd.Lab -ParameterFilter { $name -eq 'amisad-edge-b' } -Times 3 -Exactly
    }
}

Describe 'AmisAd edge failure classification' {
    BeforeAll {
        function Get-EdgeStartupFixture {
            param([hashtable]$state, [string[]]$missing, [bool]$control_hung = $false, [string]$hung_edge = '')
            return @{ ok = $false; state = $state; address = @{}; missing = $missing; lines = [string[]]@(); control_hung = $control_hung; hung_edge = $hung_edge }
        }
    }

    It 'files a hung control channel as hypervisor_unresponsive, naming the edge that saw it' {
        $startup = Get-EdgeStartupFixture -control_hung $true -hung_edge 'amisad-edge-a' -Missing @('amisad-edge-a', 'amisad-edge-b') -State @{
            'amisad-edge-a' = @{ started = $false; ready = $false; vm_startup_error = 'control channel stopped acting'; kind = 'apple-event'; attempts = 1 }
            'amisad-edge-b' = @{ started = $false; ready = $false; vm_startup_error = 'not attempted: the hypervisor control channel stopped acting on start requests (reported for amisad-edge-a)'; kind = 'apple-event'; attempts = 0 }
        }
        $failure = Get-AmisAdEdgeFailure -edge_startup $startup
        $failure.failure_class | Should -Be 'hypervisor_unresponsive'
        $failure.error_message | Should -Match 'first seen on amisad-edge-a'
        $failure.error_message | Should -Match 'amisad-edge-b \(not attempted'
        $failure.dependency_failures.Count | Should -Be 2
        $failure.dependency_failures[0].area | Should -Be 'amisad-edge'
        $failure.dependency_failures[0].vm_name | Should -Be 'amisad-edge-a'
        $failure.dependency_failures[0].outcome | Should -Be 'start-not-acted'
        $failure.dependency_failures[0].kind | Should -Be 'apple-event'
        $failure.dependency_failures[0].attempts | Should -Be 1
    }

    It 'files every other way an edge stays down as provisioning_failure with one row per edge' {
        $startup = Get-EdgeStartupFixture -Missing @('amisad-edge-a', 'amisad-edge-b') -State @{
            'amisad-edge-a' = @{ started = $true; ready = $false; vm_startup_error = 'started but did not report a new valid IP address'; kind = 'none'; attempts = 1 }
            'amisad-edge-b' = @{ started = $false; ready = $false; vm_startup_error = "start reported success but the VM is 'stopped' after 60s"; kind = 'not-running'; attempts = 3 }
        }
        $failure = Get-AmisAdEdgeFailure -edge_startup $startup
        $failure.failure_class | Should -Be 'provisioning_failure'
        $failure.error_message | Should -Match '^Region edges are not live: amisad-edge-a \(started but did not report'
        $rows = @{}
        foreach ($row in $failure.dependency_failures) { $rows[$row.vm_name] = $row }
        $rows['amisad-edge-a'].outcome | Should -Be 'no-ip-report'
        $rows['amisad-edge-b'].outcome | Should -Be 'start-failed'
        $rows['amisad-edge-b'].attempts | Should -Be 3
        $rows['amisad-edge-b'].detail | Should -Match "VM is 'stopped'"
    }

    It 'reads a state recorded by an older module without the new fields' {
        $startup = Get-EdgeStartupFixture -Missing @('amisad-edge-b') -State @{ 'amisad-edge-b' = @{ started = $false; ready = $false; vm_startup_error = 'fixture start denied' } }
        $startup.Remove('control_hung'); $startup.Remove('hung_edge')
        $failure = Get-AmisAdEdgeFailure -edge_startup $startup
        $failure.failure_class | Should -Be 'provisioning_failure'
        $failure.dependency_failures[0].kind | Should -Be 'none'
        $failure.dependency_failures[0].attempts | Should -Be 0
    }
}

Describe 'AmisAd lab failure record' {
    BeforeAll {
        $script:record_framework = Join-Path $TestDrive 'record-framework'
        $modules_dir = Join-Path $script:record_framework 'framework/runner/modules'
        New-Item -ItemType Directory -Path $modules_dir -Force | Out-Null
        foreach ($name in 'Test.SequenceFailureState', 'Test.StateFile') {
            "function Get-$($name -replace '\.', '')Marker { return '$name' }`nExport-ModuleMember -Function Get-$($name -replace '\.', '')Marker" |
                Set-Content -LiteralPath (Join-Path $modules_dir "$name.psm1")
        }
        @'
function Write-CycleInfraFailure {
    param([string]$stage, [string]$failure_class, [string]$severity, [string]$guest_key, [string]$vm_name, [string]$error_message, [string]$host_platform, [hashtable]$host_memory, [hashtable[]]$dependency_failures = @())
    $captured = @{ stage = $stage; failure_class = $failure_class; severity = $severity; guest_key = $guest_key; vm_name = $vm_name; host_memory = $host_memory; error_message = $error_message; host_platform = $host_platform; dependency_failures = @($dependency_failures) }
    $captured | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $env:YURUNA_LOG_DIR 'captured.json')
}
Export-ModuleMember -Function Write-CycleInfraFailure
'@ | Set-Content -LiteralPath (Join-Path $modules_dir 'Test.InnerRunner.psm1')
        $script:saved_log_dir = $env:YURUNA_LOG_DIR
    }
    AfterAll {
        $env:YURUNA_LOG_DIR = $script:saved_log_dir
        Remove-Module Test.SequenceFailureState, Test.StateFile, Test.InnerRunner -Force -ErrorAction SilentlyContinue
    }

    It 'hands the classified record, its rows and the host platform to the framework writer' {
        $env:YURUNA_LOG_DIR = Join-Path $TestDrive 'record-log'
        New-Item -ItemType Directory -Path $env:YURUNA_LOG_DIR -Force | Out-Null
        $rows = [hashtable[]]@(@{ area = 'amisad-edge'; vm_name = 'amisad-edge-b'; outcome = 'start-not-acted'; detail = 'hung'; kind = 'apple-event'; attempts = 1 })
        $written = Write-AmisAdLabFailure -yuruna_root $script:record_framework -host_platform 'host.macos.utm' -Stage 'Start-AmisAdEdge' `
            -failure_class 'hypervisor_unresponsive' -error_message 'The hypervisor control channel stopped acting' -dependency_failures $rows
        $written | Should -BeTrue
        $captured = Get-Content -Raw -LiteralPath (Join-Path $env:YURUNA_LOG_DIR 'captured.json') | ConvertFrom-Json
        $captured.stage | Should -Be 'Start-AmisAdEdge'
        $captured.failure_class | Should -Be 'hypervisor_unresponsive'
        $captured.severity | Should -Be 'hard'
        $captured.guest_key | Should -Be '(orchestration)'
        $captured.host_platform | Should -Be 'host.macos.utm'
        $captured.error_message | Should -Be 'The hypervisor control channel stopped acting'
        @($captured.dependency_failures).Count | Should -Be 1
        $captured.dependency_failures[0].vm_name | Should -Be 'amisad-edge-b'
    }

    It 'writes nothing and reports so outside a cycle' {
        $env:YURUNA_LOG_DIR = ''
        $written = Write-AmisAdLabFailure -yuruna_root $script:record_framework -host_platform 'host.macos.utm' -Stage 'Start-AmisAdEdge' `
            -failure_class 'provisioning_failure' -error_message 'no cycle'
        $written | Should -BeFalse
    }

    It 'preserves storage evidence with a public writer that has no host_storage parameter' {
        $env:YURUNA_LOG_DIR = Join-Path $TestDrive 'storage-record-log'
        New-Item -ItemType Directory -Path $env:YURUNA_LOG_DIR -Force | Out-Null
        $startup = @{ kind = 'storage-capacity'; error_code = '0x80070070'; host_storage = @{ free_bytes = 9GB; required_bytes = 12GB };
                      host_memory = @{ available_bytes = 24GB } }
        Write-AmisAdLabFailure -yuruna_root $script:record_framework -host_platform 'host.windows.hyper-v' -Stage 'Start-AmisAdCore' `
            -failure_class 'provisioning_failure' -error_message 'VMRS volume full' -vm_name 'amisad-core' -startup_failure $startup | Should -BeTrue
        $captured = Get-Content -Raw -LiteralPath (Join-Path $env:YURUNA_LOG_DIR 'captured.json') | ConvertFrom-Json
        $captured.vm_name | Should -Be 'amisad-core'
        $captured.severity | Should -Be 'hard'
        $captured.failure_class | Should -Be 'provisioning_failure'
        $captured.host_memory.available_bytes | Should -Be 24GB
        $captured.dependency_failures[0].host_storage.free_bytes | Should -Be 9GB
        $captured.dependency_failures[0].error_code | Should -Be '0x80070070'
    }

    It 'retains the failed SSH probe and its exact VM and address in the cycle record' {
        $env:YURUNA_LOG_DIR = Join-Path $TestDrive 'ssh-record-log'
        New-Item -ItemType Directory -Path $env:YURUNA_LOG_DIR -Force | Out-Null
        Write-AmisAdLabFailure -yuruna_root $script:record_framework -host_platform 'host.windows.hyper-v' -Stage 'Sync-AmisAdDemoKey' `
            -failure_class 'provisioning_failure' -error_message 'edge SSH timed out' -vm_name 'amisad-edge-b' -Address '192.168.7.188' `
            -probe_failure @{ success = $false; exit_code = 255; output = 'Connection timed out' } | Should -BeTrue
        $captured = Get-Content -Raw -LiteralPath (Join-Path $env:YURUNA_LOG_DIR 'captured.json') | ConvertFrom-Json
        $captured.vm_name | Should -Be 'amisad-edge-b'
        $captured.stage | Should -Be 'Sync-AmisAdDemoKey'
        $row = $captured.dependency_failures | Where-Object area -eq 'guest-ssh'
        $row.vm_name | Should -Be 'amisad-edge-b'
        $row.address | Should -Be '192.168.7.188'
        $row.outcome | Should -Be 'probe-failed'
        $row.exit_code | Should -Be 255
        $row.output | Should -Be 'Connection timed out'
    }

    It 'never fails the stage when the framework writer is missing' {
        $env:YURUNA_LOG_DIR = Join-Path $TestDrive 'record-log-missing'
        New-Item -ItemType Directory -Path $env:YURUNA_LOG_DIR -Force | Out-Null
        $written = Write-AmisAdLabFailure -yuruna_root (Join-Path $TestDrive 'no-such-framework') -host_platform 'host.macos.utm' -Stage 'Start-AmisAdEdge' `
            -failure_class 'provisioning_failure' -error_message 'no framework'
        $written | Should -BeFalse
    }
}

Describe 'AmisAd topology storage admission' {
    BeforeEach {
        $script:storage_dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock Write-AmisAdLabFailure -ModuleName AmisAd.Lab -MockWith { $true }
    }
    AfterEach {
        if (Get-Command Test-VMStorageCapacity -CommandType Function -ErrorAction SilentlyContinue) {
            Remove-Item -Path 'function:Test-VMStorageCapacity' -Force
        }
    }

    It 'records unavailable evidence and remains compatible with a public driver lacking the optional helper' {
        $result = Get-AmisAdStorageAdmission -yuruna_root $script:fixture_root -host_platform 'host.windows.hyper-v' -log_dir $script:storage_dir -Stage 'BeforeProvisioning' -include_disk_growth
        $result.allowed | Should -BeTrue
        $result.status | Should -Be 'unknown'
        $result.reason | Should -Match 'unavailable'
        $record = Get-Content -LiteralPath (Join-Path $script:storage_dir 'storage-admission.BeforeProvisioning.json') -Raw | ConvertFrom-Json
        $record.status | Should -Be 'unknown'
        Should -Invoke Write-AmisAdLabFailure -ModuleName AmisAd.Lab -Times 0 -Exactly
    }

    It 'checks the declared concurrent runtime plus explicit growth before provisioning and refuses a known shortage' {
        Set-Item -Path 'function:global:Test-VMStorageCapacity' -Value {
            param([string[]]$vm_name, [hashtable]$startup_memory_bytes, [hashtable]$additional_storage_bytes, [long]$reserve_bytes, [long]$provisioning_memory_bytes)
            $script:capacity_args = @{ vm_name = $vm_name; memory = $startup_memory_bytes; growth = $additional_storage_bytes; reserve = $reserve_bytes; provisioning = $provisioning_memory_bytes }
            return @{ allowed = $false; status = 'insufficient'; reason = 'C: needs 86 GiB, 56 GiB available'; volumes = @(@{ volume = 'C:'; free_bytes = 56GB }) }
        }
        $result = Get-AmisAdStorageAdmission -yuruna_root $script:fixture_root -host_platform 'host.windows.hyper-v' -log_dir $script:storage_dir -Stage 'BeforeProvisioning' -include_disk_growth
        $result.allowed | Should -BeFalse
        @($script:capacity_args.vm_name).Count | Should -Be 4
        ($script:capacity_args.memory.Values | Measure-Object -Sum).Sum | Should -Be 20GB
        ($script:capacity_args.growth.Values | Measure-Object -Sum).Sum | Should -Be 64GB
        $script:capacity_args.memory['amisad-build'] | Should -Be 0
        $script:capacity_args.reserve | Should -Be 2GB
        $script:capacity_args.provisioning | Should -Be 12GB
        Should -Invoke Write-AmisAdLabFailure -ModuleName AmisAd.Lab -Times 1 -Exactly -ParameterFilter {
            $stage -eq 'StorageAdmission-BeforeProvisioning' -and $failure_class -eq 'provisioning_failure' -and $startup_failure.host_storage.status -eq 'insufficient'
        }
    }

    It 'rechecks final starts without charging the already provisioned disk growth again' {
        Set-Item -Path 'function:global:Test-VMStorageCapacity' -Value {
            param([string[]]$vm_name, [hashtable]$startup_memory_bytes, [hashtable]$additional_storage_bytes, [long]$reserve_bytes)
            $script:capacity_args = @{ vm_name = $vm_name; memory = $startup_memory_bytes; growth = $additional_storage_bytes; reserve = $reserve_bytes }
            return @{ allowed = $true; status = 'ready'; reason = '' }
        }
        $result = Get-AmisAdStorageAdmission -yuruna_root $script:fixture_root -host_platform 'host.windows.hyper-v' -log_dir $script:storage_dir -Stage 'BeforeStart'
        $result.allowed | Should -BeTrue
        @($script:capacity_args.vm_name).Count | Should -Be 3
        $script:capacity_args.vm_name | Should -Not -Contain 'amisad-build'
        ($script:capacity_args.memory.Values | Measure-Object -Sum).Sum | Should -Be 20GB
        $script:capacity_args.growth.Count | Should -Be 0
        Should -Invoke Write-AmisAdLabFailure -ModuleName AmisAd.Lab -Times 0 -Exactly
    }
}

Describe 'AmisAd topology entry points' {
    BeforeAll {
        $script:entry_project = Join-Path $TestDrive 'entry-project'
        $script:entry_framework = Join-Path $TestDrive 'entry-framework'
        foreach ($directory in 'test', 'poc/build') { New-Item -ItemType Directory -Path (Join-Path $script:entry_project $directory) -Force | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $script:entry_framework 'operate') -Force | Out-Null
        foreach ($file in 'Debug-TestSequence.ps1', 'Remove-TestVM.ps1') { Set-Content -LiteralPath (Join-Path $script:entry_framework "operate/$file") -Value '# fixture' }
        foreach ($file in 'test/Initialize-AmisAdLab.ps1', 'poc/build/Invoke-AmisAdScenarioSuite.ps1') { Copy-Item -LiteralPath (Join-Path $script:repo_root $file) -Destination (Join-Path $script:entry_project $file) }
        @'
function Resolve-YurunaRoot { param($explicit) return $explicit }
function Initialize-AmisAdHost { param($yuruna_root) return 'host.windows.hyper-v' }
function Test-HostRequirement { param($host_platform) return $true }
function Resolve-AmisAdLocation {
    param($yuruna_root, $name)
    if ($name -cnotin @('work/runtime', 'work/tmp', 'log/cycle')) { throw "unexpected location $name" }
    return (Join-Path $yuruna_root "data/$name")
}
'@ | Set-Content -LiteralPath (Join-Path $script:entry_project 'test/Import-AmisAdHostHelper.ps1')
        @'
function Resolve-StashService { param($yuruna_root, $stash_service_host) return @{ address = '192.0.2.1'; lines = @() } }
Export-ModuleMember -Function Resolve-StashService
'@ | Set-Content -LiteralPath (Join-Path $script:entry_project 'test/AmisAd.StashService.psm1')
        @'
function Add-Trace { param($text) Add-Content -LiteralPath $env:AMISAD_FIXTURE_TRACE -Value $text }
function Get-AmisAdStorageAdmission {
    param($yuruna_root, $host_platform, $log_dir, $stage, [switch]$include_disk_growth)
    Add-Trace "admission:$stage"
    Add-Trace "logdir:$log_dir"
    return @{ allowed = $env:AMISAD_FIXTURE_BLOCK -ne $stage; reason = 'fixture capacity shortage' }
}
function Invoke-AmisAdStage { param($name) Add-Trace "stage:$name"; return 0 }
function Invoke-AmisAdCleanup { return 0 }
function Stop-LabConsole { }
function Stop-YurunaVMForce { return $true }
function Remove-InstallMedia { }
function Set-EdgeVMRam { }
function Get-VMState { return 'stopped' }
function Start-AmisAdEdge {
    param($name, $log_root)
    Add-Trace "logroot:$log_root"
    Add-Trace 'start:edges'
    return @{ ok = $env:AMISAD_FIXTURE_BLOCK -ne 'EdgeStart'; lines = @(); address = @{}; reported_at = @{} }
}
function Get-AmisAdEdgeFailure { return @{ failure_class = 'provisioning_failure'; error_message = 'amisad-edge-b did not start'; dependency_failures = @() } }
function Save-AmisAdControlSnapshot {
    param($edge_startup, $log_dir)
    Add-Trace "snapshot:$($edge_startup.ok):$log_dir"
    return @{ written = $true; path = 'fixture-snapshot.json' }
}
function Sync-AmisAdDemoKey {
    Add-Trace 'start:core'
    if ($env:AMISAD_FIXTURE_BLOCK -eq 'HandoffProbe') {
        return @{ ok = $false; lines = @(); stage = 'Sync-AmisAdDemoKey'; failure_class = 'provisioning_failure'; vm_name = 'amisad-edge-b';
                  reason = 'edge SSH timed out'; startup_failure = @{}; address = '192.168.7.188';
                  probe_failure = @{ success = $false; exit_code = 255; output = 'Connection timed out' } }
    }
    return @{ ok = $false; lines = @(); stage = 'Start-AmisAdCore'; failure_class = 'provisioning_failure'; vm_name = 'amisad-core';
              reason = 'amisad-core did not start: VMRS volume full'; startup_failure = @{ error_code = '0x80070070'; host_storage = @{ free_bytes = 9GB } } }
}
function Save-AmisAdEdgeAddressEvidence {
    param($edge_vm, $edge_address, $reported_at, $log_dir, $additional_vm)
    Add-Trace "diagnostics:$additional_vm"
    return @{ lines = @(); written = $true }
}
function Write-AmisAdLabFailure {
    param($yuruna_root, $host_platform, $stage, $failure_class, $error_message, $vm_name, $startup_failure, $address, $probe_failure, $dependency_failures)
    @{ stage = $stage; vm_name = $vm_name; startup_failure = $startup_failure; address = $address; probe_failure = $probe_failure } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.json"
    return $true
}
Export-ModuleMember -Function *
'@ | Set-Content -LiteralPath (Join-Path $script:entry_project 'test/AmisAd.Lab.psm1')
        $script:saved_fixture_trace = $env:AMISAD_FIXTURE_TRACE
        $script:saved_fixture_block = $env:AMISAD_FIXTURE_BLOCK
    }
    AfterAll {
        $env:AMISAD_FIXTURE_TRACE = $script:saved_fixture_trace
        $env:AMISAD_FIXTURE_BLOCK = $script:saved_fixture_block
    }

    It '<entry> stops at <gate> before the next VM operation' -TestCases @(
        @{ entry = 'test/Initialize-AmisAdLab.ps1'; gate = 'BeforeProvisioning'; stages = 0 }
        @{ entry = 'test/Initialize-AmisAdLab.ps1'; gate = 'BeforeStart'; stages = 4 }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1'; gate = 'BeforeProvisioning'; stages = 0 }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1'; gate = 'BeforeStart'; stages = 4 }
    ) {
        param($entry, $gate, $stages)
        $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:AMISAD_FIXTURE_BLOCK = $gate
        $arguments = @('-yuruna_root', $script:entry_framework, '-log_dir', $script:logs)
        Invoke-AmisAdScript -script_path (Join-Path $script:entry_project $entry) -script_arguments $arguments `
            -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
        $trace = @(Get-Content -LiteralPath $env:AMISAD_FIXTURE_TRACE)
        $trace | Should -Contain "admission:$gate"
        @($trace | Where-Object { $_ -like 'stage:*' }).Count | Should -Be $stages
        @($trace | Where-Object { $_ -like 'start:*' }).Count | Should -Be 0
    }

    It '<entry> stops before the scenarios and keeps the evidence if an edge does not start' -TestCases @(
        @{ entry = 'test/Initialize-AmisAdLab.ps1' }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1' }
    ) {
        param($entry)
        $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:AMISAD_FIXTURE_BLOCK = 'EdgeStart'
        $arguments = @('-yuruna_root', $script:entry_framework, '-log_dir', $script:logs)
        Invoke-AmisAdScript -script_path (Join-Path $script:entry_project $entry) -script_arguments $arguments `
            -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
        $trace = @(Get-Content -LiteralPath $env:AMISAD_FIXTURE_TRACE)
        $trace | Should -Contain 'diagnostics:amisad-core'
        $trace | Should -Contain "snapshot:False:$script:logs"
        $trace | Should -Not -Contain 'start:core'
        @($trace | Where-Object { $_ -like 'stage:s0*' }) | Should -BeNullOrEmpty
        (Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.json" -Raw | ConvertFrom-Json).stage | Should -Be 'Start-AmisAdEdge'
        $output = Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.out" -Raw
        $output | Should -Match 'Hypervisor control snapshot: fixture-snapshot\.json'
        $output | Should -Not -Match 'Warm-up complete|ALL SCENARIOS PASSED'
        Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.err" -Raw | Should -Match 'amisad-edge-b did not start'
    }

    It '<entry> records the core startup cause and captures the failed core' -TestCases @(
        @{ entry = 'test/Initialize-AmisAdLab.ps1' }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1' }
    ) {
        param($entry)
        $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:AMISAD_FIXTURE_BLOCK = ''
        $arguments = @('-yuruna_root', $script:entry_framework, '-log_dir', $script:logs)
        Invoke-AmisAdScript -script_path (Join-Path $script:entry_project $entry) -script_arguments $arguments `
            -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
        $record = Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.json" -Raw | ConvertFrom-Json
        $record.stage | Should -Be 'Start-AmisAdCore'
        $record.vm_name | Should -Be 'amisad-core'
        $record.startup_failure.error_code | Should -Be '0x80070070'
        @(Get-Content -LiteralPath $env:AMISAD_FIXTURE_TRACE) | Should -Contain 'diagnostics:amisad-core'
        $error_text = Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.err" -Raw
        $error_text | Should -Match 'VMRS volume full'
        $error_text | Should -Not -Match 'do not trust'
    }

    It '<entry> forwards the exact failed SSH probe to the cycle record' -TestCases @(
        @{ entry = 'test/Initialize-AmisAdLab.ps1' }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1' }
    ) {
        param($entry)
        $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:AMISAD_FIXTURE_BLOCK = 'HandoffProbe'
        $arguments = @('-yuruna_root', $script:entry_framework, '-log_dir', $script:logs)
        Invoke-AmisAdScript -script_path (Join-Path $script:entry_project $entry) -script_arguments $arguments `
            -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
        $record = Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.json" -Raw | ConvertFrom-Json
        $record.stage | Should -Be 'Sync-AmisAdDemoKey'
        $record.vm_name | Should -Be 'amisad-edge-b'
        $record.address | Should -Be '192.168.7.188'
        $record.probe_failure.exit_code | Should -Be 255
        $record.probe_failure.output | Should -Be 'Connection timed out'
    }

    It '<entry> writes stage logs to work/tmp and reads edge reports from log/cycle outside a cycle' -TestCases @(
        @{ entry = 'test/Initialize-AmisAdLab.ps1' }
        @{ entry = 'poc/build/Invoke-AmisAdScenarioSuite.ps1' }
    ) {
        param($entry)
        $saved_context = $env:YURUNA_CYCLE_CONTEXT
        try {
            $env:YURUNA_CYCLE_CONTEXT = $null
            $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $env:AMISAD_FIXTURE_BLOCK = ''
            Invoke-AmisAdScript -script_path (Join-Path $script:entry_project $entry) -script_arguments @('-yuruna_root', $script:entry_framework) `
                -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
            $trace = @(Get-Content -LiteralPath $env:AMISAD_FIXTURE_TRACE)
            $trace | Should -Contain ('logdir:' + (Join-Path $script:entry_framework 'data/work/tmp/amisad-tests'))
            $trace | Should -Contain ('logroot:' + (Join-Path $script:entry_framework 'data/log/cycle'))
            Join-Path $script:entry_framework 'data/work/tmp/amisad-tests' | Should -Exist
        } finally {
            $env:YURUNA_CYCLE_CONTEXT = $saved_context
        }
    }

    It 'the scenario suite does not start while the runner in work/runtime/runner.pid is live' {
        $pid_file = Join-Path $script:entry_framework 'data/work/runtime/runner.pid'
        New-Item -ItemType Directory -Path (Split-Path -Parent $pid_file) -Force | Out-Null
        Set-Content -LiteralPath $pid_file -Value $PID
        try {
            $env:AMISAD_FIXTURE_TRACE = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $env:AMISAD_FIXTURE_BLOCK = ''
            $arguments = @('-yuruna_root', $script:entry_framework, '-log_dir', $script:logs)
            Invoke-AmisAdScript -script_path (Join-Path $script:entry_project 'poc/build/Invoke-AmisAdScenarioSuite.ps1') -script_arguments $arguments `
                -output_path "$env:AMISAD_FIXTURE_TRACE.out" -error_path "$env:AMISAD_FIXTURE_TRACE.err" | Should -Be 1
            Get-Content -LiteralPath "$env:AMISAD_FIXTURE_TRACE.err" -Raw | Should -Match "A Yuruna test runner \(PID $PID\) is active"
            $env:AMISAD_FIXTURE_TRACE | Should -Not -Exist
        } finally {
            Remove-Item -LiteralPath $pid_file -Force
        }
    }
}

Describe 'AmisAd scenario lists' {
    It 'has each scenario sequence in <list>' -TestCases @(
        @{ list = 'poc/build/Invoke-AmisAdScenarioSuite.ps1' }
        @{ list = 'test/amisad.end-to-end.yml' }
    ) {
        param($list)
        $sequences = @(Get-ChildItem -LiteralPath (Join-Path $script:repo_root 'poc/test') -Filter 'workload.guest.ubuntu.server.24.amisad-core.s*.yml' |
            Sort-Object Name | ForEach-Object BaseName)
        $sequences | Should -Not -BeNullOrEmpty
        $text = Get-Content -LiteralPath (Join-Path $script:repo_root $list) -Raw
        $listed = @([regex]::Matches($text, 'workload\.guest\.ubuntu\.server\.24\.amisad-core\.s\d{3}\.\w+') | ForEach-Object Value)
        $listed -join ' ' | Should -BeExactly ($sequences -join ' ')
    }
}

Describe 'AmisAd lab teardown' {
    BeforeAll {
        $script:clear_project = Join-Path $TestDrive 'clear-project'
        $script:clear_framework = Join-Path $TestDrive 'clear-framework'
        New-Item -ItemType Directory -Path (Join-Path $script:clear_project 'test') -Force | Out-Null
        foreach ($file in 'Clear-AmisAdLab.ps1', 'Import-AmisAdHostHelper.ps1') {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $script:clear_project "test/$file")
        }
        foreach ($directory in 'framework/runner/modules', 'framework/automation', 'operate') {
            New-Item -ItemType Directory -Path (Join-Path $script:clear_framework $directory) -Force | Out-Null
        }
        @'
function Get-HostPlatform { return 'host.ubuntu.kvm' }
function Initialize-YurunaHost { param($repo_root, $host_platform) return $true }
function Test-HostRequirement { param($host_platform) return $true }
Export-ModuleMember -Function Get-HostPlatform, Initialize-YurunaHost, Test-HostRequirement
'@ | Set-Content -LiteralPath (Join-Path $script:clear_framework 'framework/runner/modules/Test.HostContract.psm1')
        Set-Content -LiteralPath (Join-Path $script:clear_framework 'framework/automation/Yuruna.Common.psm1') -Value $script:location_stand_in
        @'
param([string]$prefix)
Set-Content -LiteralPath (Join-Path $PSScriptRoot 'sweep.marker') -Value $prefix
exit 0
'@ | Set-Content -LiteralPath (Join-Path $script:clear_framework 'operate/Remove-TestVM.ps1')
        $script:clear_pid_file = Join-Path $script:clear_framework 'data/work/runtime/runner.pid'
        $script:sweep_marker = Join-Path $script:clear_framework 'operate/sweep.marker'
    }
    BeforeEach {
        $script:saved_clear_context = $env:YURUNA_CYCLE_CONTEXT
        $env:YURUNA_CYCLE_CONTEXT = $null
        Remove-Item -LiteralPath $script:sweep_marker, $script:clear_pid_file -Force -ErrorAction SilentlyContinue
        $script:clear_output = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    AfterEach {
        $env:YURUNA_CYCLE_CONTEXT = $script:saved_clear_context
        Remove-Item -LiteralPath $script:clear_pid_file -Force -ErrorAction SilentlyContinue
    }

    It 'does not sweep while the runner in work/runtime/runner.pid is live' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:clear_pid_file) -Force | Out-Null
        Set-Content -LiteralPath $script:clear_pid_file -Value $PID
        Invoke-AmisAdScript -script_path (Join-Path $script:clear_project 'test/Clear-AmisAdLab.ps1') -script_arguments @('-yuruna_root', $script:clear_framework) `
            -output_path "$script:clear_output.out" -error_path "$script:clear_output.err" | Should -Not -Be 0
        Get-Content -LiteralPath "$script:clear_output.err" -Raw | Should -Match "A Yuruna test runner \(PID $PID\) is active"
        $script:sweep_marker | Should -Not -Exist
    }

    It 'sweeps the lab VMs when no runner PID file is present' {
        Invoke-AmisAdScript -script_path (Join-Path $script:clear_project 'test/Clear-AmisAdLab.ps1') -script_arguments @('-yuruna_root', $script:clear_framework) `
            -output_path "$script:clear_output.out" -error_path "$script:clear_output.err" | Should -Be 0
        (Get-Content -LiteralPath $script:sweep_marker -Raw).Trim() | Should -Be 'amisad-'
    }

    It 'skips the runner check in a cycle, because the runner of that cycle starts the teardown' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:clear_pid_file) -Force | Out-Null
        Set-Content -LiteralPath $script:clear_pid_file -Value $PID
        $env:YURUNA_CYCLE_CONTEXT = '{}'
        Invoke-AmisAdScript -script_path (Join-Path $script:clear_project 'test/Clear-AmisAdLab.ps1') -script_arguments @('-yuruna_root', $script:clear_framework) `
            -output_path "$script:clear_output.out" -error_path "$script:clear_output.err" | Should -Be 0
        (Get-Content -LiteralPath $script:sweep_marker -Raw).Trim() | Should -Be 'amisad-'
    }
}

Describe 'AmisAd control snapshot' {
    AfterEach {
        # Do not add a global: qualifier. Remove-Item does not resolve it on
        # the function drive from a nested scope, and then the fake stays
        # after its test.
        if (Get-Command Save-UtmControlSnapshot -CommandType Function -ErrorAction SilentlyContinue) {
            Remove-Item -Path 'function:Save-UtmControlSnapshot' -Force
        }
    }
    BeforeAll {
        $script:snapshot_startup = @{
            ok = $false; address = @{}; lines = [string[]]@(); control_hung = $true; hung_edge = 'amisad-edge-b'
            missing = @('amisad-edge-a', 'amisad-edge-b')
            state = @{
                'amisad-edge-a' = @{ started = $true; ready = $false; vm_startup_error = 'started but did not report a new valid IP address'; kind = 'none'; attempts = 1 }
                'amisad-edge-b' = @{ started = $false; ready = $false; vm_startup_error = 'hung'; kind = 'apple-event'; attempts = 1 }
            }
        }
    }

    It 'records nothing on a host whose driver has no snapshot verb' {
        $result = Save-AmisAdControlSnapshot -edge_startup $script:snapshot_startup -log_dir $script:logs
        $result | Should -BeNullOrEmpty
    }

    It 'asks the driver for the stage log directory and the edge that started but never reported' {
        $script:snapshot_args = $null
        Set-Item -Path 'function:global:Save-UtmControlSnapshot' -Value {
            [CmdletBinding(SupportsShouldProcess)] param([string]$output_directory, [string]$trigger, [string]$vm_name)
            $script:snapshot_args = @{ output_directory = $output_directory; trigger = $trigger; vm_name = $vm_name }
            return [pscustomobject]@{ written = $true; path = (Join-Path $output_directory "utm-control-snapshot.$trigger.json") }
        }
        $result = Save-AmisAdControlSnapshot -edge_startup $script:snapshot_startup -log_dir $script:logs
        $result.written | Should -BeTrue
        $script:snapshot_args.output_directory | Should -Be $script:logs
        $script:snapshot_args.trigger | Should -Be 'amisad-edge-start'
        $script:snapshot_args.vm_name | Should -Be 'amisad-edge-a'
    }

    It 'never fails the stage when the driver verb throws' {
        Set-Item -Path 'function:global:Save-UtmControlSnapshot' -Value { [CmdletBinding(SupportsShouldProcess)] param([string]$output_directory, [string]$trigger, [string]$vm_name) $null = @($output_directory, $trigger, $vm_name); throw 'no evidence today' }
        $result = Save-AmisAdControlSnapshot -edge_startup $script:snapshot_startup -log_dir $script:logs
        $result | Should -BeNullOrEmpty
    }

    # Runs last in this block. The driver fakes above must not stay after their
    # tests. If they stay, the no-driver case passes only because it runs
    # first.
    It 'leaves no driver fake behind for the tests that follow' {
        Get-Command Save-UtmControlSnapshot -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Save-AmisAdControlSnapshot -edge_startup $script:snapshot_startup -log_dir $script:logs | Should -BeNullOrEmpty
    }
}

Describe 'AmisAd demo module inputs' {
    BeforeAll {
        $vault_dir = Join-Path $script:fixture_root 'framework/runner/extension/authentication'
        [void](New-Item -ItemType Directory -Path $vault_dir -Force)
        @'
function Get-Password {
    param([string]$username)
    Add-Content -LiteralPath (Join-Path $PSScriptRoot 'reads.txt') -Value $username
    return "fixture:$username"
}
Export-ModuleMember -Function Get-Password
'@ | Set-Content -LiteralPath (Join-Path $vault_dir 'default.psm1')
        $script:vault_reads = Join-Path $vault_dir 'reads.txt'
    }

    It 'uses the explicit root/personas from a caller scope and caches matching inputs' {
        $first = & {
            $root = $script:fixture_root
            $names = @('fixture-one', 'fixture-two')
            Get-DemoPersonaSecret -yuruna_root $root -Usernames $names
        }
        $first.Count | Should -Be 2
        $first[0].username | Should -Be 'fixture-one'
        $first[1].password | Should -Be 'fixture:fixture-two'
        $again = Get-DemoPersonaSecret -yuruna_root $script:fixture_root -Usernames @('fixture-one', 'fixture-two')
        $again.Count | Should -Be 2
        @(Get-Content -LiteralPath $script:vault_reads).Count | Should -Be 2
        $changed = Get-DemoPersonaSecret -yuruna_root $script:fixture_root -Usernames @('fixture-three')
        $changed.Count | Should -Be 1
        $changed[0].username | Should -Be 'fixture-three'
        @(Get-Content -LiteralPath $script:vault_reads).Count | Should -Be 3
        (ConvertTo-Json -InputObject $changed -Compress) | Should -Match '^\['
    }

    It 'returns unavailable records for a missing root without reusing another root cache' {
        $result = Get-DemoPersonaSecret -yuruna_root '' -Usernames @('fixture-three')
        $result.Count | Should -Be 1
        $result[0].password | Should -Match '^<vault error: framework checkout not located\.'
        $result = Get-DemoPersonaSecret -yuruna_root (Join-Path $script:fixture_root 'missing') -Usernames @('fixture-three')
        $result[0].password | Should -Match '^<vault error:'
        @(Get-Content -LiteralPath $script:vault_reads).Count | Should -Be 3
    }

    It 'reads the IP address file in log/cycle/handoff of the explicit root when no host driver is loaded' {
        Mock Get-Command -ModuleName AmisAd.DemoHost -ParameterFilter { $name -eq 'Get-VMIP' } -MockWith { $null }
        $common = Join-Path $script:fixture_root 'framework/automation/Yuruna.Common.psm1'
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $common) -Force)
        Set-Content -LiteralPath $common -Value $script:location_stand_in
        $handoff = Join-Path $script:fixture_root 'data/log/cycle/handoff'
        [void](New-Item -ItemType Directory -Path $handoff -Force)
        Set-Content -LiteralPath (Join-Path $handoff 'fixture-vm.ip.txt') -Value '192.0.2.15'
        # The folder from the previous layout must not supply an address.
        $previous_handoff = Join-Path $script:fixture_root 'data/log/handoff'
        [void](New-Item -ItemType Directory -Path $previous_handoff -Force)
        Set-Content -LiteralPath (Join-Path $previous_handoff 'fixture-vm.ip.txt') -Value '192.0.2.99'
        Resolve-DemoVMIP -Name 'fixture-vm' -yuruna_root $script:fixture_root | Should -Be '192.0.2.15'
        Resolve-DemoVMIP -Name 'other-vm' -yuruna_root $script:fixture_root | Should -Be ''
    }

    It 'gives no address and a warning when the root has no location function' {
        Mock Get-Command -ModuleName AmisAd.DemoHost -ParameterFilter { $name -eq 'Get-VMIP' } -MockWith { $null }
        $missing = Join-Path $script:fixture_root 'missing'
        $address = Resolve-DemoVMIP -Name 'fixture-vm' -yuruna_root $missing 3>&1
        @($address | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count | Should -Be 1
        $value = @($address | Where-Object { $_ -isnot [Management.Automation.WarningRecord] })
        $value.Count | Should -Be 1
        $value[0] | Should -BeExactly ''
    }
}

# A page on a different site can make its name resolve to 127.0.0.1 (DNS
# rebinding). Then its requests get to the demo from a loopback peer.
Describe 'AmisAd demo requests name this machine' {
    BeforeAll {
        function New-DemoRequest {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
                Justification = 'Test helper: builds an in-memory request object. It changes no system state.')]
            [CmdletBinding()]
            param([string]$url, [string]$peer = '127.0.0.1', [string]$origin = '', [string]$method = 'GET')
            $headers = @{}
            if ($origin) { $headers['Origin'] = $origin }
            [pscustomobject]@{
                Url = [Uri]$url; HttpMethod = $method; Headers = $headers
                RemoteEndPoint = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($peer), 50000)
            }
        }
    }
    It 'answers <url> with <expected>' -TestCases @(
        @{ url = 'http://localhost:8080/'; expected = $true }
        @{ url = 'http://127.0.0.1:8080/'; expected = $true }
        @{ url = 'http://[::1]:8080/'; expected = $true }
        @{ url = 'http://192.0.2.77:8080/'; expected = $true; bind = '192.0.2.77' }
        @{ url = 'http://attacker.example:8080/'; expected = $false }
    ) {
        param($url, $expected, $bind)
        $bind_address = if ($bind) { $bind } else { 'any' }
        Test-DemoRequestHost -Request (New-DemoRequest -Url $url) -bind_address $bind_address | Should -Be $expected
    }
    It 'answers to this machine''s own name' {
        Test-DemoRequestHost -Request (New-DemoRequest -Url ('http://' + [Environment]::MachineName + ':8080/')) | Should -BeTrue
    }
    It 'withholds loopback-only data from a rebound name, though the peer is loopback' {
        Test-DemoLoopbackClient (New-DemoRequest -Url 'http://localhost:8080/api/personas') | Should -BeTrue
        Test-DemoLoopbackClient (New-DemoRequest -Url 'http://attacker.example:8080/api/personas') | Should -BeFalse
        Test-DemoLoopbackClient (New-DemoRequest -Url 'http://localhost:8080/api/personas' -Peer '192.0.2.9') | Should -BeFalse
    }
    It 'lets only the demo''s own pages, or a client that names no origin, change state' {
        Test-DemoSameOrigin -Request (New-DemoRequest -Url 'http://localhost:8080/api/journal' -Method POST) | Should -BeTrue
        Test-DemoSameOrigin -Request (New-DemoRequest -Url 'http://localhost:8080/api/journal' -Method POST -Origin 'http://localhost:8080') | Should -BeTrue
        Test-DemoSameOrigin -Request (New-DemoRequest -Url 'http://localhost:8080/api/journal' -Method POST -Origin 'https://attacker.example') | Should -BeFalse
    }
    It 'checks the host, then the origin, before any route in <server>' -TestCases @(
        @{ server = 'poc/demo/data-view/Start-AmisAdDataViewDemo.ps1' }, @{ server = 'poc/demo/by-act/Start-AmisAdByActDemo.ps1' }
    ) {
        param($server)
        $text = Get-Content -Raw -LiteralPath (Join-Path $script:repo_root $server)
        $host_check = $text.IndexOf('Test-DemoRequestHost -Request $req')
        $origin_check = $text.IndexOf('Test-DemoSameOrigin -Request $req')
        $first_route = $text.IndexOf("elseif (`$path -eq '/api/personas')")
        $host_check | Should -BeGreaterThan 0
        $origin_check | Should -BeGreaterThan $host_check
        $first_route | Should -BeGreaterThan $origin_check
    }
}

Describe 'AmisAd unresolved VM address' {
    It 'names a parameter of <server> in the response for <vm>' -TestCases @(
        foreach ($server in 'poc/demo/data-view/Start-AmisAdDataViewDemo.ps1', 'poc/demo/by-act/Start-AmisAdByActDemo.ps1') {
            foreach ($vm in 'amisad-core', 'edge-a', 'edge-b') { @{ server = $server; vm = $vm } }
        }
    ) {
        param($server, $vm)
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repo_root $server), [ref]$tokens, [ref]$parse_errors)
        $message = @($ast.FindAll({ param($node)
                    $node -is [Management.Automation.Language.StringConstantExpressionAst] -or
                    $node -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true) |
                Where-Object { $_.Value -match '^The IP address of .* is unknown\.' -and ($_.Value -match 'amisad-core') -eq ($vm -eq 'amisad-core') })
        $message.Count | Should -Be 1
        $null = $vm -match '^(.*)$'
        $text = & ([scriptblock]::Create($message[0].Extent.Text))
        $text | Should -BeLike "The IP address of $vm is unknown. Start the server again with -* <ip>."
        $null = $text -match ' -(?<name>\S+) <ip>\.$'
        $ast.ParamBlock.Parameters.Name.VariablePath.UserPath | Should -Contain $Matches['name']
    }
}

Describe 'AmisAd image failure propagation' {
    BeforeAll {
        $script:images_wrapper = Join-Path $script:fixture_root 'images-wrapper.ps1'
        @'
param([string]$images_script, [switch]$fail_last_push)
$ErrorActionPreference = 'Stop'
function docker {
    $global:LASTEXITCODE = if ($fail_last_push -and $args[0] -eq 'push' -and $args[1] -like '*slice-runtime:latest') { 17 } else { 0 }
}

& $images_script -Push -Registry review.invalid
'@ | Set-Content -LiteralPath $script:images_wrapper
    }

    It 'fails the real image script when the final push fails' {
        $out = Join-Path $script:logs 'images.out.log'
        $err = Join-Path $script:logs 'images.err.log'
        $arguments = @('-images_script', (Join-Path $script:repo_root 'poc/build/New-AmisAdContainerImage.ps1'), '-fail_last_push')
        Invoke-AmisAdScript -script_path $script:images_wrapper -script_arguments $arguments -output_path $out -error_path $err | Should -Be 1
        (Get-Content -LiteralPath $out -Raw) | Should -Not -Match 'New-AmisAdContainerImage OK'
        (Get-Content -LiteralPath $err -Raw) | Should -Match 'docker push failed for slice-runtime'
    }

    It 'still succeeds when every mocked build and push succeeds' {
        $out = Join-Path $script:logs 'images-success.out.log'
        $err = Join-Path $script:logs 'images-success.err.log'
        $arguments = @('-images_script', (Join-Path $script:repo_root 'poc/build/New-AmisAdContainerImage.ps1'))
        Invoke-AmisAdScript -script_path $script:images_wrapper -script_arguments $arguments -output_path $out -error_path $err | Should -Be 0
        (Get-Content -LiteralPath $out -Raw) | Should -Match 'New-AmisAdContainerImage OK - 11 images built and pushed'
    }
}

Describe 'AmisAd proxy resource lifetime' {
    BeforeAll {
        if (-not ('AmisAdFixtureHandler' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
public sealed class AmisAdFixtureContent : StringContent {
    public bool was_disposed;
    public AmisAdFixtureContent() : base("fixture response", Encoding.UTF8, "application/json") { }
    protected override void Dispose(bool disposing) { was_disposed = true; base.Dispose(disposing); }
}
public sealed class AmisAdFixtureHandler : HttpMessageHandler {
    public HttpRequestMessage request;
    public string request_body;
    public readonly AmisAdFixtureContent content = new AmisAdFixtureContent();
    public bool fail;
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage message, CancellationToken token) {
        request = message;
        request_body = message.Content.ReadAsStringAsync().GetAwaiter().GetResult();
        if (fail) return Task.FromException<HttpResponseMessage>(new HttpRequestException("fixture failure"));
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.Gone) { Content = content });
    }
}
'@
        }
    }

    It 'preserves POST payload/status and disposes both messages in <server>' -TestCases @(
        @{ server = 'by-act' }, @{ server = 'data-view' }
    ) {
        param($server)
        $source_path = Join-Path $script:repo_root "poc/demo/$server/$($script:demo_script[$server])"
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($source_path, [ref]$tokens, [ref]$parse_errors)
        $functions = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in @('Invoke-DemoProxyRequest', 'Read-RequestBody') }, $false)
        foreach ($function in $functions) { . ([scriptblock]::Create($function.Extent.Text)) }
        $handler = [AmisAdFixtureHandler]::new()
        $http = [Net.Http.HttpClient]::new($handler)
        # data-view's Invoke-DemoProxyRequest also reads its quiet-period table from the server's scope.
        $proxy_down_until = @{}
        $request_body_stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes('{"fixture":true}'))
        $request = [pscustomobject]@{ HasEntityBody = $true; InputStream = $request_body_stream; ContentEncoding = [Text.Encoding]::UTF8; HttpMethod = 'POST'; Url = [uri]'http://localhost/?fixture=1' }
        $output = [IO.MemoryStream]::new()
        $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $output }
        try {
            Invoke-DemoProxyRequest -Request $request -Response $response -target_base 'http://fixture.invalid' -Rest '/example'
            $response.StatusCode | Should -Be 410
            [Text.Encoding]::UTF8.GetString($output.ToArray()) | Should -Be 'fixture response'
            $handler.request.RequestUri.AbsoluteUri | Should -Be 'http://fixture.invalid/example?fixture=1'
            $handler.request_body | Should -Be '{"fixture":true}'
            $handler.content.was_disposed | Should -BeTrue
            { $handler.request.Content.ReadAsStringAsync().GetAwaiter().GetResult() } | Should -Throw
            $request_body_stream.CanRead | Should -BeFalse
            $proxy_down_until.Count | Should -Be 0
        } finally {
            $http.Dispose(); $request_body_stream.Dispose(); $output.Dispose()
        }
    }

    It 'still disposes the outgoing request when <server> cannot send it' -TestCases @(
        @{ server = 'by-act' }, @{ server = 'data-view' }
    ) {
        param($server)
        $source_path = Join-Path $script:repo_root "poc/demo/$server/$($script:demo_script[$server])"
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($source_path, [ref]$tokens, [ref]$parse_errors)
        $functions = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in @('Invoke-DemoProxyRequest', 'Read-RequestBody') }, $false)
        foreach ($function in $functions) { . ([scriptblock]::Create($function.Extent.Text)) }
        $handler = [AmisAdFixtureHandler]::new()
        $handler.fail = $true
        $http = [Net.Http.HttpClient]::new($handler)
        # data-view's Invoke-DemoProxyRequest also reads its quiet-period table from the server's scope.
        $proxy_down_until = @{}
        $request_body_stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes('{"fixture":true}'))
        $request = [pscustomobject]@{ HasEntityBody = $true; InputStream = $request_body_stream; ContentEncoding = [Text.Encoding]::UTF8; HttpMethod = 'POST'; Url = [uri]'http://localhost/' }
        $output = [IO.MemoryStream]::new()
        $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $output }
        try {
            Invoke-DemoProxyRequest -Request $request -Response $response -target_base 'http://fixture.invalid' -Rest '/example'
            $response.StatusCode | Should -Be 502
            { $handler.request.Content.ReadAsStringAsync().GetAwaiter().GetResult() } | Should -Throw
            $proxy_down_until.Count | Should -Be 0
        } finally {
            $http.Dispose(); $handler.content.Dispose(); $request_body_stream.Dispose(); $output.Dispose()
        }
    }
}

# The demo hosts bind all network interfaces. Thus their proxy is a path from
# the LAN to amisad-core, but only to the service NodePorts that the deploy
# step exposes.
Describe 'AmisAd demo proxy reaches only the service NodePorts' {
    It 'routes only 30080-30089 to amisad-core in <server>' -TestCases @(
        @{ server = 'by-act' }, @{ server = 'data-view' }
    ) {
        param($server)
        $demo_root = Join-Path $script:repo_root "poc/demo/$server"
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $demo_root $script:demo_script[$server]), [ref]$tokens, [ref]$parse_errors)
        $routes = @($ast.FindAll({ param($node)
                    $node -is [Management.Automation.Language.BinaryExpressionAst] -and
                    $node.Operator -eq [Management.Automation.Language.TokenKind]::Imatch -and
                    $node.Right -is [Management.Automation.Language.StringConstantExpressionAst] -and
                    $node.Right.Value.StartsWith('^/api/core/') }, $true))
        $routes.Count | Should -Be 1
        $pattern = $routes[0].Right.Value
        foreach ($path in '/api/core/30080/health', '/api/core/30089/v1/certify') {
            $path -match $pattern | Should -BeTrue -Because $path
            $Matches[2] | Should -Be ($path -replace '^/api/core/\d+', '')
        }
        foreach ($path in '/api/core/8222/varz', '/api/core/22/', '/api/core/5432/x', '/api/core/300810/x',
            '/api/core/3008/x', '/api/core/30079/health', '/api/core/30090/health') {
            $path -match $pattern | Should -BeFalse -Because $path
        }
        # What the route does not take falls through to the static files, which answer 404.
        $definitions = @($ast.FindAll({ param($node)
                    ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -in '$art_root', '$mime') -or
                    ($node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Send-DemoStaticFile') }, $false))
        foreach ($definition in $definitions) { . ([scriptblock]::Create($definition.Extent.Text)) }
        $body = [IO.MemoryStream]::new()
        $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $body }
        Send-DemoStaticFile -Response $response -url_path '/api/core/8222/varz'
        $response.StatusCode | Should -Be 404
    }
}

# A stopped VM answers no connection, and the data window always has open
# requests to each of its services. Thus the proxy does not dial it for some
# time, and other requests do not wait behind these.
Describe 'AmisAd data-view proxy and a VM that does not answer' {
    BeforeAll {
        if (-not ('AmisAdUnansweredHandler' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
public sealed class AmisAdUnansweredHandler : HttpMessageHandler {
    public int calls;
    public Exception failure;
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) {
        Interlocked.Increment(ref calls);
        if (failure != null) return Task.FromException<HttpResponseMessage>(failure);
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{}") });
    }
}
'@
        }
        $source_path = Join-Path $script:repo_root 'poc/demo/data-view/Start-AmisAdDataViewDemo.ps1'
        $tokens = $null; $parse_errors = $null
        $script:data_view_ast = [Management.Automation.Language.Parser]::ParseFile($source_path, [ref]$tokens, [ref]$parse_errors)
        $functions = $script:data_view_ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in @('Invoke-DemoProxyRequest', 'Read-RequestBody') }, $false)
        foreach ($function in $functions) { . ([scriptblock]::Create($function.Extent.Text)) }
        # One proxied GET, with an answer through the $http and $proxy_down_until of the caller.
        function Invoke-FixtureGet([string]$target_base) {
            $output = [IO.MemoryStream]::new()
            $request = [pscustomobject]@{ HasEntityBody = $false; HttpMethod = 'GET'; Url = [uri]'http://localhost/' }
            $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $output }
            try {
                Invoke-DemoProxyRequest -Request $request -Response $response -target_base $target_base -Rest '/health'
                [pscustomobject]@{ status = $response.StatusCode; body = [Text.Encoding]::UTF8.GetString($output.ToArray()) }
            } finally { $output.Dispose() }
        }
    }

    It 'gives a connection 3 s of its own and the client no timeout' {
        $setup = @($script:data_view_ast.FindAll({ param($node)
                    $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                    $node.Left.Extent.Text -in '$proxy_handler', '$proxy_handler.ConnectTimeout', '$http', '$http.Timeout' }, $false))
        $setup.Count | Should -Be 4
        foreach ($statement in $setup) { . ([scriptblock]::Create($statement.Extent.Text)) }
        try {
            $proxy_handler.ConnectTimeout | Should -Be ([TimeSpan]::FromSeconds(3))
            $http.Timeout | Should -Be ([Threading.Timeout]::InfiniteTimeSpan)
        } finally { $http.Dispose() }
    }

    It 'stops dialing a VM whose address could not be reached and answers 502 at once' {
        $handler = [AmisAdUnansweredHandler]::new()
        $handler.failure = [Net.Http.HttpRequestException]::new('No route to host (192.0.2.10:30080)',
            [Net.Sockets.SocketException]::new([int][Net.Sockets.SocketError]::HostUnreachable))
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{}
        try {
            $answers = @(foreach ($port in 30080..30089) { Invoke-FixtureGet -target_base "http://192.0.2.10:$port" })
            $handler.calls | Should -Be 1
            @($answers | Where-Object status -EQ 502).Count | Should -Be 10
            $answers[-1].body | Should -Match '192\.0\.2\.10 did not answer a connection attempt\. The next attempt is after'
            $quiet = ($proxy_down_until['192.0.2.10'] - [DateTime]::UtcNow).TotalSeconds
            $quiet | Should -BeGreaterThan 25
            $quiet | Should -BeLessOrEqual 30
        } finally { $http.Dispose() }
    }

    It 'treats a connect timeout the same way' {
        $handler = [AmisAdUnansweredHandler]::new()
        $handler.failure = [Threading.Tasks.TaskCanceledException]::new('The operation was canceled.',
            [TimeoutException]::new('A connection could not be established within the configured ConnectTimeout.'))
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{}
        try {
            $answers = @(1..3 | ForEach-Object { Invoke-FixtureGet -target_base 'http://192.0.2.10:30082' })
            $handler.calls | Should -Be 1
            @($answers | Where-Object status -EQ 502).Count | Should -Be 3
            $proxy_down_until.Keys | Should -Be @('192.0.2.10')
        } finally { $http.Dispose() }
    }

    It 'sends no more requests to a VM after the socket error <socket_error>' -TestCases @(
        @{ socket_error = 'HostDown' }, @{ socket_error = 'NetworkUnreachable' }, @{ socket_error = 'TimedOut' }
    ) {
        param($socket_error)
        $handler = [AmisAdUnansweredHandler]::new()
        $handler.failure = [Net.Http.HttpRequestException]::new('No connection (192.0.2.10:30080)',
            [Net.Sockets.SocketException]::new([int][Net.Sockets.SocketError]$socket_error))
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{}
        try {
            $answers = @(1..3 | ForEach-Object { Invoke-FixtureGet -target_base 'http://192.0.2.10:30080' })
            $handler.calls | Should -Be 1
            @($answers | Where-Object status -EQ 502).Count | Should -Be 3
        } finally { $http.Dispose() }
    }

    It 'keeps asking a VM that <case>' -TestCases @(
        @{ case = 'refused the connection'; failure = [Net.Http.HttpRequestException]::new('Connection refused (192.0.2.10:30080)',
                [Net.Sockets.SocketException]::new([int][Net.Sockets.SocketError]::ConnectionRefused)) }
        @{ case = 'answered after the deadline'; failure = [Threading.Tasks.TaskCanceledException]::new('The operation was canceled.',
                [IO.IOException]::new('Unable to read data from the transport connection: Operation canceled.',
                    [Net.Sockets.SocketException]::new([int][Net.Sockets.SocketError]::OperationAborted))) }
    ) {
        param($case, $failure)
        $handler = [AmisAdUnansweredHandler]::new()
        $handler.failure = $failure
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{}
        try {
            $answers = @(1..3 | ForEach-Object { Invoke-FixtureGet -target_base 'http://192.0.2.10:30080' })
            $handler.calls | Should -Be 3 -Because $case
            @($answers | Where-Object status -EQ 502).Count | Should -Be 3
            $proxy_down_until.Count | Should -Be 0
        } finally { $http.Dispose() }
    }

    It 'asks again once the quiet period has passed' {
        $handler = [AmisAdUnansweredHandler]::new()
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{ '192.0.2.10' = [DateTime]::UtcNow.AddSeconds(-1) }
        try {
            (Invoke-FixtureGet -target_base 'http://192.0.2.10:30080').status | Should -Be 200
            $handler.calls | Should -Be 1
            $proxy_down_until['192.0.2.10'] | Should -BeLessThan ([DateTime]::UtcNow)
        } finally { $http.Dispose() }
    }

    It 'still asks other VMs' {
        $handler = [AmisAdUnansweredHandler]::new()
        $http = [Net.Http.HttpClient]::new($handler)
        $proxy_down_until = @{ '192.0.2.10' = [DateTime]::UtcNow.AddSeconds(30) }
        try {
            (Invoke-FixtureGet -target_base 'http://192.0.2.10:30080').status | Should -Be 502
            $handler.calls | Should -Be 0
            (Invoke-FixtureGet -target_base 'http://192.0.2.11:30080').status | Should -Be 200
            $handler.calls | Should -Be 1
            $proxy_down_until.Keys | Should -Be @('192.0.2.10')
        } finally { $http.Dispose() }
    }
}

# The two consoles run poc/demo/common/scenario-script.js, adjacent to their
# folders. Thus each server maps /common/ only there and not to a folder above
# it.
Describe 'AmisAd demo scenario script' {
    It 'serves the one scenario script to <server>' -TestCases @(
        @{ server = 'by-act' }, @{ server = 'data-view' }
    ) {
        param($server)
        $demo_root = Join-Path $script:repo_root "poc/demo/$server"
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $demo_root $script:demo_script[$server]), [ref]$tokens, [ref]$parse_errors)
        # The server's own art root, MIME map and static handler, as it defines them.
        $definitions = @($ast.FindAll({ param($node)
                    ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -in '$art_root', '$mime') -or
                    ($node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Send-DemoStaticFile') }, $false))
        $definitions.Count | Should -Be 3
        foreach ($definition in $definitions) { . ([scriptblock]::Create($definition.Extent.Text)) }
        $serve = {
            param([string]$url_path)
            $body = [IO.MemoryStream]::new()
            $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $body }
            Send-DemoStaticFile -Response $response -url_path $url_path
            [pscustomobject]@{ status = $response.StatusCode; type = $response.ContentType; bytes = $body.ToArray() }
        }

        $shared = & $serve '/common/scenario-script.js'
        $shared.status | Should -Be 200
        $shared.type | Should -Be 'text/javascript; charset=utf-8'
        $expected = [IO.File]::ReadAllBytes((Join-Path $script:repo_root 'poc/demo/common/scenario-script.js'))
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($shared.bytes)) |
            Should -Be ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))
        (& $serve '/art/icon.svg').status | Should -Be 200
        (& $serve '/').type | Should -Be 'text/html; charset=utf-8'
        # A real file outside common/: only the containment check can reject it.
        Test-Path -LiteralPath (Join-Path $script:repo_root 'test/AmisAd.Lab.psm1') -PathType Leaf | Should -BeTrue
        (& $serve '/common/../../../test/AmisAd.Lab.psm1').status | Should -Be 404
    }

    # A folder whose name only starts with a served root's name is outside it.
    It 'refuses a sibling folder of each served root in <server>' -TestCases @(
        @{ server = 'by-act' }, @{ server = 'data-view' }
    ) {
        param($server)
        $tokens = $null; $parse_errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repo_root "poc/demo/$server/$($script:demo_script[$server])"), [ref]$tokens, [ref]$parse_errors)
        $definitions = @($ast.FindAll({ param($node)
                    ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -in '$art_root', '$mime') -or
                    ($node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Send-DemoStaticFile') }, $false))
        $definitions.Count | Should -Be 3
        # The layout of the repository in a private root, with a file in a
        # sibling of each served folder. The server calculates $art_root from
        # it.
        $demo_root = Join-Path $TestDrive "sibling-$server/poc/demo/$server"
        foreach ($file in 'ui/page.html', '../common/scenario-script.js', '../../components/art/icon.svg',
            "../$server-x/leak.html", '../common-x/leak.js', '../../components/art-x/leak.svg') {
            $target = [IO.Path]::GetFullPath((Join-Path $demo_root $file))
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force
            [IO.File]::WriteAllText($target, $file)
        }
        foreach ($definition in $definitions) { . ([scriptblock]::Create($definition.Extent.Text)) }
        $serve = {
            param([string]$url_path)
            $body = [IO.MemoryStream]::new()
            $response = [pscustomobject]@{ StatusCode = 0; ContentType = ''; ContentLength64 = 0; Headers = @{}; OutputStream = $body }
            Send-DemoStaticFile -Response $response -url_path $url_path
            $response.StatusCode
        }

        foreach ($path in "/ui/page.html", '/common/scenario-script.js', '/art/icon.svg') {
            & $serve $path | Should -Be 200 -Because $path
        }
        foreach ($path in "/../$server-x/leak.html", '/common/../common-x/leak.js', '/art/../art-x/leak.svg') {
            & $serve $path | Should -Be 404 -Because $path
        }
    }
}

# The core->edge SSH key. The private half is made in the cluster VM and stays there.
# The host reads only the public half and writes it into the edges through the harness
# SSH channel. These cases test the parts of that hand-off that an incorrect edit
# breaks without a message. They test the accepted guest input, the command for an
# edge, the driver actions after an error, and that no private data is read.
Describe 'AmisAd demo key hand-off' {
    BeforeAll {
        # A real ed25519 public key and the fingerprint ssh-keygen -l prints for it.
        $script:public_line = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuJrt/8WhXzBmDf0aFbjuT8mVlK/UqFz1dYvOQddkes amisad-demo'
        $script:fingerprint = 'SHA256:MIBWBfQogPtFXPwhbwxswZaC3X/QgcOA+EHWOOgYQeM'
        $script:other_line = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMXDzPQHGoQt3kLvzKj5yG2cE1yBC0w0pGZ0pTgLq1Jm harness'
        $script:fake_private = "-----BEGIN OPENSSH PRIVATE KEY-----`nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW`n-----END OPENSSH PRIVATE KEY-----"
    }

    Context 'what a guest may hand back' {
        It 'rebuilds one ed25519 line with the fixed comment' {
            ConvertTo-AmisAdDemoPublicKey -Text "$($script:public_line)`n" | Should -Be $script:public_line
            ConvertTo-AmisAdDemoPublicKey -Text ($script:public_line -replace ' amisad-demo$', ' someone@laptop') | Should -Be $script:public_line
            ConvertTo-AmisAdDemoPublicKey -Text ($script:public_line -replace ' amisad-demo$', '') | Should -Be $script:public_line
        }

        It 'refuses <case> and builds nothing from it' -TestCases @(
            @{ case = 'a private key block'; text = "-----BEGIN OPENSSH PRIVATE KEY-----`nb3BlbnNzaC1rZXktdjEAAAAA`n-----END OPENSSH PRIVATE KEY-----" }
            @{ case = 'nothing'; text = '' }
            @{ case = 'two keys'; text = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuJrt/8WhXzBmDf0aFbjuT8mVlK/UqFz1dYvOQddkes a`nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMXDzPQHGoQt3kLvzKj5yG2cE1yBC0w0pGZ0pTgLq1Jm b" }
            @{ case = 'an RSA key'; text = 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC7 amisad-demo' }
            @{ case = 'a truncated key'; text = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuJrt amisad-demo' }
            @{ case = 'shell metacharacters in the body'; text = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI'; reboot; echo '0123456789012345678901234567890123 amisad-demo" }
            @{ case = 'a key with a command option in front'; text = 'command="reboot" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuJrt/8WhXzBmDf0aFbjuT8mVlK/UqFz1dYvOQddkes amisad-demo' }
        ) {
            param($case, $text)
            $null = $case
            $arguments = @{ text = $text }
            { ConvertTo-AmisAdDemoPublicKey @arguments } | Should -Throw
        }

        It 'prints the fingerprint ssh-keygen prints' {
            Get-AmisAdKeyFingerprint -public_key $script:public_line | Should -Be $script:fingerprint
        }
    }

    Context 'what an edge is told to do' {
        BeforeAll {
            $script:bash = Get-Command bash -ErrorAction SilentlyContinue
            function Invoke-AuthorizeFixture {
                param([string]$command, [AllowNull()][string]$existing)
                $work = Join-Path $script:fixture_root ('authorize-' + [guid]::NewGuid().ToString('N'))
                $ssh = Join-Path $work 'home/.ssh'
                [void](New-Item -ItemType Directory -Path $ssh -Force)
                if ($null -ne $existing) { [IO.File]::WriteAllText((Join-Path $ssh 'authorized_keys'), $existing, [Text.UTF8Encoding]::new($false)) }
                Push-Location $work
                try {
                    # bash sets HOME from a relative path. Thus the shell does not have to
                    # read a host path of PowerShell.
                    $output = & $script:bash.Source -c ('HOME="$PWD/home"; export HOME; ' + $command) 2>&1
                    $code = $LASTEXITCODE
                } finally { Pop-Location }
                [pscustomobject]@{
                    code = $code; output = ($output -join "`n")
                    keys = Join-Path $ssh 'authorized_keys'; dir = $ssh
                    lines = @(if (Test-Path -LiteralPath (Join-Path $ssh 'authorized_keys')) { [IO.File]::ReadAllLines((Join-Path $ssh 'authorized_keys')) })
                }
            }
        }

        It 'carries the public key and nothing private' {
            $command = Get-AmisAdAuthorizeKeyCommand -public_key $script:public_line
            $command | Should -Match ([regex]::Escape($script:public_line))
            $command | Should -Not -Match 'PRIVATE KEY'
            $command | Should -Not -Match 'amisad-demo-key'
            $command | Should -Not -Match "`n"
        }

        It 'will not build a command from text that is not a public key' {
            { Get-AmisAdAuthorizeKeyCommand -public_key $script:fake_private } | Should -Throw
            { Get-AmisAdAuthorizeKeyCommand -public_key "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI'; reboot; '0123456789012345678901234567890123" } | Should -Throw
        }

        It 'drops whatever comment the guest put after the key rather than passing it on' {
            $command = Get-AmisAdAuthorizeKeyCommand -public_key ($script:public_line -replace ' amisad-demo$', " x'; reboot; '")
            $command | Should -Not -Match 'reboot'
            $command | Should -Match ([regex]::Escape("'$($script:public_line)'"))
        }

        It 'trusts exactly the key it was given, once, keeping the keys it did not write' -Skip:(-not (Get-Command bash -ErrorAction SilentlyContinue)) {
            $command = Get-AmisAdAuthorizeKeyCommand -public_key $script:public_line
            $stale = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLD amisad-demo'
            $first = Invoke-AuthorizeFixture -Command $command -Existing "$($script:other_line)`n$stale`n"
            $first.code | Should -Be 0 -Because $first.output
            $first.lines | Should -Be @($script:other_line, $script:public_line)
            # A second pass makes no change: no duplicate, the same sequence.
            $again = Invoke-AuthorizeFixture -Command $command -Existing ($first.lines -join "`n")
            $again.code | Should -Be 0 -Because $again.output
            $again.lines | Should -Be @($script:other_line, $script:public_line)
        }

        It 'creates the directory and file when the edge has neither' -Skip:(-not (Get-Command bash -ErrorAction SilentlyContinue)) {
            $run = Invoke-AuthorizeFixture -Command (Get-AmisAdAuthorizeKeyCommand -public_key $script:public_line) -Existing $null
            $run.code | Should -Be 0 -Because $run.output
            $run.lines | Should -Be @($script:public_line)
            if ($IsLinux -or $IsMacOS) {
                (Get-Item -Force -LiteralPath $run.dir).UnixMode | Should -Be 'drwx------'
                (Get-Item -Force -LiteralPath $run.keys).UnixMode | Should -Be '-rw-------'
            }
        }

        It 'keeps a key that has no trailing newline and still appends on its own line' -Skip:(-not (Get-Command bash -ErrorAction SilentlyContinue)) {
            $run = Invoke-AuthorizeFixture -Command (Get-AmisAdAuthorizeKeyCommand -public_key $script:public_line) -Existing $script:other_line
            $run.code | Should -Be 0 -Because $run.output
            $run.lines | Should -Be @($script:other_line, $script:public_line)
        }

        It 'leaves the old authorized_keys untouched when a step fails' -Skip:(-not (Get-Command bash -ErrorAction SilentlyContinue)) {
            # A stand-in that returns an error replaces awk. The chain must stop before
            # the move.
            $command = 'awk() { return 1; }; ' + (Get-AmisAdAuthorizeKeyCommand -public_key $script:public_line)
            $run = Invoke-AuthorizeFixture -Command $command -Existing "$($script:other_line)`n"
            $run.code | Should -Not -Be 0
            $run.lines | Should -Be @($script:other_line)
        }

        It 'builds the login proof from validated parts only' {
            Get-AmisAdEdgeLoginCommand -edge_user 'amisad-edge-a-admin' -edge_address '192.168.122.5' |
                Should -Be 'ssh -i "$HOME/.ssh/amisad-demo-key" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 amisad-edge-a-admin@192.168.122.5 true'
            { Get-AmisAdEdgeLoginCommand -edge_user 'x; reboot' -edge_address '192.168.122.5' } | Should -Throw
            { Get-AmisAdEdgeLoginCommand -edge_user 'amisad-edge-a-admin' -edge_address '1.2.3.4; reboot' } | Should -Throw
        }
    }

    Context 'the driver that moves the public half' {
        BeforeAll {
            $fixture_module = Join-Path $script:fixture_root 'AmisAdKeyHostFixture.psm1'
            @'
$script:state = 'running'
$script:start_accepted = $true
function Get-VMState { param([string]$vm_name) $null = $vm_name; return $script:state }
function Start-YurunaVM {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$vm_name)
    if ($PSCmdlet.ShouldProcess($vm_name, 'fixture start')) {
        if ($script:start_accepted) { $script:state = 'running' }
        return @{ success = $script:start_accepted; error_message = 'fixture refused to start' }
    }
}
function Set-KeyFixtureState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test double: sets two module variables.')]
    param([string]$state, [bool]$start_accepted = $true)
    $script:state = $state
    $script:start_accepted = $start_accepted
}
Export-ModuleMember -Function Get-VMState, Start-YurunaVM, Set-KeyFixtureState
'@ | Set-Content -LiteralPath $fixture_module
            Import-Module $fixture_module -Global -Force

            # A guest double. The command selects its answer, and it records all
            # calls.
            $script:calls = [System.Collections.Generic.List[hashtable]]::new()
            $script:answers = @{}
            $script:guest = {
                param([string]$vm_name, [string]$user, [string]$command, [int]$timeout_seconds, [string]$address)
                $null = $timeout_seconds
                $script:calls.Add(@{ vm = $vm_name; user = $user; command = $command; address = $address })
                $kind = if ($command -eq 'true') { 'probe' }
                    elseif ($command -like 'cat *amisad-demo-key.pub*') { 'read' }
                    elseif ($command -like 'umask 077*') { 'authorize' }
                    elseif ($command -like 'ssh -i *') { 'login' }
                    else { 'other' }
                $key = "$kind|$vm_name"
                if ($script:answers.ContainsKey($key)) { return $script:answers[$key] }
                if ($script:answers.ContainsKey($kind)) { return $script:answers[$kind] }
                return @{ success = $true; exit_code = 0; output = '' }
            }
        }
        BeforeEach {
            $script:calls.Clear()
            $script:answers = @{ read = @{ success = $true; exit_code = 0; output = $script:public_line } }
            Set-KeyFixtureState -State 'running'
        }
        AfterAll { Remove-Module AmisAdKeyHostFixture -Force -ErrorAction SilentlyContinue }

        It 'reads the public key, authorizes both edges, then proves each login from the core' {
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 `
                -edge_address @{ 'amisad-edge-a' = '192.0.2.11'; 'amisad-edge-b' = '192.0.2.12' } -Confirm:$false
            $result.ok | Should -BeTrue -Because ($result.lines -join "`n")
            $result.fingerprint | Should -Be $script:fingerprint
            ($script:calls | ForEach-Object { "$($_.vm)/$($_.user)@$($_.address)" }) | Should -Be @(
                'amisad-core/amisad-core-admin@', 'amisad-core/amisad-core-admin@',
                'amisad-edge-a/amisad-edge-a-admin@192.0.2.11', 'amisad-edge-a/amisad-edge-a-admin@192.0.2.11',
                'amisad-edge-b/amisad-edge-b-admin@192.0.2.12', 'amisad-edge-b/amisad-edge-b-admin@192.0.2.12',
                'amisad-core/amisad-core-admin@', 'amisad-core/amisad-core-admin@')
            $script:calls[2].command | Should -Be 'true' -Because 'an address report does not prove sshd is accepting logins'
            $script:calls[3].command | Should -Match ([regex]::Escape($script:public_line))
            $script:calls[6].command | Should -Match 'amisad-edge-a-admin@192\.0\.2\.11 true$'
            $script:calls[7].command | Should -Match 'amisad-edge-b-admin@192\.0\.2\.12 true$'
            ($result.lines -join "`n") | Should -Match 'Connecting to amisad-edge-a at 192\.0\.2\.11, the address that it reported'
        }

        It 'reads only the public file and never copies the private key anywhere' {
            $null = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false
            foreach ($call in $script:calls) {
                # The private path can be used only as the identity of the login proof,
                # which runs ON the core. No command must read it from there.
                if ($call.command -match 'amisad-demo-key(?!\.pub)') {
                    $call.vm | Should -Be 'amisad-core'
                    $call.command | Should -Match '^ssh -i "\$HOME/\.ssh/amisad-demo-key" '
                }
                $call.command | Should -Not -Match '\b(scp|sftp|rsync)\b'
            }
        }

        It 'starts the core when it is not running, and stops when it will not start' {
            Set-KeyFixtureState -State 'off' -start_accepted $false
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'did not start'
            $script:calls.Count | Should -Be 0

            Set-KeyFixtureState -State 'off' -start_accepted $true
            (Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false).ok | Should -BeTrue
        }

        It 'reports the core startup stage and evidence before any guest or key operation' {
            Set-KeyFixtureState -State 'off'
            Mock Start-AmisAdVM -ModuleName AmisAd.Lab -MockWith {
                @{ started = $false; vm_startup_error = 'VMRS volume full'; vm_name = 'amisad-core'; kind = 'storage-capacity';
                   error_code = '0x80070070'; host_storage = @{ status = 'insufficient'; free_bytes = 9GB } }
            }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -Confirm:$false
            $result.ok | Should -BeFalse
            $result.stage | Should -Be 'Start-AmisAdCore'
            $result.vm_name | Should -Be 'amisad-core'
            $result.startup_failure.error_code | Should -Be '0x80070070'
            $result.startup_failure.host_storage.free_bytes | Should -Be 9GB
            ($result.lines -join "`n") | Should -Not -Match 'key hand-off failed|do not trust'
            $script:calls.Count | Should -Be 0
        }

        It 'fails when the core never answers SSH' {
            $script:answers['probe'] = @{ success = $false; exit_code = 255; output = 'connection timed out' }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 0 -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'did not answer SSH'
            ($script:calls | Where-Object { $_.vm -ne 'amisad-core' }).Count | Should -Be 0
        }

        It 'touches no edge when the core cannot give up a public key (<case>)' -TestCases @(
            @{ case = 'the file is missing'; output = 'cat: No such file or directory'; success = $false }
            @{ case = 'it holds a private key'; output = "-----BEGIN OPENSSH PRIVATE KEY-----`nb3BlbnNzaC1rZXktdjEAAAAA`n-----END OPENSSH PRIVATE KEY-----"; success = $true }
            @{ case = 'it holds two keys'; output = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuJrt/8WhXzBmDf0aFbjuT8mVlK/UqFz1dYvOQddkes a`nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMXDzPQHGoQt3kLvzKj5yG2cE1yBC0w0pGZ0pTgLq1Jm b"; success = $true }
        ) {
            param($case, $output, $success)
            $null = $case
            $script:answers['read'] = @{ success = $success; exit_code = $(if ($success) { 0 } else { 1 }); output = $output }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false
            $result.ok | Should -BeFalse
            ($script:calls | Where-Object { $_.vm -like 'amisad-edge-*' }).Count | Should -Be 0
            # The report must not contain the text from the guest.
            ($result.lines -join "`n") | Should -Not -Match 'BEGIN OPENSSH PRIVATE KEY'
            ($result.lines -join "`n") | Should -Not -Match 'b3BlbnNzaC1rZXk'
        }

        It 'waits for an edge to answer SSH at its reported address, and names that address when it never does' {
            $script:answers['probe|amisad-edge-a'] = @{ success = $false; exit_code = 255; output = 'Connection refused' }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 0 `
                -edge_address @{ 'amisad-edge-a' = '192.0.2.11'; 'amisad-edge-b' = '192.0.2.12' } -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'amisad-edge-a did not answer SSH at 192\.0\.2\.11'
            ($script:calls | Where-Object { $_.command -like 'umask 077*' }).Count | Should -Be 0
        }

        It 'identifies edge-b and retains the probe when it stops answering after its address report' {
            $script:answers['probe|amisad-edge-b'] = @{ success = $false; exit_code = 255; output = 'Connection timed out' }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 0 `
                -edge_address @{ 'amisad-edge-a' = '192.168.7.61'; 'amisad-edge-b' = '192.168.7.188' } -Confirm:$false
            $result.ok | Should -BeFalse
            $result.stage | Should -Be 'Sync-AmisAdDemoKey'
            $result.vm_name | Should -Be 'amisad-edge-b'
            $result.address | Should -Be '192.168.7.188'
            $result.probe_failure.exit_code | Should -Be 255
            $result.probe_failure.output | Should -Be 'Connection timed out'
            @($script:calls | Where-Object { $_.vm -eq 'amisad-edge-b' -and $_.command -like 'umask 077*' }).Count | Should -Be 0
        }

        It 'stops at the first edge that cannot be authorized and names it' {
            $script:answers['authorize|amisad-edge-a'] = @{ success = $false; exit_code = 255; output = 'Permission denied (publickey)' }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'amisad-edge-a'
            ($script:calls | Where-Object { $_.vm -eq 'amisad-edge-b' }).Count | Should -Be 0
            ($script:calls | Where-Object { $_.command -like 'ssh -i *' }).Count | Should -Be 0
        }

        It 'fails the warm-up when the core cannot log in to an edge with the key' {
            $script:answers['login|amisad-core'] = @{ success = $false; exit_code = 255; output = 'Permission denied (publickey)' }
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 `
                -edge_address @{ 'amisad-edge-a' = '192.0.2.11'; 'amisad-edge-b' = '192.0.2.12' } -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'cannot log in to amisad-edge-a'
        }

        It 'skips the login proof, loudly, for an edge with no known address' {
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -poll_seconds 0 -ready_seconds 5 -Confirm:$false
            $result.ok | Should -BeTrue
            ($result.lines -join "`n") | Should -Match 'Skipped the login check for amisad-edge-a'
            ($script:calls | Where-Object { $_.command -like 'ssh -i *' }).Count | Should -Be 0
        }

        It 'does nothing under -WhatIf' {
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -invoke_guest $script:guest -WhatIf
            $result.ok | Should -BeTrue
            $script:calls.Count | Should -Be 0
        }
    }

    Context 'the default SSH channel when host discovery finds nothing' {
        # The edges reported new addresses, but the discovery of the host does
        # not find them. Invoke-GuestSsh then dials the bare VM name, which
        # DNS cannot resolve. The hand-off must use the reported address of
        # each edge, with -resolved_address of the framework.
        BeforeEach {
            $script:amis_ad_ssh_calls = [System.Collections.Generic.List[hashtable]]::new()
            $script:amis_ad_public_line = $script:public_line
            Set-Item -Path 'function:global:Invoke-GuestSsh' -Value {
                param([string]$vm_name, [string]$user, [string]$command, [int]$timeout_seconds, [string]$resolved_address)
                $null = $timeout_seconds
                $script:amis_ad_ssh_calls.Add(@{ vm = $vm_name; user = $user; command = $command; resolved_address = $resolved_address })
                if ($vm_name -like 'amisad-edge-*' -and -not $resolved_address) {
                    return @{ success = $false; exit_code = 255; output = "ssh: Could not resolve hostname ${vm_name}: Name or service not known" }
                }
                $output = if ($command -like 'cat *amisad-demo-key.pub*') { $script:amis_ad_public_line } else { '' }
                return @{ success = $true; exit_code = 0; output = $output }
            }
            Set-Item -Path 'function:global:Get-VMIP' -Value { param([string]$vm_name) $null = $vm_name; return '' }
        }
        AfterEach {
            # Unqualified on purpose: Remove-Item does not resolve a global:
            # qualifier on the function drive from a nested scope.
            foreach ($fake in 'Invoke-GuestSsh', 'Get-VMIP') {
                if (Get-Command $fake -CommandType Function -ErrorAction SilentlyContinue) { Remove-Item -Path "function:$fake" -Force }
            }
        }

        It 'installs the key at the reported address and keeps the VM name and user' {
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -poll_seconds 0 -ready_seconds 5 `
                -edge_address @{ 'amisad-edge-a' = '192.168.7.161'; 'amisad-edge-b' = '192.168.7.162' } -Confirm:$false
            $result.ok | Should -BeTrue -Because ($result.lines -join "`n")
            $edge_calls = @($script:amis_ad_ssh_calls | Where-Object { $_.vm -like 'amisad-edge-*' })
            $edge_calls.Count | Should -BeGreaterThan 0
            foreach ($call in $edge_calls) {
                $call.user | Should -Be "$($call.vm)-admin"
                $call.resolved_address | Should -Be $(if ($call.vm -eq 'amisad-edge-a') { '192.168.7.161' } else { '192.168.7.162' })
            }
            # The core has no reported address: it keeps the usual discovery.
            @($script:amis_ad_ssh_calls | Where-Object { $_.vm -eq 'amisad-core' -and $_.resolved_address }).Count | Should -Be 0
        }

        It 'still uses discovery for an edge that reported nothing' {
            $result = Sync-AmisAdDemoKey -yuruna_root $script:fixture_root -poll_seconds 0 -ready_seconds 0 `
                -edge_address @{ 'amisad-edge-b' = '192.168.7.162' } -Confirm:$false
            $result.ok | Should -BeFalse
            $result.reason | Should -Match 'amisad-edge-a did not answer SSH at its discovered address'
            ($result.lines -join "`n") | Should -Match 'No reported address for amisad-edge-a'
        }
    }
}

Describe 'AmisAd edge address evidence' {
    BeforeEach {
        $script:evidence_dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:amis_ad_network_captures = [System.Collections.Generic.List[string]]::new()
    }
    AfterEach {
        # Unqualified on purpose: Remove-Item does not resolve a global:
        # qualifier on the function drive from a nested scope.
        foreach ($fake in 'Get-VMIP', 'Save-VMNetworkState', 'Save-VMSerialCapture', 'Get-VMScreenshot') {
            if (Get-Command $fake -CommandType Function -ErrorAction SilentlyContinue) { Remove-Item -Path "function:$fake" -Force }
        }
    }

    It 'records the reported address, its time, what discovery returns now, and the network capture' {
        Set-Item -Path 'function:global:Get-VMIP' -Value { param([string]$vm_name) if ($vm_name -eq 'amisad-edge-b') { return '192.168.7.162' } return '' }
        Set-Item -Path 'function:global:Save-VMNetworkState' -Value {
            param([string]$vm_name, [string]$output_directory)
            $script:amis_ad_network_captures.Add("$vm_name|$output_directory")
            return $true
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-a', 'amisad-edge-b' -log_dir $script:evidence_dir `
            -edge_address @{ 'amisad-edge-a' = '192.168.7.161'; 'amisad-edge-b' = '192.168.7.162' } `
            -reported_at @{ 'amisad-edge-a' = '2026-10-18T13:24:10.0000000Z' }
        $result.written | Should -BeTrue
        $text = Get-Content -LiteralPath $result.path -Raw
        $text | Should -Match '"reported_at_utc": "2026-10-18T13:24:10\.0000000Z"'
        $record = $text | ConvertFrom-Json
        $a = $record.edges | Where-Object vm -eq 'amisad-edge-a'
        $a.reported_address | Should -Be '192.168.7.161'
        $a.discovery_checked | Should -BeTrue
        $a.discovered_address | Should -BeNullOrEmpty
        $a.network_state_saved | Should -BeTrue
        ($record.edges | Where-Object vm -eq 'amisad-edge-b').discovered_address | Should -Be '192.168.7.162'
        $script:amis_ad_network_captures | Should -Be @("amisad-edge-a|$(Join-Path $script:evidence_dir 'amisad-edge-a')", "amisad-edge-b|$(Join-Path $script:evidence_dir 'amisad-edge-b')")
        ($result.lines -join "`n") | Should -Match 'amisad-edge-a: reported 192\.168\.7\.161; discovery now returns no address'
    }

    It 'never fails the stage when discovery throws, and records the error' {
        Set-Item -Path 'function:global:Get-VMIP' -Value { param([string]$vm_name) $null = $vm_name; throw 'WMI query timed out' }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-a' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $a = (Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json).edges[0]
        $a.discovery_error | Should -Match 'WMI query timed out'
        $a.network_state_saved | Should -BeNullOrEmpty -Because 'a host whose driver has no capture verb records none'
    }

    It 'keeps both edge snapshots and the failed core snapshot on disk' {
        Set-Item -Path 'function:global:Save-VMNetworkState' -Value {
            param([string]$vm_name, [string]$output_directory)
            New-Item -ItemType Directory -Path $output_directory -Force | Out-Null
            @{ vm_name = $vm_name } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output_directory 'vm-network.state.json')
            return $true
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-a', 'amisad-edge-b' -additional_vm 'amisad-core' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        foreach ($vm in 'amisad-edge-a', 'amisad-edge-b', 'amisad-core') {
            $record = Get-Content -LiteralPath (Join-Path $script:evidence_dir "$vm/vm-network.state.json") -Raw | ConvertFrom-Json
            $record.vm_name | Should -Be $vm
        }
    }

    It 'preserves a separate serial capture and frame for every unique involved VM' {
        $script:amis_ad_artifact_captures = [System.Collections.Generic.List[string]]::new()
        Set-Item -Path 'function:global:Save-VMSerialCapture' -Value {
            param([string]$vm_name, [string]$output_directory)
            $script:amis_ad_artifact_captures.Add("serial:$vm_name")
            New-Item -ItemType Directory -Path $output_directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $output_directory 'serial-console.log') -Value "serial $vm_name"
            return $true
        }
        Set-Item -Path 'function:global:Get-VMScreenshot' -Value {
            param([string]$vm_name, [string]$source, [string]$out_file)
            $script:amis_ad_artifact_captures.Add("frame:$vm_name")
            $source | Should -Be 'frame'
            Set-Content -LiteralPath $out_file -Value "frame $vm_name"
            return $out_file
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-a', 'amisad-edge-b' -additional_vm 'amisad-core', 'amisad-edge-b' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics.Count | Should -Be 3
        $script:amis_ad_artifact_captures | Should -Be @('serial:amisad-edge-a', 'frame:amisad-edge-a', 'serial:amisad-edge-b', 'frame:amisad-edge-b', 'serial:amisad-core', 'frame:amisad-core')
        foreach ($vm in 'amisad-edge-a', 'amisad-edge-b', 'amisad-core') {
            Get-Content -LiteralPath (Join-Path $script:evidence_dir "$vm/serial-console.log") | Should -Be "serial $vm"
            Get-Content -LiteralPath (Join-Path $script:evidence_dir "$vm/console.png") | Should -Be "frame $vm"
            $record.vm_diagnostics[$vm].serial_capture.outcome | Should -Be 'saved'
            $record.vm_diagnostics[$vm].screenshot.outcome | Should -Be 'saved'
        }
    }

    It 'continues every capture and keeps the primary evidence when optional capture verbs throw' {
        Set-Item -Path 'function:global:Save-VMSerialCapture' -Value {
            param([string]$vm_name, [string]$output_directory)
            if ($vm_name -eq 'amisad-edge-a') { throw 'serial reader unavailable' }
            New-Item -ItemType Directory -Path $output_directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $output_directory 'serial-console.log') -Value "serial $vm_name"
            return $true
        }
        Set-Item -Path 'function:global:Get-VMScreenshot' -Value {
            param([string]$vm_name, [string]$source, [string]$out_file)
            $null = $source
            if ($vm_name -eq 'amisad-edge-b') { throw 'frame capture unavailable' }
            Set-Content -LiteralPath $out_file -Value "frame $vm_name"
            return $out_file
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-a', 'amisad-edge-b' -additional_vm 'amisad-core' `
            -edge_address @{ 'amisad-edge-b' = '192.168.7.188' } -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics['amisad-edge-a'].serial_capture.outcome | Should -Be 'error'
        $record.vm_diagnostics['amisad-edge-a'].serial_capture.reason | Should -Match 'serial reader unavailable'
        $record.vm_diagnostics['amisad-edge-a'].screenshot.outcome | Should -Be 'saved'
        $record.vm_diagnostics['amisad-edge-b'].serial_capture.outcome | Should -Be 'saved'
        $record.vm_diagnostics['amisad-edge-b'].screenshot.outcome | Should -Be 'error'
        $record.vm_diagnostics['amisad-core'].serial_capture.outcome | Should -Be 'saved'
        $record.vm_diagnostics['amisad-core'].screenshot.outcome | Should -Be 'saved'
        ($record.edges | Where-Object vm -eq 'amisad-edge-b').reported_address | Should -Be '192.168.7.188'
    }

    It 'records unavailable optional capture verbs without failing the evidence write' {
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-b' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics['amisad-edge-b'].serial_capture.outcome | Should -Be 'unavailable'
        $record.vm_diagnostics['amisad-edge-b'].screenshot.outcome | Should -Be 'unavailable'
    }

    It 'distinguishes an empty capture from an unavailable verb and preserves the reader account' {
        Set-Item -Path 'function:global:Save-VMSerialCapture' -Value {
            param([string]$vm_name, [string]$output_directory)
            New-Item -ItemType Directory -Path $output_directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $output_directory 'serial-console.info.txt') -Value "no bytes for $vm_name"
            return $false
        }
        Set-Item -Path 'function:global:Get-VMScreenshot' -Value {
            param([string]$vm_name, [string]$source, [string]$out_file)
            $null = $vm_name, $source
            Set-Content -LiteralPath $out_file -Value '' -NoNewline
            return $out_file
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-b' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics['amisad-edge-b'].serial_capture.outcome | Should -Be 'not-saved'
        $record.vm_diagnostics['amisad-edge-b'].screenshot.outcome | Should -Be 'not-saved'
        Get-Content -LiteralPath (Join-Path $script:evidence_dir 'amisad-edge-b/serial-console.info.txt') | Should -Be 'no bytes for amisad-edge-b'
    }

    It 'retains a frame at the path returned by the host driver when PNG conversion is unavailable' {
        Set-Item -Path 'function:global:Get-VMScreenshot' -Value {
            param([string]$vm_name, [string]$source, [string]$out_file)
            $null = $vm_name, $source
            $ppm_path = [IO.Path]::ChangeExtension($out_file, '.ppm')
            Set-Content -LiteralPath $ppm_path -Value 'P3 1 1 255 0 0 0'
            return $ppm_path
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-b' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics['amisad-edge-b'].screenshot.outcome | Should -Be 'saved'
        $record.vm_diagnostics['amisad-edge-b'].screenshot.path | Should -Be (Join-Path $script:evidence_dir 'amisad-edge-b/console.ppm')
        Get-Content -LiteralPath $record.vm_diagnostics['amisad-edge-b'].screenshot.path | Should -Be 'P3 1 1 255 0 0 0'
    }

    It 'does not claim an old frame when the driver returns no capture' {
        $directory = Join-Path $script:evidence_dir 'amisad-edge-b'
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $old_frame = Join-Path $directory 'console.png'
        Set-Content -LiteralPath $old_frame -Value 'previous frame'
        Set-Item -Path 'function:global:Get-VMScreenshot' -Value {
            param([string]$vm_name, [string]$source, [string]$out_file)
            $null = $vm_name, $source, $out_file
            return $null
        }
        $result = Save-AmisAdEdgeAddressEvidence -edge_vm 'amisad-edge-b' -log_dir $script:evidence_dir
        $result.written | Should -BeTrue
        $record = Get-Content -LiteralPath $result.path -Raw | ConvertFrom-Json -AsHashtable
        $record.vm_diagnostics['amisad-edge-b'].screenshot.outcome | Should -Be 'not-saved'
        $record.vm_diagnostics['amisad-edge-b'].screenshot.path | Should -BeNullOrEmpty
        Get-Content -LiteralPath $old_frame | Should -Be 'previous frame'
    }
}

# No served tree can contain the private key. This is a property of the full
# repository, not of one function, thus the test reads the sources. It finds an
# edit that uses the previous design again (a key made on the host, a key from
# the host service) before it gets to a lab.
Describe 'AmisAd key handling policy' {
    BeforeAll {
        $script:sources = @(Get-ChildItem -LiteralPath $script:repo_root -Recurse -File -Include '*.ps1', '*.psm1', '*.sh', '*.yml', '*.py', '*.cjs' |
            Where-Object { $_.FullName -notmatch '[\\/](\.git|target|node_modules|dist)[\\/]' })
        $script:this_test = $PSCommandPath
        $script:legacy_path = 'handoff' + '[/\\]' + 'amisad-demo-key'
        $script:users_script = 'ubuntu.server.24.amisad-core.users.sh'
    }

    It 'invokes ssh-keygen only inside the cluster VM, never from PowerShell' {
        $offenders = [System.Collections.Generic.List[string]]::new()
        foreach ($file in $script:sources | Where-Object { $_.Extension -in '.ps1', '.psm1' }) {
            $tokens = $null; $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            $calls = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -like 'ssh-keygen*' }, $true)
            foreach ($call in $calls) { $offenders.Add("$($file.FullName):$($call.Extent.StartLineNumber)") }
        }
        foreach ($file in $script:sources | Where-Object { $_.Extension -eq '.sh' -and $_.Name -ne $script:users_script }) {
            $hits = Select-String -LiteralPath $file.FullName -Pattern '\bssh-keygen\b' | Where-Object { $_.Line -notmatch '^\s*#' }
            foreach ($hit in $hits) { $offenders.Add("$($file.FullName):$($hit.LineNumber)") }
        }
        $offenders | Should -BeNullOrEmpty
    }

    It 'generates the pair in the cluster VM users step' {
        $users = $script:sources | Where-Object { $_.Name -eq $script:users_script }
        $users | Should -Not -BeNullOrEmpty
        $text = Get-Content -LiteralPath $users.FullName -Raw
        $text | Should -Match 'ssh-keygen -q -t ed25519 -N '''' -C ''amisad-demo'' -f "\$DEMO_KEY"'
        $text | Should -Not -Match '\b(wget|curl|amisad_host_fetch)\b'
    }

    It 'never names the legacy served key path outside the tests that guard it' {
        $offenders = $script:sources | Where-Object { $_.FullName -ne $script:this_test -and $_.Name -ne 'download_contracts.py' } |
            Select-String -Pattern $script:legacy_path
        @($offenders | ForEach-Object { "$($_.Path):$($_.LineNumber)" }) | Should -BeNullOrEmpty
    }

    It 'has no step that downloads anything key-shaped' {
        $offenders = [System.Collections.Generic.List[string]]::new()
        foreach ($file in $script:sources | Where-Object { $_.Extension -in '.sh', '.ps1', '.psm1', '.yml' -and $_.FullName -ne $script:this_test }) {
            foreach ($hit in (Select-String -LiteralPath $file.FullName -Pattern '(wget|curl|amisad_host_fetch|Invoke-WebRequest|Invoke-RestMethod|\bscp\b).*(amisad-demo|[-_.]key\b|id_ed25519|id_rsa)')) {
                if ($hit.Line -match '^\s*#') { continue }
                $offenders.Add("$($file.FullName):$($hit.LineNumber): $($hit.Line.Trim())")
            }
        }
        $offenders | Should -BeNullOrEmpty
    }

    It 'leaves the scenarios that reach an edge reading the key from the admin home of the cluster VM' {
        # The scenarios connect to an edge only through the shared helper. It
        # has the only login that names the key.
        $helper = Get-Content -LiteralPath (Join-Path $script:repo_root 'poc/test/amisad-scenario.sh') -Raw
        $helper | Should -Match 'ssh_opts=\(-i "\$REAL_HOME/\.ssh/amisad-demo-key"'
        $scenarios = @($script:sources | Where-Object { $_.Name -match '^ubuntu\.server\.24\.amisad-core\.s\d{3}\..+\.sh$' })
        $scenarios.Count | Should -BeGreaterOrEqual 10
        $reaching_an_edge = 0
        foreach ($scenario in $scenarios) {
            $text = Get-Content -LiteralPath $scenario.FullName -Raw
            $text | Should -Not -Match 'amisad-demo-key' -Because "$($scenario.Name) logs in to an edge through the helper"
            if ($text -match '(?m)^\s*amisad_(start|deliver)_slice_runtime ') { $reaching_an_edge++ }
        }
        $reaching_an_edge | Should -BeGreaterOrEqual 9 -Because 'the scenarios that start slice-runtime on an edge all log in with the key'
    }
}


Describe 'Stash dependency failure evidence' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot 'AmisAd.StashService.psm1') -Force -DisableNameChecking
        $script:stash_framework = Join-Path $TestDrive 'stash-framework'
        $extension_dir = Join-Path $script:stash_framework 'framework/runner/extension/stash-service'
        New-Item -ItemType Directory -Path $extension_dir -Force | Out-Null
        @'
function Test-StashServiceHost { param([string]$address) return $address -eq '10.0.0.10' }
function Publish-StashServiceHost { param([string]$address) $env:AMISAD_TEST_STASH_PUBLISHED = $address }
Export-ModuleMember -Function Test-StashServiceHost, Publish-StashServiceHost
'@ | Set-Content -LiteralPath (Join-Path $extension_dir 'default.psm1')
        $modules_dir = Join-Path $script:stash_framework 'framework/runner/modules'
        New-Item -ItemType Directory -Path $modules_dir -Force | Out-Null
        @'
function Get-ExtensionHostAddress {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('stash-service')][string]$extension_area)
    if ($env:AMISAD_TEST_STASH_MODE -eq 'discovery-error') { throw 'Aggregator request failed' }
    if ($env:AMISAD_TEST_STASH_MODE -eq 'unreachable') { return '10.0.0.9' }
    if ($env:AMISAD_TEST_STASH_MODE -eq 'healthy') { return '10.0.0.10' }
    return @()
}
function Get-ExtensionHostLastOutcome {
    return @{ area = 'stash-service'; outcome = 'no-host'; detail = '404 -- no live host'; uri = 'http://pool/api/extension-hosts?area=stash-service' }
}
Export-ModuleMember -Function Get-ExtensionHostAddress, Get-ExtensionHostLastOutcome
'@ | Set-Content -LiteralPath (Join-Path $modules_dir 'Test.Extension.psm1')
        $script:saved_stash_pin = $env:YURUNA_STASH_SERVICE_HOST
    }
    BeforeEach {
        $env:YURUNA_STASH_SERVICE_HOST = ''
        $env:AMISAD_TEST_STASH_PUBLISHED = ''
        Mock -ModuleName AmisAd.StashService Start-Sleep {}
    }
    AfterAll {
        $env:YURUNA_STASH_SERVICE_HOST = $script:saved_stash_pin
        $env:AMISAD_TEST_STASH_MODE = ''
        $env:AMISAD_TEST_STASH_PUBLISHED = ''
        Remove-Module Test.Extension, default, AmisAd.StashService -ErrorAction SilentlyContinue
    }
    It 'retains the discovery endpoint and its no-host response for every failed attempt' {
        $env:AMISAD_TEST_STASH_MODE = 'no-host'
        $r = Resolve-StashService -yuruna_root $script:stash_framework
        $r.address | Should -BeNullOrEmpty
        $r.failures.Count | Should -Be 4
        $r.failures[3].area | Should -Be 'stash-service'
        $r.failures[3].outcome | Should -Be 'no-host'
        $r.failures[3].endpoint | Should -Be 'http://pool/api/extension-hosts?area=stash-service'
        $r.failures[3].detail | Should -Be '404 -- no live host'
        $r.failures[3].attempt | Should -Be 4
    }
    It 'retains a discovery exception instead of reusing an unrelated pool outcome' {
        $env:AMISAD_TEST_STASH_MODE = 'discovery-error'
        $r = Resolve-StashService -yuruna_root $script:stash_framework
        $r.failures[0].outcome | Should -Be 'discovery-error'
        $r.failures[0].detail | Should -Be 'Aggregator request failed'
    }
    It 'retains the health endpoint when a discovered stash does not answer' {
        $env:AMISAD_TEST_STASH_MODE = 'unreachable'
        $r = Resolve-StashService -yuruna_root $script:stash_framework
        $r.address | Should -BeNullOrEmpty
        $r.failures[0].area | Should -Be 'stash-service'
        $r.failures[0].address | Should -Be '10.0.0.9'
        $r.failures[0].endpoint | Should -Be 'http://10.0.0.9/healthz'
        $r.failures[0].outcome | Should -Be 'unreachable'
        $env:AMISAD_TEST_STASH_PUBLISHED | Should -BeNullOrEmpty
    }
    It 'still publishes a verified stash and returns no failure evidence' {
        $env:AMISAD_TEST_STASH_MODE = 'healthy'
        $r = Resolve-StashService -yuruna_root $script:stash_framework
        $r.address | Should -Be '10.0.0.10'
        $r.failures.Count | Should -Be 0
        $env:AMISAD_TEST_STASH_PUBLISHED | Should -Be '10.0.0.10'
    }
}

Describe 'AmisAd touch targets' {
    BeforeAll {
        # The rules under (any-pointer: coarse) in one stylesheet, comments
        # removed, as selector and declaration-body pairs. any-pointer, not
        # pointer: a touch screen beside a mouse reports a fine primary pointer.
        function Get-CoarsePointerRule {
            param([string]$relative_path)
            $css = [regex]::Replace([IO.File]::ReadAllText((Join-Path $script:repo_root $relative_path)), '(?s)/\*.*?\*/', '')
            $rules = @()
            foreach ($block in [regex]::Matches($css, '@media\s*\(any-pointer:\s*coarse\)\s*\{((?:[^{}]*\{[^{}]*\})*)\s*\}')) {
                foreach ($rule in [regex]::Matches($block.Groups[1].Value, '([^{}]+)\{([^{}]*)\}')) {
                    $rules += [pscustomobject]@{
                        selectors = @($rule.Groups[1].Value -split ',' | ForEach-Object { ($_ -replace '\s+', ' ').Trim() })
                        body      = $rule.Groups[2].Value
                    }
                }
            }
            return $rules
        }
        function Get-CoarseDeclaration {
            param([object[]]$rules, [string]$selector, [string]$property)
            return @($rules | Where-Object { $_.selectors -contains $selector } | ForEach-Object {
                    $m = [regex]::Match($_.body, '(?:^|;)\s*' + [regex]::Escape($property) + '\s*:\s*([^;]+)')
                    if ($m.Success) { $m.Groups[1].Value.Trim() }
                })
        }
    }

    It 'gives the web SPA links the 44px floor across as well as up under a coarse pointer' {
        $rules = Get-CoarsePointerRule -relative_path 'poc/components/apps/web-spa/src/brand.css'
        foreach ($selector in '.amisad-home nav a', '.amisad-module header a', '.amisad-module > a') {
            Get-CoarseDeclaration -Rules $rules -Selector $selector -Property 'min-width' | Should -Contain '44px' -Because "$selector can be narrower than a finger"
        }
    }

    It 'gives the data-view hint link the 44px floor under a coarse pointer' {
        $actions = [IO.File]::ReadAllText((Join-Path $script:repo_root 'poc/demo/data-view/ui/actions.js'))
        $actions | Should -Match '<p class=\\"hint\\">[^<]*<a href' -Because 'the cast hint carries the inline Data window link'
        $rules = Get-CoarsePointerRule -relative_path 'poc/demo/data-view/ui/shared.css'
        Get-CoarseDeclaration -Rules $rules -Selector '.hint a' -Property 'min-height' | Should -Contain '44px'
        Get-CoarseDeclaration -Rules $rules -Selector '.hint a' -Property 'min-width' | Should -Contain '44px'
        Get-CoarseDeclaration -Rules $rules -Selector '.hint a' -Property 'display' | Should -Contain 'inline-flex' -Because 'an inline box ignores min-height'
    }
}
