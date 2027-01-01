# AGENTS.md

Instructions for AI coding assistants working in this repository.

This file is the source of truth for agents. `.github/copilot-instructions.md`
points here. Human-oriented setup still lives in `README.md`,
`docs/RELEASING.md`, `docs/CHROMIUM-WATCHER.md`, `docs/UBLOCK-WATCHER.md`,
`cloudflare-updates/README.md`, and `ublock-filters/README.md`. Supporting
agent guides are under `docs/ai/`.

Read this file before editing patches, the build script, branding, the updater,
filter lists, the vendored uBlock Origin tree, or workflows.

## What this repository is

This repository is a Chromium overlay. It is not the Chromium source tree.

Chromium is checked out separately at `C:\chromium\src`. This repository
supplies patches, overlay C++/GN files, branding assets, GN arguments,
PowerShell build and packaging scripts, a Windows updater, and GitHub Actions
workflows.

Channels are exactly `stable` and `beta`. On current `master`:

- stable pins Chromium `158.0.8127.37` and builds `out\StableRelease`
- beta pins Chromium `160.0.8171.0` and builds `out\BetaRelease`

Those pins live in `update_and_build.ps1` as `$TargetChromiumVersion`. The
Chromium version watcher reads those two pins. It does not use patch override
directory names as the version source of truth.

## Layout

| Path | Role |
|---|---|
| `patches/common/` | Shared Chromium source patches. Some are enabled; some are deferred. |
| `patches/<chromium-version>/` | Same-named overrides of a `patches/common/` patch for one Chromium tag. |
| `patches/Get-WhisterPatchPath.ps1` | Resolves a patch name to the version override if it exists, otherwise `patches/common/`. |
| `overlay/` | Files copied into the Chromium tree. WebUI C++ lives in `overlay/chrome/browser/ui/webui/whister/`. Product logos live under `overlay/components/resources/`. |
| `branding/common/Assets/` | Theme images copied over `chrome/app/theme/chromium/` and selected `product_logo_32` files. |
| `branding/common/new_tab_page/` | Static new-tab, settings, and first-run setup pages staged into `chrome/browser/resources/whister_new_tab/`. |
| `config/stable_args.gn`, `config/beta_args.gn` | Channel GN arguments copied to `args.gn`. |
| `third_party/uBlockOrigin/` | Vendored uBlock Origin tree with Whister customizations. Built by `prepare_ublock.ps1`. |
| `ublock-filters/` | Cloudflare Worker for `ublock-filters.whisterbrowser.com`. Static Whister lists live in `public/`. |
| `scripts/validate_whister_filters.py` | Checks the Worker folder, mirrored catalog, bundled lists, and Whister uBlock defaults. |
| `scripts/sync_whister_ublock.py` | Re-vendors stable uBlock Origin, restores Whister customizations, and copies the published lists. |
| `update_and_build.ps1` | Fetch/sync Chromium, apply patches, stage overlay and branding, `gn gen`, build `mini_installer`. |
| `package_installer.ps1` | NSIS installer `dist\WhisterSetup-<version>.exe`. |
| `package_animated_installer.ps1` | Animated wrapper `dist\WhisterAnimatedSetup-<version>.exe`. |
| `scripts/Publish-WhisterRelease.ps1` | Local GitHub release publisher. |
| `updater/` | Per-user Windows updater and signing/manifest scripts. |
| `cloudflare-updates/` | Cloudflare Worker that serves the beta update manifest and installers from R2. |
| `installer/` | NSIS script, icon, and the animated WPF installer. |
| `tests/UpdateAndBuild.Tests.ps1` | Pester tests for build-script helpers. |
| `.github/workflows/validate.yml` | Fast checks on pushes and pull requests to `master`. |
| `.github/workflows/check-patches.yml` | Applies the enabled patch series to Chromium `main` and the two pinned tags. |
| `.github/workflows/build.yml` | Manual Windows Chromium build. |
| `.github/workflows/build-release.yml` | Sign and publish after a successful build, or on manual dispatch. |
| `.github/workflows/chromium-watcher.yml` | Weekly Chromium pin watcher. Scheduled bump pull requests stay off unless `WHISTER_AUTO_UPDATE` is `true`. |
| `.github/workflows/ublock-watcher.yml` | Hourly uBlock Origin and Whister-list watcher. Opens or updates one draft pull request. |

