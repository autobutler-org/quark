import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:quark/utils/document_markdown_shortcuts.dart';
import 'package:quark/utils/editor_shortcuts.dart';
import 'package:quark/widgets/document_editor/document_checklist_box.dart';
import 'package:quark/widgets/document_editor/document_word_drag.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A `QuillEditorConfig.onKeyPressed` handler: non-null stops the event.
typedef DocumentEditorKeyHandler =
    KeyEventResult? Function(KeyEvent event, Node? node);

/// The editor's block styles in [cs], with body text at [bodySize].
///
/// Every other size scales with it, so a phone's larger body text (#4228)
/// keeps headings and code in the same proportion as on the page card.
DefaultStyles _quillStyles(
  ColorScheme cs,
  double bodySize,
  QuarkTokens tokens,
) {
  final scale = bodySize / QuarkDocumentLayout.wideBodyFontSize;
  final fg = cs.onSurface;
  final muted = cs.onSurface.withValues(alpha: 0.5);
  final codeBg = cs.surfaceContainerHighest;
  final outline = cs.outline;
  // Match QuarkDocumentView's bottom gap between blocks so a converted .docx
  // does not collapse its paragraphs together in the editor (#6084).
  final paragraphSpacing = VerticalSpacing(0, tokens.spacingMd);

  // `leadingDistribution` is spelled out so every block agrees on where the
  // extra 0.7 of line height goes. A list marker is a plain `Text`, which
  // inherits `even` from the Material theme's typography, while the line
  // beside it is a `RichText` that falls back to the engine's `proportional`.
  // The two split the leading differently, which floated the marker a couple
  // of pixels above the item text's baseline (#2432).
  TextStyle base([double size = QuarkDocumentLayout.wideBodyFontSize]) =>
      TextStyle(
        color: fg,
        fontSize: size * scale,
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  return DefaultStyles(
    paragraph: DefaultTextBlockStyle(
      base(),
      HorizontalSpacing.zero,
      paragraphSpacing,
      VerticalSpacing.zero,
      null,
    ),
    // flutter_quill wraps aligned lines (including centered headings and
    // aligned paragraphs) in an align block whose built-in style leaves both
    // block and inter-line spacing at zero, so give it the same bottom gap as
    // plain paragraphs (#6084).
    align: DefaultTextBlockStyle(
      base(),
      HorizontalSpacing.zero,
      paragraphSpacing,
      paragraphSpacing,
      null,
    ),
    h1: DefaultTextBlockStyle(
      base(26).copyWith(fontWeight: FontWeight.w600, color: fg),
      HorizontalSpacing.zero,
      const VerticalSpacing(20, 6),
      VerticalSpacing.zero,
      null,
    ),
    h2: DefaultTextBlockStyle(
      base(20).copyWith(fontWeight: FontWeight.w600, color: fg),
      HorizontalSpacing.zero,
      const VerticalSpacing(16, 4),
      VerticalSpacing.zero,
      null,
    ),
    h3: DefaultTextBlockStyle(
      base(16).copyWith(fontWeight: FontWeight.w600, color: fg),
      HorizontalSpacing.zero,
      const VerticalSpacing(12, 4),
      VerticalSpacing.zero,
      null,
    ),
    placeHolder: DefaultTextBlockStyle(
      base().copyWith(color: muted),
      HorizontalSpacing.zero,
      VerticalSpacing.zero,
      VerticalSpacing.zero,
      null,
    ),
    // A block style left null here does not inherit `paragraph` — flutter_quill
    // merges its own default over it, which is 16px/1.15 in the *ambient*
    // theme's color rather than the page's. That is what made a list item
    // render bigger and in the wrong color than the body text around it
    // (#1748), so lists and their bullets get the paragraph style explicitly.
    lists: DefaultListBlockStyle(
      base(),
      HorizontalSpacing.zero,
      VerticalSpacing.zero,
      VerticalSpacing.zero,
      null,
      null,
      indentWidthBuilder: _indentWidth,
    ),
    leading: DefaultTextBlockStyle(
      base(),
      HorizontalSpacing.zero,
      VerticalSpacing.zero,
      VerticalSpacing.zero,
      null,
    ),
    quote: DefaultTextBlockStyle(
      base().copyWith(color: muted, fontStyle: FontStyle.italic),
      const HorizontalSpacing(16, 0),
      const VerticalSpacing(6, 6),
      VerticalSpacing.zero,
      BoxDecoration(
        border: Border(left: BorderSide(color: cs.primary, width: 3)),
      ),
    ),
    inlineCode: InlineCodeStyle(
      style: TextStyle(
        fontFamily: 'monospace',
        fontSize: 13 * scale,
        color: fg,
        backgroundColor: codeBg,
      ),
      backgroundColor: codeBg,
      radius: const Radius.circular(4),
    ),
    code: DefaultTextBlockStyle(
      TextStyle(fontFamily: 'monospace', fontSize: 13 * scale, color: fg),
      const HorizontalSpacing(16, 16),
      const VerticalSpacing(8, 8),
      VerticalSpacing.zero,
      BoxDecoration(
        color: codeBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: outline),
      ),
    ),
    color: fg,
  );
}

