import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/google_drive_import_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Drill-down screen under Settings for importing a Google Drive ("My Drive")
/// library onto the Quark as a one-time snapshot (#3985).
///
/// Composes [QuarkGoogleDriveImportView] over [GoogleDriveImportController]
/// and handles browser OAuth launch and navigation to imported folders and
/// `Import report.txt`.
class GoogleDriveImportPage extends StatefulWidget {
  /// Creates the Google Drive import page.
  const GoogleDriveImportPage({
    this.controller,
    this.launchExternalUrl,
    super.key,
  });

  /// Optional controller override for tests.
  final GoogleDriveImportController? controller;

  /// Optional URL launcher override for tests.
  final Future<bool> Function(Uri uri)? launchExternalUrl;

  @override
  State<GoogleDriveImportPage> createState() => _GoogleDriveImportPageState();
}

class _GoogleDriveImportPageState extends State<GoogleDriveImportPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final GoogleDriveImportController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? GoogleDriveImportController();
    super.initState();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  Future<void> _openAuthUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    final launcher = widget.launchExternalUrl;
    if (launcher != null) {
      await launcher(uri);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _startRelayAuth() async {
    final session = await _controller.startRelayAuth();
    if (session != null && mounted) {
      await _openAuthUrl(session.authUrl);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('google_drive_import_page'),
      appBar: const ChromeAppBar(title: Text('Import from Google Drive')),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: manualRefresh,
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) => QuarkGoogleDriveImportView(
              isLoading: _controller.isLoading,
              isSubmitting: _controller.isSubmitting,
              error: _controller.error,
              relayConfigured: _controller.relayConfigured,
              drives: _controller.drives,
              selectedDriveSerial: _controller.selectedDriveSerial,
              authSession: _controller.authSession,
              jobs: _controller.jobs,
              onSelectDrive: _controller.selectDrive,
              onStartRelayAuth: _startRelayAuth,
              onStartDesktopAuth: _controller.startDesktopAuth,
              onOpenAuthUrl: _openAuthUrl,
              onCompleteRelayImport: _controller.completeRelayImport,
              onCompleteDesktopImport: _controller.completeDesktopImport,
              onResetAuth: _controller.resetAuth,
              onResumeJob: _controller.resumeJob,
              onCancelJob: _controller.cancelJob,
              onOpenDestinationFolder: (serial, relPath) =>
                  context.go(AppRoutes.filesPath(relPath, serial: serial)),
              onOpenReportFile: (serial, reportPath) => openFilePage(
                GoRouter.of(context),
                AppRoutes.viewFilePath(reportPath, serial: serial),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
