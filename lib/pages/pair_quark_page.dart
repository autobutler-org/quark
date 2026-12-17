import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/pair_quark_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The page opened by a Quark pairing link or scanned QR code
/// (`<home address>/connect?id=<Quark ID>`) (#4873).
///
/// Verifies the Quark's identity against the `id` query parameter before
/// saving the address and pinning its public key, then moves on to the app's
/// landing route (which routes through terms or sign-in when needed). On a
/// mismatch, nothing is saved and the user sees the reason in plain words.
class PairQuarkPage extends StatefulWidget {
  /// Creates the pairing page for [uri].
  const PairQuarkPage({required this.uri, this.controller, super.key});

  /// The opened pairing link URI.
  final Uri uri;

  /// Optional controller override for tests.
  final PairQuarkController? controller;

  @override
  State<PairQuarkPage> createState() => _PairQuarkPageState();
}

class _PairQuarkPageState extends State<PairQuarkPage> {
  late final PairQuarkController _controller =
      widget.controller ?? PairQuarkController(uri: widget.uri);

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    _controller.pair();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_controller.done && mounted) {
      context.go(destinationAfterSignIn(null));
    }
  }

  void _goToLogin() => context.go(AppRoutes.login);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('pair_quark_page'),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => ConnectQuarkStatus(
            step: _controller.step,
            quarkName: _controller.quarkName,
            error: _controller.error == null
                ? null
                : Errors.message(_controller.error, 'pair with your Quark'),
            onSignIn: _goToLogin,
            onClose: _goToLogin,
          ),
        ),
      ),
    );
  }
}
