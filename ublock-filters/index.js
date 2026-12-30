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
  const note = extra ? `<div>${escapeHtml(extra)}</div>` : "";
  return `<li>
    <div><a href="${href}">${href}</a></div>
    <div>${title}</div>
    ${note}
    <div>Source: <a href="${source}">${source}</a></div>
    <div>License: ${licenseHtml}</div>
  </li>`;
}

function folderBlock(folder, nested) {
  const files = publishedIn(folder).map((entry) => fileItem(entry)).join("");
  const includes = includesIn(folder)
    .map((entry) => fileItem(entry, `Loaded automatically by ${entry.includedBy}`))
    .join("");
  const includeSection = includes
    ? `<p>Include files</p><ul>${includes}</ul>`
    : "";
  const body = `<ul>${files}</ul>${includeSection}`;
  if (!nested) {
    return body;
  }
  return `<li>
    <a href="/${folder}/">📁 /${folder}/</a>
    ${body}
  </li>`;
}

function pageHtml(kind) {
  const heading = kind === "root" ? "Whister uBlock filter lists" : `📁 /${kind}/`;
  const intro = kind === "root"
    ? "This host publishes Whister’s own lists and cached copies of uBlock Origin lists. Each mirrored file keeps its upstream source and license."
    : `Files in <code>/${kind}/</code>. Include files are loaded automatically when uBlock Origin reads the parent list.`;
  const tree = kind === "root"
    ? `<p>Whister lists</p>
      <ul>
        ${(catalog.whisterLists || []).map((entry) => fileItem(entry)).join("")}
      </ul>
      <ul>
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
    body { background: #000; color: #fff; }
    a { color: #9ecbff; }
  </style>
</head>
<body>
  <h1>${escapeHtml(heading)}</h1>
  <p>${intro}</p>
  ${tree}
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
