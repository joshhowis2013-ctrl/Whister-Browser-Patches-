#!/usr/bin/env python3
"""Validate Whister uBlock filter lists and the hostable Worker folder."""

from __future__ import annotations

import json
import pathlib
import re
import sys

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
WORKER_DIR = REPO_ROOT / "ublock-filters"
PUBLIC_DIR = WORKER_DIR / "public"
BUNDLED_DIR = REPO_ROOT / "third_party" / "uBlockOrigin" / "assets" / "whister"
ASSETS_JSON = REPO_ROOT / "third_party" / "uBlockOrigin" / "assets" / "assets.json"
ASSETS_JS = REPO_ROOT / "third_party" / "uBlockOrigin" / "src" / "js" / "assets.js"
STORAGE_JS = REPO_ROOT / "third_party" / "uBlockOrigin" / "src" / "js" / "storage.js"
LIST_FILES = ("cookie-notices.txt", "browser-nags.txt")
REQUIRED_HEADERS = ("Title", "Expires", "Version", "Homepage")
ALLOWED_PUBLIC_FILES = {"_headers", ".assetsignore", *LIST_FILES}
WORKER_FILES = ("index.js", "lists.json", "wrangler.jsonc", "README.md")
SAFE_MIRROR_PATH = re.compile(
    r"^/(filters|thirdparties)/[A-Za-z0-9][A-Za-z0-9._-]*\.txt$"
)
ALLOWED_UPSTREAM_PREFIXES = (
    "https://ublockorigin.github.io/uAssets/filters/",
    "https://ublockorigin.github.io/uAssets/thirdparties/",
    "https://malware-filter.gitlab.io/urlhaus-filter/",
    "https://malware-filter.gitlab.io/phishing-filter/",
    "https://pgl.yoyo.org/adservers/serverlist.php?",
)
REQUIRED_MIRROR_LISTS = (
    "ublock-annoyances",
    "easylist-annoyances",
    "easylist-newsletters",
    "easylist-notifications",
    "fanboy-ai-suggestions",
    "adguard-spyware-url",
)
FORBIDDEN_DEFAULT_LISTS = (
    "ublock-experimental",
    "fanboy-social",
    "adguard-social",
    "easylist-chat",
    "fanboy-thirdparty_social",
    "dpollock-0",
)
WHISTER_HOST = re.compile(r"whisterbrowser\.com", re.IGNORECASE)
HEADER_RE = re.compile(r"^!\s*([A-Za-z][A-Za-z0-9_-]*):\s*(.+?)\s*$")
EXPECTED_RESPONSE_HEADERS = (
    "Content-Type: text/plain; charset=utf-8",
    "Cache-Control: public, max-age=3600, must-revalidate",
    "X-Content-Type-Options: nosniff",
    "Access-Control-Allow-Origin: *",
)
GITHUB_FALLBACK = (
    "https://raw.githubusercontent.com/joshhowis2013-ctrl/"
    "Whister-Browser-Patches-/master/ublock-filters/public/{name}"
)


def fail(message: str) -> None:
    raise SystemExit(message)


def parse_headers(path: pathlib.Path, text: str) -> dict[str, str]:
    headers: dict[str, str] = {}
    for line in text.splitlines():
        if not line.startswith("!"):
            if line.strip():
                break
            continue
        match = HEADER_RE.match(line)
        if match:
            headers[match.group(1)] = match.group(2)
    missing = [name for name in REQUIRED_HEADERS if name not in headers]
    if missing:
        fail(f"{path}: missing headers: {', '.join(missing)}")
    if headers["Homepage"] != "https://ublock-filters.whisterbrowser.com/":
        fail(f"{path}: Homepage must be https://ublock-filters.whisterbrowser.com/")
    if not headers["Title"].startswith("Whister filters"):
        fail(f"{path}: Title must start with 'Whister filters'")
    if "License" in headers:
        fail(f"{path}: omit the License header; this repository has no license file")
    return headers


