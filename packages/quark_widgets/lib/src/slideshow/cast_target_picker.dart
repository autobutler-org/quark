import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/cast_target.dart';
import '../theme/quark_tokens.dart';

/// The list a Cast button opens: the TVs on the home network, and above them
/// the way back to the remote while something is being cast.
///
/// It never searches or casts: the caller passes [targets], the one being
/// started as [startingId], and [error] when starting failed, and is told
/// which TV was picked through [onSelected]. While one is starting no other
/// can be picked.
///
/// Key prefixes: `cast_open_remote` on the way back to the remote,
/// `cast_target_<id>` on each TV, and `cast_error` on the error.
///
/// ```dart
/// CastTargetPicker(
///   targets: controller.targets,
///   startingId: controller.startingId,
///   onSelected: castTo,
/// );
/// ```
class CastTargetPicker extends StatelessWidget {
  /// Creates the picker listing [targets].
  const CastTargetPicker({
    required this.targets,
    required this.onSelected,
    this.startingId,
    this.error,
    this.castingTo,
    this.onOpenRemote,
    super.key,
  });

  /// The TVs to choose from, in the order to list them.
  final List<CastTarget> targets;

  /// The [CastTarget.id] a cast is starting on, or null.
  final String? startingId;

  /// Why the last cast could not start, written by the caller, or null.
  final String? error;

  /// The name of the TV showing photos now, or null for none.
  final String? castingTo;

  /// Called with the picked TV's id.
  final ValueChanged<String> onSelected;

  /// Opens the remote of the cast running on [castingTo]; its row shows only
  /// with both.
  final VoidCallback? onOpenRemote;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final castingTo = this.castingTo;
    final busy = startingId != null;
    return ListView(
      shrinkWrap: true,
      children: [
        if (castingTo != null && onOpenRemote != null)
          ListTile(
            key: const ValueKey('cast_open_remote'),
            leading: const Icon(QuarkIcons.cast_connected),
            title: Text(
              'Casting to $castingTo',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: const Text('Open the remote'),
            enabled: !busy,
            onTap: onOpenRemote,
          ),
        for (final target in targets)
          ListTile(
            key: ValueKey('cast_target_${target.id}'),
            leading: const Icon(QuarkIcons.cast),
            title: Text(
              target.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: target.id == startingId
                ? const QuarkLoader(size: 20)
                : null,
            enabled: !busy,
            onTap: () => onSelected(target.id),
          ),
        if (error != null)
          Padding(
            key: const ValueKey('cast_error'),
            padding: const EdgeInsets.all(16),
            child: Text(error, style: TextStyle(color: tokens.error)),
          ),
      ],
    );
  }
}
