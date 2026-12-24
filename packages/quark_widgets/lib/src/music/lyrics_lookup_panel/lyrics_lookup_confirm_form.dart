import 'package:material_ui/material_ui.dart';

import '../../models/lyrics_lookup_details.dart';
import '../../theme/quark_tokens.dart';

/// The step of `LyricsLookupPanel` that shows exactly what will be sent
/// before anything is: the song title, artist and album, each of which the
/// person can correct, and the song's length. **Send and search** stays off
/// until there is a title and an artist.
///
/// Keys: `lyrics_lookup_title`, `lyrics_lookup_artist` and
/// `lyrics_lookup_album` on the fields, `lyrics_lookup_send` and
/// `lyrics_lookup_cancel` on the buttons.
class LyricsLookupConfirmForm extends StatefulWidget {
  /// Creates the form filled with [details].
  const LyricsLookupConfirmForm({
    required this.details,
    required this.service,
    required this.host,
    this.error,
    this.onSearch,
    this.onCancel,
    super.key,
  });

  /// What the fields start with.
  final LyricsLookupDetails details;

  /// The lyrics service's name.
  final String service;

  /// The lyrics service's address.
  final String host;

  /// Why the last search failed, written by the caller, or null.
  final String? error;

  /// Called with the details as the person left them.
  final ValueChanged<LyricsLookupDetails>? onSearch;

  /// Called when the person backs out.
  final VoidCallback? onCancel;

  @override
  State<LyricsLookupConfirmForm> createState() =>
      LyricsLookupConfirmFormState();
}

/// The state of [LyricsLookupConfirmForm]: its text fields.
class LyricsLookupConfirmFormState extends State<LyricsLookupConfirmForm> {
  late final _title = TextEditingController(text: widget.details.title);
  late final _artist = TextEditingController(text: widget.details.artist);
  late final _album = TextEditingController(text: widget.details.album);

  LyricsLookupDetails get _edited => LyricsLookupDetails(
    title: _title.text.trim(),
    artist: _artist.text.trim(),
    album: _album.text.trim(),
    length: widget.details.length,
  );

  void _changed() => setState(() {});

  @override
  void initState() {
    super.initState();
    _title.addListener(_changed);
    _artist.addListener(_changed);
  }

  @override
  void didUpdateWidget(LyricsLookupConfirmForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another song: start again from its details.
    if (!identical(oldWidget.details, widget.details)) {
      _title.text = widget.details.title;
      _artist.text = widget.details.artist;
      _album.text = widget.details.album;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onSearch = widget.onSearch;
    final length = widget.details.lengthLabel;
    final gap = SizedBox(height: tokens.spacingMd);
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Find lyrics online',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SizedBox(height: tokens.spacingSm),
          Text(
            'Quark will send only this to ${widget.service} '
            '(${widget.host}). Your audio file and its file name are never '
            'sent. Check it, then search.',
            style: TextStyle(color: tokens.mutedForeground),
          ),
          gap,
          TextField(
            key: const ValueKey('lyrics_lookup_title'),
            controller: _title,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Song title'),
          ),
          gap,
          TextField(
            key: const ValueKey('lyrics_lookup_artist'),
            controller: _artist,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Artist'),
          ),
          gap,
          TextField(
            key: const ValueKey('lyrics_lookup_album'),
            controller: _album,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: 'Album (optional)'),
          ),
          if (length.isNotEmpty) ...[
            gap,
            Text(
              'Length: $length',
              style: TextStyle(color: tokens.mutedForeground),
            ),
          ],
          if (error != null) ...[
            gap,
            Text(
              error,
              key: const ValueKey('lyrics_lookup_error'),
              style: TextStyle(color: tokens.error),
            ),
          ],
          gap,
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              TextButton(
                key: const ValueKey('lyrics_lookup_cancel'),
                onPressed: widget.onCancel,
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const ValueKey('lyrics_lookup_send'),
                onPressed: onSearch != null && _edited.isComplete
                    ? () => onSearch(_edited)
                    : null,
                child: const Text('Send and search'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
