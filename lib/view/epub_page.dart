import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:epub_plus/epub_plus.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:path/path.dart' as p;
import '../data/indexed_book_scanner.dart';
import '../util/book_navigation_helper.dart';
import '../util/book_storage_service.dart';
import '../util/bookmark_service.dart';
import '../util/book_tts_service.dart';
import '../util/jump_history_manager.dart';
import '../util/progressive_text_selector.dart';
import '../util/reader_settings_service.dart';
import '../util/reading_position_service.dart';
import '../util/text_action_helper.dart';
import '../util/text_encoding_helper.dart';
import '../util/voice_service.dart';
import 'toc_page_thumbnail_strip.dart';

class EpubLukuruutu extends StatefulWidget {
  final String tiedostoPolku;
  final int aloitusSivu; 
  final double aloitusScrollRatio;

  const EpubLukuruutu({
    super.key,
    required this.tiedostoPolku,
    required this.aloitusSivu,
    this.aloitusScrollRatio = 0.0,
  });

  @override
  State<EpubLukuruutu> createState() => _EpubLukuruutuState();
}

class _EpubLukuruutuState extends State<EpubLukuruutu> with WidgetsBindingObserver {
  late PageController _sivuOhjain;
  late PageController _sivuOhjain2;
  EpubBook? _kirja;
  List<EpubChapter> _kappaleet = [];
  bool _ladataan = true;
  int _nykyinenSivu = 1;
  int _nykyinenSivu2 = 1;
  bool _kaksiNayttoa = false;
  bool _nakyma2Kaytetty = false;
  int _aktiivinenNakyma = 1;
  int _valinnanNakyma = 1;
  double _fontSize = 18.0;
  bool _kokoNaytto = false;

  void _vaihdaKokoNaytto() {
    setState(() {
      _kokoNaytto = !_kokoNaytto;
    });
  }

  int get _kohdeNakyma => _kaksiNayttoa ? _aktiivinenNakyma : 1;
  BookTtsService get _aktiivinenTts => _kohdeNakyma == 2 ? _ttsService2 : _ttsService;

  void _asetaAktiivinenNakyma(int viewIndex) {
    final target = _kaksiNayttoa ? viewIndex : 1;
    if (_aktiivinenNakyma != target && mounted) {
      setState(() {
        _aktiivinenNakyma = target;
      });
    }
  }
  String _valittuEpubTeksti = '';
  String _viimeisinEiTyhjaEpubValinta = '';
  String? _paivitettyOtsikko;
  double _viimeisinScrollRatio = 0.0;
  bool _aloitusSijaintiPalautettu = false;

  // Hakuun liittyvät muuttujat
  bool _naytaHaku = false;
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _hakutulokset = []; 
  int _nykyinenHakuIndeksi = -1;
  String _hakuSana = "";
  
  // Vierityksen hallinta erikseen näkymille 1 ja 2 (estää ScrollController-törmäykset jaetussa ruudussa)
  final Map<int, ScrollController> _scrollControllersView1 = {};
  final Map<int, ScrollController> _scrollControllersView2 = {};

  // Välimuisti käsitellylle HTML:lle, esikatseluteksteille ja kuville (estää UI-säikeen jumiutumisen)
  final Map<int, String> _chapterHtmlCache = {};
  final Map<int, String> _chapterPreviewCache = {};
  final Map<int, bool> _chapterHasImageCache = {};
  final Map<String, String> _imageBase64Cache = {};

  // Progressiivinen tekstivalinta & 5s valintailmoitus & lausesäätimet
  ProgressiveSelectionResult? _progressiveResult;
  String? _valintaIlmoitus;
  Timer? _valintaAjastin;
  final ProgressiveTextSelector _progressiveSelector = ProgressiveTextSelector();
  final Map<int, TextSelectionScope> _chapterScopes = {};
  String _viimeisinValittuTeksti = '';

  // Puhepalvelut (TTS) erikseen näkymille 1 ja 2 (kummallakin oma puhekohta, korostus ja ohjain)
  late final BookTtsService _ttsService;
  late final BookTtsService _ttsService2;
  final GlobalKey _ttsAnchorKey1 = GlobalKey();
  final GlobalKey _ttsAnchorKey2 = GlobalKey();
  bool _isUserScrolling1 = false;
  bool _isUserScrolling2 = false;
  int _lastEpubMatchPlainOffset1 = -1;
  int _lastEpubMatchPlainOffset2 = -1;
  int _lastEpubMatchPage1 = -1;
  int _lastEpubMatchPage2 = -1;

  // Lähtökohtahistoria erikseen näkymille 1 ja 2 (10 viimeistä lähtökohtaa / näkymä)
  final JumpHistoryManager _jumpHistory1 = JumpHistoryManager(maxEntries: 10);
  final JumpHistoryManager _jumpHistory2 = JumpHistoryManager(maxEntries: 10);

  // Kirjan tallennetut yliviivaukset ja muistiinpanot
  List<BookBookmark> _tallennetutMerkit = [];

  // Kappalekohtaiset sanamäärät kumulatiivista lukuedistymislaskentaa varten (kappale 1 -> lukukohta)
  List<int> _kappaleSanamaarat = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReaderSettingsService.lataaAsetukset();
    _nykyinenSivu = widget.aloitusSivu;
    _nykyinenSivu2 = widget.aloitusSivu;
    _viimeisinScrollRatio = widget.aloitusScrollRatio;

    // Alustetaan puhepalvelut erikseen näkymille 1 ja 2
    _ttsService = _luoEpubTtsInstanssi(viewIndex: 1, storageKeySuffix: '');
    _ttsService2 = _luoEpubTtsInstanssi(viewIndex: 2, storageKeySuffix: 'view2');

    ReadingPositionService.paivitaLukukohtaMuistissa(
      bookPath: widget.tiedostoPolku,
      pageNumber: _nykyinenSivu,
      scrollOffsetRatio: _viimeisinScrollRatio,
      isPdf: false,
    );