/// How far a block sits from the page's left edge.
///
/// flutter_quill reads this from `lists` for every block, not only lists. Its
/// default steps one font size per indent level, 14px here, which put a nested
/// list item barely right of its parent so it read as a sibling. This adds a
/// second font size per level, so each level steps as far as the bullet
/// gutter is wide (#2464).
HorizontalSpacing _indentWidth(
  Block block,
  BuildContext context,
  int count,
  LeadingBlockNumberPointWidth numberPointWidth,
) {
  final spacing = TextBlockUtils.defaultIndentWidthBuilder(
    block,
    context,
    count,
    numberPointWidth,
  );
  final level = block.style.attributes[Attribute.indent.key]?.value as int?;
  if (level == null) return spacing;
  final fontSize =
      QuillStyles.getStyles(context, false)?.paragraph?.style.fontSize ?? 16;
  return HorizontalSpacing(spacing.left + fontSize * level, spacing.right);
}

/// The editor on the document's page, in the page's own colors.
///
/// The page's surface — a card on a wide screen, edge to edge on a phone — is
/// [QuarkDocumentLayout]'s, and the body text size follows the layout it is
/// in through [QuarkDocumentLayout.bodyFontSizeOf].
class DocumentPageFrame extends StatefulWidget {
  final QuillController controller;
  final FocusNode editorFocus;
  final ScrollController scrollController;

  /// Page brightness, chosen independently of the global theme toggle (#938).
  final bool darkPage;

  /// The app's theme color, so the page wears the same palette as the chrome
  /// around it in whichever brightness [darkPage] picks.
  final QuarkThemeColor themeColor;

  /// Read-only / edit mode (#939) — drives whether a caret is drawn at all.
  final bool isReadOnly;
  final VoidCallback onTap;
  final DocumentEditorKeyHandler onKeyPressed;

  const DocumentPageFrame({
    required this.controller,
    required this.editorFocus,
    required this.scrollController,
    required this.darkPage,
    required this.themeColor,
    required this.isReadOnly,
    required this.onTap,
    required this.onKeyPressed,
    super.key,
  });

  /// The page's colors: the app's dark or light scheme as [darkPage] picks,
  /// in the app's [themeColor] rather than classic's. This keeps the page
  /// consistent with the rest of the app's design language while letting the
  /// user choose its brightness independently of the global theme toggle.
  static ColorScheme pageScheme({
    required bool darkPage,
    required QuarkThemeColor themeColor,
  }) => darkPage
      ? QuarkTheme.dark(themeColor: themeColor).colorScheme
      : QuarkTheme.light(themeColor: themeColor).colorScheme;

  @override
  State<DocumentPageFrame> createState() => _DocumentPageFrameState();
}

