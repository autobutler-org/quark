import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Lookup, conversion, and canonical ordering for [GrantableApp] (#4118).
void main() {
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
    expect(GrantableApp.isAll(GrantableApp.all), isTrue);
    expect(GrantableApp.isAll(subset), isFalse);
    expect(GrantableApp.isAll(const {}), isFalse);
    expect(GrantableApp.toIds(const {}), isEmpty);
    expect(GrantableApp.orderedLabels(const {}), isEmpty);
  });
}
