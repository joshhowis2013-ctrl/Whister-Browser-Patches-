param(
    [Parameter(Mandatory = $true)]
    [string]$InstallerPath,
    [string]$Thumbprint = $env:WHISTER_CODESIGN_THUMBPRINT,
    [string]$PfxPath = $env:WHISTER_CODESIGN_PFX,
    [string]$PfxPassword = $env:WHISTER_CODESIGN_PFX_PASSWORD,
    [string]$TestDirectory = (Join-Path $env:LOCALAPPDATA "Whister\LocalUpdateTest")
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $InstallerPath -PathType Leaf)) {
    throw "Installer not found: $InstallerPath"
}

$certificate = $null
if (-not [string]::IsNullOrWhiteSpace($PfxPath)) {
    if (-not (Test-Path $PfxPath -PathType Leaf)) {
        throw "Code-signing PFX not found: $PfxPath"
    }
    $securePassword = if ([string]::IsNullOrEmpty($PfxPassword)) {
        [securestring]::new()
    } else {
        ConvertTo-SecureString $PfxPassword -AsPlainText -Force
    }
    $certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $PfxPath,
        $securePassword,
        [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::Exportable)
}
elseif (-not [string]::IsNullOrWhiteSpace($Thumbprint)) {
    $normalized = $Thumbprint.Replace(" ", "")
    $certificate = Get-ChildItem "Cert:\CurrentUser\My\$normalized" -ErrorAction SilentlyContinue
    if (-not $certificate) {
        $certificate = Get-ChildItem "Cert:\LocalMachine\My\$normalized" -ErrorAction Stop
    }
}
else {
    $ThumbprintPath = Join-Path $TestDirectory "code-signing-thumbprint.txt"
    if (-not (Test-Path $ThumbprintPath)) {
        throw "No signing certificate is configured. Set WHISTER_CODESIGN_THUMBPRINT or WHISTER_CODESIGN_PFX, or run Initialize-WhisterLocalUpdateTest.ps1 for a local test certificate."
    }
    $thumbprint = (Get-Content $ThumbprintPath -Raw).Trim()
    $certificate = Get-ChildItem "Cert:\CurrentUser\My\$thumbprint" -ErrorAction Stop
}

$signature = Set-AuthenticodeSignature -FilePath $InstallerPath -Certificate $certificate -HashAlgorithm SHA256
if ($signature.Status -ne "Valid") {
    throw "Signing failed: $($signature.Status) $($signature.StatusMessage)"
}

Write-Host "Signed installer: $InstallerPath" -ForegroundColor Green