REJECTED_SELECTORS = (
    "get-chrome-banner",
    "switch-to-chrome",
    "data-browser-nag",
    "outdated-browser",
    "browser-outdated",
    "browser-update-notice",
)
EXACT_ATTR = re.compile(r"\[(?:class|id)=\"[^\"]+\"\]")
UNLOCK_RULE = re.compile(
    r"^\*##(?:html|body)(?::has\([^)]+\)|\.[A-Za-z0-9_-]+(?: \*)?):style\([^)]+\)$"
)


def preceding_source_comment(lines: list[str], index: int) -> bool:
    cursor = index - 1
    while cursor >= 0 and (not lines[cursor].strip() or not lines[cursor].strip().startswith("!")):
        cursor -= 1
    while cursor >= 0 and lines[cursor].strip().startswith("!"):
        if "Source:" in lines[cursor]:
            return True
        cursor -= 1
    return False


def validate_rules(path: pathlib.Path, text: str) -> int:
    rule_count = 0
    lines = text.splitlines()
    for number, raw in enumerate(lines, start=1):
        line = raw.strip()
        if not line or line.startswith("!"):
            continue
        if not preceding_source_comment(lines, number - 1):
            fail(f"{path}:{number}: each rule needs a preceding Source comment")
        if WHISTER_HOST.search(line):
            fail(f"{path}:{number}: rules must not mention whisterbrowser.com")
        if line.startswith("@@"):
            fail(f"{path}:{number}: exception rules are not used in these lists")
        if not (line.startswith("##") or line.startswith("###") or line.startswith("*##")):
            fail(f"{path}:{number}: expected a cosmetic filter, got: {line}")
        if EXACT_ATTR.search(line):
            fail(f"{path}:{number}: use #id or .class instead of an exact attribute match: {line}")
        if any(token in line for token in REJECTED_SELECTORS):
            fail(f"{path}:{number}: unverified selector is not allowed: {line}")
        if ":style(" in line:
            if not UNLOCK_RULE.match(line):
                fail(f"{path}:{number}: unlock rules must be scoped *## html/body style filters: {line}")
        elif "*" in line or "||" in line or "$script" in line or "$document" in line:
            fail(f"{path}:{number}: broad or network rules are not allowed: {line}")
        rule_count += 1
        saw_source = False
    minimum = 3 if path.name == "browser-nags.txt" else 5
    if rule_count < minimum:
        fail(f"{path}: expected at least {minimum} verified rules")
    return rule_count


def validate_worker_layout() -> None:
    wrangler_path = WORKER_DIR / "wrangler.jsonc"
    if not wrangler_path.is_file():
        fail("ublock-filters/wrangler.jsonc is missing")
    config = json.loads(wrangler_path.read_text(encoding="utf-8"))
    if config.get("name") != "ublock-filters":
        fail("wrangler.jsonc name must be ublock-filters")
    if config.get("main") != "./index.js":
        fail("wrangler.jsonc main must be ./index.js")
    if config.get("workers_dev") is not False or config.get("preview_urls") is not False:
        fail("wrangler.jsonc must disable workers.dev and preview URLs")
    routes = config.get("routes") or []
    if routes != [{"pattern": "ublock-filters.whisterbrowser.com", "custom_domain": True}]:
        fail("wrangler.jsonc must use the ublock-filters.whisterbrowser.com custom domain")
    assets = config.get("assets") or {}
    if (
        assets.get("directory") != "./public/"
        or assets.get("not_found_handling") != "none"
        or assets.get("binding") != "ASSETS"
    ):
        fail(
            "wrangler.jsonc assets must use ./public/, ASSETS, and not_found_handling none"
        )

    for name in WORKER_FILES:
        if not (WORKER_DIR / name).is_file():
            fail(f"Missing Worker file: ublock-filters/{name}")

    public_files = {path.name for path in PUBLIC_DIR.iterdir() if path.is_file()}
    extra = public_files - ALLOWED_PUBLIC_FILES
    missing = ALLOWED_PUBLIC_FILES - public_files
    if extra:
        fail(f"Unexpected public files: {', '.join(sorted(extra))}")
    if missing:
        fail(f"Missing public files: {', '.join(sorted(missing))}")

    headers_text = (PUBLIC_DIR / "_headers").read_text(encoding="utf-8")
    if not headers_text.startswith("/*\n"):
        fail("_headers must apply to /*")
    for header in EXPECTED_RESPONSE_HEADERS:
        if header not in headers_text:
            fail(f"_headers is missing: {header}")

    ignore_text = (PUBLIC_DIR / ".assetsignore").read_text(encoding="utf-8").strip()
    if ignore_text != ".*":
        fail(".assetsignore must contain only .*")


