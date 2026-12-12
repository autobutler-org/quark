import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/trips_controller.dart';
import 'package:quark/models/trip.dart';

Trip _trip(String id, {bool hidden = false}) => Trip(
  id: id,
  start: DateTime.utc(2025, 6, 12),
  end: DateTime.utc(2025, 6, 14),
  count: 12,
  coverSerial: 'sd1',
  coverRelPath: 'trip/$id.jpg',
  place: 'Lisbon, Portugal',
  hidden: hidden,
);

void main() {
  test('lists visible trips, and hidden ones on request', () async {
    final controller = TripsController(
      getTrips: () async => TripsOverview(
        enabled: true,
        home: const TripHome(lat: 1, lon: 2),
        trips: [_trip('2025-06-12'), _trip('2024-08-02', hidden: true)],
      ),
      thumbnailUrl: (path, {serial, size}) => Uri.parse('/t/$serial/$path'),
    );

    await controller.load();

    expect(controller.items.map((t) => t.id), ['2025-06-12']);
    expect(controller.hiddenCount, 1);
    expect(controller.items.single.title, 'Lisbon, Portugal');
    expect(
      controller.coverUrl('2025-06-12'),
      Uri.parse('/t/sd1/trip/2025-06-12.jpg'),
    );

    controller.toggleShowHidden();
    expect(controller.items.map((t) => t.id), ['2025-06-12', '2024-08-02']);
    expect(controller.items.last.hidden, isTrue);
  });

  test('confirming the suggestion saves it as home and reloads', () async {
    TripHome? saved;
    var loads = 0;
    final controller = TripsController(
      getTrips: () async {
        loads++;
        return saved == null
            ? const TripsOverview(
                enabled: true,
                suggestedHome: TripHome(lat: 55.95, lon: -3.19),
              )
            : TripsOverview(enabled: true, home: saved, trips: [_trip('a')]);
      },
      setHome: (home) async => saved = home,
    );
    await controller.load();

    await controller.useSuggestedHome();

    expect(saved?.lat, 55.95);
    expect(loads, 2);
    expect(controller.items, hasLength(1));
  });

  test('keeps the last trips and records a failed load', () async {
    var fail = false;
    final controller = TripsController(
      getTrips: () async {
        if (fail) throw Exception('down');
        return TripsOverview(enabled: true, trips: [_trip('a')]);
      },
    );
    await controller.load();
    fail = true;

    await controller.load();

    expect(controller.error, isNotNull);
    expect(controller.items, hasLength(1));
  });
}
