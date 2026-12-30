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
LIST_FILES = ("cookie-notices.txt", "browser-nags.txt")
REQUIRED_HEADERS = ("Title", "Expires", "Version", "Homepage")
ALLOWED_PUBLIC_FILES = {"_headers", ".assetsignore", *LIST_FILES}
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
    if config.get("workers_dev") is not False or config.get("preview_urls") is not False:
        fail("wrangler.jsonc must disable workers.dev and preview URLs")
    routes = config.get("routes") or []
    if routes != [{"pattern": "ublock-filters.whisterbrowser.com", "custom_domain": True}]:
        fail("wrangler.jsonc must use the ublock-filters.whisterbrowser.com custom domain")
    assets = config.get("assets") or {}
    if assets.get("directory") != "./public/" or assets.get("not_found_handling") != "none":
        fail("wrangler.jsonc assets directory must be ./public/ with not_found_handling none")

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
