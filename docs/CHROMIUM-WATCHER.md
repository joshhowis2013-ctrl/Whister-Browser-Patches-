# Chromium version watcher

The **Chromium version watcher** is a scheduled GitHub Actions workflow that
notices when Chromium has moved ahead of the versions Whister builds against,
checks whether the current patch series still applies, and opens a tracking
issue. When a bump is allowed and every enabled patch applies, it opens or
updates one draft pull request per channel.

Workflow file: [`.github/workflows/chromium-watcher.yml`](../.github/workflows/chromium-watcher.yml)

## Schedule

- Weekly on Mondays at 06:00 UTC
- Manual runs from **Actions → Chromium version watcher → Run workflow**
- Optional **dry run** on manual dispatch: detect versions and print issue
  bodies without opening issues or pull requests

The workflow uses concurrency group `chromium-version-watcher` so two runs do
not update the same issues at once. Each job has a timeout.

Scheduled runs still detect versions, check patches, and update tracking
issues when automatic bumping is off. They open a version-bump pull request
only when `WHISTER_AUTO_UPDATE` is `true`.

## Manual run

Open **Actions → Chromium version watcher → Run workflow** and set:

| Input | Values | Meaning |
|---|---|---|
| `channel` | `all`, `stable`, or `beta` | Which Whister channel to check. Default `all`. |
| `target_version` | empty, or `X.Y.Z.W` | Optional exact Chromium version. Requires `channel` `stable` or `beta`. Must be newer than that channel's current pin. |
| `dry_run` | `true` or `false` | When `true`, print the plan and do not open issues or pull requests. |

A manual run can prepare a version bump even when `WHISTER_AUTO_UPDATE` is
off. It still refuses a downgrade, and it still skips the pull request when
any enabled patch fails.

The watcher never starts a full Chromium build and never publishes a release.

## Off switches

Repository **Actions variables**, not secrets:

| Variable | Default | Effect |
|---|---|---|
| `WHISTER_AUTO_UPDATE` | unset, treated as off | Set to `true` to let the Monday schedule open version-bump pull requests after every enabled patch applies. Any other value, including unset, keeps scheduled bumping off. Manual runs still work. |
| `WHISTER_AUTO_MERGE` | unset, treated as off | Set to `true` to mark a passing bump pull request ready and enable GitHub auto-merge. GitHub merges it only after required checks pass. Leave this unset unless you want that. |

Set them under **Settings → Secrets and variables → Actions → Variables**.

To turn automatic bumping off again, set `WHISTER_AUTO_UPDATE` to `false` or
delete the variable. To turn auto-merge off, set `WHISTER_AUTO_MERGE` to
`false` or delete it.

## Current version source of truth

Whister pins Chromium in `update_and_build.ps1`:

- **stable** → `$TargetChromiumVersion` in the `stable` branch of the channel
  `if`
- **beta** → `$TargetChromiumVersion` in the `else` branch

The watcher reads those two `refs/tags/X.Y.Z.W` pins. It does not use
`build-release.yml` or patch override directories as the version source.

## Upstream versions

The watcher queries the official Chromium Dash API for Windows:

- `https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Windows&num=25`
- the same endpoint for `Beta` and `Extended`

Dash can return more than one milestone on Stable (for example an older
milestone that is still receiving updates). The watcher therefore picks the
**highest version number**, not the first row.

Channel mapping:

- Whister **stable** considers Chromium **Stable** and **Extended**
- Whister **beta** considers Chromium **Beta** and **Stable**

A channel needs an update when the chosen Chromium version is a newer
milestone, or a newer patch build of the same milestone. A manual
`target_version` replaces that choice for the selected channel.

## Security notes

Chrome Releases blog feed:

`https://chromereleases.googleblog.com/feeds/posts/default`

The watcher scans recent desktop posts for the target version and for versions
between the current pin and the target. A post counts as security-related when
it mentions `security fixes` or a `CVE-…` identifier. This is best effort: the
blog feed is incomplete for some early-stable builds, and missing notes do not
block the rest of the workflow.

## Patch check

When a newer version exists, the watcher runs the existing script
[`.github/scripts/check-chromium-patches.ps1`](../.github/scripts/check-chromium-patches.ps1)
against that exact Chromium tag. It does not keep a second copy of the patch
series logic.

That script uses the same sparse Chromium checkout as
`.github/workflows/check-patches.yml` (`git clone --depth=1 --filter=blob:none --sparse`),
which keeps the hosted runner within disk limits.

