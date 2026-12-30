import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_coordinator.dart';
import 'package:quark/services/read_aloud_audio_session.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:quark/utils/read_aloud_plan.dart';
import 'package:quark/utils/yield_playback.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Lifecycle state of Read Aloud (#4912).
enum ReadAloudState {
  /// Read Aloud is closed and the normal reader controls are shown.
  idle,

  /// Read Aloud is actively speaking or waiting on a natural inter-sentence
  /// beat.
  playing,

  /// Read Aloud bar is open and paused at the current sentence.
  paused,
}

/// Orchestrates reading an EPUB aloud sentence by sentence with live word and
/// sentence highlights, speed control, offline voice selection, sleep timer,
/// headphone/call interruption pauses, and automatic page-following (#4912).
///
/// In the iOS and Android apps it goes on reading with the screen off or the
/// app in the background (#5429): it shows the book on the lock screen and the
/// media notification through the app's shared [MediaSession], answers Play,
/// Pause and back and forward one sentence from there, leaves the page alone
/// while nobody can see it, and brings the page to the sentence being spoken
/// when the app comes back. A browser suspends speech in a background tab and
/// shows no controls for it, so on the web it reports nothing.
///
/// Every external dependency (speech engine, audio session, settings, music
/// handoff, chapter lookup, and clock) is injectable so tests run fast and
/// deterministically without a mocking library.
class ReadAloudController extends ChangeNotifier {
  /// Creates a Read Aloud controller for one open book reader session.
  ReadAloudController({
    required this.chapterCount,
    required this.blocksOf,
    required this.chapterError,
    required this.bookLanguage,
    required this.currentStartLocator,
    required this.onRequestChapter,
    required this.onFollowLocator,
    required this.onSaveLocator,
    this.onRetryChapter,
    this.onStopAutoAdvance,
    this.onWakelockChanged,
    this.onAnnounce,
    this.onReachedEnd,
    this.nowReading,
    MediaSession? mediaSession,
    ChatRoomController? rooms,
    ReadAloudEngine Function()? createEngine,
    ReadAloudAudioSession Function()? createAudioSession,
    VoidCallback? pauseMusic,
    Listenable? musicPlaybackListenable,
    bool Function()? isMusicPlaying,
    double Function()? loadSpeed,
    Future<void> Function(double speed)? saveSpeed,
    String? Function(String language)? loadVoiceId,
    Future<void> Function(String language, String? voiceId)? saveVoiceId,
    String Function()? deviceLocale,
    DateTime Function()? clock,
    bool? isWeb,
    Duration? sentencePauseScaleFloor,
  }) : _engine = (createEngine ?? ReadAloudEngine.new)(),
       _audioSession = (createAudioSession ?? ReadAloudAudioSession.new)(),
       _pauseMusic = pauseMusic ?? _pauseOthers,
       _musicListenable =
           musicPlaybackListenable ??
           Listenable.merge([
             MusicPlayerController.instance,
             ChatVoicePlayerController.instance,
           ]),
       _isMusicPlaying =
           isMusicPlaying ??
           (() =>
               MusicPlayerController.instance.isPlaying ||
               ChatVoicePlayerController.instance.playing),
       _saveSpeed = saveSpeed ?? AppSettings.instance.setReadAloudSpeed,
       _loadVoiceId =
           loadVoiceId ?? AppSettings.instance.readAloudVoiceForLanguage,
       _saveVoiceId =
           saveVoiceId ?? AppSettings.instance.setReadAloudVoiceForLanguage,
       _deviceLocale = deviceLocale ?? _defaultDeviceLocale,
       _clock = clock ?? DateTime.now,
       _isWeb = isWeb ?? kIsWeb,
       _session = nowReading == null || (isWeb ?? kIsWeb)
           ? null
           : mediaSession ?? MediaSessionCoordinator.instance.join(),
       _skipPausesInTests = sentencePauseScaleFloor == Duration.zero {
    _speed = ReadAloudConfig.clampSpeed(
      (loadSpeed ?? () => AppSettings.instance.readAloudSpeed.value)(),
    );
    _wordSub = _engine.wordBoundaries.listen(_onWordBoundary);
    _completionSub = _engine.completions.listen((_) => _onUtteranceCompleted());
    _errorSub = _engine.errors.listen(_onEngineError);
    _noisySub = _audioSession.becomingNoisy.listen(
      (_) => _onAudioInterruption(),
    );
    _interruptionSub = _audioSession.interruptionBegan.listen(
      (_) => _onAudioInterruption(),
    );
    _musicListenable?.addListener(_onMusicChanged);
    final voiceRooms = rooms ?? ChatRoomController.instance;
    _stopYielding = yieldPlayback(
      voiceRooms,
      () => voiceRooms.isIn,
      () => unawaited(pause()),
    );
    _session?.bind(
      MediaSessionActions(
        play: () => unawaited(resume()),
        pause: () => unawaited(pause()),
        next: () => unawaited(nextSentence()),
        previous: () => unawaited(previousSentence()),
        // A book read aloud has no timeline to seek along.
        seekTo: (_) {},
        seekBackward: () => unawaited(previousSentence()),
        seekForward: () => unawaited(nextSentence()),
        // The system session takes these once, from whoever plays first, so
        // they are the audiobook's and its lock-screen buttons stay right.
        seekBackwardBy: MusicPlayerController.skipBackBy,
        seekForwardBy: MusicPlayerController.skipForwardBy,
      ),
    );
    addListener(_reportToSystem);
  }