Keep Chromium source changes in patch files or in `overlay/`. Do not copy
Chromium sources into this repository as a second tree.

## Patch series

`Get-WhisterPatchPath` looks up `patches/<tag>/<name>.patch` first. If that file
is missing, it uses `patches/common/<name>.patch`. A missing common patch is an
error.

On current `master`, version overrides exist for:

- `patches/158.0.8127.37/`: `degoogle_missing_api_keys_infobar.patch`,
  `degoogle_settings_interface.patch`, `degoogle_stock_settings.patch`,
  `theme_stock_settings.patch`, `whister_ubo.patch`
- `patches/160.0.8171.0/`: `degoogle_missing_api_keys_infobar.patch`,
  `degoogle_stock_settings.patch`
- `patches/160.0.8195.45/`: `degoogle_missing_api_keys_infobar.patch`,
  `degoogle_stock_settings.patch`
- `patches/161.0.8219.4/`: `degoogle_missing_api_keys_infobar.patch`,
  `degoogle_stock_settings.patch`

Enabled patches, in the order `update_and_build.ps1` and
`.github/scripts/check-chromium-patches.ps1` apply them:

1. `custom_omnibox_placeholder.patch`
2. `degoogle_missing_api_keys_infobar.patch`
3. `degoogle_settings_interface.patch`
4. `theme_native_top_bar.patch`
5. `inject_whister_theme.patch`
6. `theme_stock_settings.patch`
7. `degoogle_stock_settings.patch`
8. `whister_customize_chrome.patch`
9. `whister_settings_page.patch`
10. `whister_new_tab.patch` (skipped when `-UseStockNewTab` is passed)
11. `whister_url_scheme.patch`
12. `whister_ubo.patch`

Deferred patches live in `patches/common/` and are not applied by the build or
the patch-check script:

- `disable_telemetry.patch`
- `register_whister_factory.patch`
- `register_whister_resources.patch`
- `register_whister_scheme.patch`
- `whister_blocker_ui.patch`
- `whister_domain_blocker.patch`
- `whister_url_constants.patch`

The build script also applies `patches/stable/*.patch` or `patches/beta/*.patch`
after the common series if those directories exist. They are absent on current
`master`.

Later patches see files already changed by earlier ones. The patch check
applies the series in the same order for that reason.

Patch files must be unified Git diffs whose paths are relative to the Chromium
source root (`a/chrome/...`, `b/chrome/...`). `validate.yml` requires each
`.patch` file under `patches/` to contain `diff --git a/`, `--- `, and `+++ `.

Apply uses:

```text
git apply --ignore-whitespace --unidiff-zero --recount --ignore-space-change
```

Keep `core.autocrlf` false when checking patches. Chromium sources are LF.
Windows CRLF conversion makes `git apply` search for CR characters that are not
in those files.

If you change the enabled list, update all of:

- `Get-WhisterEnabledPatchNames` in `update_and_build.ps1`
- `$EnabledPatchNames` and `$Deferred` in `.github/scripts/check-chromium-patches.ps1`
- `tests/UpdateAndBuild.Tests.ps1` if the test asserts names or order

Details: `docs/ai/patches.md`.

## Overlay, branding, and resources

The build copies:

- `branding/common/Assets/*` into Chromium theme directories
- these setup and new-tab files into `chrome/browser/resources/whister_new_tab/`:
  `settings.html`, `settings.css`, `settings.js`, `setup.html`, `index.html`,
  `style.css`, `app.js`, `whister-logo.png`, `whister-setup-logo.png`,
  `browser-logos/*.svg`, and the setup fonts plus their OFL license files
