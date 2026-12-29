# =========================================================================
# WHISTER BROWSER AUTOMATED MULTI-BRANCH BUILDER & CONFIG INJECTOR
# =========================================================================
param (
    [Parameter(Mandatory=$true)]
    [ValidateSet("stable", "beta")]
    [string]$Channel,
    [switch]$UseStockNewTab,
    [string]$RepoRoot,
    [switch]$Release,
    [string]$ReleaseVersion,
    [switch]$Draft,
    [switch]$Prerelease
)

# 1. CONFIGURE DIRECTORIES AND MILESTONE VERSIONS
$ChromiumSrcDir = "C:\chromium\src"
if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    if (-not [string]::IsNullOrWhiteSpace($env:WHISTER_REPO_ROOT)) {
        $RepoRoot = $env:WHISTER_REPO_ROOT
    } else {
        $RepoRoot = $PSScriptRoot
    }
}
$MyRepoDir = (Resolve-Path -LiteralPath $RepoRoot).Path

function Assert-LastExitCode {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Action
    )
    if ($LASTEXITCODE -ne 0) {
        throw "$Action failed with exit code $LASTEXITCODE."
    }
}

# Release builds must use the checked-out commit, not a leftover tree.
if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_SHA)) {
    Push-Location $MyRepoDir
    try {
        $Head = (git rev-parse HEAD).Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($Head)) {
            throw "Could not read HEAD in $MyRepoDir."
        }
        if ($Head -ne $env:GITHUB_SHA) {
            throw "Release checkout HEAD $Head does not match GITHUB_SHA $($env:GITHUB_SHA)."
        }
        $Dirty = git status --porcelain
        if ($LASTEXITCODE -ne 0) {
            throw "Could not check whether $MyRepoDir is clean."
        }
        if ($Dirty) {
            throw "Release checkout is not clean:`n$Dirty"
        }
    } finally {
        Pop-Location
    }
}

if ($Channel -eq "stable") {
    $TargetChromiumVersion = "refs/tags/158.0.8127.37"
    $BuildOutPath = "out\StableRelease"
    $ConfigFile = "$MyRepoDir\config\stable_args.gn"
} else {
    $TargetChromiumVersion = "refs/tags/160.0.8171.0"
    $BuildOutPath = "out\BetaRelease"
    $ConfigFile = "$MyRepoDir\config\beta_args.gn"
}

Write-Host ">>> Initiating Whister Browser [$Channel] Deployment Sequence..." -ForegroundColor Cyan

# Ensure core repository exists
if (-not (Test-Path $ChromiumSrcDir)) {
    Write-Error "Core engine repository missing. Run your 'fetch chromium' process first."
    Exit
}

# 2. SANITISE CHROMIUM REPOSITORY WORKSPACE
Set-Location $ChromiumSrcDir
Write-Host ">>> Wiping previous channel compilation artifacts..." -ForegroundColor Yellow
git reset --hard
git clean -fd

# 3. SWAP CORE ENGINE HEAD TAG
Write-Host ">>> Switching engine branch to $TargetChromiumVersion..." -ForegroundColor Cyan
git fetch origin "$TargetChromiumVersion`:$TargetChromiumVersion" --no-tags
Assert-LastExitCode "git fetch of $TargetChromiumVersion"
git checkout $TargetChromiumVersion
Assert-LastExitCode "git checkout of $TargetChromiumVersion"
gclient sync --with_branch_heads --with_tags --jobs=4 --force --no-history
Assert-LastExitCode "gclient sync"


