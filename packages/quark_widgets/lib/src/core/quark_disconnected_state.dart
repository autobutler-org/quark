/// The app's "can't reach your Quark" states (#1637), in the two shapes the
/// app needs: [QuarkDisconnectedView] takes over a page whose content failed
/// to load, and [QuarkDisconnectedBanner] sits above a page that stays usable.
///
/// Both are for the case where a Quark *is* configured and simply cannot be
/// reached — off the local network, remote access down, device asleep. The
/// zero-config case belongs to the app's connect form; that is not this.
///
/// The copy says only what the app actually knows. It does not guess between
/// DNS, TLS and timeout, and it never shows the underlying exception: a
/// misattributed cause reads as authoritative and sends people off to fix the
/// wrong thing (#1627). That is why these strings are fixed rather than
/// composed — they are the one case where the sentence does not depend on the
/// thrown object, so it does not have to come from the app.
///
/// The two shapes live in one file because they are one message in two sizes.
/// The headline, the steps and the bullet rendering are shared, and letting
/// them drift apart is the inconsistency this replaces.
library;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'empty_state_widget.dart';
import 'quark_loader.dart';
import 'quark_disconnected_state/troubleshooting_list.dart';

/// Headline for both shapes. A plain statement of fact, no error vocabulary.
const String quarkDisconnectedHeadline = "You're not connected";

/// One-line explanation shown under the headline.
const String quarkDisconnectedBody =
    "The app can't reach your Quark right now.";

/// Headline and body on one line, for somewhere neither shape fits — a form's
/// error line, a single row in a settings list. Still says the same thing, so
/// a user who sees both does not have to reconcile two wordings.
const String quarkDisconnectedInline =
    "You're not connected — the app can't reach your Quark right now.";

/// Terse form, for a row in a list where a [QuarkDisconnectedBanner] on the
/// same page already carries the explanation and the steps.
const String quarkDisconnectedShort = 'Not connected';

/// Headline while the app still has a way to the Quark and is checking it
/// again, in place of [quarkDisconnectedHeadline] (#3881).
const String quarkReconnectingHeadline = 'Reconnecting…';

/// The sentence under [quarkReconnectingHeadline].
const String quarkReconnectingBody = 'This should only take a moment.';

/// What a browser can check when the Quark is unreachable.
///
/// A browser cannot use remote access, and it cannot tell why the Quark is
/// out of reach, so each step has to hold for every cause. A phone passes
/// [QuarkUnreachableReason] instead of this list. Nothing here asks the
/// person to retry: the app retries by itself, and the retry button is the
/// only control that tries again.
const List<String> quarkTroubleshootingSteps = [
  "Make sure you're on your home Wi‑Fi.",
  'Make sure your Quark is switched on.',
  'Check the Quark address in Settings.',
];

/// [quarkTroubleshootingSteps] for pages that already show host management —
/// Settings and login — where "go to Settings" is advice to stay put.
///
/// Says nothing about *where* on the page the address is. Direction does not
/// survive contact with a real layout: login puts the host card above this
/// state, Settings puts host management below it, and either can move. Naming
/// a destination the user navigates to ("in Settings") is stable; pointing at
/// a screen position is not.
const List<String> quarkTroubleshootingStepsInPlace = [
  "Make sure you're on your home Wi‑Fi.",
  'Make sure your Quark is switched on.',
  'Check the Quark address.',
];

/// Why a phone cannot reach its Quark, when the phone already knows (#3776).
///
/// Shown in place of [quarkTroubleshootingSteps]. A browser cannot tell these
/// apart and does not use remote access, so it keeps the checklist.
enum QuarkUnreachableReason {
  /// This phone has not finished setting up remote access.
  notSetUp(
    'Finish setting up at home.',
    "This phone isn't set up for remote access yet. Next time you're on "
        'your home Wi‑Fi, open Quark. It sets itself up in a few seconds, '
        'and then works away from home.',
  ),

  /// Remote access is paused on this phone.
  paused('Remote access is paused.', 'You paused it on this phone.'),

  /// Remote access is turned off for this Quark, so no phone can use it
  /// (#3613).
  quarkRemoteAccessOff(
    'Remote access is off for your Quark.',
    'An admin can turn it on in Settings. Until then, Quark works only '
        'on your home Wi‑Fi.',
  ),

  /// The Quark's own remote access was not connected the last time the
  /// phone asked (#3613).
  quarkNotConnected(
    "Your Quark's remote access isn't connected.",
    "It wasn't connected the last time this phone checked. Your Quark keeps "
        "trying by itself, so try again in a little while.",
  ),

