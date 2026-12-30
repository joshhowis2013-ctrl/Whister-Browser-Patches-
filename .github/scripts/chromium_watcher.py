#!/usr/bin/env python3
"""Watch Chromium releases and prepare Whister update issues / draft PRs.

Subcommands:
  detect     Read current pins, query Chromium Dash + Chrome Releases, write JSON.
  dry-run    Detect with live APIs and print the issue body. No GitHub writes.
  report     Open or update tracking issues and, when patches pass, a draft PR.
  parse-patch-log  Convert check-chromium-patches.ps1 output into JSON.
  self-test  Offline checks for version parsing, issue text, and pin bumping.
"""

from __future__ import annotations

import argparse
import html
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

VERSION_RE = re.compile(r"^\d+\.\d+\.\d+\.\d+$")
PIN_RE = re.compile(
    r'(?P<prefix>\$TargetChromiumVersion\s*=\s*"refs/tags/)(?P<version>\d+\.\d+\.\d+\.\d+)(?P<suffix>")'
)
CVE_RE = re.compile(r"CVE-\d{4}-\d+", re.IGNORECASE)
VERSION_FIND_RE = re.compile(r"\b\d+\.\d+\.\d+\.\d+\b")
ISSUE_MARKER_RE = re.compile(
    r"<!--\s*whister-chromium-watcher\s+version=(?P<version>\d+\.\d+\.\d+\.\d+)\s*-->"
)
USER_AGENT = "WhisterChromiumWatcher/1.0 (+https://github.com/joshhowis2013-ctrl/Whister-Browser-Patches-)"
DASH_RELEASES = "https://chromiumdash.appspot.com/fetch_releases"
CHROME_RELEASES_FEED = "https://chromereleases.googleblog.com/feeds/posts/default"
CHROMIUM_LOG = "https://chromium.googlesource.com/chromium/src/+log/{old}..{new}"
LABEL_UPDATE = "chromium-update"
LABEL_SECURITY = "security"
ATOM_NS = {"a": "http://www.w3.org/2005/Atom"}

# Whister channel -> Chromium Dash channels that can supply a newer build.
CHANNEL_SOURCES = {
    "stable": ("Stable", "Extended"),
    "beta": ("Beta", "Stable"),
}


class WatcherError(RuntimeError):
    pass


def repo_root() -> Path:
    env_root = os.environ.get("WHISTER_REPO_ROOT") or os.environ.get("GITHUB_WORKSPACE")
    if env_root:
        return Path(env_root).resolve()
    return Path(__file__).resolve().parents[2]


def extract_versions(text: str) -> list[str]:
    versions = set(VERSION_FIND_RE.findall(text))
    # Chrome notes often write Windows/Mac pairs as 160.0.8195.44/.45
    for match in re.finditer(r"\b(\d+\.\d+\.\d+\.)(\d+)/\.(?:\d+\.)?(\d+)\b", text):
        versions.add(match.group(1) + match.group(2))
        versions.add(match.group(1) + match.group(3))
    return sorted(versions, key=parse_version)


def parse_version(value: str) -> tuple[int, int, int, int]:
    if not VERSION_RE.match(value):
        raise WatcherError(f"Invalid Chromium version: {value!r}")
    parts = tuple(int(part) for part in value.split("."))
    return parts[0], parts[1], parts[2], parts[3]


def version_gt(left: str, right: str) -> bool:
    return parse_version(left) > parse_version(right)


def http_get(url: str, timeout: int = 45) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "*/*"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read()
    except urllib.error.URLError as exc:
        raise WatcherError(f"GET {url} failed: {exc}") from exc


def http_get_json(url: str) -> Any:
    payload = http_get(url)
    try:
        return json.loads(payload.decode("utf-8"))
    except json.JSONDecodeError as exc:
        raise WatcherError(f"Invalid JSON from {url}") from exc


def read_current_versions(root: Path) -> dict[str, str]:
    build_script = root / "update_and_build.ps1"
    text = build_script.read_text(encoding="utf-8")
    versions = [match.group("version") for match in PIN_RE.finditer(text)]
    if len(versions) != 2:
        raise WatcherError(
            f"Expected two Chromium pins in {build_script}, found {len(versions)}: {versions}"
        )
    # update_and_build.ps1 assigns stable first, then beta.
    return {"stable": versions[0], "beta": versions[1]}


def fetch_dash_releases(channel: str, platform: str = "Windows", num: int = 25) -> list[dict[str, Any]]:
    query = urllib.parse.urlencode(
        {"channel": channel, "platform": platform, "num": str(num)}
    )
    data = http_get_json(f"{DASH_RELEASES}?{query}")
    if not isinstance(data, list):
        raise WatcherError(f"Unexpected Chromium Dash payload for {channel}")
    releases = []
    for item in data:
        version = str(item.get("version") or "")
        if VERSION_RE.match(version):
            releases.append(item)
    return releases


def latest_release(releases: Iterable[dict[str, Any]]) -> dict[str, Any] | None:
    newest = None
    for release in releases:
        if newest is None or version_gt(str(release["version"]), str(newest["version"])):
            newest = release
    return newest


def strip_html(raw: str) -> str:
    text = re.sub(r"(?is)<(script|style).*?>.*?</\1>", " ", raw)
    text = re.sub(r"(?s)<[^>]+>", " ", text)
    text = html.unescape(text)
    return re.sub(r"\s+", " ", text).strip()


