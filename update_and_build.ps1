<#
.SYNOPSIS
    Build Whister Browser for the stable or beta channel.

.DESCRIPTION
    Checks the Chromium checkout, applies the Whister patch series, and builds
    mini_installer. The Chromium pins, patch order, and output directories are
    unchanged. A failed patch rolls the checkout back to its pre-patch state.
    A successful build keeps incremental outputs and the files packaging needs.

.PARAMETER Channel
    stable builds Chromium 160.0.8195.45 into out\StableRelease.
    beta builds Chromium 161.0.8219.4 into out\BetaRelease.

.PARAMETER UseStockNewTab
    Leave Chromium's new-tab page in place and skip whister_new_tab.patch.

.PARAMETER RepoRoot
    Whister repository root. Defaults to WHISTER_REPO_ROOT, then this script's directory.

.PARAMETER Release
    After a successful build, publish with scripts\Publish-WhisterRelease.ps1.

.PARAMETER ReleaseVersion
    Four-part version passed to the release publisher. Required with -Release.

.PARAMETER Draft
    Create the GitHub release as a draft. Used with -Release.

.PARAMETER Prerelease
    Mark the GitHub release as a prerelease. Used with -Release.

.PARAMETER DryRun
    Print the plan, including cleanup, and exit without changing the checkout.

.PARAMETER Resume
    Continue from the stage recorded after the last failed build.

.PARAMETER FromStage
    Start at Preflight, Sync, Patches, Overlay, Configure, Build, or Release.

.PARAMETER NoCleanup
    Leave patch failures and temporary files in place.

.PARAMETER DeepClean
    After a successful build, also remove intermediate files under the channel
    output directory. The packaged runtime files and mini_installer.exe stay.

.EXAMPLE
    .\update_and_build.ps1 -Channel beta

.EXAMPLE
    .\update_and_build.ps1 -Channel stable -DryRun

.EXAMPLE
    .\update_and_build.ps1 -Channel beta -Resume
#>
[CmdletBinding()]
param (
    [ValidateSet("stable", "beta")]
    [string]$Channel,
    [switch]$UseStockNewTab,
    [string]$RepoRoot,
    [switch]$Release,
    [string]$ReleaseVersion,
    [switch]$Draft,
    [switch]$Prerelease,
    [switch]$DryRun,
    [switch]$Resume,
    [ValidateSet("Preflight", "Sync", "Patches", "Overlay", "Configure", "Build", "Release")]
    [string]$FromStage = "Preflight",
    [switch]$NoCleanup,
    [switch]$DeepClean,
    [switch]$ForceReset
)

$ChromiumSrcDir = "C:\chromium\src"
$ChromiumRootDir = "C:\chromium"
$WhisterStatePath = "$ChromiumRootDir\.whister-build-state.json"
$WhisterLogDir = "$ChromiumRootDir\whister-logs"
$WhisterLogRetention = 10
$WhisterStageOrder = @("Preflight", "Sync", "Patches", "Overlay", "Configure", "Build", "Release")

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    if (-not [string]::IsNullOrWhiteSpace($env:WHISTER_REPO_ROOT)) {
        $RepoRoot = $env:WHISTER_REPO_ROOT
    } else {
        $RepoRoot = $PSScriptRoot
    }
}

function Assert-LastExitCode {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Action
    )
    if ($LASTEXITCODE -ne 0) {
        throw "$Action failed with exit code $LASTEXITCODE."
    }
}

function Get-WhisterEnabledPatchNames {
    param([switch]$UseStockNewTab)

    $names = @(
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
        $names += "whister_new_tab.patch"
    }
    $names += "whister_url_scheme.patch"
    $names += "whister_ubo.patch"
    return $names
}

function Get-WhisterPatchHash {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$PatchPaths
    )

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $buffer = New-Object System.Collections.Generic.List[byte]
        foreach ($path in $PatchPaths) {
            $nameBytes = [System.Text.Encoding]::UTF8.GetBytes(([System.IO.Path]::GetFileName($path) + "`n"))
            $buffer.AddRange($nameBytes)
            $buffer.AddRange([System.IO.File]::ReadAllBytes($path))
        }
        $hash = $sha.ComputeHash($buffer.ToArray())
        return ([System.BitConverter]::ToString($hash) -replace "-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-WhisterPatchFailureFiles {
    param([string]$GitOutput)

    $files = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($GitOutput)) {
        return @()
    }
    foreach ($line in ($GitOutput -split "`r?`n")) {
        if ($line -match '^error: patch failed: (?<file>.+):\d+') {
            $files.Add($Matches.file)
        } elseif ($line -match '^error: (?<file>.+): patch does not apply') {
            $files.Add($Matches.file)
        } elseif ($line -match '^error: (?<file>.+): already exists in working directory') {
            $files.Add($Matches.file)
        }
    }
    return @($files | Select-Object -Unique)
}