- everything under `overlay/` into the Chromium source root

`whister_settings_page.patch` registers the GRD entries and the WebUI configs
for `chrome://whister-settings`, `chrome://whister-setup`, and
`chrome://whister-newtab`. A new dashboard or setup file is unused until that
registration, the overlay WebUI code, and the staged filename list all match.

`whister_new_tab.patch` rewrites `chrome://welcome` to `whister-setup` and
`chrome://newtab` to `whister-newtab`.

`whister_url_scheme.patch` adds the `whister` scheme. First-run setup opens
`whister://setup`.

On current `master`, `setup.html` has eight steps: welcome, default browser,
search engine, import, filter lists, bangs, features, and finish. The filter
step downloads lists only when the user chooses **Download**, and setup can
continue if that download fails. The bangs step updates the directory only
when the user chooses **Update bangs**. `setup.html` says nothing is fetched
unless the user chooses that. Overlay code for import and bangs lives in
`whister_browser_import.*` and `whister_bangs.*`.

The new-tab page is static HTML/CSS/JS. Search uses DuckDuckGo, Brave, or
Google. Weather requests are not made; `app.js` shows that weather is
unavailable in this build. Keep element IDs and filenames aligned with
`index.html` and the GRD entries.

## uBlock Origin

`prepare_ublock.ps1` builds the vendored tree with Git Bash
(`C:\Program Files\Git\bin\bash.exe` and `tools/make-chromium.sh`), clones
uAssets if needed, and stages the extension at
`<build-dir>\resources\whister_ubo`.

The staged extension ID must be `hoganoibjngfmjnnniladdmgmkkigmaj`. That ID is
also hardcoded in `whister_ubo.patch`. The script fails if the ID changes.

`prepare_ublock.ps1` requires `LICENSE.txt` in the staged bundle, and it also
requires the bundled lists `assets\whister\cookie-notices.txt` and
`assets\whister\browser-nags.txt`. `package_installer.ps1` requires
`manifest.json` and `LICENSE.txt` in `resources\whister_ubo`.

`.github/dependabot.yml` does not update `third_party/uBlockOrigin`. The
hourly workflow `.github/workflows/ublock-watcher.yml` re-vendors the latest
stable tag with `scripts/sync_whister_ublock.py`. It ignores pre-releases and
`master`. The recorded base lives in `third_party/uBlockOrigin.vendor`.
This tree also contains Whister customizations that a re-vendor must keep:

- `platform/chromium/manifest.json`: the Whister public key that yields
  component extension ID `hoganoibjngfmjnnniladdmgmkkigmaj`. The source
  manifest version can stay at the upstream placeholder; the Chromium build
  writes `dist/version` into the staged manifest.
- `src/js/storage.js`: `WHISTER_COOKIE_NOTICE_LISTS`, `WHISTER_DEFAULT_LISTS`,
  `WHISTER_ANNOYANCE_LISTS`, and the flags `whisterDefaultFilterListsApplied`
  and `whisterAnnoyanceFilterListsApplied`. Defaults apply once per generation.
  A later user choice to turn a list off is left alone. Customized selections
  stay unchanged. The same file also provides `whisterStartFilterListUpdate`
  and `whisterGetFilterListUpdateStatus` for first-run setup.
- `src/js/assets.js`: `WHISTER_ASSET_SOURCES` re-registers the Whister lists
  after an upstream `assets.json` refresh, rebuilds the default list set, and
  falls back to the bundled copies if the host is missing.
- `assets/assets.json`: `whister-cookie-notices` and `whister-browser-nags`,
  each with host URL, GitHub `master` fallback, then the bundled copy.
- `assets/assets.json` and `assets/assets.dev.json`: `curben-phishing` stays
  enabled by default.
- `assets/whister/cookie-notices.txt` and `assets/whister/browser-nags.txt`,
  which must stay identical to `ublock-filters/public/`.