The watcher sets `CHROMIUM_REF` to the candidate tag, captures the script log
and step summary, and converts that output into the per-patch pass/fail report
used in the tracking issue. A patch that no longer applies is recorded on the
issue; it does not fail the watcher job. The watcher also sets
`WHISTER_PATCH_CHECK_CONTINUE=1` so the shared script keeps checking the rest
of the enabled series after one patch fails. The regular patch-check workflow
does not set that variable and still stops at the first failure. Any failure
still blocks the version-bump pull request. The report accepts only real
`.patch` file names, so a PowerShell status line is not listed as a patch.

Each needed channel is checked in its own matrix job so stable and beta can
run in parallel. Before the Chromium checkout, the Windows jobs set
`core.autocrlf=false` and `core.longpaths=true`, matching the shared patch
script, plus `core.filemode=false`, `core.fscache=true`,
`core.preloadindex=true`, and `branch.autosetuprebase=always`. They do not set
`core.eol=crlf`, because Chromium sources and Whister patches are LF and CRLF
conversion would break `git apply`. The shared patch script changes into
`chromium-src`, so the workflow restores `$env:GITHUB_WORKSPACE` after every
check, including failures, and calls the watcher parser by absolute path.

On current `master`, the shared script applies the enabled series in
`update_and_build.ps1` order.

## Issues and version-bump pull requests

For each target version the watcher opens or updates **one** issue:

- labels: `chromium-update`, plus `security` when the blog scan says so
- title example: `Chromium 161.0.8219.4 available (security)`
- body: current vs new version, release notes, CVE summary, per-patch
  pass/fail, failing patch names, and a link to the Actions log

Reruns update the existing issue instead of opening a duplicate. Older
`chromium-update` issues that a newer target superseded are closed.

If any enabled patch fails, the issue lists the failing patch names and no
version-bump pull request is opened.

If every enabled patch applies and the bump is allowed, the watcher opens or
updates **one draft PR per channel**:

- stable: branch `chromium-watcher/version-bump-stable`
- beta: branch `chromium-watcher/version-bump-beta`

The pull request updates the channel pin and the matching references in:

- `update_and_build.ps1`
- `tests/UpdateAndBuild.Tests.ps1`
- `.github/workflows/check-patches.yml` (matrix pin, and the new override path while the previous override path stays)
- `.github/workflows/validate.yml`, only when the new override file already exists
- `AGENTS.md`, `docs/ai/chromium-bump.md`, and the patch-check example in `docs/ai/patches.md`

It does not edit patch files. Previous override directories stay in place.
A pin-only pull request is not enough when patches need rebasing. See
[`docs/ai/chromium-bump.md`](ai/chromium-bump.md).

If the run is using `GITHUB_TOKEN` and the repository disallows GitHub Actions
from creating pull requests, the watcher leaves a note on the tracking issue
instead of failing the report job.

## Permissions and tokens

Least-privilege job permissions:

- detect: `contents: read`
- patch check: `contents: read`
- report: `contents: write`, `issues: write`, `pull-requests: write`

Third-party actions are pinned to full commit SHAs.

The report job prefers a **whister-releases** GitHub App token from:

- `secrets.WHISTER_RELEASES_APP_ID`
- `secrets.WHISTER_RELEASES_PRIVATE_KEY`

Those values are minted with `actions/create-github-app-token`. If the secrets
are missing, the workflow falls back to `GITHUB_TOKEN` and notes that CI will
**not** auto-run on a pull request created with `GITHUB_TOKEN`. Missing App
secrets do not fail the workflow.

### Setup

1. Create or reuse the `whister-releases` GitHub App with repository
   permissions: Contents (read/write), Issues (read/write), Pull requests
   (read/write).
2. Install the app on this repository.
3. Add the app ID and private key as Actions secrets
   `WHISTER_RELEASES_APP_ID` and `WHISTER_RELEASES_PRIVATE_KEY`.
4. Leave `WHISTER_AUTO_UPDATE` and `WHISTER_AUTO_MERGE` unset until you want
   scheduled bumping or auto-merge.
5. After this workflow is on `master`, scheduled runs start automatically.
   You can also start **Chromium version watcher** from the Actions tab.

Until the workflow exists on the default branch, GitHub will not offer
`workflow_dispatch` for it.

## Local dry run

```bash
python3 .github/scripts/chromium_watcher.py self-test
python3 .github/scripts/chromium_watcher.py dry-run
```

`dry-run` uses live Chromium Dash and Chrome Releases data and prints the
issue bodies. It does not open issues or pull requests, and it does not clone
Chromium. Pass `--channel stable` or `--channel beta`, and optionally
`--target-version X.Y.Z.W`, to preview a manual run.
