import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/household_sheet_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings › People's Print household sheet dialog host (#5224): renders
/// [HouseholdSheetDialog] over [HouseholdSheetController], formats any error
/// with [Errors.message], and closes once the platform print dialog finishes.
///
/// Mirrors `CalendarPrintDialogHost`: app-side because it coordinates the
/// controller, bundled Geist fonts, and the platform print dialog while
/// keeping [HouseholdSheetDialog] pure in `quark_widgets`.
class HouseholdSheetDialogHost extends StatefulWidget {
  /// Creates the dialog host for [adminUsernames].
  const HouseholdSheetDialogHost({
    required this.adminUsernames,
    this.onNameSecondAdult,
    this.controller,
    super.key,
  });

  /// Active admin usernames currently on the Quark.
  final List<String> adminUsernames;

  /// Called after the dialog closes when the admin taps **Name a second
  /// adult**.
  final VoidCallback? onNameSecondAdult;

  /// Optional controller injected by tests; created and disposed here when
  /// null.
  final HouseholdSheetController? controller;

  @override
  State<HouseholdSheetDialogHost> createState() =>
      _HouseholdSheetDialogHostState();
}

class _HouseholdSheetDialogHostState extends State<HouseholdSheetDialogHost> {
  late final HouseholdSheetController _controller =
      widget.controller ??
      HouseholdSheetController(adminUsernames: widget.adminUsernames);

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _print(HouseholdSheetFields fields) async {
    final printed = await _controller.printSheet(fields);
    if (printed && mounted) {
      Navigator.of(context).pop();
    }
  }

  void _nameSecondAdult() {
    Navigator.of(context).pop();
    widget.onNameSecondAdult?.call();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final loadError = _controller.loadError;
        final printError = _controller.printError;
        return HouseholdSheetDialog(
          quarkName: _controller.quarkName,
          homeAddress: _controller.homeAddress,
          quarkId: _controller.quarkId,
          adminUsernames: _controller.adminUsernames,
          hasOnlyOneAdmin: _controller.hasOnlyOneAdmin,
          isLoading: _controller.isLoading,
          loadError: loadError == null
              ? null
              : Errors.message(loadError, 'load your Quark details'),
          onRetry: _controller.load,
          isPrinting: _controller.isPrinting,
          error: printError == null
              ? null
              : Errors.message(printError, 'print the household sheet'),
          onNameSecondAdult: widget.onNameSecondAdult == null
              ? null
              : _nameSecondAdult,
          onPrint: _print,
          onCancel: () => Navigator.of(context).pop(),
        );
      },
    );
  }
}
