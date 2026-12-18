import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the document Properties bottom sheet (#3275), showing
/// [QuarkDocumentProperties] and rebuilding as [listenable] changes through
/// loading, error, and retry states.
Future<void> showDocumentPropertiesSheet(
  BuildContext context, {
  required Listenable listenable,
  required DocumentProperties? Function() properties,
  required bool Function() isLoading,
  required Object? Function() error,
  required VoidCallback onRetry,
}) => showQuarkSheet<void>(
  context,
  title: 'Properties',
  builder: (_) => ListenableBuilder(
    listenable: listenable,
    builder: (_, _) {
      final currentError = error();
      return QuarkDocumentProperties(
        properties: properties(),
        isLoading: isLoading(),
        error: currentError == null
            ? null
            : Errors.message(currentError, 'load the properties'),
        onRetry: onRetry,
      );
    },
  ),
);

/// Triggers lazy loading on [controller] and opens its Properties sheet
/// (#3275).
Future<void> showControllerPropertiesSheet(
  BuildContext context,
  DocumentPropertiesMixin controller,
) {
  controller.ensurePropertiesLoaded();
  return showDocumentPropertiesSheet(
    context,
    listenable: controller,
    properties: () => controller.properties,
    isLoading: () => controller.isLoadingProperties,
    error: () => controller.propertiesError,
    onRetry: controller.loadProperties,
  );
}
