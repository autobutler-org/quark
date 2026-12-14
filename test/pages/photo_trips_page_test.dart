import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/trips_controller.dart';
import 'package:quark/models/trip.dart';
import 'package:quark/pages/photo_trips_page.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #4187: Trips asks about home first, lists trips once home is set, and
/// says how to turn them on for an account whose photo map is off.
void main() {
  Future<void> pumpPage(
    WidgetTester tester,
    TripsController controller, {
    Size size = const Size(390, 844),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(home: PhotoTripsPage(controller: controller)),
    );
    await tester.pumpAndSettle();
  }

  final trip = Trip(
    id: '2025-06-12',
    start: DateTime.utc(2025, 6, 12),
    end: DateTime.utc(2025, 6, 19),
    count: 340,
    coverSerial: '',
    coverRelPath: 'trip/cover.jpg',
    place: 'Lisbon, Portugal',
  );

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('offers the suggested home and saves it at $size', (
      tester,
    ) async {
      TripHome? saved;
      final controller = TripsController(
        getTrips: () async => saved == null
            ? const TripsOverview(
                enabled: true,
                suggestedHome: TripHome(lat: 55.95, lon: -3.19),
                homePlace: 'Edinburgh, United Kingdom',
              )
            : TripsOverview(
                enabled: true,
                home: saved,
                homePlace: 'Edinburgh, United Kingdom',
                trips: [trip],
              ),
        setHome: (home) async => saved = home,
        thumbnailUrl: (path, {serial, size}) => Uri.parse('/t/$path'),
      );
      await pumpPage(tester, controller, size: size);

      expect(find.textContaining('Is that home?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('trip_home_confirm')));
      await tester.pumpAndSettle();

      expect(saved?.lat, 55.95);
      expect(find.text('Lisbon, Portugal'), findsOneWidget);
      expect(find.text('12–19 Jun 2025 · 340 photos'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('says how to turn trips on when the photo map is off', (
    tester,
  ) async {
    final controller = TripsController(
      getTrips: () async => const TripsOverview(enabled: false),
    );
    await pumpPage(tester, controller);

    expect(find.byKey(const ValueKey('trip_home_card')), findsNothing);
    expect(find.textContaining('Turn on the photo map'), findsOneWidget);
  });
}
