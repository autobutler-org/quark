# Frontend

The client is one Flutter app (`lib/`) for web, iOS and Android, plus independent packages under `packages/` in a
single Dart pub workspace. The web build is compiled into `internal/server/public/` and embedded in the Go
binary, so the device serves its own UI.

## Layers

```mermaid
flowchart TB
    subgraph app["lib/ — the app"]
        main["main.dart<br/>root wiring"]
        router["router.dart<br/>go_router, AppRoutes, auth redirect"]
        pages["pages/<br/>thin StatefulWidgets"]
        appWidgets["widgets/<br/>app-coupled widgets"]
        controllers["controllers/<br/>ChangeNotifier per page"]
        services["services/<br/>HTTP + WebSocket clients"]
        models["models/"]
        utils["utils/<br/>Errors, AutoRefreshMixin, config"]
    end

    subgraph packages["packages/ — no app imports"]
        qw["quark_widgets<br/>visual components + QuarkTokens"]
        dt["data_table<br/>headless sheet engine"]
        qf["quark_formula<br/>formula parser"]
        qi["quark_icons<br/>icon font"]
    end

    backend[["Quark backend<br/>/api/v1"]]

    main --> router --> pages
    pages --> controllers --> services --> backend
    pages --> qw
    pages --> appWidgets --> qw
    controllers --> models
    services --> models
    pages --> utils
    dt --> qf
    qw --> qi
    pages -. sheets editor .-> dt
```

## Page anatomy

The target shape, which the decoupling work (#1600) is moving every page toward:

```mermaid
flowchart LR
    page["Page<br/>(StatefulWidget)"] -- owns --> ctrl["Controller<br/>ChangeNotifier"]
    ctrl -- "injected fns<br/>default → static service calls" --> svc["Service"]
    ctrl -- notifyListeners --> lb["ListenableBuilder"]
    lb --> w["quark_widgets<br/>data in"]
    w -- "callbacks out" --> page
    page -- "controller.method()" --> ctrl
    page -- "context.go / push" --> nav(["go_router"])
    events(["EventsService stream"]) --> ctrl
```

- Package widgets take immutable data and callbacks; they never fetch, navigate, or read global state.
- Controllers take their service calls as function parameters, so tests pass fakes without a mocking library.
- Pages with a refresh action use `AutoRefreshMixin` and `RefreshIconButton`.
- Every user-facing error string comes from `Errors` in `lib/utils/error_text.dart`.

Controllers exist today for files, photos, calendar, jobs, trash, users, and account requests; the remaining pages are
still coupled, and [`lib/widgets/README.md`](../../lib/widgets/README.md) tracks which.

## Services and the network

`AuthenticatedService` is the mixin every service uses: one shared `http.Client` (trusting the device's
self-signed certificate on native platforms), bearer auth from `AppSettings`, and a single `401` path back to
login. That trust is pinned (#2721): the first self-signed certificate a saved Quark presents has its SHA-256
stored in `AppSettings`, and every certificate callback — the shared client, the events WebSocket, the media
proxy, the app-wide `HttpOverrides` — refuses any other through `local_trust_pin_io.dart` until the user picks
**Forget certificate** on that host. The browser owns TLS on web, so nothing is pinned there. `EventsService` keeps one WebSocket to `/api/v1/events` and rebroadcasts `FileEvent`s to whoever listens.
Anything touching `dart:io` or the browser sits behind a conditional import (`foo_io.dart` / `foo_web.dart` /
`foo_stub.dart`) — `upload_chunk_source`, `ws_connect`, `local_media_proxy`.

## HDR photos

The Quark marks a photo HDR when it carries a gain map (`IsHDR` in `pkg/util/photoutil/hdr.go`, the `hdr` field
of `GET /photos/metadata`). Drawing one in HDR is beyond Flutter's engine on every platform (#4193): as of Flutter
3.50, `dart:ui` has no extended-dynamic-range output and does not decode gain maps, so `Image.memory` always
shows the SDR base image. The only color work past sRGB is wide gamut (Display P3) on iOS with Impeller, which is
more color, not more brightness.

So the viewer hands an HDR photo to the platform's own image view, laid over Flutter's image of the same bytes
(`HdrPhotoLayer` in `lib/widgets/image_viewer/`, behind a conditional import):

| Platform | HDR today | How, or why not |
| -------- | --------- | --------------- |
| Web | Yes, on an HDR screen (`(dynamic-range: high)`) in a browser that renders gain maps, such as Chrome | An `<img>` of the original's bytes through `HtmlElementView`. A HEIC is shown from its JPEG preview, which has no gain map, so it stays SDR. |
| iOS | Yes, on an HDR screen (`potentialEDRHeadroom > 1`) on iOS 17+ | A `UIImageView` with `preferredImageDynamicRange = .high` as a `UiKitView` platform view. Ultra HDR JPEGs and HDR HEIC originals are decoded natively with their gain map (#4502). |
| Android | Yes, on an HDR screen (`Display.isHdrSdrRatioAvailable`) on Android 14+ | An `ImageView` decoded with `ImageDecoder` via hybrid composition (`PlatformViewLink` / `AndroidViewSurface`) while the activity window's color mode is set to `ActivityInfo.COLOR_MODE_HDR` (#4503). |
| Linux, macOS, Windows desktop | No | No platform view for images; waits on engine support. |

Where HDR cannot be shown, the badge only marks the photo and Flutter's SDR image is what the user sees, as before.
Downloads and copies serve the original, so the gain map is kept.

## Routing

All routes are constants on `AppRoutes` in `lib/router.dart`, with `PathUrlStrategy` for clean URLs.

```mermaid
flowchart LR
    start([app start]) --> redirect{"_authRedirect"}
    redirect -- "no Quark configured" --> setup["/setup"]
    redirect -- "not signed in" --> login["/login"]
    login --> recover["/recover"]
    login --> request["/request-account"]
    redirect -- signed in --> files["/files, /files/*path"]
    files --> view["/view · /edit<br/>viewers and editors"]
    files --- photos["/photos?album="] & calendar["/calendar/:view?date="] & docs["/docs"] & sheets["/sheets"]
    files --- trash["/trash"] & jobs["/jobs"] & devices["/devices"] & health["/health"]
    files --- vault["/vault"] & users["/users"] & settings["/settings"]
```

Top-level pages switch with `context.go` and share the drawer; drill-downs use `context.push`, which does not
update the address bar.
A file's page is the exception: `openFilePage` lays it over the page it was opened from and gives it its own URL, and
`leaveFilePage` closes it (#5724).

## Widget package

`packages/quark_widgets` is built to be published on its own. Each widget ships as a set: its file under
`lib/src/<group>/`, a barrel export, a test at 360x640 and 1280x800, and a `registry.dart` entry in the widget
gallery example. Colors, radii and spacing come from `QuarkTokens` through the theme. Tappable parts carry
deterministic `ValueKey`s so Flutter Probe scripts can drive them.
