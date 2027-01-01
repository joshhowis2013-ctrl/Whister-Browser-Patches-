# Whister browser patches

This repository contains the patches, branding assets, build configuration, and
PowerShell automation for the Whister Browser stable and beta channels.

## AI coding assistants

See [`AGENTS.md`](AGENTS.md) and [`docs/ai/`](docs/ai/README.md) for repository
layout, patch and Chromium-bump steps, validation, and fork/rebrand notes.

## Workflows

- **Validate repository** runs on pushes and pull requests. It checks required
  files, patch structure, JSON configuration, and PowerShell syntax.
- **Build Whister Browser** is started manually from the **Actions** tab. Select
  `stable` or `beta`; it fetches Chromium on a Windows runner, applies the
  patches, builds the installer, and uploads it as a workflow artifact.
  The pinned tag is cached between runs when Actions cache storage is available;
  the initial Chromium checkout and dependency sync still run separately.
- **Chromium version watcher** runs weekly and on demand. It compares the
  Chromium pins in `update_and_build.ps1` with current Chromium releases,
  checks the patch series, and opens a tracking issue. See
  `docs/CHROMIUM-WATCHER.md`.
- **uBlock Origin watcher** runs hourly, on demand, and when the published
  Whister lists change. It refreshes the vendored stable uBlock Origin tree,
  the bundled list copies, and the Worker include catalog. Version bumps go
  to one draft pull request. See `docs/UBLOCK-WATCHER.md`.

## Local build

Run the build script from PowerShell after fetching Chromium into
`C:\chromium\src`:

The current Chromium pins require Visual Studio 2026 with C++ and ATL/MFC,
and Windows 11 SDK 10.0.28000.0 (10.0.28000.2270 or later). The Actions build
checks these prerequisites and installs the SDK component if needed.

```powershell
.\update_and_build.ps1 -Channel stable
.\update_and_build.ps1 -Channel beta
.\update_and_build.ps1 -Channel beta -DryRun
.\update_and_build.ps1 -Channel beta -Resume
```

The script checks for `git`, `gclient`, `gn`, `autoninja`, and free disk space
before the long steps. It skips `gclient sync` and patch reapplication when the
Chromium checkout is already at the pinned commit with the same patch set.
A failed patch restores the checkout to its pre-patch state. A successful build
keeps `out\StableRelease` or `out\BetaRelease` so packaging and the next
incremental build still work. Use `-NoCleanup` to leave a failed patch in place,
and `-DeepClean` to remove `obj` and `gen` after a successful build.

The Actions build caches only the pinned Chromium tag, not the full checkout or
its dependencies. A fresh runner still fetches Chromium and runs `gclient sync`.
Sync uses verbose output, although individual operations can be quiet.

If the Chromium checkout still has changes from an older Whister build and no
state file, the script recognizes those patch and overlay files and resets only
them. Any other local change stops the build unless `-ForceReset` is passed.

## Experimental animated installer

The animated setup is a separate, experimental installer; it does not replace
the standard NSIS installer. After building Chromium, package it with:

```powershell
.\package_animated_installer.ps1 -BuildDir C:\chromium\src\out\BetaRelease
```

This writes `dist\WhisterAnimatedSetup-<version>.exe`. Its animated wizard
hands installation to the same tested NSIS backend, preserving the existing
per-user install, updater, desktop-shortcut choice, and uninstall behavior.

On first run, Whister opens a six-step setup flow: welcome, default-browser
settings, search-engine selection, import settings, filter-list download, and
finish. uBlock Origin is bundled as the browser's content blocker, with
cookie-notice lists, Whister's own lists, and a small set of low-breakage
annoyance lists enabled by default. The setup filter-list step uses uBlock
Origin's updater and can be skipped. The default-browser and import actions
open Chromium’s corresponding Settings pages; they do not report completion
until those pages perform their own work.

Whister filter lists published at
`https://ublock-filters.whisterbrowser.com/cookie-notices.txt` and
`https://ublock-filters.whisterbrowser.com/browser-nags.txt` live in
`ublock-filters/`. A copy is bundled with uBlock Origin so blocking still
works before the first download. If the custom domain is challenged or
unavailable, uBlock Origin can fall back to the same files on GitHub
`master`, then to the bundled copies.

The same host also mirrors uBlock Origin's own lists and the main third-party
defaults, such as EasyList and EasyPrivacy, from their upstream sources.
Those copies stay fresh through a one-hour cache and keep the original
license headers. `!#include` files are served from the same `/filters/`
directory so uBlock Origin can load them. The host root and the `/filters/`
and `/thirdparties/` folders show an HTML file tree generated from
`ublock-filters/lists.json`. Those pages revalidate on each visit, and
error responses are not cached. Bundled uBlock Origin still downloads stock
lists from the official upstream URLs. Validate the Worker folder with
`python scripts/validate_whister_filters.py`. CI does not contact the live
host.

## Releases

See `docs/RELEASING.md` for the GitHub App, signing secrets, and the local
`scripts/Publish-WhisterRelease.ps1` publish step.

## Beta auto-updates

The packaged installer includes a per-user updater that checks the Cloudflare
beta feed at logon. It refuses to install an update until all browser windows
close, and verifies both the signed manifest and the Authenticode
signature of the installer.

Before creating the first release, acquire an Authenticode certificate, then set
its SHA-1 thumbprint in `updater\WhisterUpdater\updater-config.json` and create
the update-manifest signing key outside the repository:

```powershell
.\updater\scripts\New-WhisterUpdateKey.ps1 `
  -ConfigPath .\updater\WhisterUpdater\updater-config.json `
  -PrivateKeyPath "$env:USERPROFILE\.whister\update-manifest-private.pem"
```

Sign the installer with the release certificate, generate a signed manifest,
and upload both to R2 using the instructions in `cloudflare-updates\README.md`.
Do not publish an unsigned installer or store the manifest private key in this
repository.

### Local-only updater test

To test the update flow before purchasing a certificate, create a self-signed
certificate trusted only by the current Windows user:

```powershell
.\updater\scripts\Initialize-WhisterLocalUpdateTest.ps1
```

Use the configuration path it prints with `package_installer.ps1`, then sign
the test package with `Sign-WhisterLocalUpdatePackage.ps1`. Never upload this
test certificate or use its configuration for public releases.
