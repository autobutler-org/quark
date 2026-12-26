import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Compact Android-only toggle for zero-Google instant chat alerts (#5525).
/// Renders nothing off Android.
class InstantChatAlertsSettingSection extends StatefulWidget {
  /// Creates the toggle section. A test may inject a fake [controller].
  const InstantChatAlertsSettingSection({this.controller, super.key});

  /// Controller managing the Android foreground service.
  final InstantChatServiceController? controller;

  @override
  State<InstantChatAlertsSettingSection> createState() =>
      _InstantChatAlertsSettingSectionState();
}

class _InstantChatAlertsSettingSectionState
    extends State<InstantChatAlertsSettingSection> {
  late final InstantChatServiceController _controller =
      widget.controller ?? InstantChatServiceController.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.start());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (!_controller.isSupported) return const SizedBox.shrink();
        return SettingsRow.toggle(
          key: const ValueKey('settings_chat_instant_alerts'),
          title: const Text('Instant chat alerts'),
          subtitle: const Text('Keep a quiet status icon while closed'),
          value: _controller.enabled,
          onChanged: _controller.hasLoaded && !_controller.isSaving
              ? (value) => unawaited(_controller.setEnabled(value))
              : null,
        );
      },
    );
  }
}
