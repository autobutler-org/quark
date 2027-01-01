// cspell:ignore dinf dref elst esds hdlr mdhd mdia minf moof mvex mvhd smhd soun stbl stco stsc stsd stsz stts tfhd tkhd traf trak trex trun
import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/utils/error_text.dart';

/// Opens one voice message's file, decrypted, from its start.
typedef VoiceClipOpener = Stream<List<int>> Function();

/// The clip a join began with turned out not to be in the most common setup,
/// so what has been written is not the file wanted. Join [clips] alone
/// instead: the places of the largest group that match each other.
class VoiceClipsOutnumbered implements Exception {
  /// Creates the refusal naming the [clips] to join.
  const VoiceClipsOutnumbered(this.clips);

  /// Where the largest matching group is in the list that was joined.
  final List<int> clips;
}

/// The largest clip [joinVoiceMessages] reads, since it holds a whole one:
/// over four hours at 64 kbit/s. A larger one is left out.
const int maxVoiceClipBytes = 128 << 20;

/// Bounds how much uncompressed WAV PCM [joinVoiceMessages] buffers before
/// writing the combined RIFF header: over two hours of 16 kHz mono WAV.
const int _maxVoiceWavJoinBytes = 256 << 20;

/// Joins [clips], voice messages in AAC (`.m4a`) or uncompressed WAV (`.wav`),
/// into one audio file without converting them (#5839, #6040): a stream of the
/// file's bytes, in the order they go.
///
/// For AAC-in-MP4 clips (ordinary MP4 from phones and fragmented MP4 from
/// browsers), each clip's frames are written as they arrive and let go before
/// the next clip is opened, with one index at the end. For WAV clips (such as
/// those recorded by Firefox), each clip's PCM samples are collected under a
/// fixed memory cap so the combined RIFF/WAVE header carries the exact byte
/// lengths up front.
///
/// Clips can only share a file when their container and decoder setup match; a
/// 48 kHz clip in a 44.1 kHz file plays slow, and AAC cannot share a container
/// with WAV PCM without transcoding. The first readable clip sets the output
/// format, and any that differ are left out. [onClip] hears of each clip in
/// turn and whether it was joined.
///
/// The clips are read once, so a larger matching group than the first clip's
/// is only known at the end. The stream then ends in [VoiceClipsOutnumbered].
/// With nothing to join it ends in a [MessageException]. A clip that can't be
/// fetched ends it in that failure.
Stream<Uint8List> joinVoiceMessages(
  List<VoiceClipOpener> clips, {
  void Function(bool joined)? onClip,
  int maxClipBytes = maxVoiceClipBytes,
}) async* {
  final groups = <String, List<int>>{};
  final index = _Index();
  final wavChunks = <Uint8List>[];
  var wavBytes = 0;
  _ClipSetup? setup;

  for (final (place, open) in clips.indexed) {
    final bytes = await _readClip(open(), maxClipBytes);
    final parsed = bytes == null ? null : _readParsedClip(bytes);
    if (parsed == null) {
      onClip?.call(false);
      continue;
    }
    if (parsed is _WavClip &&
        (setup == null || setup.key == parsed.setup.key) &&
        wavBytes + parsed.pcm.length > _maxVoiceWavJoinBytes) {
      onClip?.call(false);
      continue;
    }
    (groups[parsed.setup.key] ??= []).add(place);
    setup ??= parsed.setup;
    final joined = parsed.setup.key == setup.key;
    if (joined) {
      switch (parsed) {
        case _Mp4Clip():
          if (index.isEmpty) yield index.start();
          yield index.add(parsed.frames);
          yield* Stream.fromIterable(parsed.runs());
        case _WavClip():
          wavChunks.add(parsed.pcm);
          wavBytes += parsed.pcm.length;
      }
    }
    onClip?.call(joined);
  }
  if (setup == null) {
    throw const MessageException(Errors.voiceMessagesNoneJoined);
  }
  final largest = groups.values.reduce((a, b) => b.length > a.length ? b : a);
  if (largest.length > groups[setup.key]!.length) {
    throw VoiceClipsOutnumbered(largest);
  }
  switch (setup) {
    case _Mp4Setup():
      yield index.finish(setup);
    case _WavSetup():
      yield setup.header(wavBytes);
      for (var i = 0; i < wavChunks.length; i++) {
        yield wavChunks[i];
      }
  }
}

