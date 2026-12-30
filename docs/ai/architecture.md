# Architecture

This repository builds Whister Browser by changing a separate Chromium checkout.
It does not contain Chromium itself.

## Layers

1. **Patches** in `patches/` edit Chromium sources. Shared copies live in
   `patches/common/`. A directory named for a Chromium tag overrides a patch of
   the same filename. `patches/Get-WhisterPatchPath.ps1` implements that lookup.
2. **Overlay** files in `overlay/` are copied into the Chromium tree after
   patches apply. The Whister WebUI handlers are in
   `overlay/chrome/browser/ui/webui/whister/`. Extra product logos are under
   `overlay/components/resources/`.
3. **Branding** in `branding/common/` supplies theme images and the static
   new-tab, settings, and setup pages.
4. **GN arguments** in `config/stable_args.gn` and `config/beta_args.gn` set
   official-build, symbol, codec, API-key, reporting, and Safe Browsing flags
   for each channel.
5. **Build and package scripts** sync Chromium, apply the enabled patch series,
   stage overlay and branding, build `mini_installer`, then wrap the runtime
   files in the NSIS installer and the animated installer.
6. **Updater and feed** ship a per-user Windows updater that reads a signed
   manifest. The Worker in `cloudflare-updates/` serves that manifest and the
   versioned installers from an R2 bucket.
7. **Filter lists** live in `ublock-filters/`. That Worker serves Whister's
   static lists and mirrors allowlisted upstream lists on
   `ublock-filters.whisterbrowser.com`. The root and folder URLs show an HTML
   file tree. Bundled copies sit in
   `third_party/uBlockOrigin/assets/whister/`.

## Build flow

`update_and_build.ps1 -Channel stable|beta`:

1. Preflight checks `git`, `gclient`, `gn`, `autoninja`, the Chromium checkout,
   the channel `args.gn` source, and free disk space.
2. Sync checks out the pinned Chromium tag and runs `gclient sync`.
3. Patches applies the enabled series from `Get-WhisterEnabledPatchNames`,
   resolving each name through `Get-WhisterPatchPath`. Channel directories
   `patches/stable/` and `patches/beta/` are applied afterward when present.
4. Overlay copies branding assets, the new-tab bundle, and `overlay/`.
5. Configure writes `args.gn` and runs `prepare_ublock.ps1`.
6. Build runs `gn gen` and `autoninja -C <out> mini_installer`.

A matching recorded patch hash can skip sync and patch reapplication. A failed
patch rolls the Chromium files from that attempt back to the pre-patch
snapshot.

## Browser surfaces added by this overlay

Enabled patches and overlay code currently provide:

- product strings such as "Whister Browser" (`degoogle_stock_settings.patch`)
- settings and theme changes
- `chrome://whister-newtab`, `chrome://whister-settings`, and
  `chrome://whister-setup` (`whister_settings_page.patch` plus overlay WebUI)
- first-run `whister://setup` (`whister_settings_page.patch` and
  `whister_url_scheme.patch`), currently eight steps: welcome, default
  browser, search engine, import, filter lists, bangs, features, and finish
- bundled uBlock Origin as a component extension (`whister_ubo.patch` and
  `prepare_ublock.ps1`), with Whister list defaults in the vendored tree

Deferred patches in `patches/common/` are present in the tree and are not
applied. Do not assume a deferred patch is active in the built browser.

## Packaging and updates

`package_installer.ps1` publishes `updater/WhisterUpdater`, stages Chromium
runtime files, writes `updater-config.json`, and builds
`dist\WhisterSetup-<version>.exe` with NSIS.

`package_animated_installer.ps1` wraps that NSIS installer and writes
`dist\WhisterAnimatedSetup-<version>.exe`. `docs/RELEASING.md` treats the
animated installer as the GitHub release asset.

The updater reads `updater/WhisterUpdater/updater-config.json`. It requires
HTTPS, a configured manifest public key, and an Authenticode thumbprint. The
feed host is hardcoded in the updater, the manifest script, and the checked-in
config. Public updates stay disabled while the key or thumbprint is empty.

## CI

- `validate.yml` is the fast required check for repository shape, patch
  headers, JSON, the Whister filter validator, PowerShell parse, watcher
  self-test, Pester, and PSScriptAnalyzer.
- Workers Builds auto-deploys `ublock-filters` from `master` when that folder
  changes. There is no GitHub Actions deploy workflow for that Worker.
- `check-patches.yml` sparse-clones Chromium and applies the enabled series to
  `main` and the two pinned tags.
- `build.yml` is a manual Windows build.
- `build-release.yml` signs and publishes when configured.
- `chromium-watcher.yml` compares the pins with Chromium Dash and can open a
  tracking issue or a draft pin-bump pull request.
- `ublock-watcher.yml` checks hourly for a newer stable uBlock Origin
  release, stale bundled Whister lists, and new uAssets `!#include` files.
  Version bumps go to one draft pull request. A list-only mismatch is copied
  onto the same-repository pull request or onto `master`. The workflow does
  not publish a release.

See `AGENTS.md` for the enabled patch list and the files that must stay in
sync.
