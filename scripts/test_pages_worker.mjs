// Node-based contract tests for worker logic, not a real browser/PWA test.
// Run: node scripts/test_pages_worker.mjs
import assert from "node:assert/strict";
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { webcrypto } from "node:crypto";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const temp = mkdtempSync(join(tmpdir(), "campus-pages-test-"));
const root = "https://example.invalid/campus_imi/";
const fileContents = {
  "index.html": '<base href="/campus_imi/">',
  "flutter_bootstrap.js": "/* register campus_sw.js */",
  "main.dart.js": "/* release */",
  "manifest.json": "{}",
  "canvaskit/canvaskit.js": "full js",
  "canvaskit/canvaskit.wasm": "full wasm",
  "canvaskit/chromium/canvaskit.js": "chrome js",
  "canvaskit/chromium/canvaskit.wasm": "chrome wasm",
  "assets/AssetManifest.bin": "assets",
  "icons/Icon-192.png": "icon",
};

try {
  for (const [name, data] of Object.entries(fileContents)) {
    const p = join(temp, name);
    mkdirSync(dirname(p), {recursive:true});
    writeFileSync(p, data);
  }
  const generate = () => {
    const cmd = process.platform === "win32" ? "python" : "python3";
    execFileSync(cmd, ["-c",
      "import sys; from pathlib import Path; sys.path.insert(0,sys.argv[1]); from build_pages import generate; generate(Path(sys.argv[2]))",
      here, temp], {stdio:"pipe"});
    return readFileSync(join(temp, "campus_sw.js"), "utf8");
  };
  const code = generate();
  assert.equal(generate(), code, "identical builds produce identical worker");
  writeFileSync(join(temp, "main.dart.js"), "/* newer release */");
  assert.notEqual(generate(), code, "a changed release changes worker version");
  writeFileSync(join(temp, "main.dart.js"), fileContents["main.dart.js"]);

  const cacheData = new Map();
  const handlers = new Map();
  const oldCacheName = code.match(/const PREFIX = "([^"]+)"/)[1] + "old";
  cacheData.set(oldCacheName, new Map());
  cacheData.set("unrelated-user-cache", new Map());
  const caches = {
    async open(name) {
      if (!cacheData.has(name)) cacheData.set(name, new Map());
      const map = cacheData.get(name);
      return {
        async match(url) { return map.get(String(url))?.clone(); },
        async put(url, response) { map.set(String(url), response.clone()); },
      };
    },
    async delete(name) { return cacheData.delete(name); },
    async keys() { return [...cacheData.keys()]; },
  };
  let networkCalls = 0;
  let corrupt = false;
  const network = async (request) => {
    networkCalls++;
    const rel = request.url.slice(root.length);
    if (corrupt && rel === "main.dart.js") return new Response("stale JS");
    if (!(rel in fileContents)) return new Response("missing", {status:404});
    return new Response(fileContents[rel], {status:200});
  };
  const context = {
    self: {registration:{scope:root},addEventListener:(type,handler)=>handlers.set(type,handler)},
    caches, fetch:network, crypto:webcrypto, URL, Request, Response, Uint8Array, console,
  };
  vm.runInNewContext(code, context);
  const lifecycle = async (kind) => {
    let pending;
    handlers.get(kind)({waitUntil(promise){pending=promise;}});
    await pending;
  };
  const request = async (url, mode="cors", method="GET") => {
    let pending;
    handlers.get("fetch")({request:{url,mode,method},respondWith(promise){pending=promise;}});
    return pending;
  };

  // Corrupt deployment: reject install, retain old cache, no partial release.
  corrupt = true;
  await assert.rejects(lifecycle("install"), /hash mismatch/);
  assert.deepEqual([...cacheData.keys()].sort(), [oldCacheName,"unrelated-user-cache"].sort());
  corrupt = false;
  await lifecycle("install");
  await lifecycle("activate");
  assert(!cacheData.has(oldCacheName));
  assert(cacheData.has("unrelated-user-cache"));
  const before = networkCalls;
  assert.equal(await (await request(root+"main.dart.js")).text(),fileContents["main.dart.js"]);
  assert.equal(await (await request(root,"navigate")).text(),fileContents["index.html"]);
  assert.equal(networkCalls, before, "repeat static/navigation requests do not use network");
  assert.equal(await request("https://firestore.googleapis.com/v1/projects/example"),undefined);
  assert.equal(await request(root+"api/new"),undefined);
  assert.equal(await request(root+"main.dart.js","cors","POST"),undefined);
  console.log("OK: deterministic version, corrupt deployment rejection, safe activation, cached shell, API bypass.");
} finally {
  rmSync(temp, {recursive:true,force:true});
}
