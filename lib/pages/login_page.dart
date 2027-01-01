import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/login/confirm_legacy_downgrade_dialog.dart';
import 'package:quark/widgets/login/sign_in_form.dart';
import 'package:quark/widgets/login/try_demo_button.dart';
import 'package:quark/widgets/quark_connect_form.dart';
import 'package:quark/widgets/setup/recovery_phrase_step.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The app's landing page (#1639).
///
/// It doubles as the escape hatch from a Quark you can't reach: every other
/// route is behind the auth gate, so if the configured host is wrong or
/// unreachable this is the only page the user can get to. It therefore owns
/// host management too — connect the first Quark, switch between saved ones,
/// add, edit and remove.
class LoginPage extends StatefulWidget {
  final VoidCallback onLoginSuccess;

  /// Asks the active Quark for its status, which says whether it takes
  /// account requests. Injectable so a test can answer without a Quark.
  final Future<AuthStatus> Function() checkStatus;

  const LoginPage({
    super.key,
    required this.onLoginSuccess,
    this.checkStatus = AuthService.checkStatus,
    this.initialUsername,
    this.notice,
    this.offersDemo = !kIsWeb,
  });

  /// Whether to offer the demo (#5668). Not on the web, where the page comes
  /// from somebody's Quark and there is nothing to try it instead of.
  final bool offersDemo;

  /// Fills the username field, so a user who has just proved who they are does
  /// not type it a third time (#2029).
  final String? initialUsername;

  /// Good news from the page that sent the user here — see
  /// [SignInForm.notice].
  final String? notice;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  late final _usernameController = TextEditingController(
    text: widget.initialUsername ?? '',
  );
  final _passwordController = TextEditingController();
  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();

  /// Sign in and the links under it, kept in view while typing (#2068).
  final _actionsKey = GlobalKey();

  bool _loading = false;
  String? _error;

  /// Set when the status check or the last sign-in attempt never reached the
  /// Quark, so the page says so plainly instead of rendering a socket error
  /// (#1637), and holds whichever of the two failed so the banner's retry
  /// repeats it. This is the only page that can be reached with an unreachable
  /// Quark configured, so it is where the explanation matters most.
  VoidCallback? _retry;

  /// Bumped by every setup check, so an answer from a Quark the user has since
  /// switched away from cannot raise or clear the banner.
  int _setupGeneration = 0;

  /// Whether the inline host list is expanded.
  ///
  /// Inline rather than in a dialog or sheet on purpose: switching hosts can
  /// send the router to the terms page, and a route sitting above this one
  /// would be torn down mid-transition (#1623).
  bool _managingHosts = false;

  /// Whether the active Quark takes account requests, which is what shows the
  /// request link (#1908). False until the Quark says otherwise.
  bool _accessRequestsEnabled = false;

  /// Bumped by every status check, so an answer from a Quark the user has
  /// since switched away from cannot set the link.
  int _statusGeneration = 0;

  /// A sign-in that came back with the account's recovery phrase. Its session
  /// is not stored until the phrase is acknowledged (#1873). While set, the
  /// phrase step replaces the sign-in form.
  LoginResult? _pendingLogin;

  /// Whether the held phrase has been acknowledged.
  bool _phraseAcknowledged = false;

  /// Whether the Quark accepted the password and asked for a 6-digit TOTP
  /// authenticator code to complete sign-in (#1341). Entered credentials stay
  /// in memory in [_usernameController] and [_passwordController] only.
  bool _totpRequired = false;

  /// Remembers whether the user confirmed a legacy downgrade before the TOTP
  /// challenge so resubmitting with a code does not prompt twice.
  bool _allowLegacyDowngradeForTotp = false;

  /// Whether this Quark already has an owner, or null while nobody has
  /// answered — see [SignInForm.setupComplete] (#2030).
  bool? _setupComplete;

  @override
  void initState() {
    super.initState();
    AppSettings.instance.activeHostNotifier.addListener(_onActiveHostChanged);
    WidgetsBinding.instance.addObserver(this);
    _usernameFocus.addListener(_revealActions);
    _passwordFocus.addListener(_revealActions);
    _checkAccessRequests();
    _checkSetupState();
  }

  /// Asks the Quark whether it has been claimed, so the setup link is offered
  /// only where it leads somewhere. A failed or unanswered probe leaves
  /// [_setupComplete] null, which keeps the link — the #1827 rule. An
  /// unreachable Quark raises the disconnected banner; an answer clears it.
  Future<void> _checkSetupState() async {
    if (AppSettings.instance.activeHost == null) return;
    final generation = ++_setupGeneration;
    try {
      final status = await authStatusProbe();
      if (!mounted || generation != _setupGeneration) return;
      setState(() {
        _setupComplete = status.setupComplete;
        _retry = null;
      });
    } catch (e) {
      if (!mounted || generation != _setupGeneration) return;
      setState(() {
        _setupComplete = null;
        if (isQuarkUnreachableError(e)) _retry = _checkSetupState;
      });
    }
  }

  /// A different Quark answers differently, so everything the last one told
  /// us is dropped before the new one is asked.
  ///
  /// That includes the failure banners: "You're offline" belonged to a Quark
  /// the user has just switched away from, and leaving it up over a healthy
  /// one made the new host look broken until they pressed Try again (#2062).
  void _onActiveHostChanged() {
    if (!mounted) return;
    setState(() {
      _setupComplete = null;
      _retry = null;
      _error = null;
      _totpRequired = false;
      _allowLegacyDowngradeForTotp = false;
    });
    _checkAccessRequests();
    _checkSetupState();
  }

  /// The keyboard opening, closing or resizing.
  @override
  void didChangeMetrics() => _revealActions();

  /// Scrolls Sign in and the links under it into view while a field has
  /// focus (#2068).
  ///
  /// The field only reveals itself, so with the keyboard up everything below
  /// the password — the button the user is about to press included — sat
  /// under it. Runs after the next frame, once the scroll view has been laid
  /// out in the space the keyboard left.
  void _revealActions() {
    if (!_usernameFocus.hasFocus && !_passwordFocus.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final actions = _actionsKey.currentContext;
      if (!mounted || actions == null) return;
      Scrollable.ensureVisible(
        actions,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
    // A tap on a field that already has focus changes nothing on screen, so
    // without this no frame comes along to run the callback.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    AppSettings.instance.activeHostNotifier.removeListener(
      _onActiveHostChanged,
    );
    WidgetsBinding.instance.removeObserver(this);
    _usernameController.dispose();
    _passwordController.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() => _submitWith(allowLegacyDowngrade: false);

  Future<void> _submitWith({
    required bool allowLegacyDowngrade,
    String? totpCode,
  }) async {
    if (!_totpRequired && !_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
      _retry = null;
    });
    try {
      final result = await AuthService.login(
        username: _usernameController.text.trim(),
        password: _passwordController.text,
        totpCode: totpCode,
        allowLegacyDowngrade: allowLegacyDowngrade,
      );
      if (!mounted) return;
      // The first sign-in of an admin-created account carries its recovery
      // phrase, and no stored session yet (#1873).
      if (result.recoveryPhrase != null) {
        setState(() {
          _pendingLogin = result;
          _totpRequired = false;
          _loading = false;
        });
        return;
      }
      widget.onLoginSuccess();
    } on TotpRequiredException {
      if (!mounted) return;
      setState(() {
        _totpRequired = true;
        _allowLegacyDowngradeForTotp = allowLegacyDowngrade;
        _error = null;
        _loading = false;
      });
    } on UnexpectedLegacyClaimException catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      final confirmed = await confirmLegacyDowngradeDialog(context, e);
      if (confirmed && mounted) {
        await _submitWith(allowLegacyDowngrade: true, totpCode: totpCode);
      }
    } catch (e) {
      debugPrint('[login_page.dart] Error: $e');
      if (!mounted) return;
      setState(() {
        // An unreachable Quark is not a failed sign-in, and saying so in the
        // credentials banner reads as "wrong password". It gets its own state.
        final unreachable = isQuarkUnreachableError(e);
        if (_totpRequired) {
          _retry = null;
          _error = _signInError(e);
        } else {
          _retry = unreachable ? _submit : null;
          _error = unreachable ? null : _signInError(e);
        }
        _loading = false;
      });
    }
  }

  /// Copy for a sign-in the Quark answered and refused.
  ///
  /// A 401 on a Quark with no owner is not a mistyped password (#2105).
  /// Otherwise that same 401 names which host refused it. Anything else stays
  /// the generic sign-in sentence.
  String _signInError(Object error) {
    if (error is MessageException &&
        error.message == Errors.invalidCredentials) {
      if (_setupComplete == false) return Errors.quarkNotSetUp;
      return Errors.invalidCredentialsOn(_activeHostLabel());
    }
    return Errors.message(error, 'sign in');
  }

  /// `Name (address)` for the Quark being signed in to, or the address when
  /// that entry has no name. The active host string, or "this Quark", when
  /// no saved entry is selected.
  String _activeHostLabel() {
    final settings = AppSettings.instance;
    final hosts = settings.hosts;
    final index = settings.activeIndex;
    if (index >= 0 && index < hosts.length) {
      final entry = hosts[index];
      if (entry.name.isEmpty) return entry.hostAddress;
      return '${entry.name} (${entry.hostAddress})';
    }
    return settings.activeHost ?? 'this Quark';
  }

  /// Stores the held session once its phrase has been acknowledged, which
  /// signs the app in (#1873).
  Future<void> _acceptPendingLogin() async {
    final result = _pendingLogin;
    if (result == null || !_phraseAcknowledged) return;
    await AuthService.acceptSession(result);
    if (!mounted) return;
    widget.onLoginSuccess();
  }

  /// Asks the active Quark whether it takes account requests. A Quark that
  /// cannot say gets no link: a request to it would only fail.
  Future<void> _checkAccessRequests() async {
    final generation = ++_statusGeneration;
    var enabled = false;
    if (AppSettings.instance.activeHost != null) {
      try {
        enabled = (await widget.checkStatus()).accessRequestsEnabled;
      } catch (e) {
        debugPrint('[login_page.dart] status check failed: $e');
      }
    }
    if (!mounted || generation != _statusGeneration) return;
    if (enabled == _accessRequestsEnabled) return;
    setState(() => _accessRequestsEnabled = enabled);
  }

  /// Navigates rather than pushes, like [_goToSetup]: a pushed route would
  /// leave the address bar reading /login.
  void _goToRequestAccount() => context.go(AppRoutes.requestAccount);

  /// Opens the app on its bundled samples (#5668). The saved Quarks and their
  /// sessions stay as they are.
  Future<void> _tryDemo() async {
    await AppSettings.instance.setDemoMode(true);
    if (mounted) widget.onLoginSuccess();
  }

  /// Opens the family-member invitation onboarding screen (#4450).
  void _goToInvite() => context.go(AppRoutes.invite);

  /// Navigates rather than pushes, like [_goToSetup]: a pushed route leaves
  /// the address bar reading /login and gives browser Back no entry to leave
  /// (#2063).
  void _goToRecover() {
    final username = _usernameController.text.trim();
    context.go(
      Uri(
        path: AppRoutes.recover,
        queryParameters: username.isEmpty ? null : {'username': username},
      ).toString(),
    );
  }

  /// Navigates rather than pushes: go_router's
  /// `optionURLReflectsImperativeAPIs` is false, so a pushed route renders the
  /// setup wizard while the address bar still reads /login (#1827). /setup is
  /// a top-level page, not a drill-down, so `go` is the right call anyway.
  void _goToSetup() {
    context.go(AppRoutes.setup);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              // Rebuilds when a host is connected, switched or edited, so the
              // page flips between "connect a Quark" and "sign in" on its own.
              child: ValueListenableBuilder<String?>(
                valueListenable: AppSettings.instance.activeHostNotifier,
                builder: (context, activeHost, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    activeHost == null
                        // Nothing configured yet, so the only useful thing on this
                        // page is pointing the app at a Quark.
                        ? QuarkConnectForm(
                            onConnected: () {
                              if (mounted) setState(() {});
                            },
                          )
                        // A held first sign-in shows its recovery phrase until
                        // it is acknowledged; nothing is stored before then, so
                        // the router keeps this page up (#1873).
                        : _pendingLogin != null
                        ? RecoveryPhraseStep(
                            phrase: _pendingLogin!.recoveryPhrase!,
                            username: _pendingLogin!.username.isNotEmpty
                                ? _pendingLogin!.username
                                : _usernameController.text.trim(),
                            acknowledged: _phraseAcknowledged,
                            onAcknowledgedChanged: (value) => setState(
                              () => _phraseAcknowledged = value ?? false,
                            ),
                            onContinue: _acceptPendingLogin,
                          )
                        : _totpRequired
                        ? QuarkTotpChallengeCard(
                            username: _usernameController.text.trim(),
                            isLoading: _loading,
                            error: _error,
                            onSubmit: (code) => _submitWith(
                              allowLegacyDowngrade:
                                  _allowLegacyDowngradeForTotp,
                              totpCode: code,
                            ),
                            onBack: () => setState(() {
                              _totpRequired = false;
                              _error = null;
                            }),
                            onRecover: _goToRecover,
                          )
                        : SignInForm(
                            formKey: _formKey,
                            usernameController: _usernameController,
                            passwordController: _passwordController,
                            usernameFocus: _usernameFocus,
                            passwordFocus: _passwordFocus,
                            loading: _loading,
                            disconnected: _retry != null,
                            onRetry: _retry,
                            error: _error,
                            notice: widget.notice,
                            managingHosts: _managingHosts,
                            onToggleManagingHosts: () => setState(
                              () => _managingHosts = !_managingHosts,
                            ),
                            onHostsChanged: () {
                              if (mounted) setState(() {});
                            },
                            onSubmit: _submit,
                            onForgotPassword: _goToRecover,
                            onSetUpQuark: _goToSetup,
                            onRequestAccess: _accessRequestsEnabled
                                ? _goToRequestAccount
                                : null,
                            onHaveInvitation: _setupComplete == false
                                ? null
                                : _goToInvite,
                            setupComplete: _setupComplete,
                            actionsKey: _actionsKey,
                            onFieldTap: _revealActions,
                          ),
                    if (widget.offersDemo &&
                        _pendingLogin == null &&
                        !_totpRequired)
                      TryDemoButton(onPressed: _loading ? null : _tryDemo),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
