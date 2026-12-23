import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings section for chat alerts (#2427): renders `ChatAlertsSetting`
/// from [ChatAlertsController], reads the account's choices again when it
/// first shows, and saves each flip of Do Not Disturb through it.
///
/// App-coupled: the controller talks to the phone and the Quark. Shown on
/// iOS and Android while signed in to an account that has Chat.
///
/// ```dart
/// if (ChatAlertsController.instance.isSupported)
///   const ChatAlertsSettingSection()
/// ```
class ChatAlertsSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const ChatAlertsSettingSection({this.controller, super.key});

  /// The alerts; the app's [ChatAlertsController] when null.
  final ChatAlertsController? controller;

  @override
  State<ChatAlertsSettingSection> createState() =>
      ChatAlertsSettingSectionState();
}

/// The state of [ChatAlertsSettingSection]: loads the choices once.
class ChatAlertsSettingSectionState extends State<ChatAlertsSettingSection> {
  late final ChatAlertsController _alerts =
      widget.controller ?? ChatAlertsController.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_alerts.load());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _alerts,
      builder: (context, _) => ChatAlertsSetting(
        doNotDisturb: _alerts.doNotDisturb,
        onDoNotDisturbChanged: _alerts.hasLoaded && !_alerts.isSaving
            ? _alerts.setDoNotDisturb
            : null,
        blocked: _alerts.isBlocked,
        onAllow: _alerts.isAllowed ? null : _alerts.requestPermission,
        error: _alerts.error,
      ),
    );
  }
}
