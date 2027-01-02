import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino_ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/background_notifications_controller.dart';
import 'package:quark/controllers/backup_reminder_controller.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_room_playback.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/computer_background_controller.dart';
import 'package:quark/controllers/computer_backup_scheduler.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/kept_albums_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/upload_sessions_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/controllers/push_notifications_controller.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_autofill_quicktype_controller.dart';
import 'package:quark/controllers/vault_autofill_save_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/computer_background.dart';
import 'package:quark/services/download_notices.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/instant_chat_service_channel.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/local_trust_overrides_stub.dart'
    if (dart.library.io) 'package:quark/services/local_trust_overrides_io.dart';
import 'package:quark/services/video_playback_backend.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/first_frame_gate.dart';
import 'package:quark/utils/startup.dart';
import 'package:quark/utils/startup_config.dart';
import 'package:quark/widgets/chat/show_chat_microphones_sheet.dart';
import 'package:quark/utils/startup_trace.dart';
import 'package:quark/widgets/jobs/job_finish_announcer.dart';
import 'package:quark/widgets/layout/app_bar_trailing_host.dart';
import 'package:quark/widgets/layout/dismiss_keyboard_on_tap_outside.dart';
import 'package:quark/widgets/layout/music_player_bar_host.dart';
import 'package:quark/widgets/layout/popped_out_video_host.dart';
import 'package:quark/widgets/layout/small_video_host.dart';
import 'package:quark/widgets/layout/startup_loader.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/probe_bootstrap.dart';

/// Runs the app with every uncaught error recorded in the app log on this device's own disk (#1822).
///
/// The Linux and macOS apps are given [ComputerBackground.argument] when they start at login
/// to back up folders without a window (#5578).
void main(List<String> args) => AppLog.instance.guard(
  () => _run(isHidden: args.contains(ComputerBackground.argument)),
);

/// Where the phone starts the app when it wakes it in the background to back
/// up photos and no screen is open: `PhoneBackupBackground.swift` on iOS
/// (#4164) and `PhoneBackupBackground.kt` on Android (#4165) run it on an
/// engine with no view. Loads the saved settings, trusts the local
/// Quark the way the app does, and answers the wake with the same run the
/// app makes while it is open.
@pragma('vm:entry-point')
void phoneBackupBackgroundMain() => AppLog.instance.guard(() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Plugins written in Dart register themselves only for `main`.
  DartPluginRegistrant.ensureInitialized();
  AppLog.instance.info('Started in the background for phone backup');
  await AppSettings.instance.load();
  installLocalTrustHttpOverrides();
  PhoneBackupController.instance.listenForWakes(
    afterWake: BackupReminderController.instance.sync,
  );
});

/// Headless entrypoint started by `NotificationSyncBackground.kt` on Android
/// and `NotificationSyncBackground` in `AppDelegate.swift` on iOS when the OS
/// runs a periodic background notification refresh while Quark is closed
/// (#5524). Loads Android's instant-chat opt-in state before listening for
/// wakes so periodic chat fallback stays suppressed when active (#6030).
@pragma('vm:entry-point')
void notificationSyncBackgroundMain() => AppLog.instance.guard(() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  AppLog.instance.info('Started in the background for notification sync');
  await AppSettings.instance.load();
  installLocalTrustHttpOverrides();
  await InstantChatServiceController.instance.load();
  BackgroundNotificationsController.instance.listenForWakes();
});

/// Headless Android entrypoint started by `ChatAlertsForegroundService.kt`
/// when the user opts into zero-Google instant chat alerts while Quark is
/// closed (#5525). Keeps `/api/v1/events` and `ChatAlertsController` running
/// until the main UI takes over or the user turns the service off.
@pragma('vm:entry-point')
void chatAlertsForegroundMain() => AppLog.instance.guard(() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  AppLog.instance.info('Started in the background for instant chat alerts');
  await AppSettings.instance.load();
  installLocalTrustHttpOverrides();
  ConnectionController.instance.start();
  await ChatAlertsController.instance.start();
  const InstantChatServiceChannel().listenStop(() {
    EventsService.instance.stop();
  });
});

/// Headless Android entrypoint started by `VaultAutofillSaveBridge.kt` when
/// the user saves a new login from Android autofill while Quark is closed
/// (#3602). Loads saved settings, trusts the local Quark's certificate, and
/// handles the save through the existing Dart vault crypto and
/// `POST /api/v1/vault/items` path.
@pragma('vm:entry-point')
void vaultAutofillSaveBackgroundMain() => AppLog.instance.guard(() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  await AppSettings.instance.load();
  installLocalTrustHttpOverrides();
  VaultAutofillSaveController.startHeadless();
});

