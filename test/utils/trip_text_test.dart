import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/trip.dart';
import 'package:quark/utils/trip_text.dart';

Trip _trip(
  DateTime start,
  DateTime end, {
  String name = '',
  String place = '',
  int count = 2,
}) => Trip(
  id: 'x',
  start: start,
  end: end,
  count: count,
  coverSerial: '',
  coverRelPath: '',
  name: name,
  place: place,
);

void main() {
  test('dates read as short as is clear', () {
    expect(
      TripText.dates(
        _trip(DateTime.utc(2025, 6, 12, 9), DateTime.utc(2025, 6, 19, 20)),
      ),
      '12–19 Jun 2025',
    );
    expect(
      TripText.dates(
        _trip(DateTime.utc(2025, 6, 28), DateTime.utc(2025, 7, 3)),
      ),
      '28 Jun – 3 Jul 2025',
    );
    expect(
      TripText.dates(
        _trip(DateTime.utc(2024, 12, 28), DateTime.utc(2025, 1, 3)),
      ),
      '28 Dec 2024 – 3 Jan 2025',
    );
  });

  test('the title is the name, else the place, else the dates', () {
    final start = DateTime.utc(2025, 6, 12), end = DateTime.utc(2025, 6, 14);
    expect(
      TripText.title(_trip(start, end, name: 'Lisbon', place: 'Porto')),
      'Lisbon',
    );
    expect(TripText.title(_trip(start, end, place: 'Porto')), 'Porto');
    expect(TripText.title(_trip(start, end)), '12–14 Jun 2025');
    expect(
      TripText.subtitle(_trip(start, end, count: 340)),
      '12–14 Jun 2025 · 340 photos',
    );
  });

  test('home says where home is, or asks about the suggestion', () {
    expect(
      TripText.home(
        const TripsOverview(
          enabled: true,
          home: TripHome(lat: 1, lon: 2, radiusKm: 50),
          homePlace: 'Edinburgh, United Kingdom',
        ),
      ),
      contains('near Edinburgh, United Kingdom'),
    );
    expect(
      TripText.home(
        const TripsOverview(
          enabled: true,
          suggestedHome: TripHome(lat: 1, lon: 2),
          homePlace: 'Edinburgh, United Kingdom',
        ),
      ),
      contains('Is that home?'),
    );
  });
}
