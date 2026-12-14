{{flutter_js}}
{{flutter_build_config}}
// cspell:ignore Noto gstatic
// Flutter's default bootstrap, plus two engine settings (#4216, #4218). The
// engine downloads its Noto fallback fonts from fontFallbackBaseUrl, which
// defaults to fonts.gstatic.com: every cold start told Google the user's
// address, and with Google blocked the app drew its text blank or as boxes.
// web/fonts/ carries the fallbacks the app's own text needs, under the same
// paths the engine asks for, so the Quark serves them itself. A fallback that
// is not there is a fast 404 from the Quark, and the engine moves on to the
// next font that covers the character. CanvasKit and Roboto come from the
// Quark too: `make build/frontend/web` passes --no-web-resources-cdn, which
// bundles both. When served by Quark behind /_v/<hash>/, the injected
// quark-asset-base meta tag points the entrypoint, CanvasKit, fonts and
// bundled assets at the versioned immutable prefix (#4218).
(function () {
  var meta = document.querySelector('meta[name="quark-asset-base"]');
  var assetBase = (meta && meta.getAttribute("content")) || "";
  var config = {
    fontFallbackBaseUrl: assetBase + "fonts/",
  };
  if (assetBase) {
    config.entrypointBaseUrl = assetBase;
    config.assetBase = assetBase;
    config.canvasKitBaseUrl = assetBase + "canvaskit/";
  }
  _flutter.loader.load({
    config: config,
    serviceWorkerSettings: {
      serviceWorkerVersion: {{flutter_service_worker_version}},
    },
  });
})();
