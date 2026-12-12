import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/trim_result.dart';

Job _trimJob({
  String kind = JobKinds.videoTrim,
  Map<String, Object?> params = const {
    'relPath': 'videos/clip.mp4',
    'startMs': 1200,
    'endMs': 2200,
  },
  Map<String, Object?>? detail,
}) => Job.fromJson({
  'id': 1,
  'kind': kind,
  'name': 'Trim clip.mp4',
  'status': 'completed',
  'params': params,
  'detail': ?detail,
});

void main() {
  test('reads the saved path, the requested start and the actual one', () {
    final result = TrimResult.fromJob(
      _trimJob(
        detail: {'relPath': 'videos/clip_trimmed.mp4', 'actualStartMs': 0},
      ),
    )!;

    expect(result.relPath, 'videos/clip_trimmed.mp4');
    expect(result.requestedStart, const Duration(milliseconds: 1200));
    expect(result.actualStart, Duration.zero);
  });

  test('treats a missing actual start as the requested one', () {
    final result = TrimResult.fromJob(
      _trimJob(detail: {'relPath': 'videos/clip_trimmed.mp4'}),
    )!;

    expect(result.actualStart, const Duration(milliseconds: 1200));
  });

  test('is null before the clip lands, and for another kind', () {
    expect(TrimResult.fromJob(_trimJob()), isNull);
    expect(
      TrimResult.fromJob(
        _trimJob(
          kind: JobKinds.videoTranscode,
          detail: {'relPath': 'videos/clip.mkv'},
        ),
      ),
      isNull,
    );
  });

  test('names only the file when the start shows as the same time', () {
    const result = TrimResult(
      relPath: 'videos/clip_trim.mp4',
      requestedStart: Duration(milliseconds: 1969),
      actualStart: Duration(seconds: 1),
    );

    expect(result.savedMessage, 'Clip saved as clip_trim.mp4.');
  });

  test('says where the clip starts when it moved to an earlier time', () {
    const result = TrimResult(
      relPath: 'videos/clip_trim.mp4',
      requestedStart: Duration(milliseconds: 1200),
      actualStart: Duration.zero,
    );

    expect(
      result.savedMessage,
      'Clip saved as clip_trim.mp4. '
      'It starts at 0:00 instead of 0:01, the closest point this video '
      'can be cut.',
    );
  });
}
