BeforeAll {
    $script:BuildScript = Join-Path (Split-Path -Parent $PSScriptRoot) "update_and_build.ps1"
    . $script:BuildScript
}

Describe "Whister build helpers" {
    It "writes timestamped build progress messages" {
        $output = Write-WhisterLog -Message "sync checkpoint" 6>&1 | Out-String
        $output | Should -Match '\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] sync checkpoint'
    }

    It "requests verbose gclient sync output" {
        $text = Get-Content -LiteralPath $script:BuildScript -Raw
        $text | Should -Match '(?m)^\s*gclient sync [^\r\n]*--verbose'
    }

    It "uses the installed Windows toolchain throughout the Actions build job" {
        $workflow = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) ".github/workflows/build.yml") -Raw
        $workflow | Should -Match '(?m)^    env:\r?\n      DEPOT_TOOLS_WIN_TOOLCHAIN: [''"]0[''"]\r?\n'
    }

    It "prepares and validates Chromium's Windows toolchain before fetching sources" {
        $workflow = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) ".github/workflows/build.yml") -Raw
        $workflow | Should -Match '(?m)^\s+runs-on: windows-2025-vs2026\r?$'
        $workflow | Should -Match '(?s)name: Prepare Windows build prerequisites.*?Microsoft\.VisualStudio\.Component\.Windows11SDK\.28000.*?name: Fetch Chromium source'
        $workflow | Should -Match "sdkVersion = '10\.0\.28000\.0'"
        $workflow | Should -Match 'Windows SDK \$sdkVersion is incomplete'
        $workflow | Should -Match 'vs2026_install=\$vs'
        $workflow | Should -Match 'Installer\\setup\.exe'
        $workflow | Should -Not -Match 'Installer\\vs_installer\.exe'
        $workflow | Should -Not -Match '(?m)^\s*\$arguments = "modify [^\r\n]*--wait'
        $workflow | Should -Match '(?m)^\s*\$process = Start-Process -FilePath \$installer -ArgumentList \$arguments -Wait -PassThru'
    }

    It "seeds the pinned tag into the Chromium checkout from the local cache" {
        $workflow = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) ".github/workflows/build.yml") -Raw
        $workflow | Should -Match '(?s)name: Prepare Chromium tag cache.*?name: Seed pinned Chromium tag into checkout.*?git -C C:\\chromium\\src fetch.*?\$env:WHISTER_CHROMIUM_TAG_CACHE'
        $workflow | Should -Match '(?s)name: Seed pinned Chromium tag into checkout.*?name: Run Whister build'
    }

    It "keeps the stable pin ahead of the beta pin" {
        $text = Get-Content -LiteralPath $script:BuildScript -Raw
        $pins = [regex]::Matches($text, '\$TargetChromiumVersion = "refs/tags/(?<version>\d+\.\d+\.\d+\.\d+)"')
        $pins.Count | Should -Be 2
        $pins[0].Groups["version"].Value | Should -Be "160.0.8195.45"
        $pins[1].Groups["version"].Value | Should -Be "161.0.8219.4"
    }

    It "retains the previous beta ref for migrating patched Chromium checkouts" {
        $text = Get-Content -LiteralPath $script:BuildScript -Raw
        $text | Should -Match 'refs/tags/160\.0\.8171\.0'
        $text | Should -Match ([regex]::Escape('refs/tags/161.0.8219.4'))
    }

    It "keeps the build patch order" {
        $names = Get-WhisterEnabledPatchNames
        $names[0] | Should -Be "custom_omnibox_placeholder.patch"
        $names[-1] | Should -Be "whister_ubo.patch"
        $names | Should -Contain "whister_new_tab.patch"
        $names | Should -Contain "whister_customize_chrome.patch"
        (Get-WhisterEnabledPatchNames -UseStockNewTab) | Should -Not -Contain "whister_new_tab.patch"
    }

    It "changes the patch hash when a patch changes" {
        $dir = Join-Path $TestDrive "patches"
        New-Item -ItemType Directory -Path $dir | Out-Null
        $patch = Join-Path $dir "one.patch"
        Set-Content -LiteralPath $patch -Value "first" -Encoding ASCII
        $before = Get-WhisterPatchHash -PatchPaths @($patch)
        Set-Content -LiteralPath $patch -Value "second" -Encoding ASCII
        $after = Get-WhisterPatchHash -PatchPaths @($patch)
        $before | Should -Not -Be $after
    }

    It "names the files from a failed git apply" {
        $output = @"
error: patch failed: chrome/browser/ui/startup/infobar_utils.cc:253
error: chrome/browser/ui/startup/infobar_utils.cc: patch does not apply
"@
        $files = Get-WhisterPatchFailureFiles -GitOutput $output
        $files | Should -Be @("chrome/browser/ui/startup/infobar_utils.cc")
    }

    It "resumes from the recorded failed stage" {
        $state = [pscustomobject]@{ failedStage = "Build" }
        Get-WhisterResumeStage -RequestedStage "Preflight" -Resume -State $state | Should -Be "Build"
        Get-WhisterResumeStage -RequestedStage "Overlay" -State $state | Should -Be "Overlay"
    }

    It "refuses to delete a path outside the allowed roots" {
        $root = Join-Path $TestDrive "allowed"
        $inside = Join-Path $root "build.log"
        $outside = Join-Path $TestDrive "outside.log"
        Test-WhisterSafeDeletePath -Path $root -AllowedRoots @($root) | Should -Be $false
        Test-WhisterSafeDeletePath -Path "" -AllowedRoots @($root) | Should -Be $false
        Test-WhisterSafeDeletePath -Path $outside -AllowedRoots @($root) | Should -Be $false
        Test-WhisterSafeDeletePath -Path $inside -AllowedRoots @($root) | Should -Be $true
    }

    It "treats previous Whister patch and overlay files as managed" {
        $status = @(
            " M chrome/browser/ui/startup/infobar_utils.cc",
            "?? chrome/browser/ui/webui/whister/BUILD.gn",
            "?? notes.txt"
        )
        $managed = @(
            "chrome/browser/ui/startup/infobar_utils.cc",
            "chrome/browser/ui/webui/whister/BUILD.gn"
        )
        $unexpected = Get-WhisterUnexpectedChanges -StatusLines $status -ManagedPaths $managed
        $unexpected | Should -Be @("notes.txt")
    }

    It "requires less free space for an incremental build" {
        (Get-WhisterMinimumFreeBytes -Incremental) | Should -BeLessThan (Get-WhisterMinimumFreeBytes)
        (Get-WhisterMinimumFreeBytes -Incremental) | Should -Be 2GB
    }

    It "selects only logs beyond the retention count" {
        $logDir = Join-Path $TestDrive "logs"
        New-Item -ItemType Directory -Path $logDir | Out-Null
        1..4 | ForEach-Object {
            $path = Join-Path $logDir ("build-{0}.log" -f $_)
            Set-Content -LiteralPath $path -Value "log" -Encoding ASCII
            (Get-Item -LiteralPath $path).LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes($_)
        }
        $stale = @(Get-WhisterStaleLogs -LogDir $logDir -Retention 2)
        $stale.Count | Should -Be 2
    }
}

