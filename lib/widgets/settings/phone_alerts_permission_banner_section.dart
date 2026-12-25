import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// App-coupled wrapper around [PhoneAlertsPermissionBanner] (#5469).
///
/// Renders nothing off mobile or when OS notifications are already allowed.
class PhoneAlertsPermissionBannerSection extends StatefulWidget {
  /// Creates the section. A test may inject a fake [controller].
  const PhoneAlertsPermissionBannerSection({this.controller, super.key});

  /// The permission controller; defaults to
  /// [LocalAlertsPermissionController.instance].
  final LocalAlertsPermissionController? controller;

  @override
  State<PhoneAlertsPermissionBannerSection> createState() =>
      _PhoneAlertsPermissionBannerSectionState();
}

class _PhoneAlertsPermissionBannerSectionState
    extends State<PhoneAlertsPermissionBannerSection> {
  late final LocalAlertsPermissionController _controller =
      widget.controller ?? LocalAlertsPermissionController.instance;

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
        if (!_controller.isSupported ||
            !_controller.hasLoaded ||
            _controller.isAllowed) {
          return const SizedBox.shrink();
        }
        return PhoneAlertsPermissionBanner(
          blocked: _controller.isBlocked,
          onAllow: _controller.isBlocked ? null : _controller.requestPermission,
        );
      },
    );
  }
}
