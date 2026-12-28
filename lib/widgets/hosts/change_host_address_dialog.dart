import 'package:material_ui/material_ui.dart';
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
import 'package:quark_widgets/quark_widgets.dart';

/// Outcome of [ChangeHostAddressDialog] once the new address (and any new
/// Quark ID) has been verified and explicitly confirmed (#4873).
@immutable
class ChangeHostAddressResult {
  /// Creates the confirmed result.
  const ChangeHostAddressResult({
    required this.hostAddress,
    this.identityPublicKey,
  });

  /// The verified new address to save for the Quark.
  final String hostAddress;

  /// The verified Ed25519 identity public key (standard base64) to pin, or
  /// null when the user explicitly confirmed moving to an older Quark with no
  /// Quark ID.
  final String? identityPublicKey;
}

/// Explicit re-pairing dialog for changing a saved Quark's address (#4873).
///
/// Accepts a new address or a pairing link, verifies `/api/v1/identity`
/// against the target, and requires an explicit second confirmation step
/// whenever the Quark ID changes or is absent.
///
/// Keys: `change_address_input`, `change_address_error`,
/// `change_address_cancel`, `change_address_next`, `change_address_back`,
/// `change_address_confirm`, `change_address_new_id`,
/// `change_address_previous_id`.
class ChangeHostAddressDialog extends StatefulWidget {
  /// Creates the dialog for [initial].
  const ChangeHostAddressDialog({
    required this.initial,
    this.previousQuarkId,
    this.verifyPairing,
    this.probeIdentity,
    this.probeReachable,
    super.key,
  });

  /// The saved Quark whose address is being changed.
  final HostEntry initial;

  /// The previous Quark ID to show beside any new Quark ID (defaults to
  /// [HostEntry.quarkId]).
  final String? previousQuarkId;

  /// Injectable pairing verifier for tests; defaults to [pairingLinkVerifier].
  final Future<ServerIdentity> Function(PairingLink link)? verifyPairing;

  /// Injectable identity probe for tests; defaults to [hostIdentityProbe].
  final Future<ServerIdentity?> Function(String hostAddress)? probeIdentity;

  /// Injectable reachability probe for tests; defaults to
  /// [hostReachabilityProbe].
  final Future<bool> Function(String hostAddress)? probeReachable;

  @override
  State<ChangeHostAddressDialog> createState() =>
      _ChangeHostAddressDialogState();
}

class _ChangeHostAddressDialogState extends State<ChangeHostAddressDialog> {
  final _address = TextEditingController();
  bool _checking = false;
  String? _error;

  /// Populated once step 1 verified an address whose Quark ID differs from
  /// the saved one (or is absent on an older Quark), waiting for explicit
  /// confirmation in step 2.
  ({String address, ServerIdentity? identity})? _pendingConfirmation;

  String? get _previousQuarkId =>
      widget.previousQuarkId ?? widget.initial.quarkId;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _checkAddress() async {
    final raw = _address.text.trim();
    if (_checking) return;
    if (raw.isEmpty) {
      setState(() => _error = Errors.enterQuarkAddress);
      return;
    }

    setState(() {
      _checking = true;
      _error = null;
    });

    try {
      final String targetAddress;
      final ServerIdentity? verified;

      if (PairingLink.looksLikePairingLink(raw)) {
        final link = PairingLink.tryParse(raw);
        if (link == null) {
          setState(() {
            _checking = false;
            _error = Errors.pairingLinkInvalid;
          });
          return;
        }
        final verify = widget.verifyPairing ?? pairingLinkVerifier;
        verified = await verify(link);
        targetAddress = link.address;
      } else {
        final normalized = normalizeHostAddress(raw);
        final reachability = widget.probeReachable ?? hostReachabilityProbe;
        final reachable = await firstReachableAddress(normalized, reachability);
        if (!mounted) return;
        if (reachable == null) {
          final message = await unreachableMessage([
            normalized,
            ...localNameVariants(normalized),
          ], otherwise: Errors.couldNotConnect);
          if (!mounted) return;
          setState(() {
            _checking = false;
            _error = message;
          });
          return;
        }
        targetAddress = reachable;
        final probe = widget.probeIdentity ?? hostIdentityProbe;
        verified = await probe(targetAddress);
      }

      if (!mounted) return;

      // Same Quark ID as before: no identity change to confirm.
      if (verified != null &&
          widget.initial.identityPublicKey != null &&
          verified.publicKey == widget.initial.identityPublicKey) {
        Navigator.of(context).pop(
          ChangeHostAddressResult(
            hostAddress: targetAddress,
            identityPublicKey: verified.publicKey,
          ),
        );
        return;
      }

      setState(() {
        _checking = false;
        _pendingConfirmation = (address: targetAddress, identity: verified);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = isQuarkUnreachableError(e)
            ? Errors.couldNotConnect
            : Errors.message(e, 'verify the new Quark address');
      });
    }
  }

  void _confirm() {
    final pending = _pendingConfirmation;
    if (pending == null) return;
    Navigator.of(context).pop(
      ChangeHostAddressResult(
        hostAddress: pending.address,
        identityPublicKey: pending.identity?.publicKey,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colors = Theme.of(context).colorScheme;
    final pending = _pendingConfirmation;

    if (pending != null) {
      final newId = pending.identity?.quarkId;
      final previousId = _previousQuarkId;
      return QuarkWidget.alertDialog(
        title: const Text('Confirm address change'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              newId != null
                  ? Errors.reviewQuarkIdPrompt
                  : Errors.changeAddressUnpinnedPrompt,
            ),
            SizedBox(height: tokens.spacingSm),
            const Text('New address'),
            SelectableText(pending.address),
            if (newId != null) ...[
              SizedBox(height: tokens.spacingSm),
              const Text('New Quark ID'),
              SelectableText(
                newId,
                key: const ValueKey('change_address_new_id'),
              ),
            ],
            if (previousId != null) ...[
              SizedBox(height: tokens.spacingSm),
              const Text('Previous Quark ID'),
              SelectableText(
                previousId,
                key: const ValueKey('change_address_previous_id'),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('change_address_back'),
            onPressed: () => setState(() => _pendingConfirmation = null),
            child: const Text('Back'),
          ),
          TextButton(
            key: const ValueKey('change_address_cancel'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('change_address_confirm'),
            onPressed: _confirm,
            child: Text(newId != null ? 'Trust' : 'Save'),
          ),
        ],
      );
    }

    return QuarkWidget.alertDialog(
      title: const Text('Change Quark address'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(Errors.changeAddressPrompt),
          SizedBox(height: tokens.spacingSm),
          Text(
            'Current address: ${widget.initial.hostAddress}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingSm),
          QuarkWidget.textField(
            key: const ValueKey('change_address_input'),
            controller: _address,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _checkAddress(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            hintText: 'https://quark.local',
          ),
          EmulatorLoopbackHint(controller: _address),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(
              _error!,
              key: const ValueKey('change_address_error'),
              style: TextStyle(fontSize: 12, color: colors.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('change_address_cancel'),
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey('change_address_next'),
          onPressed: _checking ? null : _checkAddress,
          child: _checking ? const QuarkLoader(size: 16) : const Text('Next'),
        ),
      ],
    );
  }
}
