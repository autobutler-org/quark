import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/services/quark_discovery.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/hosts/emulator_loopback_hint.dart';
import 'package:quark/widgets/nearby_quarks.dart';

/// Add/edit dialog for a single Quark.
///
/// Owns its text controllers so they live exactly as long as the dialog's
/// element. They used to be created by the caller and disposed in a post-frame
/// callback once `showDialog` resolved, which killed them while the dismiss
/// transition was still running and the fields were still mounted — hence
/// "A TextEditingController was used after being disposed".
///
/// It also only ever pops a [HostEntry]: saving is the caller's job, so the
/// route stack is never mutated while this dialog is on screen (#1623).
///
/// Save checks the address first. An address nothing answers on used to be
/// accepted in silence, which made the active host a dead one and walked the
/// user into terms and a sign-in form for a Quark that was never there
/// (#2032). A failed check keeps the dialog open on the address that failed,
/// because a typo is the likeliest reason; the second press saves it anyway,
/// for the Quark that is simply switched off right now.
///
/// A typed local name that does not answer is retried as `.local`, `.lan` and
/// bare, and the name that answered is the one saved (#2518).
///
/// On iOS and Android it also lists the Quarks found on the local network
/// (#2312); tapping one fills in its address, and its name when the nickname
/// is still empty.
///
/// On Android a typed `localhost` gets an [EmulatorLoopbackHint] under the
/// address field (#2070).
class HostDialog extends StatefulWidget {
  const HostDialog({
    super.key,
    required this.isEdit,
    this.initial,
    this.browse,
  });

  final bool isEdit;
  final HostEntry? initial;

  /// Passed to [NearbyQuarks]; a test passes a fake browser.
  final QuarkBrowser? browse;

  @override
  State<HostDialog> createState() => _HostDialogState();
}

