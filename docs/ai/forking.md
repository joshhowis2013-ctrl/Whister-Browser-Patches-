# Forking and rebranding

A fork that ships its own browser must replace Whister names, branding, update
and release endpoints, signing material, and GitHub automation defaults. Leaving
the upstream values in place would make the fork install, update, or publish as
Whister.

This repository has no top-level `LICENSE` file. The vendored uBlock Origin
tree includes `third_party/uBlockOrigin/LICENSE.txt` (GNU GPL version 3) and
additional license files for libraries inside that tree. Keep
`LICENSE.txt` with any staged uBlock Origin bundle, because
`prepare_ublock.ps1` and `package_installer.ps1` require it. Do not treat this
guide as a license grant for the rest of the repository.

Do not copy upstream secrets, certificates, or private keys. Create new ones
for the fork. Do not reuse Whister-hosted services, including the filter-list
host.

## Names and install identity

Search the tree for `Whister`, `whister`, and `WHISTER` and replace product
identity in at least:

- `patches/common/degoogle_stock_settings.patch` and the version override
  copies, which set `IDS_PRODUCT_NAME` and related strings
- other enabled patches that mention Whister in Chromium sources
- `overlay/chrome/browser/ui/webui/whister/`
- `branding/common/` images, new-tab and setup pages, `whister-logo.png`,
  `whister-setup-logo.png`, setup fonts, and browser logos
- `installer/whister.nsi`, `installer/whister.ico`, and
  `installer/animated/`
- `updater/WhisterUpdater/`
- packaging output names in `package_installer.ps1` and
  `package_animated_installer.ps1` (`WhisterSetup-*.exe`,
  `WhisterAnimatedSetup-*.exe`)
- workflow artifact and release asset names under `.github/workflows/`

The NSIS installer currently writes per-user files under
`%LOCALAPPDATA%\Programs\Whister` and `%LOCALAPPDATA%\Whister\Updater`, and
stores the install directory in `HKCU\Software\Whister`. A side-by-side fork
needs its own paths and registry key.

`prepare_ublock.ps1` stages the extension under `resources\whister_ubo`. The
uBlock Origin patch adds Chromium build steps with the same bundle name. Rename
those together if the fork changes that path.

## Schemes and WebUI hosts

Enabled patches and overlay code use:

- scheme `whister` (`whister_url_scheme.patch`, first-run `whister://setup`)
- `chrome://whister-newtab`, `chrome://whister-settings`,
  `chrome://whister-setup`
- staged resource directory `chrome/browser/resources/whister_new_tab/`

A rebrand must keep the scheme, WebUI hosts, GRD entries, overlay configs, and
staged paths consistent.

## Filter lists and the hosted Worker

These checked-in values point at Whister filter hosting:

- `ublock-filters/wrangler.jsonc` Worker name and custom domain
- `ublock-filters/index.js` and `ublock-filters/README.md` published URLs
- `ublock-filters/public/cookie-notices.txt` and `browser-nags.txt` Homepage
  headers
- `third_party/uBlockOrigin/src/js/assets.js` `WHISTER_ASSET_SOURCES`
- `third_party/uBlockOrigin/assets/assets.json` Whister list `contentURL`
  entries, including the GitHub `master` fallback
- `scripts/validate_whister_filters.py` expected host, Worker name, and
  fallback URL

A fork must publish its own lists, or keep serving the bundled copies only.
Leaving the Whister host in place would make the fork download lists from
Whister. After changing those URLs, update the validator expectations and run
`python3 scripts/validate_whister_filters.py`.

Workers Builds currently auto-deploys the upstream `ublock-filters` Worker
from this repository's `master` branch. A fork needs its own Worker, domain,
and deploy trigger. Do not reuse the upstream custom domain.

