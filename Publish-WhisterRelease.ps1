param(
    [Parameter(Mandatory = $true)]
    [string]$Version,

    [ValidateSet("beta", "stable")]
    [string]$Channel = "beta",

    [switch]$SkipBuild,

    [string]$BucketName = "whister-beta-updates",
    [string]$R2Endpoint = "https://bf92ce7047c6e88af0d962201a610aa2.r2.cloudflarestorage.com"
)

$ErrorActionPreference = "Stop"
$RepoDir = $PSScriptRoot
$ScriptsDir = Join-Path $RepoDir "updater\scripts"
$OutDir = if ($Channel -eq "stable") { "C:\chromium\src\out\StableRelease" } else { "C:\chromium\src\out\BetaRelease" }
$Installer = Join-Path $OutDir "mini_installer.exe"
$PublishedInstallerName = "WhisterSetup-$Version.exe"
$LocalTestDir = "$env:LOCALAPPDATA\Whister\LocalUpdateTest"
$PrivateKey = Join-Path $LocalTestDir "manifest-private.pem"
$ManifestOut = Join-Path $LocalTestDir "manifest.json"

Set-Location $RepoDir

# 0. Ensure certificate and ECDSA manifest keys are initialized
if (-not (Test-Path $PrivateKey)) {
    Write-Host ">>> Initializing local signing certificate and manifest keys..." -ForegroundColor Yellow
    $InitScript = Get-ChildItem $ScriptsDir -Filter "*Initialize*.ps1" | Select-Object -First 1
    if (-not $InitScript) { throw "Initialization script not found in $ScriptsDir" }
    & $InitScript.FullName
}

# 1. Build Whister (unless -SkipBuild is passed)
if (-not $SkipBuild) {
    .\update_and_build.ps1 -Channel $Channel
}

if (-not (Test-Path $Installer)) {
    throw "Installer not found at $Installer. Run without -SkipBuild first."
}

# 2. Sign Installer & Generate Signed Update Manifest
Write-Host ">>> Signing $Installer..." -ForegroundColor Cyan
& (Join-Path $ScriptsDir "Sign-WhisterLocalUpdatePackage.ps1") -InstallerPath $Installer

Write-Host ">>> Generating manifest.json for v$Version..." -ForegroundColor Cyan
& (Join-Path $ScriptsDir "New-WhisterUpdateManifest.ps1") `
    -InstallerPath $Installer `
    -Version $Version `
    -PrivateKeyPath $PrivateKey `
    -OutputPath $ManifestOut

# 3. Upload Installer FIRST, then manifest.json SECOND to Cloudflare R2
Write-Host ">>> Uploading installer to Cloudflare R2..." -ForegroundColor Cyan
aws s3 cp $Installer "s3://$BucketName/win/$Channel/$PublishedInstallerName" --endpoint-url $R2Endpoint
if ($LASTEXITCODE -ne 0) { throw "Failed to upload installer to R2." }

Write-Host ">>> Uploading manifest.json to Cloudflare R2..." -ForegroundColor Cyan
aws s3 cp $ManifestOut "s3://$BucketName/win/$Channel/manifest.json" --cache-control "no-cache, no-store, must-revalidate" --endpoint-url $R2Endpoint
if ($LASTEXITCODE -ne 0) { throw "Failed to upload manifest.json to R2." }

Write-Host ">>> Successfully published Whister $Version ($Channel) to Cloudflare R2!" -ForegroundColor Green