def fetch_chrome_release_posts(max_posts: int = 100) -> list[dict[str, Any]]:
    posts: list[dict[str, Any]] = []
    start = 1
    page_size = 25
    while len(posts) < max_posts:
        query = urllib.parse.urlencode(
            {"max-results": str(page_size), "start-index": str(start)}
        )
        root = ET.fromstring(http_get(f"{CHROME_RELEASES_FEED}?{query}"))
        entries = root.findall("a:entry", ATOM_NS)
        if not entries:
            break
        for entry in entries:
            title = (entry.findtext("a:title", default="", namespaces=ATOM_NS) or "").strip()
            published = entry.findtext("a:published", default="", namespaces=ATOM_NS) or ""
            link = ""
            for node in entry.findall("a:link", ATOM_NS):
                if node.get("rel") == "alternate" and node.get("href"):
                    link = node.get("href") or ""
                    break
            content = (
                entry.findtext("a:content", default="", namespaces=ATOM_NS)
                or entry.findtext("a:summary", default="", namespaces=ATOM_NS)
                or ""
            )
            text = strip_html(content)
            versions = extract_versions(f"{title} {text}")
            cves = sorted({cve.upper() for cve in CVE_RE.findall(text)})
            security = bool(
                cves
                or re.search(r"security fixes", text, re.IGNORECASE)
                or re.search(r"\bsecurity\b", title, re.IGNORECASE)
            )
            posts.append(
                {
                    "title": title,
                    "published": published,
                    "link": link.replace("http://", "https://"),
                    "text": text,
                    "versions": versions,
                    "cves": cves,
                    "security": security,
                    "desktop": "Desktop" in title,
                }
            )
            if len(posts) >= max_posts:
                break
        if len(entries) < page_size:
            break
        start += page_size
    return posts


def posts_for_upgrade(
    posts: list[dict[str, Any]], current: str, target: str
) -> list[dict[str, Any]]:
    matched = []
    for post in posts:
        if not post.get("desktop"):
            continue
        for version in post.get("versions") or []:
            if version_gt(version, current) and parse_version(version) <= parse_version(target):
                matched.append(post)
                break
            if version == target:
                matched.append(post)
                break
    # Deduplicate by link/title while preserving order.
    seen: set[str] = set()
    unique = []
    for post in matched:
        key = post.get("link") or post.get("title") or ""
        if key in seen:
            continue
        seen.add(key)
        unique.append(post)
    return unique


def release_notes_url(posts: list[dict[str, Any]], target: str, current: str) -> str:
    for post in posts:
        if target in (post.get("versions") or []) and post.get("link"):
            return str(post["link"])
    for post in posts:
        if post.get("link"):
            return str(post["link"])
    return CHROMIUM_LOG.format(old=current, new=target)


def security_summary(posts: list[dict[str, Any]]) -> dict[str, Any]:
    cves: list[str] = []
    notes = []
    security = False
    for post in posts:
        if post.get("security"):
            security = True
        for cve in post.get("cves") or []:
            if cve not in cves:
                cves.append(cve)
        if post.get("security") or post.get("cves"):
            notes.append(
                {
                    "title": post.get("title"),
                    "link": post.get("link"),
                    "cves": post.get("cves") or [],
                }
            )
    return {
        "security": security,
        "cves": cves,
        "notes": notes,
        "best_effort": True,
    }


@dataclass
class ChannelPlan:
    channel: str
    current: str
    target: str | None
    chromium_channel: str | None
    newer: bool
    security: dict[str, Any] = field(default_factory=dict)
    release_notes: str = ""
    matching_posts: list[dict[str, Any]] = field(default_factory=list)


def plan_channel(
    whister_channel: str,
    current: str,
    dash: dict[str, list[dict[str, Any]]],
    posts: list[dict[str, Any]],
) -> ChannelPlan:
    pool: list[dict[str, Any]] = []
    for source in CHANNEL_SOURCES[whister_channel]:
        pool.extend(dash.get(source) or [])
    newest = latest_release(pool)
    if newest is None:
        return ChannelPlan(
            channel=whister_channel,
            current=current,
            target=None,
            chromium_channel=None,
            newer=False,
        )
    target = str(newest["version"])
    newer = version_gt(target, current)
    matching = posts_for_upgrade(posts, current, target) if newer else []
    return ChannelPlan(
        channel=whister_channel,
        current=current,
        target=target if newer else current,
        chromium_channel=str(newest.get("channel") or ""),
        newer=newer,
        security=security_summary(matching) if newer else {"security": False, "cves": [], "notes": []},
        release_notes=release_notes_url(matching, target, current) if newer else "",
        matching_posts=[
            {
                "title": post.get("title"),
                "link": post.get("link"),
                "cves": post.get("cves") or [],
                "security": post.get("security"),
                "versions": post.get("versions") or [],
            }
            for post in matching
        ],
    )


