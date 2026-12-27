import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Closes the file `openFilePage` opened over a page, and lets that page
/// refresh (#5728).
///
/// [browserBack] closes it as a browser's own Back does: the router is handed
/// the pages without the file, and nothing pops it.
Future<void> closeFile(
  WidgetTester tester,
  GoRouter router, {
  bool browserBack = false,
}) async {
  // The refresh debounce reads the real clock, which pumping does not move.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1100)),
  );
  if (browserBack) {
    final delegate = router.routerDelegate;
    final pages = delegate.currentConfiguration;
    await delegate.setNewRoutePath(pages.remove(pages.last));
  } else {
    router.pop();
  }
  await tester.pumpAndSettle();
}
