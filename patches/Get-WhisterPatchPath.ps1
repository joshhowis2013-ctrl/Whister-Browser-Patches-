# Resolve a shared Whister patch to the copy that matches the Chromium target.
# patches/common holds the Chromium main versions. A directory named for a
# Chromium tag, such as patches/160.0.8171.0, overrides a patch of the same name.

function Get-WhisterPatchPath {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string]$PatchName,
        [Parameter(Mandatory = $true)][string]$ChromiumRef
    )

    $normalizedRef = $ChromiumRef -replace '^refs/tags/', ''
    $overridePath = Join-Path $RepoRoot (Join-Path 'patches' (Join-Path $normalizedRef $PatchName))
    if (Test-Path -LiteralPath $overridePath) {
        return $overridePath
    }

    $commonPath = Join-Path $RepoRoot (Join-Path 'patches' (Join-Path 'common' $PatchName))
    if (-not (Test-Path -LiteralPath $commonPath)) {
        throw "Required patch is missing: $commonPath"
    }
    return $commonPath
}
