import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a `.qdoc` drawn read-only on the document editor's own
/// page (#4715): the same [DocumentPageFrame] in the same
/// [QuarkDocumentLayout], with no toolbar and no caret.
///
/// It holds the version's [bytes] and nothing else, so it has no way to
/// save: the [QuillController] it builds is read-only and is thrown away with
/// the view. Bytes that are not a document show an empty page.
class VersionQdocView extends StatefulWidget {
  /// Draws the `.qdoc` in [bytes].
  const VersionQdocView({required this.bytes, super.key});

  /// The document, as the `.qdoc` file holds it.
  final Uint8List bytes;

  @override
  State<VersionQdocView> createState() => _VersionQdocViewState();
}

class _VersionQdocViewState extends State<VersionQdocView> {
  late final QuillController _controller = QuillController(
    document: _decode(widget.bytes),
    selection: const TextSelection.collapsed(offset: 0),
    readOnly: true,
  );
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();

  static Document _decode(Uint8List bytes) {
    try {
      final root = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      final ops = root is Map<String, dynamic> ? root['ops'] : null;
      if (ops is List) return Document.fromJson(ops);
    } on FormatException {
      // Not a document: the page stays empty.
    }
    return Document();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final darkPage = settings.documentDarkPage.value;
    final themeColor = settings.themeColor.value;
    final pageCs = DocumentPageFrame.pageScheme(
      darkPage: darkPage,
      themeColor: themeColor,
    );
    return QuarkDocumentLayout(
      pageColor: pageCs.surface,
      pageBorderColor: pageCs.outline,
      page: DocumentPageFrame(
        controller: _controller,
        editorFocus: _focus,
        scrollController: _scroll,
        darkPage: darkPage,
        themeColor: themeColor,
        isReadOnly: true,
        onTap: () {},
        onKeyPressed: (_, _) => null,
      ),
    );
  }
}
