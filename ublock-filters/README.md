# Whister uBlock filters

Cloudflare Worker static assets for `ublock-filters.whisterbrowser.com`.
The custom domain already exists. Deploy only after this folder is on `master`.

## Published files

- `https://ublock-filters.whisterbrowser.com/cookie-notices.txt`
- `https://ublock-filters.whisterbrowser.com/browser-nags.txt`

Fallback copies of the same files on `master`:

- `https://raw.githubusercontent.com/joshhowis2013-ctrl/Whister-Browser-Patches-/master/ublock-filters/public/cookie-notices.txt`
- `https://raw.githubusercontent.com/joshhowis2013-ctrl/Whister-Browser-Patches-/master/ublock-filters/public/browser-nags.txt`

`public/` contains only the list files, `_headers`, and `.assetsignore`.

## Local check

```powershell
python ..\scripts\validate_whister_filters.py
```
