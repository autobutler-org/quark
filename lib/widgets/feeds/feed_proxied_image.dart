import 'dart:collection';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Displays an allowlisted `<img data-quark-image="...">` article image using
/// Quark's authenticated proxy helper (#3716).
///
/// Direct third-party URLs are never fetched. When [policy] is
/// [FeedImagePolicy.block], zero requests are made until the user taps the
/// inline "Load via Quark proxy" action.
class FeedProxiedImage extends StatefulWidget {
  /// Creates a proxied feed image widget.
  const FeedProxiedImage({
    required this.entryId,
    required this.imageKey,
    required this.policy,
    required this.fetchImage,
    this.alt = '',
    this.title = '',
    super.key,
  });

  /// Parent feed entry ID.
  final int entryId;

  /// Proxy asset key from `<img data-quark-image="...">`.
  final String imageKey;

  /// Effective per-feed image loading policy (`proxy` default or `block`).
  final FeedImagePolicy policy;

  /// Authenticated byte loader backed by `GET /api/v0/feeds/entries/{id}/images/{key}`.
  final Future<Uint8List> Function(int entryId, String imageKey) fetchImage;

  /// Alternate text shown while loading, when blocked, or for accessibility.
  final String alt;

  /// Optional image title attribute.
  final String title;

  /// Evicts all in-memory decoded image bytes (for tests and sign-out).
  @visibleForTesting
  static void clearMemoryCache() => _FeedProxiedImageState._clearCache();

  @override
  State<FeedProxiedImage> createState() => _FeedProxiedImageState();
}

class _FeedProxiedImageState extends State<FeedProxiedImage> {
  static const int _maxCacheEntries = 64;
  static const int _maxCacheBytes = 24 * 1024 * 1024;
  static final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  static int _cachedBytes = 0;

  static void _clearCache() {
    _cache.clear();
    _cachedBytes = 0;
  }