The sync script extracts those diffs from the current tree, applies them to
the new stable tag, and restores the previous tree if a patch fails or a
marker disappears. A same-repository pull request or a `master` push that
changes the published Whister lists refreshes the bundled copies. The same
workflow also refreshes `ublock-filters/lists.json` `includeFiles` from the
live uAssets parent lists. Version bumps stay on one draft pull request.

Default-on lists currently include the cookie-notice lists, the two Whister
lists, and the low-breakage annoyance lists `ublock-annoyances`,
`easylist-annoyances`, `easylist-newsletters`, `easylist-notifications`,
`fanboy-ai-suggestions`, and `adguard-spyware-url`. Do not enable the
high-breakage lists named in `scripts/validate_whister_filters.py`.

Keep the Chromium manifest valid JSON. `validate.yml` parses
`third_party/uBlockOrigin/platform/chromium/manifest.json` and
`third_party/uBlockOrigin/assets/assets.json`.

## Filter lists and the Worker

`ublock-filters/` is the Worker for `ublock-filters.whisterbrowser.com`.

- `index.js` serves the static Whister lists and mirrors allowlisted uBlock
  Origin and third-party lists from `lists.json`. It is not an open proxy.
  `/`, `/filters`, and `/thirdparties` return HTML file-tree pages generated
  from `lists.json`.
- `lists.json` names the upstream directories, extra file mappings, published
  lists, `!#include` files, and a one-hour cache TTL.
- `public/cookie-notices.txt` and `public/browser-nags.txt` are the published
  Whister lists. `public/_headers` and `public/.assetsignore` are part of the
  Worker layout checked by the validator.
- Bundled uBlock Origin still downloads stock lists from the official upstream
  and CDN URLs. Do not reroute those stock sources to this host.

Workers Builds auto-deploys this Worker from `master` when files under
`ublock-filters/` change. The production trigger uses root directory
`ublock-filters`, no build command, and `npx wrangler deploy`. This repository
has no GitHub Actions deploy workflow for that Worker. `ublock-filters/README.md`
says to deploy only after the folder is on `master`.

Validate with:

```bash
python3 scripts/validate_whister_filters.py
```

That script checks Worker layout, the mirror catalog, default list keys,
content URL order, matching bundled copies, required list headers, and the
cosmetic-rule limits. CI does not contact the live host.

## Build

Local Windows prerequisites: Chromium at `C:\chromium\src`, `depot_tools` on
`PATH` (`gclient`, `gn`, `autoninja`), Git, and PowerShell.

```powershell
.\update_and_build.ps1 -Channel stable
.\update_and_build.ps1 -Channel beta
.\update_and_build.ps1 -Channel beta -DryRun
.\update_and_build.ps1 -Channel beta -Resume
```

Outputs:

- Stable: `C:\chromium\src\out\StableRelease\mini_installer.exe`
- Beta: `C:\chromium\src\out\BetaRelease\mini_installer.exe`

The script stages are Preflight, Sync, Patches, Overlay, Configure, Build, and
optional Release. A failed patch restores the pre-patch snapshot. Unrelated
local Chromium changes stop the build unless `-ForceReset` is passed. Do not
run the script against a Chromium checkout that holds unrelated work.

Packaging, after a successful Chromium build:

```powershell
.\package_installer.ps1 -BuildDir C:\chromium\src\out\BetaRelease
.\package_animated_installer.ps1 -BuildDir C:\chromium\src\out\BetaRelease
```

The GitHub release asset documented in `docs/RELEASING.md` is
`WhisterAnimatedSetup-<version>.exe`.

Do not make the full Chromium build run automatically on ordinary pushes or
pull requests. `.github/workflows/build.yml` is `workflow_dispatch` only.

The build script assumes Windows paths. Keep checked-in path casing consistent;
Linux CI and Git preserve case.

## Validate

Pull requests to `master` run `.github/workflows/validate.yml`:

