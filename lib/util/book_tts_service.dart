import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:shared_preferences/shared_preferences.dart';
import 'book_storage_service.dart';
import 'screen_wake_helper.dart';
import 'text_encoding_helper.dart';

enum BookTtsState { idle, playing, paused }

/// Text chunk for safe, segmented TTS playback of long text.
/// Android's TextToSpeech limits a single input to at most 4000 characters.
class TtsChunk {
  final String text;
  final int startOffset;
  final int endOffset;

  const TtsChunk({
    required this.text,
    required this.startOffset,
    required this.endOffset,
  });
}

/// Supported TTS language (Finnish, English, Swedish, German, French, Spanish, Italian, and Automatic).
class TtsLanguage {
  final String code; // e.g. 'auto', 'fi-FI', 'en-US', 'sv-SE', 'de-DE', 'fr-FR', 'es-ES', 'it-IT'
  final String name; // e.g. 'Suomi', 'Englanti (English)'
  final String flag; // e.g. '🇫🇮', '🇬🇧'

  const TtsLanguage({required this.code, required this.name, required this.flag});
}

const List<TtsLanguage> tuetutTtsKielet = [
  TtsLanguage(code: 'auto', name: 'Automaattinen tunnistus (suositus)', flag: '🌐'),
  TtsLanguage(code: 'fi-FI', name: 'Suomi', flag: '🇫🇮'),
  TtsLanguage(code: 'en-US', name: 'Englanti (English)', flag: '🇬🇧'),
  TtsLanguage(code: 'sv-SE', name: 'Ruotsi (Svenska)', flag: '🇸🇪'),
  TtsLanguage(code: 'de-DE', name: 'Saksa (Deutsch)', flag: '🇩🇪'),
  TtsLanguage(code: 'fr-FR', name: 'Ranska (Français)', flag: '🇫🇷'),
  TtsLanguage(code: 'es-ES', name: 'Espanja (Español)', flag: '🇪🇸'),
  TtsLanguage(code: 'it-IT', name: 'Italia (Italiano)', flag: '🇮🇹'),
];

/// Smart speech service for reading e-books aloud (TTS).
/// Supports automatic language detection (Finnish, English, Swedish, German, French, Spanish, Italian),
/// table and image detection, pause/resume state management (resumes from the start of the sentence),
/// speech rate adjustment, reading position persistence, and word-level progress tracking.
class BookTtsService {
  static const MethodChannel _ttsSettingsChannel =
      MethodChannel('com.metait.fepubreader/tts_settings');
  static const MethodChannel _ttsMediaChannel =
      MethodChannel('com.metait.fepubreader/tts_media');
  static bool _mediaHandlerRegistered = false;

  static BookTtsService? _activeInstance;
  static FlutterTts? _sharedFlutterTts;
  static bool _sharedHandlersRegistered = false;
  static List<Map<String, String>>? _cachedVoices;
  static DateTime? _ignoreCancelUntil;

  /// All BookTtsService instances (including views 1 and 2 in dual-view mode) share
  /// ONE FlutterTts instance. FlutterTts registers the MethodChannel('flutter_tts')
  /// listener only in its constructor, so creating a second FlutterTts() would overwrite
  /// the channel and lose all speak.onStart / speak.onProgress / speak.onComplete events.
  static FlutterTts get _sharedTts {
    if (_sharedFlutterTts == null) {
      _sharedFlutterTts = FlutterTts();
      _registerSharedHandlers();
    } else if (!_sharedHandlersRegistered) {
      _registerSharedHandlers();
    }
    return _sharedFlutterTts!;
  }

  /// Clears cached device TTS voices (called e.g. when returning from Android TTS settings).
  static void clearVoiceCache() {
    _cachedVoices = null;
  }

  /// Clears the missing language pack notification memory for this instance.
  void clearMissingLanguageAlerts() {
    _notifiedMissingLanguages.clear();
  }

  BookTtsService({
    this.storageKeySuffix = '',
    this.onWordSpoken,
    this.onProgressRatio,
    this.onPageFinished,
    this.onError,
    this.onMissingLanguagePack,
    this.onSleepTimerTriggered,
  }) {
    _activeInstance ??= this;
    _initFuture = _initTts();
    _registerMediaHandler();
    stateNotifier.addListener(_updateMediaSession);
    speechRateNotifier.addListener(_onGlobalSpeechRateChanged);
  }

  /// Optional storage key suffix (e.g. 'view2' for the lower TTS instance in dual-view mode).
  final String storageKeySuffix;

  FlutterTts get _flutterTts => _sharedTts;
  final ValueNotifier<BookTtsState> stateNotifier = ValueNotifier(BookTtsState.idle);
  final ValueNotifier<String> currentWordNotifier = ValueNotifier('');
  final ValueNotifier<double> progressNotifier = ValueNotifier(0.0);
  final ValueNotifier<Duration?> sleepTimerRemainingNotifier = ValueNotifier(null);
  final ValueNotifier<bool> sleepAtEndOfChapterNotifier = ValueNotifier(false);

  /// Global speech rate state (0.2 .. 1.0, where 0.5 = 1.0x normal speed on Android).
  static const String _speechRatePrefKey = 'tts_speech_rate_global';
  static final ValueNotifier<double> speechRateNotifier = ValueNotifier<double>(0.5);
  static bool _speechRateLoaded = false;

  /// Keep screen on during TTS speech (prevents automatic screen timeout).
  static const String _keepScreenOnPrefKey = 'tts_keep_screen_on';
  static final ValueNotifier<bool> keepScreenOnNotifier = ValueNotifier<bool>(true);
  static bool _keepScreenOnLoaded = false;
  static bool _screenWakeActive = false;

  late final Future<void> _initFuture;
  bool _isInitialized = false;
  bool _isDisposed = false;
  bool _intentionalStop = false;
  bool _speechConfirmedStarted = false;
  bool _fallbackRetriedForChunk = false;
  int _playRequestId = 0;
  Timer? _startWatchdogTimer;
  Timer? _sleepTimer;

  // Callbacks to the UI
  final void Function(String word, int startOffset, int endOffset)? onWordSpoken;
  final void Function(double ratio, String word)? onProgressRatio;
  final VoidCallback? onPageFinished;
  final void Function(String message)? onError;
  final void Function(String languageCode, String languageName)? onMissingLanguagePack;
  final VoidCallback? onSleepTimerTriggered;

  final Set<String> _notifiedMissingLanguages = {};

  String _currentFullText = '';
  List<TtsChunk> _chunks = [];
  int _currentChunkIndex = 0;
  int _currentChunkSubOffset = 0;
  int _currentWordStart = 0;
  int _currentWordEnd = 0;
  double _currentProgressRatio = 0.0;
  String _currentBookPath = '';
  int _currentPageNumber = 1;
  int _lastStoppedPageNumber = 0;

  // Language management
  String _selectedLanguageCode = 'auto'; // user selection ('auto' or language code)
  String _activeLanguageCode = 'fi-FI';   // language currently set on the TTS engine

  BookTtsState get state => stateNotifier.value;
  bool get isSpeechActive => state != BookTtsState.idle;
  bool get isPlaying => state == BookTtsState.playing;
  bool get isPaused => state == BookTtsState.paused;
  String get currentWord => currentWordNotifier.value;
  int get currentWordStart => _currentWordStart;
  int get currentWordEnd => _currentWordEnd;
  double get currentProgressRatio => _currentProgressRatio;
  String get currentFullText => _currentFullText;
  int get currentPageNumber => _currentPageNumber;
  int get lastStoppedPageNumber => _lastStoppedPageNumber;
  void clearLastStoppedPage() {
    _lastStoppedPageNumber = 0;
  }
  String get selectedLanguageCode => _selectedLanguageCode;
  String get activeLanguageCode => _activeLanguageCode;

  String get aktiivinenKieliNimi {
    final match = tuetutTtsKielet.firstWhere(
      (l) => l.code == _activeLanguageCode,
      orElse: () => TtsLanguage(code: _activeLanguageCode, name: _activeLanguageCode, flag: '🗣️'),
    );
    return '${match.flag} ${match.name}';
  }