/// Loads the saved settings, trusts the local Quark's self-signed certificate, starts the jobs and notifications
/// watchers, and runs the app, holding its first frame until the router has a page to show.
///
/// Neither wait is open-ended (#2066): settings slower than [StartupConfig.settingsGrace] get a [StartupLoader]
/// painted meanwhile, and the first frame is held for at most [StartupConfig.firstFrameMaxHold]. A [StartupTrace]
/// times each step and logs where the time before the first frame went.
Future<void> _run({bool isHidden = false}) async {
  final trace = StartupTrace();
  AppLog.instance.info('App started');
  usePathUrlStrategy();
  final binding = WidgetsFlutterBinding.ensureInitialized();
  // One app-log line per launch says where the time before the first frame
  // went, and each step is a Timeline task in a profile trace (#2066).
  unawaited(trace.finish(binding.waitUntilFirstFrameRasterized));
  if (kIsWeb) SemanticsBinding.instance.ensureSemantics();
  if (kIsWeb) binding.addObserver(FilePageHistory(router));
  // Desktop plays video through libmpv (#3151, #5678).
  installVideoPlaybackBackend();
  await trace.step('probe agent', maybeStartProbeAgent);
  // The native launch screen is blank, and nothing is painted until the
  // settings are in. A load that stalls, say on the secure-storage read, now
  // shows a loader instead of that blank screen (#2066).
  await trace.step(
    'settings',
    () => awaitWithSlowNotice(
      AppSettings.instance.load(),
      grace: StartupConfig.settingsGrace,
      onSlow: () {
        trace.note('loader shown');
        runApp(const StartupLoader());
      },
    ),
  );
  await trace.step(
    'sign-in storage',
    AppSettings.instance.keepSignInReadableWhileLocked,
  );
  await trace.step('services', _startServices);
  // Without a window the pages would only cost memory and requests.
  void show(bool isVisible) {
    // A voice room lasts while the window is open (#5942).
    if (!isVisible) unawaited(ChatRoomController.instance.leave());
    runApp(isVisible ? const QuarkApp() : const SizedBox.shrink());
  }

  ComputerBackgroundController.instance.start(
    isHidden: isHidden,
    onVisible: show,
  );
  if (isHidden) return show(false);
  deferFirstFrameUntilRouted(
    binding,
    router.routerDelegate,
    onMaxHold: () => trace.note('first frame released before routing'),
  );
  runApp(const QuarkApp());
}

