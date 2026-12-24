import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_lookup_setting_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings switch for looking up lyrics online: reads the household's
/// choice and saves each flip through [LyricsLookupSettingController], and
/// renders `LyricsLookupSetting` with the error under it when a save fails.
/// It shows nothing until the Quark has said which service it names.
///
/// App-coupled: the controller calls the Quark. Shown to a signed-in admin,
/// since the household decides whether anything about its music is sent out.
///
/// ```dart
/// if (signedIn && isAdmin) const LyricsLookupSettingSection()
/// ```
class LyricsLookupSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const LyricsLookupSettingSection({this.controller, super.key});

  /// The setting; a new [LyricsLookupSettingController] when null.
  final LyricsLookupSettingController? controller;

  @override
  State<LyricsLookupSettingSection> createState() =>
      LyricsLookupSettingSectionState();
}

/// The state of [LyricsLookupSettingSection]: the controller it made, if it
/// made one.
class LyricsLookupSettingSectionState
    extends State<LyricsLookupSettingSection> {
  late final LyricsLookupSettingController _controller =
      widget.controller ?? LyricsLookupSettingController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final error = c.error;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.hasLoaded)
              LyricsLookupSetting(
                enabled: c.enabled,
                service: c.service,
                host: c.host,
                onChanged: c.isSaving ? null : c.setEnabled,
              ),
            if (error != null)
              Text(
                error,
                key: const ValueKey('settings_lyrics_lookup_error'),
                style: TextStyle(color: QuarkTokens.of(context).error),
              ),
          ],
        );
      },
    );
  }
}