def resolve_upstream(pathname: str, catalog: dict) -> str | None:
    if ".." in pathname or "//" in pathname:
        return None
    files = catalog.get("files") or {}
    if pathname in files:
        return files[pathname]
    match = SAFE_MIRROR_PATH.match(pathname)
    if not match:
        return None
    directory = (catalog.get("directories") or {}).get(match.group(1))
    if not directory:
        return None
    return directory + pathname.rsplit("/", 1)[-1]


def validate_mirror_catalog() -> None:
    catalog_path = WORKER_DIR / "lists.json"
    worker_path = WORKER_DIR / "index.js"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    worker = worker_path.read_text(encoding="utf-8")

    if catalog.get("cacheTtlSeconds") != 3600:
        fail("lists.json cacheTtlSeconds must be 3600")
    directories = catalog.get("directories") or {}
    if directories != {
        "filters": "https://ublockorigin.github.io/uAssets/filters/",
        "thirdparties": "https://ublockorigin.github.io/uAssets/thirdparties/",
    }:
        fail("lists.json directories must mirror the uAssets filters and thirdparties trees")

    files = catalog.get("files") or {}
    for path, upstream in files.items():
        if not SAFE_MIRROR_PATH.match(path) and path not in {
            "/thirdparties/urlhaus-filter-online.txt",
            "/thirdparties/phishing-filter-agh.txt",
            "/thirdparties/peter-lowe-hosts.txt",
        }:
            fail(f"Unexpected mirrored path: {path}")
        if not any(str(upstream).startswith(prefix) for prefix in ALLOWED_UPSTREAM_PREFIXES):
            fail(f"{path}: upstream is not on the allowlist")

    whister_lists = catalog.get("whisterLists") or []
    whister_paths = [entry.get("path") for entry in whister_lists]
    if whister_paths != ["/cookie-notices.txt", "/browser-nags.txt"]:
        fail("lists.json must publish the two Whister lists as clickable root files")
    for entry in whister_lists:
        if not entry.get("title") or not entry.get("source") or not entry.get("license"):
            fail("each Whister list needs path, title, source, and license")
        if entry["source"] != f"https://ublock-filters.whisterbrowser.com{entry['path']}":
            fail(f"{entry['path']}: Whister list URL must stay unchanged")

    published = catalog.get("published") or []
    if len(published) < 20:
        fail("lists.json must publish the uAssets and default third-party lists")
    for entry in published:
        path = entry.get("path")
        source = entry.get("source")
        license_url = entry.get("license")
        if not path or not source or not license_url or not entry.get("title"):
            fail("each published list needs path, title, source, and license")
        resolved = resolve_upstream(path, catalog)
        if resolved != source and not (
            path in files and files[path] == source
        ):
            fail(f"{path}: published source must match the Worker upstream")
        if "ublock-filters.whisterbrowser.com" in source:
            fail(f"{path}: source must stay on the official upstream")

    include_files = catalog.get("includeFiles") or []
    if len(include_files) < 13:
        fail("lists.json must list the uAssets include files")
    published_paths = {entry.get("path") for entry in published}
    for entry in include_files:
        if not isinstance(entry, dict):
            fail("each include file must be an object generated from lists.json")
        path = entry.get("path")
        if resolve_upstream(path, catalog) is None:
            fail(f"include file is not served by the mirror: {path}")
        if entry.get("source") != resolve_upstream(path, catalog):
            fail(f"{path}: include source must match the Worker upstream")
        if entry.get("includedBy") not in published_paths:
            fail(f"{path}: includedBy must name a published parent list")
        if not entry.get("title") or not entry.get("license"):
            fail(f"{path}: include file needs title and license")

    for blocked in (
        "/filters/../cookie-notices.txt",
        "/proxy?url=https://example.com/",
        "https://example.com/filters.txt",
        "/filters/filters.txt/../../etc/passwd",
    ):
        if resolve_upstream(blocked, catalog) is not None:
            fail(f"mirror resolved a forbidden path: {blocked}")

    if "searchParams.get(\"url\")" in worker or "searchParams.get('url')" in worker:
        fail("index.js must not proxy a caller-supplied URL")
    if re.search(r"await fetch\(\s*(request|url)\b", worker):
        fail("index.js must not fetch the incoming request URL")
    if "resolveUpstream" not in worker or "lists.json" not in worker:
        fail("index.js must resolve upstreams from lists.json")
    if "whisterLists" not in worker or "Whister lists" not in worker:
        fail("index.js must show the Whister lists as clickable files from lists.json")
    if "text/html" not in worker or "folderName" not in worker:
        fail("index.js must serve HTML index pages for the root and list folders")
    if '"/filters"' not in worker or '"/thirdparties"' not in worker:
        fail("index.js must serve /filters and /thirdparties folder pages")
    if "Loaded automatically" not in worker:
        fail("index.js must mark include files as loaded automatically")
    if '"Cache-Control": "no-store"' not in worker:
        fail("index.js must keep 404, 405, and 502 responses uncached")
    if '"Cache-Control": "no-cache"' not in worker:
        fail("index.js must revalidate HTML index pages")
    if "max-age=${catalog.cacheTtlSeconds}" not in worker:
        fail("index.js must keep the current one-hour cache on successful list responses")


