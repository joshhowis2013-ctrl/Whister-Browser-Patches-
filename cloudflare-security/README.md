# Whister Security Account API

This Worker provides the authenticated account and incident dashboard API. It uses Cloudflare Access for identity, D1 for incidents and audit records, and Access groups for administrator authorization.

## Setup

1. Create the D1 database named `whister-security` and put its ID in `wrangler.jsonc`.
2. Configure a Cloudflare Access application for `security-api.whisterbrowser.com/*`.
3. Set `ACCESS_AUDIENCE` to the Access application audience tag and update `ACCESS_TEAM_DOMAIN`.
4. Put maintainers in the `Whister Security Admins` Access group.
5. Apply `schema.sql` with Wrangler.
6. Install dependencies and deploy the Worker.

The Worker never accepts browser-local incident writes. Read access requires a valid Access JWT; incident creation and audit-log access require the administrator group.

## Optional diagnostics

`POST /api/diagnostics` accepts only an explicit `consent: true` payload:

```json
{
  "consent": true,
  "appVersion": "160.0.8171.2",
  "platform": "windows",
  "errorCategory": "verification"
}
```

The Worker stores only the app version, platform, error category, and timestamp in D1. It does not accept account identity, URLs, page contents, browsing history, or arbitrary diagnostic text. The Whister account preference is off by default and only records the local opt-in choice until a compatible client explicitly sends this payload.
