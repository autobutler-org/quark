import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings switch for the look-back in Photos (#3497): reads the
/// account's choice and saves each flip through [LookBackController], and
/// renders `LookBackSetting` with the error under it when a save fails.
///
/// App-coupled: the controller calls the Quark. Shown while signed in, since
/// the choice belongs to the account.
///
/// ```dart
/// if (signedIn) const LookBackSettingSection()
/// ```
class LookBackSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const LookBackSettingSection({this.controller, super.key});

  /// The setting; a new [LookBackController] when null.
  final LookBackController? controller;

  @override
  State<LookBackSettingSection> createState() => LookBackSettingSectionState();
}

/// The state of [LookBackSettingSection]: the controller it made, if it made
/// one.
class LookBackSettingSectionState extends State<LookBackSettingSection> {
  late final LookBackController _controller =
      widget.controller ?? LookBackController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.loadSetting());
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
            LookBackSetting(
              enabled: c.enabled,
              onChanged: c.hasLoadedSetting && !c.isSaving
                  ? c.setEnabled
                  : null,
            ),
            if (error != null)
              Text(
                error,
                key: const ValueKey('settings_look_back_error'),
                style: TextStyle(color: QuarkTokens.of(context).error),
              ),
          ],
        );
      },
    );
  }
}
