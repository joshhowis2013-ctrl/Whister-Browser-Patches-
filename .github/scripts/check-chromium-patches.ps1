# Dry-run Whister patches against a Chromium checkout.
# Used by .github/workflows/check-patches.yml.

$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$PatchDir = Join-Path $RepoRoot 'patches\common'
$ChromiumDir = Join-Path $RepoRoot 'chromium-src'
$Ref = if ([string]::IsNullOrWhiteSpace($env:CHROMIUM_REF)) { 'main' } else { $env:CHROMIUM_REF }
. (Join-Path $RepoRoot 'patches\Get-WhisterPatchPath.ps1')

# Keep Chromium and patch files as stored. Windows CRLF conversion makes
# git apply search for CR characters that Chromium sources do not contain.
git config --global core.autocrlf false
git config --global core.longpaths true

$Deferred = @(
    'disable_telemetry.patch',
    'register_whister_factory.patch',
    'register_whister_resources.patch',
    'register_whister_scheme.patch',
    'whister_blocker_ui.patch',
    'whister_domain_blocker.patch',
    'whister_url_constants.patch'
)

function Get-NormalizedPatchText {
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = [System.IO.File]::ReadAllText($Path)
    return ($text -replace "`r`n", "`n" -replace "`r", "`n")
}

function Get-PatchFileOps {
    param([Parameter(Mandatory = $true)][string]$Text)
    $ops = @()
    $chunks = [regex]::Split($Text, '(?m)^(?=diff --git )')
    foreach ($chunk in $chunks) {
        if ($chunk -notmatch '(?m)^diff --git a/(.+?) b/(.+)$') {
            continue
        }
        $target = $Matches[2].Trim() -replace '\\', '/'
        $createsFile = $chunk -match '(?m)^--- /dev/null$'
        $ops += [pscustomobject]@{
            Path        = $target
            CreatesFile = [bool]$createsFile
        }
    }
    return $ops
}

function Write-GitHubEnv {
    param([string]$Name, [string]$Value)
    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_ENV)) {
        Add-Content -Path $env:GITHUB_ENV -Value "$Name=$Value" -Encoding utf8
    }
}

function Write-StepSummary {
    param([string]$Text)
    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
        Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value $Text -Encoding utf8
    }
}

if (Test-Path $ChromiumDir) {
    Remove-Item -LiteralPath $ChromiumDir -Recurse -Force
}

