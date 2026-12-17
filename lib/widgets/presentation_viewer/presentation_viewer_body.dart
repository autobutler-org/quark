import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/presentation_viewer_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/slides/slide_editor_canvas.dart';
import 'package:quark/widgets/slides/slide_image.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The presentation viewer's surface: the disconnected state when the Quark
/// cannot be reached, otherwise a [QuarkPresentationView] fed from
/// [controller], drawing each slide and thumbnail with [SlideCanvas.readOnly]
/// and fetching pictures through [SlideImage].
class PresentationViewerBody extends StatelessWidget {
  /// Creates the body wired to [controller].
  const PresentationViewerBody({required this.controller, super.key});

  /// The viewer's state; the caller rebuilds this widget when it changes.
  final PresentationViewerController controller;

  @override
  Widget build(BuildContext context) {
    final error = controller.error;
    if (error != null && isQuarkUnreachableError(error)) {
      return QuarkDisconnectedView(
        hostAddress: AppSettings.instance.activeHost,
        onRetry: controller.load,
      );
    }
    final presentation = controller.presentation;
    final slides = controller.slides;
    final style = SlideEditorCanvas.styleOf(context);
    final stageImages = SlideImage.builder(controller.imageUrl);
    final thumbImages = SlideImage.builder(controller.imageUrl, animate: false);

    return QuarkPresentationView(
      slideCount: slides.length,
      currentIndex: controller.index,
      slideAspectRatio: presentation?.size.aspectRatio ?? 16 / 9,
      speakerNotes: controller.speakerNotes,
      notesOpen: controller.notesOpen,
      onToggleNotes: controller.toggleNotes,
      onSelectSlide: controller.goTo,
      warningCount: controller.warningCount,
      warningsDismissed: controller.warningsDismissed,
      onDismissWarnings: controller.dismissWarnings,
      isLoading: controller.isLoading,
      error: error == null
          ? null
          : Errors.message(error, 'open the presentation'),
      onRetry: controller.load,
      slideBuilder: (context, index) => SlideCanvas.readOnly(
        slide: slides[index],
        size: presentation!.size,
        theme: presentation.theme,
        imageBuilder: stageImages,
        style: style,
      ),
      thumbnailBuilder: (context, index) => SlideCanvas.readOnly(
        slide: slides[index],
        size: presentation!.size,
        theme: presentation.theme,
        imageBuilder: thumbImages,
        style: style,
      ),
    );
  }
}
