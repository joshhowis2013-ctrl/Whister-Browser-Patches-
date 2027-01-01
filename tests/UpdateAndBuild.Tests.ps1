BeforeAll {
    $script:BuildScript = Join-Path (Split-Path -Parent $PSScriptRoot) "update_and_build.ps1"
    . $script:BuildScript
}

Describe "Whister build helpers" {
    It "keeps the stable pin ahead of the beta pin" {
        $text = Get-Content -LiteralPath $script:BuildScript -Raw
        $pins = [regex]::Matches($text, '\$TargetChromiumVersion = "refs/tags/(?<version>\d+\.\d+\.\d+\.\d+)"')
        $pins.Count | Should -Be 2
        $pins[0].Groups["version"].Value | Should -Be "158.0.8127.37"
        $pins[1].Groups["version"].Value | Should -Be "160.0.8171.0"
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

Describe "Version-specific patch selection" {
    BeforeAll {
        $script:RepoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $script:RepoRoot "patches/Get-WhisterPatchPath.ps1")
    }

    It "keeps the two Chromium 160 tags on separate override copies" {
        $beta = Get-WhisterPatchPath -RepoRoot $script:RepoRoot -PatchName "degoogle_stock_settings.patch" -ChromiumRef "160.0.8171.0"
        $stable = Get-WhisterPatchPath -RepoRoot $script:RepoRoot -PatchName "degoogle_stock_settings.patch" -ChromiumRef "refs/tags/160.0.8195.45"
        $beta | Should -Be (Join-Path $script:RepoRoot "patches/160.0.8171.0/degoogle_stock_settings.patch")
        $stable | Should -Be (Join-Path $script:RepoRoot "patches/160.0.8195.45/degoogle_stock_settings.patch")
        $beta | Should -Not -Be $stable
    }

    It "selects the Chromium 161 override for the newer beta tag" {
        $path = Get-WhisterPatchPath -RepoRoot $script:RepoRoot -PatchName "degoogle_missing_api_keys_infobar.patch" -ChromiumRef "161.0.8219.4"
        $path | Should -Be (Join-Path $script:RepoRoot "patches/161.0.8219.4/degoogle_missing_api_keys_infobar.patch")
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