# 4. APPLY LAYERED PATCH MODULES
. (Join-Path $MyRepoDir 'patches\Get-WhisterPatchPath.ps1')
Write-Host ">>> Merging shared features..." -ForegroundColor Cyan
$EnabledCommonPatchNames = @(
    "custom_omnibox_placeholder.patch",
    "degoogle_missing_api_keys_infobar.patch",
    "degoogle_settings_interface.patch",
    "theme_native_top_bar.patch",
    "inject_whister_theme.patch",
    "theme_stock_settings.patch",
    "degoogle_stock_settings.patch",
    "whister_customize_chrome.patch",
    "whister_settings_page.patch"
)
if (-not $UseStockNewTab) {
    $EnabledCommonPatchNames += "whister_new_tab.patch"
} else {
    Write-Host ">>> Using Chromium's stock new-tab page as fallback." -ForegroundColor Yellow
}
$EnabledCommonPatchNames += "whister_url_scheme.patch"
$EnabledCommonPatchNames += "whister_ubo.patch"
$CommonPatches = foreach ($PatchName in $EnabledCommonPatchNames) {
    $PatchPath = Get-WhisterPatchPath -RepoRoot $MyRepoDir -PatchName $PatchName -ChromiumRef $TargetChromiumVersion
    if (-not (Test-Path $PatchPath)) {
        throw "Required compatible patch is missing: $PatchPath"
    }
    Write-Host "Selected patch: $PatchPath" -ForegroundColor DarkGray
    Get-Item $PatchPath
}
$DeferredCommonPatches = Get-ChildItem -Path "$MyRepoDir\patches\common\*.patch" -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notin $EnabledCommonPatchNames }
if ($DeferredCommonPatches) {
    $DeferredNames = ($DeferredCommonPatches.Name -join ", ")
    Write-Host ">>> Deferring unported patches: $DeferredNames" -ForegroundColor Yellow
}
$ChannelPatches = Get-ChildItem -Path "$MyRepoDir\patches\$Channel\*.patch" -ErrorAction SilentlyContinue

# Layer A: Shared Code Base Modifications
if ($CommonPatches) {
    foreach ($Patch in $CommonPatches) {
        Write-Host "Applying Base: $($Patch.Name)" -ForegroundColor Green
        git apply  --ignore-whitespace --unidiff-zero --recount --ignore-space-change "$($Patch.FullName)"
        if ($LASTEXITCODE -ne 0) {
            throw "Patch $($Patch.Name) failed to apply. Stopping so an incomplete Whister build is not produced."
        }
    }
}

# Layer B: Unique Channel Configurations
if ($ChannelPatches) {
    foreach ($Patch in $ChannelPatches) {
        Write-Host "Applying $Channel Edge: $($Patch.Name)" -ForegroundColor Green
        git apply --unidiff-zero --recount --ignore-space-change "$($Patch.FullName)"
        if ($LASTEXITCODE -ne 0) {
            throw "Patch $($Patch.Name) failed to apply. Stopping so an incomplete Whister build is not produced."
        }
    }
}
# Layer C: Custom Brand Image Asset Overlays (PNG + ICO)
$CustomAssetsDir = "$MyRepoDir\branding\common\Assets"
$GoogleThemeDir = "$ChromiumSrcDir\chrome\app\theme\chromium"
$BrandingImageDir = "$ChromiumSrcDir\chrome\app\theme\default_100_percent\chromium"

if (Test-Path $CustomAssetsDir) {
    Write-Host ">>> Overwriting default logo assets and Windows binaries with Whister branding graphics..." -ForegroundColor Green
    # Copy all PNGs and the Windows .ico file directly over the defaults
    Copy-Item -Path "$CustomAssetsDir\*.*" -Destination $GoogleThemeDir -Force
    Copy-Item -Path "$CustomAssetsDir\product_logo_32.png" `
        -Destination "$GoogleThemeDir\product_logo_32_beta.png" -Force

    foreach ($LogoFileName in @("product_logo_32.png", "product_logo_32_beta.png")) {
        Copy-Item -Path "$CustomAssetsDir\product_logo_32.png" `
            -Destination "$BrandingImageDir\$LogoFileName" -Force
    }

    foreach ($LogoPath in @(
        "$GoogleThemeDir\product_logo_32.png",
        "$GoogleThemeDir\product_logo_32_beta.png",
        "$BrandingImageDir\product_logo_32.png",
        "$BrandingImageDir\product_logo_32_beta.png"
    )) {
        if (Test-Path $LogoPath) {
            (Get-Item $LogoPath).LastWriteTimeUtc = [DateTime]::UtcNow
        }
    }
}
$WhisterNewTabSrc = "$MyRepoDir\branding\common\new_tab_page"
$WhisterNewTabDest = "$ChromiumSrcDir\chrome\browser\resources\whister_new_tab"
New-Item -ItemType Directory -Path $WhisterNewTabDest -Force | Out-Null
if (Test-Path (Join-Path $WhisterNewTabDest "blocker.html")) {
    Remove-Item -LiteralPath (Join-Path $WhisterNewTabDest "blocker.html") -Force
}
foreach ($FileName in @("settings.html", "settings.css", "settings.js", "setup.html", "index.html", "style.css", "app.js", "whister-logo.png")) {
    $SourceFile = Join-Path $WhisterNewTabSrc $FileName
    if (-not (Test-Path $SourceFile)) {
        throw "Required Whister settings asset is missing: $SourceFile"
    }
    Copy-Item -Path $SourceFile -Destination $WhisterNewTabDest -Force
}