bool _isMp4Head(Uint8List bytes) =>
    bytes.length >= 8 && _typeAt(bytes, 4) == 'ftyp';

bool _isWavHead(Uint8List bytes) =>
    bytes.length >= 12 &&
    _typeAt(bytes, 0) == 'RIFF' &&
    _typeAt(bytes, 8) == 'WAVE';

/// All of [clip], or null once it is clear it can't be joined: it does not
/// start as an MP4 or WAV does, or it runs past [maxBytes]. The rest is not
/// fetched.
Future<Uint8List?> _readClip(Stream<List<int>> clip, int maxBytes) async {
  final builder = BytesBuilder(copy: false);
  var recognized = false;
  await for (final chunk in clip) {
    builder.add(chunk);
    if (builder.length > maxBytes) return null;
    if (!recognized && builder.length >= 12) {
      final head = builder.takeBytes();
      if (!_isMp4Head(head) && !_isWavHead(head)) return null;
      recognized = true;
      builder.add(head);
    }
  }
  if (!recognized) {
    final head = builder.takeBytes();
    return _isMp4Head(head) || _isWavHead(head) ? head : null;
  }
  return builder.takeBytes();
}

String _typeAt(Uint8List bytes, int at) =>
    latin1.decode(Uint8List.sublistView(bytes, at, at + 4));

sealed class _ClipSetup {
  String get key;
}

sealed class _ParsedClip {
  _ClipSetup get setup;
}

_ParsedClip? _readParsedClip(Uint8List bytes) {
  if (_isMp4Head(bytes)) return _Mp4Clip.read(bytes);
  if (_isWavHead(bytes)) return _WavClip.read(bytes);
  return null;
}

/// Where one AAC frame is in its clip.
typedef _Frame = ({int at, int size});

/// How a decoder is set up for an AAC clip: AAC-LC's `AudioSpecificConfig`,
/// and the sample rate and channel count it says.
class _Mp4Setup extends _ClipSetup {
  _Mp4Setup._(this.config, this.sampleRate, this.channels);

  /// Reads [config], refusing with a [FormatException] anything but mono or
  /// stereo AAC-LC in frames of [samplesPerFrame].
  factory _Mp4Setup.read(Uint8List config) {
    // Some encoders end it with a note that there is no spectral band
    // replication, which leaving it out says as well.
    final length = config.length;
    final plain =
        length == 5 && config[2] == 0x56 && config[3] == 0xe5 && config[4] == 0
        ? Uint8List.sublistView(config, 0, 2)
        : config;
    if (plain.length < 2) throw const FormatException('short AAC setup');
    final bits = plain[0] << 8 | plain[1];
    final rate = bits >> 7 & 0xf;
    final channels = bits >> 3 & 0xf;
    final isLongFrame = bits >> 2 & 1 == 0;
    if (bits >> 11 != 2 ||
        rate >= _sampleRates.length ||
        channels < 1 ||
        channels > 2 ||
        !isLongFrame) {
      throw const FormatException('not AAC-LC as a voice message has it');
    }
    // A copy: a view would keep the first clip in memory.
    return _Mp4Setup._(Uint8List.fromList(plain), _sampleRates[rate], channels);
  }

  /// How many samples each AAC-LC frame decodes to.
  static const int samplesPerFrame = 1024;

  static const _sampleRates = [
    96000, 88200, 64000, 48000, 44100, 32000, 24000, //
    22050, 16000, 12000, 11025, 8000, 7350,
  ];

  final Uint8List config;
  final int sampleRate;
  final int channels;

  /// Equal for AAC clips that can share an `.m4a` file.
  @override
  late final String key = 'aac:${config.join(",")}';
}

/// How an uncompressed WAV clip's PCM stream is laid out.
class _WavSetup extends _ClipSetup {
  _WavSetup({
    required this.audioFormat,
    required this.channels,
    required this.sampleRate,
    required this.bitsPerSample,
  }) : blockAlign = channels * (bitsPerSample ~/ 8),
       byteRate = sampleRate * channels * (bitsPerSample ~/ 8);

  final int audioFormat;
  final int channels;
  final int sampleRate;
  final int bitsPerSample;
  final int blockAlign;
  final int byteRate;

