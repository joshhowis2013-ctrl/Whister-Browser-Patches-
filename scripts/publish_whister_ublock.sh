#!/usr/bin/env bash
# Publish a prepared uBlock Origin update to ublock-watcher/update.
# Skips the commit when that branch already has the same watched files.
set -euo pipefail

BASE_REF="${BASE_REF:?BASE_REF is required}"
BRANCH="${BRANCH:-ublock-watcher/update}"
REPO="${REPO:-}"
TOKEN_SOURCE="${TOKEN_SOURCE:-github_token}"
SKIP_PR="${WHISTER_UBLOCK_SKIP_PR:-0}"

git config user.name "whister-ublock-watcher"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git fetch origin "${BASE_REF}"
remote_exists=0
if git fetch origin "+refs/heads/${BRANCH}:refs/remotes/origin/${BRANCH}" 2>/dev/null; then
  remote_exists=1
fi

git reset --hard
git clean -fd -- third_party/uBlockOrigin third_party/uBlockOrigin.vendor ublock-filters/lists.json
git checkout -B "${BRANCH}" "origin/${BASE_REF}"

# The caller leaves the prepared files in the working tree. Recreate them
# after the branch reset by copying from PREPARED_TREE when that is set.
if [ -n "${PREPARED_TREE:-}" ]; then
  test -d "${PREPARED_TREE}/third_party/uBlockOrigin"
  rm -rf third_party/uBlockOrigin
  cp -a "${PREPARED_TREE}/third_party/uBlockOrigin" third_party/uBlockOrigin
  cp -a "${PREPARED_TREE}/third_party/uBlockOrigin.vendor" third_party/uBlockOrigin.vendor
  cp -a "${PREPARED_TREE}/ublock-filters/lists.json" ublock-filters/lists.json
fi

if [ "${remote_exists}" -eq 1 ]; then
  if git diff --quiet "origin/${BRANCH}" -- \
      third_party/uBlockOrigin \
      third_party/uBlockOrigin.vendor \
      ublock-filters/lists.json; then
    echo "ublock-watcher/update already has this update; skipping commit and push."
    exit 0
  fi
fi

git add third_party/uBlockOrigin third_party/uBlockOrigin.vendor ublock-filters/lists.json
if git diff --cached --quiet; then
  echo "Prepared tree already matches ${BASE_REF}; nothing to publish."
  exit 0
fi

current="$(python3 - <<'PY'
from pathlib import Path
text = Path("third_party/uBlockOrigin.vendor").read_text(encoding="utf-8")
for line in text.splitlines():
    if line.startswith("version:"):
        print(line.split(":", 1)[1].strip())
        break
PY
)"
git commit -m "Refresh vendored uBlock Origin and Whister list copies (${current})"

if [ "${remote_exists}" -eq 1 ]; then
  expected="$(git rev-parse "origin/${BRANCH}")"
  git push --force-with-lease="refs/heads/${BRANCH}:${expected}" origin "HEAD:refs/heads/${BRANCH}"
else
  git push origin "HEAD:refs/heads/${BRANCH}"
fi

if [ "${SKIP_PR}" = "1" ]; then
  echo "Skipped pull-request create/update."
  exit 0
fi

if [ -z "${REPO}" ]; then
  echo "REPO is required to open a pull request." >&2
  exit 1
fi

body_file="$(mktemp)"
{
  echo "Automated draft PR from the uBlock Origin watcher."
  echo
  echo "This change refreshes the vendored uBlock Origin tree from the latest stable upstream release, reapplies the Whister customizations, copies the current Whister lists into the bundled extension assets, and updates \`ublock-filters/lists.json\` include files when upstream parent lists change."
  echo "It does not start a Chromium build, publish a release, or deploy the filter Worker."
  echo
  echo "Vendored version after this update: ${current}"
  if [ "${TOKEN_SOURCE}" = "github_token" ]; then
    echo
    echo "Note: this PR was created with GITHUB_TOKEN, so CI will not auto-run. Re-run checks from the Actions tab or configure the whister-releases GitHub App."
  fi
} > "${body_file}"

existing="$(gh pr list --repo "${REPO}" --head "${BRANCH}" --state open --json number,url --jq '.[0].url // empty')"
if [ -n "${existing}" ]; then
  gh pr edit "${existing}" --title "Refresh vendored uBlock Origin (${current})" --body-file "${body_file}"
else
  gh pr create --repo "${REPO}" --draft --base "${BASE_REF}" --head "${BRANCH}" \
    --title "Refresh vendored uBlock Origin (${current})" --body-file "${body_file}"
fi
