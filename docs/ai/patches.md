# Adding or fixing a patch

Chromium source edits belong in `patches/`, not as loose Chromium files in this
repository. Overlay C++ that the build copies into Chromium belongs in
`overlay/`.

## Choose the file

1. If the change applies to every current pin, edit `patches/common/<name>.patch`.
2. If only one pinned Chromium tag needs a different hunk, add or edit
   `patches/<chromium-version>/<name>.patch`. `Get-WhisterPatchPath` prefers
   that file over the common copy.
3. If the patch is new, add it to `patches/common/` and, if the build should
   apply it, insert its filename into the enabled lists. Deferred files can
   exist without being applied.

Current override directories are `patches/158.0.8127.37/`,
`patches/160.0.8171.0/`, `patches/160.0.8195.45/`, and
`patches/161.0.8219.4/`. Lookup uses the full Chromium tag, so
`160.0.8171.0` and `160.0.8195.45` stay distinct. `validate.yml` currently
requires `degoogle_stock_settings.patch` in the two pinned directories.

## Write the patch

- Use a unified Git diff.
- Paths must be relative to the Chromium source root, for example
  `chrome/browser/ui/startup/infobar_utils.cc`.
- Include `diff --git a/... b/...`, `---`, and `+++` lines. `validate.yml`
  checks those headers on every `patches/**/*.patch` file.
- Later enabled patches apply on top of earlier ones. Refresh context against
  the already-patched tree, not against a clean Chromium tag, when the hunk
  touches a file an earlier patch already changed.
- Keep LF line endings in patch files when you can. The patch-check script
  normalizes CRLF before `git apply`, and it sets `core.autocrlf` to false.

## Enable or defer

The build and the patch check apply only the enabled list in `AGENTS.md`.
Files named in the deferred list are skipped even if they sit in
`patches/common/`.

If you enable a deferred patch, or add a new enabled patch:

1. Add the filename to `Get-WhisterEnabledPatchNames` in `update_and_build.ps1`.
2. Add the same filename, in the same order, to `$EnabledPatchNames` in
   `.github/scripts/check-chromium-patches.ps1`, and remove it from `$Deferred`
   if it was deferred.
3. Update `tests/UpdateAndBuild.Tests.ps1` if it asserts that name or order.
4. If the patch needs a version-specific copy, add the override directory to
   the `check-patches.yml` path filters.

`-UseStockNewTab` skips only `whister_new_tab.patch`.

## Check the series

On a Windows machine with the repository checked out:

```powershell
$env:CHROMIUM_REF = '160.0.8171.0'
.\.github\scripts\check-chromium-patches.ps1
```

That script clones Chromium into `chromium-src/`, which is gitignored. It
applies the enabled series in build order and stops at the first failure.

Also run the validate workflow's local equivalents from `AGENTS.md`: patch
headers, PowerShell parse, and Pester.

Do not mark a patch fixed because `git apply --check` passed on a clean tree
if an earlier enabled patch edits the same file. Use the series check.

## Resource and branding patches

If the patch registers new-tab or settings files:

- stage the same filenames in the Overlay step of `update_and_build.ps1`,
  including setup logos, browser logos, and fonts
- keep the files in `branding/common/new_tab_page/`
- keep GRD `IDR_WHISTER_*` names aligned with the overlay WebUI code
- keep the bangs update user-initiated: `setup.html` fetches the directory
  only after **Update bangs**

If the patch bundles uBlock Origin, keep the extension ID
`hoganoibjngfmjnnniladdmgmkkigmaj` aligned with `prepare_ublock.ps1`.

## Do not

- Do not edit Chromium under `C:\chromium\src` and leave the patch files stale.
- Do not apply deferred patches by hand in the build script without updating
  the check script.
- Do not treat a failed apply as success.
- Do not commit the sparse Chromium clone or reject files.