  @override
  late final String key =
      'wav:$audioFormat,$channels,$sampleRate,$bitsPerSample';

  /// Builds the 44-byte canonical RIFF/WAVE header for [dataBytes] of PCM.
  Uint8List header(int dataBytes) {
    final out = Uint8List(44);
    final view = ByteData.sublistView(out);
    out.setRange(0, 4, ascii.encode('RIFF'));
    view.setUint32(4, 36 + dataBytes, Endian.little);
    out.setRange(8, 12, ascii.encode('WAVE'));
    out.setRange(12, 16, ascii.encode('fmt '));
    view.setUint32(16, 16, Endian.little);
    view.setUint16(20, audioFormat, Endian.little);
    view.setUint16(22, channels, Endian.little);
    view.setUint32(24, sampleRate, Endian.little);
    view.setUint32(28, byteRate, Endian.little);
    view.setUint16(32, blockAlign, Endian.little);
    view.setUint16(34, bitsPerSample, Endian.little);
    out.setRange(36, 40, ascii.encode('data'));
    view.setUint32(40, dataBytes, Endian.little);
    return out;
  }
}

/// One voice message's WAV file and its frame-aligned PCM bytes.
class _WavClip extends _ParsedClip {
  _WavClip._({required this.setup, required this.pcm});

  static _WavClip? read(Uint8List bytes) {
    if (bytes.length < 44 || !_isWavHead(bytes)) return null;
    final view = ByteData.sublistView(bytes);
    _WavSetup? setup;
    Uint8List? pcm;
    var at = 12;
    while (at + 8 <= bytes.length) {
      final type = _typeAt(bytes, at);
      final size = view.getUint32(at + 4, Endian.little);
      final content = at + 8;
      final end = content + size;
      if (end > bytes.length) return null;
      if (type == 'fmt ') {
        if (setup != null || pcm != null || size < 16) return null;
        final audioFormat = view.getUint16(content, Endian.little);
        final channels = view.getUint16(content + 2, Endian.little);
        final sampleRate = view.getUint32(content + 4, Endian.little);
        final byteRate = view.getUint32(content + 8, Endian.little);
        final blockAlign = view.getUint16(content + 12, Endian.little);
        final bitsPerSample = view.getUint16(content + 14, Endian.little);
        final validBits =
            (audioFormat == 1 &&
                const {8, 16, 24, 32}.contains(bitsPerSample)) ||
            (audioFormat == 3 && const {32, 64}.contains(bitsPerSample));
        if (!validBits ||
            channels < 1 ||
            channels > 2 ||
            sampleRate < 8000 ||
            sampleRate > 192000) {
          return null;
        }
        final candidate = _WavSetup(
          audioFormat: audioFormat,
          channels: channels,
          sampleRate: sampleRate,
          bitsPerSample: bitsPerSample,
        );
        if (blockAlign != candidate.blockAlign ||
            byteRate != candidate.byteRate) {
          return null;
        }
        setup = candidate;
      } else if (type == 'data') {
        if (setup == null || pcm != null) return null;
        final aligned = size - (size % setup.blockAlign);
        if (aligned <= 0) return null;
        pcm = Uint8List.fromList(
          Uint8List.sublistView(bytes, content, content + aligned),
        );
      }
      at = end + (size.isOdd ? 1 : 0);
    }
    if (setup == null || pcm == null) return null;
    return _WavClip._(setup: setup, pcm: pcm);
  }

  @override
  final _WavSetup setup;

  final Uint8List pcm;
}

/// A box of an MP4 file: its type and where its content is.
typedef _Box = ({String type, int start, int content, int end});

/// One voice message's MP4 file, and where its AAC frames are.
class _Mp4Clip extends _ParsedClip {
  _Mp4Clip._(this._bytes) : _data = ByteData.sublistView(_bytes);

  /// Reads [bytes], or returns null when they are not a clip that can be
  /// joined.
  static _Mp4Clip? read(Uint8List bytes) {
    try {
      return _Mp4Clip._(bytes).._read();
    } on FormatException {
      return null;
    } on RangeError {
      // Cut short, or a size that points outside it.
      return null;
    }
  }

  final Uint8List _bytes;
  final ByteData _data;
  final List<_Frame> frames = [];
  @override
  late final _Mp4Setup setup;
  int _total = 0;