class _DocumentPageFrameState extends State<DocumentPageFrame> {
  final GlobalKey<EditorState> _editorKey = GlobalKey<EditorState>();
  final ValueNotifier<int> _semanticsRevision = ValueNotifier<int>(0);

  QuillRawEditorState? get _rawEditor {
    final state = _editorKey.currentState;
    return state is QuillRawEditorState ? state : null;
  }

  @override
  void initState() {
    super.initState();
    widget.editorFocus.addListener(_onFocusChanged);
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(DocumentPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editorFocus != widget.editorFocus) {
      oldWidget.editorFocus.removeListener(_onFocusChanged);
      widget.editorFocus.addListener(_onFocusChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (widget.isReadOnly && !oldWidget.isReadOnly) {
      _rawEditor?.closeConnectionIfNeeded();
    } else if (!widget.isReadOnly &&
        oldWidget.isReadOnly &&
        widget.editorFocus.hasFocus) {
      _openConnection();
    }
  }

  @override
  void dispose() {
    widget.editorFocus.removeListener(_onFocusChanged);
    widget.controller.removeListener(_onControllerChanged);
    _semanticsRevision.dispose();
    super.dispose();
  }

  void _openConnection() {
    if (widget.isReadOnly || !widget.editorFocus.hasFocus) return;
    final raw = _rawEditor;
    if (raw == null || !raw.mounted || raw.hasConnection) return;
    // Wait until QuillRawEditor has rebuilt with readOnly == false; opening
    // during DocumentPageFrame.didUpdateWidget would attach with readOnly: true
    // and mark the web textarea readonly (#4674).
    if (!raw.widget.config.readOnly && raw.renderEditor.hasSize) {
      raw.openConnectionIfNeeded();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openConnection();
      });
    }
  }

  // flutter_quill registers its focus listener in initState only when mounted
  // editable, so opening a document read-only and switching to edit mode leaves
  // focus transitions without opening or closing the text input connection
  // (#4674).
  void _onFocusChanged() {
    if (widget.isReadOnly || !widget.editorFocus.hasFocus) {
      _rawEditor?.closeConnectionIfNeeded();
    } else {
      _openConnection();
    }
  }

  // On web, clicking a formatting button blurs the semantics textarea and
  // deactivates SemanticsTextEditingStrategy while editorFocus stays focused.
  // Bumping the semantics revision forces SemanticTextField.update() to
  // re-activate and restore DOM focus when formatting changes without editing
  // plain text (#4674).
  void _onControllerChanged() {
    if (kIsWeb && !widget.isReadOnly && widget.editorFocus.hasFocus) {
      _semanticsRevision.value++;
    }
  }

