import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connect_phone_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Connect a phone (#2345): the browser shows a QR code that the phone's
/// camera opens in the Quark app, which saves this Quark, pins its
/// certificate and signs in as this account.
///
/// A drill-down from Settings' Account tab and from the new owner's welcome
/// on Files, reached with `context.push`. The browser only shows the code; it
/// never scans one.
class ConnectPhonePage extends StatefulWidget {
  /// Creates the page.
  const ConnectPhonePage({super.key});

  @override
  State<ConnectPhonePage> createState() => _ConnectPhonePageState();
}

class _ConnectPhonePageState extends State<ConnectPhonePage> {
  final _controller = ConnectPhoneController();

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('connect_phone_page'),
      appBar: ChromeAppBar(title: const Text('Connect a phone')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => ConnectPhonePanel(
                link: _controller.link,
                remaining: _controller.remaining,
                isLoading: _controller.isLoading,
                error: _controller.error == null
                    ? null
                    : Errors.message(_controller.error, 'make a code'),
                onNewCode: _controller.load,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
