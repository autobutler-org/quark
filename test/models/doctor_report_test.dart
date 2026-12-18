import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/doctor_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('parses a complete doctor report and maps to widget items', () {
    final report = DoctorReport.fromJson({
      'checkedAt': '2026-08-28T22:10:00Z',
      'summary': {'ok': 1, 'degraded': 1, 'unavailable': 1},
      'features': [
        {
          'id': 'video.thumbnails',
          'name': 'Video thumbnails',
          'description': 'Preview images for videos.',
          'status': 'ok',
          'impact': 'Videos show a generic placeholder.',
          'checks': <String>[],
        },
        {
          'id': 'photos.raw',
          'name': 'RAW photo previews',
          'description': 'Generate RAW previews.',
          'status': 'degraded',
          'impact': 'RAW files without previews fail.',
          'checks': ['raw.converter'],
        },
        {
          'id': 'future.capability',
          'name': 'Future capability',
          'description': 'Added on a newer server.',
          'status': 'mystery_status',
          'impact': 'Needs a future binary.',
          'checks': ['bin.future_unknown'],
        },
      ],
      'checks': [
        {
          'id': 'raw.converter',
          'name': 'RAW converter',
          'kind': 'binary',
          'status': 'degraded',
          'detail': 'neither dcraw nor exiftool found on PATH',
          'fix': {
            'summary': 'Install dcraw or exiftool',
            'command': 'sudo apt install dcraw',
            'url': 'https://exiftool.org/',
          },
        },
        {
          'id': 'bin.future_unknown',
          'name': 'future-bin',
          'kind': 'future_kind',
          'status': 'unavailable',
          'detail': 'not installed',
        },
      ],
    });

    expect(report.checkedAt, DateTime.utc(2026, 8, 28, 22, 10));
    expect(report.summary.ok, 1);
    expect(report.summary.degraded, 1);
    expect(report.summary.unavailable, 1);
    expect(report.features, hasLength(3));
    expect(report.features[0].checks, isEmpty);
    expect(report.features[1].status, DoctorStatus.degraded);
    // Unknown wire statuses fold into unavailable (no unknown status).
    expect(report.features[2].status, DoctorStatus.unavailable);

    final widgetFeatures = report.toFeatureItems();
    expect(widgetFeatures[0].status, FeatureHealthStatus.ok);
    expect(widgetFeatures[1].status, FeatureHealthStatus.degraded);
    expect(widgetFeatures[2].status, FeatureHealthStatus.unavailable);

    final widgetChecks = report.toCheckItems();
    expect(widgetChecks, hasLength(2));
    expect(widgetChecks[0].fix?.command, 'sudo apt install dcraw');
    expect(widgetChecks[1].id, 'bin.future_unknown');
    expect(widgetChecks[1].fix, isNull);
  });

  test('handles missing and null fields cleanly', () {
    final report = DoctorReport.fromJson({});
    expect(report.checkedAt, isNull);
    expect(report.summary.ok, 0);
    expect(report.features, isEmpty);
    expect(report.checks, isEmpty);
  });
}