  /// The phone can use remote access, but the Quark is not answering.
  notAnswering(
    "Your Quark isn't answering.",
    'It may be switched off, or your home internet may be down. '
        "We'll reconnect by ourselves.",
  ),

  /// The Quark answers, but it is too old for this app (#5792).
  needsUpdate(
    'Your Quark needs an update.',
    "It's too old for this app. At home, an admin can open your Quark in a "
        'web browser and update it in Settings.',
  ),

  /// This phone has no internet connection.
  noInternet(
    'No internet on this phone.',
    "Quark will reconnect as soon as you're back online.",
  ),

  /// This network wants a sign-in before it lets traffic through.
  needsSignIn(
    'This Wi‑Fi needs a sign-in first.',
    "Sign in or accept the network's terms in your browser, or switch to "
        'mobile data. Quark reconnects by itself.',
  );

  /// Creates a reason with the headline and the sentence under it.
  const QuarkUnreachableReason(this.headline, this.body);

  /// The line that replaces [quarkDisconnectedHeadline].
  final String headline;

  /// The sentence that replaces [quarkDisconnectedBody] and the checklist.
  final String body;
}

/// The words both shapes show: reconnecting, a phone's reason, or the
/// browser checklist.
({String headline, String body, List<String>? steps}) _disconnectedCopy({
  required bool reconnecting,
  required QuarkUnreachableReason? unreachableReason,
  required List<String> steps,
}) {
  if (reconnecting) {
    return (
      headline: quarkReconnectingHeadline,
      body: quarkReconnectingBody,
      steps: null,
    );
  }
  if (unreachableReason != null) {
    return (
      headline: unreachableReason.headline,
      body: unreachableReason.body,
      steps: null,
    );
  }
  return (
    headline: quarkDisconnectedHeadline,
    body: quarkDisconnectedBody,
    steps: steps,
  );
}

/// Every [QuarkDisconnectedView] and [QuarkDisconnectedBanner] on screen, so
/// the app can ask them all to try again once the Quark answers.
final Set<_ShownState> _shown = {};

/// Tracks a disconnected screen while it is on screen.
mixin _ShownState<T extends StatefulWidget> on State<T> {
  /// The load that failed, re-run by [QuarkDisconnectedView.retryShown].
  VoidCallback? get retry;

  @override
  void initState() {
    super.initState();
    _shown.add(this);
    // After the frame, so the app may rebuild in response.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) QuarkDisconnectedView.onShown?.call();
    });
  }

  @override
  void dispose() {
    _shown.remove(this);
    super.dispose();
  }
}

/// Full-page disconnected state, for a page with nothing left to show.
///
/// A browser shows [quarkTroubleshootingSteps]. A phone that already knows
/// why passes [unreachableReason], or the app sets [reason], and that
/// reason replaces the checklist, including on a view already on screen.
///
/// While the app still has a way to the Quark ([reconnecting]), a failed
/// load is a hiccup rather than being offline: the view says
/// [quarkReconnectingHeadline] instead, and the app calls [retryShown] once
/// the Quark answers (#3881).
///
/// Key prefixes: `disconnected_retry`, `disconnected_manage_hosts`, and
/// `disconnected_turn_on_remote_access` on the buttons, each rendered only
/// when its callback is supplied.
///
/// ```dart
/// QuarkDisconnectedView(
///   hostAddress: settings.activeHost,
///   onRetry: controller.refresh,
///   onManageHosts: () => context.go(AppRoutes.settings),
/// );
/// ```
class QuarkDisconnectedView extends StatefulWidget {
  /// Creates the full-page disconnected state.
  const QuarkDisconnectedView({
    super.key,
    this.hostAddress,
    this.onRetry,
    this.onManageHosts,
    this.manageHostsLabel = 'Check the address',
    this.steps = quarkTroubleshootingSteps,
    this.onTurnOnRemoteAccess,
    this.unreachableReason,
  });

  /// The address the app tried and could not reach, shown under the body so a
  /// user with several Quarks can see which one this is about. Omit it, or
  /// pass an empty string, when the app has no address to name. [route]
  /// replaces it when the app sets one.
  final String? hostAddress;

  /// Re-runs whatever load failed. Usually the page's own refresh. The retry
  /// button is hidden when this is null.
  final VoidCallback? onRetry;

  /// Takes the user to where the Quark address can be corrected. Omit on pages
  /// that already show host management, so the button never leads nowhere.
  final VoidCallback? onManageHosts;

  /// The label on the [onManageHosts] button.
  final String manageHostsLabel;