  /// Pauses music and chat's voice messages (#5838).
  static void _pauseOthers() {
    MusicPlayerController.instance.pause();
    ChatVoicePlayerController.instance.pause();
  }

  static String _defaultDeviceLocale() =>
      WidgetsBinding.instance.platformDispatcher.locale.toLanguageTag();

  /// Total chapters in the open book.
  final int Function() chapterCount;

  /// Loaded blocks for a chapter, or null while loading or failed.
  final List<QuarkDocumentBlock>? Function(int chapter) blocksOf;

  /// Load error recorded for a chapter, or null when not failed.
  final Object? Function(int chapter) chapterError;

  /// The book's BCP-47 language tag (empty when unspecified).
  final String Function() bookLanguage;

  /// Default locator to start reading from when no explicit locator is given.
  final BookLocator Function() currentStartLocator;

  /// Ensures [chapter] (and lookahead) is fetched by the reader.
  final void Function(int chapter) onRequestChapter;

  /// Retries loading a failed chapter; falls back to [onRequestChapter] if null.
  final ValueChanged<int>? onRetryChapter;

  /// Scrolls or turns the book view to keep [locator] visible.
  final void Function(BookLocator locator) onFollowLocator;

  /// Records the spoken place; [flushNow] flushes immediately on pause/stop.
  final void Function(BookLocator locator, {bool flushNow}) onSaveLocator;

  /// Stops hands-free auto-advance when Read Aloud starts (mutual exclusion).
  final VoidCallback? onStopAutoAdvance;

  /// Updates the reader's stay-awake wakelock while actively speaking.
  final ValueChanged<bool>? onWakelockChanged;

  /// Announces `"Reading aloud"` once to VoiceOver/TalkBack on explicit start.
  final void Function(String message)? onAnnounce;

  /// Called when Read Aloud reaches the end of the final chapter.
  final VoidCallback? onReachedEnd;

  /// The book as the lock screen and the media notification show it while
  /// [chapter] is read: its title, author, chapter name and cover. Null keeps
  /// Read Aloud off the system's media controls.
  final MediaSessionItem Function(int chapter)? nowReading;

  final ReadAloudEngine _engine;
  final ReadAloudAudioSession _audioSession;
  final VoidCallback _pauseMusic;
  final Listenable? _musicListenable;
  final bool Function() _isMusicPlaying;
  final Future<void> Function(double speed) _saveSpeed;
  final String? Function(String language) _loadVoiceId;
  final Future<void> Function(String language, String? voiceId) _saveVoiceId;
  final String Function() _deviceLocale;
  final DateTime Function() _clock;
  final bool _isWeb;
  final MediaSession? _session;
  final bool _skipPausesInTests;

  final ValueNotifier<BookReadAloudHighlight?> _highlight = ValueNotifier(null);
  final Map<int, BookSpeechPlan> _planCache = {};

  late final StreamSubscription<ReadAloudWordBoundary> _wordSub;
  late final StreamSubscription<void> _completionSub;
  late final StreamSubscription<Object> _errorSub;
  late final StreamSubscription<void> _noisySub;
  late final StreamSubscription<void> _interruptionSub;

  /// Lets go of the voice rooms, joining one of which pauses this (#5943).
  late final VoidCallback _stopYielding;

  ReadAloudState _state = ReadAloudState.idle;
  double _speed = ReadAloudConfig.defaultSpeed;
  List<ReadAloudVoice> _voices = const [];
  bool _voicesLoaded = false;
  ReadAloudVoice? _selectedVoice;
  String? _samplingVoiceId;
  bool _showAllLanguages = false;

  int _chapter = 0;
  int _sentenceIndex = 0;
  int _waitingChapter = -1;
  bool _waitingForChapter = false;
  int _speakSeq = 0;
  bool _followingView = false;

  String? _error;
  bool _canRetryChapter = false;

