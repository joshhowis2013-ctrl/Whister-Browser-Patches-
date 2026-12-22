import { createRemoteJWKSet, jwtVerify } from "jose";

const JSON_HEADERS = { "Content-Type": "application/json; charset=utf-8" };
const INCIDENT_VALUES = {
  severity: new Set(["LOW", "MEDIUM", "HIGH", "CRITICAL"]),
  status: new Set(["Open", "Partially resolved", "Resolved"]),
};
const DIAGNOSTIC_PLATFORMS = new Set(["windows", "macos", "linux", "other"]);
const DIAGNOSTIC_CATEGORIES = new Set(["install", "update", "crash", "network", "verification", "other"]);

export default {
  async fetch(request, env) {
    const requestId = crypto.randomUUID();
    try {
      if (request.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: corsHeaders(request) });
      }
      const url = new URL(request.url);
      const publicIncidentPath = request.method === "GET" &&
        (url.pathname === "/public/incidents" || /^\/public\/incidents\/[^/]+$/.test(url.pathname));
      const publicAvatarPath = request.method === "GET" &&
        /^\/public\/avatars\/[^/]+\/[^/]+$/.test(url.pathname);
      const diagnosticsPath = url.pathname === "/api/diagnostics" &&
        request.method === "POST";
      const publicIncidentRead = request.method === "GET" &&
        (url.pathname === "/api/incidents" || /^\/api\/incidents\/[^/]+$/.test(url.pathname) ||
         publicIncidentPath);
      const identity = publicIncidentRead || publicAvatarPath || diagnosticsPath
        ? null
        : await requireIdentity(request, env);
      const incidentPath = publicIncidentPath ? url.pathname.replace(/^\/public/, "/api") : url.pathname;

      if (diagnosticsPath) {
        const input = await parseDiagnostics(request);
        const id = crypto.randomUUID();
        const now = new Date().toISOString();
        await env.DB.prepare(
          `INSERT INTO diagnostic_events (id, app_version, platform, error_category, created_at)
           VALUES (?, ?, ?, ?, ?)`,
        ).bind(id, input.appVersion, input.platform, input.errorCategory, now).run();
        return json({ accepted: true, id }, 202, request);
      }

      if (publicAvatarPath) {
        const key = decodeURIComponent(url.pathname.slice("/public/".length));
        if (!/^avatars\/[A-Za-z0-9-]+\/(?:avatar\.(?:jpg|jpeg|png|webp|gif))$/.test(key)) {
          throw httpError(404, "Avatar not found.");
        }
        const object = await env.AVATARS.get(key, { onlyIf: request.headers });
        if (!object) throw httpError(404, "Avatar not found.");
        const headers = new Headers();
        object.writeHttpMetadata(headers);
        headers.set("Cache-Control", "public, max-age=300, must-revalidate");
        headers.set("ETag", object.httpEtag);
        return new Response("body" in object ? object.body : undefined, {
          status: "body" in object ? 200 : 304,
          headers,
        });
      }

      if (url.pathname === "/api/me" && request.method === "GET") {
        return json({ user: identity }, 200, request);
      }
      if (url.pathname === "/api/me/avatar" && request.method === "POST") {
        const file = await parseAvatarUpload(request);
        const extension = file.type === "image/jpeg" ? "jpg" : file.type.split("/")[1];
        const key = `avatars/${identity.id}/avatar.${extension}`;
        await env.AVATARS.put(key, file.stream(), {
          httpMetadata: { contentType: file.type, contentDisposition: "inline" },
        });
        const avatarUrl = `${new URL(request.url).origin}/public/${key}`;
        const now = new Date().toISOString();
        await env.DB.batch([
          env.DB.prepare("UPDATE users SET avatar_url = ?, last_seen_at = ? WHERE id = ?")
            .bind(avatarUrl, now, identity.id),
          auditStatement(env.DB, identity, "profile.avatar_uploaded", "user", identity.id, {
            contentType: file.type,
            size: file.size,
          }, now),
        ]);
        return json({ avatar_url: avatarUrl }, 200, request);
      }
      if (url.pathname === "/api/me" && request.method === "PATCH") {
        const input = await parseProfile(request);
        const now = new Date().toISOString();
        await env.DB.batch([
          env.DB.prepare(
            `UPDATE users SET username = ?, avatar_url = ?, last_seen_at = ? WHERE id = ?`,
          ).bind(input.username, input.avatarUrl, now, identity.id),
          auditStatement(env.DB, identity, "profile.updated", "user", identity.id, {
            username: input.username,
          }, now),
        ]);
        return json({ user: { ...identity, ...input, avatar_url: input.avatarUrl } }, 200, request);
      }

      if (url.pathname === "/login" && request.method === "GET") {
        return Response.redirect("https://whisterbeta.whisterbrowser.com/account", 302);
      }

      const incidentMatch = incidentPath.match(/^\/api\/incidents\/([^/]+)$/);
      if (incidentMatch) {
        const slug = decodeURIComponent(incidentMatch[1]);
        const incident = await env.DB.prepare(
          `SELECT id, slug, date, title, summary, severity, surface, status, retain, created_at, updated_at
           FROM incidents WHERE slug = ?1`,
        ).bind(slug).first();
        if (!incident) throw httpError(404, "Incident record not found.");
        if (request.method === "GET") {
          const comments = await env.DB.prepare(
            `SELECT c.id, c.body, c.created_at, u.username, u.avatar_url
             FROM incident_comments c JOIN users u ON u.id = c.author_id
             WHERE c.incident_id = ?1 ORDER BY c.created_at ASC`,
          ).bind(incident.id).all();
          return json({ incident, comments: comments.results }, 200, request);
        }
        if (request.method === "PATCH") {
          requireAdmin(identity);
          const input = await parseIncidentUpdate(request, incident);
          const now = new Date().toISOString();
          await env.DB.batch([
            env.DB.prepare(
              `UPDATE incidents
               SET date = ?, title = ?, summary = ?, severity = ?, surface = ?, status = ?, retain = ?, updated_at = ?
               WHERE id = ?`,
            ).bind(input.date, input.title, input.summary, input.severity, input.surface, input.status, input.retain, now, incident.id),
            auditStatement(env.DB, identity, "incident.updated", "incident", incident.id, {
              date: input.date, status: input.status,
            }, now),
          ]);
          return json({ id: incident.id, slug: incident.slug, status: input.status }, 200, request);
        }
      }

      const commentsMatch = url.pathname.match(/^\/api\/incidents\/([^/]+)\/comments$/);
      if (commentsMatch && request.method === "POST") {
        const slug = decodeURIComponent(commentsMatch[1]);
        const incident = await env.DB.prepare(
          `SELECT id FROM incidents WHERE slug = ?1`,
        ).bind(slug).first();
        if (!incident) throw httpError(404, "Incident record not found.");
        const input = await parseComment(request);
        const now = new Date().toISOString();
        const id = crypto.randomUUID();
        await env.DB.batch([
          env.DB.prepare(
            `INSERT INTO incident_comments (id, incident_id, author_id, body, created_at)
             VALUES (?, ?, ?, ?, ?)`,
          ).bind(id, incident.id, identity.id, input.body, now),
          auditStatement(env.DB, identity, "incident.comment_created", "incident", incident.id, {}, now),
        ]);
        return json({ id, created_at: now }, 201, request);
      }

      if (incidentPath === "/api/incidents" && request.method === "GET") {
        const query = (url.searchParams.get("q") || "").trim();
        const result = query
          ? await env.DB.prepare(
              `SELECT id, slug, date, title, summary, severity, surface, status, retain, created_at, updated_at
               FROM incidents
               WHERE title LIKE ?1 OR summary LIKE ?1 OR surface LIKE ?1 OR severity LIKE ?1 OR status LIKE ?1
               ORDER BY date DESC, created_at DESC`,
            ).bind(`%${query}%`).all()
          : await env.DB.prepare(
              `SELECT id, slug, date, title, summary, severity, surface, status, retain, created_at, updated_at
               FROM incidents ORDER BY date DESC, created_at DESC`,
            ).all();
        return json({ incidents: result.results }, 200, request);
      }

      if (url.pathname === "/api/incident-requests" && request.method === "GET") {
        requireAdmin(identity);
        const result = await env.DB.prepare(
          `SELECT id, date, title, summary, severity, surface, submitted_by, status,
                  created_at, reviewed_at, reviewed_by, review_note
           FROM incident_requests ORDER BY created_at DESC`,
        ).all();
        return json({ requests: result.results }, 200, request);
      }

      if (url.pathname === "/api/incident-requests" && request.method === "POST") {
        const input = await parseIncidentRequest(request);
        const now = new Date().toISOString();
        const id = crypto.randomUUID();
        if (identity.role === "admin") {
          const slug = `${input.date}-${slugify(input.title)}-${id.slice(0, 8)}`;
          await env.DB.batch([
            env.DB.prepare(
              `INSERT INTO incidents
               (id, slug, date, title, summary, severity, surface, status, created_by, created_at, updated_at)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
            ).bind(id, slug, input.date, input.title, input.summary, input.severity,
              input.surface, "Open", identity.id, now, now),
            auditStatement(env.DB, identity, "incident.created", "incident", id, {
              slug, severity: input.severity,
            }, now),
          ]);
          return json({ id, slug, status: "Approved" }, 201, request);
        }
        await env.DB.batch([
          env.DB.prepare(
            `INSERT INTO incident_requests
             (id, date, title, summary, severity, surface, submitted_by, status, created_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, 'Pending', ?)`,
          ).bind(id, input.date, input.title, input.summary, input.severity, input.surface, identity.id, now),
          auditStatement(env.DB, identity, "incident_request.created", "incident_request", id, {
            severity: input.severity,
          }, now),
        ]);
        return json({ id, status: "Pending" }, 201, request);
      }

      const approvalMatch = url.pathname.match(/^\/api\/incident-requests\/([^/]+)\/(approve|reject)$/);
      if (approvalMatch && request.method === "POST") {
        requireAdmin(identity);
        const requestId = approvalMatch[1];
        const action = approvalMatch[2];
        const pending = await env.DB.prepare(
          `SELECT id, date, title, summary, severity, surface, status
           FROM incident_requests WHERE id = ?1`,
        ).bind(requestId).first();
        if (!pending) throw httpError(404, "Incident request not found.");
        if (pending.status !== "Pending") throw httpError(409, "Incident request has already been reviewed.");
        const now = new Date().toISOString();
        const reviewBody = await parseReview(request);
        if (action === "reject") {
          await env.DB.batch([
            env.DB.prepare(
              `UPDATE incident_requests
               SET status = 'Rejected', reviewed_at = ?, reviewed_by = ?, review_note = ?
               WHERE id = ?`,
            ).bind(now, identity.id, reviewBody.note, requestId),
            auditStatement(env.DB, identity, "incident_request.rejected", "incident_request", requestId, {
              note: reviewBody.note,
            }, now),
          ]);
          return json({ id: requestId, status: "Rejected" }, 200, request);
        }
        const incidentId = crypto.randomUUID();
        const slug = `${pending.date}-${slugify(pending.title)}-${incidentId.slice(0, 8)}`;
        await env.DB.batch([
          env.DB.prepare(
            `INSERT INTO incidents
             (id, slug, date, title, summary, severity, surface, status, created_by, created_at, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          ).bind(incidentId, slug, pending.date, pending.title, pending.summary, pending.severity,
            pending.surface, "Open", identity.id, now, now),
          env.DB.prepare(
            `UPDATE incident_requests
             SET status = 'Approved', reviewed_at = ?, reviewed_by = ?, review_note = ?
             WHERE id = ?`,
          ).bind(now, identity.id, reviewBody.note, requestId),
          auditStatement(env.DB, identity, "incident_request.approved", "incident_request", requestId, {
            slug, severity: pending.severity,
          }, now),
        ]);
        return json({ id: incidentId, slug, url: `/security-incident.html?incident=${encodeURIComponent(slug)}` }, 201, request);
      }

      if (url.pathname === "/api/audit" && request.method === "GET") {
        requireAdmin(identity);
        const result = await env.DB.prepare(
          `SELECT id, actor_id, action, entity_type, entity_id, metadata_json, created_at
           FROM audit_log ORDER BY created_at DESC LIMIT 200`,
        ).all();
        return json({ audit: result.results }, 200, request);
      }

      return json({ error: "Not found", requestId }, 404, request);
    } catch (error) {
      const status = error.status || 500;
      console.error(JSON.stringify({
        message: "security API request failed",
        requestId,
        status,
        error: error instanceof Error ? error.message : String(error),
      }));
      return json({ error: status === 500 ? "Internal server error" : error.message, requestId }, status, request);
    }
  },

  async scheduled(controller, env, ctx) {
    ctx.waitUntil(cleanupResolvedIncidents(env));
  },
};

