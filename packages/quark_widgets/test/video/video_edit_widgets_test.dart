import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers the video editing models and widgets: [VideoCropRect],
/// [VideoColorValues], [VideoPlaybackEdits], [VideoEditedFrame],
/// [VideoCropOverlay], and [VideoEditControls] (#4210).
void main() {
  group('Video edit models', () {
    test('VideoCropRect.centeredForAspect fits wider and taller presets', () {
      final square = VideoCropRect.centeredForAspect(
        targetRatio: 1.0,
        sourceAspectRatio: 16 / 9,
      );
      expect(square.top, closeTo(0, 1e-4));
      expect(square.bottom, closeTo(1, 1e-4));
      expect(square.width, closeTo(9 / 16, 1e-4));

      final wide = VideoCropRect.centeredForAspect(
        targetRatio: 16 / 9,
        sourceAspectRatio: 1.0,
      );
      expect(wide.left, closeTo(0, 1e-4));
      expect(wide.right, closeTo(1, 1e-4));
      expect(wide.height, closeTo(9 / 16, 1e-4));
    });

    test(
      'VideoColorValues matrix is identity at zero and shifts otherwise',
      () {
        final id = VideoColorValues.identity.toColorFilterMatrix();
        expect(id.length, 20);
        expect(id[0], 1);
        expect(id[6], 1);
        expect(id[12], 1);
        expect(id[18], 1);
        expect(id[4], 0);

        final warm = const VideoColorValues(
          exposure: 0.5,
          contrast: 0.25,
          saturation: 0.2,
          warmth: 0.4,
        ).toColorFilterMatrix();
        expect(warm.length, 20);
        expect(warm[0], greaterThan(warm[12]));
        expect(warm[18], 1);
      },
    );

    test('VideoPlaybackEdits round-trips through JSON', () {
      const edits = VideoPlaybackEdits(
        rotation: 90,
        flipHorizontal: true,
        crop: VideoCropRect(left: 0.1, top: 0.2, right: 0.9, bottom: 0.8),
        color: VideoColorValues(exposure: 0.3, warmth: -0.2),
      );
      final parsed = VideoPlaybackEdits.fromJson(edits.toJson());
      expect(parsed, edits);
      expect(parsed.isIdentity, isFalse);
      expect(VideoPlaybackEdits.none.isIdentity, isTrue);
    });
  });

  group('VideoEditedFrame', () {
    testBothViewports('renders rotated, flipped, cropped, and colored child', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        const Center(
          child: VideoEditedFrame(
            aspectRatio: 16 / 9,
            edits: VideoPlaybackEdits(
              rotation: 90,
              flipHorizontal: true,
              crop: VideoCropRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9),
              color: VideoColorValues(exposure: 0.2),
            ),
            child: ColoredBox(color: Colors.blue),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('video_edited_frame')), findsOneWidget);
      expect(find.byType(ColorFiltered), findsOneWidget);
      expect(find.byType(RotatedBox), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('showOriginal bypasses ColorFiltered', (tester) async {
      await pumpAt(
        tester,
        const Center(
          child: VideoEditedFrame(
            aspectRatio: 16 / 9,
            showOriginal: true,
            edits: VideoPlaybackEdits(color: VideoColorValues(exposure: 0.5)),
            child: ColoredBox(color: Colors.blue),
          ),
        ),
      );

      expect(find.byType(ColorFiltered), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('VideoCropOverlay', () {
    testBothViewports('renders and reports corner drag updates', (
      tester,
      size,
    ) async {
      VideoCropRect? updated;
      await pumpAt(
        tester,
        Center(
          child: SizedBox(
            width: 300,
            height: 200,
            child: VideoCropOverlay(
              crop: VideoCropRect.full,
              sourceAspectRatio: 3 / 2,
              aspect: VideoCropAspect.free,
              onChanged: (next) => updated = next,
            ),
          ),
        ),
        size: size,
      );

      final overlay = find.byKey(const ValueKey('video_crop_overlay'));
      expect(overlay, findsOneWidget);

      final topLeft = tester.getTopLeft(overlay);
      await tester.dragFrom(topLeft + const Offset(4, 4), const Offset(30, 20));
      await tester.pump();

      expect(updated, isNotNull);
      expect(updated!.left, greaterThan(0));
      expect(updated!.top, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });

  group('VideoEditControls', () {
    testBothViewports('renders all three panels without overflow', (
      tester,
      size,
    ) async {
      for (final tool in VideoEditTool.values) {
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: VideoEditControls(
              tool: tool,
              turnDegrees: 90,
              edits: const VideoPlaybackEdits(
                flipHorizontal: true,
                crop: VideoCropRect(
                  left: 0.1,
                  top: 0.1,
                  right: 0.9,
                  bottom: 0.9,
                ),
                color: VideoColorValues(exposure: 0.2),
              ),
              cropAspect: VideoCropAspect.sixteenNine,
              canBakeRotation: true,
              onToolChanged: (_) {},
              onTurnLeft: () {},
              onTurnRight: () {},
              onToggleFlipHorizontal: () {},
              onToggleFlipVertical: () {},
              onResetRotate: () {},
              onCropAspectChanged: (_) {},
              onResetCrop: () {},
              onColorChanged: (_) {},
              onResetColor: () {},
            ),
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
      }
    });

    testBothViewports('lines the turn and flip buttons up in one row', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(child: _controls(VideoEditTool.rotate)),
        size: size,
      );

      final tiles = [
        for (final key in const [
          'video_edit_turn_left',
          'video_edit_turn_right',
          'video_edit_flip_h',
          'video_edit_flip_v',
        ])
          tester.getRect(find.byKey(ValueKey(key))),
      ];
      expect({for (final tile in tiles) tile.top}, hasLength(1));
      expect({for (final tile in tiles) tile.height}, hasLength(1));
      expect({for (final tile in tiles) tile.width.round()}, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps every tab label whole on a phone', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(child: _controls(VideoEditTool.rotate)),
        size: narrowViewport,
      );

      for (final key in const [
        'video_edit_tab_rotate',
        'video_edit_tab_crop',
        'video_edit_tab_color',
      ]) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byKey(ValueKey(key)),
        );
        expect(paragraph.didExceedMaxLines, isFalse, reason: key);
      }
    });

    testWidgets('every panel stays short on a phone', (tester) async {
      for (final tool in VideoEditTool.values) {
        await pumpAt(
          tester,
          SingleChildScrollView(child: _controls(tool)),
          size: narrowViewport,
        );
        expect(
          tester.getSize(find.byType(VideoEditControls)).height,
          lessThanOrEqualTo(310),
          reason: tool.name,
        );
      }
    });

    testWidgets('marks a flip that is on as selected', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(child: _controls(VideoEditTool.rotate)),
      );

      expect(
        tester.getSemantics(find.byKey(const ValueKey('video_edit_flip_h'))),
        isSemantics(isSelected: true, hasSelectedState: true),
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey('video_edit_flip_v'))),
        isSemantics(isSelected: false, hasSelectedState: true),
      );
    });

    testWidgets('dispatches rotate, crop preset, and color callbacks', (
      tester,
    ) async {
      var turnsLeft = 0;
      var turnsRight = 0;
      VideoCropAspect? pickedAspect;
      VideoColorValues? pickedColor;
      VideoEditTool? pickedTool;

      Widget buildControls(VideoEditTool tool) => SingleChildScrollView(
        child: VideoEditControls(
          tool: tool,
          turnDegrees: 0,
          edits: VideoPlaybackEdits.none,
          cropAspect: VideoCropAspect.free,
          canBakeRotation: true,
          onToolChanged: (t) => pickedTool = t,
          onTurnLeft: () => turnsLeft++,
          onTurnRight: () => turnsRight++,
          onToggleFlipHorizontal: () {},
          onToggleFlipVertical: () {},
          onResetRotate: null,
          onCropAspectChanged: (a) => pickedAspect = a,
          onResetCrop: null,
          onColorChanged: (c) => pickedColor = c,
          onResetColor: null,
        ),
      );

      await pumpAt(tester, buildControls(VideoEditTool.rotate));
      await tester.tap(find.byKey(const ValueKey('video_edit_turn_left')));
      await tester.tap(find.byKey(const ValueKey('video_edit_turn_right')));
      await tester.tap(find.byKey(const ValueKey('video_edit_tab_crop')));
      await tester.pump();
      expect(turnsLeft, 1);
      expect(turnsRight, 1);
      expect(pickedTool, VideoEditTool.crop);

      await pumpAt(tester, buildControls(VideoEditTool.crop));
      await tester.tap(
        find.byKey(const ValueKey('video_edit_crop_preset_square')),
      );
      await tester.pump();
      expect(pickedAspect, VideoCropAspect.square);

      await pumpAt(tester, buildControls(VideoEditTool.color));
      await tester.drag(
        find.byKey(const ValueKey('video_edit_slider_exposure')),
        const Offset(80, 0),
      );
      await tester.pump();
      expect(pickedColor, isNotNull);
      expect(pickedColor!.exposure, greaterThan(0));
    });
  });
}

VideoEditControls _controls(VideoEditTool tool) => VideoEditControls(
  tool: tool,
  turnDegrees: 90,
  edits: const VideoPlaybackEdits(
    flipHorizontal: true,
    crop: VideoCropRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9),
    color: VideoColorValues(exposure: 0.2),
  ),
  cropAspect: VideoCropAspect.sixteenNine,
  canBakeRotation: true,
  onToolChanged: (_) {},
  onTurnLeft: () {},
  onTurnRight: () {},
  onToggleFlipHorizontal: () {},
  onToggleFlipVertical: () {},
  onResetRotate: () {},
  onCropAspectChanged: (_) {},
  onResetCrop: () {},
  onColorChanged: (_) {},
  onResetColor: () {},
);