  DateTime? _sleepDeadline;
  Timer? _sleepTickTimer;
  bool _sleepAtChapterEnd = false;
  bool _stopAfterCurrentSentence = false;

  Timer? _pauseBetweenTimer;
  bool _disposed = false;

  /// Whether the app is out of sight: behind another app or a locked screen.
  bool _inBackground = false;
  MediaSessionItem? _reportedItem;
  bool _reportedPlaying = false;

  /// Repaint-only listenable carrying the active sentence and word ranges.
  ValueListenable<BookReadAloudHighlight?> get highlight => _highlight;

  /// Current Read Aloud lifecycle state.
  ReadAloudState get state => _state;

  /// Whether Read Aloud is active (playing or paused).
  bool get active => _state != ReadAloudState.idle;

  /// Whether Read Aloud is actively speaking.
  bool get isPlaying => _state == ReadAloudState.playing;

  /// Whether Read Aloud is paused with its control bar open.
  bool get isPaused => _state == ReadAloudState.paused;

  /// Whether the Read Aloud button should be offered on this platform/browser.
  ///
  /// Always false on Linux (where `_engine.isSupported` is false) and false on
  /// Web once voice discovery confirms zero local/offline voices exist.
  bool get isAvailable {
    if (!_engine.isSupported) return false;
    if (_isWeb && _voicesLoaded && _voices.isEmpty) return false;
    return true;
  }

  /// Whether the platform reports at least one on-device voice.
  bool get hasLocalVoices => _voices.isNotEmpty;

  /// Current playback speed (`0.5`–`3.0`).
  double get speed => _speed;

  /// All discovered on-device voices.
  List<ReadAloudVoice> get voices => _voices;

  /// Voices currently displayed in the voice picker (filtered by book language
  /// unless [showAllLanguages] is true).
  List<ReadAloudVoice> get visibleVoices {
    if (_showAllLanguages) return _voices;
    final tag = bookLanguage().trim().isNotEmpty
        ? bookLanguage()
        : _deviceLocale();
    return ReadAloudVoiceSelection.filterForLanguage(_voices, tag);
  }

  /// Currently selected on-device voice, or null when none exist.
  ReadAloudVoice? get selectedVoice => _selectedVoice;

  /// Id of the voice currently playing a sample phrase, or null.
  String? get samplingVoiceId => _samplingVoiceId;

  /// Whether the voice picker lists voices from every installed language.
  bool get showAllLanguages => _showAllLanguages;

  /// Remaining countdown for a timed sleep timer, or null when off.
  Duration? get sleepRemaining {
    final deadline = _sleepDeadline;
    if (deadline == null) return null;
    final left = deadline.difference(_clock());
    return left > Duration.zero ? left : Duration.zero;
  }

  /// Whether the sleep timer is set to stop at the end of the current chapter.
  bool get sleepAtChapterEnd => _sleepAtChapterEnd;

  /// Plain-language error produced by `Errors`, or null.
  String? get error => _error;

  /// Whether the current [error] can be retried by fetching the next chapter.
  bool get canRetryChapter => _canRetryChapter;

  /// Whether there is a previous sentence to skip back to.
  bool get canGoPrevious {
    if (!active) return false;
    return _sentenceIndex > 0 || _chapter > 0;
  }

  /// Whether there is a next sentence to skip forward to.
  bool get canGoNext {
    if (!active) return false;
    final plan = _planFor(_chapter);
    if (plan != null && _sentenceIndex + 1 < plan.sentences.length) return true;
    return _chapter + 1 < chapterCount();
  }

  /// Whether the controller is currently moving the book view itself (so the
  /// page can distinguish automatic page turns from manual user swipes).
  bool get isFollowingView => _followingView;

  /// Discovers local on-device voices asynchronously without speaking.
  Future<void> initialize() async {
    if (_disposed || !_engine.isSupported || _voicesLoaded) return;
    await _loadVoices();
  }

  Future<void> _loadVoices() async {
    try {
      final loaded = await _engine.getLocalVoices();
      if (_disposed) return;
      _voices = loaded;
      _voicesLoaded = true;
      _pickDefaultVoice();
      notifyListeners();
    } catch (e) {
      debugPrint('[read_aloud_controller] getLocalVoices failed: $e');
      if (_disposed) return;
      _voices = const [];
      _voicesLoaded = true;
      notifyListeners();
    }
  }

  void _pickDefaultVoice() {
    final bookLang = bookLanguage();
    final effectiveLang = bookLang.trim().isNotEmpty
        ? bookLang
        : _deviceLocale();
    final primary = ReadAloudVoice.normalizePrimaryLanguage(effectiveLang);
    final savedId = primary.isEmpty ? null : _loadVoiceId(primary);
    _selectedVoice = ReadAloudVoiceSelection.selectBestVoice(
      _voices,
      bookLanguage: bookLang,
      deviceLocale: _deviceLocale(),
      preferredVoiceId: savedId,
    );
  }