async function cleanupResolvedIncidents(env) {
  const expired = await env.DB.prepare(
    `SELECT id FROM incidents
     WHERE status = 'Resolved' AND retain = 0
       AND datetime(updated_at) <= datetime('now', '-72 hours')`,
  ).all();
  if (!expired.results.length) return;
  const statements = [];
  for (const incident of expired.results) {
    statements.push(env.DB.prepare("DELETE FROM incident_comments WHERE incident_id = ?").bind(incident.id));
    statements.push(env.DB.prepare("DELETE FROM incidents WHERE id = ?").bind(incident.id));
  }
  await env.DB.batch(statements);
  console.log(JSON.stringify({ message: "resolved incident retention cleanup completed", deleted: expired.results.length }));
}

async function requireIdentity(request, env) {
  if (request.method === "OPTIONS") return null;
  const token = request.headers.get("Cf-Access-Jwt-Assertion");
  if (!token) throw httpError(401, "Cloudflare Access authentication required.");
  const issuer = env.ACCESS_TEAM_DOMAIN;
  const jwks = createRemoteJWKSet(new URL(`${issuer}/cdn-cgi/access/certs`));
  const { payload } = await jwtVerify(token, jwks, {
    issuer,
    audience: env.ACCESS_AUDIENCE,
  });
  const email = typeof payload.email === "string" ? payload.email : "";
  const subject = typeof payload.sub === "string" ? payload.sub : "";
  if (!email || !subject) throw httpError(401, "Access identity is incomplete.");
  const groups = Array.isArray(payload.groups) ? payload.groups : [];
  const adminEmails = (env.ACCESS_ADMIN_EMAILS || "").split(",").map((value) => value.trim().toLowerCase()).filter(Boolean);
  const isAdmin = adminEmails.includes(email.toLowerCase()) ||
    groups.includes(env.ACCESS_ADMIN_GROUP) ||
    groups.includes(env.ACCESS_ADMIN_GROUP_ID);
  const now = new Date().toISOString();
  await env.DB.prepare(
    `INSERT INTO users (id, email, display_name, username, avatar_url, role, created_at, last_seen_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET email = excluded.email, display_name = excluded.display_name,
       role = excluded.role, last_seen_at = excluded.last_seen_at`,
  ).bind(subject, email, email, defaultUsername(email, subject), null,
    isAdmin ? "admin" : "viewer", now, now).run();
  const profile = await env.DB.prepare(
    `SELECT username, avatar_url FROM users WHERE id = ?`,
  ).bind(subject).first();
  return {
    id: subject,
    email,
    role: isAdmin ? "admin" : "viewer",
    username: profile?.username || defaultUsername(email, subject),
    avatar_url: profile?.avatar_url || null,
  };
}

