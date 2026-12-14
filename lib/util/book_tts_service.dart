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

/// Tekstinpätkä (chunk) pitkän tekstin turvallista ja pätkittäistä TTS-lentoa varten.
/// Androidin TextToSpeech rajoittaa yksittäisen syötteen enintään 4000 merkkiin.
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

/// Tuettu TTS-kieli (Suomi, Englanti, Ruotsi, Saksa, Ranska, Espanja, Italia ja Automaattinen).
class TtsLanguage {
  final String code; // esim. 'auto', 'fi-FI', 'en-US', 'sv-SE', 'de-DE', 'fr-FR', 'es-ES', 'it-IT'
  final String name; // esim. 'Suomi', 'Englanti (English)'
  final String flag; // esim. '🇫🇮', '🇬🇧'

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

/// Älykäs puhepalvelu e-kirjojen ääneen lukuun (TTS).
/// Tukee automaattista kielen tunnistusta (Suomi, Englanti, Ruotsi, Saksa, Ranska, Espanja, Italia),
/// taulukoiden ja kuvien tunnistusta, pause/jatka-tilojen hallintaa (jatkaa lauseen alusta),
/// puhenopeuden säätöä, lukukohdan muistamista sekä sanakohtaista edistymistä.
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

  /// Kaikki BookTtsService-instanssit (myös 2-näkymän tilan 1. ja 2. näkymä) jakavat
  /// YHDEN FlutterTts-instanssin. FlutterTts rekisteröi MethodChannel('flutter_tts')-
  /// kuuntelijan vain konstruktorissaan, joten toisen FlutterTts()-olion luonti ylikirjoittaisi
  /// kanavan ja hukkuisi kaikki speak.onStart / speak.onProgress / speak.onComplete -tapahtumat.
  static FlutterTts get _sharedTts {
    if (_sharedFlutterTts == null) {
      _sharedFlutterTts = FlutterTts();
      _rekisteroiJaetutHandlerit();
    } else if (!_sharedHandlersRegistered) {
      _rekisteroiJaetutHandlerit();
    }
    return _sharedFlutterTts!;
  }

  /// Nollaa välimuistetut laitteen TTS-äänet (kutsutaan esim. palattaessa Androidin TTS-asetuksista).
  static void nollaaAaniValimuisti() {
    _cachedVoices = null;
  }

  /// Nollaa puuttuvien kielipakettien ilmoitusmuistin tältä instanssilta.
  void nollaaPuuttuvatKieliIlmoitukset() {
    _ilmoitetutPuuttuvatKielet.clear();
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
    _rekisteroiMediaOhjain();
    stateNotifier.addListener(_paivitaMediaSession);
    speechRateNotifier.addListener(_onGlobalSpeechRateChanged);
  }

  /// Valinnainen tallennusavaimen pääte (esim. 'view2' 2-näkymän alemmalle TTS-instanssille).
  final String storageKeySuffix;

  FlutterTts get _flutterTts => _sharedTts;
  final ValueNotifier<BookTtsState> stateNotifier = ValueNotifier(BookTtsState.idle);
  final ValueNotifier<String> currentWordNotifier = ValueNotifier('');
  final ValueNotifier<double> progressNotifier = ValueNotifier(0.0);
  final ValueNotifier<Duration?> sleepTimerRemainingNotifier = ValueNotifier(null);
  final ValueNotifier<bool> sleepAtEndOfChapterNotifier = ValueNotifier(false);

  /// Globaali puhenopeuden tila (0.2 .. 1.0, jossa 0.5 = 1.0x normaalinopeus Androidissa).
  static const String _speechRatePrefKey = 'tts_speech_rate_global';
  static final ValueNotifier<double> speechRateNotifier = ValueNotifier<double>(0.5);
  static bool _speechRateLoaded = false;

  /// Pidä näyttö päällä TTS-puheen aikana (estää automaattisen näytönsammutuksen).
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

  // Takaisinkutsut UI:lle
  final void Function(String word, int startOffset, int endOffset)? onWordSpoken;
  final void Function(double ratio, String word)? onProgressRatio;
  final VoidCallback? onPageFinished;
  final void Function(String message)? onError;
  final void Function(String languageCode, String languageName)? onMissingLanguagePack;
  final VoidCallback? onSleepTimerTriggered;

  final Set<String> _ilmoitetutPuuttuvatKielet = {};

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