  /// The troubleshooting checklist, in the order it is worth checking.
  ///
  /// Ignored when [unreachableReason] or [reason] is set. A phone shows
  /// that reason instead of a checklist.
  final List<String> steps;

  /// Ends a pause of remote access on this phone. Null hides the button
  /// unless [turnOnRemoteAccess] is set.
  ///
  /// Key: `disconnected_turn_on_remote_access`.
  final VoidCallback? onTurnOnRemoteAccess;

  /// Why this phone cannot reach the Quark, when the phone already knows.
  ///
  /// Replaces the checklist with that reason's own words. Null keeps
  /// [steps]. Wins over [reason] when both are set.
  final QuarkUnreachableReason? unreachableReason;

  /// Set while remote access is paused on this phone, so a page that already
  /// builds this view can offer the button without a new argument.
  static VoidCallback? turnOnRemoteAccess;

  /// Called once each time a view or banner comes on screen, so the app can
  /// check whether the Quark is really out of reach.
  static VoidCallback? onShown;

  // Assigned while an ancestor builds. Listening rebuilds the screens that
  // are already up; the page around them stays mounted.
  static final ValueNotifier<QuarkUnreachableReason?> _reason =
      ValueNotifier<QuarkUnreachableReason?>(null);
  static final ValueNotifier<bool> _reconnecting = ValueNotifier<bool>(false);
  static final ValueNotifier<String?> _route = ValueNotifier<String?>(null);
  static final Listenable _changes = Listenable.merge([
    _reason,
    _reconnecting,
    _route,
  ]);

  /// [unreachableReason] for pages that already build this view.
  ///
  /// The app sets it on a phone, from the reason the phone already knows,
  /// and leaves it null on a browser. Null keeps [steps]. Assigning a new
  /// value rebuilds every mounted [QuarkDisconnectedView] and
  /// [QuarkDisconnectedBanner].
  static QuarkUnreachableReason? get reason => _reason.value;

  /// Replaces the checklist on every disconnected screen already showing.
  ///
  /// The same value again does nothing, so an ancestor can assign this on
  /// every rebuild.
  static set reason(QuarkUnreachableReason? value) {
    _reason.value = value;
  }

  /// Whether the app still has a way to the Quark, or is checking for one.
  ///
  /// While true, every view and banner says [quarkReconnectingHeadline]
  /// instead of being offline, and shows no checklist or reason.
  static bool get reconnecting => _reconnecting.value;

  /// Sets [reconnecting] on every screen already showing.
  static set reconnecting(bool value) {
    _reconnecting.value = value;
  }

  /// How the app reaches the Quark, in words, shown in place of
  /// [hostAddress] — "Using remote access" rather than a home address the
  /// phone is not using. An empty string hides the line; null keeps
  /// [hostAddress].
  static String? get route => _route.value;

  /// Sets [route] on every view already showing.
  static set route(String? value) {
    _route.value = value;
  }

  /// Whether any view or banner is on screen.
  static bool get showing => _shown.isNotEmpty;

  /// Re-runs the failed load behind every view and banner on screen, for
  /// when the Quark answers again.
  static void retryShown() {
    for (final state in _shown.toList()) {
      state.retry?.call();
    }
  }

  @override
  State<QuarkDisconnectedView> createState() => _QuarkDisconnectedViewState();
}