function requireAdmin(identity) {
  if (identity.role !== "admin") throw httpError(403, "Security administrator access required.");
}

async function parseProfile(request) {
  const body = await request.json().catch(() => ({}));
  const username = typeof body.username === "string" ? body.username.trim() : "";
  const avatarUrl = typeof body.avatarUrl === "string" ? body.avatarUrl.trim() : "";
  if (!/^[A-Za-z0-9_]{3,24}$/.test(username)) {
    throw httpError(400, "Username must be 3-24 letters, numbers, or underscores.");
  }
  if (avatarUrl && (!/^https:\/\//i.test(avatarUrl) || avatarUrl.length > 512)) {
    throw httpError(400, "Profile pictures must use an HTTPS URL under 512 characters.");
  }
  return { username, avatarUrl: avatarUrl || null };
}

async function parseDiagnostics(request) {
  const contentLength = Number(request.headers.get("Content-Length") || 0);
  if (contentLength > 2048) throw httpError(413, "Diagnostic payload is too large.");
  const body = await request.json().catch(() => null);
  if (!body || body.consent !== true) {
    throw httpError(400, "Explicit diagnostic consent is required.");
  }
  const appVersion = typeof body.appVersion === "string" ? body.appVersion.trim() : "";
  const platform = typeof body.platform === "string" ? body.platform.trim().toLowerCase() : "";
  const errorCategory = typeof body.errorCategory === "string"
    ? body.errorCategory.trim().toLowerCase()
    : "";
  if (!/^[A-Za-z0-9._-]{1,32}$/.test(appVersion) ||
      !DIAGNOSTIC_PLATFORMS.has(platform) ||
      !DIAGNOSTIC_CATEGORIES.has(errorCategory)) {
    throw httpError(400, "Diagnostic fields are invalid.");
  }
  return { appVersion, platform, errorCategory };
}

async function parseAvatarUpload(request) {
  const contentLength = Number(request.headers.get("Content-Length") || 0);
  if (contentLength > 5 * 1024 * 1024) throw httpError(413, "Profile pictures must be 5 MB or smaller.");
  const form = await request.formData().catch(() => null);
  const file = form?.get("avatar");
  const allowedTypes = new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]);
  if (!(file instanceof File) || !allowedTypes.has(file.type) || file.size === 0 || file.size > 5 * 1024 * 1024) {
    throw httpError(400, "Upload a JPG, PNG, WebP, or GIF profile picture up to 5 MB.");
  }
  return file;
}