  // Kielen hallinta
  String _selectedLanguageCode = 'auto'; // käyttäjän valinta ('auto' tai kielikoodi)
  String _activeLanguageCode = 'fi-FI';   // puhekoneelle tällä hetkellä asetettu kieli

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
  void nollaaViimeisinPysaytettySivu() {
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
    final canonical = BookStorageService.normalisoiTunniste(path);
    final raw = suffix.isEmpty ? canonical : '$canonical::$suffix';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 32);
  }

  /// Hakee tallennetun puhenopeuden (oletus 0.5 = 1.0x normaali).
  static Future<double> haePuhenopeus() async {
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

  /// Tallentaa uuden puhenopeuden (0.2 .. 1.0). Vaikuttaa heti seuraavaan TTS-puheeseen.
  static Future<void> asetaPuhenopeus(double uusiNopeus) async {
    final clamped = uusiNopeus.clamp(0.2, 1.0);
    speechRateNotifier.value = clamped;
    _speechRateLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_speechRatePrefKey, clamped);
    } catch (_) {}
  }

  /// Muotoilee puhenopeuden (0.2..1.0) selkeäksi kertoimeksi (esim. "1.0x (100%)").
  static String muotoilePuhenopeus(double rate) {
    final kerroin = rate * 2.0;
    final prosentti = (rate * 200).round();
    return '${kerroin.toStringAsFixed(1)}x ($prosentti%)';
  }

  void _onGlobalSpeechRateChanged() {
    if (_isInitialized) {
      _flutterTts.setSpeechRate(speechRateNotifier.value);
    }
  }

  static void _rekisteroiMediaOhjain() {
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
            await active.siirrySanoja(3);
            break;
          case 'prev':
            await active.siirrySanoja(-3);
            break;
        }
      });
    } catch (_) {}
  }

  static Future<void> haePidetaankoNayttoPaalla() async {
    if (_keepScreenOnLoaded) return;
    _keepScreenOnLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      keepScreenOnNotifier.value = prefs.getBool(_keepScreenOnPrefKey) ?? true;
    } catch (_) {}
  }

  static Future<void> asetaPidetaankoNayttoPaalla(bool paalla) async {
    _keepScreenOnLoaded = true;
    keepScreenOnNotifier.value = paalla;
    _paivitaNaytonPito();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keepScreenOnPrefKey, paalla);
    } catch (_) {}
  }

  static void _paivitaNaytonPito() {
    final active = _activeInstance;
    final bool shouldKeepOn = keepScreenOnNotifier.value &&
        active != null &&
        !active._isDisposed &&
        active.state == BookTtsState.playing;
    if (shouldKeepOn != _screenWakeActive) {
      _screenWakeActive = shouldKeepOn;
      ScreenWakeHelper.asetaNayttoPaalle(shouldKeepOn);
    }
  }

  void _paivitaMediaSession() {
    _paivitaNaytonPito();
    if (!Platform.isAndroid || _isDisposed) return;
    final stateName = state == BookTtsState.playing
        ? 'playing'
        : (state == BookTtsState.paused ? 'paused' : 'idle');
    final title = _currentBookPath.isNotEmpty
        ? BookStorageService.puraTiedostonimi(_currentBookPath)
        : 'fepubreader';
    try {
      _ttsMediaChannel
          .invokeMethod('updateMediaState', {'state': stateName, 'title': title})
          .then((_) {}, onError: (_) {});
    } catch (_) {}
  }

  /// Asettaa uniajastimen (esim. 15 / 30 / 45 / 60 min). Kun aika täyttyy,
  /// puhe pysähtyy (Pause) ja lukukohta tallentuu levylle automaattisesti.
  void asetaUniajastin(Duration? kesto) {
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
          await tallennaTila();
        }
        onSleepTimerTriggered?.call();
      } else {
        sleepTimerRemainingNotifier.value = Duration(seconds: current.inSeconds - 1);
      }
    });
  }

  /// Asettaa uniajastimen pysähtymään nykyisen luvun/sivun loppuun.
  void asetaUniajastinLuvunLoppuun(bool paalla) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isDisposed) return;
    sleepTimerRemainingNotifier.value = null;
    sleepAtEndOfChapterNotifier.value = paalla;
  }

  /// Peruuttaa aktiivisen uniajastimen.
  void peruutaUniajastin() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isDisposed) return;
    sleepTimerRemainingNotifier.value = null;
    sleepAtEndOfChapterNotifier.value = false;
  }

  static String muotoileUniajastin(Duration d) {
    final int mins = d.inMinutes;
    final int secs = d.inSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  /// Etsii valitun tekstinpätkän ("Lue tästä kohdasta") aloitusoffsetin
  /// valmistellusta puhetekstistä lähinnä [vihjeRatio]-kohtaa.
  static int etsiValitunTekstinOffset(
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
        return etsiPysaytyssananAlku(kokoPuheTeksti, best);
      }
    }
    return 0;
  }

  Future<void> _ilmoitaSivuValmis() async {
    if (_isDisposed) return;
    if (sleepAtEndOfChapterNotifier.value) {
      sleepAtEndOfChapterNotifier.value = false;
      stateNotifier.value = BookTtsState.paused;
      await tallennaTila();
      onSleepTimerTriggered?.call();
      return;
    }
    stateNotifier.value = BookTtsState.idle;
    currentWordNotifier.value = '';
    onPageFinished?.call();
  }

  /// Etsii suoraan pysäytyssanan (sananAlkuOffset) tarkan alun tekstistä.
  static int etsiPysaytyssananAlku(String teksti, int sananAlkuOffset) {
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

  /// Laskee uuden sanan sijainnin (start, end, word), kun siirrytään [sanamaara] sanaa
  /// taaksepäin (esim. -3) tai eteenpäin (esim. +3) nykyisestä kohdasta [nykyinenOffset].
  static ({int start, int end, String word})? laskeSanaSiirtyma(
    String teksti,
    int nykyinenOffset,
    int sanamaara,
  ) {
    if (teksti.trim().isEmpty) return null;

    final wordRegex = RegExp(r'[\p{L}\p{N}]+', unicode: true);
    final matches = wordRegex.allMatches(teksti).toList();
    if (matches.isEmpty) return null;

    final int clampedOffset = nykyinenOffset.clamp(0, teksti.length);

    // Etsitään nykyistä offsetia vastaava tai seuraava sana-indeksi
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

  /// Etsii annetun pysäytyssanan (sananAlkuOffset) lauseen alun tekstistä.
  /// Jos lauseen alkua ei löydy kohtuulliselta etäisyydeltä, palauttaa pysäytyssanan alun.
  static int etsiLauseenTaiSananAlku(
    String teksti,
    int sananAlkuOffset, {
    int maxEtsintaMatka = 350,
  }) {
    if (teksti.isEmpty || sananAlkuOffset <= 0) return 0;
    if (sananAlkuOffset >= teksti.length) return 0;

    final RegExp valimerkkiTaiVali = RegExp(r'[\s.!?\n,;:\-\u2013\u2014]');

    // 1. Varmistetaan että ollaan pysäytyssanan alussa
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

    // 2. Etsitään taaksepäin edellisen lauseen päättävä merkki (., !, ?, \n)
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
      // Ollaan tekstin ensimmäisessä lauseessa ja etäisyys alkuun <= maxEtsintaMatka
      ehdokasAlku = 0;
    }

    if (ehdokasAlku != -1) {
      // Siirrytään lauseen ensimmäisen varsinaisen sanan alkuun (ohitetaan välilyönnit ja pisteet)
      while (ehdokasAlku < sananAlku && valimerkkiTaiVali.hasMatch(teksti[ehdokasAlku])) {
        ehdokasAlku++;
      }
      if (ehdokasAlku >= 0 && ehdokasAlku <= sananAlku) {
        return ehdokasAlku;
      }
    }

    // Jos lauseen alkua ei löytynyt, aloitetaan suoraan pysäytyssanasta
    return sananAlku;
  }

  /// Tunnistaa tekstin kielen luonnollisten stop-sanojen esiintyvyyden perusteella.
  /// Tukee suomea, englantia, ruotsia, saksaa, ranskaa, espanjaa ja italiaa.
  static String tunnistaTekstinKieli(String teksti) {
    if (teksti.trim().isEmpty) return 'fi-FI';

    // Otetaan ensimmäiset 200 sanaa analyysiin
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

  /// Jakaa pitkän tekstin pienempiin, luonnollisiin lause-/kappaleosiin (enintään ~1500 merkkiä).
  /// Tämä estää Androidin TextToSpeech 4000 merkin rajan ylittymisen ja mykistymisen.
  static List<TtsChunk> jaaTekstiOsiin(String fullText, {int maxChunkLength = 1500}) {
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
        // Etsitään lauseraja: piste, huutomerkki, kysymysmerkki tai rivinvaihto
        int splitIndex = -1;
        for (int i = end; i > start + (maxChunkLength ~/ 2); i--) {
          final c = fullText[i - 1];
          if (c == '.' || c == '!' || c == '?' || c == '\n') {
            splitIndex = i;
            break;
          }
        }

        // Jos ei lauserajaa löydy, etsitään pilkku, puolipiste tai väli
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
      // Ohitetaan tyhjät tilat chunkin alusta
      while (start < fullText.length && fullText[start] == ' ') {
        start++;
      }
    }

    return chunks;
  }

  /// Palauttaa käyttäjän suosikkiäänen nimen annetulle kielelle (esim. 'en-us'), jos asetettu.
  static Future<String?> haeSuosikkiAani(String targetLocale) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'tts_pref_voice_${targetLocale.replaceAll('_', '-').toLowerCase()}';
      final saved = prefs.getString(key);
      return (saved != null && saved.trim().isNotEmpty) ? saved.trim() : null;
    } catch (_) {
      return null;
    }
  }

  /// Tallentaa käyttäjän suosikkiäänen nimen annetulle kielelle (null = automaattinen).
  static Future<void> asetaSuosikkiAani(String targetLocale, String? voiceName) async {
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

  /// Palauttaa kaikki asennetut äänet annetulle kieliperheelle (offline-äänet ensin).
  static List<Map<String, String>> suodataAsennetutAanetKielelle(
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

  /// Valitsee annetuista Android/iOS TTS-äänistä luotettavimman paikallisen (offline) äänen
  /// kohdekielelle (esim. 'en-US' -> paikallinen 'en-US' tai toissijaisesti paikallinen 'en-GB').
  /// Estää Androidin yleisen bugin, jossa asentamaton tai verkkoääni hyväksytään setLanguage()-kutsussa
  /// mutta kaatuu hiljaa muutaman sekunnin päästä speak()-kutsussa.
  static Map<String, String>? valitseParasPaikallinenAani(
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

    // Suodatetaan pois selkeästi asentamattomat äänet
    final asennetut = voices.where((v) => !onAsentamaton(v)).toList();
    if (asennetut.isEmpty) return null;

    // 0. Käyttäjän itse valitsema asennettu suosikkiääni
    if (preferredVoiceName != null && preferredVoiceName.isNotEmpty) {
      for (final v in asennetut) {
        if ((v['name'] ?? '') == preferredVoiceName) {
          return v;
        }
      }
    }

    // 1. Täsmällinen locale + offline-ääni
    for (final v in asennetut) {
      if (normVoiceLocale(v) == normTarget && onOffline(v)) {
        return v;
      }
    }

    // 2. Saman kielen (esim. en-GB, en-AU) offline-ääni
    for (final v in asennetut) {
      final loc = normVoiceLocale(v);
      if ((loc == targetLang || loc.startsWith('$targetLang-')) && onOffline(v)) {
        return v;
      }
    }

    // 3. Täsmällinen locale (vaikka verkkoääni, jos offline-ääntä ei ole)
    for (final v in asennetut) {
      if (normVoiceLocale(v) == normTarget) {
        return v;
      }
    }

    // 4. Saman kielen mikä tahansa asennettu ääni
    for (final v in asennetut) {
      final loc = normVoiceLocale(v);
      if (loc == targetLang || loc.startsWith('$targetLang-')) {
        return v;
      }
    }

    return null;
  }

  /// Palauttaa true, jos annetulle kielelle (esim. 'en-US' tai saman kielen variantti 'en-GB')
  /// löytyy oikeasti paikallisesti asennettu offline-ääni.
  static bool onkoPaikallinenAaniAsennettu(
    List<Map<String, String>> voices,
    String targetLocale,
  ) {
    final paras = valitseParasPaikallinenAani(voices, targetLocale);
    if (paras == null) return false;
    final netReq = (paras['network_required'] ?? '0').trim().toLowerCase();
    return netReq != '1' && netReq != 'true';
  }

  /// Avaa Androidin virallisen TTS-äänipakettien latausnäkymän (ACTION_INSTALL_TTS_DATA).
  /// Nollaa äänivälimuistin, jotta uudet ladatut äänet tunnistetaan heti palatessa.
  static Future<bool> avaaTtsAaniLataus({BuildContext? context}) async {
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
      debugPrint('TTS äänilatauksen avaus epäonnistui: $e');
      return false;
    }
  }

  /// Avaa Androidin TTS-asetukset (TTS_SETTINGS), joissa käyttäjä voi ladata,
  /// vaihtaa puhemoottoria sekä poistaa turhia äänipaketteja.
  static Future<bool> avaaTtsAsetukset({BuildContext? context}) async {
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
      debugPrint('TTS-asetusten avaus epäonnistui: $e');
      return false;
    }
  }

  /// Palauttaa käyttäjäystävällisen kielen nimen koodille (esim. 'en-US' -> '🇬🇧 Englanti (English)').
  static String haeKielenNimi(String code) {
    final match = tuetutTtsKielet.firstWhere(
      (l) => l.code.toLowerCase() == code.toLowerCase(),
      orElse: () => TtsLanguage(code: code, name: code, flag: '🗣️'),
    );
    return '${match.flag} ${match.name}';
  }

  /// Tarkistaa kunkin tuetun kielen paikallisen offline-äänipaketin asennustilan.
  /// Käyttää aina jaettua [_sharedTts]-instanssia eikä koskaan luo uutta FlutterTts()-oliota.
  static Future<Map<String, bool>> tarkistaAsennetutKielet({bool pakotaPaivitys = false}) async {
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
        bool asennettu = parsed.isNotEmpty && onkoPaikallinenAaniAsennettu(parsed, kieli.code);
        if (!asennettu) {
          try {
            final inst = await tts
                .isLanguageInstalled(kieli.code)
                .timeout(const Duration(milliseconds: 500), onTimeout: () => false);
            if (inst == true) asennettu = true;
          } catch (_) {}
        }
        // Jos getVoices ei vielä palauttanut listaa (TTS-moottori käynnistyy),
        // tarkistetaan isLanguageAvailable jottei olemassa olevaa kieltä väitetä puuttuvaksi.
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

  void _peruWatchdog() {
    _startWatchdogTimer?.cancel();
    _startWatchdogTimer = null;
  }

  void _kaynnistaWatchdog() {
    _peruWatchdog();
    _speechConfirmedStarted = false;
    _startWatchdogTimer = Timer(const Duration(seconds: 6), () {
      if (_isDisposed || !identical(_activeInstance, this)) return;
      if (state == BookTtsState.playing && !_speechConfirmedStarted) {
        debugPrint('TTS watchdog: puhe ei käynnistynyt 6 sekunnissa ($_activeLanguageCode)');
        _kasitteleTtsVirhe('Puhemoottori ei vastannut ajoissa');
      }
    });
  }

  Future<void> _kasitteleTtsVirhe(String rawMsg) async {
    _peruWatchdog();
    if (_isDisposed || !identical(_activeInstance, this)) return;
    if (state != BookTtsState.playing) return;

    // Yritetään kerran automaattista toipumista järjestelmän oletusäänellä / lyhyellä kielikoodilla
    if (!_fallbackRetriedForChunk && _chunks.isNotEmpty && _currentChunkIndex < _chunks.length) {
      _fallbackRetriedForChunk = true;
      debugPrint('TTS virhe ($rawMsg), yritetään automaattista palautusta oletusäänellä...');
      try {
        await _pysaytaMoottoriTarkoituksella();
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
          await _puhuNykyinenChunk(aloitusOffsetInsideChunk: _currentChunkSubOffset);
          return;
        }
      } catch (e) {
        debugPrint('TTS automaattinen palautus epäonnistui: $e');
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

  /// Rekisteröi kerran jaetun FlutterTts-instanssin alustatapahtumat ja reitittää ne
  /// aina parhaillaan aktiiviselle BookTtsService-instanssille (näkymä 1 tai 2).
  static void _rekisteroiJaetutHandlerit() {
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
      debugPrint('TTS Virheilmoitus: $msg');
      final active = _activeInstance;
      if (active != null && !active._isDisposed) {
        active._kasitteleTtsVirhe(msg?.toString() ?? 'Tuntematon TTS-virhe');
      }
    });
  }

  Future<void> _pysaytaMoottoriTarkoituksella() async {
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
    _peruWatchdog();
  }

  void _onPlatformProgress(String text, int start, int end, String word) {
    if (state != BookTtsState.playing) return;
    _speechConfirmedStarted = true;
    _peruWatchdog();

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
    _peruWatchdog();
    _fallbackRetriedForChunk = false;
    // Siirrytään seuraavaan chunkiin, jos niitä on jäljellä
    if (_currentChunkIndex + 1 < _chunks.length) {
      _currentChunkIndex++;
      _puhuNykyinenChunk();
    } else {
      // Kaikki teksti luettu
      _ilmoitaSivuValmis();
    }
  }

  void _onPlatformCancel() {
    if (_intentionalStop) {
      _intentionalStop = false;
      return;
    }
    // Jos uuden näkymän/pätkän speak.onStart ei ole vielä saapunut tai olemme juuri
    // pysäyttäneet edellisen puheen tarkoituksella (esim. vaihdettaessa näkymästä 1 näkymään 2),
    // Androidin viiveellä lähettämä speak.onCancel kuuluu edelliselle stop()-kutsulle
    // eikä saa keskeyttää uutta käynnistyvää puhetta.
    if (!_speechConfirmedStarted) {
      return;
    }
    final ignoreUntil = _ignoreCancelUntil;
    if (ignoreUntil != null && DateTime.now().isBefore(ignoreUntil)) {
      return;
    }
    _peruWatchdog();
    // Jos järjestelmä keskeytti puheen ulkoisesti (esim. puhelu/audiofokus),
    // siirrytään tauolle jotta lukemista voi jatkaa samasta kohdasta
    if (state == BookTtsState.playing) {
      stateNotifier.value = BookTtsState.paused;
      tallennaTila();
    }
  }

  Future<void> _initTts() async {
    if (_isInitialized) return;
    try {
      // HUOM: Ei kutsuta setSilence(0), koska flutter_tts 4.2.5 Android-pluginissa
      // setSilence-haarasta puuttuu result.success(), mikä jumittaa Futuren ikuisesti!
      final tts = _sharedTts;

      final rate = _speechRateLoaded ? speechRateNotifier.value : await haePuhenopeus();
      await tts.awaitSpeakCompletion(false);
      await tts.setSpeechRate(rate);
      await tts.setPitch(1.0);
      await tts.setVolume(1.0);

      _isInitialized = true;
    } catch (e) {
      debugPrint('TTS Alustusvirhe: $e');
      _isInitialized = true;
    }
  }

  Future<List<Map<String, String>>> _haeLaitteenAanet({bool pakotaPaivitys = false}) async {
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

  /// Päivittää puhekielen ja suosii paikallisesti asennettua offline-ääntä.
  /// Jos paikallinen äänipaketti puuttuu ja [ilmoitaPuuttuva] on tosi, ilmoittaa siitä UI:lle.
  Future<void> _paivitaKieliPuheelle({
    String? teksti,
    bool ilmoitaPuuttuva = false,
  }) async {
    String kohde = _selectedLanguageCode;
    if (kohde == 'auto') {
      kohde = (teksti != null && teksti.isNotEmpty)
          ? tunnistaTekstinKieli(teksti)
          : 'fi-FI';
    }
    _activeLanguageCode = kohde;

    try {
      // 1. Etsitään ensin paikallisesti asennettu offline-ääni (esim. en-US tai en-GB)
      final aanet = await _haeLaitteenAanet();
      final bool offlineAsennettu = aanet.isNotEmpty && onkoPaikallinenAaniAsennettu(aanet, kohde);

      // Tarkistetaan puuttuvan kielipaketin tilanne Androidissa ilman vääriä hälytyksiä:
      // flutter_tts:n isLanguageInstalled tarkistaa vain ensimmäisen äänen, joten luotetaan
      // ensisijaisesti koko äänilistaan sekä isLanguageAvailable-tulokseen.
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

        if (!kieliKaytettavissa && !_ilmoitetutPuuttuvatKielet.contains(kohde)) {
          _ilmoitetutPuuttuvatKielet.add(kohde);
          onMissingLanguagePack?.call(kohde, haeKielenNimi(kohde));
        }
      }

      final preferredVoice = await haeSuosikkiAani(kohde);
      final parasAani = valitseParasPaikallinenAani(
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

      // 2. Fallback: normaali setLanguage-ketju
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
      debugPrint('Kielen asetusvaroitus ($kohde): $e');
    }
  }

  /// Käyttäjän manuaalinen kielivalinta
  Future<void> asetaValittuKieli(String kieliKoodi, {String? teksti}) async {
    await _initFuture.timeout(const Duration(seconds: 2), onTimeout: () {});
    _selectedLanguageCode = kieliKoodi;
    _ilmoitetutPuuttuvatKielet.clear();
    await _paivitaKieliPuheelle(
      teksti: teksti ?? _currentFullText,
      ilmoitaPuuttuva: true,
    );
    await tallennaTila();
  }

  /// Avaa kielen, puhenopeuden ja uniajastimen valintaikkunan käyttäjälle
  Future<String?> avaaKielivalikko(BuildContext context) async {
    final double alkuNopeus = speechRateNotifier.value;
    final valittu = await avaaKielivalitsin(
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
      await asetaValittuKieli(valittu);
      if (wasPlaying) {
        await resume();
      }
      return aktiivinenKieliNimi;
    } else if (nopeusMuuttui && state == BookTtsState.playing && _currentFullText.trim().isNotEmpty) {
      // Käynnistetään nykyinen puhekohta uudelleen, jotta uusi puhenopeus tulee voimaan heti
      final int jatkoOffset = etsiPysaytyssananAlku(_currentFullText, _currentWordStart);
      await aloitaTaiJatkaPuhetta(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: jatkoOffset,
      );
    }
    return null;
  }

  /// Rakentaa uudelleenkäytettävän "Pidä näyttö päällä puheen aikana" -kytkimen.
  static Widget rakennaNaytonPitoKytkin() {
    if (!_keepScreenOnLoaded) {
      haePidetaankoNayttoPaalla();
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
        onChanged: (val) => asetaPidetaankoNayttoPaalla(val),
      ),
    );
  }

  static Future<String> haeOletusTtsKieli() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('tts_default_language_global') ?? 'auto';
    } catch (_) {
      return 'auto';
    }
  }

  static Future<void> asetaOletusTtsKieli(String code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('tts_default_language_global', code);
    } catch (_) {}
  }

  /// Rakennetaan uudelleenkäytettävä puhenopeuden säätöliukujana-widget (asetuksiin ja pikavalikkoon).
  static Widget rakennaPuhenopeusSaadin() {
    if (!_speechRateLoaded) {
      haePuhenopeus();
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
                      muotoilePuhenopeus(currentRate),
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
                      onPressed: () => asetaPuhenopeus(0.5),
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
                  label: muotoilePuhenopeus(currentRate),
                  onChanged: (double newVal) {
                    asetaPuhenopeus(newVal);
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
                      onPressed: () => avaaTtsAaniLataus(context: context),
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
                      onPressed: () => avaaTtsAsetukset(context: context),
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

  /// Hakee laitteelta kaikki annettuun kieleen sopivat asennetut äänet.
  static Future<List<Map<String, String>>> haeKielenAanet(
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
      return suodataAsennetutAanetKielelle(parsed, targetLocale);
    } catch (_) {
      return const [];
    }
  }

  static String _koekuunteluTeksti(String locale) {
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

  /// Soittaa lyhyen esikuuntelun valitulla äänellä.
  static Future<void> koekuunteleAani({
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
      await _sharedTts.speak(_koekuunteluTeksti(locale));
    } catch (e) {
      debugPrint('Äänen koekuunteluvirhe: $e');
    }
  }

  /// Avaa kielen sisäisen äänivalitsimen, jossa käyttäjä voi selata asennettuja
  /// ääniä, koekuunnella niitä ja valita suosikkiäänen kyseiselle kielelle.
  static Future<String?> avaaAanivalitsin(
    BuildContext context, {
    required String kieliKoodi,
    required String kieliNimi,
    List<Map<String, String>>? voicesOverride,
  }) async {
    final voices = voicesOverride ?? await haeKielenAanet(kieliKoodi);
    String? currentPref = await haeSuosikkiAani(kieliKoodi);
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
                              avaaTtsAaniLataus(context: context);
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
                              await asetaSuosikkiAani(kieliKoodi, null);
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
                                onPressed: () => koekuunteleAani(
                                  locale: loc,
                                  voiceName: name,
                                ),
                              ),
                              if (isSel) const Icon(Icons.check, color: Colors.green),
                            ],
                          ),
                          onTap: () async {
                            await asetaSuosikkiAani(kieliKoodi, name);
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
                    avaaTtsAaniLataus(context: context);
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

  /// Staattinen dialogi kielivalinnalle, äänivalinnalle, asennustilalle, uniajastimelle ja puhenopeudelle
  static Future<String?> avaaKielivalitsin(
    BuildContext context, {
    required String nykyinenKoodi,
    BookTtsService? ttsInstance,
  }) async {
    await haePuhenopeus();
    await haePidetaankoNayttoPaalla();
    Map<String, bool> asennetut = await tarkistaAsennetutKielet(pakotaPaivitys: true);
    final Map<String, String?> suosikkiAanet = {};
    for (final k in tuetutTtsKielet) {
      if (k.code != 'auto') {
        suosikkiAanet[k.code] = await haeSuosikkiAani(k.code);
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
                                      nollaaAaniValimuisti();
                                      final tuoreet = await tarkistaAsennetutKielet(pakotaPaivitys: true);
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
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
                      child: rakennaPuhenopeusSaadin(),
                    ),
                    if (ttsInstance != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16.0, 2.0, 16.0, 8.0),
                        child: _rakennaUniajastinValitsin(ttsInstance),
                      ),
                    rakennaNaytonPitoKytkin(),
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
                                      final chosen = await avaaAanivalitsin(
                                        ctx,
                                        kieliKoodi: item.code,
                                        kieliNimi: item.name,
                                      );
                                      if (chosen != null && ctx.mounted) {
                                        final updatedPref = await haeSuosikkiAani(item.code);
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
                                          await ttsInstance._paivitaKieliPuheelle(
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
                                    onPressed: () => avaaTtsAaniLataus(context: ctx),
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

  static const Set<String> _ohitettavatHtmlTagit = {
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

  static const Set<String> _lohkoHtmlTagit = {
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

  static void _lisaaLohkoTauko(StringBuffer out) {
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

  static void _puraDomSolmuPuheeksi(dom.Node node, StringBuffer out) {
    if (node is dom.Comment) return;

    if (node is dom.Text) {
      out.write(node.text);
      return;
    }

    if (node is dom.Element) {
      final tag = (node.localName ?? '').toLowerCase();

      if (_ohitettavatHtmlTagit.contains(tag)) {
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
        // EPUB-kansikuvat ovat usein <svg><image .../></svg> -rakenteessa
        if (node.querySelector('image') != null) {
          out.write(' ... kuva ... ');
        }
        return;
      }

      if (tag == 'br') {
        out.write(' , ');
        return;
      }

      final bool onLohko = _lohkoHtmlTagit.contains(tag);
      final int pituusEnnen = out.length;

      for (final lapsi in node.nodes) {
        _puraDomSolmuPuheeksi(lapsi, out);
      }

      if (onLohko && out.length > pituusEnnen) {
        _lisaaLohkoTauko(out);
      }
      return;
    }

    // Document / DocumentFragment -> käydään lapset läpi
    for (final lapsi in node.nodes) {
      _puraDomSolmuPuheeksi(lapsi, out);
    }
  }

  /// Esikäsittelee HTML/XHTML-tekstin puhetta varten HTML5-DOM-parserilla (package:html):
  /// - Korjaa automaattisesti rikkinäiset tagit, sulkemattomat elementit ja HTML-entiteetit
  /// - Poistaa head/style/script/noscript/svg-lohkot DOM-puusta
  /// - Korvaa taulukot tekstillä "... taulukko ..." ja kuvat tekstillä "... kuva ..."
  /// - Muuntaa kappaleet ja otsikot luonnollisiin lauserytmeihin
  static String valmisteleTekstiPuheeksi(String rawHtml) {
    if (rawHtml.trim().isEmpty) return '';

    final dom.Document doc = html_parser.parse(rawHtml);
    final dom.Node juuri = doc.body ?? doc.documentElement ?? doc;

    final buffer = StringBuffer();
    _puraDomSolmuPuheeksi(juuri, buffer);

    String text = buffer.toString();

    // Korjataan mahdolliset mojibake-merkistövirheet ja kovavälit
    text = text.replaceAll('\u00A0', ' ');
    text = TextEncodingHelper.korjaaMerkistovirheet(text);

    // Siistitään ylimääräiset välimerkit ja tyhjät tilat
    text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
    text = text.replaceAll(RegExp(r' *\n *'), '\n');
    text = text.replaceAll(RegExp(r'(?:\.\s*\n){2,}'), '.\n');
    text = text.replaceAll(RegExp(r'\n{2,}'), '\n');
    text = text.trim();

    // Varmistetaan että tekstissä on oikeasti puhuttavaa (kirjaimia tai numeroita),
    // ettei pelkkiä tyhjiä pisteitä lähetetä Androidin TTS-moottorille
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) {
      return '';
    }

    return text;
  }

  /// Esikäsittelee PDF-sivun raakatekstin puhetta varten ILMAN HTML-parseria,
  /// jotta esim. teknisten kirjojen `<bean>`, `<script>`, `<style>`, `List<T>`
  /// tai `<email>` -merkinnät eivät koskaan katkaise tai poista sivun lopputekstiä.
  static String valmistelePdfTekstiPuheeksi(String rawPdfText) {
    if (rawPdfText.trim().isEmpty) return '';
    String text = rawPdfText.replaceAll('\u00A0', ' ');
    text = TextEncodingHelper.korjaaMerkistovirheet(text);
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

  /// Aloittaa tai jatkaa puhetta annetusta tekstistä.
  /// Jos toisen näkymän TTS-instanssi on parhaillaan äänessä, pysäyttää sen tauolle
  /// säilyttäen sen oman puhekohdan ja korostuksen.
  Future<void> aloitaTaiJatkaPuhetta({
    required String teksti,
    required String bookPath,
    required int pageNumber,
    int aloitusOffset = 0,
  }) async {
    if (_isDisposed) return;
    final int requestId = ++_playRequestId;

    // Pysäytetään mahdollisen toisen näkymän käynnissä oleva TTS tauolle (säilyttää sen kohdan)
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

    // Varmistetaan että jaetun flutter_tts-kanavan handlerit ovat rekisteröitynä
    _rekisteroiJaetutHandlerit();

    _currentBookPath = bookPath;
    _currentPageNumber = pageNumber;
    _lastStoppedPageNumber = 0;
    _currentFullText = teksti;
    _fallbackRetriedForChunk = false;

    if (teksti.trim().isEmpty) return;

    _peruWatchdog();
    _speechConfirmedStarted = false;
    await _pysaytaMoottoriTarkoituksella();
    if (_isDisposed || requestId != _playRequestId) return;

    // Asetetaan tuorein puhenopeus asetuksista
    final rate = await haePuhenopeus();
    try {
      await _flutterTts.setSpeechRate(rate).timeout(const Duration(seconds: 2), onTimeout: () => 0);
    } catch (_) {}

    // Päivitetään kieli ja paikallinen ääni automaattisesti tekstin perusteella
    await _paivitaKieliPuheelle(teksti: teksti, ilmoitaPuuttuva: true);
    if (_isDisposed || requestId != _playRequestId) return;

    _chunks = jaaTekstiOsiin(teksti);
    if (_chunks.isEmpty) return;

    // Etsitään chunk, josta aloitetaan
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

    // Päivitetään aloitussana heti näkymään ennen kuin TTS-moottorin ensimmäinen callback saapuu
    final ensiSana = laskeSanaSiirtyma(teksti, _currentWordStart, 0);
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

    await _puhuNykyinenChunk(aloitusOffsetInsideChunk: offsetInsideChunk);
  }

  Future<void> _puhuNykyinenChunk({int aloitusOffsetInsideChunk = 0}) async {
    if (_isDisposed) return;
    if (_currentChunkIndex >= _chunks.length) {
      _peruWatchdog();
      await _ilmoitaSivuValmis();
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
      // Tyhjä tai vain välimerkkejä sisältävä pätkä -> siirrytään seuraavaan
      if (_currentChunkIndex + 1 < _chunks.length) {
        _currentChunkIndex++;
        await _puhuNykyinenChunk();
      } else {
        _peruWatchdog();
        await _ilmoitaSivuValmis();
      }
      return;
    }

    try {
      await _flutterTts
          .setSpeechRate(speechRateNotifier.value)
          .timeout(const Duration(seconds: 2), onTimeout: () => 0);
      _kaynnistaWatchdog();
      final res = await _flutterTts
          .speak(spokenText)
          .timeout(const Duration(seconds: 5), onTimeout: () => 0);
      if (res != 1 && !_isDisposed && state == BookTtsState.playing && !_speechConfirmedStarted) {
        await _kasitteleTtsVirhe('speak palautti $res');
      }
    } catch (e) {
      debugPrint('Virhe speak-kutsussa: $e');
      await _kasitteleTtsVirhe(e.toString());
    }
  }

  /// Pysäyttää puheen väliaikaisesti (Pause)
  Future<void> pause() async {
    if (state != BookTtsState.playing) return;
    _playRequestId++;
    _peruWatchdog();
    await _pysaytaMoottoriTarkoituksella();
    if (!_isDisposed) {
      stateNotifier.value = BookTtsState.paused;
      await tallennaTila();
    }
  }

  /// Jatkaa puhetta tauon jälkeen suoraan pysäytyssanasta eteenpäin
  Future<void> resume() async {
    if (state != BookTtsState.paused) return;
    if (_currentFullText.trim().isEmpty) {
      stateNotifier.value = BookTtsState.idle;
      return;
    }
    final int jatkoOffset = etsiPysaytyssananAlku(_currentFullText, _currentWordStart);
    await aloitaTaiJatkaPuhetta(
      teksti: _currentFullText,
      bookPath: _currentBookPath,
      pageNumber: _currentPageNumber,
      aloitusOffset: jatkoOffset,
    );
  }

  /// Siirtyy [sanamaara] sanaa taaksepäin (esim. -3) tai eteenpäin (esim. +3).
  /// Jos puhe on käynnissä, jatkaa lukemista heti uudesta sanasta.
  /// Jos puhe on tauolla, päivittää maalattavan sanan ja keskityskohdan uuteen sanaan.
  Future<void> siirrySanoja(int sanamaara) async {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;

    final tulos = laskeSanaSiirtyma(_currentFullText, _currentWordStart, sanamaara);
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
      await aloitaTaiJatkaPuhetta(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: tulos.start,
      );
    } else {
      await tallennaTila();
    }
  }

  /// Laskee suhteellista kohtaa (0.0 .. 1.0) lähinnä olevan sanan tekstistä.
  static ({int start, int end, String word})? laskeSanaSuhteesta(
    String teksti,
    double ratio,
  ) {
    if (teksti.trim().isEmpty) return null;
    final clamped = ratio.clamp(0.0, 1.0);
    final int targetOffset = ((teksti.length - 1) * clamped).round().clamp(0, teksti.length - 1);
    return laskeSanaSiirtyma(teksti, targetOffset, 0);
  }

  /// Päivittää tekstin näkyvän selauskursorin ja vierityksen reaaliajassa
  /// kun käyttäjä vetää puhekohdan liukusäädintä (käynnistämättä TTS-moottoria kesken vedon).
  void esikatseleKohtaSuhteellisesti(double ratio) {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;
    final tulos = laskeSanaSuhteesta(_currentFullText, ratio);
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

  /// Siirtää puhutun kohdan suhteelliseen sijaintiin (0.0 .. 1.0) sivun/luvun sisällä.
  /// Jos puhe on käynnissä, jatkaa lukemista heti valitun kohdan sanasta.
  Future<void> siirryKohtaanSuhteellisesti(double ratio) async {
    if (!isSpeechActive || _currentFullText.trim().isEmpty) return;
    final tulos = laskeSanaSuhteesta(_currentFullText, ratio);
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
      await aloitaTaiJatkaPuhetta(
        teksti: _currentFullText,
        bookPath: _currentBookPath,
        pageNumber: _currentPageNumber,
        aloitusOffset: tulos.start,
      );
    } else {
      await tallennaTila();
    }
  }

  /// Rakentaa sivun alareunan leijuvan TTS-ohjainpalkin, kun puhe on päällä tai tauolla:
  /// - Ylärivillä näkyvä vedettävä puhekohdan selauskursori (Slider 0 % - 100 %) + aktiivinen sana
  /// - Alarivillä: Backward (-3 sanaa) | Play/Pause | Keltainen Puheasetukset/Nopeus | Stop | Forward (+3 sanaa)
  /// Tukee [compact]-tilaa ja [viewLabel]-tunnistetta 2-näkymän omille TTS-ohjaimille.
  Widget rakennaAlapalkinOhjain({
    VoidCallback? onResume,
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
                        ? const EdgeInsets.fromLTRB(10, 4, 10, 2)
                        : const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(compact ? 14 : 18),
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
                        // 1. Näkyvä vedettävä puhekohdan selauskursori (Slider)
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
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: compact ? 3.5 : 4.0,
                                      activeTrackColor: Colors.amberAccent,
                                      inactiveTrackColor: Colors.white24,
                                      thumbColor: Colors.amber,
                                      overlayColor: Colors.amber.withValues(alpha: 0.22),
                                      thumbShape: RoundSliderThumbShape(
                                        enabledThumbRadius: compact ? 6.5 : 8.0,
                                      ),
                                      overlayShape: RoundSliderOverlayShape(
                                        overlayRadius: compact ? 12.0 : 15.0,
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
                                        esikatseleKohtaSuhteellisesti(v);
                                      },
                                      onChangeEnd: (v) {
                                        setBarState(() {
                                          isDragging = false;
                                          dragValue = v;
                                        });
                                        siirryKohtaanSuhteellisesti(v);
                                      },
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
                        // 2. Ohjauspainikkeet: Backward | Play/Pause | Keltainen Puhenopeus & Kieli | Stop | Forward
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                              tooltip: '3 sanaa taaksepäin',
                              onPressed: () => siirrySanoja(-3),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                isPlaying
                                    ? Icons.pause_circle_filled
                                    : Icons.play_circle_filled,
                                color: isPlaying ? Colors.lightBlueAccent : Colors.lightGreenAccent,
                                size: 28,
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
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.record_voice_over,
                                color: Colors.amberAccent,
                                size: 26,
                              ),
                              tooltip: 'Puhenopeus, kieli ja äänipaketit',
                              onPressed: () async {
                                final valittu = await avaaKielivalikko(context);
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
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.stop_circle, color: Colors.redAccent, size: 26),
                              tooltip: 'Pysäytä puhe (Stop)',
                              onPressed: () => stop(),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.arrow_forward, color: Colors.white, size: 22),
                              tooltip: '3 sanaa eteenpäin',
                              onPressed: () => siirrySanoja(3),
                            ),
                          ],
                        ),
                        // 3. Aktiivisen uniajastimen tilamerkki (jos asetettu)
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
                                    ? 'Uniajastin: ${muotoileUniajastin(remaining)}'
                                    : 'Uniajastin: luvun loppuun';
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: InkWell(
                                    onTap: peruutaUniajastin,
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

  static Widget _rakennaUniajastinValitsin(BookTtsService tts) {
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
                          muotoileUniajastin(remaining),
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
                        onSelected: (_) => tts.peruutaUniajastin(),
                      ),
                      for (final mins in [15, 30, 45, 60])
                        ChoiceChip(
                          label: Text('$mins min', style: const TextStyle(fontSize: 11)),
                          selected: remaining != null &&
                              remaining.inMinutes >= mins - 1 &&
                              remaining.inMinutes <= mins,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => tts.asetaUniajastin(Duration(minutes: mins)),
                        ),
                      ChoiceChip(
                        label: const Text('Luvun loppuun', style: TextStyle(fontSize: 11)),
                        selected: endOfChapter,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => tts.asetaUniajastinLuvunLoppuun(true),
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

  /// Lopettaa puhemoodin kokonaan (Stop)
  Future<void> stop() async {
    _playRequestId++;
    _peruWatchdog();
    peruutaUniajastin();

    final bool pitaaPysayttaaMoottori =
        identical(_activeInstance, this) || state == BookTtsState.playing;
    final String bookPath = _currentBookPath;
    if (_currentPageNumber > 0) {
      _lastStoppedPageNumber = _currentPageNumber;
    }

    // Nollataan tila välittömästi synkronisesti ennen async-kutsuja, jottei
    // seuraava Start/Lue tästä -kutsu tai viivästynyt progress-tapahtuma näe vanhaa tilaa.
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

    // Pysäytetään yhteinen natiivi TTS-moottori vain, jos tämä instanssi on aktiivinen
    // (jottei toisen näkymän tauotetun tilan Stop katkaise toisen näkymän käynnissä olevaa puhetta).
    if (pitaaPysayttaaMoottori) {
      await _pysaytaMoottoriTarkoituksella();
    }
    await nollaaTallennettuTila(bookPath, suffix: storageKeySuffix);
  }

  /// Tallentaa puhetilan levylle poistuttaessa kirjasta tai sovelluksen siirtyessä taustalle.
  /// Kaikki tila-arvot luetaan synkronisesti ennen await-kutsuja, jotta heti perään kutsuttu
  /// dispose() ei voi keskeyttää tai häiritä tallennusta.
  Future<void> tallennaTila() async {
    if (_currentBookPath.isEmpty || _isDisposed) return;

    final String bookPath = _currentBookPath;
    final String suffix = storageKeySuffix;
    final bool aktiivinen = isSpeechActive && _currentFullText.trim().isNotEmpty;
    final bool paused = isPaused;
    final int wordStart = _currentWordStart;
    final String word = currentWord.trim().isNotEmpty
        ? currentWord.trim()
        : (aktiivinen
            ? (laskeSanaSiirtyma(_currentFullText, wordStart, 0)?.word ?? '')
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

  /// Nollaa tallennetun puhetilan
  Future<void> nollaaTallennettuTila(String bookPath, {String suffix = ''}) async {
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

  /// Palauttaa tallennetun puhetilan kirjaa avattaessa
  static Future<Map<String, dynamic>?> haeTallennettuTila(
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

  /// Asettaa tallennetun puhetilan ja ratkaisee tarkan sanan sekä suhteellisen sijainnin.
  /// Asettaa [stateNotifier]-tilan ennen [currentWordNotifier]-päivitystä, jotta korostus
  /// näkyy heti ensimmäisestä ruudusta lähtien. Palauttaa ratkaistun sanan ja sijainnin.
  ({int start, int end, String word, double ratio})? asetaPalautettuTila({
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
    final sanaTieto = laskeSanaSiirtyma(teksti, clampedOffset, 0);
    final String resolvedWord = word.trim().isNotEmpty
        ? word.trim()
        : (sanaTieto?.word ?? '');
    _currentWordStart = sanaTieto?.start ?? clampedOffset;
    _currentWordEnd = sanaTieto?.end ?? (_currentWordStart + resolvedWord.length);
    _currentProgressRatio = (_currentWordStart / teksti.length).clamp(0.0, 1.0);
    progressNotifier.value = _currentProgressRatio;
    stateNotifier.value = wasPaused ? BookTtsState.paused : BookTtsState.playing;
    currentWordNotifier.value = resolvedWord;
    _paivitaKieliPuheelle(teksti: teksti);
    return (
      start: _currentWordStart,
      end: _currentWordEnd,
      word: resolvedWord,
      ratio: _currentProgressRatio,
    );
  }

  void dispose() {
    _isDisposed = true;
    _peruWatchdog();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    stateNotifier.removeListener(_paivitaMediaSession);
    speechRateNotifier.removeListener(_onGlobalSpeechRateChanged);
    if (identical(_activeInstance, this)) {
      _activeInstance = null;
      _paivitaNaytonPito();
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
