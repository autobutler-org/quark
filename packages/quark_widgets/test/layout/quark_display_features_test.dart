import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

const Size _duoLandscape = Size(951, 669);
const Size _duoPortrait = Size(669, 951);

const Rect _verticalHinge = Rect.fromLTRB(467, 0, 484, 669);
const Rect _horizontalHinge = Rect.fromLTRB(0, 467, 669, 484);

Future<void> _pumpWithFeatures(
  WidgetTester tester,
  Widget child, {
  required Size size,
  required List<DisplayFeature> features,
  TextDirection direction = TextDirection.ltr,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
      builder: (context, appChild) => Directionality(
        textDirection: direction,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(displayFeatures: features),
          child: appChild!,
        ),
      ),
      home: Scaffold(body: child),
    ),
  );
  await tester.pump();
}

void main() {
  group('QuarkDisplayFeatures', () {
    testWidgets('returns empty bounds on non-foldable and cutout screens', (
      tester,
    ) async {
      late QuarkDisplayFeatures resolved;
      await _pumpWithFeatures(
        tester,
        Builder(
          builder: (context) {
            resolved = QuarkDisplayFeatures.of(context);
            return const SizedBox.shrink();
          },
        ),
        size: _duoLandscape,
        features: const [
          DisplayFeature(
            bounds: Rect.fromLTRB(440, 0, 511, 32),
            type: DisplayFeatureType.cutout,
            state: DisplayFeatureState.unknown,
          ),
          DisplayFeature(
            bounds: Rect.fromLTRB(475.5, 0, 475.5, 669),
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureFlat,
          ),
        ],
      );

      expect(resolved.verticalHingeBounds, isNull);
      expect(resolved.horizontalHingeBounds, isNull);
      expect(resolved.horizontalTabletopBounds, isNull);
      expect(resolved.isTabletop, isFalse);
      expect(resolved.isBookPosture, isFalse);
    });

    testWidgets('exposes vertical hinge bounds and LTR/RTL pane splits', (
      tester,
    ) async {
      late QuarkDisplayFeatures ltr;
      await _pumpWithFeatures(
        tester,
        Builder(
          builder: (context) {
            ltr = QuarkDisplayFeatures.of(context);
            return const SizedBox.shrink();
          },
        ),
        size: _duoLandscape,
        features: const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ],
      );

      expect(ltr.verticalHingeBounds, _verticalHinge);
      expect(ltr.hasVerticalHinge, isTrue);
      expect(ltr.isTabletop, isFalse);
      final startSplit = ltr.splitFor(direction: TextDirection.ltr)!;
      expect(startSplit.paneWidth, 467);
      expect(startSplit.seamWidth, 17);

      final rtlSplit = ltr.splitFor(direction: TextDirection.rtl)!;
      expect(rtlSplit.paneWidth, 951 - 484);
      expect(rtlSplit.seamWidth, 17);
    });

    testWidgets('exposes half-opened vertical fold as book posture', (
      tester,
    ) async {
      const zeroWidthFold = Rect.fromLTRB(475, 0, 475, 669);
      late QuarkDisplayFeatures resolved;
      await _pumpWithFeatures(
        tester,
        Builder(
          builder: (context) {
            resolved = QuarkDisplayFeatures.of(context);
            return const SizedBox.shrink();
          },
        ),
        size: _duoLandscape,
        features: const [
          DisplayFeature(
            bounds: zeroWidthFold,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      expect(resolved.verticalHingeBounds, zeroWidthFold);
      expect(resolved.isBookPosture, isTrue);
      final split = resolved.splitFor(direction: TextDirection.ltr)!;
      expect(split.paneWidth, 471);
      expect(split.seamWidth, QuarkResizablePane.handleWidth);
    });

    testWidgets('exposes half-opened horizontal fold as tabletop posture', (
      tester,
    ) async {
      late QuarkDisplayFeatures resolved;
      await _pumpWithFeatures(
        tester,
        Builder(
          builder: (context) {
            resolved = QuarkDisplayFeatures.of(context);
            return const SizedBox.shrink();
          },
        ),
        size: _duoPortrait,
        features: const [
          DisplayFeature(
            bounds: _horizontalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      expect(resolved.horizontalHingeBounds, _horizontalHinge);
      expect(resolved.horizontalTabletopBounds, _horizontalHinge);
      expect(resolved.isTabletop, isTrue);
      // Under a 56pt app bar, bodyHeight is 895 (y: 56..951).
      final split = resolved.tabletopSplitFor(bodyHeight: 895)!;
      expect(split.topHeight, 467 - 56);
      expect(split.seamHeight, 17);
      expect(split.bottomHeight, 951 - 484);
    });
  });

  group('Dialogs and sheets avoid hinges', () {
    testWidgets('centered dialog and side-panel sheet avoid a vertical hinge', (
      tester,
    ) async {
      await _pumpWithFeatures(
        tester,
        Builder(
          builder: (context) => Row(
            children: [
              TextButton(
                key: const ValueKey('open_dialog'),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => ConfirmDeleteDialog(
                    title: 'Delete file?',
                    body: 'Moves the file to Trash.',
                    keyPrefix: 'test_delete',
                    onConfirm: () => Navigator.of(dialogContext).pop(),
                    onCancel: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
                child: const Text('Dialog'),
              ),
              TextButton(
                key: const ValueKey('open_side_sheet'),
                onPressed: () => showQuarkSheet<void>(
                  context,
                  title: 'Details',
                  sidePanelOnWide: true,
                  builder: (_) => const Text('Sheet content'),
                ),
                child: const Text('Side sheet'),
              ),
            ],
          ),
        ),
        size: _duoLandscape,
        features: const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      await tester.tap(find.byKey(const ValueKey('open_dialog')));
      await tester.pumpAndSettle();
      final dialogRect = tester.getRect(find.byType(ConfirmDeleteDialog));
      expect(dialogRect.overlaps(_verticalHinge), isFalse);
      expect(dialogRect.right, lessThanOrEqualTo(_verticalHinge.left));

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open_side_sheet')));
      await tester.pumpAndSettle();
      final panelRect = tester.getRect(
        find.byKey(const ValueKey('quark_sheet_side_panel')),
      );
      expect(panelRect.overlaps(_verticalHinge), isFalse);
      expect(panelRect.left, greaterThanOrEqualTo(_verticalHinge.right));
      expect(panelRect.right, _duoLandscape.width);
    });

    testWidgets(
      'centered dialog and bottom sheet avoid a horizontal tabletop fold',
      (tester) async {
        await _pumpWithFeatures(
          tester,
          Builder(
            builder: (context) => Row(
              children: [
                TextButton(
                  key: const ValueKey('open_dialog'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (dialogContext) => ConfirmDeleteDialog(
                      title: 'Delete photo?',
                      body: 'Moves the photo to Trash.',
                      keyPrefix: 'test_delete',
                      onConfirm: () => Navigator.of(dialogContext).pop(),
                      onCancel: () => Navigator.of(dialogContext).pop(),
                    ),
                  ),
                  child: const Text('Dialog'),
                ),
                TextButton(
                  key: const ValueKey('open_sheet'),
                  onPressed: () => showQuarkSheet<void>(
                    context,
                    title: 'Add to album',
                    builder: (_) => Column(
                      children: [
                        for (var i = 0; i < 30; i++)
                          SizedBox(height: 48, child: Text('Album $i')),
                      ],
                    ),
                  ),
                  child: const Text('Sheet'),
                ),
              ],
            ),
          ),
          size: _duoPortrait,
          features: const [
            DisplayFeature(
              bounds: _horizontalHinge,
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );

        await tester.tap(find.byKey(const ValueKey('open_dialog')));
        await tester.pumpAndSettle();
        final dialogRect = tester.getRect(find.byType(ConfirmDeleteDialog));
        expect(dialogRect.overlaps(_horizontalHinge), isFalse);
        expect(dialogRect.bottom, lessThanOrEqualTo(_horizontalHinge.top));

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('open_sheet')));
        await tester.pumpAndSettle();
        final sheetRect = tester.getRect(find.byType(QuarkSheet));
        expect(sheetRect.overlaps(_horizontalHinge), isFalse);
        expect(sheetRect.top, greaterThanOrEqualTo(_horizontalHinge.bottom));
      },
    );

    testWidgets('inline QuarkSheet stays below a horizontal tabletop fold', (
      tester,
    ) async {
      await _pumpWithFeatures(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkSheet(
            title: 'Members',
            onClose: () {},
            child: Column(
              children: [
                for (var i = 0; i < 40; i++)
                  SizedBox(height: 48, child: Text('Member $i')),
              ],
            ),
          ),
        ),
        size: _duoPortrait,
        features: const [
          DisplayFeature(
            bounds: _horizontalHinge,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      final sheetRect = tester.getRect(find.byType(QuarkSheet));
      expect(sheetRect.overlaps(_horizontalHinge), isFalse);
      expect(sheetRect.top, greaterThanOrEqualTo(_horizontalHinge.bottom));
      expect(tester.takeException(), isNull);
    });
  });
}
