import catalog from "./lists.json";

const SAFE_TXT = /^\/(filters|thirdparties)\/([A-Za-z0-9][A-Za-z0-9._-]*\.txt)$/;
const TEXT_HEADERS = {
  "Content-Type": "text/plain; charset=utf-8",
  "Cache-Control": `public, max-age=${catalog.cacheTtlSeconds}, must-revalidate`,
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
    headers: { Allow: "GET, HEAD", ...TEXT_HEADERS },
  });
}

function notFound() {
  return new Response("Not Found", { status: 404, headers: TEXT_HEADERS });
}

function looksLikeHtml(bytes) {
  const sample = new TextDecoder().decode(bytes).trim();
  return sample.startsWith("<") && sample.endsWith(">");
}

function indexBody() {
  const lines = [
    "Whister uBlock filter lists",
    "",
    "Original Whister lists:",
    "https://ublock-filters.whisterbrowser.com/cookie-notices.txt",
    "https://ublock-filters.whisterbrowser.com/browser-nags.txt",
    "",
    "Mirrored uBlock Origin and third-party lists.",
    "Each file is fetched from its upstream source and cached.",
    "License and attribution headers are preserved from the upstream list.",
    "",
  ];
  for (const entry of catalog.published) {
    lines.push(`${entry.title}`);
    lines.push(`https://ublock-filters.whisterbrowser.com${entry.path}`);
    lines.push(`Source: ${entry.source}`);
    lines.push(`License: ${entry.license}`);
    lines.push("");
  }
  lines.push("uAssets !#include files are served from the same /filters/ directory.");
  return lines.join("\n");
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
    return new Response("Upstream list unavailable", {
      status: 502,
      headers: TEXT_HEADERS,
    });
  }

  const contentType = (upstreamResponse.headers.get("content-type") || "").toLowerCase();
  if (contentType.includes("text/html")) {
    return new Response("Upstream list unavailable", {
      status: 502,
      headers: TEXT_HEADERS,
    });
  }

  const [inspect, body] = upstreamResponse.body.tee();
  const reader = inspect.getReader();
  const first = await reader.read();
  await reader.cancel();
  if (first.done || !first.value || first.value.byteLength === 0 || looksLikeHtml(first.value)) {
    return new Response("Upstream list unavailable", {
      status: 502,
      headers: TEXT_HEADERS,
    });
  }

  return new Response(request.method === "HEAD" ? null : body, {
    status: 200,
    headers: TEXT_HEADERS,
  });
}

export default {
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return methodNotAllowed();
    }

    const url = new URL(request.url);
    if (url.pathname === "/" || url.pathname === "") {
      return new Response(request.method === "HEAD" ? null : indexBody(), {
        status: 200,
        headers: TEXT_HEADERS,
      });
    }

    const upstream = resolveUpstream(url.pathname);
    if (upstream) {
      return serveMirroredList(request, upstream);
    }

    if (env.ASSETS) {
      return env.ASSETS.fetch(request);
    }
    return notFound();
  },
};