  /// The frames' bytes, neighbors together.
  Iterable<Uint8List> runs() sync* {
    var start = frames.first.at;
    var end = start;
    for (final (:at, :size) in frames) {
      if (at != end) {
        yield Uint8List.sublistView(_bytes, start, end);
        start = at;
      }
      end = at + size;
    }
    yield Uint8List.sublistView(_bytes, start, end);
  }

  void _read() {
    final top = _boxes(0, _bytes.length).toList();
    final moov = top.firstWhere(
      (box) => box.type == 'moov',
      orElse: () => throw const FormatException('no moov'),
    );
    final track = _boxes(moov.content, moov.end).firstWhere(
      (box) => box.type == 'trak' && _isSound(box),
      orElse: () => throw const FormatException('no sound'),
    );
    final table = _child(_child(_child(track, 'mdia'), 'minf'), 'stbl');
    setup = _Mp4Setup.read(_config(_child(table, 'stsd')));
    _readTable(table);
    final id = _trackId(_child(track, 'tkhd'));
    final defaultSize = _defaultSize(moov, id);
    for (final moof in top.where((box) => box.type == 'moof')) {
      for (final traf in _boxes(moof.content, moof.end)) {
        if (traf.type == 'traf') _readFragment(moof, traf, id, defaultSize);
      }
    }
    if (frames.isEmpty) throw const FormatException('no frames');
  }

  void _add(int at, int size) {
    _total += size;
    // Frames that overlap would write more than the clip holds.
    if (at < 0 ||
        size == 0 ||
        at + size > _bytes.length ||
        _total > _bytes.length) {
      throw const FormatException('a frame outside the file');
    }
    frames.add((at: at, size: size));
  }

  Iterable<_Box> _boxes(int start, int end) sync* {
    var at = start;
    while (at + 8 <= end) {
      final small = _u32(at);
      final header = small == 1 ? 16 : 8;
      final size = switch (small) {
        0 => end - at,
        1 => _u64(at + 8),
        _ => small,
      };
      if (size < header || at + size > end) {
        throw const FormatException('a box outside its parent');
      }
      yield (
        type: _typeAt(_bytes, at + 4),
        start: at,
        content: at + header,
        end: at + size,
      );
      at += size;
    }
  }

  _Box? _find(_Box parent, String type) => _boxes(
    parent.content,
    parent.end,
  ).where((box) => box.type == type).firstOrNull;

  _Box _child(_Box parent, String type) =>
      _find(parent, type) ?? (throw FormatException('no $type'));

  int _u32(int at) => _data.getUint32(at);

  // Not getUint64, which JavaScript lacks.
  int _u64(int at) => _u32(at) * 0x100000000 + _u32(at + 4);

  bool _isSound(_Box track) {
    final handler = _child(_child(track, 'mdia'), 'hdlr');
    return _typeAt(_bytes, handler.content + 8) == 'soun';
  }

  int _trackId(_Box header) =>
      _u32(header.content + (_bytes[header.content] == 1 ? 20 : 12));

  /// The `AudioSpecificConfig` in sample description [stsd].
  Uint8List _config(_Box stsd) {
    final entries = _boxes(stsd.content + 8, stsd.end).toList();
    if (entries.length != 1 || entries.single.type != 'mp4a') {
      throw const FormatException('not AAC');
    }
    final entry = entries.single;
    // The sound fields every entry has come before the boxes in it.
    final esds = _boxes(entry.content + 28, entry.end).firstWhere(
      (box) => box.type == 'esds',
      orElse: () => throw const FormatException('no esds'),
    );
    var at = esds.content + 4;

    /// Steps into the descriptor tagged [tag], and returns its length.
    int enter(int tag) {
      if (_bytes[at++] != tag) throw const FormatException('odd esds');
      var length = 0;
      int byte;
      do {
        byte = _bytes[at++];
        length = length << 7 | byte & 0x7f;
      } while (byte & 0x80 != 0);
      return length;
    }

    enter(3);
    final flags = _bytes[at + 2];
    at += 3;
    if (flags & 0x80 != 0) at += 2;
    if (flags & 0x40 != 0) at += 1 + _bytes[at];
    if (flags & 0x20 != 0) at += 2;
    enter(4);
    at += 13;
    final length = enter(5);
    return Uint8List.sublistView(_bytes, at, at + length);
  }

