import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/router.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/terms/agree_button.dart';
import 'package:quark/widgets/terms/terms_host_intro.dart';
import 'package:quark/widgets/terms/terms_summary.dart';
import 'package:quark/widgets/terms/terms_section.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Terms and Conditions acceptance gate.
///
/// Shown before the user can access a Quark whose terms they have not accepted:
/// on first launch, after a reset, and right after adding a Quark, which makes
/// it the active one. In that state it opens with a [TermsHostIntro] naming
/// the Quark, so the terms read as a step of connecting to it (#2064). Tapping
/// "I Agree" persists the acceptance via [AppSettings] and navigates straight
/// to wherever the user belongs next — setup, login, or the file browser.
class TermsPage extends StatelessWidget {
  const TermsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final host = settings.activeHostEntry;
    // As the gate, this page is alone on the navigator, so Android's Back
    // used to close the app from it (#2067). There is nowhere behind it to
    // go — every route leads back here until the terms are accepted — so
    // Back stays. Opened from Settings to reread, it was pushed, and Back
    // returns there as usual.
    return PopScope(
      canPop: Navigator.of(context).canPop(),
      child: Scaffold(
        appBar: ChromeAppBar(title: const Text('Terms & Conditions')),
        body: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                // Extra room at the bottom so the last line of the terms ends
                // clear of the agree bar instead of stopping flush against it,
                // which reads as text cut off rather than text that has ended
                // (#2007).
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Only as the gate: opened from Settings to reread, the
                    // terms are already accepted and need no reason.
                    if (host != null && !settings.hasAcceptedTerms.value) ...[
                      TermsHostIntro(hostName: host.name),
                      const SizedBox(height: 20),
                    ],
                    const Text(
                      'Terms and Conditions',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Last updated: September 8, 2026',
                      style: TextStyle(color: Colors.grey),
                    ),
                    const SizedBox(height: 20),
                    // Before the document, not instead of it: a new owner
                    // meeting a wall of legal text has no way to find the three
                    // facts that actually shape how they use the thing (#2027).
                    const TermsSummary(),
                    SizedBox(height: QuarkTokens.of(context).spacingSm),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('terms_privacy_policy_link'),
                        onPressed: () =>
                            GoRouter.maybeOf(context)?.push(AppRoutes.privacy),
                        icon: const Icon(QuarkIcons.shield_outlined, size: 18),
                        label: const Text(
                          'Privacy Policy & Security Disclosures',
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    const TermsSection(
                      title: 'Definitions',
                      body:
                          'AutoButler (or AutoButler LLC, "we", "us", "our") '
                          'means the company that owns and sells Quark and '
                          'operates autobutler.org.\n\n'
                          'Quark means the personal cloud hardware product and '
                          'related software experience sold or distributed by '
                          'AutoButler.\n\n'
                          'Software means the Quark application and related '
                          'open-source components that run on your Quark device '
                          '(or other supported hardware you control). The '
                          'Software is not "the AutoButler application."\n\n'
                          'Website means autobutler.org and related '
                          'AutoButler-operated web properties (including '
                          'waitlist and marketing pages).',
                    ),
                    const TermsSection(
                      title: '1. Personal Use',
                      body:
                          'Quark is designed for personal use to manage and '
                          'back up your own photos and files. You may not use '
                          'the Software to store or distribute content that '
                          'violates applicable laws or the rights of others.',
                    ),
                    const TermsSection(
                      title: '2. Your Data',
                      body:
                          'You retain full ownership of all data you store with '
                          'Quark. By default your content stays on hardware you '
                          'control. Any optional backup or sync service we may '
                          'offer later would require your explicit opt-in.\n\n'
                          'Some features (for example remote access via a '
                          'mesh/VPN you enable, or optional imports from '
                          'third-party services you choose) may involve '
                          'third-party networks or services. Those paths happen '
                          'only when you set them up or take an explicit '
                          'action. You are solely responsible for the security '
                          'and backup of your data and for any third-party '
                          'services you connect.',
                    ),
                    const TermsSection(
                      title: '3. No Warranty',
                      body:
                          'Quark and the Software are provided "as is", without '
                          'warranty of any kind, express or implied. We make no '
                          'guarantees regarding uptime, data integrity, or '
                          'fitness for a particular purpose. Use at your own '
                          'risk.\n\n'
                          'Hardware purchase warranties, if any, will be stated '
                          'separately at the point of sale or in the applicable '
                          'product materials.',
                    ),
                    const TermsSection(
                      title: '4. Acceptable Use',
                      body:
                          'You agree not to use Quark for any unlawful purpose, '
                          'to attempt to gain unauthorised access to other '
                          'systems, or to interfere with the operation of the '
                          'Software for other users. Because Quark primarily '
                          'runs on hardware you control and we generally have '
                          'no access to your device content, these terms are '
                          'legally binding but often not technically '
                          'enforceable by us against on-device activity. You '
                          'are solely responsible for your own compliance with '
                          'applicable laws.',
                    ),
                    const TermsSection(
                      title: '5. Limitation of Liability',
                      body:
                          'To the maximum extent permitted by law, AutoButler '
                          'and the developers of Quark shall not be liable for '
                          'any indirect, incidental, special, or consequential '
                          'damages arising from your use of Quark, the Software, '
                          'or the Website, even if advised of the possibility '
                          'of such damages.',
                    ),
                    const TermsSection(
                      title: '6. Website / Waitlist',
                      body:
                          'If you join a waitlist, create an account on the '
                          'Website, or contact us, you agree to provide '
                          'accurate information and to receive operational '
                          'messages related to that request (for example '
                          'waitlist confirmation or support replies). Marketing '
                          'emails, if any, will follow applicable consent and '
                          'unsubscribe rules.',
                    ),
                    const TermsSection(
                      title: '7. Changes to These Terms',
                      body:
                          'We may update these Terms from time to time. For '
                          'material changes, we will post an updated version on '
                          'the Website (and in-app where applicable) with a '
                          'revised "Last updated" date. Continued use of Quark '
                          'or the Website after changes are posted constitutes '
                          'acceptance of the revised Terms, except where '
                          'applicable law requires a different process.',
                    ),
                    const TermsSection(
                      title: '8. Contact',
                      body:
                          'Questions about these Terms: '
                          'support@autobutler.org. Software license details for '
                          'open-source components: '
                          'https://github.com/autobutler-org/quark',
                    ),
                  ],
                ),
              ),
            ),
            // A surface of its own, with a line above it: the bar is fixed
            // while the terms scroll behind it, so it has to look like a
            // separate thing rather than the end of the page.
            DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                border: Border(
                  top: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
              ),
              child: const SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: SizedBox(width: double.infinity, child: AgreeButton()),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