function Test-WhisterSafeDeletePath {
    param(
        [AllowEmptyString()]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string[]]$AllowedRoots
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.Length -lt 8) {
        return $false
    }
    foreach ($root in $AllowedRoots) {
        if ([string]::IsNullOrWhiteSpace($root)) {
            continue
        }
        $rootFull = [System.IO.Path]::GetFullPath($root).TrimEnd('\', '/')
        if ($full.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
        $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
        $altPrefix = $rootFull + [System.IO.Path]::AltDirectorySeparatorChar
        if ($full.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) -or
            $full.StartsWith($altPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Get-WhisterResumeStage {
    param(
        [string]$RequestedStage,
        [switch]$Resume,
        $State
    )

    if ($Resume -and $State -and $State.failedStage) {
        return [string]$State.failedStage
    }
    if ([string]::IsNullOrWhiteSpace($RequestedStage)) {
        return "Preflight"
    }
    return $RequestedStage
}

function Test-WhisterStageEnabled {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Stage,
        [Parameter(Mandatory = $true)]
        [string]$FromStage
    )

    $stageIndex = [array]::IndexOf($WhisterStageOrder, $Stage)
    $fromIndex = [array]::IndexOf($WhisterStageOrder, $FromStage)
    if ($stageIndex -lt 0 -or $fromIndex -lt 0) {
        return $false
    }
    return $stageIndex -ge $fromIndex
}

function Read-WhisterBuildState {
    param([string]$Path)

    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            return $null
        }
        return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Write-WhisterBuildState {
    param(
        [string]$Path,
        [hashtable]$State
    )

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    ($State | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Clear-WhisterBuildState {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force
    }
}

function Get-WhisterUntrackedFiles {
    param([string]$ChromiumDir)

    $lines = git -C $ChromiumDir ls-files --others --exclude-standard
    if ($LASTEXITCODE -ne 0) {
        throw "Could not list untracked files in $ChromiumDir."
    }
    if (-not $lines) {
        return @()
    }
    return @($lines)
}

function Save-WhisterPrePatchSnapshot {
    param(
        [string]$ChromiumDir,
        [string]$SnapshotDir
    )

    if ([string]::IsNullOrWhiteSpace($SnapshotDir)) {
        throw "Patch snapshot directory is empty."
    }
    New-Item -ItemType Directory -Path $SnapshotDir -Force | Out-Null
    $diffPath = Join-Path $SnapshotDir "pre-patch.diff"
    git -C $ChromiumDir diff --binary HEAD --output="$diffPath"
    if ($LASTEXITCODE -ne 0) {
        throw "Could not snapshot the Chromium checkout before patching."
    }
    $untracked = Get-WhisterUntrackedFiles -ChromiumDir $ChromiumDir
    $untracked | Set-Content -LiteralPath (Join-Path $SnapshotDir "untracked.txt") -Encoding UTF8
    return $SnapshotDir
}

function Restore-WhisterPrePatchSnapshot {
    param(
        [string]$ChromiumDir,
        [string]$SnapshotDir
    )

    $diffPath = Join-Path $SnapshotDir "pre-patch.diff"
    $untrackedPath = Join-Path $SnapshotDir "untracked.txt"
    if (-not (Test-Path -LiteralPath $diffPath)) {
        throw "Patch rollback snapshot is missing: $diffPath"
    }

    $before = @()
    if (Test-Path -LiteralPath $untrackedPath) {
        $before = @(Get-Content -LiteralPath $untrackedPath | Where-Object { $_ })
    }

    git -C $ChromiumDir reset --hard HEAD
    if ($LASTEXITCODE -ne 0) {
        throw "Could not restore tracked Chromium files after the patch failure."
    }
    if ((Get-Item -LiteralPath $diffPath).Length -gt 0) {
        git -C $ChromiumDir apply --binary --whitespace=nowarn $diffPath
        if ($LASTEXITCODE -ne 0) {
            throw "Could not restore the pre-patch Chromium changes."
        }
    }

    $after = Get-WhisterUntrackedFiles -ChromiumDir $ChromiumDir
    foreach ($relative in $after) {
        if ($before -contains $relative) {
            continue
        }
        $full = Join-Path $ChromiumDir $relative
        if (-not (Test-WhisterSafeDeletePath -Path $full -AllowedRoots @($ChromiumDir))) {
            continue
        }
        if (Test-Path -LiteralPath $full) {
            Remove-Item -LiteralPath $full -Force -Recurse
        }
    }

    Get-ChildItem -LiteralPath $ChromiumDir -Recurse -File -Include *.rej, *.orig -ErrorAction SilentlyContinue |
        Where-Object { $before -notcontains $_.FullName.Substring($ChromiumDir.Length).TrimStart('\', '/') } |
        ForEach-Object {
            if (Test-WhisterSafeDeletePath -Path $_.FullName -AllowedRoots @($ChromiumDir)) {
                Remove-Item -LiteralPath $_.FullName -Force
            }
        }
}

function Remove-WhisterPathIfSafe {
    param(
        [string]$Path,
        [string[]]$AllowedRoots
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return [int64]0
    }
    if (-not (Test-WhisterSafeDeletePath -Path $Path -AllowedRoots $AllowedRoots)) {
        throw "Refusing to delete unexpected path: $Path"
    }
    $item = Get-Item -LiteralPath $Path -Force
    $size = [int64]0
    if ($item.PSIsContainer) {
        $measured = Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum
        if ($measured.Sum) { $size = [int64]$measured.Sum }
        Remove-Item -LiteralPath $Path -Recurse -Force
    } else {
        $size = [int64]$item.Length
        Remove-Item -LiteralPath $Path -Force
    }
    return $size
}

function Get-WhisterStaleLogs {
    param(
        [string]$LogDir,
        [int]$Retention
    )

    if (-not (Test-Path -LiteralPath $LogDir)) {
        return @()
    }
    $logs = @(Get-ChildItem -LiteralPath $LogDir -File -Filter "build-*.log" | Sort-Object LastWriteTimeUtc -Descending)
    if ($logs.Count -le $Retention) {
        return @()
    }
    return @($logs | Select-Object -Skip $Retention)
}

function Write-WhisterLog {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
}

function Invoke-WhisterNetworkStep {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [scriptblock]$Action,
        [int]$Attempts = 3
    )

    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $stepStarted = Get-Date
        Write-WhisterLog "Starting $Name (attempt $attempt of $Attempts)."
        & $Action
        if ($LASTEXITCODE -eq 0) {
            Write-WhisterLog "Completed $Name in $((Get-Date) - $stepStarted)."
            return
        }
        Write-WhisterLog "$Name failed with exit code $LASTEXITCODE."
        if ($attempt -lt $Attempts) {
            Write-Host "$Name failed with exit code $LASTEXITCODE. Retrying ($attempt/$Attempts)..." -ForegroundColor Yellow
            Start-Sleep -Seconds (5 * $attempt)
        }
    }
    throw "$Name failed with exit code $LASTEXITCODE after $Attempts attempts."
}

function Invoke-WhisterEnsureChromiumTag {
    param(
        [Parameter(Mandatory = $true)][string]$ChromiumDir,
        [Parameter(Mandatory = $true)][string]$ChromiumRef
    )

    Write-WhisterLog "Checking whether $ChromiumRef is already available."
    git -C $ChromiumDir cat-file -e "${ChromiumRef}^{commit}" 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-WhisterLog "$ChromiumRef is already available; skipping git fetch."
        return
    }

    $shallow = git -C $ChromiumDir rev-parse --is-shallow-repository
    Assert-LastExitCode "git rev-parse --is-shallow-repository"
    $fetchArgs = @("--no-tags", "--progress")
    $fetchSource = "origin"
    if ($shallow -eq "true" -and
        -not [string]::IsNullOrWhiteSpace($env:WHISTER_CHROMIUM_TAG_CACHE) -and
        (Test-Path -LiteralPath $env:WHISTER_CHROMIUM_TAG_CACHE)) {
        git --git-dir $env:WHISTER_CHROMIUM_TAG_CACHE cat-file -e "${ChromiumRef}^{commit}" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $fetchSource = $env:WHISTER_CHROMIUM_TAG_CACHE
            Write-WhisterLog "Using the cached $ChromiumRef."
        } else {
            Write-WhisterLog "Cached tag is unavailable; fetching from origin."
        }
    }
    if ($shallow -eq "true") {
        $fetchArgs += "--depth=1"
        Write-WhisterLog "Fetching the missing tag with depth 1 in the shallow checkout."
    } else {
        Write-WhisterLog "Ignoring the shallow tag cache for this full checkout; fetching from origin."
    }
    Invoke-WhisterNetworkStep -Name "git fetch of $ChromiumRef" -Action {
        git -C $ChromiumDir fetch @fetchArgs $fetchSource "${ChromiumRef}:${ChromiumRef}"
    }
}

function Get-WhisterNewerChromiumWarning {
    param(
        [string]$Channel,
        [string]$PinnedVersion
    )

    $dashChannel = "Stable"
    if ($Channel -eq "beta") {
        $dashChannel = "Beta"
    }
    try {
        $url = "https://chromiumdash.appspot.com/fetch_releases?channel=$dashChannel&platform=Windows&num=1"
        $response = Invoke-WebRequest -Uri $url -TimeoutSec 5 -UseBasicParsing
        $releases = $response.Content | ConvertFrom-Json
        if (-not $releases -or -not $releases[0].version) {
            return $null
        }
        $latest = [string]$releases[0].version
        if ([version]$latest -gt [version]$PinnedVersion) {
            return "Chromium $latest is available for $Channel. This build still uses the pinned $PinnedVersion."
        }
    } catch {
        return $null
    }
    return $null
}

function Test-WhisterCommand {
    param([string]$Name)
    foreach ($candidate in @($Name, "$Name.bat", "$Name.cmd", "$Name.exe")) {
        if (Get-Command $candidate -ErrorAction SilentlyContinue) {
            return $true
        }
    }
    return $false
}

function Get-WhisterPatchTargetPaths {
    param([string]$PatchPath)

    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($line in [System.IO.File]::ReadAllLines($PatchPath)) {
        if ($line -match '^\+\+\+ b/(.+)$') {
            $paths.Add(($Matches[1] -replace '\\', '/'))
        } elseif ($line -match '^diff --git a/.+ b/(.+)$') {
            $paths.Add(($Matches[1] -replace '\\', '/'))
        }
    }
    return @($paths | Select-Object -Unique)
}

function Get-WhisterManagedRelativePaths {
    param(
        [string]$RepoRoot,
        [string[]]$PatchPaths
    )

    $paths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($patchPath in $PatchPaths) {
        foreach ($relative in (Get-WhisterPatchTargetPaths -PatchPath $patchPath)) {
            [void]$paths.Add($relative)
        }
    }
    $overlayRoot = Join-Path $RepoRoot "overlay"
    if (Test-Path -LiteralPath $overlayRoot) {
        Get-ChildItem -LiteralPath $overlayRoot -Recurse -File -Force | ForEach-Object {
            $relative = $_.FullName.Substring($overlayRoot.Length).TrimStart('\', '/') -replace '\\', '/'
            [void]$paths.Add($relative)
        }
    }
    $assetsRoot = Join-Path $RepoRoot "branding\common\Assets"
    if (Test-Path -LiteralPath $assetsRoot) {
        Get-ChildItem -LiteralPath $assetsRoot -File -Force | ForEach-Object {
            [void]$paths.Add(("chrome/app/theme/chromium/" + $_.Name))
        }
    }
    foreach ($logo in @(
        "chrome/app/theme/chromium/product_logo_32.png",
        "chrome/app/theme/chromium/product_logo_32_beta.png",
        "chrome/app/theme/default_100_percent/chromium/product_logo_32.png",
        "chrome/app/theme/default_100_percent/chromium/product_logo_32_beta.png"
    )) {
        [void]$paths.Add($logo)
    }
    foreach ($name in @("settings.html", "settings.css", "settings.js", "setup.html", "index.html", "style.css", "app.js", "whister-logo.png", "whister-setup-logo.png", "browser-logos/chrome.svg", "browser-logos/firefox.svg", "browser-logos/edge.svg", "browser-logos/brave.svg", "browser-logos/helium.svg", "browser-logos/vivaldi.svg", "browser-logos/opera.svg", "browser-logos/opera-gx.svg", "fonts/dm-sans-latin.woff2", "fonts/space-grotesk-latin.woff2", "fonts/OFL-DM-Sans.txt", "fonts/OFL-Space-Grotesk.txt", "blocker.html")) {
        [void]$paths.Add("chrome/browser/resources/whister_new_tab/$name")
    }
    return @($paths)
}

function Get-WhisterStatusPath {
    param([string]$StatusLine)

    if ([string]::IsNullOrWhiteSpace($StatusLine) -or $StatusLine.Length -lt 4) {
        return $null
    }
    $path = $StatusLine.Substring(3).Trim()
    if ($path -match ' -> ') {
        $path = ($path -split ' -> ', 2)[1]
    }
    if ($path.StartsWith('"') -and $path.EndsWith('"')) {
        $path = $path.Substring(1, $path.Length - 2)
    }
    return ($path -replace '\\', '/')
}

function Get-WhisterUnexpectedChanges {
    param(
        [string[]]$StatusLines,
        [string[]]$ManagedPaths
    )

    $unexpected = New-Object System.Collections.Generic.List[string]
    foreach ($line in $StatusLines) {
        $path = Get-WhisterStatusPath -StatusLine $line
        if (-not $path) { continue }
        $managed = $false
        foreach ($managedPath in $ManagedPaths) {
            $pathPrefix = $path.TrimEnd('/') + '/'
            $managedPrefix = $managedPath.TrimEnd('/') + '/'
            if ($path.Equals($managedPath, [System.StringComparison]::OrdinalIgnoreCase) -or
                $path.StartsWith($managedPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
                $managedPath.StartsWith($pathPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                $managed = $true
                break
            }
        }
        if (-not $managed) {
            $unexpected.Add($path)
        }
    }
    return @($unexpected)
}

function Get-WhisterMinimumFreeBytes {
    param([switch]$Incremental)

    if ($Incremental) {
        return [int64]2GB
    }
    return [int64]10GB
}

function Test-WhisterPath {
    param([string]$Path)
    try {
        return Test-Path -LiteralPath $Path
    } catch {
        return $false
    }
}

if ($MyInvocation.InvocationName -eq '.' -or $MyInvocation.Line -match '^\s*\.\s+') {
    return
}

$ErrorActionPreference = "Stop"
$MyRepoDir = (Resolve-Path -LiteralPath $RepoRoot).Path
$runStarted = Get-Date
$stageTimes = [ordered]@{}
$cleanedBytes = [int64]0
$cleanedItems = New-Object System.Collections.Generic.List[string]
$patchSnapshotDir = "$ChromiumRootDir\whister-patch-snapshot"
$buildFailed = $false
$patchFailed = $false

$logPath = "$WhisterLogDir\build-{0:yyyyMMdd-HHmmss}.log" -f $runStarted
if (-not $DryRun) {
    if (-not (Test-Path -LiteralPath $WhisterLogDir)) {
        New-Item -ItemType Directory -Path $WhisterLogDir -Force | Out-Null
    }
    Start-Transcript -Path $logPath -Force | Out-Null
}

function Write-WhisterStage {
    param([string]$Name, [scriptblock]$Action)
    $started = Get-Date
    Write-WhisterLog ">>> $Name started."
    & $Action
    $stageTimes[$Name] = ((Get-Date) - $started).ToString()
    Write-WhisterLog "<<< $Name completed in $($stageTimes[$Name])."
}

try {
    if ([string]::IsNullOrWhiteSpace($Channel)) {
        throw "-Channel is required. Use stable or beta."
    }

    if ($Channel -eq "stable") {
        $TargetChromiumVersion = "refs/tags/160.0.8195.45"
        $BuildOutPath = "out\StableRelease"
        $ConfigFile = "$MyRepoDir\config\stable_args.gn"
    } else {
        $TargetChromiumVersion = "refs/tags/161.0.8219.4"
        $BuildOutPath = "out\BetaRelease"
        $ConfigFile = "$MyRepoDir\config\beta_args.gn"
    }
    $PinnedVersion = $TargetChromiumVersion -replace '^refs/tags/', ''
    $FullOutDirectory = "$ChromiumSrcDir\$BuildOutPath"
    $OutputInstaller = "$FullOutDirectory\mini_installer.exe"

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

    if ($Release -and [string]::IsNullOrWhiteSpace($ReleaseVersion)) {
        throw "-Release requires -ReleaseVersion, for example 160.0.8171.2."
    }

    $state = Read-WhisterBuildState -Path $WhisterStatePath
    $startStage = Get-WhisterResumeStage -RequestedStage $FromStage -Resume:$Resume -State $state
    if ($Resume -and -not $state) {
        Write-Host "No previous build state was found. Starting from Preflight." -ForegroundColor Yellow
        $startStage = "Preflight"
    }

    . (Join-Path $MyRepoDir 'patches\Get-WhisterPatchPath.ps1')
    $EnabledCommonPatchNames = Get-WhisterEnabledPatchNames -UseStockNewTab:$UseStockNewTab
    $patchPaths = @()
    foreach ($PatchName in $EnabledCommonPatchNames) {
        $PatchPath = Get-WhisterPatchPath -RepoRoot $MyRepoDir -PatchName $PatchName -ChromiumRef $TargetChromiumVersion
        if (-not (Test-Path -LiteralPath $PatchPath)) {
            throw "Required compatible patch is missing: $PatchPath"
        }
        $patchPaths += $PatchPath
    }
    $patchHash = Get-WhisterPatchHash -PatchPaths $patchPaths

    $newer = Get-WhisterNewerChromiumWarning -Channel $Channel -PinnedVersion $PinnedVersion
    if ($newer) {
        Write-Host $newer -ForegroundColor Yellow
    }

    $skipSync = $false
    $skipPatches = $false
    if ((Test-WhisterPath -Path $ChromiumSrcDir) -and $state -and $state.patchHash -eq $patchHash -and $state.channel -eq $Channel -and [bool]$state.useStockNewTab -eq [bool]$UseStockNewTab) {
        $currentHead = (git -C $ChromiumSrcDir rev-parse HEAD).Trim()
        $patchedTree = git -C $ChromiumSrcDir status --porcelain
        if ($LASTEXITCODE -eq 0 -and $state.commit -eq $currentHead -and $state.patchesApplied -and $patchedTree) {
            $skipSync = $true
            $skipPatches = $true
        }
    }

    Write-Host "Whister $Channel build plan" -ForegroundColor Cyan
    Write-Host "  Chromium: $TargetChromiumVersion"
    Write-Host "  Output: $OutputInstaller"
    Write-Host "  Start stage: $startStage"
    Write-Host "  Skip sync: $skipSync"
    Write-Host "  Skip patches: $skipPatches"
    Write-Host "  Cleanup: $(-not $NoCleanup)"
    Write-Host "  Deep clean: $DeepClean"
    Write-Host "  Log: $logPath"
    if ($DryRun) {
        Write-Host "Dry run: no checkout, patch, or build commands will run." -ForegroundColor Yellow
        if (-not $NoCleanup) {
            Write-Host "Planned cleanup after a patch failure: restore the pre-patch snapshot and remove this run's .rej/.orig files."
            Write-Host "Planned cleanup after success: remove the patch snapshot, temporary files, and logs beyond $WhisterLogRetention runs."
            if ($DeepClean) {
                Write-Host "Planned deep clean: remove intermediate files under $FullOutDirectory and keep the packaged runtime files and mini_installer.exe."
            } else {
                Write-Host "Incremental build outputs under $FullOutDirectory will be kept."
            }
        }
        return
    }

    if (Test-WhisterStageEnabled -Stage "Preflight" -FromStage $startStage) {
        Write-WhisterStage -Name "Preflight" -Action {
            $problems = New-Object System.Collections.Generic.List[string]
            foreach ($tool in @("git", "gclient", "gn", "autoninja")) {
                if (-not (Test-WhisterCommand -Name $tool)) {
                    $problems.Add("Required tool is not on PATH: $tool. Install Chromium depot_tools and add that directory to PATH.")
                }
            }
            if (-not (Test-Path -LiteralPath $ChromiumSrcDir)) {
                $problems.Add("Core engine repository missing: $ChromiumSrcDir. Run fetch chromium first.")
            }
            if (-not (Test-Path -LiteralPath $ConfigFile)) {
                $problems.Add("Build configuration is missing: $ConfigFile")
            }
            $incremental = (Test-WhisterPath -Path (Join-Path $FullOutDirectory "chrome.exe")) -or (Test-WhisterPath -Path $OutputInstaller)
            $minimumFree = Get-WhisterMinimumFreeBytes -Incremental:$incremental
            $drive = Get-PSDrive -Name C -ErrorAction SilentlyContinue
            if ($drive -and $drive.Free -lt $minimumFree) {
                $problems.Add(("Not enough free disk space on C:. {0:N1} GB is free; at least {1:N1} GB is required for this build." -f ($drive.Free / 1GB), ($minimumFree / 1GB)))
            } elseif ($drive -and $drive.Free -lt 30GB) {
                Write-Host ("Only {0:N1} GB is free on C:. A Chromium build may run out of space." -f ($drive.Free / 1GB)) -ForegroundColor Yellow
            }
            if ($problems.Count -gt 0) {
                throw ($problems -join [Environment]::NewLine)
            }
        }
    }

    if ((Test-WhisterStageEnabled -Stage "Sync" -FromStage $startStage) -and -not $skipSync) {
        Write-WhisterStage -Name "Sync" -Action {
            Write-WhisterLog "Checking Chromium checkout state."
            $dirty = @(git -C $ChromiumSrcDir status --porcelain)
            Assert-LastExitCode "git status"
            $recorded = $state -and $state.patchesApplied -and $state.commit -eq (git -C $ChromiumSrcDir rev-parse HEAD).Trim()
            if ($dirty -and -not $recorded) {
                $migrationPatchPaths = @($patchPaths)
                foreach ($otherRef in @("refs/tags/158.0.8127.37", "refs/tags/160.0.8195.45", "refs/tags/160.0.8171.0", "refs/tags/161.0.8219.4")) {
                    foreach ($PatchName in $EnabledCommonPatchNames) {
                        $otherPath = Get-WhisterPatchPath -RepoRoot $MyRepoDir -PatchName $PatchName -ChromiumRef $otherRef
                        if (Test-Path -LiteralPath $otherPath) {
                            $migrationPatchPaths += $otherPath
                        }
                    }
                }
                $managedPaths = Get-WhisterManagedRelativePaths -RepoRoot $MyRepoDir -PatchPaths $migrationPatchPaths
                $unexpected = Get-WhisterUnexpectedChanges -StatusLines $dirty -ManagedPaths $managedPaths
                if ($unexpected.Count -gt 0 -and -not $ForceReset) {
                    throw "Chromium checkout has local changes that are not from a previous Whister build:`n$($unexpected -join [Environment]::NewLine)`nRe-run with -ForceReset to discard them."
                }
                if ($ForceReset) {
                    Write-Host "ForceReset: discarding local Chromium changes." -ForegroundColor Yellow
                    git -C $ChromiumSrcDir reset --hard HEAD
                    Assert-LastExitCode "git reset"
                    git -C $ChromiumSrcDir clean -fd
                    Assert-LastExitCode "git clean"
                } else {
                    Write-Host "Recognized Chromium changes from a previous Whister build with no state file. Resetting only those Whister files." -ForegroundColor Yellow
                    foreach ($line in $dirty) {
                        $relative = Get-WhisterStatusPath -StatusLine $line
                        if (-not $relative) { continue }
                        $full = Join-Path $ChromiumSrcDir ($relative -replace '/', '\')
                        if ($line.StartsWith('??')) {
                            if (Test-WhisterSafeDeletePath -Path $full -AllowedRoots @($ChromiumSrcDir)) {
                                Remove-Item -LiteralPath $full -Force -Recurse
                            }
                        } else {
                            git -C $ChromiumSrcDir checkout -- $relative
                            Assert-LastExitCode "git checkout of $relative"
                        }
                    }
                }
            } elseif ($dirty) {
                git -C $ChromiumSrcDir reset --hard HEAD
                Assert-LastExitCode "git reset of the recorded Whister patch state"
            }
            Invoke-WhisterEnsureChromiumTag -ChromiumDir $ChromiumSrcDir -ChromiumRef $TargetChromiumVersion
            Write-WhisterLog "Checking out $TargetChromiumVersion."
            git -C $ChromiumSrcDir checkout $TargetChromiumVersion
            Assert-LastExitCode "git checkout of $TargetChromiumVersion"
            $checkedOutCommit = git -C $ChromiumSrcDir rev-parse HEAD
            Assert-LastExitCode "git rev-parse HEAD"
            Write-WhisterLog "Chromium checkout is at $($checkedOutCommit.Trim())."
            Push-Location $ChromiumSrcDir
            try {
                Write-WhisterLog "Running gclient sync with verbose output; dependency synchronization can take several minutes."
                Invoke-WhisterNetworkStep -Name "gclient sync" -Action {
                    gclient sync --with_branch_heads --with_tags --jobs=4 --force --no-history --verbose
                }
            } finally {
                Pop-Location
            }
        }
    } elseif ($skipSync) {
        Write-Host "Skipping git fetch, checkout, and gclient sync. The checkout already matches the recorded patch state." -ForegroundColor DarkGray
    }

    if ((Test-WhisterStageEnabled -Stage "Patches" -FromStage $startStage) -and -not $skipPatches) {
        Write-WhisterStage -Name "Patches" -Action {
            $dirty = git -C $ChromiumSrcDir status --porcelain
            Assert-LastExitCode "git status"
            if ($dirty) {
                throw "Chromium checkout is not clean before patching. Refusing to overwrite local changes:`n$dirty"
            }
            Save-WhisterPrePatchSnapshot -ChromiumDir $ChromiumSrcDir -SnapshotDir $patchSnapshotDir | Out-Null
            $DeferredCommonPatches = Get-ChildItem -Path "$MyRepoDir\patches\common\*.patch" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notin $EnabledCommonPatchNames }
            if ($DeferredCommonPatches) {
                Write-Host ">>> Deferring unported patches: $($DeferredCommonPatches.Name -join ', ')" -ForegroundColor Yellow
            }
            foreach ($PatchPath in $patchPaths) {
                $patchName = Split-Path -Leaf $PatchPath
                Write-Host "Checking Base: $patchName" -ForegroundColor Green
                $checkOutput = git -C $ChromiumSrcDir apply --check --ignore-whitespace --unidiff-zero --recount --ignore-space-change $PatchPath 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    $script:patchFailed = $true
                    $files = Get-WhisterPatchFailureFiles -GitOutput $checkOutput
                    $fileText = if ($files.Count -gt 0) { $files -join ", " } else { "see the git output above" }
                    Write-Host $checkOutput
                    throw "Patch $patchName failed to apply. Conflicting files: $fileText"
                }
                git -C $ChromiumSrcDir apply --ignore-whitespace --unidiff-zero --recount --ignore-space-change $PatchPath
                if ($LASTEXITCODE -ne 0) {
                    $script:patchFailed = $true
                    throw "Patch $patchName failed to apply. Stopping so an incomplete Whister build is not produced."
                }
            }
            $ChannelPatches = Get-ChildItem -Path "$MyRepoDir\patches\$Channel\*.patch" -ErrorAction SilentlyContinue
            if ($ChannelPatches) {
                foreach ($Patch in $ChannelPatches) {
                    Write-Host "Applying $Channel Edge: $($Patch.Name)" -ForegroundColor Green
                    git -C $ChromiumSrcDir apply --unidiff-zero --recount --ignore-space-change "$($Patch.FullName)"
                    if ($LASTEXITCODE -ne 0) {
                        $script:patchFailed = $true
                        throw "Patch $($Patch.Name) failed to apply. Stopping so an incomplete Whister build is not produced."
                    }
                }
            }
            $commit = (git -C $ChromiumSrcDir rev-parse HEAD).Trim()
            Write-WhisterBuildState -Path $WhisterStatePath -State @{
                channel = $Channel
                commit = $commit
                patchHash = $patchHash
                useStockNewTab = [bool]$UseStockNewTab
                patchesApplied = $true
                failedStage = $null
                lastCompletedStage = "Patches"
            }
        }
    } elseif ($skipPatches) {
        Write-Host "Skipping patch application. The recorded patch set is already applied." -ForegroundColor DarkGray
    }

    if (Test-WhisterStageEnabled -Stage "Overlay" -FromStage $startStage) {
        Write-WhisterStage -Name "Overlay" -Action {
            $CustomAssetsDir = "$MyRepoDir\branding\common\Assets"
            $GoogleThemeDir = "$ChromiumSrcDir\chrome\app\theme\chromium"
            $BrandingImageDir = "$ChromiumSrcDir\chrome\app\theme\default_100_percent\chromium"
            if (Test-Path $CustomAssetsDir) {
                Copy-Item -Path "$CustomAssetsDir\*.*" -Destination $GoogleThemeDir -Force
                Copy-Item -Path "$CustomAssetsDir\product_logo_32.png" -Destination "$GoogleThemeDir\product_logo_32_beta.png" -Force
                foreach ($LogoFileName in @("product_logo_32.png", "product_logo_32_beta.png")) {
                    Copy-Item -Path "$CustomAssetsDir\product_logo_32.png" -Destination "$BrandingImageDir\$LogoFileName" -Force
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
            foreach ($FileName in @("settings.html", "settings.css", "settings.js", "setup.html", "index.html", "style.css", "app.js", "whister-logo.png", "whister-setup-logo.png", "browser-logos/chrome.svg", "browser-logos/firefox.svg", "browser-logos/edge.svg", "browser-logos/brave.svg", "browser-logos/helium.svg", "browser-logos/vivaldi.svg", "browser-logos/opera.svg", "browser-logos/opera-gx.svg", "fonts/dm-sans-latin.woff2", "fonts/space-grotesk-latin.woff2", "fonts/OFL-DM-Sans.txt", "fonts/OFL-Space-Grotesk.txt")) {
                $SourceFile = Join-Path $WhisterNewTabSrc $FileName
                if (-not (Test-Path $SourceFile)) {
                    throw "Required Whister settings asset is missing: $SourceFile"
                }
                $DestinationFile = Join-Path $WhisterNewTabDest $FileName
                $DestinationDir = Split-Path -Parent $DestinationFile
                if (-not (Test-Path $DestinationDir)) {
                    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
                }
                Copy-Item -Path $SourceFile -Destination $DestinationFile -Force
            }
            Get-ChildItem -Path "$MyRepoDir\overlay" -Force | ForEach-Object {
                Copy-Item -Path $_.FullName -Destination $ChromiumSrcDir -Recurse -Force
            }
            $OverlayIdeState = Join-Path $ChromiumSrcDir "chrome\browser\ui\webui\whister\.vs"
            if (Test-Path -LiteralPath $OverlayIdeState) {
                Remove-Item -LiteralPath $OverlayIdeState -Recurse -Force
            }
        }
    }

    if (Test-WhisterStageEnabled -Stage "Configure" -FromStage $startStage) {
        Write-WhisterStage -Name "Configure" -Action {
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
            Copy-Item -Path $ConfigFile -Destination "$FullOutDirectory\args.gn" -Force
            & (Join-Path $MyRepoDir "prepare_ublock.ps1") -ChromiumBuildDir $FullOutDirectory
        }
    }

    if (Test-WhisterStageEnabled -Stage "Build" -FromStage $startStage) {
        Write-WhisterStage -Name "Build" -Action {
            Push-Location $ChromiumSrcDir
            try {
                cmd /c "gn gen $BuildOutPath"
                Assert-LastExitCode "gn gen $BuildOutPath"
                cmd /c "autoninja -C $BuildOutPath mini_installer"
                Assert-LastExitCode "autoninja -C $BuildOutPath mini_installer"
            } finally {
                Pop-Location
            }
        }
    }

    if ($Release -and (Test-WhisterStageEnabled -Stage "Release" -FromStage $startStage)) {
        Write-WhisterStage -Name "Release" -Action {
            $publishArgs = @{
                Version = $ReleaseVersion
                Channel = $Channel
                BuildDir = $FullOutDirectory
                RepoRoot = $MyRepoDir
            }
            if ($Draft) { $publishArgs.Draft = $true }
            if ($Prerelease) { $publishArgs.Prerelease = $true }
            & (Join-Path $MyRepoDir "scripts\Publish-WhisterRelease.ps1") @publishArgs
        }
    }

    if (-not $NoCleanup) {
        if (Test-Path -LiteralPath $patchSnapshotDir) {
            $cleanedBytes += Remove-WhisterPathIfSafe -Path $patchSnapshotDir -AllowedRoots @($ChromiumRootDir)
            $cleanedItems.Add($patchSnapshotDir)
        }
        foreach ($stale in (Get-WhisterStaleLogs -LogDir $WhisterLogDir -Retention $WhisterLogRetention)) {
            $cleanedBytes += Remove-WhisterPathIfSafe -Path $stale.FullName -AllowedRoots @($WhisterLogDir)
            $cleanedItems.Add($stale.FullName)
        }
        if ($DeepClean -and (Test-Path -LiteralPath $FullOutDirectory)) {
            foreach ($intermediate in @("obj", "gen")) {
                $intermediatePath = Join-Path $FullOutDirectory $intermediate
                if (Test-Path -LiteralPath $intermediatePath) {
                    $cleanedBytes += Remove-WhisterPathIfSafe -Path $intermediatePath -AllowedRoots @($FullOutDirectory)
                    $cleanedItems.Add($intermediatePath)
                }
            }
        }
    }

    $commit = $null
    if (Test-Path -LiteralPath $ChromiumSrcDir) {
        $commit = (git -C $ChromiumSrcDir rev-parse HEAD).Trim()
    }
    Write-WhisterBuildState -Path $WhisterStatePath -State @{
        channel = $Channel
        commit = $commit
        patchHash = $patchHash
        useStockNewTab = [bool]$UseStockNewTab
        patchesApplied = $true
        failedStage = $null
        lastCompletedStage = "Build"
    }

    Write-Host ">>> Compilation finished! Check $BuildOutPath\mini_installer.exe" -ForegroundColor Green
    Write-Host "Summary" -ForegroundColor Cyan
    Write-Host "  Output: $OutputInstaller"
    Write-Host "  Log: $logPath"
    foreach ($stageName in $stageTimes.Keys) {
        Write-Host "  $stageName took $($stageTimes[$stageName])"
    }
    Write-Host ("  Cleaned {0} item(s), {1:N1} MB" -f $cleanedItems.Count, ($cleanedBytes / 1MB))
    Write-Host ("  Total time: {0}" -f ((Get-Date) - $runStarted).ToString())
} catch {
    $message = $_.Exception.Message
    Write-Host $message -ForegroundColor Red
    if ($patchFailed -and -not $NoCleanup) {
        Write-Host "Rolling back only the Chromium changes from this patch attempt." -ForegroundColor Yellow
        try {
            Restore-WhisterPrePatchSnapshot -ChromiumDir $ChromiumSrcDir -SnapshotDir $patchSnapshotDir
            Clear-WhisterBuildState -Path $WhisterStatePath
            if (Test-Path -LiteralPath $patchSnapshotDir) {
                Remove-WhisterPathIfSafe -Path $patchSnapshotDir -AllowedRoots @($ChromiumRootDir) | Out-Null
            }
            Write-Host "Chromium checkout restored to its pre-patch state." -ForegroundColor Yellow
        } catch {
            Write-Host "Patch rollback failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    } elseif (-not $patchFailed) {
        $failedStage = "Build"
        if ($stageTimes.Count -gt 0) {
            $failedStage = @($stageTimes.Keys)[-1]
        }
        $existing = Read-WhisterBuildState -Path $WhisterStatePath
        $commit = $null
        if ($existing) { $commit = $existing.commit }
        Write-WhisterBuildState -Path $WhisterStatePath -State @{
            channel = $Channel
            commit = $commit
            patchHash = $patchHash
            useStockNewTab = [bool]$UseStockNewTab
            patchesApplied = [bool]($existing -and $existing.patchesApplied)
            failedStage = $failedStage
            lastCompletedStage = $(if ($existing) { $existing.lastCompletedStage } else { $null })
        }
        Write-Host "Build state was kept. Re-run with -Resume to continue from $failedStage." -ForegroundColor Yellow
    }
    $buildFailed = $true
    throw
} finally {
    if (-not $DryRun) {
        try { Stop-Transcript | Out-Null } catch { }
    }
    if ($buildFailed) {
        Write-Host "Build log: $logPath"
    }
}
