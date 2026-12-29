param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')]
    [string]$Version,
    [ValidateSet("stable", "beta")]
    [string]$Channel = "beta",
    [string]$InstallerPath,
    [string]$BuildDir,
    [switch]$Draft,
    [switch]$Prerelease,
    [string]$RepoRoot,
    [string]$ReleaseRepo
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    $RepoRoot = if ($env:WHISTER_REPO_ROOT) { $env:WHISTER_REPO_ROOT } else { Split-Path $PSScriptRoot -Parent }
}
$RepoRoot = (Resolve-Path $RepoRoot).Path

if ([string]::IsNullOrWhiteSpace($ReleaseRepo)) {
    $ReleaseRepo = if ($env:RELEASE_REPO) { $env:RELEASE_REPO } else { "joshhowis2013-ctrl/Whister-BETA-" }
}
if ($ReleaseRepo -notmatch '^[^/\s]+/[^/\s]+$') {
    throw "ReleaseRepo must be owner/name. Found '$ReleaseRepo'."
}

if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = if ($Channel -eq "stable") {
        "C:\chromium\src\out\StableRelease"
    } else {
        "C:\chromium\src\out\BetaRelease"
    }
}

$Dist = Join-Path $RepoRoot "dist"
$ExpectedName = "WhisterAnimatedSetup-$Version.exe"
if ([string]::IsNullOrWhiteSpace($InstallerPath)) {
    $InstallerPath = Join-Path $Dist $ExpectedName
}

if (-not (Test-Path $InstallerPath -PathType Leaf)) {
    Write-Host "Packaging $ExpectedName from $BuildDir" -ForegroundColor Cyan
    & (Join-Path $RepoRoot "package_animated_installer.ps1") -BuildDir $BuildDir -AppVersion $Version -OutName $ExpectedName
    if ($LASTEXITCODE -ne 0) {
        throw "package_animated_installer.ps1 failed with exit code $LASTEXITCODE."
    }
}

if (-not (Test-Path $InstallerPath -PathType Leaf)) {
    throw "Packaged installer not found: $InstallerPath"
}
$installerName = Split-Path $InstallerPath -Leaf
if ($installerName -ne $ExpectedName) {
    throw "Installer asset must be named $ExpectedName. Found $installerName."
}

function Test-WhisterSigningConfigured {
    if ($env:WHISTER_CODESIGN_PFX -and (Test-Path $env:WHISTER_CODESIGN_PFX -PathType Leaf)) { return $true }
    if ($env:WHISTER_CODESIGN_THUMBPRINT) { return $true }
    $localThumbprint = Join-Path $env:LOCALAPPDATA "Whister\LocalUpdateTest\code-signing-thumbprint.txt"
    return (Test-Path $localThumbprint -PathType Leaf)
}

function Get-WhisterManifestKeyPath {
    if ($env:WHISTER_MANIFEST_PRIVATE_KEY_PATH -and (Test-Path $env:WHISTER_MANIFEST_PRIVATE_KEY_PATH -PathType Leaf)) {
        return $env:WHISTER_MANIFEST_PRIVATE_KEY_PATH
    }
    $defaultKey = Join-Path $env:USERPROFILE ".whister\update-manifest-private.pem"
    if (Test-Path $defaultKey -PathType Leaf) { return $defaultKey }
    return $null
}

$signingConfigured = Test-WhisterSigningConfigured
$manifestKey = Get-WhisterManifestKeyPath
$signed = $false

if ($signingConfigured) {
    & (Join-Path $RepoRoot "updater\scripts\Sign-WhisterLocalInstaller.ps1") -InstallerPath $InstallerPath
    $signed = $true
}
else {
    Write-Warning "No Authenticode certificate is configured. The release can be a draft or prerelease only."
}

if (-not $signed) {
    if (-not $Draft -and -not $Prerelease) {
        throw "Unsigned builds cannot be published as a full release. Pass -Draft or -Prerelease, or configure signing."
    }
}