function defaultUsername(email, subject) {
  const localPart = email.split("@")[0].replace(/[^A-Za-z0-9_]/g, "").slice(0, 16);
  return (localPart || "whisteruser").slice(0, 20) + "_" + subject.slice(0, 4);
}

async function parseIncidentRequest(request) {
  const body = await request.json();
  const fields = ["date", "title", "summary", "surface", "severity"];
  if (!body || fields.some((field) => typeof body[field] !== "string" || !body[field].trim())) {
    throw httpError(400, "All incident fields are required.");
  }
  if (!/^\d{4}-\d{2}-\d{2}$/.test(body.date) ||
      !INCIDENT_VALUES.severity.has(body.severity) ||
      body.title.length > 160 || body.summary.length > 2000 || body.surface.length > 160) {
    throw httpError(400, "Incident fields are invalid.");
  }
  return body;
}

async function parseIncidentUpdate(request, current) {
  const body = await request.json();
  const input = {
    date: typeof body.date === "string" ? body.date.trim() : current.date,
    title: typeof body.title === "string" ? body.title.trim() : current.title,
    summary: typeof body.summary === "string" ? body.summary.trim() : current.summary,
    surface: typeof body.surface === "string" ? body.surface.trim() : current.surface,
    severity: typeof body.severity === "string" ? body.severity : current.severity,
    status: typeof body.status === "string" ? body.status : current.status,
  };
  input.retain = input.status === "Resolved" &&
    (typeof body.retain === "boolean" ? body.retain : Number(current.retain) === 1) ? 1 : 0;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(input.date) ||
      !INCIDENT_VALUES.severity.has(input.severity) ||
      !INCIDENT_VALUES.status.has(input.status) ||
      !input.title || !input.summary || !input.surface ||
      input.title.length > 160 || input.summary.length > 2000 || input.surface.length > 160) {
    throw httpError(400, "Incident fields are invalid.");
  }
  return input;
}

