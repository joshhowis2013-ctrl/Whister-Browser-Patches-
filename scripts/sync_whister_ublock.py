#!/usr/bin/env python3
"""Refresh the vendored uBlock Origin tree and Whister list copies.

Stable upstream releases are the source of truth. Pre-releases and the
master branch are ignored because this tree ships inside the browser.

Subcommands:
  detect     Cheap check for a newer stable release, stale bundled lists,
             or a stale lists.json include catalog. Writes JSON.
  sync       Apply those updates in the working tree. Restores the previous
             tree if a customization cannot be reapplied.
  self-test  Offline checks for version choice, list copy, include parsing,
             and customization guards.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
VENDOR_FILE = REPO_ROOT / "third_party" / "uBlockOrigin.vendor"
UBLOCK_DIR = REPO_ROOT / "third_party" / "uBlockOrigin"
PUBLIC_DIR = REPO_ROOT / "ublock-filters" / "public"
BUNDLED_DIR = UBLOCK_DIR / "assets" / "whister"
LISTS_JSON = REPO_ROOT / "ublock-filters" / "lists.json"
VALIDATOR = REPO_ROOT / "scripts" / "validate_whister_filters.py"

UPSTREAM_REPO = "https://github.com/gorhill/uBlock.git"
UPSTREAM_API = "https://api.github.com/repos/gorhill/uBlock"
USER_AGENT = (
    "WhisterUBlockSync/1.0 "
    "(+https://github.com/joshhowis2013-ctrl/Whister-Browser-Patches-)"
)
EXPECTED_EXTENSION_ID = "hoganoibjngfmjnnniladdmgmkkigmaj"
WHISTER_KEY = (
    "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAl7DLO+a1kImX7/l4jfBDJKEkHcDfD28vlQVFef"
    "TuPGNRxjDqhrKwL9F81rVrDUoPvHWFPb//+7sm6zXGVHs7isnQj7nW3sZDywlaP1tExdqditoRndxL0j3u"
    "UAQbT0sg+IVFpDCCYraQ/bscW+toc3kfoqW2Tk5sxHXyxZ1D39X/2DD1hPC7JkMhTmIrqpptAlkl9Q0i3e"
    "f6quGr3e3lIrpJhm46v+DvWrMhPxI2OHRDqTLlbQX3ISdB45t/wwKXe1fJ25MZXyc/QsXiuCRaa/0q2vN7"
    "LZBqS+6ytBYYztfD5Q/P64RTUKJrh5sJwBgMib/gMGBJMtnrVY44g93gWQIDAQAB"
)
LIST_FILES = ("cookie-notices.txt", "browser-nags.txt")
STABLE_TAG_RE = re.compile(r"^\d+\.\d+\.\d+$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
INCLUDE_RE = re.compile(r"^!#include\s+(\S+)\s*$")
SAFE_INCLUDE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.txt$")
TITLE_RE = re.compile(r"^!\s*Title:\s*(.+?)\s*$")
UASSETS_LICENSE = "https://github.com/uBlockOrigin/uAssets/blob/master/LICENSE"
UASSETS_FILTERS = "https://ublockorigin.github.io/uAssets/filters/"

# Files Whister is allowed to change relative to the recorded upstream commit.
# Any other difference means the vendored tree drifted and a sync must stop.
ALLOWED_CHANGED = {
    "platform/chromium/manifest.json",
    "assets/assets.json",
    "assets/assets.dev.json",
    "src/js/assets.js",
    "src/js/storage.js",
}
ALLOWED_ADDED_PREFIX = "assets/whister/"
REQUIRED_MARKERS = {
    "platform/chromium/manifest.json": (WHISTER_KEY,),
    "assets/assets.json": (
        '"whister-cookie-notices"',
        '"whister-browser-nags"',
        "assets/whister/cookie-notices.txt",
        "assets/whister/browser-nags.txt",
    ),
    "src/js/assets.js": (
        "WHISTER_ASSET_SOURCES",
        "ensureWhisterAssetSources",
        "A missing Whister host must not drop the bundled list.",
    ),
    "src/js/storage.js": (
        "WHISTER_COOKIE_NOTICE_LISTS",
        "WHISTER_DEFAULT_LISTS",
        "WHISTER_ANNOYANCE_LISTS",
        "whisterDefaultFilterListsApplied",
        "whisterAnnoyanceFilterListsApplied",
        "whisterSelectionMatchesPreviousDefaults",
        "whisterStartFilterListUpdate",
        "whisterGetFilterListUpdateStatus",
    ),
}


class SyncError(RuntimeError):
    """A sync step failed and the previous tree should be kept."""


def fail(message: str) -> None:
    raise SyncError(message)


def github_api_request(url: str) -> urllib.request.Request:
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": USER_AGENT,
        },
    )
    # Anonymous API calls share a low rate limit per runner IP and fail with 403.
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token and url.startswith("https://api.github.com/"):
        request.add_unredirected_header("Authorization", " ".join(("Bearer", token)))
    return request


def http_json(url: str) -> Any:
    request = github_api_request(url)
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        fail(f"GitHub request failed ({exc.code}): {url}")
    except urllib.error.URLError as exc:
        fail(f"GitHub request failed: {url}: {exc.reason}")


def http_text(url: str) -> str:
    request = urllib.request.Request(
        url,
        headers={"Accept": "text/plain,*/*", "User-Agent": USER_AGENT},
    )
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            data = response.read()
    except urllib.error.HTTPError as exc:
        fail(f"List request failed ({exc.code}): {url}")
    except urllib.error.URLError as exc:
        fail(f"List request failed: {url}: {exc.reason}")
    text = data.decode("utf-8")
    stripped = text.lstrip()
    if stripped.startswith("<") and stripped.rstrip().endswith(">"):
        fail(f"List request returned HTML: {url}")
    return text


def parse_vendor(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw in text.splitlines():
        if raw.startswith("Previous vendored base:"):
            break
        if ":" not in raw:
            continue
        key, value = raw.split(":", 1)
        key = key.strip()
        if key in values:
            continue
        values[key] = value.strip()
    for required in ("upstream", "version", "tag", "commit"):
        if not values.get(required):
            fail(f"{VENDOR_FILE.name} is missing {required}")
    if not STABLE_TAG_RE.match(values["version"]) or values["tag"] != values["version"]:
        fail(f"{VENDOR_FILE.name} must record a stable tag such as 1.78.2")
    if not COMMIT_RE.match(values["commit"]):
        fail(f"{VENDOR_FILE.name} commit must be a 40-character SHA")
    return values


def version_tuple(tag: str) -> tuple[int, int, int]:
    major, minor, patch = tag.split(".")
    return int(major), int(minor), int(patch)


def choose_latest_stable(releases: list[dict[str, Any]]) -> dict[str, str]:
    chosen: dict[str, str] | None = None
    for release in releases:
        if release.get("draft") or release.get("prerelease"):
            continue
        tag = str(release.get("tag_name") or "")
        if not STABLE_TAG_RE.match(tag):
            continue
        candidate = {
            "version": tag,
            "tag": tag,
            "released": str(release.get("published_at") or "")[:10],
        }
        if chosen is None or version_tuple(tag) > version_tuple(chosen["version"]):
            chosen = candidate
    if chosen is None:
        fail("No stable uBlock Origin release tag was found")
    return chosen


def latest_stable_release() -> dict[str, str]:
    releases = http_json(f"{UPSTREAM_API}/releases?per_page=30")
    if not isinstance(releases, list):
        fail("GitHub releases response was not a list")
    chosen = choose_latest_stable(releases)
    commit = http_json(f"{UPSTREAM_API}/commits/{chosen['tag']}")
    sha = str((commit or {}).get("sha") or "")
    if not COMMIT_RE.match(sha):
        fail(f"Could not resolve commit for tag {chosen['tag']}")
    chosen["commit"] = sha
    return chosen


def extension_id_from_key(public_key_b64: str) -> str:
    digest = hashlib.sha256(base64.b64decode(public_key_b64)).digest()
    chars: list[str] = []
    for byte in digest[:16]:
        chars.append(chr(ord("a") + (byte >> 4)))
        chars.append(chr(ord("a") + (byte & 0x0F)))
    return "".join(chars)


def list_files(root: Path) -> dict[str, Path]:
    found: dict[str, Path] = {}
    for path in root.rglob("*"):
        if not path.is_file():
            continue
        rel = path.relative_to(root).as_posix()
        if rel == ".git" or rel.startswith(".git/"):
            continue
        found[rel] = path
    return found


def diff_against_upstream(upstream_root: Path, vendored_root: Path) -> dict[str, list[str]]:
    upstream = list_files(upstream_root)
    vendored = list_files(vendored_root)
    added = sorted(set(vendored) - set(upstream))
    removed = sorted(set(upstream) - set(vendored))
    changed = sorted(
        rel
        for rel in set(upstream) & set(vendored)
        if upstream[rel].read_bytes() != vendored[rel].read_bytes()
    )
    unexpected_added = [
        rel for rel in added if not rel.startswith(ALLOWED_ADDED_PREFIX)
    ]
    unexpected_changed = [rel for rel in changed if rel not in ALLOWED_CHANGED]
    return {
        "added": added,
        "removed": removed,
        "changed": changed,
        "unexpected_added": unexpected_added,
        "unexpected_changed": unexpected_changed,
    }


def assert_clean_customizations(diff: dict[str, list[str]]) -> None:
    problems: list[str] = []
    if diff["removed"]:
        problems.append("vendored tree is missing upstream files: " + ", ".join(diff["removed"][:12]))
    if diff["unexpected_added"]:
        problems.append(
            "vendored tree has unexpected extra files: "
            + ", ".join(diff["unexpected_added"][:12])
        )
    if diff["unexpected_changed"]:
        problems.append(
            "vendored tree changed files that are not Whister customizations: "
            + ", ".join(diff["unexpected_changed"][:12])
        )
    missing_changed = sorted(ALLOWED_CHANGED - set(diff["changed"]))
    if missing_changed:
        problems.append(
            "expected Whister customizations are missing from: "
            + ", ".join(missing_changed)
        )
    for name in LIST_FILES:
        rel = f"assets/whister/{name}"
        if rel not in diff["added"]:
            problems.append(f"bundled list is missing: {rel}")
    if problems:
        fail("; ".join(problems))


def assert_markers(root: Path) -> None:
    for rel, markers in REQUIRED_MARKERS.items():
        path = root / rel
        if not path.is_file():
            fail(f"customized file is missing: {rel}")
        text = path.read_text(encoding="utf-8")
        missing = [marker for marker in markers if marker not in text]
        if missing:
            fail(f"{rel} lost Whister customizations: {', '.join(missing)}")
    for assets_name in ("assets/assets.json", "assets/assets.dev.json"):
        data = json.loads((root / assets_name).read_text(encoding="utf-8"))
        phishing = data.get("curben-phishing")
        if not isinstance(phishing, dict):
            fail(f"{assets_name} is missing curben-phishing")
        if phishing.get("off") is True:
            fail(f"{assets_name} must leave curben-phishing enabled by default")
    manifest = json.loads(
        (root / "platform/chromium/manifest.json").read_text(encoding="utf-8")
    )
    key = manifest.get("key")
    if key != WHISTER_KEY:
        fail("Chromium manifest key is not the Whister component key")
    if extension_id_from_key(key) != EXPECTED_EXTENSION_ID:
        fail("Chromium manifest key does not yield the expected extension ID")
    for name in LIST_FILES:
        public_path = PUBLIC_DIR / name
        bundled_path = root / "assets" / "whister" / name
        if not bundled_path.is_file():
            fail(f"bundled list missing: {bundled_path}")
        if public_path.read_text(encoding="utf-8") != bundled_path.read_text(encoding="utf-8"):
            fail(f"{name}: bundled copy does not match ublock-filters/public/")


def run_git(args: list[str], cwd: Path | None = None) -> None:
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        fail(f"git {' '.join(args)} failed: {detail}")


def clone_upstream(commit_or_tag: str, dest: Path) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    if STABLE_TAG_RE.match(commit_or_tag):
        run_git(
            [
                "clone",
                "--depth",
                "1",
                "--branch",
                commit_or_tag,
                UPSTREAM_REPO,
                str(dest),
            ]
        )
    elif COMMIT_RE.match(commit_or_tag):
        dest.mkdir(parents=True)
        run_git(["init"], cwd=dest)
        run_git(["remote", "add", "origin", UPSTREAM_REPO], cwd=dest)
        run_git(["fetch", "--depth", "1", "origin", commit_or_tag], cwd=dest)
        run_git(["checkout", "--detach", "FETCH_HEAD"], cwd=dest)
    else:
        fail(f"refusing to clone unexpected upstream ref: {commit_or_tag}")
    head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=dest, text=True
    ).strip()
    if COMMIT_RE.match(commit_or_tag) and head != commit_or_tag:
        fail(f"cloned {commit_or_tag} but HEAD is {head}")


def copy_upstream_tree(src: Path, dest: Path) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    for rel, path in list_files(src).items():
        target = dest / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)


def write_patch(old_file: Path, new_file: Path, rel: str, patch_file: Path) -> None:
    result = subprocess.run(
        [
            "git",
            "diff",
            "--no-index",
            "--",
            str(old_file),
            str(new_file),
        ],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode not in (0, 1):
        fail(f"could not diff customization {rel}: {result.stderr.strip()}")
    if result.returncode == 0 or not result.stdout.strip():
        fail(f"expected a Whister diff for {rel}")
    rewritten: list[str] = []
    for line in result.stdout.splitlines(keepends=True):
        if line.startswith("diff --git "):
            rewritten.append(f"diff --git a/{rel} b/{rel}\n")
        elif line.startswith("--- "):
            rewritten.append(f"--- a/{rel}\n")
        elif line.startswith("+++ "):
            rewritten.append(f"+++ b/{rel}\n")
        else:
            rewritten.append(line)
    patch_file.write_text("".join(rewritten), encoding="utf-8")


def apply_patch(tree: Path, patch_file: Path) -> None:
    # git apply walks up to the surrounding repository root. Apply from this
    # repository with an explicit directory so the patch lands in the vendored
    # tree even when that tree sits inside Whister-Browser-Patches-.
    try:
        directory = tree.resolve().relative_to(REPO_ROOT.resolve()).as_posix()
        cwd = REPO_ROOT
        command = ["git", "apply", "--verbose", f"--directory={directory}", str(patch_file)]
    except ValueError:
        cwd = tree
        command = ["git", "apply", "--verbose", str(patch_file)]
    result = subprocess.run(
        command,
        cwd=cwd,
        check=False,
        capture_output=True,
        text=True,
    )
    detail = (result.stderr or result.stdout or "").strip()
    if result.returncode != 0 or "Skipped patch" in detail:
        fail(f"could not reapply {patch_file.name}: {detail}")


def copy_whister_lists(vendored_root: Path) -> bool:
    changed = False
    bundled = vendored_root / "assets" / "whister"
    bundled.mkdir(parents=True, exist_ok=True)
    for name in LIST_FILES:
        source = PUBLIC_DIR / name
        target = bundled / name
        text = source.read_text(encoding="utf-8")
        if not target.is_file() or target.read_text(encoding="utf-8") != text:
            target.write_text(text, encoding="utf-8")
            changed = True
    return changed


def lists_out_of_date() -> bool:
    for name in LIST_FILES:
        public_path = PUBLIC_DIR / name
        bundled_path = BUNDLED_DIR / name
        if not bundled_path.is_file():
            return True
        if public_path.read_bytes() != bundled_path.read_bytes():
            return True
    return False


def parse_includes(text: str) -> list[str]:
    names: list[str] = []
    for line in text.splitlines():
        match = INCLUDE_RE.match(line.strip())
        if not match:
            continue
        name = match.group(1)
        if "/" in name or name.startswith(".") or not SAFE_INCLUDE_NAME.match(name):
            fail(f"refusing unsafe !#include name: {name}")
        if name not in names:
            names.append(name)
    return names


def include_title(text: str, fallback: str) -> str:
    for line in text.splitlines():
        match = TITLE_RE.match(line)
        if match:
            return match.group(1)
        if line.strip() and not line.startswith("!"):
            break
    return fallback


def parent_lists(catalog: dict[str, Any]) -> list[str]:
    parents: list[str] = []
    for entry in catalog.get("published") or []:
        path = str(entry.get("path") or "")
        if path.startswith("/filters/") and path.endswith(".txt"):
            parents.append(path)
    return parents


def refresh_include_files(catalog: dict[str, Any], fetch=http_text) -> tuple[dict[str, Any], bool]:
    discovered: list[dict[str, str]] = []
    seen: set[str] = set()
    for parent in parent_lists(catalog):
        filename = parent.rsplit("/", 1)[-1]
        parent_text = fetch(UASSETS_FILTERS + filename)
        for name in parse_includes(parent_text):
            path = f"/filters/{name}"
            if path in seen:
                continue
            seen.add(path)
            include_text = fetch(UASSETS_FILTERS + name)
            existing = next(
                (
                    entry
                    for entry in catalog.get("includeFiles") or []
                    if isinstance(entry, dict) and entry.get("path") == path
                ),
                {},
            )
            discovered.append(
                {
                    "path": path,
                    "title": include_title(
                        include_text,
                        str(existing.get("title") or f"uBlock filters – {name}"),
                    ),
                    "includedBy": parent,
                    "source": UASSETS_FILTERS + name,
                    "license": UASSETS_LICENSE,
                }
            )
    if len(discovered) < 13:
        fail("refusing to shrink lists.json includeFiles below the current catalog")
    updated = dict(catalog)
    updated["includeFiles"] = discovered
    changed = discovered != (catalog.get("includeFiles") or [])
    return updated, changed


def write_vendor(info: dict[str, str], previous: dict[str, str] | None) -> None:
    previous_block = ""
    if previous and previous.get("commit") != info["commit"]:
        previous_block = (
            "\nPrevious vendored base:\n"
            f"commit: {previous['commit']}\n"
            f"version: {previous['version']}\n"
        )
    elif previous:
        # Keep the existing previous-base note when the version did not move.
        original = VENDOR_FILE.read_text(encoding="utf-8")
        marker = "\nPrevious vendored base:\n"
        if marker in original:
            previous_block = marker + original.split(marker, 1)[1].split(
                "\nLocal changes carried on top of upstream:\n", 1
            )[0]
            if not previous_block.endswith("\n"):
                previous_block += "\n"
    text = (
        f"upstream: {UPSTREAM_REPO}\n"
        f"version: {info['version']}\n"
        f"tag: {info['tag']}\n"
        f"commit: {info['commit']}\n"
        f"released: {info.get('released') or ''}\n"
        f"{previous_block}\n"
        "Local changes carried on top of upstream:\n"
        "- platform/chromium/manifest.json includes the Whister public key that "
        f"yields component extension ID {EXPECTED_EXTENSION_ID}\n"
        "- assets/assets.json and assets/assets.dev.json leave curben-phishing "
        "enabled by default. uBlock selects a list on first launch when its "
        "assets entry is not marked off. ublock-badware and urlhaus-1 are "
        "already enabled by default.\n"
        "- assets/assets.json registers whister-cookie-notices and "
        "whister-browser-nags with the host URL, GitHub master fallback, then "
        "the bundled copy.\n"
        "- src/js/assets.js re-registers those Whister lists after an upstream "
        "assets.json refresh and falls back to the bundled copies.\n"
        "- src/js/storage.js enables the Whister default lists once per "
        "generation and exposes the setup filter-list download helpers.\n"
        "- assets/whister/ holds the bundled copies of the Whister lists.\n"
        "\n"
        "The Chromium build reads dist/version. Submodules used only by the "
        "MV3 and publish workflows are not vendored.\n"
        "Track stable release tags only. Do not vendor master or a pre-release.\n"
    )
    VENDOR_FILE.write_text(text, encoding="utf-8")


def run_validator() -> None:
    result = subprocess.run(
        [sys.executable, str(VALIDATOR)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        fail(f"validate_whister_filters.py failed: {detail}")
    sys.stdout.write(result.stdout)


def snapshot_tree(src: Path, dest: Path) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(src, dest)


def restore_tree(snapshot: Path, dest: Path) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(snapshot, dest)


def detect_state(lists_only: bool = False) -> dict[str, Any]:
    vendor = parse_vendor(VENDOR_FILE.read_text(encoding="utf-8"))
    latest = None if lists_only else latest_stable_release()
    include_changed = False
    if not lists_only:
        catalog = json.loads(LISTS_JSON.read_text(encoding="utf-8"))
        _, include_changed = refresh_include_files(catalog)
    ublock_update = False
    if latest:
        if version_tuple(latest["version"]) < version_tuple(vendor["version"]):
            fail(
                f"refusing to downgrade uBlock Origin from {vendor['version']} "
                f"to {latest['version']}"
            )
        if (
            latest["version"] == vendor["version"]
            and latest["commit"] != vendor["commit"]
        ):
            fail(
                f"stable tag {latest['tag']} moved from {vendor['commit']} "
                f"to {latest['commit']}"
            )
        ublock_update = version_tuple(latest["version"]) > version_tuple(
            vendor["version"]
        )
    lists_update = lists_out_of_date()
    needs_update = lists_update or include_changed or ublock_update
    return {
        "current_version": vendor["version"],
        "current_commit": vendor["commit"],
        "latest_version": None if latest is None else latest["version"],
        "latest_commit": None if latest is None else latest["commit"],
        "latest_released": None if latest is None else latest.get("released"),
        "ublock_update": ublock_update,
        "lists_update": lists_update,
        "include_update": include_changed,
        "needs_update": needs_update,
        "lists_only": lists_only,
    }


def apply_ublock_update(vendor: dict[str, str], latest: dict[str, str], work: Path) -> None:
    current_upstream = work / "current-upstream"
    new_upstream = work / "new-upstream"
    clone_upstream(vendor["tag"], current_upstream)
    current_head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=current_upstream, text=True
    ).strip()
    if current_head != vendor["commit"]:
        fail(
            f"recorded tag {vendor['tag']} is {current_head}, "
            f"vendor file says {vendor['commit']}"
        )
    diff = diff_against_upstream(current_upstream, UBLOCK_DIR)
    assert_clean_customizations(diff)
    assert_markers(UBLOCK_DIR)

    patches_dir = work / "patches"
    patches_dir.mkdir()
    for rel in sorted(ALLOWED_CHANGED):
        write_patch(
            current_upstream / rel,
            UBLOCK_DIR / rel,
            rel,
            patches_dir / (rel.replace("/", "__") + ".patch"),
        )

    clone_upstream(latest["tag"], new_upstream)
    new_head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=new_upstream, text=True
    ).strip()
    if new_head != latest["commit"]:
        fail(
            f"tag {latest['tag']} resolved to {new_head}, expected {latest['commit']}"
        )

    copy_upstream_tree(new_upstream, UBLOCK_DIR)
    for rel in sorted(ALLOWED_CHANGED):
        apply_patch(UBLOCK_DIR, patches_dir / (rel.replace("/", "__") + ".patch"))
    copy_whister_lists(UBLOCK_DIR)
    new_diff = diff_against_upstream(new_upstream, UBLOCK_DIR)
    assert_clean_customizations(new_diff)
    assert_markers(UBLOCK_DIR)
    write_vendor(latest, vendor)


def sync_tree(lists_only: bool = False, dry_run: bool = False) -> dict[str, Any]:
    state = detect_state(lists_only=lists_only)
    if dry_run or not state["needs_update"]:
        state["applied"] = False
        return state

    snapshot = Path(tempfile.mkdtemp(prefix="whister-ublock-snapshot-"))
    vendor_snapshot = VENDOR_FILE.read_text(encoding="utf-8")
    lists_snapshot = LISTS_JSON.read_text(encoding="utf-8")
    snapshot_tree(UBLOCK_DIR, snapshot / "uBlockOrigin")
    try:
        vendor = parse_vendor(vendor_snapshot)
        if state["ublock_update"]:
            latest = {
                "version": state["latest_version"],
                "tag": state["latest_version"],
                "commit": state["latest_commit"],
                "released": state["latest_released"] or "",
            }
            with tempfile.TemporaryDirectory(prefix="whister-ublock-sync-") as tmp:
                apply_ublock_update(vendor, latest, Path(tmp))
        else:
            copy_whister_lists(UBLOCK_DIR)
            assert_markers(UBLOCK_DIR)

        if not lists_only:
            catalog = json.loads(LISTS_JSON.read_text(encoding="utf-8"))
            updated_catalog, include_changed = refresh_include_files(catalog)
            if include_changed:
                LISTS_JSON.write_text(
                    json.dumps(updated_catalog, indent=2, ensure_ascii=False) + "\n",
                    encoding="utf-8",
                )
        run_validator()
    except Exception:
        restore_tree(snapshot / "uBlockOrigin", UBLOCK_DIR)
        VENDOR_FILE.write_text(vendor_snapshot, encoding="utf-8")
        LISTS_JSON.write_text(lists_snapshot, encoding="utf-8")
        raise
    finally:
        shutil.rmtree(snapshot, ignore_errors=True)

    state["applied"] = True
    return state


def self_test() -> None:
    releases = [
        {"tag_name": "1.78.3b3", "prerelease": True, "draft": False},
        {"tag_name": "1.78.2", "prerelease": False, "draft": False, "published_at": "2026-12-23T14:28:48Z"},
        {"tag_name": "1.78.0", "prerelease": False, "draft": False, "published_at": "2026-12-20T23:07:55Z"},
        {"tag_name": "npm_0.1.11", "prerelease": False, "draft": False},
    ]
    chosen = choose_latest_stable(releases)
    if chosen["version"] != "1.78.2":
        fail(f"self-test chose {chosen['version']} instead of 1.78.2")

    includes = parse_includes(
        "! Title: Example\n!#include filters-2027.txt\n!#include filters-2027.txt\n"
        "!#include filters-mobile.txt\n"
    )
    if includes != ["filters-2027.txt", "filters-mobile.txt"]:
        fail(f"self-test parsed includes incorrectly: {includes}")
    try:
        parse_includes("!#include ../secret.txt\n")
    except SyncError:
        pass
    else:
        fail("self-test accepted an unsafe include")

    original_token = os.environ.get("GH_TOKEN")
    try:
        os.environ["GH_TOKEN"] = "self-test-token"
        api = github_api_request(f"{UPSTREAM_API}/releases")
        if api.get_header("Authorization") != " ".join(("Bearer", "self-test-token")):
            fail("self-test GitHub API request was not authenticated")
        if "Authorization" in api.headers:
            fail("self-test token would follow a redirect")
        if github_api_request(UASSETS_FILTERS).get_header("Authorization"):
            fail("self-test sent the token to another host")
    finally:
        if original_token is None:
            del os.environ["GH_TOKEN"]
        else:
            os.environ["GH_TOKEN"] = original_token

    if extension_id_from_key(WHISTER_KEY) != EXPECTED_EXTENSION_ID:
        fail("self-test extension ID mismatch")

    vendor = parse_vendor(VENDOR_FILE.read_text(encoding="utf-8"))
    if vendor["version"] != (UBLOCK_DIR / "dist" / "version").read_text(encoding="utf-8").strip():
        fail("vendor version does not match dist/version")
    assert_markers(UBLOCK_DIR)
    if lists_out_of_date():
        fail("bundled Whister lists do not match ublock-filters/public/")

    with tempfile.TemporaryDirectory(prefix="whister-ublock-self-test-") as tmp:
        fake_public = Path(tmp) / "public"
        fake_tree = Path(tmp) / "tree"
        fake_public.mkdir()
        (fake_tree / "assets" / "whister").mkdir(parents=True)
        for name in LIST_FILES:
            (fake_public / name).write_text(f"{name}-new\n", encoding="utf-8")
            (fake_tree / "assets" / "whister" / name).write_text(
                f"{name}-old\n", encoding="utf-8"
            )
        global PUBLIC_DIR
        original_public = PUBLIC_DIR
        try:
            PUBLIC_DIR = fake_public
            if not copy_whister_lists(fake_tree):
                fail("self-test list copy reported no change")
            for name in LIST_FILES:
                copied = (fake_tree / "assets" / "whister" / name).read_text(
                    encoding="utf-8"
                )
                if copied != f"{name}-new\n":
                    fail("self-test list copy wrote the wrong bytes")
        finally:
            PUBLIC_DIR = original_public

        catalog = {
            "published": [{"path": "/filters/filters.txt"}],
            "includeFiles": [
                {
                    "path": f"/filters/old-{index}.txt",
                    "title": "old",
                    "includedBy": "/filters/filters.txt",
                    "source": UASSETS_FILTERS + f"old-{index}.txt",
                    "license": UASSETS_LICENSE,
                }
                for index in range(13)
            ],
        }

        def fake_fetch(url: str) -> str:
            if url.endswith("filters.txt"):
                return "!#include filters-2028.txt\n!#include extra.txt\n" + "".join(
                    f"!#include keep-{index}.txt\n" for index in range(11)
                )
            name = url.rsplit("/", 1)[-1]
            return f"! Title: Title for {name}\n"

        updated, changed = refresh_include_files(catalog, fetch=fake_fetch)
        if not changed:
            fail("self-test include refresh reported no change")
        paths = [entry["path"] for entry in updated["includeFiles"]]
        if "/filters/filters-2028.txt" not in paths or "/filters/extra.txt" not in paths:
            fail(f"self-test include refresh missed new files: {paths}")
        if updated["includeFiles"][0]["title"] != "Title for filters-2028.txt":
            fail("self-test include refresh did not read the Title header")

    print("sync_whister_ublock.py self-test passed.")


def write_output(path: str | None, payload: dict[str, Any]) -> None:
    text = json.dumps(payload, indent=2) + "\n"
    if path:
        Path(path).write_text(text, encoding="utf-8")
    sys.stdout.write(text)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("detect", "sync", "self-test"))
    parser.add_argument("--output", help="Write JSON results to this path")
    parser.add_argument("--lists-only", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    try:
        if args.command == "self-test":
            self_test()
            return 0
        if args.command == "detect":
            write_output(args.output, detect_state(lists_only=args.lists_only))
            return 0
        write_output(
            args.output,
            sync_tree(lists_only=args.lists_only, dry_run=args.dry_run),
        )
        return 0
    except SyncError as exc:
        print(f"sync_whister_ublock.py: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
