/* Campus offline static shell. Generated from the exact release output. */
"use strict";
const VERSION = __CAMPUS_VERSION__;
const PREFIX = __CAMPUS_PREFIX__;
const MANIFEST = __CAMPUS_MANIFEST__;
const CACHE = PREFIX + VERSION;
const ROOT = new URL(self.registration.scope);
const expected = new Map(MANIFEST.map(item => [new URL(item.path, ROOT).href, item.sha256]));
const INDEX = new URL("index.html", ROOT).href;

// HTTP decompression occurs before hashing. Only a byte-identical release file
// is admitted to this cache; a partially updated CDN never overwrites old code.
async function verifiedResponse(url, bypassCache = false) {
  const response = await fetch(new Request(url, {
    cache: bypassCache ? "reload" : "default",
    credentials: "same-origin"
  }));
  if (!response.ok) throw new Error("Campus static file HTTP " + response.status + ": " + url);
  const hash = await crypto.subtle.digest("SHA-256", await response.clone().arrayBuffer());
  const hex = Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, "0")).join("");
  if (hex !== expected.get(url)) {
    if (!bypassCache) return verifiedResponse(url, true);
    throw new Error("Campus static file hash mismatch: " + url);
  }
  return response;
}

async function installShell() {
  const cache = await caches.open(CACHE);
  const urls = Array.from(expected.keys());
  try {
    // Limit simultaneous downloads on a mobile connection.
    for (let i = 0; i < urls.length; i += 4) {
      await Promise.all(urls.slice(i, i + 4).map(async url => {
        const present = await cache.match(url);
        if (!present) await cache.put(url, await verifiedResponse(url));
      }));
    }
  } catch (err) {
    await caches.delete(CACHE);
    throw err;
  }
}

self.addEventListener("install", event => {
  event.waitUntil(installShell());
  // Intentionally NO skipWaiting(): leave current sessions on their release.
});
self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    for (const name of await caches.keys()) {
      if (name.startsWith(PREFIX) && name !== CACHE) await caches.delete(name);
    }
  })());
  // Intentionally NO clients.claim(), NO client.navigate(), NO forced reload.
});

async function staticFile(url) {
  try {
    const cache = await caches.open(CACHE);
    const present = await cache.match(url);
    if (present) return present;
    const fresh = await verifiedResponse(url);
    await cache.put(url, fresh.clone());
    return fresh;
  } catch (err) {
    // Do not silently mix old JS and newer HTML after storage eviction.
    return new Response("Campus release is unavailable. Reconnect and reopen the app.",
      {status: 503, headers: {"Content-Type": "text/plain; charset=utf-8"}});
  }
}

self.addEventListener("fetch", event => {
  if (event.request.method !== "GET") return;
  const url = new URL(event.request.url);
  if (url.origin !== ROOT.origin || !url.pathname.startsWith(ROOT.pathname)) return;
  if (event.request.mode === "navigate") {
    event.respondWith(staticFile(INDEX));
    return;
  }
  if (expected.has(url.href)) event.respondWith(staticFile(url.href));
  // No runtime caching of API calls, auth, Firestore, Supabase or user files.
});
