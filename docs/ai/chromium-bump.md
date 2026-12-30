# Bumping Chromium

Whister pins Chromium in `update_and_build.ps1`:

- stable: `$TargetChromiumVersion = "refs/tags/158.0.8127.37"`
- beta: `$TargetChromiumVersion = "refs/tags/160.0.8171.0"`

The Chromium version watcher reads those two strings. See
`docs/CHROMIUM-WATCHER.md`.

## Watcher behavior

The weekly watcher compares those pins with Chromium Dash. If a newer version
exists, it runs `.github/scripts/check-chromium-patches.ps1` against that tag.

- If every enabled patch applies, it may open a draft pull request that
  changes only the version pins. It does not edit patch files.
- If any enabled patch fails, it opens or updates a tracking issue and does
  not open that pin-only pull request.

A pin-only watcher pull request is not enough when patches need rebasing.
Rebase the patches first, then move the pin.

## Manual bump

1. Pick the channel and the exact four-part Chromium version.
2. Run the patch check against that tag:

   ```powershell
   $env:CHROMIUM_REF = '<new-version>'
   .\.github\scripts\check-chromium-patches.ps1
   ```

3. For each failing enabled patch, rebase the common copy or add
   `patches/<new-version>/<name>.patch`. Follow `docs/ai/patches.md`.
4. Update the matching `$TargetChromiumVersion` in `update_and_build.ps1`.
5. Update the hardcoded pin expectation in `tests/UpdateAndBuild.Tests.ps1`.
6. Update `.github/workflows/check-patches.yml`:
   - path filters for `patches/<old-or-new-version>/**`
   - the matrix entries for the pinned tags
7. Update `.github/workflows/validate.yml` if it still requires override files
   from the previous pin, and add required files for the new override
   directory when those copies exist.
8. Keep the previous override directory until nothing still builds that tag.
   The build script's migration path also resolves patches for both current
   pins when it recognizes leftover Whister files in the Chromium checkout.
9. Run validate checks and the patch check against the new tag and against
   Chromium `main` if you changed patch files.

## After the pin moves

A full Windows Chromium build is manual. Use
`.\update_and_build.ps1 -Channel <channel>` locally, or **Build Whister
Browser** in Actions. Do not enable that build on every pull request.

If you add a new override directory, the next pin bump must teach
`check-patches.yml` and `validate.yml` about it. Directory names alone do not
change the pins.