class _HostDialogState extends State<HostDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initial?.name ?? '',
  );
  late final TextEditingController _address = TextEditingController(
    text: widget.initial?.hostAddress ?? '',
  );

  /// True while the probe is out.
  bool _checking = false;

  /// The address the probe could not reach, so editing it asks again instead
  /// of offering to save a different address unchecked.
  String? _unreachableAddress;

  /// Pairing or verification error copy from [Errors]. Unlike
  /// [_unreachableAddress], a pairing error never offers "Save anyway".
  String? _error;

  /// Whether this dialog is editing a Quark with a pinned or forgotten Quark
  /// ID. Its address can only be changed through the explicit Change address
  /// re-pairing step (#4873).
  bool get _addressLocked {
    final initial = widget.initial;
    if (!widget.isEdit || initial == null) return false;
    return initial.identityPublicKey != null ||
        AppSettings.instance.forgottenIdentityFor(initial.hostAddress) != null;
  }

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  /// The address as it will be stored. `addHost` normalizes too; doing it
  /// here keeps the address that is probed and the address that is saved the
  /// same string.
  String get _normalizedAddress => normalizeHostAddress(_address.text.trim());

  bool get _offersSaveAnyway =>
      _error == null &&
      _unreachableAddress != null &&
      _unreachableAddress == _normalizedAddress;

  Future<void> _submit() async {
    final name = _name.text.trim();
    final rawAddress = _address.text.trim();
    if (_checking) return;

    if (_addressLocked) {
      if (name.isEmpty) return;
      final initial = widget.initial!;
      Navigator.of(context).pop(
        HostEntry(
          name: name,
          hostAddress: initial.hostAddress,
          remoteAddress: initial.remoteAddress,
          ownTailnet: initial.ownTailnet,
          household: initial.household,
          nodeName: initial.nodeName,
          identityPublicKey: initial.identityPublicKey,
        ),
      );
      return;
    }

    if (rawAddress.isEmpty) return;

    // A pasted pairing link (<home address>/connect?id=<Quark ID>, #4873)
    // verifies /identity against `id` before saving. Never falls back to
    // "Save anyway".
    if (!widget.isEdit && PairingLink.looksLikePairingLink(rawAddress)) {
      final link = PairingLink.tryParse(rawAddress);
      if (link == null) {
        setState(() {
          _unreachableAddress = null;
          _error = Errors.pairingLinkInvalid;
        });
        return;
      }
      setState(() {
        _checking = true;
        _unreachableAddress = null;
        _error = null;
      });
      try {
        final identity = await pairingLinkVerifier(link);
        if (!mounted) return;
        final existingPin = AppSettings.instance.pinnedIdentityFor(
          link.address,
        );
        final forgottenPin = AppSettings.instance.forgottenIdentityFor(
          link.address,
        );
        final conflict =
            existingPin != null && existingPin != identity.publicKey
            ? existingPin
            : forgottenPin != null && forgottenPin != identity.publicKey
            ? forgottenPin
            : null;
        if (conflict != null) {
          setState(() {
            _checking = false;
            _error = Errors.pairingAlreadyPinned(
              expectedId: quarkIdFromPublicKeyBase64(conflict) ?? '',
              presentedId: identity.quarkId,
            );
          });
          return;
        }
        Navigator.of(context).pop(
          HostEntry(
            name: name.isNotEmpty ? name : identity.displayName,
            hostAddress: link.address,
            identityPublicKey: identity.publicKey,
          ),
        );
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _checking = false;
          _error = isQuarkUnreachableError(e)
              ? Errors.couldNotConnect
              : Errors.message(e, 'pair with your Quark');
        });
      }
      return;
    }

    final typed = _normalizedAddress;
    if (name.isEmpty || typed.isEmpty) return;

    var address = typed;
    if (!_offersSaveAnyway) {
      setState(() {
        _checking = true;
        _error = null;
      });
      // A local name that does not answer is retried under its sibling names
      // (#2518), and the one that answered is saved.
      final reachable = await firstReachableAddress(
        typed,
        hostReachabilityProbe,
      );
      if (!mounted) return;
      if (reachable == null) {
        final message = await unreachableMessage([
          typed,
          ...localNameVariants(typed),
        ], otherwise: '');
        if (!mounted) return;
        setState(() {
          _checking = false;
          // A Quark that is too old will not start working by itself, so
          // Save anyway is not offered for it.
          if (message.isEmpty) {
            _unreachableAddress = typed;
          } else {
            _error = message;
          }
        });
        return;
      }
      address = reachable;
    }

    // A rename keeps the learned remote address, support ID and pinned
    // identity; a new address may be a different Quark, so it starts without
    // them and learns its own (#1880, #4543, #4873).
    final initial = address == widget.initial?.hostAddress
        ? widget.initial
        : null;
    Navigator.of(context).pop(
      HostEntry(
        name: name,
        hostAddress: address,
        remoteAddress: initial?.remoteAddress,
        ownTailnet: initial?.ownTailnet ?? false,
        household: initial?.household,
        nodeName: initial?.nodeName,
        identityPublicKey: initial?.identityPublicKey,
      ),
    );
  }

  /// Fills the form from a Quark found on the network. A nickname already
  /// typed is kept.
  void _pickDiscovered(HostEntry quark) {
    if (_name.text.trim().isEmpty) _name.text = quark.name;
    _address.text = quark.hostAddress;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return QuarkWidget.alertDialog(
      title: Text(widget.isEdit ? 'Edit Quark' : 'Add Quark'),
      // The found Quarks make the content taller than a short screen.
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!_addressLocked)
            NearbyQuarks(browse: widget.browse, onSelect: _pickDiscovered),
          const SizedBox(height: 8),
          QuarkWidget.textField(
            controller: _name,
            autofocus: true,
            textInputAction: _addressLocked
                ? TextInputAction.done
                : TextInputAction.next,
            onSubmitted: _addressLocked ? (_) => _submit() : null,
            hintText: 'Nickname (e.g. Home)',
          ),
          const SizedBox(height: 8),
          if (_addressLocked) ...[
            Text(
              widget.initial!.hostAddress,
              key: const ValueKey('host_dialog_locked_address'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              Errors.changeAddressFromMenuHint,
              key: const ValueKey('host_dialog_locked_hint'),
              style: TextStyle(
                fontSize: 12,
                color: QuarkTokens.of(context).mutedForeground,
              ),
            ),
          ] else ...[
            QuarkWidget.textField(
              controller: _address,
              textInputAction: TextInputAction.done,
              // Enter in the address field saves, same as the button.
              onSubmitted: (_) => _submit(),
              // Retyping the address retracts the failure it produced, so the
              // corrected one is checked rather than saved unchecked.
              onChanged: (_) {
                if (_unreachableAddress != null || _error != null) {
                  setState(() => _error = null);
                }
              },
              hintText: 'https://quark.local',
            ),
            EmulatorLoopbackHint(controller: _address),
            const SizedBox(height: 6),
            if (_error != null)
              Text(
                _error!,
                key: const ValueKey('host_dialog_error'),
                style: TextStyle(fontSize: 12, color: colors.error),
              )
            else if (_offersSaveAnyway)
              Text(
                key: const ValueKey('host_dialog_unreachable'),
                '${Errors.couldNotConnect} Save anyway to add it now and '
                'connect when it is on.',
                style: TextStyle(fontSize: 12, color: colors.error),
              )
            else
              const Text(
                'Usually https://quark.local or the IP address shown on your device.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _checking ? null : _submit,
          child: _checking
              ? const QuarkLoader(size: 16)
              : Text(_offersSaveAnyway ? 'Save anyway' : 'Save'),
        ),
      ],
    );
  }
}