def detect(root: Path) -> dict[str, Any]:
    current = read_current_versions(root)
    dash = {
        "Stable": fetch_dash_releases("Stable"),
        "Beta": fetch_dash_releases("Beta"),
        "Extended": fetch_dash_releases("Extended"),
    }
    latest = {
        channel: (latest_release(releases) or {}).get("version")
        for channel, releases in dash.items()
    }
    try:
        posts = fetch_chrome_release_posts()
        blog_error = None
    except (WatcherError, ET.ParseError) as exc:
        posts = []
        blog_error = str(exc)

    channels = [
        plan_channel(name, current[name], dash, posts).__dict__
        for name in ("stable", "beta")
    ]
    targets = []
    checks = []
    for plan in channels:
        if plan["newer"] and plan["target"]:
            checks.append(f"{plan['channel']}={plan['target']}")
            if plan["target"] not in targets:
                targets.append(plan["target"])

    return {
        "current": current,
        "latest": latest,
        "dash_samples": {
            channel: [item.get("version") for item in releases[:8]]
            for channel, releases in dash.items()
        },
        "channels": channels,
        "targets": targets,
        "checks": checks,
        "needs_update": bool(targets),
        "blog_error": blog_error,
        "blog_posts_scanned": len(posts),
    }


def _as_list(value: Any) -> list[Any]:
    if value is None:
        return []
    if isinstance(value, list):
        return value
    return [value]


def normalize_patch_result(result: dict[str, Any] | None) -> dict[str, Any] | None:
    if not result:
        return None
    patches = []
    for patch in _as_list(result.get("patches") or result.get("Patches")):
        patches.append(
            {
                "name": patch.get("name") or patch.get("Name"),
                "result": patch.get("result") or patch.get("Result"),
                "detail": patch.get("detail") or patch.get("Detail"),
            }
        )
    failed = [str(item) for item in _as_list(result.get("failed") or result.get("Failed"))]
    ok = result.get("ok")
    if ok is None:
        ok = result.get("Ok")
    return {"ok": bool(ok), "failed": failed, "patches": patches, "sha": result.get("sha") or result.get("Sha")}


def patch_table(result: dict[str, Any] | None) -> str:
    result = normalize_patch_result(result)
    if not result:
        return "_Patch check has not run yet._"
    rows = ["| Patch | Result |", "|---|---|"]
    for patch in result.get("patches") or []:
        name = patch.get("Name") or patch.get("name") or "?"
        status = (patch.get("Result") or patch.get("result") or "").lower()
        detail = patch.get("Detail") or patch.get("detail") or ""
        if status == "pass":
            label = "pass"
        elif status == "skipped":
            label = f"skipped ({detail})" if detail else "skipped"
        else:
            label = f"fail ({detail})" if detail else "fail"
        rows.append(f"| `{name}` | {label} |")
    failed = result.get("failed") or []
    if failed:
        rows.append("")
        rows.append("Failing patches: " + ", ".join(f"`{name}`" for name in failed))
    elif result.get("ok"):
        rows.append("")
        rows.append("All enabled patches applied cleanly in build order.")
    return "\n".join(rows)


def issue_title(target: str, security: bool) -> str:
    suffix = " (security)" if security else ""
    return f"Chromium {target} available{suffix}"


def issue_marker(target: str) -> str:
    return f"<!-- whister-chromium-watcher version={target} -->"