  /// Starts Read Aloud from [fromLocator] (or the top of the current page).
  Future<void> start({BookLocator? fromLocator}) async {
    if (_disposed || !_engine.isSupported) return;
    if (chapterCount() <= 0) return;

    if (!_voicesLoaded) {
      await _loadVoices();
      if (_disposed) return;
    } else if (_selectedVoice == null && _voices.isNotEmpty) {
      _pickDefaultVoice();
    }

    onStopAutoAdvance?.call();
    _pauseMusic();

    if (_voices.isEmpty) {
      _state = ReadAloudState.paused;
      _error = Errors.readAloudNoOfflineVoice();
      _canRetryChapter = false;
      _highlight.value = null;
      _updateWakelock();
      notifyListeners();
      return;
    }

    final wasIdle = _state == ReadAloudState.idle;
    _error = null;
    _canRetryChapter = false;
    _samplingVoiceId = null;
    _waitingForChapter = false;
    _waitingChapter = -1;
    _stopAfterCurrentSentence = false;

    await _audioSession.configureForSpeech();
    await _audioSession.setActive(true);
    if (_disposed) return;

    final startLocator = fromLocator ?? currentStartLocator();
    final clampedChapter = startLocator.chapter.clamp(0, chapterCount() - 1);
    _chapter = clampedChapter;

    if (wasIdle) {
      onAnnounce?.call('Reading aloud');
    }

    _state = ReadAloudState.playing;
    _updateWakelock();
    notifyListeners();

    await _beginChapterAt(clampedChapter, fromLocator: startLocator);
  }

  /// Toggles Read Aloud from the top toolbar button.
  Future<void> toggleFromToolbar() async {
    if (active) {
      await stop();
    } else {
      await start();
    }
  }

  /// Pauses Read Aloud, keeping the bar open and flushing the saved locator.
  Future<void> pause() async {
    if (_disposed || _state != ReadAloudState.playing) return;
    _cancelBetweenTimer();
    _speakSeq++;
    _state = ReadAloudState.paused;
    _stopAfterCurrentSentence = false;
    _updateWakelock();
    await _engine.stop();
    await _audioSession.setActive(false);
    if (_disposed) return;
    _flushCurrentLocator();
    notifyListeners();
  }

  /// Resumes speaking from the current sentence.
  Future<void> resume() async {
    if (_disposed || _state != ReadAloudState.paused) return;
    if (_voices.isEmpty) {
      await start();
      return;
    }
    onStopAutoAdvance?.call();
    _pauseMusic();
    _error = null;
    _canRetryChapter = false;
    _samplingVoiceId = null;
    _stopAfterCurrentSentence = false;
    await _audioSession.configureForSpeech();
    await _audioSession.setActive(true);
    if (_disposed) return;

    _state = ReadAloudState.playing;
    _updateWakelock();
    notifyListeners();

    if (_waitingForChapter && _waitingChapter >= 0) {
      await _beginChapterAt(_waitingChapter);
      return;
    }
    final plan = _planFor(_chapter);
    if (plan == null || plan.sentences.isEmpty) {
      await _beginChapterAt(_chapter);
      return;
    }
    _sentenceIndex = _sentenceIndex.clamp(0, plan.sentences.length - 1);
    await _speakCurrentSentence();
  }

  /// Toggles between playing and paused while the Read Aloud bar is open.
  Future<void> togglePlayPause() async {
    if (_state == ReadAloudState.playing) {
      await pause();
    } else if (_state == ReadAloudState.paused) {
      await resume();
    } else {
      await start();
    }
  }

  /// Stops Read Aloud completely, clears highlights, cancels timers, flushes
  /// the saved locator, and releases the wakelock and audio session.
  Future<void> stop() async {
    if (_disposed) return;
    final wasActive = active || _samplingVoiceId != null;
    _cancelBetweenTimer();
    _cancelSleepTimerInternal();
    _speakSeq++;
    _state = ReadAloudState.idle;
    _samplingVoiceId = null;
    _waitingForChapter = false;
    _waitingChapter = -1;
    _error = null;
    _canRetryChapter = false;
    _stopAfterCurrentSentence = false;
    _highlight.value = null;
    _updateWakelock();
    await _engine.stop();
    await _audioSession.setActive(false);
    if (_disposed) return;
    if (wasActive) {
      _flushCurrentLocator();
      notifyListeners();
    }
  }