  static Uint8List? _cacheGet(String key) {
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
    }
    return existing;
  }

  static void _cachePut(String key, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > _maxCacheBytes ~/ 2) return;
    final previous = _cache.remove(key);
    if (previous != null) {
      _cachedBytes -= previous.length;
    }
    while (_cache.length >= _maxCacheEntries ||
        _cachedBytes + bytes.length > _maxCacheBytes) {
      if (_cache.isEmpty) break;
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      if (removed != null) {
        _cachedBytes -= removed.length;
      }
    }
    _cache[key] = bytes;
    _cachedBytes += bytes.length;
  }

  bool _allowOnceWhileBlocked = false;
  bool _loading = false;
  Uint8List? _bytes;
  Object? _error;
  int _loadGeneration = 0;

  String get _cacheKey => '${widget.entryId}:${widget.imageKey}';

  bool get _shouldLoad =>
      widget.policy == FeedImagePolicy.proxy || _allowOnceWhileBlocked;

  @override
  void initState() {
    super.initState();
    _syncLoadState();
  }

  @override
  void didUpdateWidget(FeedProxiedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final imageChanged =
        oldWidget.entryId != widget.entryId ||
        oldWidget.imageKey != widget.imageKey ||
        oldWidget.fetchImage != widget.fetchImage;
    final switchedToBlock =
        oldWidget.policy == FeedImagePolicy.proxy &&
        widget.policy == FeedImagePolicy.block;

    if (imageChanged) {
      _allowOnceWhileBlocked = false;
      _bytes = null;
      _error = null;
      _loading = false;
      _syncLoadState();
    } else if (switchedToBlock) {
      _allowOnceWhileBlocked = false;
      _loading = false;
      _loadGeneration++;
    } else if (oldWidget.policy != widget.policy && _shouldLoad) {
      _syncLoadState();
    }
  }

  void _syncLoadState() {
    if (!_shouldLoad) return;
    final cached = _cacheGet(_cacheKey);
    if (cached != null) {
      _bytes = cached;
      _loading = false;
      _error = null;
      return;
    }
    _startFetch();
  }

  Future<void> _startFetch() async {
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bytes = await widget.fetchImage(widget.entryId, widget.imageKey);
      if (!mounted || generation != _loadGeneration) return;
      _cachePut(_cacheKey, bytes);
      setState(() {
        _bytes = bytes;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  void _loadBlockedViaProxy() {
    setState(() => _allowOnceWhileBlocked = true);
    _syncLoadState();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final keyPrefix = 'feed_image_${widget.entryId}_${widget.imageKey}';

    if (!_shouldLoad) {
      return Semantics(
        label: widget.alt.isNotEmpty
            ? 'Remote image blocked: ${widget.alt}'
            : 'Remote images blocked for this feed',
        child: Container(
          key: ValueKey('${keyPrefix}_blocked'),
          width: double.infinity,
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: tokens.sidebar,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(color: tokens.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              Row(
                spacing: tokens.spacingSm,
                children: [
                  Icon(
                    QuarkIcons.hide_image_outlined,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                  Expanded(
                    child: Text(
                      'Remote images blocked for this feed',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.alt.isNotEmpty)
                Text(
                  widget.alt,
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.secondaryForeground,
                  ),
                ),
              OutlinedButton(
                key: ValueKey('${keyPrefix}_load_proxy'),
                onPressed: _loadBlockedViaProxy,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                  side: BorderSide(color: tokens.border),
                ),
                child: const Text('Load via Quark proxy'),
              ),
            ],
          ),
        ),
      );
    }

    final bytes = _bytes;
    if (bytes != null && bytes.isNotEmpty) {
      final image = ClipRRect(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: Image.memory(
          bytes,
          key: ValueKey('${keyPrefix}_rendered'),
          fit: BoxFit.contain,
          semanticLabel: widget.alt.isNotEmpty ? widget.alt : 'Article image',
          errorBuilder: (context, error, stackTrace) => Container(
            key: ValueKey('${keyPrefix}_decode_error'),
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: tokens.sidebar,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(color: tokens.border),
            ),
            child: Row(
              spacing: tokens.spacingSm,
              children: [
                Icon(
                  QuarkIcons.broken_image,
                  size: 18,
                  color: tokens.secondaryForeground,
                ),
                Expanded(
                  child: Text(
                    widget.alt.isNotEmpty
                        ? widget.alt
                        : 'Image could not be decoded.',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      if (widget.title.isNotEmpty) {
        return Tooltip(message: widget.title, child: image);
      }
      return image;
    }

    if (_error != null) {
      return Container(
        key: ValueKey('${keyPrefix}_error'),
        width: double.infinity,
        padding: EdgeInsets.all(tokens.spacingMd),
        decoration: BoxDecoration(
          color: tokens.sidebar,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.border),
        ),
        child: Row(
          spacing: tokens.spacingSm,
          children: [
            Icon(
              QuarkIcons.broken_image,
              size: 18,
              color: tokens.secondaryForeground,
            ),
            Expanded(
              child: Text(
                widget.alt.isNotEmpty
                    ? widget.alt
                    : 'Proxied image could not be loaded.',
                style: TextStyle(
                  fontSize: 13,
                  color: tokens.secondaryForeground,
                ),
              ),
            ),
            OutlinedButton(
              key: ValueKey('${keyPrefix}_retry'),
              onPressed: _startFetch,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
                side: BorderSide(color: tokens.border),
              ),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    return Container(
      key: ValueKey('${keyPrefix}_loading'),
      width: double.infinity,
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          if (_loading) const QuarkLoader(size: 18),
          Expanded(
            child: Text(
              widget.alt.isNotEmpty ? widget.alt : 'Loading image via Quark…',
              style: TextStyle(fontSize: 13, color: tokens.secondaryForeground),
            ),
          ),
        ],
      ),
    );
  }
}