def render_issue_body(
    detection: dict[str, Any],
    target: str,
    patch_results: dict[str, Any] | None,
    log_url: str,
    token_source: str,
) -> str:
    channel_plans = [plan for plan in detection["channels"] if plan.get("target") == target and plan.get("newer")]
    security = any((plan.get("security") or {}).get("security") for plan in channel_plans)
    cves: list[str] = []
    notes = []
    for plan in channel_plans:
        for cve in (plan.get("security") or {}).get("cves") or []:
            if cve not in cves:
                cves.append(cve)
        notes.extend((plan.get("security") or {}).get("notes") or [])

    lines = [
        issue_marker(target),
        "",
        f"Chromium **{target}** is newer than the version Whister currently builds against.",
        "",
        "## Versions",
        "",
        "| Whister channel | Current pin | Target | Newer |",
        "|---|---|---|---|",
    ]
    for plan in detection["channels"]:
        lines.append(
            f"| {plan['channel']} | `{plan['current']}` | `{plan.get('target') or plan['current']}` | "
            f"{'yes' if plan.get('newer') and plan.get('target') == target else 'no'} |"
        )

    lines.extend(
        [
            "",
            "Latest Chromium Dash Windows versions:",
            "",
            f"- Stable: `{detection['latest'].get('Stable')}`",
            f"- Beta: `{detection['latest'].get('Beta')}`",
            f"- Extended: `{detection['latest'].get('Extended')}`",
            "",
            "## Release notes",
            "",
        ]
    )
    note_links = []
    for plan in channel_plans:
        if plan.get("release_notes") and plan["release_notes"] not in note_links:
            note_links.append(plan["release_notes"])
        current = plan["current"]
        log = CHROMIUM_LOG.format(old=current, new=target)
        if log not in note_links:
            note_links.append(log)
    if note_links:
        for link in note_links:
            lines.append(f"- {link}")
    else:
        lines.append("- No release-notes URL was found.")

    lines.extend(["", "## Security / CVE summary", ""])
    if detection.get("blog_error"):
        lines.append(
            f"Best-effort Chrome Releases scan failed: {detection['blog_error']}"
        )
    elif security:
        lines.append("This update looks like a security release based on the Chrome Releases blog.")
    else:
        lines.append(
            "No desktop Chrome Releases post for this upgrade mentioned security fixes or CVEs. "
            "This check is best effort."
        )
    if cves:
        preview = ", ".join(cves[:40])
        extra = f" (+{len(cves) - 40} more)" if len(cves) > 40 else ""
        lines.append("")
        lines.append(f"CVEs mentioned: {preview}{extra}")
    if notes:
        lines.append("")
        for note in notes:
            title = note.get("title") or "Chrome Releases"
            link = note.get("link") or ""
            count = len(note.get("cves") or [])
            lines.append(f"- [{title}]({link}) — {count} CVE(s)" if link else f"- {title} — {count} CVE(s)")

    result = None
    if patch_results:
        channel_results = patch_results.get("channels") or {}
        for plan in channel_plans:
            if plan.get("channel") in channel_results:
                result = normalize_patch_result(channel_results[plan["channel"]])
                break
        if result is None:
            result = normalize_patch_result(
                patch_results.get(target) or (patch_results.get("results") or {}).get(target)
            )
    lines.extend(["", "## Patch check", ""])
    if log_url:
        lines.append(f"Log: {log_url}")
        lines.append("")
    lines.append(patch_table(result))

    pending = (not result) or any(
        (patch.get("name") == "(dry-run)") for patch in (result.get("patches") or [])
    )
    if pending:
        lines.extend(
            [
                "",
                "The patch check has not produced a final result yet. A draft PR is opened only after every enabled patch applies.",
            ]
        )
    elif result.get("ok"):
        lines.extend(
            [
                "",
                "All patches applied cleanly, so the watcher opens a draft PR that only bumps the version pins.",
            ]
        )
    else:
        lines.extend(
            [
                "",
                "Patches did not apply cleanly, so no version-bump PR was opened.",
            ]
        )

    if token_source == "github_token":
        lines.extend(
            [
                "",
                "> Note: this run used `GITHUB_TOKEN` because the `whister-releases` GitHub App secrets were not available. "
                "Pull requests created with `GITHUB_TOKEN` do not automatically trigger CI.",
            ]
        )

    lines.extend(
        [
            "",
            "This issue is maintained by the Chromium version watcher. Reruns update this issue instead of opening a duplicate.",
        ]
    )
    return "\n".join(lines) + "\n"