class _QuarkDisconnectedViewState extends State<QuarkDisconnectedView>
    with _ShownState {
  @override
  VoidCallback? get retry => widget.onRetry;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: QuarkDisconnectedView._changes,
      builder: (context, _) {
        final colorScheme = Theme.of(context).colorScheme;
        final tokens = QuarkTokens.of(context);
        final reconnecting = QuarkDisconnectedView.reconnecting;
        final address = QuarkDisconnectedView.route ?? widget.hostAddress;
        final turnOn =
            widget.onTurnOnRemoteAccess ??
            QuarkDisconnectedView.turnOnRemoteAccess;
        final copy = _disconnectedCopy(
          reconnecting: reconnecting,
          unreachableReason:
              widget.unreachableReason ?? QuarkDisconnectedView.reason,
          steps: widget.steps,
        );

        // The icon and the two lines are the shared empty state. The address,
        // the checklist and the buttons ride in its action slot.
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: EmptyStateWidget(
              icon: reconnecting
                  ? QuarkIcons.cloud_sync_outlined
                  : QuarkIcons.cloud_off_outlined,
              headline: copy.headline,
              subtext: copy.body,
              action: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (address != null && address.isNotEmpty) ...[
                    Text(
                      address,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: colorScheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                    SizedBox(height: tokens.spacingLg),
                  ],
                  if (reconnecting) ...[
                    const QuarkLoader(size: 20),
                    SizedBox(height: tokens.spacingLg),
                  ],
                  if (copy.steps case final checklist?) ...[
                    TroubleshootingList(steps: checklist),
                    SizedBox(height: tokens.spacingLg),
                  ],
                  Wrap(
                    spacing: tokens.spacingSm + tokens.spacingXs,
                    runSpacing: tokens.spacingSm + tokens.spacingXs,
                    alignment: WrapAlignment.center,
                    children: [
                      if (turnOn != null)
                        FilledButton(
                          key: const ValueKey(
                            'disconnected_turn_on_remote_access',
                          ),
                          onPressed: turnOn,
                          child: const Text('Turn on remote access'),
                        ),
                      if (widget.onRetry case final onRetry?)
                        FilledButton.icon(
                          key: const ValueKey('disconnected_retry'),
                          onPressed: onRetry,
                          icon: const Icon(QuarkIcons.refresh),
                          label: const Text('Try again'),
                        ),
                      if (widget.onManageHosts case final onManageHosts?)
                        OutlinedButton(
                          key: const ValueKey('disconnected_manage_hosts'),
                          onPressed: onManageHosts,
                          child: Text(widget.manageHostsLabel),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Compact disconnected state, for a page that stays usable while
/// disconnected — Settings and login, where the fix lives on the page itself.
///
/// Uses [quarkTroubleshootingStepsInPlace] unless [unreachableReason] or
/// [QuarkDisconnectedView.reason] names why this phone cannot reach the
/// Quark. That reason replaces the checklist, including on a banner already
/// on screen. While [QuarkDisconnectedView.reconnecting] it says
/// [quarkReconnectingHeadline] instead.
///
/// Key prefixes: `disconnected_banner_retry` on the retry button, rendered
/// only when [onRetry] is supplied.
///
/// ```dart
/// QuarkDisconnectedBanner(onRetry: controller.refresh);
/// ```
class QuarkDisconnectedBanner extends StatefulWidget {
  /// Creates the compact disconnected banner.
  const QuarkDisconnectedBanner({
    super.key,
    this.onRetry,
    this.steps = quarkTroubleshootingStepsInPlace,
    this.unreachableReason,
  });

  /// Re-runs whatever load failed. The retry button is hidden when null.
  final VoidCallback? onRetry;

  /// The troubleshooting checklist. Defaults to the in-place wording, which
  /// does not send the user to a page they are already on.
  ///
  /// Ignored when [unreachableReason] or [QuarkDisconnectedView.reason] is
  /// set.
  final List<String> steps;

  /// Why this phone cannot reach the Quark, when the phone already knows.
  ///
  /// Replaces the checklist. Null reads [QuarkDisconnectedView.reason], and
  /// null there keeps [steps]. A banner already on screen rebuilds when
  /// that reason changes.
  final QuarkUnreachableReason? unreachableReason;

  @override
  State<QuarkDisconnectedBanner> createState() =>
      _QuarkDisconnectedBannerState();
}

class _QuarkDisconnectedBannerState extends State<QuarkDisconnectedBanner>
    with _ShownState {
  @override
  VoidCallback? get retry => widget.onRetry;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: QuarkDisconnectedView._changes,
      builder: (context, _) {
        final colorScheme = Theme.of(context).colorScheme;
        final tokens = QuarkTokens.of(context);
        final reconnecting = QuarkDisconnectedView.reconnecting;
        final copy = _disconnectedCopy(
          reconnecting: reconnecting,
          unreachableReason:
              widget.unreachableReason ?? QuarkDisconnectedView.reason,
          steps: widget.steps,
        );

        return Semantics(
          liveRegion: true,
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (reconnecting)
                      const QuarkLoader(size: 20)
                    else
                      Icon(
                        QuarkIcons.cloud_off_outlined,
                        size: 20,
                        color: colorScheme.onSurface.withValues(alpha: 0.7),
                      ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        copy.headline,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spacingSm),
                Text(
                  copy.body,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
                if (copy.steps case final checklist?) ...[
                  SizedBox(height: tokens.spacingSm + tokens.spacingXs),
                  TroubleshootingList(steps: checklist),
                ],
                if (widget.onRetry case final onRetry?) ...[
                  SizedBox(height: tokens.spacingXs),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('disconnected_banner_retry'),
                      onPressed: onRetry,
                      icon: const Icon(QuarkIcons.refresh, size: 18),
                      label: const Text('Try again'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
