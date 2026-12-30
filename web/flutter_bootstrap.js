// Flutter replaces these tokens at build time. Local renderer assets are
// served from the same origin as the application (also on GitHub Pages).
{{flutter_js}}
{{flutter_build_config}}

const campusConfig = {
  canvasKitBaseUrl: new URL("canvaskit/", document.baseURI).href
};

_flutter.loader.load({
  config: campusConfig,
  onEntrypointLoaded: async function(engineInitializer) {
    const appRunner = await engineInitializer.initializeEngine(campusConfig);
    await appRunner.runApp();

    // Never await a worker before showing the first Flutter frame.
    // Debug builds use the normal live network, not the release cache.
    const compiledRelease = _flutter.buildConfig.builds.some(
      (build) => build.compileTarget === "dart2js"
    );
    if (compiledRelease && "serviceWorker" in navigator) {
      const workerURL = new URL("campus_sw.js", document.baseURI);
      navigator.serviceWorker.register(workerURL, {
        scope: new URL("./", document.baseURI).pathname,
        updateViaCache: "none"
      }).catch((err) => {
        console.warn("Campus offline shell registration failed:", err);
      });
    }
  }
});