  /// Reads the frames an ordinary MP4 lists in its one table.
  void _readTable(_Box table) {
    final sizes = _child(table, 'stsz').content;
    final size = _u32(sizes + 4);
    final count = _u32(sizes + 8);
    if (count == 0) return;
    final small = _find(table, 'stco');
    final offsets = (small ?? _child(table, 'co64')).content;
    final chunks = _u32(offsets + 4);
    final runs = _child(table, 'stsc').content;
    final runCount = _u32(runs + 4);
    var frame = 0;
    for (var run = 0; run < runCount; run++) {
      final at = runs + 8 + run * 12;
      final first = _u32(at) - 1;
      final perChunk = _u32(at + 4);
      final next = run + 1 < runCount ? _u32(at + 12) - 1 : chunks;
      for (var chunk = first; chunk < next && frame < count; chunk++) {
        var offset = small == null
            ? _u64(offsets + 8 + chunk * 8)
            : _u32(offsets + 8 + chunk * 4);
        for (var i = 0; i < perChunk && frame < count; i++, frame++) {
          final frameSize = size == 0 ? _u32(sizes + 12 + frame * 4) : size;
          _add(offset, frameSize);
          offset += frameSize;
        }
      }
    }
    if (frame != count) throw const FormatException('frames in no chunk');
  }

  /// The size of track [id]'s frames where a fragment gives none.
  int _defaultSize(_Box moov, int id) {
    final extends_ = _find(moov, 'mvex');
    if (extends_ == null) return 0;
    for (final box in _boxes(extends_.content, extends_.end)) {
      if (box.type == 'trex' && _u32(box.content + 4) == id) {
        return _u32(box.content + 16);
      }
    }
    return 0;
  }

  /// Adds the frames of [traf], the part of fragment [moof] about one track,
  /// when that is track [id].
  void _readFragment(_Box moof, _Box traf, int id, int trackSize) {
    final header = _child(traf, 'tfhd').content;
    final flags = _u32(header) & 0xffffff;
    if (_u32(header + 4) != id) return;
    var at = header + 8;
    var base = moof.start;
    if (flags & 0x1 != 0) {
      base = _u64(at);
      at += 8;
    }
    if (flags & 0x2 != 0) at += 4;
    if (flags & 0x8 != 0) at += 4;
    final defaultSize = flags & 0x10 != 0 ? _u32(at) : trackSize;
    var offset = base;
    for (final run in _boxes(traf.content, traf.end)) {
      if (run.type != 'trun') continue;
      final has = _u32(run.content) & 0xffffff;
      final count = _u32(run.content + 4);
      var at = run.content + 8;
      if (has & 0x1 != 0) {
        offset = base + _data.getInt32(at);
        at += 4;
      }
      if (has & 0x4 != 0) at += 4;
      for (var i = 0; i < count; i++) {
        if (has & 0x100 != 0) at += 4;
        var size = defaultSize;
        if (has & 0x200 != 0) {
          size = _u32(at);
          at += 4;
        }
        if (has & 0x400 != 0) at += 4;
        if (has & 0x800 != 0) at += 4;
        _add(offset, size);
        offset += size;
      }
    }
  }
}

/// What the joined file's index needs of the frames written so far, and the
/// boxes around them.
///
/// Each clip is an `mdat` of its own, whose size is known before it is
/// written, and one chunk of the index.
class _Index {
  final _sizes = BytesBuilder();
  final _runs = BytesBuilder();
  final _offsets = BytesBuilder();
  int _written = 0;
  int _chunks = 0;
  int _frames = 0;

  bool get isEmpty => _chunks == 0;

  /// The start of the file.
  Uint8List start() {
    final head = _box('ftyp', [
      ...ascii.encode('M4A '),
      ..._u32(0),
      ...ascii.encode('M4A mp42isom'),
    ]);
    _written = head.length;
    return head;
  }