async function parseComment(request) {
  const body = await request.json();
  const text = typeof body.body === "string" ? body.body.trim() : "";
  if (!text || text.length > 4000) throw httpError(400, "Comment must be between 1 and 4000 characters.");
  return { body: text };
}

async function parseReview(request) {
  const body = await request.json().catch(() => ({}));
  const note = typeof body.note === "string" ? body.note.trim() : "";
  if (note.length > 1000) throw httpError(400, "Review note is too long.");
  return { note };
}

function auditStatement(db, identity, action, entityType, entityId, metadata, now) {
  return db.prepare(
    `INSERT INTO audit_log (id, actor_id, action, entity_type, entity_id, metadata_json, created_at)
     VALUES (?, ?, ?, ?, ?, ?, ?)`,
  ).bind(crypto.randomUUID(), identity.id, action, entityType, entityId, JSON.stringify(metadata), now);
}

function slugify(value) {
  return value.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 96);
}

function httpError(status, message) {
  return Object.assign(new Error(message), { status });
}

function json(data, status, request) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...JSON_HEADERS, ...corsHeaders(request) },
  });
}

function corsHeaders(request) {
  const origin = request.headers.get("Origin");
  return origin === "https://whisterbrowser.com" ||
    origin === "https://www.whisterbrowser.com" ||
    origin === "https://whisterbeta.whisterbrowser.com"
    ? { "Access-Control-Allow-Origin": origin, "Access-Control-Allow-Credentials": "true", "Access-Control-Allow-Headers": "Content-Type", "Access-Control-Allow-Methods": "GET,POST,PATCH,OPTIONS", Vary: "Origin" }
    : {};
}
