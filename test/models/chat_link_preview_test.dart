import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/utils/chat_config.dart';

/// Page text in a preview is untrusted (#4637): it is cleaned and cut on
/// the sender's device and again on every reader's.
void main() {
  test('clean folds whitespace and strips control and direction marks', () {
    expect(
      ChatLinkPreview.clean('  Pay\u202e here\n\tnow\u0000 ', 100),
      'Pay here now',
    );
    expect(ChatLinkPreview.clean(' \n ', 100), isNull);
    expect(ChatLinkPreview.clean(null, 100), isNull);
  });

  test('clean cuts at whole characters, with an ellipsis', () {
    final cut = ChatLinkPreview.clean('😀' * 10, 5)!;
    expect(cut, '${'😀' * 4}…');
    expect(cut.runes.length, 5);
  });

  test('a reader cuts a sender\'s overlong text too', () {
    final preview = ChatLinkPreview.fromJson({
      'url': 'https://example.com/',
      'title': 'x' * 5000,
      'site': 'y' * 5000,
      'description': 'z' * 5000,
      'image': '%%% not base64',
    })!;
    expect(preview.title!.runes.length, ChatConfig.linkPreviewTitleMaxLength);
    expect(preview.siteName!.runes.length, ChatConfig.linkPreviewSiteMaxLength);
    expect(
      preview.description!.runes.length,
      ChatConfig.linkPreviewDescriptionMaxLength,
    );
    expect(preview.image, isNull);
  });

  test('only an http(s) address with a host is a preview', () {
    for (final url in ['ftp://example.com/', 'https://', 'data:text/html,x']) {
      expect(ChatLinkPreview.fromJson({'url': url}), isNull, reason: url);
    }
  });
}
