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

/// The Sheets page: the user's `.qsheet` spreadsheets, with a way to start a
/// new one. A search also matches sheet contents and lists the docs whose
/// names match. Its state is a [DocSheetListingController], shared with Docs.
class SheetsPage extends StatefulWidget {
  const SheetsPage({super.key});

  @override
  State<SheetsPage> createState() => _SheetsPageState();
}

class _SheetsPageState extends State<SheetsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _controller = DocSheetListingController(
    fileType: 'qsheet',
    otherType: 'qdoc',
    emptyFile: '{"tabs":[{"name":"Sheet 1","data":{"columns":[],"rows":[]}}]}',
  );
  final _search = TextEditingController();
  late final Listenable _listing;
  bool _hadOtherApp = false;

  @override
  void initState() {
    _hadOtherApp = AppSettings.instance.hasApp(AppId.docs);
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
    final hasOther = AppSettings.instance.hasApp(AppId.docs);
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

  void _openDoc(FileNode node) {
    if (AppSettings.instance.hasApp(AppId.docs)) {
      openFilePage(
        GoRouter.of(context),
        AppRoutes.docFile(
          node.apiPath,
          serial: node.deviceSerial,
          from: AppRoutes.sheets,
        ),
      );
    } else if (AppSettings.instance.hasApp(AppId.files)) {
      openFilePage(
        GoRouter.of(context),
        AppRoutes.viewFilePath(
          node.apiPath,
          serial: node.deviceSerial,
          from: AppRoutes.sheets,
        ),
      );
    }
  }

  void _openSheet(FileNode node) => openFilePage(
    GoRouter.of(context),
    AppRoutes.sheetFile(
      node.apiPath,
      serial: node.deviceSerial,
      from: AppRoutes.sheets,
    ),
  );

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
      title: 'New Spreadsheet',
      hintText: 'Spreadsheet name',
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final path = await _controller.create(name);
      if (mounted) {
        openFilePage(
          GoRouter.of(context),
          AppRoutes.sheetFile(path, from: AppRoutes.sheets),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.upload(e, 'create the sheet'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FileLibraryPage(
      title: 'Sheets',
      icon: QuarkIcons.table_chart_outlined,
      drawerSection: QuarkDrawerSection.sheets,
      keyPrefix: 'sheets',
      createLabel: 'New spreadsheet',
      onCreate: _create,
      searchController: _search,
      searchHint: 'Search sheets…',
      onRefresh: manualRefresh,
      isRefreshing: isRefreshing,
      child: ListenableBuilder(
        listenable: _listing,
        builder: (context, _) => DocSheetBody(
          kind: DocSheetKind.sheets,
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