/// Starts what outlives every page, once the settings are in.
Future<void> _startServices() async {
  // What the last launch left on disk shows while the first listing loads
  // (#1781). Not awaited: a snapshot is not worth holding the first frame.
  unawaited(FileBrowserCache.instance.hydrate());
  unawaited(PhotosListCache.instance.hydrate());
  unawaited(AlbumsCache.instance.hydrate());
  // Drops unsaved document drafts past their age or size limit (#5390).
  unawaited(documentDraftStore.sweep());
  // Quarks on the local network serve self-signed certificates. Install the
  // trust policy after settings load so it can consult the configured host.
  installLocalTrustHttpOverrides();
  // Finish announcements and the jobs list outlive every page.
  JobsController.instance.start();
  // Uploads from every device, for the Jobs tab and the badge (#3972).
  UploadSessionsController.instance.start();
  // The bell's count is right on whatever page opens first (#2493).
  NotificationsController.instance.start();
  // Picks the home or remote-access address before the first request goes
  // out, and keeps picking (#1880).
  ConnectionController.instance.start();
  AuthService.watchAccount();
  // Backs up the phone's photos while the app is open (#4162). Does
  // nothing off iOS and Android, or with backup off.
  PhoneBackupController.instance.start(
    afterWake: BackupReminderController.instance.sync,
  );
  // Offers phone backup after a sign-in, and in Photos while it is off
  // (#5571). Does nothing off iOS and Android.
  PhoneBackupOfferController.instance.start();
  // Backs up the folders chosen on this computer as they change (#5575). Does
  // nothing off Linux and macOS, or with backup off.
  ComputerBackupScheduler.instance.start();
  // Tracks OS notification permission once for every phone alert controller
  // (#5469). Does nothing off iOS, Android and macOS.
  unawaited(LocalAlertsPermissionController.instance.start());
  // A click on one of the Mac's alerts opens what it is about (#5901).
  unawaited(
    LocalAlerts.listenForTaps(
      (link) => router.go(
        Uri(
          path: link.path,
          query: link.hasQuery ? link.query : null,
        ).toString(),
      ),
    ),
  );
  // The phone's own reminder that a week went by without a backup (#5572).
  // Does nothing off iOS and Android.
  unawaited(BackupReminderController.instance.start());
  // Plans the phone's morning summary of the calendar (#4852). Does nothing
  // off iOS, Android and macOS, or with the summary off.
  MorningSummaryController.instance.start();
  // Keeps this phone's dedicated Quark calendar container in step with the
  // household calendar when enabled (#4890, #5485). Started before
  // CalendarAlertsController so duplicate local notifications pause whenever
  // phone calendar sync is active and healthy.
  unawaited(PhoneCalendarSyncController.instance.start());
  // The phone's own alerts for calendar reminders (#4845), kept in step
  // with the calendar. Does nothing off iOS, Android and macOS. Not awaited: the
  // first sync loads events.
  unawaited(CalendarAlertsController.instance.start());
  // Account-wide chat alert preferences on every platform, plus phone alerts
  // while the app is open on iOS, Android and macOS (#2427, #5469).
  unawaited(ChatAlertsController.instance.start());
  // Periodic background sync for bell alerts, calendar resyncs, and fallback
  // chat alerts on Android (WorkManager) and iOS (BGAppRefreshTask) (#5524).
  unawaited(BackgroundNotificationsController.instance.start());
  // Opt-in zero-Google Android foreground service for instant chat alerts
  // (#5525). Does nothing off Android.
  unawaited(InstantChatServiceController.instance.start());
  // Zero-knowledge APNs wake registration for iPhones (#5526) and the App
  // Store's Mac app (#5901). Does nothing anywhere else.
  unawaited(PushNotificationsController.instance.start());
  // Not awaited: cached session keys are not worth holding the first frame.
  ChatKeysController.instance.start();
  unawaited(VaultController.instance.start());
  // Opens the chat messages saved for search once chat unlocks (#2429). Before
  // any chat page, so an edit's event drops the old text before the page saves
  // the new.
  ChatSearchIndexController.instance.start();
  // Opens what this device keeps of chat for reading offline once chat
  // unlocks (#5430). Before the channel keys controller, which reads it.
  ChatReadCacheController.instance.start();
  // Locally pins member chat identity keys per Quark and account (#2748).
  ChatIdentityTrustStore.instance.start();
  // Shares channel keys with members who are waiting for them (#2417).
  ChatChannelKeysController.instance.start();
  // Follows who is in each voice room (#5939), when the build has them.
  ChatRoomController.instance.start();
  // Joining one pauses whatever else is playing (#5943).
  pausePlaybackOnJoin(ChatRoomController.instance);
  // Persists and flushes offline chat messages across restarts and reconnects
  // (#3702).
  ChatOutboxController.instance.start();
  // Tracks private on-device chat message reminders across sessions (#5500).
  unawaited(ChatRemindersController.instance.start());
  // Keeps the encrypted vault ciphertext cache current for native autofill
  // on iOS and Android (#3596).
  VaultAutofillController.instance.start(vault: VaultController.instance);
  // Keeps opt-in iOS QuickType login suggestions in sync with the vault and
  // clears them on opt-out, sign-out, lockout, or deletion (#3599).
  VaultAutofillQuickTypeController.instance.start(
    vault: VaultController.instance,
    autofill: VaultAutofillController.instance,
  );
  // Handles "save a new login" requests bridged from Android autofill (#3602).
  // Does nothing off Android.
  VaultAutofillSaveController.instance.start(
    vault: VaultController.instance,
    autofill: VaultAutofillController.instance,
  );
  // Resumes downloading the albums kept on this phone (#4222). Not awaited:
  // a sync runs as long as its downloads do.
  if (!kIsWeb) unawaited(KeptAlbumsController.instance.start());
  // Loads saved offline books and syncs pending reading positions when the
  // Quark becomes reachable (#4920).
  if (!kIsWeb) unawaited(BookOfflineController.instance.start());
  // Music plays on from page to page, and the queue this account left on
  // this device comes back, ready to play (#4764). Not awaited: the saved
  // queue is not worth holding the first frame.
  unawaited(MusicPlayerController.instance.start());
  // A right-click opens an item's own menu everywhere it has one (#2276), so
  // the browser's menu is turned off once, for the whole app, and text fields
  // fall back to Flutter's own copy/paste menu. A page that cannot read the
  // clipboard keeps the browser's menu, whose Paste still works (#6081).
  if (kIsWeb) await keepBrowserMenuUnlessPasteWorks();
  // A Paste from that menu the browser refuses says to use the keyboard.
  reportFailedPastes(_showNotice);
  // Says why a picture went to Files rather than Photos (#3334), on whatever
  // page started the download.
  downloadNotices.listen(_showNotice);
  // Says why a voice room was left, on whatever page is open (#5939).
  ChatRoomController.instance.notices.listen(_showNotice);
}