def validate_default_lists() -> None:
    storage = STORAGE_JS.read_text(encoding="utf-8")
    assets = json.loads(ASSETS_JSON.read_text(encoding="utf-8"))
    if "whisterAnnoyanceFilterListsApplied" not in storage:
        fail("storage.js must record the annoyance-list default generation")
    if "whisterSelectionMatchesPreviousDefaults" not in storage:
        fail("storage.js must leave customized selections unchanged")
    for key in REQUIRED_MIRROR_LISTS:
        if key not in storage:
            fail(f"storage.js must enable {key} by default")
        if key not in assets:
            fail(f"assets.json is missing {key}")
    for key in FORBIDDEN_DEFAULT_LISTS:
        if f"'{key}'" in storage:
            fail(f"storage.js must not enable high-breakage list {key} by default")
    for url in (
        "https://ublock-filters.whisterbrowser.com/cookie-notices.txt",
        "https://ublock-filters.whisterbrowser.com/browser-nags.txt",
    ):
        if url not in ASSETS_JS.read_text(encoding="utf-8"):
            fail(f"assets.js is missing {url}")


def validate_content_urls() -> None:
    assets = json.loads(ASSETS_JSON.read_text(encoding="utf-8"))
    assets_js = ASSETS_JS.read_text(encoding="utf-8")
    mapping = {
        "cookie-notices.txt": "whister-cookie-notices",
        "browser-nags.txt": "whister-browser-nags",
    }
    for name, key in mapping.items():
        expected = [
            f"https://ublock-filters.whisterbrowser.com/{name}",
            GITHUB_FALLBACK.format(name=name),
            f"assets/whister/{name}",
        ]
        entry = assets.get(key) or {}
        if entry.get("contentURL") != expected:
            fail(f"{key}: contentURL must be host, GitHub master fallback, then bundled copy")
        for url in expected:
            if url not in assets_js:
                fail(f"assets.js is missing content URL {url}")


def main() -> int:
    validate_worker_layout()
    validate_mirror_catalog()
    validate_default_lists()
    validate_content_urls()

    for name in LIST_FILES:
        public_path = PUBLIC_DIR / name
        bundled_path = BUNDLED_DIR / name
        if not bundled_path.is_file():
            fail(f"Bundled list missing: {bundled_path}")
        public_text = public_path.read_text(encoding="utf-8")
        bundled_text = bundled_path.read_text(encoding="utf-8")
        if public_text != bundled_text:
            fail(f"{name}: bundled copy does not match the publishable file")
        parse_headers(public_path, public_text)
        rule_count = validate_rules(public_path, public_text)
        print(f"{name}: {rule_count} rules")

    print("Whister filter lists are valid.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
