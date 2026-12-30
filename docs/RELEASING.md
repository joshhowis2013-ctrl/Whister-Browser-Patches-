# Releasing Whister

A release publishes `WhisterAnimatedSetup-<version>.exe`, the animated installer
that carries the NSIS backend and the updater. The bare `mini_installer.exe`
and the unsigned NSIS `WhisterSetup-<version>.exe` are not the release asset.

## What you must set up by hand

### 1. GitHub App `whister-releases`

This repository cannot create the App. Create it once:

1. Open https://github.com/settings/apps/new
2. GitHub App name: `whister-releases`
3. Homepage URL: `https://github.com/joshhowis2013-ctrl/Whister-Browser-Patches-`
4. Uncheck **Webhook** / Active. This App does not receive webhooks.
5. Repository permissions:
   - Contents: Read and write
   - Metadata: Read-only (required)
6. Where can this GitHub App be installed: **Only on this account**
7. Create the App, then generate a private key and download the `.pem` file.
8. Install the App on **only**:
   - `joshhowis2013-ctrl/Whister-Browser-Patches-`
   - `joshhowis2013-ctrl/Whister-BETA-`
9. In `Whister-Browser-Patches-` → Settings → Secrets and variables → Actions, add:
   - `WHISTER_RELEASES_APP_ID`: the App ID
   - `WHISTER_RELEASES_PRIVATE_KEY`: the full PEM, including the BEGIN and END lines

The App must be installed on both repositories with Contents read and write.
Publishing the GitHub release to `Whister-BETA-` requires those App secrets.
`GITHUB_TOKEN` can create a release only on `Whister-Browser-Patches-`, and only
if `RELEASE_REPO` is set to that repository. If the App secrets are absent, the
cross-repo website dispatch is skipped with a warning.

### 2. Signing certificate and manifest key

Public updates stay fail-closed:

- Configure an Authenticode certificate as `WHISTER_CODESIGN_PFX` plus
  `WHISTER_CODESIGN_PFX_PASSWORD`, or install the certificate and set
  `WHISTER_CODESIGN_THUMBPRINT`.
- Keep the update-manifest private key outside the repository and set
  `WHISTER_MANIFEST_PRIVATE_KEY` in the `release` environment, or
  `WHISTER_MANIFEST_PRIVATE_KEY_PATH` for a local publish.
- Put the certificate thumbprint in `updater/WhisterUpdater/updater-config.json`
  before shipping a build that should accept updates.

If signing is not configured, the pipeline may create a **draft** or
**prerelease** GitHub release. It will not write the update manifest, upload
the update feed, or mark the release as latest.

The updater signature check itself is unchanged.

### 3. Release environment

The GitHub release job uses the `release` environment. Restrict that
environment to `master` and require a reviewer.

## Publish from GitHub Actions

1. Run **Build Whister Browser** for `stable` or `beta`.
2. After it succeeds, **Build, Sign & Publish Whister** starts and creates a
   draft release from the packaged installer artifact.
3. Or run **Build, Sign & Publish Whister** directly with:
   - `version` such as `160.0.8171.2`
   - `channel`: `beta` or `stable`
   - `prerelease`
   - `draft`

A direct run rebuilds Chromium on the self-hosted runner, packages
`WhisterAnimatedSetup-<version>.exe`, hashes it, signs it when secrets exist,
and creates the GitHub release on `joshhowis2013-ctrl/Whister-BETA-` by default.
Override that with the `release_repo` input or the `RELEASE_REPO` Actions
variable. Existing public releases, including `4.0` with
`WhisterAnimatedSetup-160.0.8171.2.exe` and `beta-3`, live on `Whister-BETA-`.

## Publish from a local build

```powershell
.\update_and_build.ps1 -Channel beta
.\scripts\Publish-WhisterRelease.ps1 -Version 160.0.8171.2 -Channel beta -Draft
```

Or build and publish in one step:

```powershell
.\update_and_build.ps1 -Channel beta -Release -ReleaseVersion 160.0.8171.2 -Draft
```

The local script needs `gh` authenticated with permission to create releases on
the target repository. It defaults to `joshhowis2013-ctrl/Whister-BETA-`, the
same default as the workflow. Override it with `-ReleaseRepo` or `RELEASE_REPO`.
It tags the release `v<version>` and writes notes from commits since the
previous tag in this repository.

```powershell
.\scripts\Publish-WhisterRelease.ps1 -Version 160.0.8171.2 -Channel beta -Draft -ReleaseRepo joshhowis2013-ctrl/Whister-BETA-
```

## Website update

`Whister-BETA-` listens for its own `release: published` event and updates
`releases/latest.json`. When the release is created on `Whister-BETA-`, this
repository does not send `repository_dispatch`, so the website is not updated
twice.

When a non-draft release is published on any other repository, including
`Whister-Browser-Patches-`, `.github/workflows/notify-website-release.yml`
sends `repository_dispatch` to `joshhowis2013-ctrl/Whister-BETA-`:

- `event_type`: `whister-release-published`
- installer asset: `WhisterAnimatedSetup-*.exe`
- SHA-256 is computed from the downloaded asset when the release does not
  already provide it
- payload fields: `version`, `tag`, `name`, `channel`, `prerelease`,
  `windows_installer_url`, `windows_installer_sha256`, `windows_installer_size`,
  `macos_installer_url`, `release_url`, `published_at`

Draft releases do not notify the website. Publish the draft after signing if
the automatic build created a draft.
