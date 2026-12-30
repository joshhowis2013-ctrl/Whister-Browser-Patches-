import catalog from "./lists.json";

const SAFE_TXT = /^\/(filters|thirdparties)\/([A-Za-z0-9][A-Za-z0-9._-]*\.txt)$/;
const TEXT_HEADERS = {
  "Content-Type": "text/plain; charset=utf-8",
  "Cache-Control": `public, max-age=${catalog.cacheTtlSeconds}, must-revalidate`,
  "X-Content-Type-Options": "nosniff",
  "Access-Control-Allow-Origin": "*",
};
const HTML_HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  "Cache-Control": "no-cache",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
};
const ERROR_HEADERS = {
  "Content-Type": "text/plain; charset=utf-8",
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Access-Control-Allow-Origin": "*",
};

export function resolveUpstream(pathname) {
  if (typeof pathname !== "string" || pathname.includes("..") || pathname.includes("//")) {
    return null;
  }
  if (Object.hasOwn(catalog.files, pathname)) {
    return catalog.files[pathname];
  }
  const match = SAFE_TXT.exec(pathname);
  if (!match) {
    return null;
  }
  const directory = catalog.directories[match[1]];
  if (!directory) {
    return null;
  }
  return directory + match[2];
}

function methodNotAllowed() {
  return new Response("Method Not Allowed", {
    status: 405,
    headers: { Allow: "GET, HEAD", ...ERROR_HEADERS },
  });
}

function notFound() {
  return new Response("Not Found", { status: 404, headers: ERROR_HEADERS });
}

function upstreamUnavailable() {
  return new Response("Upstream list unavailable", {
    status: 502,
    headers: ERROR_HEADERS,
  });
}

function looksLikeHtml(bytes) {
  const sample = new TextDecoder().decode(bytes).trim();
  return sample.startsWith("<") && sample.endsWith(">");
}

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function folderName(pathname) {
  if (pathname === "/filters" || pathname === "/filters/") {
    return "filters";
  }
  if (pathname === "/thirdparties" || pathname === "/thirdparties/") {
    return "thirdparties";
  }
  return null;
}

function publishedIn(folder) {
  return catalog.published.filter((entry) => entry.path.startsWith(`/${folder}/`));
}

function includesIn(folder) {
  return (catalog.includeFiles || []).filter((entry) => entry.path.startsWith(`/${folder}/`));
}

function fileItem(entry, extra) {
  const href = escapeHtml(entry.path);
  const title = escapeHtml(entry.title);
  const source = escapeHtml(entry.source);
  const license = escapeHtml(entry.license);
  const licenseHtml = /^https?:\/\//.test(entry.license)
    ? `<a href="${license}">${license}</a>`
    : license;
  const note = extra ? `<span class="note">${escapeHtml(extra)}</span>` : "";
  return `<li>
    <a href="${href}">${href}</a>
    <span class="title">${title}</span>
    ${note}
    <span class="meta">Source: <a href="${source}">${source}</a></span>
    <span class="meta">License: ${licenseHtml}</span>
  </li>`;
}

function folderBlock(folder, nested) {
  const files = publishedIn(folder).map((entry) => fileItem(entry)).join("");
  const includes = includesIn(folder)
    .map((entry) => fileItem(entry, `Loaded automatically by ${entry.includedBy}`))
    .join("");
  const includeSection = includes
    ? `<p class="subhead">Include files</p><ul class="files">${includes}</ul>`
    : "";
  const body = `<ul class="files">${files}</ul>${includeSection}`;
  if (!nested) {
    return body;
  }
  return `<li class="folder">
    <a href="/${folder}/">/${folder}/</a>
    ${body}
  </li>`;
}

