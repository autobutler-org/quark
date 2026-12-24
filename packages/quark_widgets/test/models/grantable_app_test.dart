import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Every grantable app id, label, and canonical order (#4118).
void main() {
  test('lists all grantable apps in canonical order', () {
    expect(GrantableApp.values.map((app) => app.id).toList(), [
      'files',
      'photos',
      'music',
      'videos',
      'calendar',
      'docs',
      'sheets',
      'slides',
      'books',
      'chat',
      'vault',
      'feeds',
    ]);
    expect(GrantableApp.allIds, [
      for (final app in GrantableApp.values) app.id,
    ]);
    expect(GrantableApp.all, GrantableApp.values.toSet());
    expect(GrantableApp.isAll(GrantableApp.all), isTrue);
  });

  test('looks up known ids and ignores unknown ones', () {
    for (final app in GrantableApp.values) {
      expect(GrantableApp.byId(app.id), app);
    }
    expect(GrantableApp.byId('unknown'), isNull);

    expect(GrantableApp.fromIds(['vault', 'bogus', 'chat', 'chat']), {
      GrantableApp.chat,
      GrantableApp.vault,
    });
    expect(GrantableApp.fromIds(const []), isEmpty);
  });

  test('orders ids and labels canonically and checks isAll', () {
    const subset = {GrantableApp.vault, GrantableApp.photos, GrantableApp.chat};
    expect(GrantableApp.toIds(subset), ['photos', 'chat', 'vault']);
    expect(GrantableApp.orderedLabels(subset), ['Photos', 'Chat', 'Vault']);
    expect(GrantableApp.isAll(subset), isFalse);
    expect(GrantableApp.isAll(const {}), isFalse);
    expect(GrantableApp.toIds(const {}), isEmpty);
    expect(GrantableApp.orderedLabels(const {}), isEmpty);
  });
}
