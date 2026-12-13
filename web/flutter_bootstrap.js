{{flutter_js}}
{{flutter_build_config}}
// cspell:ignore Noto gstatic
// Flutter's default bootstrap, plus one engine setting (#4216). The engine
// downloads its Noto fallback fonts from fontFallbackBaseUrl, which defaults
// to fonts.gstatic.com: every cold start told Google the user's address, and
// with Google blocked the app drew its text blank or as boxes. web/fonts/
// carries the fallbacks the app's own text needs, under the same paths the
// engine asks for, so the Quark serves them itself. A fallback that is not
// there is a fast 404 from the Quark, and the engine moves on to the next font
// that covers the character. CanvasKit and Roboto come from the Quark too:
// `make build/frontend/web` passes --no-web-resources-cdn, which bundles both.
_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: "fonts/",
  },
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}},
  },
});
