import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/router.dart';

/// Opens the page of a file at [location], one of the `AppRoutes` file URLs,
/// over the page showing.
///
/// That page stays alive underneath, so closing the file with [leaveFilePage]
/// uncovers it as it was: scroll position, search, selection and all. `go`
/// would dispose it. In a browser the file still gets a history entry at its
/// own URL, so a reload or a shared link reopens it (#2078, #2328); `push`
/// alone would leave the address bar on the page underneath.
///
/// The future completes when the page is popped. A browser's own Back does
/// not complete it, so a page that has to catch up with what changed in the
/// file does that through `AutoRefreshMixin`, which hears of both.
Future<void> openFilePage(GoRouter router, String location, {Object? extra}) {
  _showAddressOfNextPage(router);
  return router.push<void>(location, extra: extra);
}

/// Shows the file at [location] in place of the file page showing: a renamed
/// document, the next episode. The page underneath, if any, stays there for
/// [leaveFilePage].
void replaceFilePage(GoRouter router, String location, {Object? extra}) {
  if (router.canPop()) {
    _showAddressOfNextPage(router);
    unawaited(router.replace<void>(location, extra: extra));
  } else {
    router.go(location, extra: extra);
  }
}

/// Puts the URL of the page [router] is about to push in the address bar.
void _showAddressOfNextPage(GoRouter router) {
  final delegate = router.routerDelegate;
  void onPushed() {
    delegate.removeListener(onPushed);
    _showAddressOfTopPage(router);
  }

  delegate.addListener(onPushed);
}

/// Puts the URL of the page on top in the address bar, when it was opened
/// over another.
///
/// The router reports such a page with the URL of the page underneath and the
/// state that rebuilds both. Keeping that state is what lets browser Back and
/// Forward move between the two.
void _showAddressOfTopPage(GoRouter router) {
  final delegate = router.routerDelegate;
  final top = delegate.currentConfiguration.lastOrNull;
  if (top is! ImperativeRouteMatch) return;
  // The router reports after this frame, in a callback added before this one.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (delegate.currentConfiguration.lastOrNull != top) return;
    SystemNavigator.routeInformationUpdated(
      uri: top.matches.uri,
      state: router.routeInformationProvider.value.state,
      replace: true,
    );
  });
}

/// Keeps a file's URL in the address bar when browser Back or Forward returns
/// to the entry [openFilePage] made. Add it to the binding before the app
/// runs: observers are asked in order, and it has to come before [router]'s.
///
/// The router reports that entry's state with the URL of the page underneath.
/// Handed the file's URL, it would take the two for different places and add
/// an entry of its own, which drops the file's URL and keeps Back from ever
/// getting past the file.
class FilePageHistory with WidgetsBindingObserver {
  /// Watches the browser history of [router].
  FilePageHistory(this.router);

  /// The router whose pages the entries belong to.
  final GoRouter router;

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) {
    final state = routeInformation.state;
    final underneath = state is Map ? state['location'] : null;
    if (underneath is! String ||
        underneath == routeInformation.uri.toString()) {
      return Future.value(false);
    }
    return router.routeInformationProvider.didPushRouteInformation(
      RouteInformation(uri: Uri.parse(underneath), state: state),
    );
  }
}

/// Leaves the page showing the file at [filePath], as going back: the one way
/// out that a viewer's X, its back arrow, Escape, a system back and a gesture
/// all share.
///
/// Uncovers the page the file was opened over. With nothing underneath, a
/// link or a reload, it goes to `AppRoutes.leaveFile`: the page the URL's
/// `?from=` names, or the folder holding the file.
void leaveFilePage(
  BuildContext context,
  String filePath, {
  String serial = '',
}) => leavePageFor(
  context,
  AppRoutes.leaveFile(context, filePath, serial: serial),
);

/// Leaves the page showing for the one underneath, or for [fallback] when
/// there is none, with the transition of going back either way.
///
/// The leaving page's history entry is replaced, so browser Back from the
/// next page does not reopen it.
void leavePageFor(BuildContext context, String fallback) {
  final router = GoRouter.of(context);
  if (router.canPop()) {
    Router.neglect(context, router.pop);
    _showAddressOfTopPage(router);
  } else {
    unawaited(_slideBackTo(context, router, fallback));
  }
}

/// Goes to [location] by laying it under the page showing and popping that
/// page. A plain `go` puts [location] on top of the navigator, which animates
/// it in as a new page: forward.
Future<void> _slideBackTo(
  BuildContext context,
  GoRouter router,
  String location,
) async {
  final delegate = router.routerDelegate;
  final leaving = delegate.currentConfiguration;
  final under = await router.configuration.redirect(
    context,
    router.configuration.findMatch(Uri.parse(location)),
    redirectHistory: [],
  );
  if (!context.mounted || delegate.currentConfiguration != leaving) return;

  final key = leaving.last.pageKey;
  if (under.isError || under.matches.any((match) => match.pageKey == key)) {
    // The same route shows both, so one page cannot lie under the other.
    Router.neglect(context, () => router.go(location));
    return;
  }

  // The same page key keeps the leaving page, and its state, on screen.
  final top = ImperativeRouteMatch(
    pageKey: key,
    matches: leaving,
    completer: Completer<Object?>(),
  );
  Router.neglect(
    context,
    () => unawaited(delegate.setNewRoutePath(under.push(top))),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted || delegate.currentConfiguration.lastOrNull != top) {
      return;
    }
    Router.neglect(context, router.pop);
  });
}