if (-not $UseStockNewTab) {
    Write-Host ">>> Whister new-tab UI staged for chrome://newtab." -ForegroundColor Green
}

# Copy new Whister source files (settings WebUI) into the tree.
# Visual Studio .vs folders are local IDE state and are not part of the overlay.
Get-ChildItem -Path "$MyRepoDir\overlay" -Force | ForEach-Object {
    Copy-Item -Path $_.FullName -Destination $ChromiumSrcDir -Recurse -Force
}
$OverlayIdeState = Join-Path $ChromiumSrcDir "chrome\browser\ui\webui\whister\.vs"
if (Test-Path -LiteralPath $OverlayIdeState) {
    Remove-Item -LiteralPath $OverlayIdeState -Recurse -Force
}

# 5. DYNAMICALLY CREATE OUTPUT FOLDER AND INJECT THE ARGS FILE
Write-Host ">>> Injecting configuration args profile..." -ForegroundColor Cyan
$FullOutDirectory = "$ChromiumSrcDir\$BuildOutPath"

if (-not (Test-Path $FullOutDirectory)) {
    New-Item -ItemType Directory -Path $FullOutDirectory | Out-Null
}
$ExtensionId = "ddkjiahejlhfcafbddmgiahcphecmpfh"
$ExtensionDestDir = "$ChromiumSrcDir\$BuildOutPath\extensions"
$LegacyExtensionManifests = @(
    "$ChromiumSrcDir\$BuildOutPath\default_apps\cjpalhdlnbpafiamejdnhcphjbkeiagm.json",
    "$ChromiumSrcDir\$BuildOutPath\default_apps\$ExtensionId.json",
    "$ExtensionDestDir\cjpalhdlnbpafiamejdnhcphjbkeiagm.json",
    "$ExtensionDestDir\$ExtensionId.json"
)

foreach ($LegacyManifest in $LegacyExtensionManifests) {
    if (Test-Path $LegacyManifest) {
        Remove-Item $LegacyManifest -Force
    }
}

# Copy the corresponding .gn file directly into the compilation target root
Copy-Item -Path $ConfigFile -Destination "$FullOutDirectory\args.gn" -Force
Write-Host ">>> Configurations successfully applied to $BuildOutPath\args.gn" -ForegroundColor Green

$UBlockBuildScript = Join-Path $MyRepoDir "prepare_ublock.ps1"
& $UBlockBuildScript -ChromiumBuildDir $FullOutDirectory

# 6. GENERATE BUILD TARGET ARCHITECTURE FILES AND COMPILE
Write-Host ">>> Running GN Build File Generator..." -ForegroundColor Cyan
cmd /c "gn gen $BuildOutPath"
Assert-LastExitCode "gn gen $BuildOutPath"

Write-Host ">>> Launching Autoninja compiler..." -ForegroundColor Cyan
cmd /c "autoninja -C $BuildOutPath mini_installer"
Assert-LastExitCode "autoninja -C $BuildOutPath mini_installer"

Write-Host ">>> Compilation finished! Check $BuildOutPath\mini_installer.exe" -ForegroundColor Green

if ($Release) {
    if ([string]::IsNullOrWhiteSpace($ReleaseVersion)) {
        throw "-Release requires -ReleaseVersion, for example 160.0.8171.2."
    }
    $publishArgs = @{
        Version = $ReleaseVersion
        Channel = $Channel
        BuildDir = (Join-Path $ChromiumSrcDir $BuildOutPath)
        RepoRoot = $MyRepoDir
    }
    if ($Draft) { $publishArgs.Draft = $true }
    if ($Prerelease) { $publishArgs.Prerelease = $true }
    & (Join-Path $MyRepoDir "scripts\Publish-WhisterRelease.ps1") @publishArgs
}