Describe "Chromium tag fetch" {
    BeforeEach {
        $testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $source = Join-Path $testRoot "source"
        $checkout = Join-Path $testRoot "checkout"
        New-Item -ItemType Directory -Path $testRoot | Out-Null
        git init -q $source
        git -C $source config user.email "test@example.com"
        git -C $source config user.name "Test"
        Set-Content -LiteralPath (Join-Path $source "file.txt") -Value "first"
        git -C $source add file.txt
        git -C $source commit -qm "first"
        git -C $source tag 1.0.0.0
        Set-Content -LiteralPath (Join-Path $source "file.txt") -Value "second"
        git -C $source commit -qam "second"
    }

    It "skips fetching a tag that is already available" {
        git clone -q --no-local $source $checkout
        git -C $checkout remote remove origin
        $log = Invoke-WhisterEnsureChromiumTag -ChromiumDir $checkout -ChromiumRef "refs/tags/1.0.0.0" 6>&1 | Out-String
        $log | Should -Match "already available; skipping git fetch"
    }

    It "skips network fetch after seeding the exact tag from the local cache" {
        $cache = Join-Path $testRoot "cache"
        git clone -q --bare --no-local --depth=1 --branch 1.0.0.0 $source $cache
        git clone -q --no-local --depth=1 --no-tags $source $checkout
        git -C $checkout fetch --no-tags --depth=1 $cache "refs/tags/1.0.0.0:refs/tags/1.0.0.0"
        $LASTEXITCODE | Should -Be 0
        git -C $checkout remote remove origin
        $log = Invoke-WhisterEnsureChromiumTag -ChromiumDir $checkout -ChromiumRef "refs/tags/1.0.0.0" 6>&1 | Out-String
        $log | Should -Match "already available; skipping git fetch"
    }

    It "fetches a missing tag without unshallowing the checkout" {
        git clone -q --no-local --depth=1 --no-tags $source $checkout
        Invoke-WhisterEnsureChromiumTag -ChromiumDir $checkout -ChromiumRef "refs/tags/1.0.0.0"
        git -C $checkout cat-file -e "refs/tags/1.0.0.0^{commit}"
        $LASTEXITCODE | Should -Be 0
        git -C $checkout rev-parse --is-shallow-repository | Should -Be "true"
    }

    It "fetches a missing tag from the cache without contacting origin" {
        $cache = Join-Path $testRoot "cache"
        git clone -q --bare --no-local --depth=1 --branch 1.0.0.0 $source $cache
        git clone -q --no-local --depth=1 --no-tags $source $checkout
        git -C $checkout remote remove origin
        $previousCache = $env:WHISTER_CHROMIUM_TAG_CACHE
        try {
            $env:WHISTER_CHROMIUM_TAG_CACHE = $cache
            Invoke-WhisterEnsureChromiumTag -ChromiumDir $checkout -ChromiumRef "refs/tags/1.0.0.0"
            git -C $checkout cat-file -e "refs/tags/1.0.0.0^{commit}"
            $LASTEXITCODE | Should -Be 0
        } finally {
            $env:WHISTER_CHROMIUM_TAG_CACHE = $previousCache
        }
    }

    It "ignores the shallow cache for a full checkout" {
        $cache = Join-Path $testRoot "cache"
        git clone -q --bare --no-local --depth=1 --branch 1.0.0.0 $source $cache
        git clone -q --no-local --no-tags $source $checkout
        $previousCache = $env:WHISTER_CHROMIUM_TAG_CACHE
        try {
            $env:WHISTER_CHROMIUM_TAG_CACHE = $cache
            $output = Invoke-WhisterEnsureChromiumTag -ChromiumDir $checkout -ChromiumRef "refs/tags/1.0.0.0" 6>&1 | Out-String
            $output | Should -Match "Ignoring the shallow tag cache for this full checkout"
        } finally {
            $env:WHISTER_CHROMIUM_TAG_CACHE = $previousCache
        }
        git -C $checkout cat-file -e "refs/tags/1.0.0.0^{commit}"
        $LASTEXITCODE | Should -Be 0
        git -C $checkout rev-parse --is-shallow-repository | Should -Be "false"
    }
}

