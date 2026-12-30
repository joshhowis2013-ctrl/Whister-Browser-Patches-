# Example prompts

Paste one of these into a coding assistant after it has read `AGENTS.md`.
Replace the angle-bracket values. Ask the assistant to cite the files it
changed and the checks it actually ran.

## Understand the tree

```text
Read AGENTS.md and docs/ai/architecture.md. Summarize how this repository
builds Whister from a separate Chromium checkout. List the enabled patch
order, the deferred patches, and the two current Chromium pins. Do not edit
files.
```

## Fix a failing patch

```text
The enabled patch <patch-name>.patch fails to apply to Chromium <version>.
Read AGENTS.md and docs/ai/patches.md. Rebase the common patch or add
patches/<version>/<patch-name>.patch so the full enabled series applies in
update_and_build.ps1 order. Keep Chromium paths relative to the Chromium
source root. Do not enable deferred patches. Tell me which checks you ran.
```

## Add a new Chromium change

```text
Add a Chromium source change that <describe the behavior>. Put the diff in
patches/common/<new-name>.patch, add that filename to the enabled lists in
update_and_build.ps1 and .github/scripts/check-chromium-patches.ps1 in the
correct order, and update tests if they assert the enabled list. If the hunk
does not apply to both current pins, add version override copies. Follow
docs/ai/patches.md.
```

## Change the new-tab page

```text
Change the Whister new-tab page in branding/common/new_tab_page/. Keep
index.html element IDs, staged filenames in update_and_build.ps1, and the
IDR_WHISTER_* entries from whister_settings_page.patch aligned. Do not add a
weather network request; app.js currently reports weather as unavailable.
```

## Bump a Chromium pin

```text
Bump the <stable|beta> Chromium pin from <old-version> to <new-version>.
Follow docs/ai/chromium-bump.md. Rebase or override every enabled patch that
fails on the new tag. Update update_and_build.ps1, tests/UpdateAndBuild.Tests.ps1,
.github/workflows/check-patches.yml, and .github/workflows/validate.yml where
those files still name the old pin or override directory. Do not start a full
Chromium build unless I ask.
```

## Rebrand a fork

```text
This checkout is a fork that must not ship as Whister. Follow
docs/ai/forking.md. Replace product names, install paths, icons, update feed
hosts, Cloudflare Worker and bucket names, release repository defaults, and
website dispatch targets with <fork name> and <fork endpoints>. Do not reuse
upstream secrets or hosted services. Leave Chromium pins unchanged unless I
ask to bump them. List every remaining Whister hostname or release default.
```

## Re-vendor uBlock Origin

```text
Re-vendor third_party/uBlockOrigin from the latest stable upstream tag with
python3 scripts/sync_whister_ublock.py sync. Preserve every Whister
customization listed in AGENTS.md, including the manifest key, storage.js,
assets.js, assets.json, assets.dev.json, and assets/whister/. Keep the
bundled lists identical to ublock-filters/public/. Run
python3 scripts/validate_whister_filters.py. Do not enable the high-breakage
lists named in that validator. Do not vendor a pre-release or master.
```

## Review a docs-only change

```text
Review the Markdown changes in this branch against the repository. Check that
every path, command, pin, and workflow name exists on this branch. Flag any
statement that describes warn-and-continue patch application, automatic
Chromium builds on pull requests, or a top-level LICENSE file. Do not edit
third_party/uBlockOrigin.
```