  /// Jumps Read Aloud to the sentence containing [locator].
  Future<void> jumpToLocator(BookLocator locator) async {
    if (_disposed || !_engine.isSupported) return;
    if (!active) {
      await start(fromLocator: locator);
      return;
    }
    _cancelBetweenTimer();
    _speakSeq++;
    await _engine.stop();
    if (_disposed) return;

    _error = null;
    _canRetryChapter = false;
    _waitingForChapter = false;
    _waitingChapter = -1;
    final targetChapter = locator.chapter.clamp(0, chapterCount() - 1);
    _chapter = targetChapter;
    if (_state == ReadAloudState.playing) {
      await _beginChapterAt(targetChapter, fromLocator: locator);
    } else {
      final plan = _planFor(targetChapter);
      if (plan != null && !plan.isEmpty) {
        _sentenceIndex = plan.sentenceIndexFor(locator) ?? 0;
        final sentence = plan.sentences[_sentenceIndex];
        _highlight.value = BookReadAloudHighlight(
          sentenceRange: sentence.range,
        );
        _followLocator(sentence.range.start);
      }
      notifyListeners();
    }
  }

  /// Moves back one sentence (or to the last sentence of the previous chapter).
  Future<void> previousSentence() async {
    if (_disposed || !active) return;
    _cancelBetweenTimer();
    _speakSeq++;
    await _engine.stop();
    if (_disposed) return;
    _error = null;
    _canRetryChapter = false;
    _waitingForChapter = false;

    if (_sentenceIndex > 0) {
      _sentenceIndex--;
      await _applySentencePosition();
      return;
    }
    if (_chapter > 0) {
      _chapter--;
      final prevPlan = _planFor(_chapter);
      if (prevPlan != null && !prevPlan.isEmpty) {
        _sentenceIndex = prevPlan.sentences.length - 1;
        await _applySentencePosition();
      } else {
        await _beginChapterAt(_chapter);
      }
    }
  }

  /// Moves forward one sentence (or into the next chapter).
  Future<void> nextSentence() async {
    if (_disposed || !active) return;
    _cancelBetweenTimer();
    _speakSeq++;
    await _engine.stop();
    if (_disposed) return;
    _error = null;
    _canRetryChapter = false;
    _waitingForChapter = false;

    final plan = _planFor(_chapter);
    if (plan != null && _sentenceIndex + 1 < plan.sentences.length) {
      _sentenceIndex++;
      await _applySentencePosition();
      return;
    }
    if (_chapter + 1 < chapterCount()) {
      await _beginChapterAt(_chapter + 1);
    }
  }

  Future<void> _applySentencePosition() async {
    final plan = _planFor(_chapter);
    if (plan == null || plan.isEmpty) return;
    _sentenceIndex = _sentenceIndex.clamp(0, plan.sentences.length - 1);
    final sentence = plan.sentences[_sentenceIndex];
    _highlight.value = BookReadAloudHighlight(sentenceRange: sentence.range);
    _followLocator(sentence.range.start);
    onSaveLocator(
      sentence.range.start,
      flushNow: _state != ReadAloudState.playing,
    );
    notifyListeners();
    if (_state == ReadAloudState.playing) {
      await _speakCurrentSentence();
    }
  }

  /// Updates the playback speed (`0.5x`–`3.0x`), persists it on this device,
  /// and immediately restarts the current sentence when playing.
  Future<void> setSpeed(double nextSpeed) async {
    final clamped = ReadAloudConfig.clampSpeed(nextSpeed);
    if (_speed == clamped) return;
    _speed = clamped;
    unawaited(_saveSpeed(clamped));
    notifyListeners();
    if (_state == ReadAloudState.playing && !_waitingForChapter) {
      _cancelBetweenTimer();
      _speakSeq++;
      await _speakCurrentSentence();
    }
  }

  /// Toggles whether the voice picker displays voices for all languages.
  void setShowAllLanguages(bool value) {
    if (_showAllLanguages == value) return;
    _showAllLanguages = value;
    notifyListeners();
  }

  /// Selects a voice by [voiceId], remembers it for the book's primary
  /// language on this device, and restarts the current sentence when playing.
  Future<void> selectVoiceById(String voiceId) async {
    final voice = _voices.where((v) => v.id == voiceId).firstOrNull;
    if (voice == null) return;
    _selectedVoice = voice;
    _samplingVoiceId = null;
    final langKey = ReadAloudVoice.normalizePrimaryLanguage(
      bookLanguage().trim().isNotEmpty ? bookLanguage() : voice.locale,
    );
    if (langKey.isNotEmpty) {
      unawaited(_saveVoiceId(langKey, voice.id));
    }
    notifyListeners();
    if (_state == ReadAloudState.playing && !_waitingForChapter) {
      _cancelBetweenTimer();
      _speakSeq++;
      await _speakCurrentSentence();
    }
  }

