import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/share_links_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Share links card on the Account tab of Settings (#1338): every expiring
/// public share link the signed-in account manages (all links on the Quark for
/// an admin), with copy, extend, and remove controls.
///
/// Owns a [ShareLinksController] unless [controller] is supplied by a test.
class ShareLinksSection extends StatefulWidget {
  /// Creates the section, using the real service unless [controller] is given.
  const ShareLinksSection({this.controller, super.key});

  /// Injected for tests. Created and disposed here when null.
  final ShareLinksController? controller;

  @override
  State<ShareLinksSection> createState() => _ShareLinksSectionState();
}

class _ShareLinksSectionState extends State<ShareLinksSection> {
  late final ShareLinksController _controller =
      widget.controller ??
      ShareLinksController(selfUsername: AppSettings.instance.username);
  String? _actionError;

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

  Future<void> _extend(int id, ShareLinkExpiry expiry) async {
    final err = await _controller.extend(id, expiry);
    if (!mounted) return;
    setState(() {
      _actionError = err == null
          ? null
          : Errors.message(err, 'extend the share link');
    });
  }

  Future<void> _revoke(int id) async {
    final link = _controller.links.where((l) => l.id == id).firstOrNull;
    final itemName = link?.name ?? 'this item';
    final confirmed = await confirmDestructive(
      context,
      title: 'Remove share link for $itemName?',
      body:
          'Anyone who has this link will no longer be able to open $itemName.',
      keyPrefix: 'revoke_share_link',
      confirmLabel: 'Remove',
    );
    if (!confirmed || !mounted) return;
    final err = await _controller.revoke(id);
    if (!mounted) return;
    setState(() {
      _actionError = err == null
          ? null
          : Errors.message(err, 'remove the share link');
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final loadError = _controller.error;
        return ShareLinksCard(
          links: _controller.toItems(),
          isLoading: _controller.isLoading,
          error:
              _actionError ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load share links')),
          busyIds: _controller.busyIds,
          onRefresh: _controller.load,
          onCopy: (url) => copyToClipboard(context, url),
          onExtend: _extend,
          onRevoke: _revoke,
          copyUnavailableReason: clipboardUnavailableReason,
        );
      },
    );
  }
}
