import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'tap_target_guidelines.dart';

export 'tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// Pumps [child] inside a [MaterialApp] with Quark's theme.
///
/// Sizes the test view via [setViewport] when [size] is given. Leave [settle]
/// false when the widget keeps an animation running (such as a progress bar or
/// spinner), where `pumpAndSettle` would time out.
Future<void> pumpApp(
  WidgetTester tester,
  Widget child, {
  Size? size,
  Brightness brightness = Brightness.dark,
  QuarkThemeColor themeColor = QuarkThemeColor.classic,
  ThemeData? theme,
  bool scaffold = false,
  TransitionBuilder? builder,
  GlobalKey<ScaffoldMessengerState>? scaffoldMessengerKey,
  bool settle = false,
}) async {
  if (size != null) setViewport(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme:
          theme ??
          QuarkTheme.from(themeColor.tokensFor(brightness), brightness),
      builder: builder,
      scaffoldMessengerKey: scaffoldMessengerKey,
      home: scaffold ? Scaffold(body: child) : child,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

/// Pumps a [GoRouter] rooted at [initialLocation] inside [MaterialApp.router]
/// with Quark's theme, disposing the router on teardown.
Future<GoRouter> pumpRouted(
  WidgetTester tester, {
  required String initialLocation,
  required List<RouteBase> routes,
  Size? size,
  Brightness brightness = Brightness.dark,
  QuarkThemeColor themeColor = QuarkThemeColor.classic,
  ThemeData? theme,
  ThemeData? darkTheme,
  bool settle = true,
  void Function(GoRouter router)? beforeApp,
}) async {
  if (size != null) setViewport(tester, size);
  final router = GoRouter(initialLocation: initialLocation, routes: routes);
  addTearDown(router.dispose);
  beforeApp?.call(router);
  await tester.pumpWidget(
    MaterialApp.router(
      theme:
          theme ??
          QuarkTheme.from(themeColor.tokensFor(brightness), brightness),
      darkTheme: darkTheme,
      routerConfig: router,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return router;
}

/// Runs [body] against both [narrowViewport] and [wideViewport], configuring
/// each test view through [setViewport].
void testBothViewports(
  String description,
  Future<void> Function(WidgetTester tester, Size size) body,
) {
  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';
    testWidgets('$description ($label)', (tester) async {
      setViewport(tester, size);
      await body(tester, size);
    });
  }
}

/// Turns on the platform's reduce-motion flag (iOS Reduce Motion) for the rest
/// of the test (#2607).
void reduceMotion(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(reduceMotion: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}