  /// Plays (or stops) a short sample phrase using the voice with [voiceId].
  Future<void> playSampleById(String voiceId) async {
    if (_disposed) return;
    if (_samplingVoiceId == voiceId) {
      _samplingVoiceId = null;
      _speakSeq++;
      await _engine.stop();
      notifyListeners();
      return;
    }
    final voice = _voices.where((v) => v.id == voiceId).firstOrNull;
    if (voice == null) return;

    if (_state == ReadAloudState.playing) {
      await pause();
    }
    _samplingVoiceId = voiceId;
    _speakSeq++;
    notifyListeners();

    await _audioSession.configureForSpeech();
    await _audioSession.setActive(true);
    if (_disposed || _samplingVoiceId != voiceId) return;
    await _engine.speak(
      ReadAloudConfig.samplePhrase,
      speed: _speed,
      voice: voice,
    );
  }

  /// Sets a timed sleep timer for [duration]; when it expires mid-sentence,
  /// Read Aloud finishes the current sentence before pausing cleanly.
  void setSleepAfter(Duration duration) {
    if (duration <= Duration.zero) {
      cancelSleepTimer();
      return;
    }
    _sleepAtChapterEnd = false;
    _stopAfterCurrentSentence = false;
    _sleepDeadline = _clock().add(duration);
    _sleepTickTimer?.cancel();
    _sleepTickTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _onSleepTick(),
    );
    notifyListeners();
  }

  /// Sets the sleep timer to pause cleanly after the last sentence of the
  /// current chapter.
  void setSleepAtChapterEnd() {
    _sleepDeadline = null;
    _sleepTickTimer?.cancel();
    _sleepTickTimer = null;
    _stopAfterCurrentSentence = false;
    _sleepAtChapterEnd = true;
    notifyListeners();
  }

  /// Cancels any active sleep timer.
  void cancelSleepTimer() {
    if (_sleepDeadline == null && !_sleepAtChapterEnd) return;
    _cancelSleepTimerInternal();
    notifyListeners();
  }

  void _cancelSleepTimerInternal() {
    _sleepDeadline = null;
    _sleepTickTimer?.cancel();
    _sleepTickTimer = null;
    _sleepAtChapterEnd = false;
    _stopAfterCurrentSentence = false;
  }

  void _onSleepTick() {
    if (_disposed) return;
    final deadline = _sleepDeadline;
    if (deadline == null) return;
    if (!_clock().isBefore(deadline)) {
      _sleepTickTimer?.cancel();
      _sleepTickTimer = null;
      _sleepDeadline = null;
      if (_state == ReadAloudState.playing) {
        // Finish the current sentence cleanly instead of cutting off a word.
        _stopAfterCurrentSentence = true;
      }
    }
    notifyListeners();
  }

  /// Retries fetching a chapter that failed to load while offline.
  Future<void> retryChapter() async {
    if (_disposed || _waitingChapter < 0) return;
    final target = _waitingChapter;
    _error = null;
    _canRetryChapter = false;
    _waitingForChapter = true;
    _state = ReadAloudState.playing;
    _updateWakelock();
    notifyListeners();
    (onRetryChapter ?? onRequestChapter)(target);
    onChaptersUpdated();
  }

  /// Called by the reader whenever chapter blocks or chapter errors change.
  void onChaptersUpdated() {
    if (_disposed || !_waitingForChapter || _waitingChapter < 0) return;
    final target = _waitingChapter;
    final blocks = blocksOf(target);
    if (blocks != null) {
      _waitingForChapter = false;
      _waitingChapter = -1;
      if (_state == ReadAloudState.playing) {
        unawaited(_beginChapterAt(target));
      }
      return;
    }
    final err = chapterError(target);
    if (err != null) {
      _waitingForChapter = false;
      _error = Errors.readAloudOfflineChapter;
      _canRetryChapter = true;
      _state = ReadAloudState.paused;
      _updateWakelock();
      _flushCurrentLocator();
      notifyListeners();
    }
  }

  /// Called when the reader manually swipes, jumps via Contents/Search, or
  /// scrubs while Read Aloud is active: pauses cleanly so the voice does not
  /// keep reading an unseen page behind the reader's back.
  void onManualNavigation() {
    if (_disposed || _followingView) return;
    if (_state == ReadAloudState.playing) {
      unawaited(pause());
    }
  }

  /// Called when hands-free Auto-advance starts so both modes stay mutually
  /// exclusive.
  void onAutoAdvanceStarted() {
    if (active) unawaited(stop());
  }

  /// Flushes the saved spoken place when the app leaves the foreground, stops
  /// moving the page once the app is out of sight, and brings the page to the
  /// sentence being spoken when the app comes back.
  void onAppLifecycleStateChanged(AppLifecycleState state) {
    if (_disposed) return;
    final wasInBackground = _inBackground;
    _inBackground =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (!active) return;
    if (state != AppLifecycleState.resumed) _flushCurrentLocator();
    // The app comes back into sight through `inactive`, before `resumed`.
    final spoken = _highlight.value;
    if (!wasInBackground || _inBackground || spoken == null) return;
    _followLocator((spoken.wordRange ?? spoken.sentenceRange)?.start);
  }

  /// Tells the system's media controls what is being read and whether it is
  /// playing, when either changed.
  void _reportToSystem() {
    final session = _session;
    final describe = nowReading;
    if (_disposed || session == null || describe == null) return;
    if (!active) {
      if (_reportedItem == null) return;
      _reportedItem = null;
      session.clear();
      return;
    }
    final item = describe(_chapter);
    if (item == _reportedItem && isPlaying == _reportedPlaying) return;
    _reportedItem = item;
    _reportedPlaying = isPlaying;
    session.update(
      item: item,
      playing: isPlaying,
      position: Duration.zero,
      duration: Duration.zero,
    );
  }

  Future<void> _beginChapterAt(int chapter, {BookLocator? fromLocator}) async {
    if (_disposed) return;
    if (chapter < 0 || chapter >= chapterCount()) {
      await _finishBook();
      return;
    }
    _chapter = chapter;
    onRequestChapter(chapter);
    final blocks = blocksOf(chapter);
    if (blocks == null) {
      final err = chapterError(chapter);
      if (err != null) {
        _waitingForChapter = false;
        _waitingChapter = chapter;
        _error = Errors.readAloudOfflineChapter;
        _canRetryChapter = true;
        _state = ReadAloudState.paused;
        _updateWakelock();
        _flushCurrentLocator();
        notifyListeners();
      } else {
        _waitingForChapter = true;
        _waitingChapter = chapter;
        notifyListeners();
      }
      return;
    }

    final plan = _planFor(chapter);
    if (plan == null || plan.isEmpty) {
      if (chapter + 1 < chapterCount()) {
        await _beginChapterAt(chapter + 1);
      } else {
        await _finishBook();
      }
      return;
    }

    final idx = fromLocator == null
        ? 0
        : (plan.sentenceIndexFor(fromLocator) ?? 0);
    _sentenceIndex = idx.clamp(0, plan.sentences.length - 1);
    notifyListeners();
    await _speakCurrentSentence();
  }

  BookSpeechPlan? _planFor(int chapter) {
    final blocks = blocksOf(chapter);
    if (blocks == null) return null;
    final cached = _planCache[chapter];
    if (cached != null) return cached;
    final plan = BookSpeechPlan.fromChapter(chapter, blocks);
    _planCache[chapter] = plan;
    return plan;
  }

  SpokenSentence? get _currentSentence {
    final plan = _planFor(_chapter);
    if (plan == null ||
        _sentenceIndex < 0 ||
        _sentenceIndex >= plan.sentences.length) {
      return null;
    }
    return plan.sentences[_sentenceIndex];
  }

  Future<void> _speakCurrentSentence() async {
    if (_disposed || _state != ReadAloudState.playing) return;
    final sentence = _currentSentence;
    if (sentence == null) {
      await _advanceAfterChapterEnd();
      return;
    }

    final seq = ++_speakSeq;
    // Sentence highlight lights up immediately; wordRange starts null so
    // devices without word-boundary events see steady sentence highlighting.
    _highlight.value = BookReadAloudHighlight(sentenceRange: sentence.range);
    _followLocator(sentence.range.start);

    // Preload next chapter when nearing the end of the current one.
    final plan = _planFor(_chapter);
    if (plan != null &&
        _sentenceIndex + 2 >= plan.sentences.length &&
        _chapter + 1 < chapterCount()) {
      onRequestChapter(_chapter + 1);
    }

    if (!_skipPausesInTests && sentence.pauseBeforeMs > 0) {
      await _waitNaturalPause(Duration(milliseconds: sentence.pauseBeforeMs));
      if (_disposed || seq != _speakSeq || _state != ReadAloudState.playing) {
        return;
      }
    }

    await _engine.speak(
      sentence.spokenText,
      speed: _speed,
      voice: _selectedVoice,
    );
  }

  void _onWordBoundary(ReadAloudWordBoundary boundary) {
    if (_disposed || _state != ReadAloudState.playing) return;
    if (_samplingVoiceId != null) return;
    final sentence = _currentSentence;
    if (sentence == null) return;
    final wordRange = sentence.mapWordRange(boundary.start, boundary.end);
    if (wordRange == null) return;
    _highlight.value = BookReadAloudHighlight(
      sentenceRange: sentence.range,
      wordRange: wordRange,
    );
    _followLocator(wordRange.start);
  }

  void _onUtteranceCompleted() {
    if (_disposed) return;
    if (_samplingVoiceId != null) {
      _samplingVoiceId = null;
      notifyListeners();
      return;
    }
    if (_state != ReadAloudState.playing) return;
    unawaited(_advanceAfterSentence());
  }

  Future<void> _advanceAfterSentence() async {
    final finished = _currentSentence;
    if (finished != null) {
      onSaveLocator(finished.range.start, flushNow: false);
    }

    if (_stopAfterCurrentSentence) {
      _stopAfterCurrentSentence = false;
      await pause();
      return;
    }

    final plan = _planFor(_chapter);
    if (plan != null && _sentenceIndex + 1 < plan.sentences.length) {
      final seq = _speakSeq;
      if (!_skipPausesInTests &&
          finished != null &&
          finished.pauseAfterMs > 0) {
        await _waitNaturalPause(Duration(milliseconds: finished.pauseAfterMs));
        if (_disposed || seq != _speakSeq || _state != ReadAloudState.playing) {
          return;
        }
      }
      _sentenceIndex++;
      notifyListeners();
      await _speakCurrentSentence();
      return;
    }

    await _advanceAfterChapterEnd();
  }

  Future<void> _advanceAfterChapterEnd() async {
    if (_sleepAtChapterEnd) {
      _sleepAtChapterEnd = false;
      await pause();
      return;
    }
    if (_chapter + 1 >= chapterCount()) {
      await _finishBook();
      return;
    }
    final seq = _speakSeq;
    if (!_skipPausesInTests) {
      await _waitNaturalPause(ReadAloudConfig.chapterBoundaryPause);
      if (_disposed || seq != _speakSeq || _state != ReadAloudState.playing) {
        return;
      }
    }
    await _beginChapterAt(_chapter + 1);
  }

  Future<void> _finishBook() async {
    final finished = _currentSentence;
    if (finished != null) {
      onSaveLocator(finished.range.end, flushNow: true);
    }
    await stop();
    onReachedEnd?.call();
  }

  void _onEngineError(Object error) {
    if (_disposed) return;
    debugPrint('[read_aloud_controller] speech error: $error');
    if (_samplingVoiceId != null) {
      _samplingVoiceId = null;
      notifyListeners();
      return;
    }
    if (_state != ReadAloudState.playing) return;
    _cancelBetweenTimer();
    _error = Errors.readAloudFailed;
    _canRetryChapter = false;
    _state = ReadAloudState.paused;
    _updateWakelock();
    _flushCurrentLocator();
    notifyListeners();
  }

  void _onAudioInterruption() {
    if (_disposed) return;
    if (_state == ReadAloudState.playing) {
      unawaited(pause());
    }
  }

  void _onMusicChanged() {
    if (_disposed) return;
    if (_state == ReadAloudState.playing && _isMusicPlaying()) {
      unawaited(pause());
    }
  }

  Future<void> _waitNaturalPause(Duration duration) {
    _cancelBetweenTimer();
    final completer = Completer<void>();
    _pauseBetweenTimer = Timer(duration, () {
      _pauseBetweenTimer = null;
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  void _cancelBetweenTimer() {
    _pauseBetweenTimer?.cancel();
    _pauseBetweenTimer = null;
  }

  /// Moves the page to [locator], unless the app is out of sight: a page
  /// turned behind a locked screen animates for nobody, and the page catches
  /// up when the app comes back.
  void _followLocator(BookLocator? locator) {
    if (locator == null || _inBackground) return;
    _followingView = true;
    try {
      onFollowLocator(locator);
    } finally {
      _followingView = false;
    }
  }

  void _flushCurrentLocator() {
    final sentence = _currentSentence;
    if (sentence == null) return;
    onSaveLocator(sentence.range.start, flushNow: true);
  }

  void _updateWakelock() =>
      onWakelockChanged?.call(_state == ReadAloudState.playing);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelBetweenTimer();
    _cancelSleepTimerInternal();
    _speakSeq++;
    removeListener(_reportToSystem);
    if (_reportedItem != null) _session?.clear();
    _musicListenable?.removeListener(_onMusicChanged);
    _stopYielding();
    unawaited(_wordSub.cancel());
    unawaited(_completionSub.cancel());
    unawaited(_errorSub.cancel());
    unawaited(_noisySub.cancel());
    unawaited(_interruptionSub.cancel());
    onWakelockChanged?.call(false);
    unawaited(_audioSession.setActive(false));
    _audioSession.dispose();
    _engine.dispose();
    _highlight.dispose();
    super.dispose();
  }
}