- required files and directories exist, including the current version-override
  copies of `degoogle_stock_settings.patch`, the Worker files, and the bundled
  Whister lists
- every patch has the required headers
- the uBlock Origin Chromium manifest, `assets.json`, and
  `ublock-filters/lists.json` parse
- `scripts/validate_whister_filters.py` passes
- listed PowerShell scripts parse, including `tests/UpdateAndBuild.Tests.ps1`
- `python3 .github/scripts/chromium_watcher.py self-test` passes
- `python3 scripts/sync_whister_ublock.py self-test` passes
- Pester tests in `tests/UpdateAndBuild.Tests.ps1` pass
- PSScriptAnalyzer reports no Error-severity findings in `update_and_build.ps1`

Patch edits also trigger `.github/workflows/check-patches.yml`.

Useful local commands, when the tools exist:

```powershell
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile(
  (Join-Path $PWD 'update_and_build.ps1'),
  [ref]$null,
  [ref]$errors
) | Out-Null
if ($errors.Count -gt 0) { $errors | Format-List; exit 1 }

Get-Content third_party\uBlockOrigin\platform\chromium\manifest.json -Raw |
  ConvertFrom-Json | Out-Null

Invoke-Pester -Path tests/UpdateAndBuild.Tests.ps1
```

```bash
python3 .github/scripts/chromium_watcher.py self-test
python3 scripts/sync_whister_ublock.py self-test
python3 scripts/validate_whister_filters.py
```

A docs-only change still needs the Markdown links and paths to match the tree.
Do not claim a Chromium build or a patch apply succeeded unless that command
was actually run.

## Rules and pitfalls

- Use `stable` and `beta` exactly. They select different Chromium tags, output
  directories, and GN files.
- Prefer a version override directory when a patch applies to one pinned tag
  and not the other. Keep `patches/common/` as the fallback copy.
- When bumping a pin, update `update_and_build.ps1`, the Pester pin test,
  `validate.yml` required override files, and the `check-patches.yml` matrix
  and path filters. See `docs/ai/chromium-bump.md`.
- Privacy changes are split between GN flags in `config/*.gn` and source
  patches. A GN flag does not replace the matching patch.
- Both GN files set `proprietary_codecs = true` and `ffmpeg_branding = "Chrome"`.
  Do not change those flags unless the task asks for it.
- A failed `git apply` is a failed build. Do not restore the older
  warn-and-continue behavior.
- Keep workflow permissions read-only unless the workflow must write.
- Do not commit `dist/`, Chromium checkouts, `*.pem`, updater private keys,
  Authenticode certificates, or GitHub App private keys. `.gitignore` already
  ignores `/dist/`, `/chromium-src/`, and `*.pem`.
- Do not publish unsigned public updates. The updater stays fail-closed until
  a manifest public key and Authenticode thumbprint are configured.
- Do not point a fork at Whister-hosted update, release, or filter-list
  endpoints. See `docs/ai/forking.md`.
- When re-vendoring uBlock Origin, use `scripts/sync_whister_ublock.py` or
  restore every customization listed above, including the manifest key,
  phishing default, setup download helpers, and bundled lists.
- Do not fetch the bangs directory unless the user chooses **Update bangs**.
- This repository has no top-level `LICENSE` file. The only license text in
  tree for a bundled product is `third_party/uBlockOrigin/LICENSE.txt` (GNU
  GPL version 3) plus the license files under that vendored tree. Keep
  `LICENSE.txt` with the staged uBlock Origin bundle. Do not invent a license
  for the rest of the repository.

## Where to go next

- Architecture: `docs/ai/architecture.md`
- Add or fix a patch: `docs/ai/patches.md`
- Bump Chromium: `docs/ai/chromium-bump.md`
- Fork or rebrand: `docs/ai/forking.md`
- Example prompts: `docs/ai/prompts.md`
- Filter Worker notes: `ublock-filters/README.md`