  void _onSemanticsFocus() {
    if (widget.isReadOnly) return;
    if (!widget.editorFocus.hasFocus) {
      widget.editorFocus.requestFocus();
      return;
    }
    // On web, refocusing the semantics textarea after a DOM blur sends
    // SemanticsAction.focus while editorFocus still has focus. Calling
    // openConnectionIfNeeded() sends TextInput.show without closing the client
    // (which would trigger an asynchronous safeBlur), and bumping the revision
    // dirties the semantics node so SemanticTextField.update() re-activates
    // SemanticsTextEditingStrategy (#4674).
    final raw = _rawEditor;
    if (raw != null && raw.mounted) {
      if (raw.hasConnection || raw.renderEditor.hasSize) {
        raw.openConnectionIfNeeded();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openConnection();
        });
      }
    }
    if (kIsWeb) _semanticsRevision.value++;
  }

  @override
  Widget build(BuildContext context) {
    final pageCs = DocumentPageFrame.pageScheme(
      darkPage: widget.darkPage,
      themeColor: widget.themeColor,
    );

    // The GestureDetector only ever sees taps on the page margin: the
    // editor's own recognizer wins the arena over the text itself, which is
    // why the config below reports those separately (#1853).
    return GestureDetector(
      onTap: () {
        widget.onTap();
        if (kIsWeb && !widget.isReadOnly && widget.editorFocus.hasFocus) {
          _semanticsRevision.value++;
        }
      },
      behavior: HitTestBehavior.translucent,
      // flutter_quill runs its own text input but exposes no text field to
      // semantics. With semantics on, the web engine types only into the
      // DOM element of a focused, enabled text-field node, so without
      // this every keystroke went nowhere on web (#3743). The node is a
      // leaf, or an inner focusable node takes the click and blurs the
      // field; `value` keeps the text readable to native screen readers.
      // A read-only page leaves its lines as separate nodes to read. The
      // wrapper stays in the tree either way so toggling edit mode does
      // not remount the editor. Drop it once flutter_quill publishes
      // these itself (flutter-quill issue 2531).
      child: ListenableBuilder(
        listenable: Listenable.merge([
          widget.editorFocus,
          widget.controller,
          _semanticsRevision,
        ]),
        builder: (context, child) => Semantics(
          container: !widget.isReadOnly,
          textField: !widget.isReadOnly,
          multiline: widget.isReadOnly ? null : true,
          enabled: widget.isReadOnly ? null : true,
          focused: widget.isReadOnly ? null : widget.editorFocus.hasFocus,
          value: widget.isReadOnly
              ? null
              : widget.controller.document.toPlainText(),
          currentValueLength: kIsWeb && !widget.isReadOnly
              ? _semanticsRevision.value
              : null,
          onFocus: widget.isReadOnly ? null : _onSemanticsFocus,
          excludeSemantics: !widget.isReadOnly,
          child: child,
        ),
        child: DocumentWordDrag(
          controller: widget.controller,
          editorKey: _editorKey,
          child: QuillEditor.basic(
            controller: widget.controller,
            focusNode: widget.editorFocus,
            scrollController: widget.scrollController,
            config: QuillEditorConfig(
              editorKey: _editorKey,
              autoFocus: false,
              expands: false,
              padding: EdgeInsets.zero,
              placeholder: 'Start writing…',
              // A caret only ever appears where typing works. Left to its
              // default, `EditableText` paints one in read-only mode too —
              // and because the field is not focused the blink timer never
              // starts, so it sits there static, reading as "ready to type"
              // when keystrokes go nowhere (#1853).
              showCursor: !widget.isReadOnly,
              // Tab indents the current block, the way it does in every other
              // document editor. Left off — flutter_quill's default — it only
              // indents when the caret sits at the very start of an existing
              // list item, and drops a literal tab character everywhere else
              // (#1855).
              enableAlwaysIndentOnTab: true,
              // A tap on the text itself. False means "not handled here", so
              // Quill still places the caret where the user clicked — the
              // caller only learns the tap happened (#1853).
              onTapUp: (details, getPosition) {
                widget.onTap();
                return false;
              },
              customStyles: _quillStyles(
                pageCs,
                QuarkDocumentLayout.bodyFontSizeOf(context),
                QuarkTokens.of(context),
              ),
              // ignore: experimental_member_use
              customLeadingBlockBuilder: (node, config) =>
                  config.lineSize == null
                  ? null
                  : DocumentChecklistBox(config: config),
              customShortcuts: editorNavigationShortcuts(),
              // Type the markdown, get the block — see
              // [documentSpaceShortcuts] for the whole table (#1854).
              // ignore: experimental_member_use
              characterShortcutEvents: documentCharacterShortcuts,
              // ignore: experimental_member_use
              spaceShortcutEvents: documentSpaceShortcuts,
              // Tab in a code block indents the code, not the block — see
              // [codeBlockTabHandler]. Everything else goes to the caller,
              // which keeps Quill's built-in search dialog from opening on top
              // of the inline find bar — see [quillFindKeyInterceptor].
              // ignore: experimental_member_use
              onKeyPressed: (event, node) =>
                  codeBlockTabHandler(widget.controller, event) ??
                  widget.onKeyPressed(event, node),
            ),
          ),
        ),
      ),
    );
  }
}
