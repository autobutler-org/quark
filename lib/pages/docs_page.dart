import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/doc_sheet_listing_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/delete_doc_sheet.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/rename_doc_sheet.dart';
import 'package:quark/widgets/doc_sheet_body.dart';
import 'package:quark/widgets/doc_sheet_kind.dart';
import 'package:quark/widgets/layout/file_library_page.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Docs page: the user's `.qdoc` documents, with a way to start a new one.
/// A search also matches document contents and lists the sheets whose names
/// match. Its state is a [DocSheetListingController], shared with Sheets.
class DocsPage extends StatefulWidget {
  const DocsPage({super.key});

  @override
  State<DocsPage> createState() => _DocsPageState();
}

class _DocsPageState extends State<DocsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _controller = DocSheetListingController(
    fileType: 'qdoc',
    otherType: 'qsheet',
    emptyFile: '{"ops":[{"insert":"\\n"}]}',
  );
  final _search = TextEditingController();
  late final Listenable _listing;
  bool _hadOtherApp = false;

  @override
  void initState() {
    _hadOtherApp = AppSettings.instance.hasApp(AppId.sheets);
    _listing = Listenable.merge([
      _controller,
      AppSettings.instance.isAdmin,
      AppSettings.instance.apps,
    ]);
    AppSettings.instance.apps.addListener(_onAppsChanged);
    super.initState();
    _search.addListener(() => _controller.setQuery(_search.text));
  }

  void _onAppsChanged() {
    final hasOther = AppSettings.instance.hasApp(AppId.sheets);
    if (hasOther && !_hadOtherApp) {
      _hadOtherApp = true;
      unawaited(manualRefresh());
    } else {
      _hadOtherApp = hasOther;
    }
  }

  @override
  void dispose() {
    AppSettings.instance.apps.removeListener(_onAppsChanged);
    _search.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _openDoc(FileNode node) => openFilePage(
    GoRouter.of(context),
    AppRoutes.docFile(
      node.apiPath,
      serial: node.deviceSerial,
      from: AppRoutes.docs,
    ),
  );

  void _openSheet(FileNode node) {
    if (AppSettings.instance.hasApp(AppId.sheets)) {
      openFilePage(
        GoRouter.of(context),
        AppRoutes.sheetFile(
          node.apiPath,
          serial: node.deviceSerial,
          from: AppRoutes.docs,
        ),
      );
    } else if (AppSettings.instance.hasApp(AppId.files)) {
      openFilePage(
        GoRouter.of(context),
        AppRoutes.viewFilePath(
          node.apiPath,
          serial: node.deviceSerial,
          from: AppRoutes.docs,
        ),
      );
    }
  }

  Future<void> _rename(FileNode node) async {
    final renamed = await renameDocOrSheet(
      context,
      node,
      siblings: _controller.siblings,
    );
    if (renamed != null) manualRefresh();
  }

  Future<void> _delete(FileNode node) async {
    if (await deleteDocOrSheet(context, node)) manualRefresh();
  }

  Future<void> _create() async {
    final name = await promptForNewFileName(
      context,
      title: 'New Document',
      hintText: 'Document name',
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final path = await _controller.create(name);
      if (mounted) {
        openFilePage(
          GoRouter.of(context),
          AppRoutes.docFile(path, from: AppRoutes.docs),
          extra: true,
        );
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.upload(e, 'create the document'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FileLibraryPage(
      title: 'Docs',
      icon: QuarkIcons.description_outlined,
      drawerSection: QuarkDrawerSection.docs,
      keyPrefix: 'docs',
      createLabel: 'New document',
      onCreate: _create,
      searchController: _search,
      searchHint: 'Search docs…',
      onRefresh: manualRefresh,
      isRefreshing: isRefreshing,
      child: ListenableBuilder(
        listenable: _listing,
        builder: (context, _) => DocSheetBody(
          kind: DocSheetKind.docs,
          loading: isInitialLoad && !_controller.hasListing,
          error: _controller.error,
          files: _controller.filtered,
          otherFiles: _controller.otherFiltered,
          contentResults: _controller.contentResults,
          contentSearching: _controller.contentSearching,
          searchQuery: _controller.query,
          onRetry: manualRefresh,
          onCreateNew: _create,
          onOpenDoc: _openDoc,
          onOpenSheet: _openSheet,
          onRename: _rename,
          onDelete: _delete,
        ),
      ),
    );
  }
}
