import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/shared_library_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings section an admin turns the household's shared photo library
/// on in (#4181), and chooses who is in it: everyone on the Quark, or the
/// people of one group.
///
/// App-coupled: it reads and drives [SharedLibraryController]. Shown to an
/// admin only, since the setting is the Quark's.
///
/// Keys: `settings_shared_library` on the switch row and
/// `settings_shared_library_who` on the "Choose who" dropdown, shown while
/// the library is on.
///
/// ```dart
/// if (isAdmin) const SharedLibrarySetting()
/// ```
class SharedLibrarySetting extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const SharedLibrarySetting({this.controller, this.onChanged, super.key});

  /// The setting; a new [SharedLibraryController] when null.
  final SharedLibraryController? controller;

  /// Called after a change was tried, so whatever else shows the library can
  /// ask for it again.
  final VoidCallback? onChanged;

  @override
  State<SharedLibrarySetting> createState() => SharedLibrarySettingState();
}

/// The state of [SharedLibrarySetting]: the controller it made, if it made
/// one.
class SharedLibrarySettingState extends State<SharedLibrarySetting> {
  late final SharedLibraryController _controller =
      widget.controller ?? SharedLibraryController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _change(Future<void> change) async {
    await change;
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return QuarkSection(
      title: 'Shared library',
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final c = _controller;
          if (c.isLoading) return const Center(child: QuarkLoader(size: 20));
          final library = c.library;
          final error = c.error;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsRow.toggle(
                key: const ValueKey('settings_shared_library'),
                title: const Text('Turn on'),
                subtitle: const Text(
                  'Everyone on this Quark can add photos to one family '
                  "library and see everything in it. Each person's other "
                  'photos stay private.',
                ),
                value: library.enabled,
                onChanged: c.canChange
                    ? (on) => unawaited(_change(c.setEnabled(on)))
                    : null,
              ),
              if (library.enabled &&
                  c.groups.any((group) => group.id == library.groupId)) ...[
                SizedBox(height: tokens.spacingSm),
                KeyedSubtree(
                  // A save that failed puts the old choice back.
                  key: ValueKey((library.groupId, c.canChange, error)),
                  child: QuarkDropdownField<int>(
                    key: const ValueKey('settings_shared_library_who'),
                    labelText: 'Choose who',
                    initialValue: library.groupId,
                    items: [
                      for (final group in c.groups)
                        DropdownMenuItem(
                          value: group.id,
                          child: Text(
                            group.builtin
                                ? 'Everyone on this Quark'
                                : group.name,
                          ),
                        ),
                    ],
                    onChanged: c.canChange
                        ? (id) {
                            if (id != null) {
                              unawaited(_change(c.chooseGroup(id)));
                            }
                          }
                        : null,
                  ),
                ),
              ],
              if (error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  error,
                  key: const ValueKey('settings_shared_library_error'),
                  style: TextStyle(color: tokens.error),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