Write-Host "Cloning Chromium $Ref from https://chromium.googlesource.com/chromium/src.git"
git clone --depth=1 --filter=blob:none --sparse --branch $Ref `
    https://chromium.googlesource.com/chromium/src.git $ChromiumDir
if ($LASTEXITCODE -ne 0) {
    throw "git clone failed for Chromium ref '$Ref'"
}

Set-Location $ChromiumDir

$Sha = (git rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($Sha)) {
    throw 'git rev-parse HEAD failed after Chromium clone'
}
Write-GitHubEnv -Name 'CHROMIUM_SHA' -Value $Sha
Write-Host "Checked out Chromium $Ref at $Sha"

# Same order as update_and_build.ps1. Later patches see files already changed
# by earlier ones, so a duplicate hunk fails here instead of only in the build.
$EnabledPatchNames = @(
    'custom_omnibox_placeholder.patch',
    'degoogle_missing_api_keys_infobar.patch',
    'degoogle_settings_interface.patch',
    'theme_native_top_bar.patch',
    'inject_whister_theme.patch',
    'theme_stock_settings.patch',
    'degoogle_stock_settings.patch',
    'whister_customize_chrome.patch',
    'whister_settings_page.patch',
    'whister_new_tab.patch',
    'whister_url_scheme.patch',
    'whister_ubo.patch'
)
$EnabledPatches = @(foreach ($patchName in $EnabledPatchNames) {
    if ($Deferred -contains $patchName) { continue }
    $resolved = Get-WhisterPatchPath -RepoRoot $RepoRoot -PatchName $patchName -ChromiumRef $Ref
    if (-not (Test-Path -LiteralPath $resolved)) {
        throw "Required patch is missing: $resolved"
    }
    Get-Item -LiteralPath $resolved
})

$SparsePaths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$RequiredFiles = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

foreach ($patch in $EnabledPatches) {
    $text = Get-NormalizedPatchText -Path $patch.FullName
    foreach ($op in Get-PatchFileOps -Text $text) {
        if ($op.CreatesFile) {
            $parent = Split-Path -Path $op.Path -Parent
            if ([string]::IsNullOrWhiteSpace($parent)) {
                [void]$SparsePaths.Add('/')
            } else {
                [void]$SparsePaths.Add('/' + (($parent -replace '\\', '/').TrimEnd('/') + '/'))
            }
        } else {
            [void]$RequiredFiles.Add($op.Path)
            [void]$SparsePaths.Add('/' + $op.Path)
        }
    }
}

if ($SparsePaths.Count -eq 0) {
    throw 'No Chromium target files were found in patches/common'
}

Write-Host 'Sparse-checkout paths:'
$SparsePaths | Sort-Object | ForEach-Object { Write-Host "  $_" }
git sparse-checkout set --no-cone @($SparsePaths)
if ($LASTEXITCODE -ne 0) {
    throw 'git sparse-checkout failed'
}

$Missing = @()
foreach ($file in ($RequiredFiles | Sort-Object)) {
    if (-not (Test-Path -LiteralPath (Join-Path $ChromiumDir $file))) {
        $Missing += $file
    }
}
if ($Missing.Count -gt 0) {
    throw "Chromium sparse checkout is missing patched files: $($Missing -join ', ')"
}

$TempPatchDir = Join-Path ([System.IO.Path]::GetTempPath()) 'whister-patches-lf'
if (Test-Path $TempPatchDir) {
    Remove-Item -LiteralPath $TempPatchDir -Recurse -Force
}
New-Item -ItemType Directory -Path $TempPatchDir | Out-Null
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$Failed = @()
# The regular patch-check workflow stops at the first failure. The Chromium
# watcher sets WHISTER_PATCH_CHECK_CONTINUE=1 so the report can list every
# enabled patch that fails. A failure still makes this script exit nonzero.
$ContinueAfterFailure = $env:WHISTER_PATCH_CHECK_CONTINUE -eq '1'
$Short = $Sha.Substring(0, [Math]::Min(10, $Sha.Length))
$Summary = @(
    "## Patch check vs Chromium ``$Ref`` @ ``$Short``",
    '',
    '| Patch | Result |',
    '|---|---|'
)

foreach ($patch in $EnabledPatches) {
    $resolvedPath = $patch.FullName
    $resolvedRelative = $resolvedPath.Substring($RepoRoot.Length).TrimStart('\', '/') -replace '\\', '/'
    Write-Host "Applying $($patch.Name) from $resolvedRelative..."
    $normalizedPath = Join-Path $TempPatchDir $patch.Name
    $normalizedText = Get-NormalizedPatchText -Path $resolvedPath
    [System.IO.File]::WriteAllText($normalizedPath, $normalizedText, $Utf8NoBom)

    # Match update_and_build.ps1: these patches use zero-context hunks and
    # inaccurate line counts, and some were saved with CRLF endings.
    # Apply for real so the next patch sees this patch's changes.
    $out = git apply --verbose --ignore-whitespace --unidiff-zero --recount --ignore-space-change $normalizedPath 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        $first = ($out -split "`n" | Where-Object { $_ -match '^error:' } | Select-Object -First 1)
        if ($first) { $first = $first.Trim() } else { $first = 'git apply failed' }
        Write-Host "::error file=$resolvedRelative,title=Patch series no longer applies::$first"
        Write-Host "::group::$($patch.Name) - full git output"
        Write-Host $out
        Write-Host "::endgroup::"
        $Failed += $patch.Name
        $Summary += "| $($patch.Name) | ❌ $($first -replace '\|','\|') |"
        if (-not $ContinueAfterFailure) {
            break
        }
    } else {
        $Summary += "| $($patch.Name) | ✅ applied in series |"
    }
}

foreach ($deferredName in $Deferred) {
    Write-Host "Skipping deferred patch: $deferredName"
    $Summary += "| $deferredName | skipped (deferred) |"
}

Write-StepSummary -Text ($Summary -join "`n")
if ($Failed.Count -gt 0) {
    throw "Patch check failed for: $($Failed -join ', ')"
}

Write-Host 'All enabled patches apply.'
