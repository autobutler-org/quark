import 'dart:async';

import 'package:file_picker/file_picker.dart';
// flutter_quill reads Flutter's own Theme, not material_ui's.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter_material;
import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/kept_albums_store.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/services/voice_memo_recorder_io.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'secure_storage.dart';

/// Puts the app's process-wide state back to what a new process has.
///
/// `scripts/frontend-test-shard.bash` runs many test files in one process and
/// calls this after each of them (#5770). Without it a file inherits the
/// Quark, session, account and fake clients of the one before it, and an
/// [EventsService] left running opens a WebSocket as soon as the next file
/// signs in.
///
/// Reading it the first time notes the hooks tests replace, so the entry file
/// reads it before any test file's `main` runs.
final Future<void> Function() resetAppState = _captureAppState();

Future<void> Function() _captureAppState() {
  _FinishingBinding();

  // Flutter keeps its fallback theme, platform included, from the first time one is
  // read. flutter_quill reads it, so read it before a test pretends to be on a Mac.
  flutter_material.Theme.of(_BareContext());

  final restoreHooks = <VoidCallback>[
    _restore(() => sharedHttpClientFactory, (v) => sharedHttpClientFactory = v),
    _restore(() => authHttpClientFactory, (v) => authHttpClientFactory = v),
    _restore(
      () => hostProbeHttpClientFactory,
      (v) => hostProbeHttpClientFactory = v,
    ),
    _restore(() => hostReachabilityProbe, (v) => hostReachabilityProbe = v),
    _restore(() => hostAgeProbe, (v) => hostAgeProbe = v),
    _restore(() => authStatusProbe, (v) => authStatusProbe = v),
    _restore(() => vaultKeyFetch, (v) => vaultKeyFetch = v),
    _restore(() => chatKeysOnSignIn, (v) => chatKeysOnSignIn = v),
    _restore(() => vaultKeysOnSignIn, (v) => vaultKeysOnSignIn = v),
    _restore(() => MusicEngine.create, (v) => MusicEngine.create = v),
    _restore(() => PhotoDiskCache.previews, (v) => PhotoDiskCache.previews = v),
    _restore(
      () => PhotoDiskCache.originals,
      (v) => PhotoDiskCache.originals = v,
    ),
    _restore(
      () => PhotoDiskCache.keptPreviews,
      (v) => PhotoDiskCache.keptPreviews = v,
    ),
    _restore(
      () => PhotoDiskCache.keptOriginals,
      (v) => PhotoDiskCache.keptOriginals = v,
    ),
    _restore(() => KeptAlbumsStore.loaded, (v) => KeptAlbumsStore.loaded = v),
    _restore(
      () => VideoPlayerPlatform.instance,
      (v) => VideoPlayerPlatform.instance = v,
    ),
    _restore(
      () => FilePickerPlatform.instance,
      (v) => FilePickerPlatform.instance = v,
    ),
    _restore(
      () => debugLinuxVoiceToolsOverride,
      (v) => debugLinuxVoiceToolsOverride = v,
    ),
    _restore(() => saveDownloadedCopy, (v) => saveDownloadedCopy = v),
  ];

  return () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    EventsService.instance.stop();
    ConnectionController.instance.resetForTest();
    InstantChatServiceController.instance.resetForTest();
    ChatEmojiController.instance.stop();
    ChatNicknamesController.instance.stop();
    unawaited(ChatVoicePlayerController.instance.stop());
    if (VideoWindowController.instance.windowed case final video?) {
      unawaited(VideoWindowController.instance.close(video, savePlace: false));
    }
    for (final restore in restoreHooks) {
      restore();
    }
    resetAuthKeyControllersForTest();
    resetSharedHttpClient();
    resetRouterLandingState();
    FileBrowserCache.instance = FileBrowserCache();
    ThumbnailCacheManager.instance = _SilentThumbnails();

    mockSecureStorage();
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings.instance;
    await settings.load();
    // In a debug build, load adds a Quark on this machine when none is saved.
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    settings
      ..clearApps()
      ..clearLandingApp()
      ..clearPinnedApps()
      ..isAdmin.value = false
      ..userId.value = null
      ..avatarUpdatedAt.value = null
      ..shortRecoveryPhrase.value = false
      ..featureFlags.value = const [];
    SharedPreferences.setMockInitialValues({});
  };
}

/// Finishes what a widget test's tear-down disposed, before the next test starts.
///
/// The test's fake clock has stopped by then. Without this a video player waits
/// halfway through its disposal, and still answers when a later test in the same
/// process puts the app in the background (#5826).
class _FinishingBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  void postTest() {
    unawaited(idle());
    super.postTest();
  }
}

/// Reads a hook now and returns what sets it back to that.
VoidCallback _restore<T>(T Function() read, void Function(T value) write) {
  final original = read();
  return () => write(original);
}

/// A thumbnail cache that never answers. The real one asks a platform plugin for
/// its folder as soon as it is made, so it cannot be put back here.
class _SilentThumbnails extends Fake implements BaseCacheManager {
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => Stream.fromFuture(Completer<FileResponse>().future);

  @override
  Future<void> removeFile(String key) async {}

  @override
  Future<void> emptyCache() async {}
}

/// A place in the tree with nothing above it.
class _BareContext extends Fake implements BuildContext {
  @override
  T? dependOnInheritedWidgetOfExactType<T extends InheritedWidget>({
    Object? aspect,
  }) => null;

  @override
  InheritedElement?
  getElementForInheritedWidgetOfExactType<T extends InheritedWidget>() => null;
}
