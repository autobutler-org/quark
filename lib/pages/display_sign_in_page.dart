import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/display_sign_in_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The page a screen's QR code opens on the phone (#3435): it asks whether to
/// sign in the screen, such as a photo frame, and approves the screen's code
/// with a view-only sign-in of this account.
///
/// Reached from the phone's camera, not from a menu, so leaving goes to Files.
class DisplaySignInPage extends StatefulWidget {
  /// Creates the page for the screen showing [code], read from the
  /// [AppRoutes.displayCodeParam] query parameter.
  const DisplaySignInPage({required this.code, super.key});

  /// The screen's code, or null when the address carried none.
  final String? code;

  @override
  State<DisplaySignInPage> createState() => _DisplaySignInPageState();
}

class _DisplaySignInPageState extends State<DisplaySignInPage> {
  late final _controller = DisplaySignInController(code: widget.code);

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _leave() => context.go(AppRoutes.files);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => DisplaySignInPrompt(
            status: _controller.status,
            shared: _controller.shared,
            error: _controller.error == null
                ? null
                : Errors.message(_controller.error, 'sign in the screen'),
            onApprove: _controller.approve,
            onCancel: _leave,
            onDone: _leave,
          ),
        ),
      ),
    );
  }
}