Keep the Whister uBlock customizations listed in `AGENTS.md` if the fork still
ships those lists. Re-vendoring upstream uBlock Origin without restoring
the manifest key, `storage.js`, `assets.js`, `assets.json`,
`assets.dev.json`, and `assets/whister/` drops the defaults and bundled
copies. A fork that keeps `.github/workflows/ublock-watcher.yml` must also
keep `scripts/sync_whister_ublock.py` and replace the Whister host URLs.

## Update feed and hosted pages

These checked-in values point at Whister update hosting:

- `updater/WhisterUpdater/updater-config.json` `feedUrl`
- host checks in `updater/WhisterUpdater/Program.cs`
- default `BaseUrl` and host check in
  `updater/scripts/New-WhisterUpdateManifest.ps1`
- `cloudflare-updates/wrangler.toml` Worker name and R2 bucket name
- `cloudflare-updates/README.md` custom domain and upload paths
- `cloudflare-updates/src/index.js` installer filename pattern
  `WhisterSetup-<version>.exe`
- links in `branding/common/new_tab_page/settings.html` and `settings.js`

A fork must run its own HTTPS feed, or disable updates by leaving the manifest
public key and signer thumbprint empty. The updater refuses to install unless
the feed host matches the host hardcoded in `Program.cs`.

`updater-config.json` currently ships with empty
`manifestPublicKeySpkiBase64` and `trustedSignerThumbprint`. Generate a new
manifest key with `updater/scripts/New-WhisterUpdateKey.ps1` and keep the
private key outside the repository. Put the fork's Authenticode thumbprint in
the config before shipping updates.

## GitHub releases, App, and secrets

Upstream defaults currently send releases to a separate GitHub repository and
use a GitHub App. The setup steps are in `docs/RELEASING.md`. A fork must
replace those defaults rather than publishing to the upstream release
repository.

Change at least:

- the default `ReleaseRepo` in `scripts/Publish-WhisterRelease.ps1`
- `release_repo` default and related repository checks in
  `.github/workflows/build-release.yml`
- repository and owner checks in
  `.github/workflows/notify-website-release.yml`
- the homepage and install targets used when creating the fork's own GitHub
  App
- the watcher User-Agent URL in `.github/scripts/chromium_watcher.py`

Secret and variable **names** used by the workflows include:

- `WHISTER_RELEASES_APP_ID`
- `WHISTER_RELEASES_PRIVATE_KEY`
- `WHISTER_CODESIGN_PFX`, `WHISTER_CODESIGN_PFX_BASE64`,
  `WHISTER_CODESIGN_PFX_PASSWORD`, `WHISTER_CODESIGN_THUMBPRINT`
- `WHISTER_MANIFEST_PRIVATE_KEY`, `WHISTER_MANIFEST_PRIVATE_KEY_PATH`
- `RELEASE_REPO`

Create the fork's own App, install it only on the fork's repositories, and
store new secret values. If the App secrets are absent, cross-repository
release publishing and the website dispatch are skipped as described in
`docs/RELEASING.md`.

The release job uses the `release` GitHub environment. Recreate that
environment on the fork if you use `build-release.yml`.

## Website dispatch

`notify-website-release.yml` sends `repository_dispatch` event
`whister-release-published` to the upstream release repository when a
non-draft release is published somewhere else. A fork that does not operate
that website should remove or retarget the workflow. Draft releases do not
notify the website.

## What a fork can keep

The fork can keep the Chromium pins, patch layout, GN privacy flags, and
Windows build flow. It still needs its own Chromium checkout, depot_tools, and
Windows packaging tools. Re-vendor uBlock Origin only as a complete tree, and
keep the extension ID check in `prepare_ublock.ps1` aligned with
`whister_ubo.patch`.

## Suggested order

1. Fork the repository and disable or retarget workflows that publish or
   notify upstream services.
2. Replace product names, install paths, icons, and new-tab branding.
3. Replace update hosts, filter-list hosts, Worker names, and installer
   filename patterns.
4. Create new signing keys and GitHub App secrets.
5. Run validate checks, including `scripts/validate_whister_filters.py`, then
   a local or manual Actions build.
6. Point any public download page at the fork's own release artifacts.
