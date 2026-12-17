// Host-side integration_test driver for `flutter drive`.
//
// Captures the JSON payload published on `binding.reportData` (including
// frame-timing percentiles and budget evaluation) and writes it to disk even
// when a budget assertion fails, so CI can upload the report and render it in
// the job summary.
//
// Configure the output file with `PHOTOS_SCALE_REPORT_PATH` (default:
// `build/photos_scale_report.json`).
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

const _defaultReportPath = 'build/photos_scale_report.json';
const _prettyJson = JsonEncoder.withIndent('  ');

Future<void> main() async {
  final reportPath =
      Platform.environment['PHOTOS_SCALE_REPORT_PATH'] ?? _defaultReportPath;

  await integrationDriver(
    timeout: const Duration(minutes: 25),
    writeResponseOnFailure: true,
    responseDataCallback: (Map<String, dynamic>? data) async {
      if (data == null || data.isEmpty) {
        stderr.writeln('Warning: integration test returned no reportData.');
        return;
      }
      final file = File(reportPath);
      await file.parent.create(recursive: true);
      await file.writeAsString('${_prettyJson.convert(data)}\n');
      print('Wrote photos scale report to ${file.path}');
    },
  );
}