$hash = (Get-FileHash $InstallerPath -Algorithm SHA256).Hash.ToLowerInvariant()
$size = (Get-Item $InstallerPath).Length
$hashPath = "$InstallerPath.sha256"
"$hash  $installerName" | Set-Content $hashPath -Encoding ascii

$manifestPath = $null
$publishManifest = $signed -and $manifestKey -and -not $Draft -and $Channel -eq "beta"
if ($signed -and -not $manifestKey) {
    Write-Warning "Installer is signed, but no manifest private key was found. The update manifest will not be published."
}
if ($publishManifest) {
    $manifestPath = Join-Path $Dist "manifest.json"
    & (Join-Path $RepoRoot "updater\scripts\New-WhisterUpdateManifest.ps1") `
        -InstallerPath $InstallerPath `
        -Version $Version `
        -PrivateKeyPath $manifestKey `
        -Channel $Channel `
        -OutputPath $manifestPath
}
elseif ($signed -and -not $Draft -and -not $Prerelease -and $Channel -eq "beta" -and -not $manifestKey) {
    throw "A signed beta release needs the update-manifest private key before it can be marked latest."
}

$tag = "v$Version"
$releaseName = if ($Channel -eq "beta") { "Whister Beta $Version" } else { "Whister $Version" }
$notesPath = Join-Path ([System.IO.Path]::GetTempPath()) "whister-release-notes-$Version.md"
$previousTag = git -C $RepoRoot describe --tags --abbrev=0 2>$null
if ($LASTEXITCODE -eq 0 -and $previousTag) {
    $commits = git -C $RepoRoot log "$previousTag..HEAD" --pretty=format:"- %s"
} else {
    $commits = git -C $RepoRoot log -20 --pretty=format:"- %s"
}
if (-not $commits) { $commits = "- No commits recorded since the previous tag." }
@(
    "channel: $Channel"
    "version: $Version"
    "sha256: $hash"
    "size: $size"
    ""
    "## Changes"
    $commits
) | Set-Content $notesPath -Encoding utf8

$ghArgs = @(
    "release", "create", $tag,
    $InstallerPath,
    $hashPath,
    "--repo", $ReleaseRepo,
    "--title", $releaseName,
    "--notes-file", $notesPath
)
if ($Draft) { $ghArgs += "--draft" }
if ($Prerelease) { $ghArgs += "--prerelease" }
if ($Draft -or $Prerelease -or -not $signed) {
    $ghArgs += @("--latest=false")
}
if ($manifestPath) {
    $ghArgs += $manifestPath
}

& gh @ghArgs
if ($LASTEXITCODE -ne 0) {
    throw "gh release create failed with exit code $LASTEXITCODE."
}

if ($publishManifest -and $env:R2_ACCESS_KEY_ID -and $env:R2_SECRET_ACCESS_KEY -and $env:R2_ENDPOINT) {
    $bucket = if ($env:R2_BUCKET) { $env:R2_BUCKET } else { "whister-updates" }
    aws s3 cp $InstallerPath "s3://$bucket/win/beta/$installerName" --endpoint-url $env:R2_ENDPOINT
    if ($LASTEXITCODE -ne 0) { throw "R2 installer upload failed." }
    aws s3 cp $manifestPath "s3://$bucket/win/beta/manifest.json" --cache-control "no-cache, no-store, must-revalidate" --endpoint-url $env:R2_ENDPOINT
    if ($LASTEXITCODE -ne 0) { throw "R2 manifest upload failed." }
}
elseif ($publishManifest) {
    Write-Warning "Signed manifest was created, but R2 credentials are not configured. The GitHub release was published without uploading the update feed."
}

Write-Host "Release $tag created on $ReleaseRepo for $installerName" -ForegroundColor Green
Write-Host "SHA256 $hash"
if ($ReleaseRepo -eq "joshhowis2013-ctrl/Whister-BETA-") {
    Write-Host "Whister-BETA- updates the website from its own release event. No repository_dispatch was sent."
}
