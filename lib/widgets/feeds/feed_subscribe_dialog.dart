import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/feeds/feed_publish_groups_field.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the Add Subscription dialog (#3716). [publishGroups] offers an admin
/// the Quark's groups to publish the feed to (#5175); null for anyone else.
Future<FeedSubscription?> showFeedSubscribeDialog(
  BuildContext context, {
  required List<String> existingFolders,
  List<PrincipalItem>? publishGroups,
  required Future<FeedSubscription> Function({
    required String url,
    required String name,
    required String folder,
    required bool discover,
    required List<int> groupIds,
  })
  onSubscribe,
}) => showDialog<FeedSubscription>(
  context: context,
  builder: (ctx) => FeedSubscribeDialog(
    existingFolders: existingFolders,
    publishGroups: publishGroups,
    onSubscribe: onSubscribe,
  ),
);

/// Dialog for subscribing by feed or site URL with HTML discovery and HTTP 409
/// multi-candidate feed selection (#3716).
///
/// Keys: `feed_subscribe_url`, `feed_subscribe_name`, `feed_subscribe_folder`,
/// `feed_publish_groups_help` and `principal_option_group_<id>` (admins only,
/// #5175),
/// `feed_subscribe_candidates`, `feed_candidate_<index>`,
/// `feed_subscribe_error`, `feed_subscribe_cancel` and
/// `feed_subscribe_submit`.
class FeedSubscribeDialog extends StatefulWidget {
  /// Creates an Add Subscription dialog.
  const FeedSubscribeDialog({
    required this.existingFolders,
    required this.onSubscribe,
    this.publishGroups,
    super.key,
  });

  /// Existing folder names offered as quick-select chips.
  final List<String> existingFolders;

  /// The groups an admin may publish the feed to; null hides the choice.
  final List<PrincipalItem>? publishGroups;

  /// Callback performing the subscription API call.
  final Future<FeedSubscription> Function({
    required String url,
    required String name,
    required String folder,
    required bool discover,
    required List<int> groupIds,
  })
  onSubscribe;

  @override
  State<FeedSubscribeDialog> createState() => _FeedSubscribeDialogState();
}

class _FeedSubscribeDialogState extends State<FeedSubscribeDialog> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _folderController = TextEditingController();

  bool _submitting = false;
  Set<int> _groupIds = const {};
  String? _errorMessage;
  List<FeedCandidate> _candidates = const [];

  @override
  void dispose() {
    _urlController.dispose();
    _nameController.dispose();
    _folderController.dispose();
    super.dispose();
  }

  String _normalizedUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.hasScheme) {
      return trimmed;
    }
    return 'https://$trimmed';
  }

  Future<void> _submit({
    required String targetUrl,
    required bool discover,
  }) async {
    final url = _normalizedUrl(targetUrl);
    final uri = Uri.tryParse(url);
    final scheme = uri?.scheme.toLowerCase();
    if (url.isEmpty ||
        uri == null ||
        (scheme != 'http' && scheme != 'https') ||
        uri.host.isEmpty) {
      setState(() {
        _errorMessage =
            'Enter a valid http:// or https:// website or feed URL.';
      });
      return;
    }

    setState(() {
      _submitting = true;
      _errorMessage = null;
    });

    try {
      final created = await widget.onSubscribe(
        url: url,
        name: _nameController.text.trim(),
        folder: _folderController.text.trim(),
        discover: discover,
        groupIds: _groupIds.toList(growable: false),
      );
      if (!mounted) return;
      Navigator.of(context).pop(created);
    } on FeedCandidatesException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _candidates = e.candidates;
        _errorMessage = e.candidates.isEmpty
            ? Errors.message(e, 'find a feed at that address')
            : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorMessage = Errors.message(e, 'subscribe to feed');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return AlertDialog(
      title: const Text('Subscribe to feed'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              TextField(
                key: const ValueKey('feed_subscribe_url'),
                controller: _urlController,
                enabled: !_submitting,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Feed or site URL',
                  hintText:
                      'https://example.com or https://example.com/rss.xml',
                ),
                onChanged: (_) {
                  if (_candidates.isNotEmpty) {
                    setState(() => _candidates = const []);
                  }
                },
                onSubmitted: (_) =>
                    _submit(targetUrl: _urlController.text, discover: true),
              ),
              TextField(
                key: const ValueKey('feed_subscribe_name'),
                controller: _nameController,
                enabled: !_submitting,
                decoration: const InputDecoration(
                  labelText: 'Label (optional)',
                  hintText: 'Defaults to feed title',
                ),
              ),
              TextField(
                key: const ValueKey('feed_subscribe_folder'),
                controller: _folderController,
                enabled: !_submitting,
                decoration: const InputDecoration(
                  labelText: 'Folder (optional)',
                  hintText: 'e.g. Engineering, News',
                ),
              ),
              if (widget.existingFolders.isNotEmpty)
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final folder in widget.existingFolders)
                      ActionChip(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        label: Text(folder),
                        onPressed: _submitting
                            ? null
                            : () => _folderController.text = folder,
                      ),
                  ],
                ),
              if (widget.publishGroups case final groups?)
                FeedPublishGroupsField(
                  groups: groups,
                  selectedIds: _groupIds,
                  help: 'Pick none to subscribe just yourself.',
                  onChanged: _submitting
                      ? null
                      : (ids) => setState(() => _groupIds = ids),
                ),
              if (_candidates.isNotEmpty)
                Container(
                  key: const ValueKey('feed_subscribe_candidates'),
                  padding: EdgeInsets.all(tokens.spacingSm),
                  decoration: BoxDecoration(
                    color: tokens.sidebar,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(color: tokens.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: tokens.spacingXs,
                    children: [
                      Text(
                        'Multiple feeds were found on that page. Choose one:',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: tokens.foreground,
                        ),
                      ),
                      for (var i = 0; i < _candidates.length; i++)
                        Material(
                          color: tokens.card,
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          child: InkWell(
                            mouseCursor: WidgetStateMouseCursor.clickable,
                            key: ValueKey('feed_candidate_$i'),
                            onTap: _submitting
                                ? null
                                : () => _submit(
                                    targetUrl: _candidates[i].url,
                                    discover: false,
                                  ),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusSm,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: kMinInteractiveDimension,
                              ),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: tokens.spacingSm,
                                  vertical: tokens.spacingXs,
                                ),
                                child: Row(
                                  spacing: tokens.spacingSm,
                                  children: [
                                    Icon(
                                      QuarkIcons.rss_feed,
                                      size: 18,
                                      color: tokens.primary,
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            _candidates[i].title
                                                    .trim()
                                                    .isNotEmpty
                                                ? _candidates[i].title.trim()
                                                : _candidates[i].url,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.foreground,
                                            ),
                                          ),
                                          Text(
                                            _candidates[i].url,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: tokens.secondaryForeground,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_errorMessage != null)
                Text(
                  _errorMessage!,
                  key: const ValueKey('feed_subscribe_error'),
                  style: TextStyle(fontSize: 13, color: tokens.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('feed_subscribe_cancel'),
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            minimumSize: const Size(
              kMinInteractiveDimension,
              kMinInteractiveDimension,
            ),
          ),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('feed_subscribe_submit'),
          onPressed: _submitting
              ? null
              : () => _submit(targetUrl: _urlController.text, discover: true),
          style: FilledButton.styleFrom(
            minimumSize: const Size(
              kMinInteractiveDimension,
              kMinInteractiveDimension,
            ),
          ),
          child: _submitting
              ? const QuarkLoader(size: 18)
              : const Text('Subscribe'),
        ),
      ],
    );
  }
}