    _sivuOhjain = PageController(initialPage: widget.aloitusSivu - 1);
    _sivuOhjain2 = PageController(initialPage: widget.aloitusSivu - 1);
    _lataaEpubSisalto();
  }

  /// Vierittää EPUB-luvun tarkasti puhutun sanan ankkuriin ([Scrollable.ensureVisible])
  /// kaikilla fonttiko'oilla/zoomaustasoilla; jos ankkuria ei ole vielä piirretty, käyttää
  /// varalla suhteellista arviota [fallbackRatio].
  void _vieritaTtsSanaKeskelle(
    int viewIndex, {
    double? fallbackRatio,
    bool pakota = false,
  }) {
    final bool isScrolling = viewIndex == 1 ? _isUserScrolling1 : _isUserScrolling2;
    if (isScrolling && !pakota) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tts = viewIndex == 1 ? _ttsService : _ttsService2;
      if (!tts.isSpeechActive) return;

      final int visPage = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
      final int ttsPage = tts.currentPageNumber > 0 ? tts.currentPageNumber : visPage;
      if (!pakota && visPage != ttsPage) return;

      final anchorKey = viewIndex == 1 ? _ttsAnchorKey1 : _ttsAnchorKey2;
      final anchorCtx = anchorKey.currentContext;
      if (anchorCtx != null) {
        Scrollable.ensureVisible(
          anchorCtx,
          alignment: 0.45,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        return;
      }

      final double ratio = fallbackRatio ?? tts.currentProgressRatio;
      final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
      if (ttsPage - 1 >= 0 && ttsPage - 1 < _kappaleet.length) {
        final sc = ctrlMap[ttsPage - 1];
        if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
          final double kokoKorkeus = sc.position.maxScrollExtent + sc.position.viewportDimension;
          final double sananSijainti = kokoKorkeus * ratio;
          final double target = (sananSijainti - (sc.position.viewportDimension / 2.0))
              .clamp(0.0, sc.position.maxScrollExtent);
          if (pakota || (target - sc.offset).abs() > 20) {
            sc.animateTo(
              target,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOut,
            );
          }
        }
      }
    });
  }

  BookTtsService _luoEpubTtsInstanssi({
    required int viewIndex,
    required String storageKeySuffix,
  }) {
    return BookTtsService(
      storageKeySuffix: storageKeySuffix,
      onProgressRatio: (ratio, word) {
        _vieritaTtsSanaKeskelle(viewIndex, fallbackRatio: ratio);
      },
      onPageFinished: () {
        if (!mounted) return;
        final tts = viewIndex == 1 ? _ttsService : _ttsService2;
        final int curSivu = tts.currentPageNumber > 0
            ? tts.currentPageNumber
            : (viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2);
        final PageController pageCtrl = viewIndex == 1 ? _sivuOhjain : _sivuOhjain2;
        int seuraavaSivu = curSivu + 1;
        int ohitetut = 0;
        while (seuraavaSivu <= _kappaleet.length && ohitetut < 5) {
          final html = _kappaleet[seuraavaSivu - 1].htmlContent ?? '';
          if (BookTtsService.valmisteleTekstiPuheeksi(html).isNotEmpty) {
            break;
          }
          seuraavaSivu++;
          ohitetut++;
        }
        if (seuraavaSivu <= _kappaleet.length) {
          setState(() {
            if (viewIndex == 1) {
              _nykyinenSivu = seuraavaSivu;
              _viimeisinScrollRatio = 0.0;
              _lastEpubMatchPlainOffset1 = -1;
              _lastEpubMatchPage1 = seuraavaSivu;
            } else {
              _nykyinenSivu2 = seuraavaSivu;
              _lastEpubMatchPlainOffset2 = -1;
              _lastEpubMatchPage2 = seuraavaSivu;
            }
          });
          // Nollataan uuden luvun vieritys yläreunaan ennen sivunvaihtoa ja puheen aloitusta
          final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
          final nextSc = ctrlMap[seuraavaSivu - 1];
          if (nextSc != null && nextSc.hasClients) {
            nextSc.jumpTo(0);
          }
          final bool nayttoPaalla =
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
          if (pageCtrl.hasClients) {
            if (nayttoPaalla) {
              pageCtrl.animateToPage(
                seuraavaSivu - 1,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOut,
              );
            } else {
              pageCtrl.jumpToPage(seuraavaSivu - 1);
            }
          }
          // Aloitetaan seuraavan luvun puhe heti odottamatta animaatiota,
          // jotta TTS jatkaa keskeytyksettä myös näytön ollessa sammutettuna.
          _aloitaPuheNykyiseltaSivulta(
            viewIndex: viewIndex,
            pakotaSivu: seuraavaSivu,
          );
        }
      },
      onError: (viesti) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viesti),
            backgroundColor: Colors.red.shade700,
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Lataa ääni',
              textColor: Colors.white,
              onPressed: () => BookTtsService.avaaTtsAaniLataus(context: context),
            ),
          ),
        );
      },
      onMissingLanguagePack: (koodi, kieliNimi) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Kielen $kieliNimi ($koodi) offline-äänipaketti puuttuu laitteelta.'),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 7),
            action: SnackBarAction(
              label: 'Lataa ääni',
              textColor: Colors.white,
              onPressed: () => BookTtsService.avaaTtsAaniLataus(context: context),
            ),
          ),
        );
      },
      onSleepTimerTriggered: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Uniajastin pysäytti puheen ja tallensi lukukohdan.'),
            duration: Duration(seconds: 4),
          ),
        );
      },
    );
  }

  /// Tallentaa kirjan lukupaikan ja molempien näkymien TTS-puhetilat levylle.
  void _tallennaLukupaikkaJaPuhetila() {
    final bool ttsAktiivinen = _ttsService.isSpeechActive;
    final int tallennettavaSivu =
        (ttsAktiivinen && _ttsService.currentPageNumber > 0)
            ? _ttsService.currentPageNumber
            : _nykyinenSivu;
    final double tallennettavaRatio = ttsAktiivinen
        ? _ttsService.currentProgressRatio
        : _viimeisinScrollRatio;

    _ttsService.tallennaTila();
    if (_ttsService2.isSpeechActive) {
      _ttsService2.tallennaTila();
    }
    ReadingPositionService.tallennaLevylle(
      bookPath: widget.tiedostoPolku,
      pageNumber: tallennettavaSivu,
      scrollOffsetRatio: tallennettavaRatio,
      isPdf: false,
    );
    if (_kappaleSanamaarat.isNotEmpty) {
      final edistyminen = BookNavigationHelper.laskeKumulatiivinenLukuedistyminen(
        kappaleSanamaarat: _kappaleSanamaarat,
        nykyinenSivu: tallennettavaSivu,
        nykyinenSivuSuhde: tallennettavaRatio,
      );
      IndexedBookScanner.paivitaLukuedistyminen(
        widget.tiedostoPolku,
        yhteensaSivuja: _kappaleet.length,
        edistymisSuhde: edistyminen.progressRatio,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _tallennaLukupaikkaJaPuhetila();
    } else if (state == AppLifecycleState.resumed) {
      // Päivitetään äänivälimuisti, jotta Androidin TTS-asetuksissa ladatut äänet
      // otetaan heti käyttöön ilman sovelluksen uudelleenkäynnistystä.
      BookTtsService.nollaaAaniValimuisti();
      _ttsService.nollaaPuuttuvatKieliIlmoitukset();
      _ttsService2.nollaaPuuttuvatKieliIlmoitukset();
      for (final viewIdx in [1, if (_kaksiNayttoa) 2]) {
        final tts = viewIdx == 1 ? _ttsService : _ttsService2;
        if (tts.isSpeechActive &&
            tts.currentPageNumber >= 1 &&
            tts.currentPageNumber <= _kappaleet.length) {
          final pageCtrl = viewIdx == 1 ? _sivuOhjain : _sivuOhjain2;
          if (pageCtrl.hasClients && pageCtrl.page?.round() != tts.currentPageNumber - 1) {
            pageCtrl.jumpToPage(tts.currentPageNumber - 1);
          }
          _vieritaTtsSanaKeskelle(viewIdx, fallbackRatio: tts.currentProgressRatio, pakota: true);
        }
      }
    }
  }

  Future<void> _lataaEpubSisalto() async {
    try {
      final tavut = await BookStorageService.instance.lueTavut(widget.tiedostoPolku);
      final epubKirja = await EpubReader.readBook(tavut);
      final ladatutKappaleet = _lataaKaikkiKappaleet(epubKirja.chapters);
      final merkit = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
      final sanamaarat = ladatutKappaleet
          .map((k) => BookNavigationHelper.laskeHtmlSanamaara(k.htmlContent))
          .toList();

      // Haetaan tallennettu lukukohta ja mahdollinen tallennettu TTS-puhetila
      final pos = await ReadingPositionService.haeLukukohta(
        widget.tiedostoPolku,
        oletusSivu: widget.aloitusSivu,
        oletusScrollRatio: widget.aloitusScrollRatio,
      );
      final ttsState = await BookTtsService.haeTallennettuTila(widget.tiedostoPolku);
      if (!mounted) return;

      int tavoiteSivu = pos.pageNumber;
      double tavoiteScrollRatio = pos.scrollOffsetRatio;
      bool keskitaTtsSana = false;
      bool aloitaTtsAutomaattisesti = false;
      String palautettavaTtsTeksti = '';
      int palautettavaTtsOffset = 0;

      if (ttsState != null && ladatutKappaleet.isNotEmpty) {
        final int savedPage = (ttsState['page'] as int? ?? tavoiteSivu)
            .clamp(1, ladatutKappaleet.length);
        final int savedOffset = ttsState['offset'] as int? ?? 0;
        final String savedWord = ttsState['word'] as String? ?? '';
        final String savedLang = ttsState['lang'] as String? ?? 'auto';

        tavoiteSivu = savedPage;
        final html = ladatutKappaleet[savedPage - 1].htmlContent ?? '';
        final text = BookTtsService.valmisteleTekstiPuheeksi(html);
        if (text.isNotEmpty) {
          // Aloitetaan TTS-luku automaattisesti sekä playing- että pause-tilan jälkeen
          final restored = _ttsService.asetaPalautettuTila(
            bookPath: widget.tiedostoPolku,
            pageNumber: savedPage,
            teksti: text,
            offset: savedOffset,
            word: savedWord,
            wasPaused: false,
            lang: savedLang,
          );
          if (restored != null) {
            tavoiteScrollRatio = restored.ratio;
            keskitaTtsSana = true;
            aloitaTtsAutomaattisesti = true;
            palautettavaTtsTeksti = text;
            palautettavaTtsOffset = BookTtsService.etsiPysaytyssananAlku(text, restored.start);
          }
        }
      }

      if (tavoiteSivu > ladatutKappaleet.length) tavoiteSivu = ladatutKappaleet.length;
      if (tavoiteSivu < 1) tavoiteSivu = 1;

      // Jos PageView ei ole vielä kiinnitetty, alustetaan PageControllerit suoraan oikealle sivulle
      if (tavoiteSivu != widget.aloitusSivu && !_sivuOhjain.hasClients) {
        _sivuOhjain.dispose();
        _sivuOhjain2.dispose();
        _sivuOhjain = PageController(initialPage: tavoiteSivu - 1);
        _sivuOhjain2 = PageController(initialPage: tavoiteSivu - 1);
      }

      setState(() {
        _kirja = epubKirja;
        _kappaleet = ladatutKappaleet;
        _kappaleSanamaarat = sanamaarat;
        _tallennetutMerkit = merkit;
        _ladataan = false;
        _nykyinenSivu = tavoiteSivu;
        _nykyinenSivu2 = tavoiteSivu;
        _viimeisinScrollRatio = tavoiteScrollRatio;
      });

      // Tallennetaan kumulatiivinen lukuedistyminen (kappale 1 -> nykyinen lukukohta) indeksiin
      final alkuEdistyminen = BookNavigationHelper.laskeKumulatiivinenLukuedistyminen(
        kappaleSanamaarat: sanamaarat,
        nykyinenSivu: tavoiteSivu,
        nykyinenSivuSuhde: tavoiteScrollRatio,
      );
      IndexedBookScanner.paivitaLukuedistyminen(
        widget.tiedostoPolku,
        yhteensaSivuja: ladatutKappaleet.length,
        edistymisSuhde: alkuEdistyminen.progressRatio,
      );

      // Varmistetaan että lukutilanne on päivitetty RAM-muistiin
      ReadingPositionService.paivitaLukukohtaMuistissa(
        bookPath: widget.tiedostoPolku,
        pageNumber: tavoiteSivu,
        scrollOffsetRatio: tavoiteScrollRatio,
        isPdf: false,
      );

      // Siirrytään oikealle sivulle, keskitetään TTS-sana/lukukohta ja aloitetaan TTS-luku
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_sivuOhjain.hasClients && _sivuOhjain.page?.round() != (tavoiteSivu - 1)) {
          _sivuOhjain.jumpToPage(tavoiteSivu - 1);
        }

        if (keskitaTtsSana) {
          _aloitusSijaintiPalautettu = true;
          _palautaScrollSijainti(tavoiteSivu, tavoiteScrollRatio, keskitetty: true);
        } else if (!_aloitusSijaintiPalautettu && tavoiteScrollRatio > 0.0) {
          _aloitusSijaintiPalautettu = true;
          _palautaScrollSijainti(tavoiteSivu, tavoiteScrollRatio);
        }

        if (aloitaTtsAutomaattisesti && _ttsService.isPlaying && palautettavaTtsTeksti.isNotEmpty) {
          _ttsService.aloitaTaiJatkaPuhetta(
            teksti: palautettavaTtsTeksti,
            bookPath: widget.tiedostoPolku,
            pageNumber: tavoiteSivu,
            aloitusOffset: palautettavaTtsOffset,
          );
        }
      });
    } catch (e) {
      debugPrint("Virhe EPUB-latauksessa: $e");
    }
  }

  void _palautaScrollSijainti(
    int sivu,
    double ratio, {
    bool keskitetty = false,
    int yritykset = 0,
  }) {
    if (!mounted || ratio <= 0.0) return;
    final chapterIdx = sivu - 1;
    final ctrl = _scrollControllersView1[chapterIdx];
    if (ctrl != null && ctrl.hasClients && ctrl.position.maxScrollExtent > 0) {
      final double target;
      if (keskitetty) {
        final double kokoKorkeus = ctrl.position.maxScrollExtent + ctrl.position.viewportDimension;
        final double sananSijainti = kokoKorkeus * ratio;
        target = (sananSijainti - (ctrl.position.viewportDimension / 2.0))
            .clamp(0.0, ctrl.position.maxScrollExtent);
      } else {
        target = (ctrl.position.maxScrollExtent * ratio).clamp(0.0, ctrl.position.maxScrollExtent);
      }
      ctrl.jumpTo(target);
    } else if (yritykset < 10) {
      Future.delayed(const Duration(milliseconds: 150), () {
        _palautaScrollSijainti(sivu, ratio, keskitetty: keskitetty, yritykset: yritykset + 1);
      });
    }
  }

  List<EpubChapter> _lataaKaikkiKappaleet(List<EpubChapter> chapters) {
    List<EpubChapter> all = [];
    for (var chapter in chapters) {
      all.add(chapter);
      if (chapter.subChapters.isNotEmpty) {
        all.addAll(_lataaKaikkiKappaleet(chapter.subChapters));
      }
    }
    return all;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Tallennetaan puhetilat ja lukukohta levylle ennen TTS:ien vapauttamista
    _tallennaLukupaikkaJaPuhetila();
    _ttsService.dispose();
    _ttsService2.dispose();
    _valintaAjastin?.cancel();
    _searchController.dispose();
    _sivuOhjain.dispose();
    _sivuOhjain2.dispose();
    for (var c in _scrollControllersView1.values) {
      c.dispose();
    }
    for (var c in _scrollControllersView2.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _kaynnistaValintaAjastin() {
    // Valintapaneeli pysyy näkyvissä kunnes käyttäjä valitsee toiminnon tai sulkee valinnan.
    _valintaAjastin?.cancel();
  }

  void _nollaaValinta() {
    _valintaAjastin?.cancel();
    _progressiveSelector.reset();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _progressiveResult = null;
      _valintaIlmoitus = null;
      _viimeisinValittuTeksti = '';
    });
  }

  void _naytaValintaIlmoitus(String teksti, {int? viewIndex, int? chapterIndex}) {
    final clean = teksti.trim();
    if (clean.isEmpty) return;
    final int kohde = viewIndex ?? _kohdeNakyma;
    final int chIdx = chapterIndex ?? ((kohde == 1 ? _nykyinenSivu : _nykyinenSivu2) - 1);
    _viimeisinValittuTeksti = clean;

    ProgressiveSelectionResult? rangeRes;
    if (chIdx >= 0 && chIdx < _kappaleet.length) {
      final plainText = BookTtsService.valmisteleTekstiPuheeksi(
        _kappaleet[chIdx].htmlContent ?? '',
      );
      rangeRes = _progressiveSelector.initFromSelection(
        fullText: plainText,
        selectedText: clean,
      );
    }

    final ilmoitus = rangeRes?.noticeText ?? ProgressiveTextSelector.muodostaIlmoitusteksti(clean);
    final words = clean.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    setState(() {
      _valinnanNakyma = kohde;
      if (_kaksiNayttoa) _aktiivinenNakyma = kohde;
      _valintaIlmoitus = ilmoitus;
      _progressiveResult = rangeRes ??
          ProgressiveSelectionResult(
            selectedText: clean,
            noticeText: ilmoitus,
            levelText: words == 1 ? '1 sana' : '$words sanaa',
            sentenceCount: 1,
            paragraphCount: 1,
            wordCount: words,
            canShrink: words > 1,
            canExpand: true,
          );
    });
    _kaynnistaValintaAjastin();
  }

  void _kasitteleKaksoisnapautus(int chapterIndex, Offset localOffset, {int viewIndex = 1}) {
    if (chapterIndex < 0 || chapterIndex >= _kappaleet.length) return;
    final rawHtml = _kappaleet[chapterIndex].htmlContent ?? '';
    final plainText = rawHtml
        .replaceAll(RegExp(r'<[^>]*>|&[^;]+;'), ' ')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .trim();

    final scope = _chapterScopes.putIfAbsent(
      chapterIndex,
      () => TextSelectionScope.fromText(plainText),
    );

    if (scope.paragraphs.isEmpty) return;

    int targetParagraphIndex = 0;
    final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final scrollCtrl = ctrlMap[chapterIndex];
    if (scrollCtrl != null && scrollCtrl.hasClients && scrollCtrl.position.maxScrollExtent > 0) {
      final totalHeight = scrollCtrl.position.maxScrollExtent + scrollCtrl.position.viewportDimension;
      final touchY = (scrollCtrl.offset + localOffset.dy).clamp(0.0, totalHeight);
      final ratio = (touchY / totalHeight).clamp(0.0, 1.0);
      targetParagraphIndex = (ratio * scope.paragraphs.length).floor().clamp(0, scope.paragraphs.length - 1);
    }

    final result = _progressiveSelector.selectSentence(
      scope: scope,
      focusParagraphIndex: targetParagraphIndex,
      focusSentenceIndex: 0,
    );

    if (result.selectedText.trim().isEmpty) return;
    setState(() {
      _valinnanNakyma = viewIndex;
      if (_kaksiNayttoa) _aktiivinenNakyma = viewIndex;
      _progressiveResult = result;
      _valittuEpubTeksti = result.selectedText;
      _viimeisinValittuTeksti = result.selectedText;
      _valintaIlmoitus = result.noticeText;
    });
    _kaynnistaValintaAjastin();
  }

  void _paivitaProgressiveTulos(ProgressiveSelectionResult? result) {
    if (result == null) return;
    setState(() {
      _progressiveResult = result;
      _valittuEpubTeksti = result.selectedText;
      _viimeisinValittuTeksti = result.selectedText;
      _valintaIlmoitus = result.noticeText;
    });
    _kaynnistaValintaAjastin();
  }

  void _laajennaValintaa() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaProgressiveTulos(_progressiveSelector.expandSelection());
      return;
    }
    final chapterIndex = (_valinnanNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2) - 1;
    final scope = _chapterScopes[chapterIndex];
    if (scope == null) return;
    _paivitaProgressiveTulos(_progressiveSelector.expand(scope: scope));
  }

  void _vahennaValintaa() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaProgressiveTulos(_progressiveSelector.shrinkSelection());
      return;
    }
    final chapterIndex = (_valinnanNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2) - 1;
    final scope = _chapterScopes[chapterIndex];
    if (scope == null) return;
    _paivitaProgressiveTulos(_progressiveSelector.shrink(scope: scope));
  }

  void _siirraValintaaVasemmalle() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaProgressiveTulos(_progressiveSelector.shiftSelectionLeft());
    }
  }

  void _siirraValintaaOikealle() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaProgressiveTulos(_progressiveSelector.shiftSelectionRight());
    }
  }

  void _vaihdaValintaYksikko(SelectionUnit unit) {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaProgressiveTulos(_progressiveSelector.setSelectionUnit(unit));
    }
  }

  /// Korvaa hakutermin turvallisesti vain HTML-tekstiosuuksissa (ei tagien sisällä).
  /// Estää suorituskykyä syövän ja käyttöliittymän jumiuttavan säännöllisen lausekkeen backtrackingin.
  String _korvaaVainTekstiosuuksissa(
    String html,
    String query, {
    required String Function(Match match, int matchIndex) replacer,
    bool vainEnsimmainen = false,
  }) {
    if (query.trim().isEmpty || html.isEmpty) return html;

    final queryPattern = RegExp(RegExp.escape(query.trim()), caseSensitive: false);
    final tagRegex = RegExp(r'<[^>]+>');
    final buffer = StringBuffer();
    int lastEnd = 0;
    int counter = 0;
    bool korvattu = false;

    for (final match in tagRegex.allMatches(html)) {
      if (match.start > lastEnd) {
        final textChunk = html.substring(lastEnd, match.start);
        if (!korvattu && queryPattern.hasMatch(textChunk)) {
          final replaced = textChunk.replaceAllMapped(queryPattern, (m) {
            if (vainEnsimmainen && korvattu) return m.group(0)!;
            final res = replacer(m, counter);
            counter++;
            if (vainEnsimmainen) korvattu = true;
            return res;
          });
          buffer.write(replaced);
        } else {
          buffer.write(textChunk);
        }
      }
      buffer.write(match.group(0));
      lastEnd = match.end;
    }

    if (lastEnd < html.length) {
      final textChunk = html.substring(lastEnd);
      if (!korvattu && queryPattern.hasMatch(textChunk)) {
        final replaced = textChunk.replaceAllMapped(queryPattern, (m) {
          if (vainEnsimmainen && korvattu) return m.group(0)!;
          final res = replacer(m, counter);
          counter++;
          if (vainEnsimmainen) korvattu = true;
          return res;
        });
        buffer.write(replaced);
      } else {
        buffer.write(textChunk);
      }
    }

    return buffer.toString();
  }

  String _korostaValittuAlue(String html, String selectedText) {
    final trimmed = selectedText.trim();
    if (trimmed.length < 3) return html;
    final searchPart = trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;

    return _korvaaVainTekstiosuuksissa(
      html,
      searchPart,
      vainEnsimmainen: true,
      replacer: (match, _) =>
          '<mark style="background-color: #bfdbfe; color: #1e3a8a; border-radius: 4px; padding: 2px 4px; border-left: 3px solid #2563eb; border-right: 3px solid #2563eb; font-weight: 500;"><span style="color: #2563eb; font-weight: bold;">◀ </span>${match.group(0)}<span style="color: #2563eb; font-weight: bold;"> ▶</span></mark>',
    );
  }

  Future<void> _lataaTallennetutMerkit() async {
    final merkit = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
    if (mounted) {
      setState(() {
        _tallennetutMerkit = merkit;
      });
    }
  }

  /// Korostaa käyttäjän tallentamat pysyvät yliviivaukset (Highlights) luvun HTML-tekstissä.
  String _korostaTallennetutYliviivaukset(String html, int sivuNumero) {
    final sivunKorostukset = _tallennetutMerkit
        .where((m) => m.pageNumber == sivuNumero && m.isHighlight)
        .toList();
    if (sivunKorostukset.isEmpty) return html;

    String result = html;
    for (final m in sivunKorostukset) {
      final trimmed = m.selectedText.trim();
      if (trimmed.length < 3) continue;
      final searchPart = trimmed.length > 90 ? trimmed.substring(0, 90) : trimmed;
      final bgHex = m.colorHex.isNotEmpty ? m.colorHex : '#FDE047';
      result = _korvaaVainTekstiosuuksissa(
        result,
        searchPart,
        vainEnsimmainen: true,
        replacer: (match, _) =>
            '<mark style="background-color: $bgHex; color: #111827; border-radius: 3px; padding: 1px 2px;">${match.group(0)}</mark>',
      );
    }
    return result;
  }

  Future<void> _lisaaKirjanmerkki({String? valittuTeksti, int? viewIndex}) async {
    final int kohde = viewIndex ?? _kohdeNakyma;
    final sivu = kohde == 1 ? _nykyinenSivu : _nykyinenSivu2;
    final ctrlMap = kohde == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final scrollCtrl = ctrlMap[sivu - 1];
    double scrollRatio = 0.0;
    if (scrollCtrl != null && scrollCtrl.hasClients && scrollCtrl.position.maxScrollExtent > 0) {
      scrollRatio = (scrollCtrl.offset / scrollCtrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }

    final draft = await BookmarkService.kysyKirjanmerkinTiedot(
      context,
      valittuTeksti: valittuTeksti,
      sivuNumero: sivu,
    );
    if (!mounted || draft == null) return;

    await BookmarkService.lisaaKirjanmerkki(
      bookPath: widget.tiedostoPolku,
      title: draft.title,
      pageNumber: sivu,
      scrollOffsetRatio: scrollRatio,
      selectedText: valittuTeksti ?? '',
      note: draft.note,
      colorHex: draft.colorHex,
    );
    await _lataaTallennetutMerkit();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Tallennettu "${draft.title}" sivulle $sivu!'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  /// Asettaa valitun tekstin kirjan otsikoksi (metaotsikko) ja suorittaa uuden lajittelun kirjahyllyyn
  Future<void> _asetaMetaotsikoksi(String valittuTeksti) async {
    final clean = valittuTeksti.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return;

    final onnistui = await IndexedBookScanner.paivitaKirjanOtsikko(widget.tiedostoPolku, clean);
    if (!mounted) return;

    if (onnistui) {
      setState(() {
        _paivitettyOtsikko = clean;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.greenAccent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Asetettu metaotsikoksi: "$clean"',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _avaaKirjanmerkit() async {
    final sivu = _nykyinenSivu;
    final scrollCtrl = _scrollControllersView1[sivu - 1];
    double scrollRatio = 0.0;
    if (scrollCtrl != null && scrollCtrl.hasClients && scrollCtrl.position.maxScrollExtent > 0) {
      scrollRatio = (scrollCtrl.offset / scrollCtrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }

    await BookmarkService.avaaKirjanmerkitSheet(
      context,
      bookPath: widget.tiedostoPolku,
      bookTitle: _paivitettyOtsikko ?? _kirja?.title ?? '',
      nykyinenSivu: sivu,
      nykyinenScrollRatio: scrollRatio,
      onMuuttunut: _lataaTallennetutMerkit,
      onSiirryKohtaan: (BookBookmark bookmark) {
        final chapterIndex = bookmark.pageNumber - 1;
        if (chapterIndex >= 0 && chapterIndex < _kappaleet.length) {
          _tallennaLahtokohtaHistoriaan(1, syy: 'Kirjanmerkki');
          _sivuOhjain.jumpToPage(chapterIndex);
          if (_kaksiNayttoa) {
            _tallennaLahtokohtaHistoriaan(2, syy: 'Kirjanmerkki');
            _sivuOhjain2.jumpToPage(chapterIndex);
          }

          Future.delayed(const Duration(milliseconds: 300), () {
            final targetCtrl = _scrollControllersView1[chapterIndex];
            if (targetCtrl != null && targetCtrl.hasClients && targetCtrl.position.maxScrollExtent > 0) {
              final targetOffset = targetCtrl.position.maxScrollExtent * bookmark.scrollOffsetRatio;
              targetCtrl.animateTo(
                targetOffset.clamp(0.0, targetCtrl.position.maxScrollExtent),
                duration: const Duration(milliseconds: 400),
                curve: Curves.easeInOut,
              );
            }
          });

          if (bookmark.selectedText.isNotEmpty) {
            _naytaValintaIlmoitus(bookmark.selectedText);
          }

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Siirrytty kirjanmerkkiin: ${bookmark.title} (Sivu ${bookmark.pageNumber})'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      },
      onLisaaUusi: () async {
        await _lisaaKirjanmerkki();
      },
    );
  }

  Future<void> _avaaAanihaku() async {
    final teksti = await VoiceService.kuuntelePuhetta(context);
    if (!mounted || teksti == null || teksti.trim().isEmpty) return;
    final clean = teksti.trim();
    setState(() {
      _searchController.text = clean;
    });
    _suoritaHaku(clean);
  }

  void _suoritaHaku(String query) {
    if (query.isEmpty || query.length < 3) return;
    
    List<Map<String, dynamic>> tulokset = [];
    for (int i = 0; i < _kappaleet.length; i++) {
      String content = _kappaleet[i].htmlContent ?? "";
      String plainText = content.replaceAll(RegExp(r'<[^>]*>|&[^;]+;'), ' ');
      String lowerQuery = query.toLowerCase();
      String lowerText = plainText.toLowerCase();

      int pos = lowerText.indexOf(lowerQuery);
      while (pos != -1) {
        tulokset.add({
          'chapter': i,
          'offset': pos,
          'textLength': lowerText.length,
        });
        pos = lowerText.indexOf(lowerQuery, pos + 1);
      }
    }

    setState(() {
      _hakutulokset = tulokset;
      _hakuSana = query;
      if (tulokset.isNotEmpty) {
        _nykyinenHakuIndeksi = 0;
        _siirryHakuOsumaan(0);
      } else {
        _nykyinenHakuIndeksi = -1;
      }
    });
  }

  void _siirryHakuOsumaan(int suunta) {
    if (_hakutulokset.isEmpty) return;
    
    int uusiIndeksi = _nykyinenHakuIndeksi + suunta;
    if (uusiIndeksi < 0) uusiIndeksi = _hakutulokset.length - 1;
    if (uusiIndeksi >= _hakutulokset.length) uusiIndeksi = 0;

    setState(() {
      _nykyinenHakuIndeksi = uusiIndeksi;
    });

    final osuma = _hakutulokset[uusiIndeksi];
    int tavoiteKappale = osuma['chapter'];

    if (_sivuOhjain.page?.round() != tavoiteKappale) {
      _tallennaLahtokohtaHistoriaan(1, syy: 'Tekstihaku');
      _sivuOhjain.jumpToPage(tavoiteKappale);
    }

    Future.delayed(const Duration(milliseconds: 250), () {
      final controller = _scrollControllersView1[tavoiteKappale];
      if (controller != null && controller.hasClients) {
        double suhde = osuma['offset'] / osuma['textLength'];
        double kokoKorkeus = controller.position.maxScrollExtent + controller.position.viewportDimension;
        double osumanSijainti = kokoKorkeus * suhde;
        
        double tavoite = osumanSijainti - (controller.position.viewportDimension / 2);
        tavoite = tavoite.clamp(0.0, controller.position.maxScrollExtent);

        controller.animateTo(
          tavoite,
          duration: const Duration(milliseconds: 400),
          curve: Curves.fastOutSlowIn,
        );
      }
    });
  }

  void _vaihdaKaksiNayttoa(bool? arvo) {
    final uusi = arvo ?? false;
    if (uusi == _kaksiNayttoa) return;
    if (!uusi && _ttsService2.isPlaying) {
      _ttsService2.pause();
    }
    PageController? vanhaOhjain2;
    setState(() {
      _kaksiNayttoa = uusi;
      if (_kaksiNayttoa) {
        if (!_nakyma2Kaytetty) {
          _nykyinenSivu2 = _nykyinenSivu;
          _nakyma2Kaytetty = true;
        }
        vanhaOhjain2 = _sivuOhjain2;
        _sivuOhjain2 = PageController(
          initialPage: (_nykyinenSivu2 - 1).clamp(0, _kappaleet.isEmpty ? 0 : _kappaleet.length - 1),
        );
      } else {
        _aktiivinenNakyma = 1;
        _valinnanNakyma = 1;
      }
    });
    if (vanhaOhjain2 != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        vanhaOhjain2?.dispose();
      });
    }
    if (uusi) {
      _palautaNakyma2TtsJosOlemassa();
    }
  }

  Future<void> _palautaNakyma2TtsJosOlemassa() async {
    if (_kappaleet.isEmpty || _ttsService2.isSpeechActive) return;
    final ttsState = await BookTtsService.haeTallennettuTila(
      widget.tiedostoPolku,
      suffix: 'view2',
    );
    if (ttsState == null || !mounted || !_kaksiNayttoa) return;

    final int savedPage = (ttsState['page'] as int? ?? _nykyinenSivu2)
        .clamp(1, _kappaleet.length);
    final int savedOffset = ttsState['offset'] as int? ?? 0;
    final String savedWord = ttsState['word'] as String? ?? '';
    final String savedLang = ttsState['lang'] as String? ?? 'auto';

    final html = _kappaleet[savedPage - 1].htmlContent ?? '';
    final text = BookTtsService.valmisteleTekstiPuheeksi(html);
    if (text.isEmpty) return;

    final restored = _ttsService2.asetaPalautettuTila(
      bookPath: widget.tiedostoPolku,
      pageNumber: savedPage,
      teksti: text,
      offset: savedOffset,
      word: savedWord,
      wasPaused: true,
      lang: savedLang,
    );
    if (restored == null || !mounted) return;

    setState(() {
      _nykyinenSivu2 = savedPage;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_sivuOhjain2.hasClients && _sivuOhjain2.page?.round() != (savedPage - 1)) {
        _sivuOhjain2.jumpToPage(savedPage - 1);
      }
      if (restored.ratio > 0.0) {
        _vieritaNakymaKohtaan(2, savedPage - 1, restored.ratio);
      }
    });
  }

  /// Rakentaa näkymäkohtaisen (1 tai 2) oman TTS Play/Pause- ja Stop-painikeparin 2-näkymän tilaan.
  Widget _rakennaNakymaTtsPainikkeet(int viewIndex, Color textColor) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    return ValueListenableBuilder<BookTtsState>(
      valueListenable: tts.stateNotifier,
      builder: (context, ttsState, _) {
        final bool isPlaying = ttsState == BookTtsState.playing;
        final bool isPaused = ttsState == BookTtsState.paused;
        final bool isActive = tts.isSpeechActive;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 32),
              icon: Icon(
                isPlaying
                    ? Icons.pause_circle_filled
                    : (isPaused ? Icons.play_circle_filled : Icons.record_voice_over),
                size: 20,
                color: isPlaying
                    ? Colors.amber.shade800
                    : (isPaused ? Colors.blue.shade700 : textColor),
              ),
              tooltip: 'Näkymän $viewIndex TTS',
              onPressed: () {
                _asetaAktiivinenNakyma(viewIndex);
                if (isPlaying) {
                  tts.pause();
                } else if (isPaused) {
                  _jatkaPuhetta(viewIndex);
                } else {
                  _aloitaPuheNykyiseltaSivulta(viewIndex: viewIndex);
                }
              },
            ),
            if (isActive)
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 32),
                icon: Icon(Icons.stop_circle, size: 19, color: Colors.red.shade700),
                tooltip: 'Pysäytä näkymän $viewIndex TTS',
                onPressed: () => tts.stop(),
              ),
          ],
        );
      },
    );
  }

  /// Tallentaa annetun näkymän (1 tai 2) nykyisen sivun lähtökohdaksi kyseisen näkymän
  /// 10 viimeisen lähtökohdan historiaan ennen sivuhyppyä.
  void _tallennaLahtokohtaHistoriaan(int viewIndex, {String syy = ''}) {
    final int sivu = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final ctrl = ctrlMap[sivu - 1];
    double ratio = 0.0;
    if (ctrl != null && ctrl.hasClients && ctrl.position.maxScrollExtent > 0) {
      ratio = (ctrl.offset / ctrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }
    final manager = viewIndex == 1 ? _jumpHistory1 : _jumpHistory2;
    manager.lisaaLahtokohta(
      pageNumber: sivu,
      scrollOffsetRatio: ratio,
      reason: syy,
    );
  }

  /// Aloittaa TTS-luvun suoraan valitusta tekstikohdasta annetussa tai nykyisessä luvussa ("Lue tästä").
  void _aloitaPuheValitustaTekstista(
    String valittuTeksti, {
    int viewIndex = 1,
    int? pakotaSivu,
  }) {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int sivu = pakotaSivu ?? _ratkaiseNakyvaEpubSivu(viewIndex);
    if (_kappaleet.isEmpty || sivu < 1 || sivu > _kappaleet.length) return;
    if (viewIndex == 1) {
      if (_nykyinenSivu != sivu && mounted) {
        setState(() => _nykyinenSivu = sivu);
      }
      _lastEpubMatchPlainOffset1 = -1;
      _lastEpubMatchPage1 = sivu;
    } else {
      if (_nykyinenSivu2 != sivu && mounted) {
        setState(() => _nykyinenSivu2 = sivu);
      }
      _lastEpubMatchPlainOffset2 = -1;
      _lastEpubMatchPage2 = sivu;
    }
    final html = _kappaleet[sivu - 1].htmlContent ?? '';
    final text = BookTtsService.valmisteleTekstiPuheeksi(html);
    if (text.isEmpty) return;
    double vihje = 0.0;
    if (viewIndex == 1) {
      final sc = _scrollControllersView1[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        vihje = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      } else {
        vihje = _viimeisinScrollRatio;
      }
    } else {
      final sc = _scrollControllersView2[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        vihje = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      }
    }
    final offset = BookTtsService.etsiValitunTekstinOffset(
      text,
      valittuTeksti,
      vihjeRatio: vihje,
    );
    tts.aloitaTaiJatkaPuhetta(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: offset,
    );
  }

  /// Palauttaa näkymän (1 tai 2) reaaliaikaisen 1-pohjaisen sivunumeron PageControllerilta.
  int _ratkaiseNakyvaEpubSivu(int viewIndex) {
    final pc = viewIndex == 1 ? _sivuOhjain : _sivuOhjain2;
    if (pc.hasClients && pc.page != null && _kappaleet.isNotEmpty) {
      return (pc.page!.round() + 1).clamp(1, _kappaleet.length);
    }
    return viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
  }

  /// Laskee kumulatiivisen lukuedistymisen kirjan alusta kappale kerrallaan nykyiseen lukukohtaan saakka.
  ({
    double progressRatio,
    int readWords,
    int totalWords,
    int readMinutes,
    int remainingMinutes,
    int currentChapterRemainingMinutes,
  }) _laskeKumulatiivinenEdistyminen(int viewIndex) {
    final int sivu = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    double ratio = 0.0;
    if (tts.isSpeechActive && tts.currentPageNumber == sivu) {
      ratio = tts.currentProgressRatio;
    } else if (viewIndex == 1) {
      ratio = _viimeisinScrollRatio;
    } else {
      final sc = _scrollControllersView2[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        ratio = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      }
    }
    return BookNavigationHelper.laskeKumulatiivinenLukuedistyminen(
      kappaleSanamaarat: _kappaleSanamaarat,
      nykyinenSivu: sivu,
      nykyinenSivuSuhde: ratio,
    );
  }

  String _haeKappaleenEsikatselu(int chapterIndex) {
    return _chapterPreviewCache.putIfAbsent(chapterIndex, () {
      if (chapterIndex < 0 || chapterIndex >= _kappaleet.length) return '';
      return TocPageThumbnailStrip.tiivistaHtmlEsikatseluksi(_kappaleet[chapterIndex].htmlContent);
    });
  }

  bool _onkoKappaleessaKuva(int chapterIndex) {
    return _chapterHasImageCache.putIfAbsent(chapterIndex, () {
      if (chapterIndex < 0 || chapterIndex >= _kappaleet.length) return false;
      final html = _kappaleet[chapterIndex].htmlContent ?? '';
      return RegExp(r'<img\b|<svg\b|<image\b', caseSensitive: false).hasMatch(html);
    });
  }

  /// Avaa sisällysluettelon (TOC) pikavalikon ja näyttää kumulatiivisen lukuedistymisen
  /// kirjan alusta kappale kerrallaan nykyiseen lukukohtaan sekä jäljellä olevan lukuajan.
  void _avaaSisallysluettelo(int oletusKohdeNakyma) {
    if (_kappaleet.isEmpty) return;
    int kohdeNakyma = _kaksiNayttoa ? oletusKohdeNakyma : 1;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final edistyminen = _laskeKumulatiivinenEdistyminen(kohdeNakyma);
          final int prosentti = (edistyminen.progressRatio * 100).round();
          final int aktiivinenSivu = kohdeNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2;
          final appearance = ReaderSettingsService.notifier.value;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.86),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
                    child: Row(
                      children: [
                        const Icon(Icons.toc, color: Colors.green),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Sisällysluettelo',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                'Luettu $prosentti% (~${edistyminen.readMinutes} min) • Jäljellä ~${edistyminen.remainingMinutes} min (luku ~${edistyminen.currentChapterRemainingMinutes} min)',
                                style: TextStyle(fontSize: 11.5, color: Colors.blueGrey.shade700),
                              ),
                            ],
                          ),
                        ),
                        if (_kaksiNayttoa)
                          SegmentedButton<int>(
                            segments: const [
                              ButtonSegment(value: 1, label: Text('1', style: TextStyle(fontSize: 11))),
                              ButtonSegment(value: 2, label: Text('2', style: TextStyle(fontSize: 11))),
                            ],
                            selected: {kohdeNakyma},
                            showSelectedIcon: false,
                            style: const ButtonStyle(visualDensity: VisualDensity.compact),
                            onSelectionChanged: (sel) {
                              setSheetState(() => kohdeNakyma = sel.first);
                            },
                          ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  // 6 sivun pienennetyt sivulayoutit (2 riviä × 3 saraketta) + ylälaidan vaakaslider
                  TocPageThumbnailStrip(
                    totalPages: _kappaleet.length,
                    currentPage: aktiivinenSivu,
                    accentColor: Colors.green.shade700,
                    onPageSelected: (pageNumber) {
                      Navigator.pop(ctx);
                      _siirryEpubKappaleeseen(
                        pageNumber - 1,
                        targetViewIndex: kohdeNakyma,
                        syy: 'Sisällysluettelo',
                      );
                    },
                    pagePreviewBuilder: (context, pageNumber, isCurrent) {
                      final idx = pageNumber - 1;
                      final ch = _kappaleet[idx];
                      final title = (ch.title != null && ch.title!.trim().isNotEmpty)
                          ? ch.title!.trim()
                          : 'Luku $pageNumber';
                      return TocEpubMiniPagePreview(
                        title: title,
                        previewText: _haeKappaleenEsikatselu(idx),
                        hasImage: _onkoKappaleessaKuva(idx),
                        appearance: appearance,
                      );
                    },
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _kappaleet.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, idx) {
                        final ch = _kappaleet[idx];
                        final sivu = idx + 1;
                        final title = (ch.title != null && ch.title!.trim().isNotEmpty)
                            ? ch.title!.trim()
                            : 'Luku $sivu';
                        final isCurrent = sivu == aktiivinenSivu;
                        return ListTile(
                          dense: true,
                          leading: CircleAvatar(
                            radius: 13,
                            backgroundColor: isCurrent ? Colors.green : Colors.grey.shade200,
                            child: Text(
                              '$sivu',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: isCurrent ? Colors.white : Colors.black87,
                              ),
                            ),
                          ),
                          title: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                              color: isCurrent ? Colors.green.shade800 : null,
                            ),
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            _siirryEpubKappaleeseen(
                              idx,
                              targetViewIndex: kohdeNakyma,
                              syy: 'Sisällysluettelo',
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Rakentaa sivuliukuman oikealle puolelle lähtökohtahistoria-ikonin (10 viimeistä lähtökohtaa),
  /// joka kohdistuu aina omaan näkymäänsä (ylä- tai alanäkymä).
  Widget _rakennaLahtokohtaHistoriaNappi(int viewIndex) {
    final manager = viewIndex == 1 ? _jumpHistory1 : _jumpHistory2;
    final entries = manager.entries;

    return PopupMenuButton<JumpOriginEntry>(
      tooltip: 'Viimeiset 10 lähtökohtaa (näkymä $viewIndex)',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            Icons.history,
            size: 22,
            color: entries.isNotEmpty ? Colors.blueGrey.shade800 : Colors.grey.shade400,
          ),
          if (entries.isNotEmpty)
            Positioned(
              right: -4,
              top: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
                decoration: BoxDecoration(
                  color: Colors.green.shade700,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${entries.length}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
        ],
      ),
      onSelected: (entry) {
        final idx = (entry.pageNumber - 1).clamp(0, _kappaleet.length - 1);
        _siirryEpubKappaleeseen(
          idx,
          targetViewIndex: viewIndex,
          tallennaLahtokohta: false,
          scrollRatio: entry.scrollOffsetRatio,
        );
      },
      itemBuilder: (ctx) {
        if (entries.isEmpty) {
          return const [
            PopupMenuItem<JumpOriginEntry>(
              enabled: false,
              child: Text(
                'Ei vielä lähtökohtia',
                style: TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
            ),
          ];
        }
        return entries.map((e) {
          final hh = e.timestamp.hour.toString().padLeft(2, '0');
          final mm = e.timestamp.minute.toString().padLeft(2, '0');
          final syyTeksti = e.reason.isNotEmpty ? ' • ${e.reason}' : '';
          return PopupMenuItem<JumpOriginEntry>(
            value: e,
            height: 40,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.undo, size: 16, color: Colors.green.shade700),
                const SizedBox(width: 8),
                Text(
                  'Sivu ${e.pageNumber}$syyTeksti ($hh:$mm)',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          );
        }).toList();
      },
    );
  }

  void _muutaZoom(double kerroin) {
    setState(() {
      _fontSize = (_fontSize * kerroin).clamp(10.0, 50.0);
    });
    // Vain puheen ollessa oikeasti käynnissä (playing) keskitetään zoomauksen jälkeen
    // takaisin puhuttuun sanaan; Pause- ja Stop-tiloissa zoomaus ja vieritys ovat täysin vapaat.
    if (_ttsService.isPlaying) {
      _vieritaTtsSanaKeskelle(1, fallbackRatio: _ttsService.currentProgressRatio, pakota: true);
    }
    if (_kaksiNayttoa && _ttsService2.isPlaying) {
      _vieritaTtsSanaKeskelle(2, fallbackRatio: _ttsService2.currentProgressRatio, pakota: true);
    }
  }

  // 2a) Puhe alkaa valitun näkymän (1 tai 2) näkyvän sivun yläosasta (tai vierityskohdasta)
  void _aloitaPuheNykyiseltaSivulta({int startOffset = 0, int viewIndex = 1, int? pakotaSivu}) {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int sivu = pakotaSivu ?? _ratkaiseNakyvaEpubSivu(viewIndex);
    final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;

    if (viewIndex == 1) {
      if (_nykyinenSivu != sivu && mounted) {
        setState(() => _nykyinenSivu = sivu);
      }
      _lastEpubMatchPlainOffset1 = -1;
      _lastEpubMatchPage1 = sivu;
    } else {
      if (_nykyinenSivu2 != sivu && mounted) {
        setState(() => _nykyinenSivu2 = sivu);
      }
      _lastEpubMatchPlainOffset2 = -1;
      _lastEpubMatchPage2 = sivu;
    }

    if (_kappaleet.isEmpty || sivu < 1 || sivu > _kappaleet.length) return;
    final html = _kappaleet[sivu - 1].htmlContent ?? '';
    final text = BookTtsService.valmisteleTekstiPuheeksi(html);
    if (text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Tällä sivulla ei ole luettavaa tekstiä.')),
        );
      }
      return;
    }

    int effectiveOffset = startOffset;
    final sc = ctrlMap[sivu - 1];
    if (pakotaSivu == null &&
        startOffset == 0 &&
        sc != null &&
        sc.hasClients &&
        sc.offset > 40 &&
        sc.position.maxScrollExtent > 80) {
      // Käyttäjä on vierittänyt pitkää lukua alaspäin: aloitetaan näkyvän yläosan kohdalta
      final double totalH = sc.position.maxScrollExtent + sc.position.viewportDimension;
      final double visibleTopRatio = totalH > 0 ? (sc.offset / totalH).clamp(0.0, 0.95) : 0.0;
      effectiveOffset = BookTtsService.etsiPysaytyssananAlku(
        text,
        (text.length * visibleTopRatio).round(),
      );
    } else if (startOffset == 0 && sc != null && sc.hasClients) {
      sc.jumpTo(0);
    }

    tts.aloitaTaiJatkaPuhetta(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: effectiveOffset,
    );
  }

  // 2d) Jatkaa valitun näkymän (1 tai 2) puhetta tauon jälkeen pysäytyssanasta
  // ja palaa takaisin puheen tauotuskohtaan, vaikka lukija olisi selannut muualle.
  void _jatkaPuhetta([int viewIndex = 1]) {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (_kappaleet.isEmpty) return;

    if (tts.currentFullText.trim().isEmpty ||
        tts.currentPageNumber < 1 ||
        tts.currentPageNumber > _kappaleet.length) {
      final int sivu = _ratkaiseNakyvaEpubSivu(viewIndex);
      if (sivu >= 1 && sivu <= _kappaleet.length) {
        _aloitaPuheNykyiseltaSivulta(viewIndex: viewIndex, pakotaSivu: sivu);
      }
      return;
    }

    final int ttsSivu = tts.currentPageNumber;
    final int visSivu = _ratkaiseNakyvaEpubSivu(viewIndex);
    final pageCtrl = viewIndex == 1 ? _sivuOhjain : _sivuOhjain2;
    if (ttsSivu != visSivu && pageCtrl.hasClients) {
      setState(() {
        if (viewIndex == 1) {
          _nykyinenSivu = ttsSivu;
        } else {
          _nykyinenSivu2 = ttsSivu;
        }
      });
      pageCtrl.jumpToPage(ttsSivu - 1);
    }

    _vieritaTtsSanaKeskelle(viewIndex, fallbackRatio: tts.currentProgressRatio, pakota: true);
    tts.resume();
  }

  @override
  Widget build(BuildContext context) {
    if (_ladataan) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          _tallennaLukupaikkaJaPuhetila();
        }
      },
      child: Scaffold(
      appBar: _kokoNaytto
          ? null
          : AppBar(
        automaticallyImplyLeading: true,
        leading: const BackButton(color: Colors.black87),
        toolbarHeight: 42,
        titleSpacing: 0,
        title: Text(
          _kaksiNayttoa
              ? '${_paivitettyOtsikko ?? _kirja?.title ?? "EPUB"} • N$_kohdeNakyma: S.${_kohdeNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2}'
              : '${_paivitettyOtsikko ?? _kirja?.title ?? "EPUB"} - Sivu $_nykyinenSivu',
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Colors.black87),
        ),
        backgroundColor: Colors.greenAccent,
        elevation: 0,
        actions: [
          // 1. rivi: Puhe- / Pause- / Jatka-, Pysäytä- ja Haku-ikonit (kohdistuvat fokusoituun näkymään N1 / N2)
          ListenableBuilder(
            listenable: Listenable.merge([
              _ttsService.stateNotifier,
              _ttsService2.stateNotifier,
            ]),
            builder: (context, _) {
              final int kohde = _kohdeNakyma;
              final tts = _aktiivinenTts;
              final bool isPlaying = tts.state == BookTtsState.playing;
              final bool isPaused = tts.state == BookTtsState.paused;
              final bool isActive = tts.isSpeechActive;

              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_kaksiNayttoa)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _asetaAktiivinenNakyma(kohde == 1 ? 2 : 1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        margin: const EdgeInsets.only(right: 2),
                        decoration: BoxDecoration(
                          color: kohde == 1 ? Colors.orange.shade700 : Colors.blue.shade700,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'N$kohde',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  GestureDetector(
                    onLongPress: () async {
                      final valittu = await tts.avaaKielivalikko(context);
                      if (valittu != null && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Puhekieleksi asetettu: $valittu'),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      }
                    },
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 38, minHeight: 36),
                      icon: Icon(
                        isPlaying
                            ? Icons.pause_circle_filled
                            : (isPaused ? Icons.play_circle_filled : Icons.record_voice_over),
                        color: isPlaying
                            ? Colors.amber.shade900
                            : (isPaused ? Colors.blue.shade900 : Colors.black87),
                        size: 23,
                      ),
                      tooltip: isPlaying
                          ? 'Pysäytä näkymän $kohde puhe (Pause)\nPidä pohjassa valitaksesi kielen'
                          : (isPaused
                              ? 'Jatka näkymän $kohde puhetta\nPidä pohjassa valitaksesi kielen'
                              : 'Lue näkymä $kohde ääneen (TTS)\nPidä pohjassa valitaksesi kielen'),
                      onPressed: () {
                        if (isPlaying) {
                          tts.pause();
                        } else if (isPaused) {
                          _jatkaPuhetta(kohde);
                        } else {
                          _aloitaPuheNykyiseltaSivulta(viewIndex: kohde);
                        }
                      },
                    ),
                  ),
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                    icon: Icon(
                      Icons.stop_circle,
                      color: isActive ? Colors.red.shade700 : Colors.black26,
                      size: 23,
                    ),
                    tooltip: isActive ? 'Pysäytä näkymän $kohde puhemoodi' : 'Puhe ei ole päällä',
                    onPressed: isActive
                        ? () {
                            tts.stop();
                          }
                        : null,
                  ),
                ],
              );
            },
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 38, minHeight: 36),
            icon: Icon(_naytaHaku ? Icons.search_off : Icons.search, color: Colors.black87, size: 22),
            tooltip: 'Etsi tekstistä',
            onPressed: () {
              setState(() {
                _naytaHaku = !_naytaHaku;
                if (!_naytaHaku) {
                  _hakuSana = "";
                  _hakutulokset = [];
                  _nykyinenHakuIndeksi = -1;
                  _searchController.clear();
                }
              });
            },
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
            icon: const Icon(Icons.exposure, color: Colors.black87, size: 20),
            tooltip: 'Koko näyttö (piilota valikot ja TTS-palkki)',
            onPressed: _vaihdaKokoNaytto,
          ),
          const SizedBox(width: 4),
        ],
        // 2. rivi: Teema, Kirjanmerkit, Zoom-ohjaimet ja 2 näkymää -valinta
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(38),
          child: Container(
            height: 38,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Colors.black12, width: 0.7)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 38, minHeight: 34),
                  icon: const Icon(Icons.contrast, color: Colors.black87, size: 21),
                  tooltip: 'Yötila, Sepia, riviväli ja fontti',
                  onPressed: () => ReaderSettingsService.avaaTeemaAsetukset(context, onEpub: true),
                ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 38, minHeight: 34),
                  icon: const Icon(Icons.bookmark_border, color: Colors.black87, size: 21),
                  tooltip: 'Kirjanmerkit ja muistiinpanot',
                  onPressed: _avaaKirjanmerkit,
                ),
                const Spacer(),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: const Icon(Icons.zoom_out, color: Colors.black87, size: 21),
                      onPressed: () => _muutaZoom(0.9),
                      tooltip: 'Pienennä tekstiä',
                    ),
                    Text(
                      "${((_fontSize / 18.0) * 100).toInt()}%",
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 11.5,
                        color: Colors.black87,
                      ),
                    ),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: const Icon(Icons.zoom_in, color: Colors.black87, size: 21),
                      onPressed: () => _muutaZoom(1.1),
                      tooltip: 'Suurenna tekstiä',
                    ),
                  ],
                ),
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text("2 s", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black87)),
                    Transform.scale(
                      scale: 0.85,
                      child: Checkbox(
                        value: _kaksiNayttoa,
                        onChanged: _vaihdaKaksiNayttoa,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      body: ValueListenableBuilder<ReaderAppearanceSettings>(
        valueListenable: ReaderSettingsService.notifier,
        builder: (context, appearance, _) => Container(
          color: appearance.themeMode.backgroundColor,
          child: SafeArea(
            top: _kokoNaytto,
            bottom: false,
            child: Stack(
              children: [
                Column(
                  children: [
                    if (_naytaHaku && !_kokoNaytto)
                    Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchController,
                              decoration: InputDecoration(
                                hintText: 'Hae tekstiä...',
                                filled: true,
                                fillColor: Colors.white,
                                border: const OutlineInputBorder(),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                                suffixIcon: IconButton(
                                  icon: const Icon(Icons.mic, color: Colors.deepOrange),
                                  tooltip: 'Äänihaku',
                                  onPressed: _avaaAanihaku,
                                ),
                              ),
                              onSubmitted: _suoritaHaku,
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.arrow_upward, color: appearance.themeMode.textColor),
                            onPressed: _hakutulokset.isNotEmpty ? () => _siirryHakuOsumaan(-1) : null,
                          ),
                          IconButton(
                            icon: Icon(Icons.arrow_downward, color: appearance.themeMode.textColor),
                            onPressed: _hakutulokset.isNotEmpty ? () => _siirryHakuOsumaan(1) : null,
                          ),
                          Text(
                            _hakutulokset.isNotEmpty
                                ? '${_nykyinenHakuIndeksi + 1} / ${_hakutulokset.length}'
                                : '0/0',
                            style: TextStyle(color: appearance.themeMode.textColor),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(
                          key: const ValueKey<String>('epub_pane_1'),
                          child: _buildEpubView(_sivuOhjain, 1, appearance),
                        ),
                        if (_kaksiNayttoa) ...[
                          const Divider(height: 2, thickness: 2, color: Colors.black26),
                          Expanded(
                            key: const ValueKey<String>('epub_pane_2'),
                            child: _buildEpubView(_sivuOhjain2, 2, appearance),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              // Kelluva lausesäädin ja pikatoiminnot
              if (_progressiveResult != null)
                SelectionControlPanel(
                  result: _progressiveResult,
                  onUnitChanged: _vaihdaValintaYksikko,
                  onExpand: _laajennaValintaa,
                  onShrink: _vahennaValintaa,
                  onShiftLeft: _siirraValintaaVasemmalle,
                  onShiftRight: _siirraValintaaOikealle,
                  onCopy: () {
                    final sel = _viimeisinValittuTeksti;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      TextActionHelper.kopioiLeikepoydalle(context, sel);
                    }
                  },
                  onWebSearch: () {
                    final sel = _viimeisinValittuTeksti;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      TextActionHelper.avaaVerkkohaku(context, sel);
                    }
                  },
                  onAiSearch: () {
                    final sel = _viimeisinValittuTeksti;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      TextActionHelper.avaaTekoalyhaku(context, sel);
                    }
                  },
                  onTranslate: () {
                    final sel = _viimeisinValittuTeksti;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      TextActionHelper.avaaKaannosTaiSanakirja(context, sel);
                    }
                  },
                  onReadFromHere: () {
                    final sel = _viimeisinValittuTeksti;
                    final view = _valinnanNakyma;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      _aloitaPuheValitustaTekstista(sel, viewIndex: view);
                    }
                  },
                  onBookmark: () {
                    final sel = _viimeisinValittuTeksti;
                    final view = _valinnanNakyma;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      _lisaaKirjanmerkki(
                        valittuTeksti: sel,
                        viewIndex: view,
                      );
                    }
                  },
                  onMetaotsikko: () {
                    final sel = _viimeisinValittuTeksti;
                    if (sel.isNotEmpty) {
                      _nollaaValinta();
                      _asetaMetaotsikoksi(sel);
                    }
                  },
                  onDismiss: _nollaaValinta,
                )
              else if (_valintaIlmoitus != null)
                SelectionNoticeOverlay(
                  noticeText: _valintaIlmoitus,
                  onTap: () {
                    if (_viimeisinValittuTeksti.isNotEmpty) {
                      TextActionHelper.naytaValintaPikavalikko(
                        context,
                        _viimeisinValittuTeksti,
                        onLisaaKirjanmerkki: () => _lisaaKirjanmerkki(
                          valittuTeksti: _viimeisinValittuTeksti,
                          viewIndex: _valinnanNakyma,
                        ),
                        onAsetaMetaotsikoksi: () => _asetaMetaotsikoksi(_viimeisinValittuTeksti),
                        onLueTasta: () => _aloitaPuheValitustaTekstista(
                          _viimeisinValittuTeksti,
                          viewIndex: _valinnanNakyma,
                        ),
                      );
                    }
                  },
                ),

              // 2e) 1-näkymässä alareunan TTS-ohjainpalkki; 2-näkymässä kummallakin näkymällä on oma palkkinsa
              if (!_kokoNaytto && !_kaksiNayttoa)
                _ttsService.rakennaAlapalkinOhjain(onResume: () => _jatkaPuhetta(1)),
            ],
          ),
          ),
        ),
      ),
    ),
  );
}

  Widget _buildEpubView(PageController controller, int viewIndex, ReaderAppearanceSettings appearance) {
    int nykyinen = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    int yhteensa = _kappaleet.length;
    final viewTts = viewIndex == 1 ? _ttsService : _ttsService2;
    final bool isFocused = !_kaksiNayttoa || _aktiivinenNakyma == viewIndex;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _asetaAktiivinenNakyma(viewIndex),
      child: Column(
        children: [
          if (_kaksiNayttoa)
            Container(
              height: 2.5,
              color: isFocused
                  ? (viewIndex == 1 ? Colors.orange.shade600 : Colors.blue.shade600)
                  : Colors.transparent,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
            child: Row(
              children: [
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
                  icon: Icon(Icons.toc, size: 20, color: appearance.themeMode.textColor),
                  tooltip: 'Sisällysluettelo ja lukuaika',
                  onPressed: () {
                    _asetaAktiivinenNakyma(viewIndex);
                    _avaaSisallysluettelo(viewIndex);
                  },
                ),
                if (_kaksiNayttoa) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _asetaAktiivinenNakyma(viewIndex),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      margin: const EdgeInsets.only(right: 2),
                      decoration: BoxDecoration(
                        color: isFocused
                            ? (viewIndex == 1 ? Colors.orange.shade700 : Colors.blue.shade700)
                            : Colors.grey.shade300,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'N$viewIndex:$nykyinen',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: isFocused ? Colors.white : Colors.black54,
                        ),
                      ),
                    ),
                  ),
                  _rakennaNakymaTtsPainikkeet(viewIndex, appearance.themeMode.textColor),
                ],
              Expanded(
                child: yhteensa > 1
                    ? Slider(
                        value: nykyinen.toDouble().clamp(1.0, yhteensa.toDouble()),
                        min: 1,
                        max: yhteensa.toDouble(),
                        divisions: yhteensa - 1,
                        label: nykyinen.toString(),
                        onChangeStart: (_) {
                          _tallennaLahtokohtaHistoriaan(viewIndex, syy: 'Liukusäädin');
                        },
                        onChanged: (double value) {
                          final int sivu = value.round().clamp(1, yhteensa);
                          setState(() {
                            if (viewIndex == 1) {
                              _nykyinenSivu = sivu;
                            } else {
                              _nykyinenSivu2 = sivu;
                            }
                          });
                          if (controller.hasClients) {
                            controller.jumpToPage(sivu - 1);
                          }
                        },
                      )
                    : Center(
                        child: Text(
                          'Sivu $nykyinen / $yhteensa',
                          style: TextStyle(fontSize: 12, color: appearance.themeMode.textColor),
                        ),
                      ),
              ),
              _rakennaLahtokohtaHistoriaNappi(viewIndex),
            ],
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              PageView.builder(
                key: ValueKey<String>('epub_pageview_$viewIndex'),
                controller: controller,
                itemCount: yhteensa,
            onPageChanged: (index) async {
              int uusiSivu = index + 1;
              setState(() {
                if (viewIndex == 1) {
                  _nykyinenSivu = uusiSivu;
                  _viimeisinScrollRatio = 0.0;
                } else {
                  _nykyinenSivu2 = uusiSivu;
                }
              });
              if (viewIndex == 1) {
                // Päivitetään lukukohta vain RAM-muistiin (ei levykirjoitusta lukiessa)
                ReadingPositionService.paivitaLukukohtaMuistissa(
                  bookPath: widget.tiedostoPolku,
                  pageNumber: uusiSivu,
                  scrollOffsetRatio: 0.0,
                  isPdf: false,
                );
              }
            },
            itemBuilder: (context, index) {
              final kappale = _kappaleet[index];
              String html = _valmisteleHtml(index, kappale.htmlContent ?? '');

              // Korostetaan tallennetut pysyvät yliviivaukset (Highlights)
              html = _korostaTallennetutYliviivaukset(html, index + 1);

              // Korostetaan valittu alue ja asetetaan näkyvät markeeraustagit ◀ ▶
              if (viewIndex == _valinnanNakyma &&
                  index == ((viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2) - 1) &&
                  _progressiveResult != null &&
                  _progressiveResult!.selectedText.isNotEmpty) {
                html = _korostaValittuAlue(html, _progressiveResult!.selectedText);
              }

              if (viewIndex == 1 && _hakuSana.length >= 3) {
                // Lasketaan, mikäli tässä luvussa on aktiivinen osuma
                int aktiivinenOsumaLuvussa = -1;
                if (_nykyinenHakuIndeksi != -1) {
                  final osuma = _hakutulokset[_nykyinenHakuIndeksi];
                  if (osuma['chapter'] == index) {
                    // Selvitetään osuman järjestysnumero TÄMÄN luvun sisällä
                    aktiivinenOsumaLuvussa = 0;
                    for (int i = 0; i < _nykyinenHakuIndeksi; i++) {
                      if (_hakutulokset[i]['chapter'] == index) {
                        aktiivinenOsumaLuvussa++;
                      }
                    }
                  }
                }
                html = _etsiJaKorosta(html, _hakuSana, aktiivinenOsumaLuvussa);
              }
              
              final controllersMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
              controllersMap[index] ??= ScrollController();

              return Padding(
                padding: const EdgeInsets.all(16.0),
                child: NotificationListener<ScrollNotification>(
                  onNotification: (ScrollNotification notification) {
                    if (notification is ScrollStartNotification && notification.dragDetails != null) {
                      if (viewIndex == 1) {
                        _isUserScrolling1 = true;
                      } else {
                        _isUserScrolling2 = true;
                      }
                    } else if (notification is ScrollEndNotification) {
                      if (viewIndex == 1) {
                        _isUserScrolling1 = false;
                      } else {
                        _isUserScrolling2 = false;
                      }
                    }
                    if (viewIndex == 1 && notification.metrics.maxScrollExtent > 0) {
                      final ratio = (notification.metrics.pixels / notification.metrics.maxScrollExtent).clamp(0.0, 1.0);
                      _viimeisinScrollRatio = ratio;
                      // Vierittäessä päivitetään vain RAM-muistiin ilman levyn kuormitusta
                      ReadingPositionService.paivitaLukukohtaMuistissa(
                        bookPath: widget.tiedostoPolku,
                        pageNumber: _nykyinenSivu,
                        scrollOffsetRatio: ratio,
                        isPdf: false,
                      );
                    }
                    return false;
                  },
                  child: SingleChildScrollView(
                    controller: controllersMap[index],
                    child: SelectionArea(
                    onSelectionChanged: (content) {
                      final text = content?.plainText ?? '';
                      _valittuEpubTeksti = text;
                      if (text.trim().isNotEmpty) {
                        _viimeisinEiTyhjaEpubValinta = text;
                        _naytaValintaIlmoitus(
                          text,
                          viewIndex: viewIndex,
                          chapterIndex: index,
                        );
                      }
                    },
                    contextMenuBuilder: (context, selectableRegionState) {
                      final buttonItems = selectableRegionState.contextMenuButtonItems;

                      final copyIdx = buttonItems.indexWhere((it) => it.type == ContextMenuButtonType.copy);
                      if (copyIdx != -1) {
                        buttonItems[copyIdx] = ContextMenuButtonItem(
                          type: ContextMenuButtonType.copy,
                          label: 'Kopioi',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            TextActionHelper.kopioiLeikepoydalle(context, valittu);
                          },
                        );
                      }

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Verkkohaku',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            TextActionHelper.avaaVerkkohaku(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Tekoälyhaku',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            TextActionHelper.avaaTekoalyhaku(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Käännä / Sanakirja',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            TextActionHelper.avaaKaannosTaiSanakirja(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Lue tästä (TTS)',
                          onPressed: () {
                            // Otetaan valittu teksti talteen ENNEN hideToolbar()-kutsua,
                            // ettei valikon sulkeminen tyhjennä valintaa kesken.
                            final String valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            _aloitaPuheValitustaTekstista(
                              valittu,
                              viewIndex: viewIndex,
                              pakotaSivu: index + 1,
                            );
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Kirjanmerkki',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            _lisaaKirjanmerkki(
                              valittuTeksti: valittu,
                              viewIndex: viewIndex,
                            );
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Metaotsikkoon',
                          onPressed: () {
                            final valittu = _valittuEpubTeksti.trim().isNotEmpty
                                ? _valittuEpubTeksti
                                : _viimeisinEiTyhjaEpubValinta;
                            selectableRegionState.hideToolbar();
                            _nollaaValinta();
                            _asetaMetaotsikoksi(valittu);
                          },
                        ),
                      );

                      return AdaptiveTextSelectionToolbar.buttonItems(
                        anchors: selectableRegionState.contextMenuAnchors,
                        buttonItems: buttonItems,
                      );
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onDoubleTapDown: (details) {
                        _kasitteleKaksoisnapautus(index, details.localPosition, viewIndex: viewIndex);
                      },
                      onLongPressStart: (details) {
                        _kasitteleKaksoisnapautus(index, details.localPosition, viewIndex: viewIndex);
                      },
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          viewTts.stateNotifier,
                          viewTts.currentWordNotifier,
                          viewTts.progressNotifier,
                        ]),
                        builder: (context, _) {
                          final String ttsWord = viewTts.currentWord;
                          final int ttsChapterIdx =
                              (viewTts.currentPageNumber > 0 ? viewTts.currentPageNumber : nykyinen) - 1;
                          String renderedHtml = html;
                          if (index == ttsChapterIdx &&
                              viewTts.isSpeechActive &&
                              ttsWord.trim().isNotEmpty) {
                            final fullLen = viewTts.currentFullText.length;
                            final ratio = fullLen > 0
                                ? (viewTts.currentWordStart / fullLen).clamp(0.0, 1.0)
                                : 0.0;
                            renderedHtml = _korostaTtsSana(
                              renderedHtml,
                              ttsWord,
                              ratio,
                              viewIndex: viewIndex,
                              pageNumber: index + 1,
                              resetSequence: viewTts.currentWordStart == 0,
                              borderColorHex: viewIndex == 1 ? '#ea580c' : '#0284c7',
                            );
                          }
                          final anchorKey = viewIndex == 1 ? _ttsAnchorKey1 : _ttsAnchorKey2;
                          return HtmlWidget(
                            renderedHtml,
                            textStyle: TextStyle(
                              fontSize: _fontSize,
                              height: appearance.lineHeight,
                              fontFamily: appearance.fontFamily.fontFamily,
                              color: appearance.themeMode.textColor,
                            ),
                            customWidgetBuilder: (element) {
                              if (element.localName == 'span' &&
                                  element.attributes['data-tts-anchor'] == '1') {
                                return InlineCustomWidget(
                                  child: SizedBox(key: anchorKey, width: 1, height: 1),
                                );
                              }
                              return null;
                            },
                            onTapUrl: (url) {
                              _kasitteleLinkki(url, viewIndex, index);
                              return true;
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            );
            },
          ),
              // Koko näytön tilassa pieni plus-minus-ikoni leijuu suoraan slide-palkin alapuolella
              if (_kokoNaytto && viewIndex == 1)
                Positioned(
                  top: 6,
                  right: 10,
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(16),
                    elevation: 2,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: _vaihdaKokoNaytto,
                      child: const Tooltip(
                        message: 'Palauta valikot ja TTS-palkki',
                        child: Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(
                            Icons.exposure,
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // Leijuva TTS-ohjainpalkki näkyy 2-näkymässä fokusoidun näkymän alareunassa
              if (!_kokoNaytto && _kaksiNayttoa && isFocused)
                viewTts.rakennaAlapalkinOhjain(
                  compact: true,
                  viewLabel: 'N$viewIndex',
                  onResume: () => _jatkaPuhetta(viewIndex),
                ),
            ],
          ),
        ),
      ],
    ),
    );
  }

  void _kasitteleLinkki(String url, int sourceViewIndex, int sourceChapterIndex) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || _kappaleet.isEmpty) return;

    final int targetViewIndex = BookNavigationHelper.laskeKohdeNakyma(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _kaksiNayttoa,
    );

    // 1. Rikastetun sisällysluettelon suora kappalelinkki
    if (trimmed.startsWith('fepub-chapter://')) {
      final idx = int.tryParse(trimmed.substring('fepub-chapter://'.length));
      if (idx != null && idx >= 0 && idx < _kappaleet.length) {
        _siirryEpubKappaleeseen(idx, targetViewIndex: targetViewIndex);
      }
      return;
    }

    // 2. Rikastetun indeksisanan monisivuvalinta
    if (trimmed.startsWith('fepub-index://')) {
      final uri = Uri.tryParse(trimmed);
      final term = uri != null ? Uri.decodeComponent(uri.host.isNotEmpty ? uri.host : uri.path) : '';
      final pagesStr = uri?.queryParameters['pages'] ?? '';
      final pages = pagesStr
          .split(',')
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .where((p) => p >= 1)
          .toList();
      if (pages.length == 1) {
        _siirryEpubSivunumerolla(
          pages.first,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      } else if (pages.length > 1) {
        _naytaEpubSivuValitsin(
          otsikko: term,
          sivut: pages,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      }
      return;
    }

    // 3. Rikastetun sisällysluettelon tai indeksin sivunumerolinkki
    if (trimmed.startsWith('fepub-page://')) {
      final pageNum = int.tryParse(trimmed.substring('fepub-page://'.length));
      if (pageNum != null && pageNum >= 1) {
        _siirryEpubSivunumerolla(
          pageNum,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      }
      return;
    }

    // 4. Normaali EPUB-sisäinen hyperlinkki (tiedosto ja/tai #ankkuri)
    final resolved = BookNavigationHelper.ratkaiseEpubLinkki(
      url: trimmed,
      nykyinenKappaleIndeksi: sourceChapterIndex,
      kappaleet: _kappaleet,
    );
    if (resolved != null) {
      _siirryEpubKappaleeseen(
        resolved.chapterIndex,
        targetViewIndex: targetViewIndex,
        anchorId: resolved.anchorId,
      );
    }
  }

  int? _laskeSuurinViitattuSivuLuvussa(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= _kappaleet.length) return null;
    final raw = _kappaleet[chapterIndex].htmlContent ?? '';
    final plain = raw.replaceAll(RegExp(r'<[^>]*>'), ' ');
    int maxPage = 0;
    for (final m in RegExp(r'\b(\d{1,4})\b').allMatches(plain)) {
      final v = int.tryParse(m.group(1)!) ?? 0;
      if (v > maxPage && v < 4000) {
        maxPage = v;
      }
    }
    return maxPage > 0 ? maxPage : null;
  }

  void _siirryEpubSivunumerolla(
    int sivuNumero, {
    required int targetViewIndex,
    required int sourceChapterIndex,
  }) {
    final maxRef = _laskeSuurinViitattuSivuLuvussa(sourceChapterIndex);
    final resolved = BookNavigationHelper.ratkaiseEpubSivuNumero(
      sivuNumero: sivuNumero,
      kappaleet: _kappaleet,
      suurinViitattuSivu: maxRef,
    );
    if (resolved != null) {
      _siirryEpubKappaleeseen(
        resolved.chapterIndex,
        targetViewIndex: targetViewIndex,
        anchorId: resolved.anchorId,
        viitattuSivuNumero: sivuNumero,
      );
    }
  }

  void _naytaEpubSivuValitsin({
    required String otsikko,
    required List<int> sivut,
    required int targetViewIndex,
    required int sourceChapterIndex,
  }) {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                otsikko.isNotEmpty
                    ? 'Indeksi: "$otsikko" — valitse kohdesivu'
                    : 'Valitse kohdesivu',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              if (_kaksiNayttoa)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    'Avautuu näkymään $targetViewIndex',
                    style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade700),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: sivut
                    .map(
                      (sivu) => ActionChip(
                        avatar: const Icon(Icons.menu_book, size: 16),
                        label: Text('Sivu $sivu', style: const TextStyle(fontWeight: FontWeight.bold)),
                        backgroundColor: Colors.green.shade50,
                        onPressed: () {
                          Navigator.pop(ctx);
                          _siirryEpubSivunumerolla(
                            sivu,
                            targetViewIndex: targetViewIndex,
                            sourceChapterIndex: sourceChapterIndex,
                          );
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _siirryEpubKappaleeseen(
    int targetChapterIndex, {
    required int targetViewIndex,
    String? anchorId,
    int? viitattuSivuNumero,
    bool tallennaLahtokohta = true,
    String syy = 'Linkki',
    double? scrollRatio,
  }) {
    if (targetChapterIndex < 0 || targetChapterIndex >= _kappaleet.length) return;

    final int nykyinenTargetSivu = targetViewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    if (tallennaLahtokohta && nykyinenTargetSivu != (targetChapterIndex + 1)) {
      _tallennaLahtokohtaHistoriaan(targetViewIndex, syy: syy);
    }

    final PageController targetController =
        targetViewIndex == 1 ? _sivuOhjain : _sivuOhjain2;
    final int targetSivu = targetChapterIndex + 1;

    setState(() {
      if (targetViewIndex == 1) {
        _nykyinenSivu = targetSivu;
      } else {
        _nykyinenSivu2 = targetSivu;
      }
    });

    if (targetController.hasClients) {
      if (targetController.page?.round() != targetChapterIndex) {
        targetController.animateToPage(
          targetChapterIndex,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeInOut,
        );
      }
    }

    if (targetViewIndex == 1) {
      ReadingPositionService.paivitaLukukohtaMuistissa(
        bookPath: widget.tiedostoPolku,
        pageNumber: targetSivu,
        scrollOffsetRatio: scrollRatio ?? 0.0,
        isPdf: false,
      );
    }

    // Vieritetään ankkurin tai tallennetun lähtökohdan kohdalle luvun sisällä
    if (scrollRatio != null && scrollRatio > 0.0) {
      _vieritaNakymaKohtaan(targetViewIndex, targetChapterIndex, scrollRatio);
    } else if (anchorId != null && anchorId.isNotEmpty) {
      final targetHtml = _kappaleet[targetChapterIndex].htmlContent ?? '';
      final ratio = BookNavigationHelper.laskeAnkkurinSijainti(targetHtml, anchorId);
      if (ratio > 0.0) {
        _vieritaNakymaKohtaan(targetViewIndex, targetChapterIndex, ratio);
      }
    }

    if (_kaksiNayttoa && mounted) {
      final sivuInfo = viitattuSivuNumero != null && viitattuSivuNumero != targetSivu
          ? 'sivu $targetSivu (viite $viitattuSivuNumero)'
          : 'sivu $targetSivu';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Näkymä $targetViewIndex → $sivuInfo'),
            duration: const Duration(milliseconds: 1400),
          ),
        );
    }
  }

  void _vieritaNakymaKohtaan(
    int viewIndex,
    int chapterIdx,
    double ratio, [
    int yritykset = 0,
  ]) {
    if (!mounted || ratio <= 0.0) return;
    final map = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final ctrl = map[chapterIdx];
    if (ctrl != null && ctrl.hasClients && ctrl.position.maxScrollExtent > 0) {
      final double kokoKorkeus = ctrl.position.maxScrollExtent + ctrl.position.viewportDimension;
      final double target = (kokoKorkeus * ratio - (ctrl.position.viewportDimension * 0.2))
          .clamp(0.0, ctrl.position.maxScrollExtent);
      ctrl.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    } else if (yritykset < 8) {
      Future.delayed(const Duration(milliseconds: 150), () {
        _vieritaNakymaKohtaan(viewIndex, chapterIdx, ratio, yritykset + 1);
      });
    }
  }

  String _valmisteleHtml(int index, String rawHtml) {
    if (_chapterHtmlCache.containsKey(index)) {
      return _chapterHtmlCache[index]!;
    }

    String processedHtml = TextEncodingHelper.korjaaMerkistovirheet(rawHtml);
    if (_kirja != null && _kirja!.content?.images != null) {
      final images = _kirja!.content!.images;

      images.forEach((fileName, imageFile) {
        if (imageFile.content != null) {
          String shortName = p.basename(fileName);
          if (processedHtml.contains(shortName)) {
            final dataUrl = _imageBase64Cache.putIfAbsent(fileName, () {
              String base64Image = base64Encode(imageFile.content!);
              String mimeType = _getMimeType(fileName);
              return 'data:$mimeType;base64,$base64Image';
            });

            final regex = RegExp('src\\s*=\\s*["\']([^"]*${RegExp.escape(shortName)})["\']', caseSensitive: false);
            processedHtml = processedHtml.replaceAll(regex, 'src="$dataUrl"');
          }
        }
      });
    }

    // Jos kappale on sisällysluettelo tai hakemisto/indeksi, rikastetaan myös
    // linkittämättömät sivuviittaukset ja indeksisanat klikattaviksi linkeiksi.
    if (index >= 0 && index < _kappaleet.length) {
      final plainText = BookTtsService.valmisteleTekstiPuheeksi(processedHtml);
      if (BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
        teksti: plainText,
        otsikko: _kappaleet[index].title,
      )) {
        processedHtml = BookNavigationHelper.linkitaSisallysJaIndeksiHtml(
          processedHtml,
          kappaleOtsikot: _kappaleet.map((k) => k.title ?? '').toList(),
        );
      }
    }

    _chapterHtmlCache[index] = processedHtml;
    return processedHtml;
  }

  String _getMimeType(String fileName) {
    String ext = p.extension(fileName).toLowerCase();
    switch (ext) {
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.png':
        return 'image/png';
      case '.gif':
        return 'image/gif';
      case '.svg':
        return 'image/svg+xml';
      default:
        return 'image/jpeg';
    }
  }

  String _etsiJaKorosta(String html, String query, int activeMatchIndex) {
    if (query.trim().isEmpty) return html;

    return _korvaaVainTekstiosuuksissa(
      html,
      query,
      vainEnsimmainen: false,
      replacer: (match, counter) {
        String color = (counter == activeMatchIndex) ? "orange" : "yellow";
        return '<mark style="background-color: $color; color: black;">${match.group(0)}</mark>';
      },
    );
  }

  /// Maalaa ja korostaa parhaillaan TTS-puheessa luettavan sanan HTML-tekstistä.
  /// Suosii kokonaisia sanaosumia ja etenee lukemisjärjestyksessä eteenpäin,
  /// skaalautuen automaattisesti nykyisen fonttikoon/zoomaustason mukana (font-size: inherit)
  /// ja liittäen mukaan ankkurin tarkkaa vierityskeskitystä varten.
  String _korostaTtsSana(
    String html,
    String rawWord,
    double progressRatio, {
    int viewIndex = 1,
    int pageNumber = 1,
    bool resetSequence = false,
    String borderColorHex = '#ea580c',
  }) {
    final cleanWord = rawWord
        .trim()
        .replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
    if (cleanWord.isEmpty || html.isEmpty) return html;

    final tagRegex = RegExp(r'<[^>]+>');
    final List<({int htmlStart, int htmlEnd, int plainStart})> textSpans = [];
    final plainBuf = StringBuffer();
    int lastEnd = 0;

    for (final tagMatch in tagRegex.allMatches(html)) {
      if (tagMatch.start > lastEnd) {
        final chunk = html.substring(lastEnd, tagMatch.start);
        textSpans.add((
          htmlStart: lastEnd,
          htmlEnd: tagMatch.start,
          plainStart: plainBuf.length,
        ));
        plainBuf.write(chunk);
      }
      lastEnd = tagMatch.end;
    }
    if (lastEnd < html.length) {
      final chunk = html.substring(lastEnd);
      textSpans.add((
        htmlStart: lastEnd,
        htmlEnd: html.length,
        plainStart: plainBuf.length,
      ));
      plainBuf.write(chunk);
    }

    final plainText = plainBuf.toString();
    if (plainText.isEmpty) return html;

    int prevOffset = viewIndex == 1 ? _lastEpubMatchPlainOffset1 : _lastEpubMatchPlainOffset2;
    final int prevPage = viewIndex == 1 ? _lastEpubMatchPage1 : _lastEpubMatchPage2;
    if (resetSequence || prevPage != pageNumber) {
      prevOffset = -1;
    }

    final osuma = BookNavigationHelper.etsiTtsSanaOsuma(
      haystack: plainText,
      rawWord: cleanWord,
      progressRatio: progressRatio,
      edellinenOsumaAlku: prevOffset,
    );
    if (osuma == null) return html;

    if (viewIndex == 1) {
      _lastEpubMatchPlainOffset1 = osuma.start;
      _lastEpubMatchPage1 = pageNumber;
    } else {
      _lastEpubMatchPlainOffset2 = osuma.start;
      _lastEpubMatchPage2 = pageNumber;
    }

    // Paikallistetaan osuma alkuperäisestä HTML-merkkijonosta koskematta tageihin
    for (final span in textSpans) {
      final int spanLen = span.htmlEnd - span.htmlStart;
      final int spanPlainEnd = span.plainStart + spanLen;
      if (osuma.start >= span.plainStart && osuma.end <= spanPlainEnd) {
        final int relStart = osuma.start - span.plainStart;
        final int relEnd = osuma.end - span.plainStart;
        final int absStart = span.htmlStart + relStart;
        final int absEnd = span.htmlStart + relEnd;
        final matchedWord = html.substring(absStart, absEnd);
        return '${html.substring(0, absStart)}'
            '<span data-tts-anchor="1"></span>'
            '<mark style="background-color: #fde047; color: #000000; font-size: inherit; line-height: inherit; font-weight: bold; border-radius: 3px; border-bottom: 2px solid $borderColorHex;">$matchedWord</mark>'
            '${html.substring(absEnd)}';
      }
    }
    return html;
  }
}
