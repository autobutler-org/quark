import 'package:material_ui/material_ui.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/widgets/slides/slide_image.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a `.qslide` as a scrolling column of its slides, each
/// drawn read-only by [SlideCanvas.readOnly] under its number (#4715).
///
/// It draws a [Presentation] already decoded from the version's bytes, or
/// converted by the Quark from a version of a PowerPoint file (#4738), so
/// there is no file behind it to save to. A picture on a slide is fetched by
/// its path on the internal drive, as the editor fetches it; one inside the
/// PowerPoint file (`part:ppt/media/...`) from [partUrl].
///
/// Key prefixes: `version_slide_<index>` on each slide, counting from 0.
class VersionQslideView extends StatelessWidget {
  /// Draws every slide of [presentation].
  const VersionQslideView({
    required this.presentation,
    this.partUrl,
    super.key,
  });

  /// The deck the version holds.
  final Presentation presentation;

  /// The URL of a picture inside the version's PowerPoint file, from its
  /// entry name; null for a `.qslide`, which names none.
  final Uri Function(String part)? partUrl;

  /// Where a picture a slide names by [source] is fetched from: a path on the
  /// internal drive, as the slide editor reads it, or an entry inside the
  /// version's PowerPoint file.
  Uri _imageUrl(String source) {
    final trimmed = source.trim();
    final partUrl = this.partUrl;
    if (ImageSource.parse(trimmed) case PackagePartImage(
      :final part,
    ) when partUrl != null) {
      return partUrl(part);
    }
    return FilesService.constructMediaUrl(
      trimmed.replaceAll(RegExp(r'^/+'), ''),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final slides = presentation.slides;
    final size = presentation.size;
    final imageBuilder = SlideImage.builder(_imageUrl, animate: false);
    return ListView.separated(
      padding: EdgeInsets.all(tokens.spacingMd),
      itemCount: slides.length,
      separatorBuilder: (_, _) => SizedBox(height: tokens.spacingLg),
      itemBuilder: (context, i) => Column(
        key: ValueKey('version_slide_$i'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Slide ${i + 1}',
            style: TextStyle(color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingXs),
          AspectRatio(
            aspectRatio: size.aspectRatio,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: tokens.border),
              ),
              child: SlideCanvas.readOnly(
                slide: slides[i],
                size: size,
                imageBuilder: imageBuilder,
                theme: presentation.theme,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
