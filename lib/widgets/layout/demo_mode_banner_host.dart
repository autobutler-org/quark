import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Puts a strip above every page while the app is in demo mode (#5668), saying
/// the content is sample data, with the button that ends the demo.
///
/// It sits above the router, so it stays put from page to page. The page under
/// it is told the top safe area is taken, since the strip keeps clear of it.
///
/// Keys: `demo_mode_banner`, `demo_mode_exit`.
class DemoModeBannerHost extends StatelessWidget {
  /// Shows [child] with the strip above it in demo mode.
  const DemoModeBannerHost({
    required this.onExit,
    required this.child,
    super.key,
  });

  /// Ends the demo and leaves for sign-in.
  final VoidCallback onExit;

  /// The app's pages.
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: AppSettings.instance.demoMode,
    builder: (context, isDemo, _) {
      final media = MediaQuery.of(context);
      final tokens = QuarkTokens.of(context);
      // The same widgets whether or not the strip shows, so the pages keep
      // their state as it comes and goes.
      return Column(
        children: [
          if (isDemo)
            Material(
              key: const ValueKey('demo_mode_banner'),
              color: Theme.of(context).colorScheme.primaryContainer,
              textStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
                  child: Row(
                    children: [
                      Icon(
                        QuarkIcons.info_outline,
                        size: 18,
                        color: Theme.of(context).colorScheme.onPrimaryContainer,
                      ),
                      SizedBox(width: tokens.spacingSm),
                      const Expanded(
                        child: Text('Demo mode: sample data only'),
                      ),
                      TextButton(
                        key: const ValueKey('demo_mode_exit'),
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onPrimaryContainer,
                        ),
                        onPressed: onExit,
                        child: const Text('Exit demo'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: MediaQuery(
              data: isDemo ? media.removePadding(removeTop: true) : media,
              child: child,
            ),
          ),
        ],
      );
    },
  );
}