Describe "Patch rollback" {
    It "restores the pre-patch tree and removes only files created by the failed run" {
        $repo = Join-Path $TestDrive "chromium"
        $snapshot = Join-Path $TestDrive "snapshot"
        New-Item -ItemType Directory -Path $repo | Out-Null
        Push-Location $repo
        try {
            git init -q
            git config user.email "test@example.com"
            git config user.name "Test"
            Set-Content -LiteralPath "tracked.txt" -Value "original" -Encoding ASCII
            Set-Content -LiteralPath "user.txt" -Value "keep me" -Encoding ASCII
            git add tracked.txt user.txt
            git commit -qm "base"
            Set-Content -LiteralPath "user.txt" -Value "user change" -Encoding ASCII
            Set-Content -LiteralPath "preexisting.txt" -Value "already here" -Encoding ASCII

            Save-WhisterPrePatchSnapshot -ChromiumDir $repo -SnapshotDir $snapshot | Out-Null
            Set-Content -LiteralPath "tracked.txt" -Value "patched" -Encoding ASCII
            Set-Content -LiteralPath "created-by-patch.txt" -Value "new" -Encoding ASCII
            Set-Content -LiteralPath "tracked.txt.rej" -Value "reject" -Encoding ASCII

            Restore-WhisterPrePatchSnapshot -ChromiumDir $repo -SnapshotDir $snapshot

            (Get-Content -LiteralPath "tracked.txt" -Raw).Trim() | Should -Be "original"
            (Get-Content -LiteralPath "user.txt" -Raw).Trim() | Should -Be "user change"
            Test-Path -LiteralPath "preexisting.txt" | Should -Be $true
            Test-Path -LiteralPath "created-by-patch.txt" | Should -Be $false
            Test-Path -LiteralPath "tracked.txt.rej" | Should -Be $false
        } finally {
            Pop-Location
        }
    }
}
