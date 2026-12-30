# Whister uBlock filters

Cloudflare Worker for `ublock-filters.whisterbrowser.com`.
The custom domain already exists. Deploy only after this folder is on `master`.

The Worker keeps the original Whister lists as static assets and mirrors a
fixed set of uBlock Origin lists from their upstream hosts. It is not an open
proxy: only the paths in `lists.json` and `.txt` files under `/filters/` and
`/thirdparties/` are fetched, and only from the matching upstream directory.

## Published files

Whister lists, unchanged:

- `https://ublock-filters.whisterbrowser.com/cookie-notices.txt`
- `https://ublock-filters.whisterbrowser.com/browser-nags.txt`

Fallback copies of the same files on `master`:

- `https://raw.githubusercontent.com/joshhowis2013-ctrl/Whister-Browser-Patches-/master/ublock-filters/public/cookie-notices.txt`
- `https://raw.githubusercontent.com/joshhowis2013-ctrl/Whister-Browser-Patches-/master/ublock-filters/public/browser-nags.txt`

Mirrored lists, including the `!#include` files those lists load from the same
directory:

- `https://ublock-filters.whisterbrowser.com/filters/filters.txt`
- `https://ublock-filters.whisterbrowser.com/filters/privacy.txt`
- `https://ublock-filters.whisterbrowser.com/filters/badware.txt`
- `https://ublock-filters.whisterbrowser.com/filters/quick-fixes.txt`
- `https://ublock-filters.whisterbrowser.com/filters/unbreak.txt`
- `https://ublock-filters.whisterbrowser.com/filters/annoyances.txt`
- `https://ublock-filters.whisterbrowser.com/filters/annoyances-cookies.txt`
- `https://ublock-filters.whisterbrowser.com/filters/experimental.txt`
- `https://ublock-filters.whisterbrowser.com/filters/privacy-removeparam.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easyprivacy.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-cookies.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-annoyances.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-newsletters.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-notifications.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-ai.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-chat.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/easylist-social.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/urlhaus-filter-online.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/phishing-filter-agh.txt`
- `https://ublock-filters.whisterbrowser.com/thirdparties/peter-lowe-hosts.txt`

`GET /` returns an HTML page that explains the host and shows the file tree.
The two Whister lists are listed first as clickable files, with the same
`/cookie-notices.txt` and `/browser-nags.txt` URLs.
`/filters`, `/filters/`, `/thirdparties`, and `/thirdparties/` list that
folder’s files, including `!#include` files marked as loaded automatically.
The page is generated from `lists.json`. Folder names are shown with a
📁 symbol. The HTML pages use a plain black background and the browser
default font. HTML pages use `Cache-Control:
no-cache`. Error responses use `Cache-Control: no-store` so a browser does
not keep an old 404. Successful `.txt` responses keep the one-hour cache.

## Freshness

The Worker fetches each mirrored list from its upstream URL and caches the
response for one hour. The original list bytes, including license and
attribution headers, are returned unchanged. A committed snapshot is not
stored in git. Before the Worker served `/`, that path returned a 404 with
the static `max-age=3600` header, so a browser could keep showing the old
404 for an hour after the index was added.

uBlock Origin resolves `!#include` relative to the parent list URL. Hosting
the uAssets files under `/filters/` keeps those includes on this host.
The hourly uBlock Origin watcher refreshes `includeFiles` in `lists.json`
from those parent lists. The HTML index pages stay a plain black file tree
with the browser default font and folder symbols.

Bundled uBlock Origin still downloads stock lists from the official upstream
and CDN URLs. Those sources stay in place so list trust, differential updates,
and `assets.json` refreshes keep working.

## Local check

```powershell
python ..\scripts\validate_whister_filters.py
npx wrangler deploy --dry-run
```
