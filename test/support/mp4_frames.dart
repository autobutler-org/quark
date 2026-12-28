// cspell:ignore mdhd mdia minf moof mvex stbl stco stsc stsd stsz tfhd traf trak trex trun
import 'dart:convert';
import 'dart:typed_data';

/// The AAC frames of an MP4 file, its sample rate and its length by its
/// index.
///
/// It reads what the voice message joiner reads and writes, on its own: it
/// walks chunks from the file rather than sharing the joiner's code, so a
/// mistake there is not repeated here. It trusts the file.
({List<Uint8List> frames, int sampleRate, Duration duration}) mp4Frames(
  Uint8List file,
) {
  final data = ByteData.sublistView(file);
  int u32(int at) => data.getUint32(at);
  final boxes = <String, List<int>>{};
  void walk(int start, int end) {
    for (var at = start; at + 8 <= end; at += u32(at)) {
      final type = ascii.decode(file.sublist(at + 4, at + 8));
      (boxes[type] ??= []).add(at + 8);
      if (const {
        'moov', 'trak', 'mdia', 'minf', 'stbl', 'moof', 'traf', 'mvex', //
      }.contains(type)) {
        walk(at + 8, at + u32(at));
      }
    }
  }

  walk(0, file.length);
  final header = boxes['mdhd']!.single;
  final isLong = file[header] == 1;
  final rate = u32(header + (isLong ? 20 : 12));
  final units = isLong ? data.getUint64(header + 24) : u32(header + 16);

  final frames = <Uint8List>[];
  final sizes = boxes['stsz']!.single;
  final count = u32(sizes + 8);
  final small = boxes['stco']?.single;
  final long = boxes['co64']?.single;
  final runs = boxes['stsc']!.single;
  int perChunk(int chunk) {
    var frames = 0;
    for (var run = 0; run < u32(runs + 4); run++) {
      final at = runs + 8 + run * 12;
      if (u32(at) <= chunk + 1) frames = u32(at + 4);
    }
    return frames;
  }

  for (var chunk = 0; frames.length < count; chunk++) {
    var at = small == null
        ? data.getUint64(long! + 8 + chunk * 8)
        : u32(small + 8 + chunk * 4);
    for (var i = perChunk(chunk); i > 0; i--) {
      final fixed = u32(sizes + 4);
      final size = fixed == 0 ? u32(sizes + 12 + frames.length * 4) : fixed;
      frames.add(file.sublist(at, at + size));
      at += size;
    }
  }

  // ffmpeg's fragments: one run each, starting where its offset says, with
  // the first size also in the track fragment's header.
  final fragments = boxes['moof'] ?? const [];
  for (final (i, moof) in fragments.indexed) {
    final run = boxes['trun']![i];
    final flags = u32(run) & 0xffffff;
    var at = moof - 8 + data.getInt32(run + 8);
    var entry = run + 12 + (flags & 4 != 0 ? 4 : 0);
    final fields = [
      0x100,
      0x200,
      0x400,
      0x800,
    ].where((flag) => flags & flag != 0).length;
    for (var n = u32(run + 4); n > 0; n--) {
      final size = u32(entry + (flags & 0x100 != 0 ? 4 : 0));
      frames.add(file.sublist(at, at + size));
      at += size;
      entry += fields * 4;
    }
  }
  return (
    frames: frames,
    sampleRate: rate,
    duration: Duration(microseconds: units * 1000000 ~/ rate),
  );
}

/// [clip], an ordinary MP4 with its index at the end, with its first frame
/// grown by [extra] bytes.
Uint8List largeMp4(Uint8List clip, int extra) {
  int find(String type) {
    final code = ascii.encode(type);
    for (var at = 4; at < clip.length; at++) {
      if (clip[at] == code[0] &&
          clip[at + 1] == code[1] &&
          clip[at + 2] == code[2] &&
          clip[at + 3] == code[3]) {
        return at;
      }
    }
    throw StateError('no $type');
  }

  final copy = Uint8List.fromList(clip);
  final data = ByteData.sublistView(copy);
  void grow(int at) => data.setUint32(at, data.getUint32(at) + extra);
  final media = find('mdat');
  final index = find('moov');
  grow(media - 4);
  grow(find('stsz') + 16);
  // Every chunk but the first moves.
  final chunks = find('stco');
  for (var i = 1; i < data.getUint32(chunks + 8); i++) {
    grow(chunks + 12 + i * 4);
  }
  final split = data.getUint32(chunks + 12);
  assert(split < index, 'the index comes last');
  return (BytesBuilder()
        ..add(Uint8List.sublistView(copy, 0, split))
        ..add(Uint8List(extra))
        ..add(Uint8List.sublistView(copy, split)))
      .takeBytes();
}