def github_request(
    method: str,
    path: str,
    token: str,
    body: dict[str, Any] | None = None,
    expected: tuple[int, ...] = (200, 201),
) -> Any:
    url = path if path.startswith("https://") else f"https://api.github.com{path}"
    data = None if body is None else json.dumps(body).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            payload = response.read()
            if response.status not in expected and not (200 <= response.status < 300):
                raise WatcherError(f"{method} {path} returned {response.status}")
            if not payload:
                return None
            return json.loads(payload.decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")
        raise WatcherError(f"{method} {path} failed: HTTP {exc.code}: {detail}") from exc


def ensure_label(repo: str, token: str, name: str, color: str, description: str) -> None:
    try:
        github_request("GET", f"/repos/{repo}/labels/{urllib.parse.quote(name)}", token)
        return
    except WatcherError as exc:
        if "HTTP 404" not in str(exc):
            raise
    github_request(
        "POST",
        f"/repos/{repo}/labels",
        token,
        {"name": name, "color": color, "description": description},
        expected=(200, 201),
    )


def list_open_update_issues(repo: str, token: str) -> list[dict[str, Any]]:
    issues: list[dict[str, Any]] = []
    page = 1
    while True:
        batch = github_request(
            "GET",
            f"/repos/{repo}/issues?labels={LABEL_UPDATE}&state=open&per_page=100&page={page}",
            token,
        )
        if not batch:
            break
        issues.extend(item for item in batch if "pull_request" not in item)
        if len(batch) < 100:
            break
        page += 1
    return issues


def issue_version(issue: dict[str, Any]) -> str | None:
    body = issue.get("body") or ""
    match = ISSUE_MARKER_RE.search(body)
    if match:
        return match.group("version")
    title = issue.get("title") or ""
    found = VERSION_FIND_RE.search(title)
    return found.group(0) if found else None


def upsert_issue(
    repo: str,
    token: str,
    title: str,
    body: str,
    labels: list[str],
    target: str,
) -> dict[str, Any]:
    existing = None
    for issue in list_open_update_issues(repo, token):
        if issue_version(issue) == target:
            existing = issue
            break
    if existing:
        return github_request(
            "PATCH",
            f"/repos/{repo}/issues/{existing['number']}",
            token,
            {"title": title, "body": body, "labels": labels, "state": "open"},
        )
    return github_request(
        "POST",
        f"/repos/{repo}/issues",
        token,
        {"title": title, "body": body, "labels": labels},
    )


def close_superseded_issues(
    repo: str,
    token: str,
    active_targets: set[str],
    current_versions: Iterable[str],
) -> list[int]:
    closed = []
    current_max = max(parse_version(version) for version in current_versions)
    for issue in list_open_update_issues(repo, token):
        version = issue_version(issue)
        if not version:
            continue
        if version in active_targets:
            continue
        # Close older tracking issues once a newer target exists or the pin caught up.
        if parse_version(version) <= current_max or (
            active_targets and parse_version(version) < max(parse_version(item) for item in active_targets)
        ):
            github_request(
                "PATCH",
                f"/repos/{repo}/issues/{issue['number']}",
                token,
                {
                    "state": "closed",
                    "state_reason": "completed",
                },
            )
            github_request(
                "POST",
                f"/repos/{repo}/issues/{issue['number']}/comments",
                token,
                {
                    "body": (
                        "Closing this Chromium update issue because a newer tracked version "
                        "superseded it, or Whister already moved past this pin."
                    )
                },
            )
            closed.append(int(issue["number"]))
    return closed


def bump_version_pins(root: Path, channel_targets: dict[str, str]) -> bool:
    path = root / "update_and_build.ps1"
    text = path.read_text(encoding="utf-8")
    current = read_current_versions(root)
    updated = text
    changed = False
    for channel, new_version in channel_targets.items():
        old = current[channel]
        if old == new_version:
            continue
        needle = f'$TargetChromiumVersion = "refs/tags/{old}"'
        replacement = f'$TargetChromiumVersion = "refs/tags/{new_version}"'
        if needle not in updated:
            raise WatcherError(f"Could not find {channel} pin {old} in update_and_build.ps1")
        updated = updated.replace(needle, replacement, 1)
        changed = True
    if changed:
        path.write_text(updated, encoding="utf-8")
    return changed


def find_open_bump_pr(repo: str, token: str, branch: str) -> dict[str, Any] | None:
    owner = repo.split("/", 1)[0]
    pulls = github_request(
        "GET",
        f"/repos/{repo}/pulls?state=open&head={urllib.parse.quote(owner + ':' + branch)}",
        token,
    )
    return pulls[0] if pulls else None


def report(args: argparse.Namespace) -> int:
    root = repo_root()
    detection = json.loads(Path(args.detection).read_text(encoding="utf-8-sig"))
    patch_results = {}
    if args.patch_results and Path(args.patch_results).exists():
        patch_results = json.loads(Path(args.patch_results).read_text(encoding="utf-8-sig"))

    dry_run = args.dry_run or os.environ.get("WHISTER_WATCHER_DRY_RUN") == "1"
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
    repo = os.environ.get("GITHUB_REPOSITORY") or args.repo
    log_url = args.log_url or os.environ.get("WHISTER_WATCHER_LOG_URL") or ""
    token_source = os.environ.get("WHISTER_WATCHER_TOKEN_SOURCE") or "github_token"

    print(json.dumps({"current": detection["current"], "latest": detection["latest"], "targets": detection["targets"]}, indent=2))

    if not detection.get("needs_update"):
        print("Whister is already on the newest Chromium versions for the tracked channels.")
        if dry_run:
            return 0
        if not token or not repo:
            raise WatcherError("GITHUB_REPOSITORY and GH_TOKEN are required to close superseded issues")
        closed = close_superseded_issues(repo, token, set(), detection["current"].values())
        if closed:
            print("Closed superseded issues:", ", ".join(f"#{n}" for n in closed))
        return 0

    bodies = {}
    for target in detection["targets"]:
        bodies[target] = render_issue_body(detection, target, patch_results, log_url, token_source)
        print(f"\n===== Issue body for {target} =====\n")
        print(bodies[target])

    if dry_run:
        print("Dry run: no issues or pull requests were created.")
        return 0

    if not token or not repo:
        raise WatcherError("GITHUB_REPOSITORY and GH_TOKEN are required unless --dry-run is set")

    ensure_label(repo, token, LABEL_UPDATE, "1d76db", "Automated Chromium version update tracking")
    ensure_label(repo, token, LABEL_SECURITY, "b60205", "Security-relevant Chromium update")

    opened = {}
    for target in detection["targets"]:
        plans = [plan for plan in detection["channels"] if plan.get("newer") and plan.get("target") == target]
        security = any((plan.get("security") or {}).get("security") for plan in plans)
        labels = [LABEL_UPDATE] + ([LABEL_SECURITY] if security else [])
        issue = upsert_issue(
            repo,
            token,
            issue_title(target, security),
            bodies[target],
            labels,
            target,
        )
        opened[target] = issue
        print(f"Tracking issue for {target}: {issue.get('html_url')}")

    Path(args.output or "watcher-report.json").write_text(
        json.dumps(
            {
                "issues": {
                    target: {"number": issue.get("number"), "url": issue.get("html_url")}
                    for target, issue in opened.items()
                }
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )

    close_superseded_issues(
        repo,
        token,
        set(detection["targets"]),
        detection["current"].values(),
    )

    # Open a draft PR only for channels whose patch check passed.
    bump_channels: dict[str, str] = {}
    for plan in detection["channels"]:
        if not plan.get("newer"):
            continue
        channel_results = patch_results.get("channels") or {}
        result = normalize_patch_result(
            channel_results.get(plan["channel"])
            or (patch_results.get("results") or patch_results).get(plan["target"])
        )
        if result and result.get("ok"):
            bump_channels[plan["channel"]] = plan["target"]

    if not bump_channels:
        print("No draft PR: patches did not apply cleanly for any newer target.")
        return 0

    if not args.prepare_branch:
        print("Patch checks passed; branch preparation was not requested in this step.")
        return 0

    changed = bump_version_pins(root, bump_channels)
    summary = {
        "bump_channels": bump_channels,
        "changed": changed,
        "issues": {target: issue.get("html_url") for target, issue in opened.items()},
    }
    Path(args.output or "watcher-report.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2))
    return 0


def write_github_output(values: dict[str, str]) -> None:
    output = os.environ.get("GITHUB_OUTPUT")
    if not output:
        return
    with open(output, "a", encoding="utf-8") as handle:
        for key, value in values.items():
            if "\n" in value:
                handle.write(f"{key}<<EOF\n{value}\nEOF\n")
            else:
                handle.write(f"{key}={value}\n")


def cmd_detect(args: argparse.Namespace) -> int:
    detection = detect(repo_root())
    output = Path(args.output)
    output.write_text(json.dumps(detection, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(detection, indent=2))
    write_github_output(
        {
            "needs_update": "true" if detection["needs_update"] else "false",
            "targets": ",".join(detection["targets"]),
            "checks": ",".join(detection.get("checks") or []),
            "matrix": json.dumps(
                {
                    "include": [
                        {"channel": plan["channel"], "target": plan["target"]}
                        for plan in detection["channels"]
                        if plan.get("newer") and plan.get("target")
                    ]
                },
                separators=(",", ":"),
            ),
            "stable_current": detection["current"]["stable"],
            "beta_current": detection["current"]["beta"],
            "stable_latest": str(detection["latest"].get("Stable") or ""),
            "beta_latest": str(detection["latest"].get("Beta") or ""),
            "extended_latest": str(detection["latest"].get("Extended") or ""),
        }
    )
    return 0


def cmd_dry_run(args: argparse.Namespace) -> int:
    detection = detect(repo_root())
    print("=== Current pins ===")
    print(json.dumps(detection["current"], indent=2))
    print("=== Latest Chromium Dash versions ===")
    print(json.dumps(detection["latest"], indent=2))
    print("=== Channel plan ===")
    for plan in detection["channels"]:
        print(
            f"{plan['channel']}: {plan['current']} -> {plan.get('target')} "
            f"(newer={plan.get('newer')}, chromium_channel={plan.get('chromium_channel')}, "
            f"security={bool((plan.get('security') or {}).get('security'))})"
        )
    print("=== What the watcher would do ===")
    if not detection["needs_update"]:
        print("No newer Chromium version; no issue or PR.")
        return 0
    print("Would run the existing patch check against: " + ", ".join(detection["targets"]))
    print("Would open or update one tracking issue per target version.")
    print("Would open a draft version-bump PR only if every enabled patch applies.")
    fake_results = {
        "results": {
            target: {
                "ok": None,
                "failed": [],
                "patches": [
                    {
                        "name": "(dry-run)",
                        "result": "skipped",
                        "detail": "patch check not run in dry-run",
                    }
                ],
            }
            for target in detection["targets"]
        }
    }
    for target in detection["targets"]:
        print(f"\n===== Issue title: {issue_title(target, any((p.get('security') or {}).get('security') for p in detection['channels'] if p.get('target')==target))} =====")
        print(render_issue_body(detection, target, fake_results, args.log_url or "(dry-run log)", "dry-run"))
    if args.output:
        Path(args.output).write_text(json.dumps(detection, indent=2) + "\n", encoding="utf-8")
    return 0


SUMMARY_ROW_RE = re.compile(
    r"^\|\s*(?P<name>[^|]+?)\s*\|\s*(?P<result>[^|]+?)\s*\|$"
)


def _strip_actions_prefix(line: str) -> str:
    line = line.strip()
    line = re.sub(r"^##\[(?:error|warning|group|endgroup)\]\s*", "", line)
    return line.strip()


def parse_patch_check_output(
    ref: str,
    log_text: str,
    summary_text: str = "",
    exit_code: int = 0,
    channel: str = "",
) -> dict[str, Any]:
    """Turn check-chromium-patches.ps1 output into the watcher's JSON report."""
    patches: list[dict[str, str]] = []
    source = summary_text or log_text
    for raw_line in source.splitlines():
        line = _strip_actions_prefix(raw_line)
        match = SUMMARY_ROW_RE.match(line)
        if not match:
            continue
        name = match.group("name").strip().strip("`")
        result = match.group("result").strip()
        if name.lower() in {"patch", "---"} or set(name) <= {"-"}:
            continue
        lowered = result.lower()
        if "skip" in lowered:
            status = "skipped"
            detail = "deferred" if "defer" in lowered else result
        elif "fail" in lowered or "❌" in result or "error:" in lowered:
            status = "fail"
            detail = re.sub(r"^[❌x]\s*", "", result).strip() or "git apply failed"
        elif "apply" in lowered or "✅" in result or lowered == "pass":
            status = "pass"
            detail = "applies"
        else:
            continue
        patches.append({"name": name, "result": status, "detail": detail})

    if not patches:
        current = None
        seen: set[str] = set()

        def mark_pass(name: str | None) -> None:
            if not name or name in seen:
                return
            patches.append({"name": name, "result": "pass", "detail": "applies"})
            seen.add(name)

        for raw_line in log_text.splitlines():
            line = _strip_actions_prefix(raw_line)
            started = re.match(r"^(?:Checking|Applying) (?P<name>\S+\.patch)\b", line)
            if started:
                mark_pass(current)
                current = started.group("name")
                continue
            skipped = re.match(r"^Skipping deferred patch: (?P<name>\S+\.patch)", line)
            if skipped:
                mark_pass(current)
                current = None
                name = skipped.group("name")
                if name not in seen:
                    patches.append({"name": name, "result": "skipped", "detail": "deferred"})
                    seen.add(name)
                continue
            if current and (
                "Patch no longer applies" in line
                or "Patch series no longer applies" in line
                or line.startswith("error:")
            ):
                if current not in seen:
                    patches.append({"name": current, "result": "fail", "detail": line})
                    seen.add(current)
                current = None
        if current and "All enabled patches apply." in log_text:
            mark_pass(current)

    failed = [item["name"] for item in patches if item["result"] == "fail"]
    fail_line = re.search(
        r"Patch check failed for: (?P<names>.+)",
        log_text + "\n" + summary_text,
    )
    if fail_line:
        for name in [part.strip() for part in fail_line.group("names").split(",") if part.strip()]:
            if name not in failed:
                failed.append(name)
            if not any(item["name"] == name for item in patches):
                patches.append({"name": name, "result": "fail", "detail": "git apply failed"})

    sha_match = re.search(r"Checked out Chromium \S+ at (?P<sha>[0-9a-f]{7,40})", log_text)
    combined = log_text + "\n" + summary_text
    ok = (not failed) and (
        "All enabled patches apply." in combined
        or (exit_code == 0 and bool(patches) and all(item["result"] != "fail" for item in patches))
    )
    if failed:
        ok = False
    if exit_code != 0 and not failed and not patches:
        failed = ["(patch check)"]
        patches.append(
            {
                "name": "(patch check)",
                "result": "fail",
                "detail": "check-chromium-patches.ps1 exited before writing a patch table",
            }
        )
        ok = False

    return {
        "ref": ref,
        "sha": sha_match.group("sha") if sha_match else "",
        "channel": channel,
        "ok": bool(ok),
        "failed": failed,
        "patches": patches,
    }


def read_text_file(path: str | Path) -> str:
    data = Path(path).read_bytes()
    if data.startswith(b"\xff\xfe") or data.startswith(b"\xfe\xff"):
        return data.decode("utf-16")
    return data.decode("utf-8-sig", errors="replace")


def cmd_parse_patch_log(args: argparse.Namespace) -> int:
    log_text = read_text_file(args.log) if args.log else ""
    summary_text = read_text_file(args.summary) if args.summary and Path(args.summary).exists() else ""
    result = parse_patch_check_output(
        ref=args.ref,
        log_text=log_text,
        summary_text=summary_text,
        exit_code=args.exit_code,
        channel=args.channel,
    )
    Path(args.output).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"ok": result["ok"], "failed": result["failed"], "patches": len(result["patches"])}, indent=2))
    return 0


def cmd_combine_patch_results(args: argparse.Namespace) -> int:
    combined: dict[str, Any] = {"results": {}, "channels": {}}
    for path in args.inputs:
        data = json.loads(Path(path).read_text(encoding="utf-8-sig"))
        channel = data.get("channel") or ""
        ref = data.get("ref") or ""
        if channel:
            combined["channels"][channel] = data
        if ref:
            existing = combined["results"].get(ref)
            if existing and not data.get("ok"):
                existing["ok"] = False
                for name in data.get("failed") or []:
                    if name not in existing["failed"]:
                        existing["failed"].append(name)
            elif not existing:
                combined["results"][ref] = data
    Path(args.output).write_text(json.dumps(combined, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"channels": list(combined["channels"]), "results": list(combined["results"])}, indent=2))
    return 0


def cmd_self_test(_: argparse.Namespace) -> int:
    assert parse_version("160.0.8171.0") < parse_version("160.0.8195.45")
    assert parse_version("160.0.8195.45") < parse_version("161.0.8219.4")
    assert version_gt("161.0.8219.4", "160.0.8171.0")
    title = issue_title("161.0.8219.4", True)
    assert title == "Chromium 161.0.8219.4 available (security)"
    detection = {
        "current": {"stable": "158.0.8127.37", "beta": "160.0.8171.0"},
        "latest": {"Stable": "160.0.8195.45", "Beta": "161.0.8219.4", "Extended": "156.0.8078.159"},
        "channels": [
            {
                "channel": "stable",
                "current": "158.0.8127.37",
                "target": "160.0.8195.45",
                "newer": True,
                "security": {"security": True, "cves": ["CVE-2026-1"], "notes": []},
                "release_notes": "https://chromereleases.googleblog.com/example",
            },
            {
                "channel": "beta",
                "current": "160.0.8171.0",
                "target": "161.0.8219.4",
                "newer": True,
                "security": {"security": False, "cves": [], "notes": []},
                "release_notes": "https://chromereleases.googleblog.com/beta",
            },
        ],
        "targets": ["160.0.8195.45", "161.0.8219.4"],
        "blog_error": None,
    }
    body = render_issue_body(
        detection,
        "161.0.8219.4",
        {
            "results": {
                "161.0.8219.4": {
                    "ok": False,
                    "failed": ["whister_ubo.patch"],
                    "patches": [
                        {"name": "whister_ubo.patch", "result": "fail", "detail": "does not apply"}
                    ],
                }
            }
        },
        "https://github.com/example/actions/runs/1",
        "github_token",
    )
    assert "whister-chromium-watcher version=161.0.8219.4" in body
    assert "whister_ubo.patch" in body
    assert "GITHUB_TOKEN" in body
    root = repo_root()
    current = read_current_versions(root)
    assert VERSION_RE.match(current["stable"])
    assert VERSION_RE.match(current["beta"])

    master_summary = """
## Patch check vs Chromium `160.0.8195.45` @ `c939902b6d`

| Patch | Result |
|---|---|
| custom_omnibox_placeholder.patch | ✅ applies |
| disable_telemetry.patch | skipped (deferred) |
| whister_ubo.patch | ❌ error: patch does not apply |
"""
    parsed = parse_patch_check_output(
        "160.0.8195.45",
        "Checked out Chromium 160.0.8195.45 at c939902b6dafdbe4085a31c5703569f2efd56588\n"
        "Patch check failed for: whister_ubo.patch\n",
        master_summary,
        exit_code=1,
        channel="stable",
    )
    assert parsed["ok"] is False
    assert parsed["failed"] == ["whister_ubo.patch"]
    assert any(item["name"] == "disable_telemetry.patch" and item["result"] == "skipped" for item in parsed["patches"])

    fixture = Path(__file__).resolve().parent / "testdata" / "patch-check-stable-160.0.8195.45.log"
    real = parse_patch_check_output(
        "160.0.8195.45",
        fixture.read_text(encoding="utf-8"),
        "",
        exit_code=1,
        channel="stable",
    )
    assert real["ok"] is False
    assert real["failed"] == ["degoogle_missing_api_keys_infobar.patch"]
    assert real["sha"] == "c939902b6dafdbe4085a31c5703569f2efd56588"
    assert any(
        item["name"] == "custom_omnibox_placeholder.patch" and item["result"] == "pass"
        for item in real["patches"]
    )
    assert any(
        item["name"] == "degoogle_missing_api_keys_infobar.patch" and item["result"] == "fail"
        for item in real["patches"]
    )
    assert any(
        item["name"] == "disable_telemetry.patch" and item["result"] == "skipped"
        for item in real["patches"]
    )

    sequential_summary = """
| Patch | Result |
|---|---|
| custom_omnibox_placeholder.patch | ✅ applied in series |
| whister_ubo.patch | ✅ applied in series |
| disable_telemetry.patch | skipped (deferred) |
"""
    parsed_ok = parse_patch_check_output(
        "161.0.8219.4",
        "Checked out Chromium 161.0.8219.4 at 3dacba2955826493d51e29f0f3ef29a9812225af\n"
        "All enabled patches apply.\n",
        sequential_summary,
        exit_code=0,
        channel="beta",
    )
    assert parsed_ok["ok"] is True
    assert parsed_ok["failed"] == []
    print("self-test passed")
    print(json.dumps(current, indent=2))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    detect_parser = sub.add_parser("detect")
    detect_parser.add_argument("--output", default="chromium-watcher-detect.json")
    detect_parser.set_defaults(func=cmd_detect)

    dry_parser = sub.add_parser("dry-run")
    dry_parser.add_argument("--output", default="")
    dry_parser.add_argument("--log-url", default="")
    dry_parser.set_defaults(func=cmd_dry_run)

    report_parser = sub.add_parser("report")
    report_parser.add_argument("--detection", required=True)
    report_parser.add_argument("--patch-results", default="")
    report_parser.add_argument("--log-url", default="")
    report_parser.add_argument("--repo", default="")
    report_parser.add_argument("--output", default="watcher-report.json")
    report_parser.add_argument("--dry-run", action="store_true")
    report_parser.add_argument("--prepare-branch", action="store_true")
    report_parser.set_defaults(func=report)

    test_parser = sub.add_parser("self-test")
    test_parser.set_defaults(func=cmd_self_test)

    bump_parser = sub.add_parser("bump")
    bump_parser.add_argument("--channels-json", required=True, help="JSON object of channel -> version")
    bump_parser.set_defaults(func=cmd_bump)

    parse_parser = sub.add_parser("parse-patch-log")
    parse_parser.add_argument("--ref", required=True)
    parse_parser.add_argument("--channel", default="")
    parse_parser.add_argument("--log", required=True)
    parse_parser.add_argument("--summary", default="")
    parse_parser.add_argument("--exit-code", type=int, default=0)
    parse_parser.add_argument("--output", required=True)
    parse_parser.set_defaults(func=cmd_parse_patch_log)

    combine_parser = sub.add_parser("combine-patch-results")
    combine_parser.add_argument("--output", default="patch-results.json")
    combine_parser.add_argument("inputs", nargs="+")
    combine_parser.set_defaults(func=cmd_combine_patch_results)
    return parser


def cmd_bump(args: argparse.Namespace) -> int:
    mapping = json.loads(Path(args.channels_json).read_text(encoding="utf-8-sig"))
    if not isinstance(mapping, dict) or not mapping:
        raise WatcherError("bump requires a non-empty channel-to-version object")
    for channel, version in mapping.items():
        if channel not in ("stable", "beta"):
            raise WatcherError(f"Unknown channel {channel}")
        parse_version(str(version))
    changed = bump_version_pins(repo_root(), {str(k): str(v) for k, v in mapping.items()})
    print("updated" if changed else "unchanged")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except WatcherError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