function pageHtml(kind) {
  const heading = kind === "root" ? "Whister uBlock filter lists" : `/${kind}/`;
  const intro = kind === "root"
    ? "This host publishes Whister’s own lists and cached copies of uBlock Origin lists. Each mirrored file keeps its upstream source and license."
    : `Files in <code>/${kind}/</code>. Include files are loaded automatically when uBlock Origin reads the parent list.`;
  const tree = kind === "root"
    ? `<p class="subhead">Whister lists</p>
      <ul class="files">
        ${(catalog.whisterLists || []).map((entry) => fileItem(entry)).join("")}
      </ul>
      <ul class="tree">
        ${folderBlock("filters", true)}
        ${folderBlock("thirdparties", true)}
      </ul>`
    : folderBlock(kind, false);

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHtml(heading)}</title>
  <style>
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      background: #0d0e15;
      color: #e2e8f0;
      font: 15px/1.5 "Segoe UI", system-ui, sans-serif;
    }
    .glow {
      position: fixed;
      inset: 0;
      pointer-events: none;
      background:
        radial-gradient(600px 400px at 85% -5%, rgba(37, 99, 235, .28), transparent 70%),
        radial-gradient(500px 350px at 0% 100%, rgba(0, 200, 255, .10), transparent 70%);
    }
    main { position: relative; max-width: 920px; margin: 0 auto; padding: 40px 24px 72px; }
    .brand { display: flex; align-items: center; gap: 10px; margin-bottom: 18px; font-weight: 700; }
    .mark {
      display: inline-grid; place-items: center;
      width: 30px; height: 30px; border-radius: 9px;
      background: linear-gradient(135deg, #2563eb, #60a5fa);
      color: #fff; font-weight: 800;
    }
    h1 { margin: 0 0 8px; font-size: 30px; letter-spacing: -.02em; }
    .lead, .meta, .note, .subhead { color: #94a3b8; }
    .panel {
      margin-top: 24px;
      border: 1px solid #23263a;
      border-radius: 16px;
      background: rgba(26, 28, 41, .85);
      padding: 8px 8px 16px;
    }
    ul { list-style: none; margin: 0; padding: 0; }
    .tree > li, .files > li, .folder { padding: 12px 14px; }
    .tree > li + li, .files > li + li { border-top: 1px solid #0d0e15; }
    .folder { margin-top: 8px; }
    .folder > a { font-weight: 700; }
    a { color: #93c5fd; text-decoration: none; }
    a:hover, a:focus-visible { color: #fff; outline: none; }
    .files a, .tree > li > a { font-weight: 700; }
    .title, .meta, .note { display: block; }
    .title { margin-top: 2px; color: #e2e8f0; }
    .note { margin-top: 2px; font-size: 13px; }
    .meta { margin-top: 2px; font-size: 12px; overflow-wrap: anywhere; }
    .subhead { margin: 16px 14px 0; font-size: 12px; letter-spacing: .12em; text-transform: uppercase; color: #60a5fa; }
    code { font: 13px Consolas, monospace; color: #b8c0d4; }
  </style>
</head>
<body>
  <div class="glow"></div>
  <main>
    <div class="brand"><span class="mark">W</span> Whister</div>
    <h1>${escapeHtml(heading)}</h1>
    <p class="lead">${intro}</p>
    <div class="panel">${tree}</div>
  </main>
</body>
</html>`;
}

function htmlResponse(request, kind) {
  return new Response(request.method === "HEAD" ? null : pageHtml(kind), {
    status: 200,
    headers: HTML_HEADERS,
  });
}

async function serveMirroredList(request, upstream) {
  const upstreamResponse = await fetch(upstream, {
    method: "GET",
    redirect: "follow",
    headers: {
      Accept: "text/plain,*/*",
      "User-Agent": "Whister-uBlock-Filters/1.0 (+https://ublock-filters.whisterbrowser.com/)",
    },
    cf: {
      cacheEverything: true,
      cacheTtl: catalog.cacheTtlSeconds,
    },
  });
  if (!upstreamResponse.ok || !upstreamResponse.body) {
    return upstreamUnavailable();
  }

  const contentType = (upstreamResponse.headers.get("content-type") || "").toLowerCase();
  if (contentType.includes("text/html")) {
    return upstreamUnavailable();
  }

  const [inspect, body] = upstreamResponse.body.tee();
  const reader = inspect.getReader();
  const first = await reader.read();
  await reader.cancel();
  if (first.done || !first.value || first.value.byteLength === 0 || looksLikeHtml(first.value)) {
    return upstreamUnavailable();
  }

  return new Response(request.method === "HEAD" ? null : body, {
    status: 200,
    headers: TEXT_HEADERS,
  });
}

export default {
  async fetch(request) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return methodNotAllowed();
    }

    const url = new URL(request.url);
    if (url.pathname === "/" || url.pathname === "") {
      return htmlResponse(request, "root");
    }

    const folder = folderName(url.pathname);
    if (folder) {
      return htmlResponse(request, folder);
    }

    const upstream = resolveUpstream(url.pathname);
    if (upstream) {
      return serveMirroredList(request, upstream);
    }

    return notFound();
  },
};