void _showNotice(String message) => rootScaffoldMessengerKey.currentState
    ?.showSnackBar(SnackBar(content: Text(message)));

/// The app's root messenger, so a snack bar raised outside any page — a job
/// finishing — shows on whatever page is open.
final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// The app's root: the theme, the router, and the job announcements, jobs badge, notifications bell, connection indicator,
/// mini music player and small video window that sit above every page.
class QuarkApp extends StatelessWidget {
  const QuarkApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        settings.themeMode,
        settings.themeColor,
        settings.highContrast,
        settings.leftHanded,
      ]),
      builder: (context, _) {
        final themeColor = settings.themeColor.value;
        // The platform's contrast setting picks the high-contrast pair on its
        // own; the Settings switch, for platforms without one, picks it for
        // the everyday slots too (#2601). Both pairs follow the theme color
        // (#3071).
        final highContrastLight = QuarkTheme.highContrastLight(
          themeColor: themeColor,
        );
        final highContrastDark = QuarkTheme.highContrastDark(
          themeColor: themeColor,
        );
        final highContrast = settings.highContrast.value;
        return MaterialApp.router(
          debugShowCheckedModeBanner: false,
          title: 'Quark',
          theme: highContrast
              ? highContrastLight
              : QuarkTheme.light(themeColor: themeColor),
          darkTheme: highContrast
              ? highContrastDark
              : QuarkTheme.dark(themeColor: themeColor),
          highContrastTheme: highContrastLight,
          highContrastDarkTheme: highContrastDark,
          themeMode: settings.themeMode.value,
          routerConfig: router,
          scaffoldMessengerKey: rootScaffoldMessengerKey,
          builder: (context, child) {
            // Temporary bridges so flutter_quill, still on package:flutter/material
            // and package:flutter/cupertino, can read this theme.
            // ignore: deprecated_member_use
            return cupertino_ui.CupertinoUiCompatibilityBridge(
              // ignore: deprecated_member_use
              child: MaterialUiCompatibilityBridge(
                // Only the video, while the app is in Android's own small
                // window (#5841).
                child: PoppedOutVideoHost(
                  video: VideoWindowController.instance,
                  child: DismissKeyboardOnTapOutside(
                    child: JobFinishAnnouncer(
                      controller: JobsController.instance,
                      messengerKey: rootScaffoldMessengerKey,
                      onNavigate: router.go,
                      child: AppBarTrailingHost(
                        jobs: JobsController.instance,
                        uploads: UploadSessionsController.instance,
                        connection: ConnectionController.instance,
                        notifications: NotificationsController.instance,
                        onNavigate: router.go,
                        // Every page's bar, drawer and floating button reads this, so
                        // the whole app mirrors from the one setting (#1812).
                        child: QuarkHandedness(
                          leftHanded: settings.leftHanded.value,
                          // The mini player bar under every page (#4764).
                          child: MusicPlayerBarHost(
                            player: MusicPlayerController.instance,
                            voice: ChatVoicePlayerController.instance,
                            video: VideoWindowController.instance,
                            rooms: ChatRoomController.instance,
                            onOpenRoom: (id) =>
                                router.go(AppRoutes.chatChannel('$id')),
                            // The bar is above the navigator, and a sheet
                            // needs one.
                            onChooseMicrophone: () {
                              final pages = router
                                  .routerDelegate
                                  .navigatorKey
                                  .currentContext;
                              if (pages == null) return;
                              showChatMicrophonesSheet(
                                pages,
                                rooms: ChatRoomController.instance,
                              );
                            },
                            onOpenVoice: (message) {
                              router.go(
                                AppRoutes.chatChannel(
                                  '${message.channelId}',
                                  message: '${message.messageId}',
                                ),
                              );
                              ChatVoicePlayerController.instance.open(message);
                            },
                            onOpen: (track) {
                              final from = router.state.uri.toString();
                              final book =
                                  MusicPlayerController.instance.audiobook;
                              openFilePage(
                                router,
                                book != null
                                    ? AppRoutes.audiobookPath(
                                        book.relPath,
                                        serial: book.deviceSerial,
                                        from: from,
                                      )
                                    : AppRoutes.viewFilePath(
                                        track.relPath,
                                        serial: track.serial,
                                        from: from,
                                      ),
                              );
                            },
                            // A video's small window over every page (#5840).
                            child: SmallVideoHost(
                              video: VideoWindowController.instance,
                              rooms: ChatRoomController.instance,
                              onOpenRoom: (id) =>
                                  router.go(AppRoutes.chatChannel('$id')),
                              child: child ?? const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            cupertino_ui.GlobalCupertinoLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
        );
      },
    );
  }
}
