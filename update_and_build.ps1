# =========================================================================
# WHISTER BROWSER AUTOMATED MULTI-BRANCH BUILDER & CONFIG INJECTOR
# =========================================================================
param (
    [Parameter(Mandatory=$true)]
    [ValidateSet("stable", "beta")]
    [string]$Channel,
    [switch]$UseStockNewTab
)

# 1. CONFIGURE DIRECTORIES AND MILESTONE VERSIONS
$ChromiumSrcDir = "C:\chromium\src"
$MyRepoDir = "C:\whister-browser"

if ($Channel -eq "stable") {
    $TargetChromiumVersion = "refs/tags/158.0.8127.37"
    $BuildOutPath = "out\StableRelease"
    $ConfigFile = "$MyRepoDir\config\stable_args.gn"
} else {
    $TargetChromiumVersion = "refs/tags/160.0.8171.1"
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
git checkout $TargetChromiumVersion
gclient sync --with_branch_heads --with_tags --jobs=4 --force --no-history

# Give Whister releases a higher patch revision than the upstream Chromium tag.
# This keeps updater comparisons monotonic without pretending to be an upstream
# Chromium release.
$VersionFile = "$ChromiumSrcDir\chrome\VERSION"
$VersionLines = Get-Content $VersionFile
$VersionParts = @{}
foreach ($VersionLine in $VersionLines) {
    if ($VersionLine -match '^(MAJOR|MINOR|BUILD|PATCH)=(\d+)$') {
        $VersionParts[$matches[1]] = [int]$matches[2]
    }
}
foreach ($RequiredVersionPart in @("MAJOR", "MINOR", "BUILD", "PATCH")) {
    if (-not $VersionParts.ContainsKey($RequiredVersionPart)) {
        throw "Chromium version file is missing ${RequiredVersionPart}: $VersionFile"
    }
}
$VersionParts["PATCH"]++
@(
    "MAJOR=$($VersionParts.MAJOR)"
    "MINOR=$($VersionParts.MINOR)"
    "BUILD=$($VersionParts.BUILD)"
    "PATCH=$($VersionParts.PATCH)"
) | Set-Content -Path $VersionFile -Encoding ascii
Write-Host ">>> Whister release version: $($VersionParts.MAJOR).$($VersionParts.MINOR).$($VersionParts.BUILD).$($VersionParts.PATCH)" -ForegroundColor Green


# 4. APPLY LAYERED PATCH MODULES
Write-Host ">>> Merging shared features..." -ForegroundColor Cyan
$EnabledCommonPatchNames = @(
    "custom_omnibox_placeholder.patch",
    "degoogle_missing_api_keys_infobar.patch",
    "degoogle_settings_interface.patch",
    "theme_native_top_bar.patch",
    "whister_dynamic_tab_bar.patch",
    "whister_stock_settings_preview.patch",
    "inject_whister_theme.patch",
    "theme_stock_settings.patch",
    "degoogle_stock_settings.patch",
    "whister_customize_chrome.patch",
    "whister_settings_page.patch",
    "whister_stock_weather.patch",
    "whister_weather.patch",
    "whister_split_tabs_ui.patch"
)
if (-not $UseStockNewTab) {
    $EnabledCommonPatchNames += "whister_new_tab.patch"
} else {
    Write-Host ">>> Using Chromium's stock new-tab page as fallback." -ForegroundColor Yellow
}
$EnabledCommonPatchNames += "whister_url_scheme.patch"
$EnabledCommonPatchNames += "whister_ubo.patch"
$CommonPatches = foreach ($PatchName in $EnabledCommonPatchNames) {
    $PatchPath = Join-Path "$MyRepoDir\patches\common" $PatchName
    if (-not (Test-Path $PatchPath)) {
        throw "Required compatible patch is missing: $PatchPath"
    }
    Get-Item $PatchPath
}
$DeferredCommonPatches = Get-ChildItem -Path "$MyRepoDir\patches\common\*.patch" -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notin $EnabledCommonPatchNames }
if ($DeferredCommonPatches) {
    $DeferredNames = ($DeferredCommonPatches.Name -join ", ")
    Write-Host ">>> Deferring unported patches: $DeferredNames" -ForegroundColor Yellow
}
$ChannelPatches = Get-ChildItem -Path "$MyRepoDir\patches\$Channel\*.patch" -ErrorAction SilentlyContinue

function Stage-AppliedPatch {
    param([System.IO.FileInfo]$Patch)

    $PatchPaths = Select-String -Path $Patch.FullName -Pattern '^diff --git a/(.+?) b/.+$' |
        ForEach-Object { $_.Matches[0].Groups[1].Value }
    if (-not $PatchPaths) {
        throw "Patch $($Patch.Name) does not declare any files to stage."
    }

    git add --all -- $PatchPaths
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to stage applied patch $($Patch.Name). Stopping so the Chromium checkout remains consistent."
    }
}

