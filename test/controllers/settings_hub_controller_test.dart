import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/settings_hub_controller.dart';
import 'package:quark/models/settings_summary.dart';

void main() {
  test('load populates summary and clears loading', () async {
    const expected = SettingsSummary(
      healthy: true,
      diskFreeBytes: 500,
      diskTotalBytes: 1000,
      pendingRequests: 2,
      protectionLevel: 'protected',
      updateState: 'up_to_date',
    );
    final controller = SettingsHubController(
      fetchSummary: () async => expected,
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.summary, expected);
    expect(controller.isLoading, isFalse);
    expect(controller.disconnected, isFalse);
  });

  test('load marks disconnected on an unreachable error', () async {
    final controller = SettingsHubController(
      fetchSummary: () async =>
          throw http.ClientException('Connection refused'),
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.summary, isNull);
    expect(controller.disconnected, isTrue);
    expect(controller.isLoading, isFalse);
  });

  test('load leaves summary null when endpoint returns null (404)', () async {
    final controller = SettingsHubController(fetchSummary: () async => null);
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.summary, isNull);
    expect(controller.disconnected, isFalse);
  });

  test('setSearchQuery updates query and notifies only when changed', () {
    final controller = SettingsHubController(fetchSummary: () async => null);
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    controller.setSearchQuery('theme');
    controller.setSearchQuery('theme');
    controller.setSearchQuery('');

    expect(controller.searchQuery, '');
    expect(notifications, 2);
  });

  test('clear resets summary and disconnected state', () async {
    final controller = SettingsHubController(
      fetchSummary: () async => const SettingsSummary(healthy: true),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.summary, isNotNull);

    controller.clear();
    expect(controller.summary, isNull);
    expect(controller.disconnected, isFalse);
  });
}
