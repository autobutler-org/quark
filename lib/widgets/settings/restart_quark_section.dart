import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/utils/confirm_restart.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The admin's **Restart** card on the settings page (#4019), which restarts
/// the device, or only the Quark where it can't reboot its device (#5930).
///
/// Owns a [RestartController]. Asks first, shows "Restarting…" until the
/// Quark is back, then says so and how a waiting update ended. Renders nothing
/// unless the Quark says it will come back after a restart.
///
/// Key prefixes: `restart_quark_button`.
class RestartQuarkSection extends StatefulWidget {
  /// Creates the section, with the real services unless [controller] is
  /// given.
  const RestartQuarkSection({
    this.controller,
    this.embedded = false,
    super.key,
  });

  /// Injected for tests. Created and disposed here when null.
  final RestartController? controller;

  /// When true, renders a titled card directly inside a parent [QuarkSection]
  /// instead of nesting another [QuarkSection].
  final bool embedded;

  @override
  State<RestartQuarkSection> createState() => _RestartQuarkSectionState();
}

class _RestartQuarkSectionState extends State<RestartQuarkSection> {
  late final RestartController _controller =
      widget.controller ?? RestartController();

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _restart() async {
    if (!await confirmRestart(context, _controller)) return;
    await _controller.restart();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final unavailableReason = _controller.unavailableReason;
        if (!_controller.isAvailable && unavailableReason == null) {
          return const SizedBox.shrink();
        }
        final tokens = QuarkTokens.of(context);
        final error = _controller.error;
        final busy = _controller.isBusy;
        final outcome = _controller.outcome;
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.embedded) ...[
              Text(
                'Restart',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              SizedBox(height: tokens.spacingXs),
            ],
            if (unavailableReason != null)
              Text(
                unavailableReason,
                key: const ValueKey('restart_quark_unavailable'),
              )
            else
              const Text('A restart can help if something stops working.'),
            SizedBox(height: tokens.spacingSm),
            FilledButton.icon(
              key: const ValueKey('restart_quark_button'),
              onPressed: unavailableReason != null || busy ? null : _restart,
              icon: const Icon(QuarkIcons.restart),
              label: const Text('Restart'),
            ),
            if (_controller.isRestarting) ...[
              SizedBox(height: tokens.spacingSm),
              Row(
                children: [
                  const QuarkLoader(size: 20),
                  SizedBox(width: tokens.spacingSm),
                  const Flexible(child: Text('Restarting…')),
                ],
              ),
            ],
            if (outcome != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(outcome),
            ],
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        );
        if (widget.embedded) {
          return Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingMd),
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingMd),
                child: content,
              ),
            ),
          );
        }
        return SettingsCallout(title: 'Restart', child: content);
      },
    );
  }
}
