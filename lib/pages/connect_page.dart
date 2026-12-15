import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The page a connect QR code opens in the app on a phone (#2345): it saves
/// the Quark the code points at, pins its certificate and signs in, then
/// moves on to the Quark. The terms and anything else the router asks for
/// still come first.
///
/// Reached from the phone's camera through the `quark://app/add-quark` link,
/// not from a menu.
class ConnectPage extends StatefulWidget {
  /// Creates the page for the link the app was opened with.
  const ConnectPage({required this.uri, super.key});

  /// The link, whose query is the code's [ConnectLink].
  final Uri uri;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final _controller = ConnectController(uri: widget.uri);

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    _controller.connect();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_controller.done && mounted) context.go(destinationAfterSignIn(null));
  }

  void _signIn() => context.go(AppRoutes.login);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('connect_page'),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => ConnectQuarkStatus(
            step: _controller.step,
            quarkName: _controller.quarkName,
            error: _controller.error == null
                ? null
                : Errors.message(_controller.error, 'connect to your Quark'),
            onSignIn: _signIn,
            onClose: _signIn,
          ),
        ),
      ),
    );
  }
}