# Layer A: Shared Code Base Modifications
if ($CommonPatches) {
    foreach ($Patch in $CommonPatches) {
        Write-Host "Applying Base: $($Patch.Name)" -ForegroundColor Green
        $ApplyArguments = @("--ignore-whitespace", "--unidiff-zero", "--recount", "--ignore-space-change")
        if (Select-String -Path $Patch.FullName -Pattern '^index ' -Quiet) {
            $ApplyArguments = @("--3way") + $ApplyArguments
        }
        & git apply @ApplyArguments "$($Patch.FullName)"
        if ($LASTEXITCODE -ne 0) {
            throw "Patch $($Patch.Name) failed to apply. Stopping so an incomplete Whister build is not produced."
        }
        Stage-AppliedPatch $Patch
    }
}

# Layer B: Unique Channel Configurations
if ($ChannelPatches) {
    foreach ($Patch in $ChannelPatches) {
        Write-Host "Applying $Channel Edge: $($Patch.Name)" -ForegroundColor Green
        $ApplyArguments = @("--unidiff-zero", "--recount", "--ignore-space-change")
        if (Select-String -Path $Patch.FullName -Pattern '^index ' -Quiet) {
            $ApplyArguments = @("--3way") + $ApplyArguments
        }
        & git apply @ApplyArguments "$($Patch.FullName)"
        if ($LASTEXITCODE -ne 0) {
            throw "Patch $($Patch.Name) failed to apply. Stopping so an incomplete Whister build is not produced."
        }
        Stage-AppliedPatch $Patch
    }
}
# Layer C: Custom Brand Image Asset Overlays (PNG + ICO)
$CustomAssetsDir = "$MyRepoDir\branding\common\Assets"
$GoogleThemeDir = "$ChromiumSrcDir\chrome\app\theme\chromium"
$WindowsThemeDir = "$GoogleThemeDir\win"
$BrandingImageDir = "$ChromiumSrcDir\chrome\app\theme\default_100_percent\chromium"

if (Test-Path $CustomAssetsDir) {
    Write-Host ">>> Overwriting default logo assets and Windows binaries with Whister branding graphics..." -ForegroundColor Green
    @"
COMPANY_FULLNAME=Whister Software
COMPANY_SHORTNAME=Whister
PRODUCT_FULLNAME=Whister Browser
PRODUCT_SHORTNAME=Whister
PRODUCT_INSTALLER_FULLNAME=Whister Browser Installer
PRODUCT_INSTALLER_SHORTNAME=Whister Installer
COPYRIGHT=Copyright @LASTCHANGE_YEAR@ Whister Software. All rights reserved.
MAC_BUNDLE_ID=com.whister.browser
MAC_CREATOR_CODE=Whst
MAC_TEAM_ID=
"@ | Set-Content -Path "$GoogleThemeDir\BRANDING" -Encoding ascii
    # Stage only the browser's intended stock theme assets. The 128px artwork
    # is reserved for branded pages and must not become the toolbar logo.
    foreach ($AssetName in @("chromium.ico", "logo_chromium_color.png", "product_logo_32.png")) {
        $DestinationDir = if ($AssetName -eq "chromium.ico") { $WindowsThemeDir } else { $GoogleThemeDir }
        Copy-Item -Path "$CustomAssetsDir\$AssetName" -Destination $DestinationDir -Force
    }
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
Copy-Item -LiteralPath (Join-Path $MyRepoDir "branding\common\Assets\Ublock-whister.png") `
    -Destination (Join-Path $WhisterNewTabDest "Ublock-whister.png") -Force
Copy-Item -LiteralPath (Join-Path $WhisterNewTabSrc "whister-logo.png") `
    -Destination (Join-Path $WhisterNewTabDest "whister-logo.png") -Force

if (-not $UseStockNewTab) {
    Write-Host ">>> Whister new-tab UI staged for chrome://newtab." -ForegroundColor Green
}

# Copy new Whister source files (settings WebUI) into the tree.
Copy-Item -Path "$MyRepoDir\overlay\*" -Destination $ChromiumSrcDir -Recurse -Force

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
& $UBlockBuildScript -ChromiumBuildDir $FullOutDirectory -AllowFilterDownloads

# 6. GENERATE BUILD TARGET ARCHITECTURE FILES AND COMPILE
Write-Host ">>> Running GN Build File Generator..." -ForegroundColor Cyan
cmd /c "gn gen $BuildOutPath"

Write-Host ">>> Launching Autoninja compiler..." -ForegroundColor Cyan
cmd /c "autoninja -C $BuildOutPath mini_installer"

Write-Host ">>> Compilation finished! Check $BuildOutPath\mini_installer.exe" -ForegroundColor Green
