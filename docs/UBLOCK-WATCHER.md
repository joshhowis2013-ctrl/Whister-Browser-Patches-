# uBlock Origin watcher

The **uBlock Origin watcher** is a scheduled GitHub Actions workflow that
keeps the vendored extension tree and the Whister list copies current.

Workflow file: [`.github/workflows/ublock-watcher.yml`](../.github/workflows/ublock-watcher.yml)

Sync script: [`scripts/sync_whister_ublock.py`](../scripts/sync_whister_ublock.py)

The vendored tree is [`third_party/uBlockOrigin/`](../third_party/uBlockOrigin/).
The recorded upstream base is [`third_party/uBlockOrigin.vendor`](../third_party/uBlockOrigin.vendor).

## What it tracks

This code ships inside the browser, so the watcher follows **stable release
tags** from [gorhill/uBlock](https://github.com/gorhill/uBlock/releases).
It ignores pre-releases such as `1.78.3b3` and it does not vendor `master`.

Each run can also:

- copy `ublock-filters/public/cookie-notices.txt` and `browser-nags.txt` into
  `third_party/uBlockOrigin/assets/whister/`
- refresh `includeFiles` in `ublock-filters/lists.json` from the live uAssets
  parent lists

The HTML index pages on the filter host stay a plain black file tree with the
browser default font and folder symbols. The watcher does not restyle them.

## Schedule

- Hourly at minute 17
- On a push to `master` that changes the published Whister lists
- On a same-repository pull request that changes those lists
- Manual runs from **Actions → uBlock Origin watcher → Run workflow**

A cheap detect step exits without cloning uBlock Origin when the recorded
stable version, bundled lists, and include catalog are already current.

The workflow uses concurrency group `ublock-origin-watcher` so two runs do
not open competing updates. It never starts a Chromium build, never publishes
a GitHub release, and never deploys the filter Worker. Workers Builds still
deploys `ublock-filters` only after a change lands on `master`.

## Pull requests

Version bumps and `lists.json` refreshes go to **one draft pull request**,
matching the Chromium watcher:

- branch: `ublock-watcher/update`
- later runs update that same pull request instead of opening another one
- a later run skips the commit when that branch already has the same files

The watcher does not open a second pull request for the same update.

## List edits

`validate.yml` requires the bundled copies to match `ublock-filters/public/`.
A change that updates only the public files would otherwise fail that check.

- On a same-repository pull request, the watcher copies the published lists
  into `third_party/uBlockOrigin/assets/whister/` and pushes that commit to
  the pull request branch.
- On a push to `master`, the watcher copies those files and pushes the
  bundled copies to `master` when the branch allows it. If that push is
  refused, the copies go on the draft update pull request instead.

Use the `whister-releases` GitHub App token for those pushes. A push made
with `GITHUB_TOKEN` does not start a new validate run.

## Customizations

A re-vendor replaces the upstream tree, then reapplies the current Whister
diffs. The sync stops and restores the previous tree if:

- the current tree differs from the recorded upstream commit in a file that
  is not a known customization
- a customization patch no longer applies
- a required marker, the extension ID, or a bundled list is missing

Keep the customizations listed in [`AGENTS.md`](../AGENTS.md).

## Manual run

Open **Actions → uBlock Origin watcher → Run workflow** and set:

| Input | Values | Meaning |
|---|---|---|
| `dry_run` | `true` or `false` | When `true`, print the plan and do not open a pull request. |

## Permissions and tokens

Least-privilege job permissions:

- sync: `contents: read`
- publish: `contents: write`, `pull-requests: write`

Third-party actions are pinned to full commit SHAs.

The publish job prefers a **whister-releases** GitHub App token from:

- `secrets.WHISTER_RELEASES_APP_ID`
- `secrets.WHISTER_RELEASES_PRIVATE_KEY`

If those secrets are missing, the workflow falls back to `GITHUB_TOKEN`.
A pull request created with `GITHUB_TOKEN` does not start CI until someone
re-runs the checks. Enable **Allow GitHub Actions to create and approve pull
requests** if the App is not configured.

Until this workflow exists on the default branch, GitHub will not offer
`workflow_dispatch` for it, and the hourly schedule will not run.

## Local commands

```bash
python3 scripts/sync_whister_ublock.py self-test
python3 scripts/sync_whister_ublock.py detect
python3 scripts/sync_whister_ublock.py sync --dry-run
python3 scripts/sync_whister_ublock.py sync
python3 scripts/validate_whister_filters.py
```

`detect` and `sync` contact GitHub and the uAssets host. `self-test` does not.
They send `GH_TOKEN` or `GITHUB_TOKEN`, when set, with GitHub API requests.
The workflow sets it because anonymous requests from hosted runners can hit the
rate limit and fail with 403.