  /// Notes [frames] and returns what goes before their bytes.
  Uint8List add(List<_Frame> frames) {
    final sizes = ByteData(frames.length * 4);
    var total = 0;
    for (final (i, frame) in frames.indexed) {
      sizes.setUint32(i * 4, frame.size);
      total += frame.size;
    }
    _sizes.add(Uint8List.sublistView(sizes));
    _chunks++;
    _frames += frames.length;
    _runs.add([..._u32(_chunks), ..._u32(frames.length), ..._u32(1)]);
    _offsets.add(_u64(_written + 8));
    _written += 8 + total;
    return Uint8List.fromList([..._u32(8 + total), ...ascii.encode('mdat')]);
  }

  /// The index, the end of the file.
  Uint8List finish(_Mp4Setup setup) {
    final samples = _frames * _Mp4Setup.samplesPerFrame;
    final milliseconds = samples * 1000 ~/ setup.sampleRate;
    const matrix = [
      0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, //
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x40, 0, 0, 0,
    ];
    return _box('moov', [
      ..._box('mvhd', [
        ..._u32(0), ..._u32(0), ..._u32(0), //
        ..._u32(1000), ..._u32(milliseconds),
        // Normal speed, full volume.
        ..._u32(0x10000), 1, 0, ...Uint8List(10),
        ...matrix, ...Uint8List(24),
        ..._u32(2),
      ]),
      ..._box('trak', [
        ..._box('tkhd', [
          // Enabled, in the movie.
          ..._u32(3), ..._u32(0), ..._u32(0), //
          ..._u32(1), ..._u32(0), ..._u32(milliseconds),
          ...Uint8List(12), 1, 0, 0, 0,
          ...matrix, ...Uint8List(8),
        ]),
        ..._box('mdia', [
          ..._box('mdhd', [
            // Version 1, whose length has room for more than a day.
            1, 0, 0, 0, ...Uint8List(16), //
            ..._u32(setup.sampleRate), ..._u64(samples),
            // Language undetermined.
            0x55, 0xc4, 0, 0,
          ]),
          ..._box('hdlr', [
            ..._u32(0), ..._u32(0), ...ascii.encode('soun'), //
            ...Uint8List(12), 0,
          ]),
          ..._box('minf', [
            ..._box('smhd', Uint8List(8)),
            ..._box('dinf', [
              ..._box('dref', [
                ..._u32(0), ..._u32(1), //
                ..._box('url ', _u32(1)),
              ]),
            ]),
            ..._box('stbl', [
              ..._box('stsd', [
                ..._u32(0), ..._u32(1), //
                ..._description(setup),
              ]),
              ..._box('stts', [
                ..._u32(0), ..._u32(1), //
                ..._u32(_frames), ..._u32(_Mp4Setup.samplesPerFrame),
              ]),
              ..._box('stsc', [
                ..._u32(0), ..._u32(_chunks), //
                ..._runs.takeBytes(),
              ]),
              ..._box('stsz', [
                ..._u32(0), ..._u32(0), ..._u32(_frames), //
                ..._sizes.takeBytes(),
              ]),
              ..._box('co64', [
                ..._u32(0), ..._u32(_chunks), //
                ..._offsets.takeBytes(),
              ]),
            ]),
          ]),
        ]),
      ]),
    ]);
  }

  static Uint8List _description(_Mp4Setup setup) {
    // The rate has 16 bits here; a player reads it from the setup.
    final rate = setup.sampleRate < 0x10000 ? setup.sampleRate : 0;
    final config = setup.config;
    return _box('mp4a', [
      0, 0, 0, 0, 0, 0, 0, 1, ...Uint8List(8), //
      0, setup.channels, 0, 16, 0, 0, 0, 0,
      ..._u32(rate * 0x10000),
      ..._box('esds', [
        ..._u32(0),
        3, 23 + config.length, 0, 0, 0,
        // AAC, a sound stream; the buffer and bit rates are left unsaid.
        4, 15 + config.length, 0x40, 0x15, ...Uint8List(11),
        5, config.length, ...config,
        6, 1, 2,
      ]),
    ]);
  }

  static Uint8List _u32(int value) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, value);

  static Uint8List _u64(int value) => Uint8List(8)
    ..buffer.asByteData().setUint32(0, value ~/ 0x100000000)
    ..buffer.asByteData().setUint32(4, value % 0x100000000);

  static Uint8List _box(String type, List<int> content) =>
      (BytesBuilder()
            ..add(_u32(8 + content.length))
            ..add(ascii.encode(type))
            ..add(content))
          .takeBytes();
}