  static String _hashPath(String path, {String suffix = ''}) {
    final canonical = BookStorageService.normalizeIdentifier(path);
    final raw = suffix.isEmpty ? canonical : '$canonical::$suffix';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 32);
  }

  /// Loads the saved speech rate (default 0.5 = 1.0x normal).
  static Future<double> loadSpeechRate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final tallennettu = prefs.getDouble(_speechRatePrefKey);
      if (tallennettu != null) {
        final clamped = tallennettu.clamp(0.2, 1.0);
        speechRateNotifier.value = clamped;
        _speechRateLoaded = true;
        return clamped;
      }
    } catch (_) {}
    _speechRateLoaded = true;
    return speechRateNotifier.value;
  }

  /// Saves a new speech rate (0.2 .. 1.0). Takes effect on the next TTS utterance.
  static Future<void> setSpeechRate(double uusiNopeus) async {
    final clamped = uusiNopeus.clamp(0.2, 1.0);
    speechRateNotifier.value = clamped;
    _speechRateLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_speechRatePrefKey, clamped);
    } catch (_) {}
  }

  /// Formats the speech rate (0.2..1.0) as a readable multiplier (e.g. "1.0x (100%)").
  static String formatSpeechRate(double rate) {
    final kerroin = rate * 2.0;
    final prosentti = (rate * 200).round();
    return '${kerroin.toStringAsFixed(1)}x ($prosentti%)';
  }

  void _onGlobalSpeechRateChanged() {
    if (_isInitialized) {
      _flutterTts.setSpeechRate(speechRateNotifier.value);
    }
  }

  static void _registerMediaHandler() {
    if (_mediaHandlerRegistered) return;
    _mediaHandlerRegistered = true;
    try {
      _ttsMediaChannel.setMethodCallHandler((call) async {
        if (call.method != 'mediaCommand') return;
        final active = _activeInstance;
        if (active == null || active._isDisposed) return;
        final cmd = call.arguments?.toString() ?? '';
        switch (cmd) {
          case 'play':
            if (active.isPaused) {
              await active.resume();
            }
            break;
          case 'pause':
            if (active.isPlaying) {
              await active.pause();
            }
            break;
          case 'stop':
            await active.stop();
            break;
          case 'next':
            await active.jumpWords(3);
            break;
          case 'prev':
            await active.jumpWords(-3);
            break;
        }
      });
    } catch (_) {}
  }

  static Future<void> loadKeepScreenOn() async {
    if (_keepScreenOnLoaded) return;
    _keepScreenOnLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      keepScreenOnNotifier.value = prefs.getBool(_keepScreenOnPrefKey) ?? true;
    } catch (_) {}
  }

  static Future<void> setKeepScreenOn(bool paalla) async {
    _keepScreenOnLoaded = true;
    keepScreenOnNotifier.value = paalla;
    _updateKeepScreenOn();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keepScreenOnPrefKey, paalla);
    } catch (_) {}
  }

  static void _updateKeepScreenOn() {
    final active = _activeInstance;
    final bool shouldKeepOn = keepScreenOnNotifier.value &&
        active != null &&
        !active._isDisposed &&
        active.state == BookTtsState.playing;
    if (shouldKeepOn != _screenWakeActive) {
      _screenWakeActive = shouldKeepOn;
      ScreenWakeHelper.setKeepScreenOn(shouldKeepOn);
    }
  }

  void _updateMediaSession() {
    _updateKeepScreenOn();
    if (!Platform.isAndroid || _isDisposed) return;
    final stateName = state == BookTtsState.playing
        ? 'playing'
        : (state == BookTtsState.paused ? 'paused' : 'idle');
    final title = _currentBookPath.isNotEmpty
        ? BookStorageService.extractFileName(_currentBookPath)
        : 'fepubreader';
    try {
      _ttsMediaChannel
          .invokeMethod('updateMediaState', {'state': stateName, 'title': title})
          .then((_) {}, onError: (_) {});
    } catch (_) {}
  }

  /// Sets a sleep timer (e.g. 15 / 30 / 45 / 60 min). When time expires,
  /// speech pauses and the reading position is saved automatically.
  void setSleepTimer(Duration? kesto) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isDisposed) return;
    sleepAtEndOfChapterNotifier.value = false;
    if (kesto == null || kesto.inSeconds <= 0) {
      sleepTimerRemainingNotifier.value = null;
      return;
    }
    sleepTimerRemainingNotifier.value = kesto;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) async {
      if (_isDisposed) {
        timer.cancel();
        return;
      }
      final current = sleepTimerRemainingNotifier.value;
      if (current == null || current.inSeconds <= 1) {
        timer.cancel();
        _sleepTimer = null;
        sleepTimerRemainingNotifier.value = null;
        if (isPlaying) {
          await pause();
        } else if (isSpeechActive) {
          await saveState();
        }
        onSleepTimerTriggered?.call();
      } else {
        sleepTimerRemainingNotifier.value = Duration(seconds: current.inSeconds - 1);
      }
    });
  }

  /// Sets the sleep timer to pause at the end of the current chapter/page.
  void setSleepAtEndOfChapter(bool paalla) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isDisposed) return;
    sleepTimerRemainingNotifier.value = null;
    sleepAtEndOfChapterNotifier.value = paalla;
  }

  /// Cancels the active sleep timer.
  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isDisposed) return;
    sleepTimerRemainingNotifier.value = null;
    sleepAtEndOfChapterNotifier.value = false;
  }

  static String formatSleepTimer(Duration d) {
    final int mins = d.inMinutes;
    final int secs = d.inSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  /// Finds the starting offset of the selected text snippet ("Read from here")
  /// in the prepared speech text closest to [vihjeRatio].
  static int findSelectedTextOffset(
    String kokoPuheTeksti,
    String valittuTeksti, {
    double vihjeRatio = 0.0,
  }) {
    if (kokoPuheTeksti.trim().isEmpty || valittuTeksti.trim().isEmpty) return 0;

    final cleanedSelection = valittuTeksti
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleanedSelection.isEmpty) return 0;

    final words = cleanedSelection
        .split(RegExp(r'\s+'))
        .map((w) => w.replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), ''))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return 0;

    final List<String> hakuphraset = [
      if (words.length >= 4) words.take(4).join(' '),
      if (words.length >= 2) words.take(2).join(' '),
      words.first,
    ];

    final lowerFull = kokoPuheTeksti.toLowerCase();
    for (final phrase in hakuphraset) {
      final needle = phrase.toLowerCase();
      final matches = <int>[];
      int pos = 0;
      while (true) {
        final idx = lowerFull.indexOf(needle, pos);
        if (idx == -1) break;
        matches.add(idx);
        pos = idx + needle.length;
      }
      if (matches.isNotEmpty) {
        int best = matches.first;
        double bestDiff = 999.0;
        for (final m in matches) {
          final ratio = m / kokoPuheTeksti.length;
          final diff = (ratio - vihjeRatio.clamp(0.0, 1.0)).abs();
          if (diff < bestDiff) {
            bestDiff = diff;
            best = m;
          }
        }
        return findPausedWordStart(kokoPuheTeksti, best);
      }
    }
    return 0;
  }

  Future<void> _notifyPageFinished() async {
    if (_isDisposed) return;
    if (sleepAtEndOfChapterNotifier.value) {
      sleepAtEndOfChapterNotifier.value = false;
      stateNotifier.value = BookTtsState.paused;
      await saveState();
      onSleepTimerTriggered?.call();
      return;
    }
    stateNotifier.value = BookTtsState.idle;
    currentWordNotifier.value = '';
    onPageFinished?.call();
  }

  /// Finds the exact start of the paused word ([sananAlkuOffset]) in the text.
  static int findPausedWordStart(String teksti, int sananAlkuOffset) {
    if (teksti.isEmpty || sananAlkuOffset <= 0) return 0;
    if (sananAlkuOffset >= teksti.length) return 0;

    final RegExp valimerkkiTaiVali = RegExp(r'[\s.!?\n,;:\-\u2013\u2014]');

    int sananAlku = sananAlkuOffset;
    while (sananAlku < teksti.length && RegExp(r'\s').hasMatch(teksti[sananAlku])) {
      sananAlku++;
    }
    if (sananAlku >= teksti.length) {
      sananAlku = sananAlkuOffset;
    }
    while (sananAlku > 0 && !valimerkkiTaiVali.hasMatch(teksti[sananAlku - 1])) {
      sananAlku--;
    }

    return sananAlku.clamp(0, teksti.length);
  }

  /// Computes the new word position (start, end, word) when jumping [sanamaara] words
  /// backward (e.g. -3) or forward (e.g. +3) from [nykyinenOffset].
  static ({int start, int end, String word})? computeWordJump(
    String teksti,
    int nykyinenOffset,
    int sanamaara,
  ) {
    if (teksti.trim().isEmpty) return null;

    final wordRegex = RegExp(r'[\p{L}\p{N}]+', unicode: true);
    final matches = wordRegex.allMatches(teksti).toList();
    if (matches.isEmpty) return null;

    final int clampedOffset = nykyinenOffset.clamp(0, teksti.length);

    // Find the word index matching or following the current offset
    int currentIdx = 0;
    for (int i = 0; i < matches.length; i++) {
      final m = matches[i];
      if (clampedOffset >= m.start && clampedOffset <= m.end) {
        currentIdx = i;
        break;
      }
      if (m.start > clampedOffset) {
        currentIdx = i;
        break;
      }
      currentIdx = i;
    }

    final int targetIdx = (currentIdx + sanamaara).clamp(0, matches.length - 1);
    final Match targetMatch = matches[targetIdx];

    return (
      start: targetMatch.start,
      end: targetMatch.end,
      word: targetMatch.group(0) ?? '',
    );
  }

  /// Finds the start of the sentence containing [sananAlkuOffset].
  /// If no sentence start is found within a reasonable distance, returns the paused word start.
  static int findSentenceOrWordStart(
    String teksti,
    int sananAlkuOffset, {
    int maxEtsintaMatka = 350,
  }) {
    if (teksti.isEmpty || sananAlkuOffset <= 0) return 0;
    if (sananAlkuOffset >= teksti.length) return 0;

    final RegExp valimerkkiTaiVali = RegExp(r'[\s.!?\n,;:\-\u2013\u2014]');

    // 1. Ensure we are at the beginning of the paused word
    int sananAlku = sananAlkuOffset;
    while (sananAlku < teksti.length && RegExp(r'\s').hasMatch(teksti[sananAlku])) {
      sananAlku++;
    }
    if (sananAlku >= teksti.length) {
      sananAlku = sananAlkuOffset;
    }
    while (sananAlku > 0 && !valimerkkiTaiVali.hasMatch(teksti[sananAlku - 1])) {
      sananAlku--;
    }

    if (sananAlku <= 0) return 0;

    // 2. Search backward for the previous sentence-ending character (., !, ?, \n)
    final int alaraja = (sananAlku - maxEtsintaMatka) > 0 ? (sananAlku - maxEtsintaMatka) : 0;
    int lauseRaja = -1;

    for (int i = sananAlku - 1; i >= alaraja; i--) {
      final String c = teksti[i];
      if (c == '.' || c == '!' || c == '?' || c == '\n') {
        lauseRaja = i;
        break;
      }
    }

    int ehdokasAlku = -1;
    if (lauseRaja != -1) {
      ehdokasAlku = lauseRaja + 1;
    } else if (alaraja == 0) {
      // We are in the first sentence and distance to start is <= maxEtsintaMatka
      ehdokasAlku = 0;
    }

    if (ehdokasAlku != -1) {
      // Advance to the start of the first actual word in the sentence (skip whitespace and punctuation)
      while (ehdokasAlku < sananAlku && valimerkkiTaiVali.hasMatch(teksti[ehdokasAlku])) {
        ehdokasAlku++;
      }
      if (ehdokasAlku >= 0 && ehdokasAlku <= sananAlku) {
        return ehdokasAlku;
      }
    }

    // If no sentence start was found, start directly at the paused word
    return sananAlku;
  }

  /// Detects the text language based on natural stop-word frequency.
  /// Supports Finnish, English, Swedish, German, French, Spanish, and Italian.
  static String detectTextLanguage(String teksti) {
    if (teksti.trim().isEmpty) return 'fi-FI';

    // Take the first 200 words for analysis
    final sanat = teksti
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\s]', unicode: true), ' ')
        .split(RegExp(r'\s+'))
        .where((s) => s.length >= 2)
        .take(200)
        .toList();

    if (sanat.isEmpty) return 'fi-FI';

    int fiPisteet = 0;
    int enPisteet = 0;
    int svPisteet = 0;
    int dePisteet = 0;
    int frPisteet = 0;
    int esPisteet = 0;
    int itPisteet = 0;

    const fiStop = {'ja', 'on', 'ei', 'että', 'hän', 'oli', 'mutta', 'niin', 'kuin', 'joka', 'se', 'ovat', 'myös', 'vain', 'hänellä', 'tämä', 'kun', 'tai', 'jo', 'sitten'};
    const enStop = {
      'the', 'and', 'of', 'to', 'in', 'is', 'that', 'was', 'for', 'it', 'with',
      'as', 'his', 'on', 'be', 'at', 'by', 'this', 'had', 'not', 'are', 'from',
      'you', 'they', 'were', 'been', 'have', 'which', 'their', 'would', 'there',
      'she', 'he', 'but', 'what', 'all', 'when', 'one', 'can', 'her', 'out',
    };
    const svStop = {'och', 'det', 'att', 'i', 'en', 'jag', 'hon', 'han', 'på', 'som', 'inte', 'med', 'var', 'ett', 'om', 'men', 'av', 'de', 'den', 'här'};
    const deStop = {'und', 'der', 'die', 'das', 'ist', 'in', 'nicht', 'ein', 'eine', 'mit', 'den', 'dem', 'zu', 'sie', 'es', 'ich', 'auf', 'so', 'aber', 'von'};
    const frStop = {'le', 'la', 'les', 'et', 'de', 'des', 'un', 'une', 'est', 'dans', 'que', 'qui', 'en', 'du', 'pour', 'avec', 'ce', 'pas', 'sur', 'au'};
    const esStop = {'el', 'la', 'los', 'las', 'de', 'en', 'y', 'a', 'que', 'un', 'una', 'es', 'por', 'con', 'no', 'para', 'su', 'al', 'lo', 'como'};
    const itStop = {'il', 'la', 'lo', 'i', 'gli', 'le', 'di', 'che', 'e', 'in', 'un', 'una', 'per', 'con', 'non', 'sono', 'da', 'ma', 'questo', 'come'};

    for (final s in sanat) {
      if (fiStop.contains(s)) fiPisteet++;
      if (enStop.contains(s)) enPisteet++;
      if (svStop.contains(s)) svPisteet++;
      if (deStop.contains(s)) dePisteet++;
      if (frStop.contains(s)) frPisteet++;
      if (esStop.contains(s)) esPisteet++;
      if (itStop.contains(s)) itPisteet++;
    }

    final pisteet = {
      'fi-FI': fiPisteet,
      'en-US': enPisteet,
      'sv-SE': svPisteet,
      'de-DE': dePisteet,
      'fr-FR': frPisteet,
      'es-ES': esPisteet,
      'it-IT': itPisteet,
    };

    final paras = pisteet.entries.reduce((a, b) => a.value >= b.value ? a : b);
    return paras.value > 0 ? paras.key : 'fi-FI';
  }

  /// Splits long text into smaller, natural sentence/paragraph chunks (up to ~1500 characters).
  /// This prevents exceeding Android TextToSpeech's 4000-character limit and silent failures.
  static List<TtsChunk> splitTextIntoChunks(String fullText, {int maxChunkLength = 1500}) {
    if (fullText.trim().isEmpty) return [];
    if (fullText.length <= maxChunkLength) {
      return [TtsChunk(text: fullText, startOffset: 0, endOffset: fullText.length)];
    }

    final List<TtsChunk> chunks = [];
    int start = 0;

    while (start < fullText.length) {
      int end = (start + maxChunkLength < fullText.length)
          ? start + maxChunkLength
          : fullText.length;

      if (end < fullText.length) {
        // Look for a sentence boundary: period, exclamation mark, question mark, or newline
        int splitIndex = -1;
        for (int i = end; i > start + (maxChunkLength ~/ 2); i--) {
          final c = fullText[i - 1];
          if (c == '.' || c == '!' || c == '?' || c == '\n') {
            splitIndex = i;
            break;
          }
        }

        // If no sentence boundary is found, look for a comma, semicolon, or space
        if (splitIndex == -1) {
          for (int i = end; i > start + (maxChunkLength ~/ 3); i--) {
            final c = fullText[i - 1];
            if (c == ',' || c == ';' || c == ' ') {
              splitIndex = i;
              break;
            }
          }
        }

        if (splitIndex != -1) {
          end = splitIndex;
        }
      }

      final chunkText = fullText.substring(start, end);
      chunks.add(TtsChunk(
        text: chunkText,
        startOffset: start,
        endOffset: end,
      ));
      start = end;
      // Skip leading spaces from the next chunk
      while (start < fullText.length && fullText[start] == ' ') {
        start++;
      }
    }

    return chunks;
  }

  /// Returns the user's preferred voice name for the given locale (e.g. 'en-us'), if set.
  static Future<String?> getPreferredVoice(String targetLocale) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'tts_pref_voice_${targetLocale.replaceAll('_', '-').toLowerCase()}';
      final saved = prefs.getString(key);
      return (saved != null && saved.trim().isNotEmpty) ? saved.trim() : null;
    } catch (_) {
      return null;
    }
  }

  /// Saves the user's preferred voice name for the given locale (null = automatic).
  static Future<void> setPreferredVoice(String targetLocale, String? voiceName) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'tts_pref_voice_${targetLocale.replaceAll('_', '-').toLowerCase()}';
      if (voiceName == null || voiceName.trim().isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, voiceName.trim());
      }
    } catch (_) {}
  }

  /// Returns all installed voices for the given language family (offline voices first).
  static List<Map<String, String>> filterInstalledVoicesForLocale(
    List<Map<String, String>> voices,
    String targetLocale,
  ) {
    if (voices.isEmpty) return const [];
    final String normTarget = targetLocale.replaceAll('_', '-').toLowerCase();
    final String targetLang = normTarget.split('-').first;

    bool onAsentamaton(Map<String, String> v) {
      final features = (v['features'] ?? '').toLowerCase();
      return features.contains('notinstalled') || features.contains('not_installed');
    }

    bool onOffline(Map<String, String> v) {
      final netReq = (v['network_required'] ?? '0').trim().toLowerCase();
      return netReq != '1' && netReq != 'true';
    }

    String normVoiceLocale(Map<String, String> v) {
      return (v['locale'] ?? '').replaceAll('_', '-').toLowerCase();
    }

    final matching = voices.where((v) {
      if (onAsentamaton(v)) return false;
      final loc = normVoiceLocale(v);
      return loc == normTarget || loc == targetLang || loc.startsWith('$targetLang-');
    }).toList();

    matching.sort((a, b) {
      final aExact = normVoiceLocale(a) == normTarget ? 0 : 1;
      final bExact = normVoiceLocale(b) == normTarget ? 0 : 1;
      if (aExact != bExact) return aExact.compareTo(bExact);
      final aOff = onOffline(a) ? 0 : 1;
      final bOff = onOffline(b) ? 0 : 1;
      if (aOff != bOff) return aOff.compareTo(bOff);
      return (a['name'] ?? '').compareTo(b['name'] ?? '');
    });
    return matching;
  }

  /// Selects the most reliable local (offline) voice from the provided Android/iOS TTS voices
  /// for the target locale (e.g. 'en-US' -> local 'en-US' or fallback local 'en-GB').
  /// Avoids the common Android bug where an uninstalled or network voice is accepted by setLanguage()
  /// but silently fails a few seconds later during speak().
  static Map<String, String>? selectBestLocalVoice(
    List<Map<String, String>> voices,
    String targetLocale, {
    String? preferredVoiceName,
  }) {
    if (voices.isEmpty) return null;

    final String normTarget = targetLocale.replaceAll('_', '-').toLowerCase();
    final String targetLang = normTarget.split('-').first;

    bool onAsentamaton(Map<String, String> v) {
      final features = (v['features'] ?? '').toLowerCase();
      return features.contains('notinstalled') || features.contains('not_installed');
    }

    bool onOffline(Map<String, String> v) {
      final netReq = (v['network_required'] ?? '0').trim().toLowerCase();
      return netReq != '1' && netReq != 'true';
    }

    String normVoiceLocale(Map<String, String> v) {
      return (v['locale'] ?? '').replaceAll('_', '-').toLowerCase();
    }

    // Filter out voices that are explicitly not installed
    final asennetut = voices.where((v) => !onAsentamaton(v)).toList();
    if (asennetut.isEmpty) return null;

    // 0. User-selected installed preferred voice
    if (preferredVoiceName != null && preferredVoiceName.isNotEmpty) {
      for (final v in asennetut) {
        if ((v['name'] ?? '') == preferredVoiceName) {
          return v;
        }
      }
    }

    // 1. Exact locale + offline voice
    for (final v in asennetut) {
      if (normVoiceLocale(v) == normTarget && onOffline(v)) {
        return v;
      }
    }

    // 2. Same language (e.g. en-GB, en-AU) offline voice
    for (final v in asennetut) {
      final loc = normVoiceLocale(v);
      if ((loc == targetLang || loc.startsWith('$targetLang-')) && onOffline(v)) {
        return v;
      }
    }

    // 3. Exact locale (even network voice, if no offline voice is available)
    for (final v in asennetut) {
      if (normVoiceLocale(v) == normTarget) {
        return v;
      }
    }

    // 4. Any installed voice for the same language
    for (final v in asennetut) {
      final loc = normVoiceLocale(v);
      if (loc == targetLang || loc.startsWith('$targetLang-')) {
        return v;
      }
    }

    return null;
  }

  /// Returns true if a locally installed offline voice exists for the given locale
  /// (e.g. 'en-US' or a same-language variant like 'en-GB').
  static bool isLocalVoiceInstalled(
    List<Map<String, String>> voices,
    String targetLocale,
  ) {
    final paras = selectBestLocalVoice(voices, targetLocale);
    if (paras == null) return false;
    final netReq = (paras['network_required'] ?? '0').trim().toLowerCase();
    return netReq != '1' && netReq != 'true';
  }

  /// Opens Android's official TTS voice data installation screen (ACTION_INSTALL_TTS_DATA).
  /// Clears the voice cache so newly downloaded voices are recognized immediately on return.
  static Future<bool> openTtsVoiceInstall({BuildContext? context}) async {
    _cachedVoices = null;
    if (!Platform.isAndroid) return false;
    if (context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Valitse kieli ja lataa haluamasi ääni. Palaa sitten lukijaan puhelimen Takaisin-painikkeella.',
          ),
          duration: Duration(seconds: 5),
        ),
      );
    }
    try {
      final ok = await _ttsSettingsChannel.invokeMethod<bool>('openInstallTtsData');
      return ok == true;
    } catch (e) {
      debugPrint('Failed to open TTS voice installation: $e');
      return false;
    }
  }

  /// Opens Android's TTS settings (TTS_SETTINGS), where the user can download voices,
  /// switch the speech engine, and remove unused voice packs.
  static Future<bool> openTtsSettings({BuildContext? context}) async {
    _cachedVoices = null;
    if (!Platform.isAndroid) return false;
    if (context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Muokkaa puhemoottorin äänipaketteja ja palaa lukijaan Takaisin-painikkeella.',
          ),
          duration: Duration(seconds: 4),
        ),
      );
    }
    try {
      final ok = await _ttsSettingsChannel.invokeMethod<bool>('openTtsSettings');
      return ok == true;
    } catch (e) {
      debugPrint('Failed to open TTS settings: $e');
      return false;
    }
  }

  /// Returns a user-friendly display name for a language code (e.g. 'en-US' -> '🇬🇧 Englanti (English)').
  static String getLanguageDisplayName(String code) {
    final match = tuetutTtsKielet.firstWhere(
      (l) => l.code.toLowerCase() == code.toLowerCase(),
      orElse: () => TtsLanguage(code: code, name: code, flag: '🗣️'),
    );
    return '${match.flag} ${match.name}';
  }

  /// Checks the local offline voice pack installation status for each supported language.
  /// Always uses the shared [_sharedTts] instance and never creates a new FlutterTts().
  static Future<Map<String, bool>> checkInstalledLanguages({bool pakotaPaivitys = false}) async {
    final tulokset = <String, bool>{};
    if (!Platform.isAndroid) return tulokset;

    try {
      final tts = _sharedTts;
      List<Map<String, String>> parsed =
          (!pakotaPaivitys && _cachedVoices != null && _cachedVoices!.isNotEmpty)
              ? _cachedVoices!
              : <Map<String, String>>[];

      if (parsed.isEmpty) {
        final raw = await tts
            .getVoices
            .timeout(const Duration(milliseconds: 2500), onTimeout: () => null);
        if (raw is List) {
          parsed = <Map<String, String>>[];
          for (final item in raw) {
            if (item is Map) {
              parsed.add(item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')));
            }
          }
          if (parsed.isNotEmpty) {
            _cachedVoices = parsed;
          }
        }
      }

      for (final kieli in tuetutTtsKielet) {
        if (kieli.code == 'auto') continue;
        bool asennettu = parsed.isNotEmpty && isLocalVoiceInstalled(parsed, kieli.code);
        if (!asennettu) {
          try {
            final inst = await tts
                .isLanguageInstalled(kieli.code)
                .timeout(const Duration(milliseconds: 500), onTimeout: () => false);
            if (inst == true) asennettu = true;
          } catch (_) {}
        }
        // If getVoices did not return a list yet (TTS engine is still starting),
        // check isLanguageAvailable so an existing language is not falsely reported as missing.
        if (!asennettu && parsed.isEmpty) {
          try {
            final avail = await tts
                .isLanguageAvailable(kieli.code)
                .timeout(const Duration(milliseconds: 500), onTimeout: () => 0);
            if (avail == 1 || avail == true) asennettu = true;
          } catch (_) {}
        }
        tulokset[kieli.code] = asennettu;
      }
    } catch (_) {}

    return tulokset;
  }

  void _cancelWatchdog() {
    _startWatchdogTimer?.cancel();
    _startWatchdogTimer = null;
  }

  void _startWatchdog() {
    _cancelWatchdog();
    _speechConfirmedStarted = false;
    _startWatchdogTimer = Timer(const Duration(seconds: 6), () {
      if (_isDisposed || !identical(_activeInstance, this)) return;
      if (state == BookTtsState.playing && !_speechConfirmedStarted) {
        debugPrint('TTS watchdog: speech did not start within 6 seconds ($_activeLanguageCode)');
        _handleTtsError('Puhemoottori ei vastannut ajoissa');
      }
    });
  }

  Future<void> _handleTtsError(String rawMsg) async {
    _cancelWatchdog();
    if (_isDisposed || !identical(_activeInstance, this)) return;
    if (state != BookTtsState.playing) return;

    // Attempt automatic recovery once using the system default voice / short language code
    if (!_fallbackRetriedForChunk && _chunks.isNotEmpty && _currentChunkIndex < _chunks.length) {
      _fallbackRetriedForChunk = true;
      debugPrint('TTS error ($rawMsg), attempting automatic recovery with default voice...');
      try {
        await _stopEngineIntentionally();
        try {
          await _flutterTts.clearVoice().timeout(const Duration(seconds: 1), onTimeout: () => 0);
        } catch (_) {}
        final shortLang = _activeLanguageCode.split('-').first;
        final res = await _flutterTts
            .setLanguage(shortLang)
            .timeout(const Duration(seconds: 2), onTimeout: () => 0);
        if (res != 1) {
          await _flutterTts
              .setLanguage('en-US')
              .timeout(const Duration(seconds: 2), onTimeout: () => 0);
        }
        if (!_isDisposed && state == BookTtsState.playing) {
          await _speakCurrentChunk(aloitusOffsetInsideChunk: _currentChunkSubOffset);
          return;
        }
      } catch (e) {
        debugPrint('TTS automatic recovery failed: $e');
      }
    }

    if (!_isDisposed) {
      stateNotifier.value = BookTtsState.idle;
      currentWordNotifier.value = '';
      onError?.call(
        'Puhesynteesi epäonnistui (kieli: $_activeLanguageCode). '
        'Tarkista Androidin puheasetuksista, että kielen äänipaketti on ladattu laitteelle. ($rawMsg)',
      );
    }
  }

  /// Registers platform event handlers once for the shared FlutterTts instance and
  /// always routes them to the currently active BookTtsService instance (view 1 or 2).
  static void _registerSharedHandlers() {
    final tts = _sharedFlutterTts;
    if (tts == null) return;
    _sharedHandlersRegistered = true;

    tts.setStartHandler(() {
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._onPlatformStart();
      }
    });

    tts.setProgressHandler((String text, int start, int end, String word) {
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._onPlatformProgress(text, start, end, word);
      }
    });

    tts.setCompletionHandler(() {
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._onPlatformComplete();
      }
    });

    tts.setCancelHandler(() {
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._onPlatformCancel();
      }
    });

    tts.setErrorHandler((msg) {
      debugPrint('TTS error message: $msg');
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._handleTtsError(msg?.toString() ?? 'Tuntematon TTS-virhe');
      }
    });
  }

  Future<void> _stopEngineIntentionally() async {
    _intentionalStop = true;
    _ignoreCancelUntil = DateTime.now().add(const Duration(milliseconds: 600));
    try {
      await _flutterTts.stop().timeout(const Duration(seconds: 2), onTimeout: () => 0);
    } catch (_) {
    } finally {
      _intentionalStop = false;
    }
  }

  void _onPlatformStart() {
    if (state != BookTtsState.playing) return;
    _speechConfirmedStarted = true;
    _ignoreCancelUntil = null;
    _cancelWatchdog();
  }

  void _onPlatformProgress(String text, int start, int end, String word) {
    if (state != BookTtsState.playing) return;
    _speechConfirmedStarted = true;
    _cancelWatchdog();

    if (_chunks.isNotEmpty && _currentChunkIndex < _chunks.length) {
      final chunk = _chunks[_currentChunkIndex];
      final globalStart = chunk.startOffset + _currentChunkSubOffset + start;
      final globalEnd = chunk.startOffset + _currentChunkSubOffset + end;
      _currentWordStart = globalStart;
      _currentWordEnd = globalEnd;
      currentWordNotifier.value = word;
      onWordSpoken?.call(word, globalStart, globalEnd);

      if (_currentFullText.isNotEmpty) {
        final ratio = (globalStart / _currentFullText.length).clamp(0.0, 1.0);
        _currentProgressRatio = ratio;
        progressNotifier.value = ratio;
        onProgressRatio?.call(ratio, word);
      }
    } else {
      _currentWordStart = start;
      _currentWordEnd = end;
      currentWordNotifier.value = word;
      if (_currentFullText.isNotEmpty) {
        final ratio = (start / _currentFullText.length).clamp(0.0, 1.0);
        _currentProgressRatio = ratio;
        progressNotifier.value = ratio;
      }
      onWordSpoken?.call(word, start, end);
    }
  }

  void _onPlatformComplete() {
    if (state != BookTtsState.playing || !_speechConfirmedStarted) return;
    _cancelWatchdog();
    _fallbackRetriedForChunk = false;
    // Advance to the next chunk if any remain
    if (_currentChunkIndex + 1 < _chunks.length) {
      _currentChunkIndex++;
      _speakCurrentChunk();
    } else {
      // All text has been read
      _notifyPageFinished();
    }
  }

  void _onPlatformCancel() {
    if (_intentionalStop) {
      _intentionalStop = false;
      return;
    }
    // If speak.onStart for the new view/chunk has not arrived yet or we just
    // stopped the previous speech intentionally (e.g. switching from view 1 to view 2),
    // Android's delayed speak.onCancel belongs to the previous stop() call
    // and must not interrupt the newly starting speech.
    if (!_speechConfirmedStarted) {
      return;
    }
    final ignoreUntil = _ignoreCancelUntil;
    if (ignoreUntil != null && DateTime.now().isBefore(ignoreUntil)) {
      return;
    }
    _cancelWatchdog();
    // If the system interrupted speech externally (e.g. phone call / audio focus),
    // switch to paused so reading can resume from the same position
    if (state == BookTtsState.playing) {
      stateNotifier.value = BookTtsState.paused;
      saveState();
    }
  }

  Future<void> _initTts() async {
    if (_isInitialized) return;
    try {
      // NOTE: Do not call setSilence(0), because in flutter_tts 4.2.5 Android plugin
      // the setSilence branch is missing result.success(), causing the Future to hang forever!
      final tts = _sharedTts;

      final rate = _speechRateLoaded ? speechRateNotifier.value : await loadSpeechRate();
      await tts.awaitSpeakCompletion(false);
      await tts.setSpeechRate(rate);
      await tts.setPitch(1.0);
      await tts.setVolume(1.0);

      _isInitialized = true;
    } catch (e) {
      debugPrint('TTS initialization error: $e');
      _isInitialized = true;
    }
  }

  Future<List<Map<String, String>>> _fetchDeviceVoices({bool pakotaPaivitys = false}) async {
    if (!pakotaPaivitys && _cachedVoices != null && _cachedVoices!.isNotEmpty) {
      return _cachedVoices!;
    }
    for (int yritys = 0; yritys < 2; yritys++) {
      try {
        final raw = await _flutterTts
            .getVoices
            .timeout(const Duration(milliseconds: 2500), onTimeout: () => null);
        if (raw is List) {
          final parsed = <Map<String, String>>[];
          for (final item in raw) {
            if (item is Map) {
              parsed.add(item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')));
            }
          }
          if (parsed.isNotEmpty) {
            _cachedVoices = parsed;
            return parsed;
          }
        }
      } catch (_) {}
      if (yritys == 0) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }
    return const [];
  }

  /// Updates the speech language and prefers a locally installed offline voice.
  /// If a local voice pack is missing and [ilmoitaPuuttuva] is true, notifies the UI.
  Future<void> _updateLanguageForSpeech({
    String? teksti,
    bool ilmoitaPuuttuva = false,
  }) async {
    String kohde = _selectedLanguageCode;
    if (kohde == 'auto') {
      kohde = (teksti != null && teksti.isNotEmpty)
          ? detectTextLanguage(teksti)
          : 'fi-FI';
    }
    _activeLanguageCode = kohde;

    try {
      // 1. First look for a locally installed offline voice (e.g. en-US or en-GB)
      final aanet = await _fetchDeviceVoices();
      final bool offlineAsennettu = aanet.isNotEmpty && isLocalVoiceInstalled(aanet, kohde);

      // Check missing language pack status on Android without false alarms:
      // flutter_tts's isLanguageInstalled only checks the first voice, so rely
      // primarily on the full voice list and the isLanguageAvailable result.
      if (ilmoitaPuuttuva && Platform.isAndroid && !offlineAsennettu) {
        bool kieliKaytettavissa = false;
        try {
          final inst = await _flutterTts
              .isLanguageInstalled(kohde)
              .timeout(const Duration(milliseconds: 800), onTimeout: () => false);
          if (inst == true) kieliKaytettavissa = true;
        } catch (_) {}

        if (!kieliKaytettavissa && aanet.isEmpty) {
          try {
            final avail = await _flutterTts
                .isLanguageAvailable(kohde)
                .timeout(const Duration(milliseconds: 800), onTimeout: () => 0);
            if (avail == 1 || avail == true) kieliKaytettavissa = true;
          } catch (_) {}
        }

        if (!kieliKaytettavissa && !_notifiedMissingLanguages.contains(kohde)) {
          _notifiedMissingLanguages.add(kohde);
          onMissingLanguagePack?.call(kohde, getLanguageDisplayName(kohde));
        }
      }

      final preferredVoice = await getPreferredVoice(kohde);
      final parasAani = selectBestLocalVoice(
        aanet,
        kohde,
        preferredVoiceName: preferredVoice,
      );
      if (parasAani != null) {
        final voiceLocale = parasAani['locale'] ?? kohde;
        final voiceName = parasAani['name'] ?? '';
        if (voiceLocale.isNotEmpty) {
          await _flutterTts
              .setLanguage(voiceLocale)
              .timeout(const Duration(seconds: 2), onTimeout: () => 0);
        }
        if (voiceName.isNotEmpty && voiceLocale.isNotEmpty) {
          final vRes = await _flutterTts
              .setVoice({'name': voiceName, 'locale': voiceLocale})
              .timeout(const Duration(seconds: 2), onTimeout: () => 0);
          if (vRes == 1) {
            return;
          }
        }
      }

      // 2. Fallback: standard setLanguage chain
      final res = await _flutterTts
          .setLanguage(kohde)
          .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      if (res != 1) {
        final shortCode = kohde.split('-').first;
        final shortRes = await _flutterTts
            .setLanguage(shortCode)
            .timeout(const Duration(seconds: 2), onTimeout: () => 0);
        if (shortRes != 1 && kohde != 'en-US') {
          await _flutterTts
              .setLanguage('en-US')
              .timeout(const Duration(seconds: 2), onTimeout: () => 0);
        }
      }
    } catch (e) {
      debugPrint('Language setup warning ($kohde): $e');
    }
  }

  /// Manual language selection by the user
  Future<void> setSelectedLanguage(String kieliKoodi, {String? teksti}) async {
    await _initFuture.timeout(const Duration(seconds: 2), onTimeout: () {});
    _selectedLanguageCode = kieliKoodi;
    _notifiedMissingLanguages.clear();
    await _updateLanguageForSpeech(
      teksti: teksti ?? _currentFullText,
      ilmoitaPuuttuva: true,
    );
    await saveState();
  }

  /// Opens the language, speech rate, and sleep timer selection dialog for the user
  Future<String?> openLanguageMenu(BuildContext context) async {
    final double alkuNopeus = speechRateNotifier.value;
    final valittu = await openLanguageSelector(
      context,
      nykyinenKoodi: _selectedLanguageCode,
      ttsInstance: this,
    );
    final bool nopeusMuuttui = (speechRateNotifier.value - alkuNopeus).abs() > 0.005;
    if (valittu != null) {
      final bool wasPlaying = state == BookTtsState.playing;
      if (wasPlaying) {
        await pause();
      }
      await setSelectedLanguage(valittu);
      if (wasPlaying) {
        await resume();
      }
      return aktiivinenKieliNimi;
    } else if (nopeusMuuttui && state == BookTtsState.playing && _currentFullText.trim().isNotEmpty) {
      // Restart from the current word so the new speech rate takes effect immediately
      final int jatkoOffset = findPausedWordStart(_currentFullText, _currentWordStart);
      await startOrResumeSpeech(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: jatkoOffset,
      );
    }
    return null;
  }

  /// Builds a reusable "Keep screen on during speech" switch widget.
  static Widget buildKeepScreenOnSwitch() {
    if (!_keepScreenOnLoaded) {
      loadKeepScreenOn();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: keepScreenOnNotifier,
      builder: (context, keepOn, _) => SwitchListTile.adaptive(
        dense: true,
        secondary: Icon(
          keepOn ? Icons.screen_lock_portrait : Icons.phonelink_lock,
          color: keepOn ? Colors.blueAccent : Colors.blueGrey,
          size: 20,
        ),
        title: const Text(
          'Pidä näyttö päällä puheen aikana',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          keepOn
              ? 'Estää näytön sammumisen ääneenluvun aikana'
              : 'Sallii näytön sammumisen (taustaluku jatkaa seuraavalle sivulle)',
          style: const TextStyle(fontSize: 11),
        ),
        value: keepOn,
        onChanged: (val) => setKeepScreenOn(val),
      ),
    );
  }

  static Future<String> getDefaultTtsLanguage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('tts_default_language_global') ?? 'auto';
    } catch (_) {
      return 'auto';
    }
  }

  static Future<void> setDefaultTtsLanguage(String code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('tts_default_language_global', code);
    } catch (_) {}
  }

  /// Builds a reusable speech rate slider widget (for settings and quick menu).
  static Widget buildSpeechRateSlider() {
    if (!_speechRateLoaded) {
      loadSpeechRate();
    }
    return ValueListenableBuilder<double>(
      valueListenable: speechRateNotifier,
      builder: (context, currentRate, _) {
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.teal.shade50.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.teal.shade200),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.speed, color: Colors.teal.shade800, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'TTS-puhenopeus',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade700,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      formatSpeechRate(currentRate),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if ((currentRate - 0.5).abs() > 0.01) ...[
                    const SizedBox(width: 6),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => setSpeechRate(0.5),
                      child: const Text('Palauta (1.0x)', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ],
              ),
              SliderTheme(
                data: SliderThemeData(
                  activeTrackColor: Colors.teal.shade700,
                  thumbColor: Colors.teal.shade800,
                  overlayColor: Colors.teal.withValues(alpha: 0.15),
                ),
                child: Slider(
                  value: currentRate.clamp(0.2, 1.0),
                  min: 0.2,
                  max: 1.0,
                  divisions: 16,
                  label: formatSpeechRate(currentRate),
                  onChanged: (double newVal) {
                    setSpeechRate(newVal);
                  },
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Hidas (0.4x)', style: TextStyle(fontSize: 10.5, color: Colors.grey.shade700)),
                  Text('Normaali (1.0x)', style: TextStyle(fontSize: 10.5, color: Colors.grey.shade700)),
                  Text('Nopea (2.0x)', style: TextStyle(fontSize: 10.5, color: Colors.grey.shade700)),
                ],
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal.shade700,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                      ),
                      icon: const Icon(Icons.download, size: 15),
                      label: const Text('Lataa äänipaketteja'),
                      onPressed: () => openTtsVoiceInstall(context: context),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.teal.shade900,
                        side: BorderSide(color: Colors.teal.shade300),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        textStyle: const TextStyle(fontSize: 11.5),
                      ),
                      icon: const Icon(Icons.tune, size: 15),
                      label: const Text('Hallitse / poista ääniä'),
                      onPressed: () => openTtsSettings(context: context),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Fetches all installed voices on the device matching the given locale.
  static Future<List<Map<String, String>>> getVoicesForLocale(
    String targetLocale, {
    bool pakotaPaivitys = false,
  }) async {
    try {
      List<Map<String, String>> parsed =
          (!pakotaPaivitys && _cachedVoices != null && _cachedVoices!.isNotEmpty)
              ? _cachedVoices!
              : <Map<String, String>>[];
      if (parsed.isEmpty) {
        final raw = await _sharedTts
            .getVoices
            .timeout(const Duration(milliseconds: 2500), onTimeout: () => null);
        if (raw is List) {
          parsed = <Map<String, String>>[];
          for (final item in raw) {
            if (item is Map) {
              parsed.add(item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')));
            }
          }
          if (parsed.isNotEmpty) {
            _cachedVoices = parsed;
          }
        }
      }
      return filterInstalledVoicesForLocale(parsed, targetLocale);
    } catch (_) {
      return const [];
    }
  }

  static String _previewSampleText(String locale) {
    final lang = locale.split('-').first.toLowerCase();
    switch (lang) {
      case 'fi':
        return 'Tämä on valittu ääni lukemiseen.';
      case 'de':
        return 'Dies ist die ausgewählte Stimme.';
      case 'fr':
        return 'Voici la voix sélectionnée.';
      case 'sv':
        return 'Det här är den valda rösten.';
      case 'es':
        return 'Esta es la voz seleccionada.';
      default:
        return 'This is the selected reading voice.';
    }
  }

  /// Plays a short preview using the selected voice.
  static Future<void> previewVoice({
    required String locale,
    required String voiceName,
  }) async {
    try {
      await _sharedTts.stop().timeout(const Duration(seconds: 2), onTimeout: () => 0);
      await _sharedTts
          .setSpeechRate(speechRateNotifier.value)
          .timeout(const Duration(seconds: 1), onTimeout: () => 0);
      if (locale.isNotEmpty) {
        await _sharedTts
            .setLanguage(locale)
            .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      }
      if (voiceName.isNotEmpty && locale.isNotEmpty) {
        await _sharedTts
            .setVoice({'name': voiceName, 'locale': locale})
            .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      }
      await _sharedTts.speak(_previewSampleText(locale));
    } catch (e) {
      debugPrint('Voice preview error: $e');
    }
  }

  /// Opens a per-language voice selector where the user can browse installed
  /// voices, preview them, and pick a preferred voice for that language.
  static Future<String?> openVoiceSelector(
    BuildContext context, {
    required String kieliKoodi,
    required String kieliNimi,
    List<Map<String, String>>? voicesOverride,
  }) async {
    final voices = voicesOverride ?? await getVoicesForLocale(kieliKoodi);
    String? currentPref = await getPreferredVoice(kieliKoodi);
    if (!context.mounted) return null;

    return showDialog<String?>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, setDlgState) {
          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.record_voice_over, color: Colors.blueAccent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Valitse ääni ($kieliNimi)',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: voices.isEmpty
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Laitteelta ei löytynyt erillisiä asennettuja ääniä tälle kielelle.',
                          style: TextStyle(fontSize: 13),
                        ),
                        if (Platform.isAndroid) ...[
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            icon: const Icon(Icons.download, size: 16),
                            label: const Text('Lataa äänipaketteja'),
                            onPressed: () {
                              Navigator.pop(dlgCtx);
                              openTtsVoiceInstall(context: context);
                            },
                          ),
                        ],
                      ],
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: voices.length + 1,
                      itemBuilder: (ctx, idx) {
                        if (idx == 0) {
                          final isAuto = currentPref == null || currentPref!.isEmpty;
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.auto_awesome, color: Colors.blueAccent),
                            title: const Text(
                              'Automaattinen (suosii offline-ääntä)',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            trailing: isAuto
                                ? const Icon(Icons.check, color: Colors.green)
                                : null,
                            onTap: () async {
                              await setPreferredVoice(kieliKoodi, null);
                              if (dlgCtx.mounted) Navigator.pop(dlgCtx, '');
                            },
                          );
                        }
                        final v = voices[idx - 1];
                        final name = v['name'] ?? '';
                        final loc = v['locale'] ?? kieliKoodi;
                        final netReq = (v['network_required'] ?? '0').trim().toLowerCase();
                        final isOffline = netReq != '1' && netReq != 'true';
                        final isSel = currentPref == name;
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            isOffline ? Icons.offline_pin : Icons.cloud_queue,
                            color: isOffline ? Colors.green.shade700 : Colors.blueGrey,
                            size: 20,
                          ),
                          title: Text(
                            'Ääni $idx ($loc)',
                            style: TextStyle(
                              fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            '$name • ${isOffline ? 'Offline' : 'Verkko'}',
                            style: const TextStyle(fontSize: 11),
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.volume_up, size: 20, color: Colors.blueAccent),
                                tooltip: 'Koekuuntele',
                                onPressed: () => previewVoice(
                                  locale: loc,
                                  voiceName: name,
                                ),
                              ),
                              if (isSel) const Icon(Icons.check, color: Colors.green),
                            ],
                          ),
                          onTap: () async {
                            await setPreferredVoice(kieliKoodi, name);
                            setDlgState(() => currentPref = name);
                            if (dlgCtx.mounted) Navigator.pop(dlgCtx, name);
                          },
                        );
                      },
                    ),
            ),
            actions: [
              if (Platform.isAndroid)
                TextButton.icon(
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('Lataa lisää'),
                  onPressed: () {
                    Navigator.pop(dlgCtx);
                    openTtsVoiceInstall(context: context);
                  },
                ),
              TextButton(
                onPressed: () => Navigator.pop(dlgCtx),
                child: const Text('Sulje'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Static dialog for language selection, voice selection, install status, sleep timer, and speech rate
  static Future<String?> openLanguageSelector(
    BuildContext context, {
    required String nykyinenKoodi,
    BookTtsService? ttsInstance,
  }) async {
    await loadSpeechRate();
    await loadKeepScreenOn();
    Map<String, bool> asennetut = await checkInstalledLanguages(pakotaPaivitys: true);
    final Map<String, String?> suosikkiAanet = {};
    for (final k in tuetutTtsKielet) {
      if (k.code != 'auto') {
        suosikkiAanet[k.code] = await getPreferredVoice(k.code);
      }
    }
    if (!context.mounted) return null;
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        bool paivittamassa = false;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.85,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.record_voice_over, color: Colors.blueAccent),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Puheasetukset ja kieli (TTS)',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (Platform.isAndroid)
                            IconButton(
                              tooltip: 'Päivitä asennetut äänipaketit',
                              icon: paivittamassa
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.refresh, size: 20),
                              onPressed: paivittamassa
                                  ? null
                                  : () async {
                                      setSheetState(() => paivittamassa = true);
                                      clearVoiceCache();
                                      final tuoreet = await checkInstalledLanguages(pakotaPaivitys: true);
                                      if (ctx.mounted) {
                                        setSheetState(() {
                                          asennetut = tuoreet;
                                          paivittamassa = false;
                                        });
                                      }
                                    },
                            ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 20),
                            tooltip: 'Sulje',
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
                      child: buildSpeechRateSlider(),
                    ),
                    if (ttsInstance != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16.0, 2.0, 16.0, 8.0),
                        child: _buildSleepTimerSelector(ttsInstance),
                      ),
                    buildKeepScreenOnSwitch(),
                    const Divider(height: 1),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: tuetutTtsKielet.length,
                        itemBuilder: (context, index) {
                          final item = tuetutTtsKielet[index];
                          final isSelected = item.code == nykyinenKoodi;
                          final bool? onAsennettu = item.code == 'auto' ? null : asennetut[item.code];
                          final String? valittuAani = item.code == 'auto' ? null : suosikkiAanet[item.code];
                          final String perusTila = onAsennettu == true
                              ? '${item.code} • Offline-ääni asennettu'
                              : onAsennettu == false
                                  ? '${item.code} • Offline-äänipaketti puuttuu'
                                  : item.code;
                          final String alaTeksti = (valittuAani != null && valittuAani.isNotEmpty)
                              ? '$perusTila • Ääni: $valittuAani'
                              : perusTila;
                          return ListTile(
                            dense: true,
                            leading: Text(item.flag, style: const TextStyle(fontSize: 22)),
                            title: Text(item.name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                            subtitle: item.code != 'auto'
                                ? Text(
                                    alaTeksti,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: onAsennettu == false
                                          ? Colors.orange.shade800
                                          : onAsennettu == true
                                              ? Colors.green.shade700
                                              : null,
                                    ),
                                  )
                                : const Text('Tunnistaa automaattisesti kirjan kielestä', style: TextStyle(fontSize: 11)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (item.code != 'auto' && onAsennettu != false)
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.blueAccent,
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    icon: const Icon(Icons.graphic_eq, size: 15),
                                    label: const Text('Ääni', style: TextStyle(fontSize: 11)),
                                    onPressed: () async {
                                      final chosen = await openVoiceSelector(
                                        ctx,
                                        kieliKoodi: item.code,
                                        kieliNimi: item.name,
                                      );
                                      if (chosen != null && ctx.mounted) {
                                        final updatedPref = await getPreferredVoice(item.code);
                                        if (ctx.mounted) {
                                          setSheetState(() {
                                            suosikkiAanet[item.code] = updatedPref;
                                          });
                                        }
                                        if (ttsInstance != null &&
                                            (ttsInstance.selectedLanguageCode == item.code ||
                                                ttsInstance.selectedLanguageCode == 'auto')) {
                                          final bool wasPlaying = ttsInstance.state == BookTtsState.playing;
                                          if (wasPlaying) await ttsInstance.pause();
                                          await ttsInstance._updateLanguageForSpeech(
                                            teksti: ttsInstance._currentFullText,
                                          );
                                          if (wasPlaying) await ttsInstance.resume();
                                        }
                                      }
                                    },
                                  ),
                                if (onAsennettu == false && Platform.isAndroid)
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.orange.shade800,
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    icon: const Icon(Icons.download, size: 15),
                                    label: const Text('Lataa', style: TextStyle(fontSize: 11)),
                                    onPressed: () => openTtsVoiceInstall(context: ctx),
                                  ),
                                if (isSelected) const Icon(Icons.check, color: Colors.green),
                              ],
                            ),
                            onTap: () => Navigator.pop(ctx, item.code),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  static const Set<String> _ignoredHtmlTags = {
    'head',
    'style',
    'script',
    'noscript',
    'template',
    'iframe',
    'object',
    'embed',
    'audio',
    'video',
    'canvas',
  };

  static const Set<String> _blockHtmlTags = {
    'p',
    'div',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'li',
    'blockquote',
    'hr',
    'section',
    'article',
    'header',
    'footer',
    'aside',
    'figure',
    'figcaption',
    'dt',
    'dd',
    'pre',
  };

  static void _appendBlockPause(StringBuffer out) {
    final current = out.toString();
    final trimmedRight = current.trimRight();
    if (trimmedRight.isEmpty) return;
    final lastChar = trimmedRight[trimmedRight.length - 1];
    if (lastChar == '.' || lastChar == '!' || lastChar == '?' || lastChar == ':') {
      if (!current.endsWith('\n')) {
        out.write('\n');
      }
    } else {
      out.write(' . \n');
    }
  }

  static void _extractDomNodeForSpeech(dom.Node node, StringBuffer out) {
    if (node is dom.Comment) return;

    if (node is dom.Text) {
      out.write(node.text);
      return;
    }

    if (node is dom.Element) {
      final tag = (node.localName ?? '').toLowerCase();

      if (_ignoredHtmlTags.contains(tag)) {
        return;
      }

      if (tag == 'table') {
        out.write(' ... taulukko ... ');
        return;
      }

      if (tag == 'img' || tag == 'image') {
        out.write(' ... kuva ... ');
        return;
      }

      if (tag == 'svg') {
        // EPUB cover images are often wrapped in <svg><image .../></svg>
        if (node.querySelector('image') != null) {
          out.write(' ... kuva ... ');
        }
        return;
      }

      if (tag == 'br') {
        out.write(' , ');
        return;
      }

      final bool onLohko = _blockHtmlTags.contains(tag);
      final int pituusEnnen = out.length;

      for (final lapsi in node.nodes) {
        _extractDomNodeForSpeech(lapsi, out);
      }

      if (onLohko && out.length > pituusEnnen) {
        _appendBlockPause(out);
      }
      return;
    }

    // Document / DocumentFragment -> traverse child nodes
    for (final lapsi in node.nodes) {
      _extractDomNodeForSpeech(lapsi, out);
    }
  }

  /// Preprocesses HTML/XHTML text for speech using an HTML5 DOM parser (package:html):
  /// - Automatically fixes broken tags, unclosed elements, and HTML entities
  /// - Strips head/style/script/noscript/svg blocks from the DOM tree
  /// - Replaces tables with "... taulukko ..." and images with "... kuva ..."
  /// - Converts paragraphs and headings into natural sentence pauses
  static String prepareHtmlForSpeech(String rawHtml) {
    if (rawHtml.trim().isEmpty) return '';

    final dom.Document doc = html_parser.parse(rawHtml);
    final dom.Node juuri = doc.body ?? doc.documentElement ?? doc;

    final buffer = StringBuffer();
    _extractDomNodeForSpeech(juuri, buffer);

    String text = buffer.toString();

    // Fix possible mojibake encoding errors and non-breaking spaces
    text = text.replaceAll('\u00A0', ' ');
    text = TextEncodingHelper.fixEncodingErrors(text);

    // Clean up extra punctuation and whitespace
    text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
    text = text.replaceAll(RegExp(r' *\n *'), '\n');
    text = text.replaceAll(RegExp(r'(?:\.\s*\n){2,}'), '.\n');
    text = text.replaceAll(RegExp(r'\n{2,}'), '\n');
    text = text.trim();

    // Ensure the text actually contains speakable characters (letters or digits)
    // so only punctuation is never sent to Android's TTS engine
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) {
      return '';
    }

    return text;
  }

  /// Preprocesses raw PDF page text for speech WITHOUT an HTML parser,
  /// so technical book tokens like `<bean>`, `<script>`, `<style>`, `List<T>`,
  /// or `<email>` never truncate or strip the remainder of the page.
  static String preparePdfTextForSpeech(String rawPdfText) {
    if (rawPdfText.trim().isEmpty) return '';
    String text = rawPdfText.replaceAll('\u00A0', ' ');
    text = TextEncodingHelper.fixEncodingErrors(text);
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
    text = text.replaceAll(RegExp(r' *\n *'), '\n');
    text = text.replaceAll(RegExp(r'\n{2,}'), '\n');
    text = text.trim();
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) {
      return '';
    }
    return text;
  }

  /// Starts or resumes speech from the given text.
  /// If another view's TTS instance is currently speaking, pauses it while
  /// preserving its own speech position and highlight.
  Future<void> startOrResumeSpeech({
    required String teksti,
    required String bookPath,
    required int pageNumber,
    int aloitusOffset = 0,
  }) async {
    if (_isDisposed) return;
    final int requestId = ++_playRequestId;

    // Pause any active TTS instance in the other view (preserves its position)
    final prevActive = _activeInstance;
    if (prevActive != null &&
        !identical(prevActive, this) &&
        !prevActive._isDisposed &&
        prevActive.isPlaying) {
      await prevActive.pause();
    }
    if (_isDisposed || requestId != _playRequestId) return;

    _activeInstance = this;
    await _initFuture.timeout(const Duration(seconds: 2), onTimeout: () {});
    if (_isDisposed || requestId != _playRequestId) return;

    // Ensure the shared flutter_tts channel handlers are registered
    _registerSharedHandlers();

    _currentBookPath = bookPath;
    _currentPageNumber = pageNumber;
    _lastStoppedPageNumber = 0;
    _currentFullText = teksti;
    _fallbackRetriedForChunk = false;

    if (teksti.trim().isEmpty) return;

    _cancelWatchdog();
    _speechConfirmedStarted = false;
    await _stopEngineIntentionally();
    if (_isDisposed || requestId != _playRequestId) return;

    // Apply the latest speech rate from settings
    final rate = await loadSpeechRate();
    try {
      await _flutterTts.setSpeechRate(rate).timeout(const Duration(seconds: 2), onTimeout: () => 0);
    } catch (_) {}

    // Update the language and local voice automatically based on the text
    await _updateLanguageForSpeech(teksti: teksti, ilmoitaPuuttuva: true);
    if (_isDisposed || requestId != _playRequestId) return;

    _chunks = splitTextIntoChunks(teksti);
    if (_chunks.isEmpty) return;

    // Find the chunk to start from
    int chunkIdx = 0;
    int offsetInsideChunk = 0;
    if (aloitusOffset > 0 && aloitusOffset < teksti.length) {
      for (int i = 0; i < _chunks.length; i++) {
        if (aloitusOffset >= _chunks[i].startOffset && aloitusOffset < _chunks[i].endOffset) {
          chunkIdx = i;
          offsetInsideChunk = aloitusOffset - _chunks[i].startOffset;
          break;
        }
      }
    }

    _currentChunkIndex = chunkIdx;
    _currentWordStart = (aloitusOffset >= 0 && aloitusOffset < teksti.length) ? aloitusOffset : 0;
    stateNotifier.value = BookTtsState.playing;

    // Update the starting word immediately in the UI before the first TTS engine callback arrives
    final ensiSana = computeWordJump(teksti, _currentWordStart, 0);
    if (ensiSana != null) {
      _currentWordStart = ensiSana.start;
      _currentWordEnd = ensiSana.end;
      currentWordNotifier.value = ensiSana.word;
      onWordSpoken?.call(ensiSana.word, ensiSana.start, ensiSana.end);
      final ratio = (ensiSana.start / teksti.length).clamp(0.0, 1.0);
      _currentProgressRatio = ratio;
      progressNotifier.value = ratio;
      onProgressRatio?.call(ratio, ensiSana.word);
    }

    await _speakCurrentChunk(aloitusOffsetInsideChunk: offsetInsideChunk);
  }

  Future<void> _speakCurrentChunk({int aloitusOffsetInsideChunk = 0}) async {
    if (_isDisposed) return;
    if (_currentChunkIndex >= _chunks.length) {
      _cancelWatchdog();
      await _notifyPageFinished();
      return;
    }

    final chunk = _chunks[_currentChunkIndex];
    String spokenText = chunk.text;
    if (aloitusOffsetInsideChunk > 0 && aloitusOffsetInsideChunk < spokenText.length) {
      _currentChunkSubOffset = aloitusOffsetInsideChunk;
      spokenText = spokenText.substring(aloitusOffsetInsideChunk);
    } else {
      _currentChunkSubOffset = 0;
    }

    if (spokenText.trim().isEmpty || !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(spokenText)) {
      // Empty or punctuation-only chunk -> skip to the next one
      if (_currentChunkIndex + 1 < _chunks.length) {
        _currentChunkIndex++;
        await _speakCurrentChunk();
      } else {
        _cancelWatchdog();
        await _notifyPageFinished();
      }
      return;
    }

    try {
      await _flutterTts
          .setSpeechRate(speechRateNotifier.value)
          .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      _startWatchdog();
      final res = await _flutterTts
          .speak(spokenText)
          .timeout(const Duration(seconds: 5), onTimeout: () => 0);
      if (res != 1 && !_isDisposed && state == BookTtsState.playing && !_speechConfirmedStarted) {
        await _handleTtsError('speak palautti $res');
      }
    } catch (e) {
      debugPrint('Error calling speak: $e');
      await _handleTtsError(e.toString());
    }
  }

  /// Temporarily pauses speech (Pause)
  Future<void> pause() async {
    if (state != BookTtsState.playing) return;
    _playRequestId++;
    _cancelWatchdog();
    await _stopEngineIntentionally();
    if (!_isDisposed) {
      stateNotifier.value = BookTtsState.paused;
      await saveState();
    }
  }

  /// Resumes speech after a pause directly from the paused word onward
  Future<void> resume() async {
    if (state != BookTtsState.paused) return;
    if (_currentFullText.trim().isEmpty) {
      stateNotifier.value = BookTtsState.idle;
      return;
    }
    final int jatkoOffset = findPausedWordStart(_currentFullText, _currentWordStart);
    await startOrResumeSpeech(
      teksti: _currentFullText,
      bookPath: _currentBookPath,
      pageNumber: _currentPageNumber,
      aloitusOffset: jatkoOffset,
    );
  }

  /// Jumps [sanamaara] words backward (e.g. -3) or forward (e.g. +3).
  /// If speech is playing, resumes immediately from the new word.
  /// If speech is paused, updates the highlighted word and focus position to the new word.
  Future<void> jumpWords(int sanamaara) async {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;

    final tulos = computeWordJump(_currentFullText, _currentWordStart, sanamaara);
    if (tulos == null) return;

    _currentWordStart = tulos.start;
    _currentWordEnd = tulos.end;
    currentWordNotifier.value = tulos.word;

    onWordSpoken?.call(tulos.word, tulos.start, tulos.end);
    if (_currentFullText.isNotEmpty) {
      final ratio = (tulos.start / _currentFullText.length).clamp(0.0, 1.0);
      _currentProgressRatio = ratio;
      progressNotifier.value = ratio;
      onProgressRatio?.call(ratio, tulos.word);
    }

    if (state == BookTtsState.playing) {
      await startOrResumeSpeech(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: tulos.start,
      );
    } else {
      await saveState();
    }
  }

  /// Finds the word closest to the relative position (0.0 .. 1.0) in the text.
  static ({int start, int end, String word})? findWordFromRatio(
    String teksti,
    double ratio,
  ) {
    if (teksti.trim().isEmpty) return null;
    final clamped = ratio.clamp(0.0, 1.0);
    final int targetOffset = ((teksti.length - 1) * clamped).round().clamp(0, teksti.length - 1);
    return computeWordJump(teksti, targetOffset, 0);
  }

  /// Updates the visible text highlight and scroll position in real time
  /// while the user drags the speech progress slider (without restarting the TTS engine mid-drag).
  void previewPositionByRatio(double ratio) {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;
    final tulos = findWordFromRatio(_currentFullText, ratio);
    if (tulos == null) return;

    final clamped = ratio.clamp(0.0, 1.0);
    _currentWordStart = tulos.start;
    _currentWordEnd = tulos.end;
    _currentProgressRatio = clamped;
    progressNotifier.value = clamped;
    currentWordNotifier.value = tulos.word;
    onWordSpoken?.call(tulos.word, tulos.start, tulos.end);
    onProgressRatio?.call(clamped, tulos.word);
  }

  /// Seeks speech to a relative position (0.0 .. 1.0) within the page/chapter.
  /// If speech is playing, resumes immediately from the word at the selected position.
  Future<void> seekToRatio(double ratio) async {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;
    final tulos = findWordFromRatio(_currentFullText, ratio);
    if (tulos == null) return;

    final actualRatio = (tulos.start / _currentFullText.length).clamp(0.0, 1.0);
    _currentWordStart = tulos.start;
    _currentWordEnd = tulos.end;
    _currentProgressRatio = actualRatio;
    progressNotifier.value = actualRatio;
    currentWordNotifier.value = tulos.word;
    onWordSpoken?.call(tulos.word, tulos.start, tulos.end);
    onProgressRatio?.call(actualRatio, tulos.word);

    if (state == BookTtsState.playing) {
      await startOrResumeSpeech(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: tulos.start,
      );
    } else {
      await saveState();
    }
  }

  /// Returns the approximate vertical height (in logical pixels) occupied by
  /// the floating black TTS control bar from the bottom edge of its pane.
  static double floatingBarBottomInset({required bool compact}) =>
      compact ? 72.0 : 96.0;

  /// Builds the floating TTS control bar at the bottom of the page when speech is active or paused:
  /// - Top row: draggable speech position slider (0% - 100%) + active word
  /// - Bottom row: Backward (-3 words) | Play/Pause | Amber Speech settings/Rate | Stop | Forward (+3 words)
  /// Supports [compact] mode and [viewLabel] badge for per-view TTS controls in dual-view mode.
  Widget buildBottomControlBar({
    VoidCallback? onResume,
    VoidCallback? onJumpToWord,
    bool compact = false,
    String? viewLabel,
  }) {
    bool isDragging = false;
    double dragValue = 0.0;

    return ValueListenableBuilder<BookTtsState>(
      valueListenable: stateNotifier,
      builder: (context, ttsState, _) {
        if (ttsState == BookTtsState.idle) return const SizedBox.shrink();
        final bool isPlaying = ttsState == BookTtsState.playing;

        return Positioned(
          bottom: compact ? 6 : 18,
          left: compact ? 8 : 14,
          right: compact ? 8 : 14,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 420 : 460),
              child: StatefulBuilder(
                builder: (ctx, setBarState) {
                  return Container(
                    padding: compact
                        ? const EdgeInsets.fromLTRB(8, 2, 8, 2)
                        : const EdgeInsets.fromLTRB(10, 4, 10, 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(compact ? 12 : 16),
                      border: Border.all(
                        color: isPlaying
                            ? Colors.amberAccent.withValues(alpha: 0.65)
                            : Colors.white24,
                      ),
                      boxShadow: const [
                        BoxShadow(color: Colors.black38, blurRadius: 10, offset: Offset(0, 3)),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 1. Visible draggable speech position slider
                        ValueListenableBuilder<double>(
                          valueListenable: progressNotifier,
                          builder: (context, progress, _) {
                            final double sliderVal =
                                (isDragging ? dragValue : progress).clamp(0.0, 1.0);
                            final int percent = (sliderVal * 100).round();

                            return Row(
                              children: [
                                if (viewLabel != null && viewLabel.isNotEmpty) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                    margin: const EdgeInsets.only(right: 5),
                                    decoration: BoxDecoration(
                                      color: isPlaying
                                          ? Colors.amberAccent.withValues(alpha: 0.25)
                                          : Colors.white12,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      viewLabel,
                                      style: TextStyle(
                                        color: isPlaying ? Colors.amberAccent : Colors.white70,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                                SizedBox(
                                  width: 34,
                                  child: Text(
                                    '$percent%',
                                    style: const TextStyle(
                                      color: Colors.amberAccent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: SizedBox(
                                    height: compact ? 24 : 28,
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: compact ? 3.0 : 3.5,
                                        activeTrackColor: Colors.amberAccent,
                                        inactiveTrackColor: Colors.white24,
                                        thumbColor: Colors.amber,
                                        overlayColor: Colors.amber.withValues(alpha: 0.22),
                                        thumbShape: RoundSliderThumbShape(
                                          enabledThumbRadius: compact ? 6.0 : 7.0,
                                        ),
                                        overlayShape: RoundSliderOverlayShape(
                                          overlayRadius: compact ? 11.0 : 13.0,
                                        ),
                                      ),
                                      child: Slider(
                                        value: sliderVal,
                                        min: 0.0,
                                        max: 1.0,
                                        onChangeStart: (v) {
                                          setBarState(() {
                                            isDragging = true;
                                            dragValue = v;
                                          });
                                        },
                                        onChanged: (v) {
                                          setBarState(() {
                                            dragValue = v;
                                          });
                                          previewPositionByRatio(v);
                                        },
                                        onChangeEnd: (v) {
                                          setBarState(() {
                                            isDragging = false;
                                            dragValue = v;
                                          });
                                          seekToRatio(v);
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                ValueListenableBuilder<String>(
                                  valueListenable: currentWordNotifier,
                                  builder: (context, word, _) {
                                    final clean = word.trim();
                                    return ConstrainedBox(
                                      constraints: BoxConstraints(maxWidth: compact ? 74 : 92),
                                      child: Text(
                                        clean.isNotEmpty ? clean : '...',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.right,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11,
                                          fontStyle: FontStyle.italic,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            );
                          },
                        ),
                        // 2. Compact control buttons: Backward | Play/Pause | Speech settings | Jump to word | Stop | Forward
                        SizedBox(
                          height: compact ? 30 : 34,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: BoxConstraints(
                                  minWidth: compact ? 32 : 36,
                                  minHeight: compact ? 28 : 32,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: Icon(
                                  Icons.arrow_back,
                                  color: Colors.white,
                                  size: compact ? 19 : 21,
                                ),
                                tooltip: '3 sanaa taaksepäin',
                                onPressed: () => jumpWords(-3),
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: BoxConstraints(
                                  minWidth: compact ? 32 : 36,
                                  minHeight: compact ? 28 : 32,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: Icon(
                                  isPlaying
                                      ? Icons.pause_circle_filled
                                      : Icons.play_circle_filled,
                                  color: isPlaying ? Colors.lightBlueAccent : Colors.lightGreenAccent,
                                  size: compact ? 23 : 26,
                                ),
                                tooltip: isPlaying ? 'Tauko (Pause)' : 'Jatka puhetta (Play)',
                                onPressed: () {
                                  if (isPlaying) {
                                    pause();
                                  } else if (onResume != null) {
                                    onResume();
                                  } else {
                                    resume();
                                  }
                                },
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: BoxConstraints(
                                  minWidth: compact ? 32 : 36,
                                  minHeight: compact ? 28 : 32,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: Icon(
                                  Icons.record_voice_over,
                                  color: Colors.amberAccent,
                                  size: compact ? 21 : 23,
                                ),
                                tooltip: 'Puhenopeus, kieli ja äänipaketit',
                                onPressed: () async {
                                  final valittu = await openLanguageMenu(context);
                                  if (valittu != null && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Puhekieleksi asetettu: $valittu'),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  }
                                },
                              ),
                              if (onJumpToWord != null)
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: BoxConstraints(
                                    minWidth: compact ? 32 : 36,
                                    minHeight: compact ? 28 : 32,
                                  ),
                                  style: IconButton.styleFrom(
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: Icon(
                                    Icons.my_location,
                                    color: Colors.cyanAccent,
                                    size: compact ? 19 : 21,
                                  ),
                                  tooltip: 'Siirry TTS-sanaan',
                                  onPressed: onJumpToWord,
                                ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: BoxConstraints(
                                  minWidth: compact ? 32 : 36,
                                  minHeight: compact ? 28 : 32,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: Icon(
                                  Icons.stop_circle,
                                  color: Colors.redAccent,
                                  size: compact ? 22 : 24,
                                ),
                                tooltip: 'Pysäytä puhe (Stop)',
                                onPressed: () => stop(),
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: BoxConstraints(
                                  minWidth: compact ? 32 : 36,
                                  minHeight: compact ? 28 : 32,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: Icon(
                                  Icons.arrow_forward,
                                  color: Colors.white,
                                  size: compact ? 19 : 21,
                                ),
                                tooltip: '3 sanaa eteenpäin',
                                onPressed: () => jumpWords(3),
                              ),
                            ],
                          ),
                        ),
                        // 3. Active sleep timer indicator badge (if set)
                        ValueListenableBuilder<Duration?>(
                          valueListenable: sleepTimerRemainingNotifier,
                          builder: (context, remaining, _) {
                            return ValueListenableBuilder<bool>(
                              valueListenable: sleepAtEndOfChapterNotifier,
                              builder: (context, endOfChapter, _) {
                                if (remaining == null && !endOfChapter) {
                                  return const SizedBox.shrink();
                                }
                                final label = remaining != null
                                    ? 'Uniajastin: ${formatSleepTimer(remaining)}'
                                    : 'Uniajastin: luvun loppuun';
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: InkWell(
                                    onTap: cancelSleepTimer,
                                    borderRadius: BorderRadius.circular(10),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.indigo.withValues(alpha: 0.45),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: Colors.indigoAccent.withValues(alpha: 0.5)),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.bedtime, color: Colors.amberAccent, size: 13),
                                          const SizedBox(width: 4),
                                          Text(
                                            label,
                                            style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(width: 4),
                                          const Icon(Icons.close, color: Colors.white70, size: 12),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  static Widget _buildSleepTimerSelector(BookTtsService tts) {
    return ValueListenableBuilder<Duration?>(
      valueListenable: tts.sleepTimerRemainingNotifier,
      builder: (context, remaining, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: tts.sleepAtEndOfChapterNotifier,
          builder: (context, endOfChapter, _) {
            final bool active = remaining != null || endOfChapter;
            return Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.indigo.shade50.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.indigo.shade200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bedtime, color: Colors.indigo.shade700, size: 18),
                      const SizedBox(width: 6),
                      const Text(
                        'Uniajastin (Sleep Timer)',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                      ),
                      const Spacer(),
                      if (remaining != null)
                        Text(
                          formatSleepTimer(remaining),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade800,
                          ),
                        )
                      else if (endOfChapter)
                        Text(
                          'Luvun loppu',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade800,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      ChoiceChip(
                        label: const Text('Pois', style: TextStyle(fontSize: 11)),
                        selected: !active,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => tts.cancelSleepTimer(),
                      ),
                      for (final mins in [15, 30, 45, 60])
                        ChoiceChip(
                          label: Text('$mins min', style: const TextStyle(fontSize: 11)),
                          selected: remaining != null &&
                              remaining.inMinutes >= mins - 1 &&
                              remaining.inMinutes <= mins,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => tts.setSleepTimer(Duration(minutes: mins)),
                        ),
                      ChoiceChip(
                        label: const Text('Luvun loppuun', style: TextStyle(fontSize: 11)),
                        selected: endOfChapter,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => tts.setSleepAtEndOfChapter(true),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Stops speech mode completely (Stop)
  Future<void> stop() async {
    _playRequestId++;
    _cancelWatchdog();
    cancelSleepTimer();

    final bool pitaaPysayttaaMoottori =
        identical(_activeInstance, this) || state == BookTtsState.playing;
    final String bookPath = _currentBookPath;
    if (_currentPageNumber > 0) {
      _lastStoppedPageNumber = _currentPageNumber;
    }

    // Reset state synchronously before async calls so a subsequent
    // Start / Read from here call or delayed progress event cannot see stale state.
    _chunks = [];
    _currentFullText = '';
    _currentPageNumber = 0;
    _currentChunkIndex = 0;
    _currentChunkSubOffset = 0;
    _currentWordStart = 0;
    _currentWordEnd = 0;
    _currentProgressRatio = 0.0;
    if (!_isDisposed) {
      stateNotifier.value = BookTtsState.idle;
      currentWordNotifier.value = '';
      progressNotifier.value = 0.0;
    }

    // Stop the shared native TTS engine only if this instance is active
    // (so calling Stop on a paused view does not interrupt active speech in the other view).
    if (pitaaPysayttaaMoottori) {
      await _stopEngineIntentionally();
    }
    await clearSavedState(bookPath, suffix: storageKeySuffix);
  }

  /// Persists speech state to disk when leaving a book or when the app goes to background.
  /// All state values are read synchronously before awaits so an immediate
  /// dispose() call cannot interrupt or corrupt the save.
  Future<void> saveState() async {
    if (_currentBookPath.isEmpty || _isDisposed) return;

    final String bookPath = _currentBookPath;
    final String suffix = storageKeySuffix;
    final bool aktiivinen = isSpeechActive && _currentFullText.trim().isNotEmpty;
    final bool paused = isPaused;
    final int wordStart = _currentWordStart;
    final String word = currentWord.trim().isNotEmpty
        ? currentWord.trim()
        : (aktiivinen
            ? (computeWordJump(_currentFullText, wordStart, 0)?.word ?? '')
            : '');
    final int pageNumber = _currentPageNumber;
    final String lang = _selectedLanguageCode;
    final double progress = _currentFullText.isNotEmpty
        ? (wordStart / _currentFullText.length).clamp(0.0, 1.0)
        : _currentProgressRatio;

    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _hashPath(bookPath, suffix: suffix);

      await prefs.setBool('tts_active_$key', aktiivinen);
      await prefs.setBool('tts_paused_$key', paused);
      await prefs.setInt('tts_offset_$key', wordStart);
      await prefs.setString('tts_word_$key', word);
      await prefs.setInt('tts_page_$key', pageNumber);
      await prefs.setString('tts_lang_$key', lang);
      await prefs.setDouble('tts_progress_$key', progress);
    } catch (_) {}
  }

  /// Clears the saved speech state
  Future<void> clearSavedState(String bookPath, {String suffix = ''}) async {
    if (bookPath.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _hashPath(bookPath, suffix: suffix);
      await prefs.remove('tts_active_$key');
      await prefs.remove('tts_paused_$key');
      await prefs.remove('tts_offset_$key');
      await prefs.remove('tts_word_$key');
      await prefs.remove('tts_page_$key');
      await prefs.remove('tts_lang_$key');
      await prefs.remove('tts_progress_$key');
    } catch (_) {}
  }

  /// Restores the saved speech state when opening a book
  static Future<Map<String, dynamic>?> loadSavedState(
    String bookPath, {
    String suffix = '',
  }) async {
    if (bookPath.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _hashPath(bookPath, suffix: suffix);
      final bool? aktiivinen = prefs.getBool('tts_active_$key');
      if (aktiivinen == true) {
        return {
          'active': true,
          'paused': prefs.getBool('tts_paused_$key') ?? true,
          'offset': prefs.getInt('tts_offset_$key') ?? 0,
          'word': prefs.getString('tts_word_$key') ?? '',
          'page': prefs.getInt('tts_page_$key') ?? 1,
          'lang': prefs.getString('tts_lang_$key') ?? 'auto',
          'progress': prefs.getDouble('tts_progress_$key') ?? 0.0,
        };
      }
    } catch (_) {}
    return null;
  }

  /// Applies the saved speech state and resolves the exact word and relative position.
  /// Updates [stateNotifier] before [currentWordNotifier] so the highlight is visible
  /// from the very first frame. Returns the resolved word and position.
  ({int start, int end, String word, double ratio})? applyRestoredState({
    required String bookPath,
    required int pageNumber,
    required String teksti,
    required int offset,
    required String word,
    required bool wasPaused,
    String lang = 'auto',
  }) {
    _currentBookPath = bookPath;
    _currentPageNumber = pageNumber;
    _lastStoppedPageNumber = 0;
    _currentFullText = teksti;
    _selectedLanguageCode = lang;
    if (teksti.trim().isEmpty) {
      stateNotifier.value = BookTtsState.idle;
      currentWordNotifier.value = '';
      progressNotifier.value = 0.0;
      return null;
    }
    final int clampedOffset = (offset >= 0 && offset < teksti.length) ? offset : 0;
    final sanaTieto = computeWordJump(teksti, clampedOffset, 0);
    final String resolvedWord = word.trim().isNotEmpty
        ? word.trim()
        : (sanaTieto?.word ?? '');
    _currentWordStart = sanaTieto?.start ?? clampedOffset;
    _currentWordEnd = sanaTieto?.end ?? (_currentWordStart + resolvedWord.length);
    _currentProgressRatio = (_currentWordStart / teksti.length).clamp(0.0, 1.0);
    progressNotifier.value = _currentProgressRatio;
    stateNotifier.value = wasPaused ? BookTtsState.paused : BookTtsState.playing;
    currentWordNotifier.value = resolvedWord;
    _updateLanguageForSpeech(teksti: teksti);
    return (
      start: _currentWordStart,
      end: _currentWordEnd,
      word: resolvedWord,
      ratio: _currentProgressRatio,
    );
  }

  void dispose() {
    _isDisposed = true;
    _cancelWatchdog();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    stateNotifier.removeListener(_updateMediaSession);
    speechRateNotifier.removeListener(_onGlobalSpeechRateChanged);
    if (identical(_activeInstance, this)) {
      _activeInstance = null;
      _updateKeepScreenOn();
      if (Platform.isAndroid) {
        try {
          _ttsMediaChannel
              .invokeMethod('updateMediaState', {'state': 'idle', 'title': ''})
              .then((_) {}, onError: (_) {});
        } catch (_) {}
      }
      try {
        _intentionalStop = true;
        _flutterTts.stop().then((_) {}, onError: (_) {});
      } catch (_) {}
    }
    stateNotifier.dispose();
    currentWordNotifier.dispose();
    progressNotifier.dispose();
    sleepTimerRemainingNotifier.dispose();
    sleepAtEndOfChapterNotifier.dispose();
  }
}
