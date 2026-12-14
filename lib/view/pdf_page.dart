import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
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
import '../util/voice_service.dart';
import 'toc_page_thumbnail_strip.dart';

class PdfLukuruutu extends StatefulWidget {
  final String tiedostoPolku;
  final int aloitusSivu;

  const PdfLukuruutu({
    super.key,
    required this.tiedostoPolku,
    required this.aloitusSivu,
  });

  @override
  State<PdfLukuruutu> createState() => _PdfLukuruutuState();
}

class _PdfLukuruutuState extends State<PdfLukuruutu> with WidgetsBindingObserver {
  late PdfViewerController _pdfController1;
  late PdfViewerController _pdfController2;
  late PdfTextSearcher _textSearcher1;
  late PdfTextSearcher _textSearcher2;
  int _nykyinenSivu = 1;
  int _nykyinenSivu2 = 1;
  int _yhteensaSivuja = 0;
  String? _paivitettyOtsikko;
  String? _paikallinenPdfPolku;
  String? _latausVirhe;
  bool _kaksiNayttoa = false;
  bool _nakyma2Kaytetty = false;
  int _aktiivinenNakyma = 1;
  int _valinnanNakyma = 1;
  bool _naytaHaku = false;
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
  final TextEditingController _searchController = TextEditingController();

  // Valintailmoituksen ja lausesäätimen hallinta
  final ProgressiveTextSelector _progressiveSelector = ProgressiveTextSelector();
  ProgressiveSelectionResult? _progressiveResult;
  String? _valintaIlmoitus;
  Timer? _ilmoitusAjastin;
  String _viimeisinValittuTeksti = '';
  int? _viimeisinValittuPdfSivu;
  int? _viimeisinValittuPdfCharStart;
  int? _viimeisinValittuPdfRawLen;
  int _pdfValintaKorostusSivu = 0;
  int _pdfValintaKorostusAlku = 0;
  int _pdfValintaKorostusLoppu = 0;

  // Puhepalvelut (TTS) erikseen näkymille 1 ja 2 (kummallakin oma puhekohta, korostus ja keskitys)
  late final BookTtsService _ttsService;
  late final BookTtsService _ttsService2;
  PdfPageRawText? _nykyinenPdfRawText;
  PdfPageRawText? _nykyinenPdfRawText2;
  PdfRect? _ttsHighlightRect;
  PdfRect? _ttsHighlightRect2;
  int _ttsHighlightPage = 1;
  int _ttsHighlightPage2 = 1;
  bool _ttsTilaPalautettu = false;
  bool _ttsTilaPalautettu2 = false;
  bool _isUserInteracting1 = false;
  bool _isUserInteracting2 = false;
  int _lastPdfMatchIndex1 = -1;
  int _lastPdfMatchIndex2 = -1;
  int _lastPdfMatchPage1 = -1;
  int _lastPdfMatchPage2 = -1;

  // Sisällysluettelo- ja indeksinavigoinnin välimuisti (sivujen raakatekstit ja sivunumero-offset)
  final Map<int, PdfPageRawText> _pdfRawTextCache = {};
  int? _pdfPainettuSivuOffset;

  // Lähtökohtahistoria erikseen näkymille 1 ja 2 (10 viimeistä lähtökohtaa / näkymä)
  final JumpHistoryManager _jumpHistory1 = JumpHistoryManager(maxEntries: 10);
  final JumpHistoryManager _jumpHistory2 = JumpHistoryManager(maxEntries: 10);

  // Tallennetut kirjanmerkit/yliviivaukset ja PDF-outline (sisällysluettelo)
  List<BookBookmark> _tallennetutMerkit = [];
  List<PdfOutlineNode>? _pdfOutline;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReaderSettingsService.lataaAsetukset();
    _lataaTallennetutMerkit();
    _nykyinenSivu = widget.aloitusSivu;
    _nykyinenSivu2 = widget.aloitusSivu;

    _ttsService = _luoPdfTtsInstanssi(viewIndex: 1, storageKeySuffix: '');
    _ttsService2 = _luoPdfTtsInstanssi(viewIndex: 2, storageKeySuffix: 'view2');
    _ttsService.stateNotifier.addListener(_onTtsStateChanged1);
    _ttsService2.stateNotifier.addListener(_onTtsStateChanged2);

    _pdfController1 = PdfViewerController();
    _pdfController2 = PdfViewerController();

    _textSearcher1 = PdfTextSearcher(_pdfController1);
    _textSearcher2 = PdfTextSearcher(_pdfController2);

    _textSearcher1.addListener(_onSearchChanged);
    _textSearcher2.addListener(_onSearchChanged);

    // Alustetaan aloitussivu RAM-muistiin (ei levykirjoitusta lukiessa)
    ReadingPositionService.paivitaLukukohtaMuistissa(
      bookPath: widget.tiedostoPolku,
      pageNumber: _nykyinenSivu,
      isPdf: true,
    );

    // Valmistellaan PDF-tiedosto (suoraluvussa välitön, SAF:ssa välimuistikopion kautta)
    if (!widget.tiedostoPolku.startsWith('content://')) {
      _paikallinenPdfPolku = widget.tiedostoPolku;
    } else {
      _valmisteleSafPdf();
    }
  }

  Future<void> _valmisteleSafPdf() async {
    try {
      final paikallinenPolku = await BookStorageService.instance.valmisteleLukuTiedosto(
        widget.tiedostoPolku,
      );
      if (mounted) {
        setState(() {
          _paikallinenPdfPolku = paikallinenPolku;
          _latausVirhe = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _latausVirhe = 'PDF-tiedoston avaaminen epäonnistui: $e';
        });
      }
    }
  }

  BookTtsService _luoPdfTtsInstanssi({
    required int viewIndex,
    required String storageKeySuffix,
  }) {
    return BookTtsService(
      storageKeySuffix: storageKeySuffix,
      onWordSpoken: (word, startOffset, endOffset) {
        _paivitaPdfTtsKorostusJaKeskitus(
          word,
          startOffset,
          endOffset,
          viewIndex: viewIndex,
        );
      },
      onPageFinished: () {
        if (!mounted) return;
        _siirrySeuraavallePdfSivulleTts(viewIndex);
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

  void _onTtsStateChanged1() {
    if (_ttsService.state == BookTtsState.idle && _ttsHighlightRect != null) {
      _ttsHighlightRect = null;
      if (_pdfController1.isReady) {
        _pdfController1.invalidate();
      }
    }
  }

  void _onTtsStateChanged2() {
    if (_ttsService2.state == BookTtsState.idle && _ttsHighlightRect2 != null) {
      _ttsHighlightRect2 = null;
      if (_pdfController2.isReady) {
        _pdfController2.invalidate();
      }
    }
  }

  /// Siirtyy PDF-sivun päätyttyä sujuvasti seuraavalle tekstiä sisältävälle sivulle
  /// säilyttäen käyttäjän nykyisen zoomaustason ja keskittäen uuden sivun ensimmäiseen sanaan.
  Future<void> _siirrySeuraavallePdfSivulleTts(int viewIndex) async {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!ctrl.isReady || _yhteensaSivuja <= 0) return;

    final int curPage = tts.currentPageNumber > 0
        ? tts.currentPageNumber
        : (viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2);
    if (curPage >= _yhteensaSivuja) return;

    final double savedZoom = ctrl.currentZoom;

    // Etsitään seuraava sivu, jolla on luettavaa tekstiä (ohitetaan korkeintaan 5 tyhjää/kuvasivua)
    int nextPage = curPage + 1;
    String nextText = '';
    int ohitetut = 0;
    while (nextPage <= _yhteensaSivuja && ohitetut < 5) {
      final rawText = await _haePdfSivunTeksti(nextPage, viewIndex: viewIndex);
      final cleaned = BookTtsService.valmistelePdfTekstiPuheeksi(rawText);
      if (cleaned.isNotEmpty) {
        nextText = cleaned;
        break;
      }
      nextPage++;
      ohitetut++;
    }
    if (!mounted || nextPage > _yhteensaSivuja || nextText.isEmpty) return;

    // Nollataan vanhan sivun korostus ja sanahakukursori
    if (viewIndex == 1) {
      _ttsHighlightRect = null;
      _ttsHighlightPage = nextPage;
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = nextPage;
      _nykyinenSivu = nextPage;
    } else {
      _ttsHighlightRect2 = null;
      _ttsHighlightPage2 = nextPage;
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = nextPage;
      _nykyinenSivu2 = nextPage;
    }
    if (mounted) setState(() {});

    // Siirrytään uuden sivun alkuun / ensimmäisen sanan kohdalle SÄILYTTÄEN nykyinen zoom.
    // Näytön ollessa sammutettuna ei odoteta vsync-animaatiota, jotta puhe jatkuu heti.
    final bool nayttoPaalla =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final pageLayouts = ctrl.layout.pageLayouts;
    if (nextPage >= 1 && nextPage <= pageLayouts.length) {
      final pageLayout = pageLayouts[nextPage - 1];
      final raw = viewIndex == 1 ? _nykyinenPdfRawText : _nykyinenPdfRawText2;
      final ensiSana = BookTtsService.laskeSanaSiirtyma(nextText, 0, 0);
      Offset kohde = Offset(
        pageLayout.center.dx,
        (pageLayout.top + (ctrl.visibleRect.height / 2.0))
            .clamp(pageLayout.top, pageLayout.bottom),
      );
      if (raw != null && raw.charRects.isNotEmpty && ensiSana != null) {
        final osuma = BookNavigationHelper.etsiTtsSanaOsuma(
          haystack: raw.fullText,
          rawWord: ensiSana.word,
          progressRatio: 0.0,
        );
        if (osuma != null) {
          final cStart = osuma.start.clamp(0, raw.charRects.length - 1);
          final cEnd = osuma.end.clamp(cStart + 1, raw.charRects.length);
          final firstRect = raw.charRects.boundingRect(start: cStart, end: cEnd);
          final docRect = ctrl.calcRectForRectInsidePage(pageNumber: nextPage, rect: firstRect);
          final keskitys = BookNavigationHelper.laskeSuurennettuTtsKeskitys(
            wordCenterX: docRect.center.dx,
            wordCenterY: docRect.center.dy,
            currentCenterX: pageLayout.center.dx,
            currentCenterY: docRect.center.dy,
            viewportWidth: ctrl.visibleRect.width,
            pageLeft: pageLayout.left,
            pageRight: pageLayout.right,
          );
          kohde = Offset(keskitys.targetX, keskitys.targetY);
        }
      }
      final targetMatrix = ctrl.calcMatrixFor(kohde, zoom: savedZoom);
      if (nayttoPaalla) {
        unawaited(ctrl.goTo(targetMatrix, duration: const Duration(milliseconds: 280)));
      } else {
        unawaited(ctrl.goTo(targetMatrix, duration: Duration.zero));
      }
    } else {
      unawaited(ctrl.goToPage(
        pageNumber: nextPage,
        duration: nayttoPaalla ? const Duration(milliseconds: 200) : Duration.zero,
      ));
    }

    if (!mounted) return;
    await tts.aloitaTaiJatkaPuhetta(
      teksti: nextText,
      bookPath: widget.tiedostoPolku,
      pageNumber: nextPage,
      aloitusOffset: 0,
    );
  }

  /// Keskittää PDF-näkymän valitun näkymän nykyiseen TTS-korostettuun sanaan
  /// säilyttäen käyttäjän aktiivisen zoomaustason (myös vaakasuunnassa suurennettuna).
  void _keskitaPdfTtsSanaan(int viewIndex, {bool pakota = false}) {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final raw = viewIndex == 1 ? _nykyinenPdfRawText : _nykyinenPdfRawText2;
    final hlRect = viewIndex == 1 ? _ttsHighlightRect : _ttsHighlightRect2;
    final int targetPage = viewIndex == 1 ? _ttsHighlightPage : _ttsHighlightPage2;

    if (!ctrl.isReady || hlRect == null || targetPage < 1) return;
    final pageLayouts = ctrl.layout.pageLayouts;
    if (targetPage > pageLayouts.length) return;

    final docRect = ctrl.calcRectForRectInsidePage(
      pageNumber: targetPage,
      rect: hlRect,
    );

    double? lineDocWidth;
    if (raw != null && raw.charRects.isNotEmpty) {
      final double wordCenterY = (hlRect.top + hlRect.bottom) / 2.0;
      final double wordHeight = (hlRect.top - hlRect.bottom).abs().clamp(6.0, 24.0);
      double lineMinLeft = hlRect.left;
      double lineMaxRight = hlRect.right;
      for (final r in raw.charRects) {
        if (r.isEmpty) continue;
        final double cy = (r.top + r.bottom) / 2.0;
        if ((cy - wordCenterY).abs() <= wordHeight * 0.65) {
          if (r.left < lineMinLeft) lineMinLeft = r.left;
          if (r.right > lineMaxRight) lineMaxRight = r.right;
        }
      }
      if (lineMaxRight > lineMinLeft) {
        final lineDocRect = ctrl.calcRectForRectInsidePage(
          pageNumber: targetPage,
          rect: PdfRect(lineMinLeft, hlRect.top, lineMaxRight, hlRect.bottom),
        );
        lineDocWidth = lineDocRect.width;
      }
    }

    final Rect pageLayout = pageLayouts[targetPage - 1];
    final Rect visibleRect = ctrl.visibleRect;
    final Offset currentCenter = ctrl.centerPosition;

    final keskitys = BookNavigationHelper.laskeSuurennettuTtsKeskitys(
      wordCenterX: docRect.center.dx,
      wordCenterY: docRect.center.dy,
      currentCenterX: currentCenter.dx,
      currentCenterY: currentCenter.dy,
      viewportWidth: visibleRect.width,
      pageLeft: pageLayout.left,
      pageRight: pageLayout.right,
      lineWidth: lineDocWidth,
      viewportHeight: visibleRect.height,
      pageTop: pageLayout.top,
      pageBottom: pageLayout.bottom,
    );

    if (pakota || keskitys.shouldMove) {
      final targetMatrix = ctrl.calcMatrixFor(
        Offset(keskitys.targetX, keskitys.targetY),
        zoom: ctrl.currentZoom,
      );
      ctrl.goTo(
        targetMatrix,
        duration: const Duration(milliseconds: 200),
      );
    }
  }

  /// Etsii puhutun sanan sijainnin PDF-sivun merkki-neliöistä (charRects),
  /// maalaa sanan ja vierittää PDF-näkymän niin, että puhuttu sana näkyy
  /// aina keskellä — myös vaakasuunnassa kun sivu on suurennettu riviä kapeammaksi.
  void _paivitaPdfTtsKorostusJaKeskitus(
    String rawWord,
    int startOffset,
    int endOffset, {
    int viewIndex = 1,
    bool pakotaKeskitus = false,
  }) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final raw = viewIndex == 1 ? _nykyinenPdfRawText : _nykyinenPdfRawText2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final int visiblePage = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    // Käytetään aina TTS:n todellista lukusivua, jotta toiselle sivulle selaaminen
    // ei piirrä väärän sivun koordinaatteja väärälle sivulle.
    final int targetPage = tts.currentPageNumber > 0 ? tts.currentPageNumber : visiblePage;

    if (raw == null || raw.fullText.isEmpty || raw.charRects.isEmpty) return;

    final fullTtsLen = tts.currentFullText.length;
    final double progressRatio = fullTtsLen > 0
        ? (startOffset / fullTtsLen).clamp(0.0, 1.0)
        : 0.0;

    int prevMatchIdx = viewIndex == 1 ? _lastPdfMatchIndex1 : _lastPdfMatchIndex2;
    final int prevMatchPage = viewIndex == 1 ? _lastPdfMatchPage1 : _lastPdfMatchPage2;
    if (prevMatchPage != targetPage || startOffset == 0) {
      prevMatchIdx = -1;
    }

    final osuma = BookNavigationHelper.etsiTtsSanaOsuma(
      haystack: raw.fullText,
      rawWord: rawWord,
      progressRatio: progressRatio,
      edellinenOsumaAlku: prevMatchIdx,
    );
    if (osuma == null) return;

    final int cStart = osuma.start.clamp(0, raw.charRects.length - 1);
    final int cEnd = osuma.end.clamp(cStart + 1, raw.charRects.length);
    final PdfRect wordRect = raw.charRects.boundingRect(start: cStart, end: cEnd);

    if (viewIndex == 1) {
      _ttsHighlightRect = wordRect;
      _ttsHighlightPage = targetPage;
      _lastPdfMatchIndex1 = osuma.start;
      _lastPdfMatchPage1 = targetPage;
    } else {
      _ttsHighlightRect2 = wordRect;
      _ttsHighlightPage2 = targetPage;
      _lastPdfMatchIndex2 = osuma.start;
      _lastPdfMatchPage2 = targetPage;
    }

    if (ctrl.isReady) {
      ctrl.invalidate();
      final bool isInteracting = viewIndex == 1 ? _isUserInteracting1 : _isUserInteracting2;
      // Ei keskeytetä käyttäjän zoomausta tai vieritystä kesken eleen.
      if (!isInteracting && (pakotaKeskitus || visiblePage == targetPage)) {
        _keskitaPdfTtsSanaan(viewIndex, pakota: pakotaKeskitus);
      }
    }
  }

  /// Piirtää valitun näkymän (1 tai 2) oman TTS-puheen korostusmaalauksen PDF-sivun kankaalle.
  /// Koordinaatit muunnetaan virallisella toRectInDocument-metodilla, joten maalaus skaalautuu
  /// ja pysyy täsmälleen puhutun sanan kohdalla kaikilla zoomaustasoilla ja vieritettäessä.
  PdfViewerPagePaintCallback _rakennaTtsWordPaintCallback(int viewIndex) {
    return (ui.Canvas canvas, Rect pageRect, PdfPage page) {
      final tts = viewIndex == 1 ? _ttsService : _ttsService2;
      final hlRect = viewIndex == 1 ? _ttsHighlightRect : _ttsHighlightRect2;
      final hlPage = viewIndex == 1 ? _ttsHighlightPage : _ttsHighlightPage2;

      if (hlRect != null && hlPage == page.pageNumber && tts.isSpeechActive) {
        final rect = hlRect.toRectInDocument(page: page, pageRect: pageRect);
        final double pad = (rect.height * 0.12).clamp(0.8, 2.8);
        final double radius = (rect.height * 0.16).clamp(1.5, 4.0);
        final double strokeWidth = (rect.height * 0.08).clamp(0.8, 2.0);
        final rrect = RRect.fromRectAndRadius(rect.inflate(pad), Radius.circular(radius));
        canvas.drawRRect(
          rrect,
          Paint()..color = const Color(0xFFFDE047).withValues(alpha: 0.65),
        );
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = viewIndex == 1 ? const Color(0xFFEA580C) : const Color(0xFF0284C7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth,
        );
      }
    };
  }

  /// Piirtää laajennetun/siirretyn PDF-tekstivalinnan korostuksen rivi kerrallaan
  /// niin, että maalaus alkaa tarkasti lauseen/sanan alusta ja päättyy sen loppuun.
  PdfViewerPagePaintCallback _rakennaPdfValintaPaintCallback(int viewIndex) {
    return (ui.Canvas canvas, Rect pageRect, PdfPage page) {
      if (_progressiveResult == null ||
          !_progressiveSelector.hasRangeSelection ||
          _valinnanNakyma != viewIndex ||
          _pdfValintaKorostusSivu != page.pageNumber ||
          _pdfValintaKorostusLoppu <= _pdfValintaKorostusAlku) {
        return;
      }
      final raw = _pdfRawTextCache[page.pageNumber];
      if (raw == null || raw.charRects.isEmpty) return;

      final int maxIdx = raw.charRects.length;
      final int s = _pdfValintaKorostusAlku.clamp(0, maxIdx - 1);
      final int e = _pdfValintaKorostusLoppu.clamp(s + 1, maxIdx);

      // Ryhmitellään merkit riveittäin, jotta monirivinen lause ei maalaa tyhjää tilaa rivin loppuun
      final List<PdfRect> lineRects = [];
      double? curLeft;
      double? curTop;
      double? curRight;
      double? curBottom;
      double? curCenterY;
      double curLineHeight = 10.0;

      void flushLine() {
        if (curLeft != null && curTop != null && curRight != null && curBottom != null) {
          lineRects.add(PdfRect(curLeft!, curTop!, curRight!, curBottom!));
        }
        curLeft = null;
        curTop = null;
        curRight = null;
        curBottom = null;
        curCenterY = null;
      }

      for (int i = s; i < e; i++) {
        final r = raw.charRects[i];
        if (r.isEmpty) continue;
        final double cy = (r.top + r.bottom) / 2.0;
        final double h = (r.top - r.bottom).abs().clamp(4.0, 48.0);
        if (curCenterY == null) {
          curLeft = r.left;
          curTop = r.top;
          curRight = r.right;
          curBottom = r.bottom;
          curCenterY = cy;
          curLineHeight = h;
        } else if ((cy - curCenterY!).abs() <= (curLineHeight > h ? curLineHeight : h) * 0.65 &&
            r.left >= (curLeft! - 8.0)) {
          if (r.left < curLeft!) curLeft = r.left;
          if (r.top > curTop!) curTop = r.top;
          if (r.right > curRight!) curRight = r.right;
          if (r.bottom < curBottom!) curBottom = r.bottom;
        } else {
          flushLine();
          curLeft = r.left;
          curTop = r.top;
          curRight = r.right;
          curBottom = r.bottom;
          curCenterY = cy;
          curLineHeight = h;
        }
      }
      flushLine();

      final paint = Paint()..color = Colors.blueAccent.withValues(alpha: 0.28);
      for (final lr in lineRects) {
        final rect = lr.toRectInDocument(page: page, pageRect: pageRect);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(1.2), const Radius.circular(2.5)),
          paint,
        );
      }
    };
  }

  /// Hakee PDF-sivun tekstisisällön sekä merkkien koordinaatit suoraan dokumentista
  Future<String> _haePdfSivunTeksti(int sivuNumero, {int viewIndex = 1}) async {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    // Jos 2. näkymän ohjain ei ole vielä ehtinyt valmiiksi, luetaan sama PDF-dokumentti 1. ohjaimen kautta
    final activeCtrl = ctrl.isReady ? ctrl : (_pdfController1.isReady ? _pdfController1 : ctrl);
    final searcher = viewIndex == 1 ? _textSearcher1 : _textSearcher2;
    try {
      if (activeCtrl.isReady) {
        final raw = await activeCtrl.useDocument<PdfPageRawText?>((document) async {
          if (sivuNumero < 1 || sivuNumero > document.pages.length) return null;
          final page = document.pages[sivuNumero - 1];
          final loaded = page.isLoaded ? page : await page.waitForLoaded();
          if (loaded == null) return null;
          return await loaded.loadText();
        });
        if (raw != null && raw.fullText.trim().isNotEmpty) {
          if (viewIndex == 1) {
            _nykyinenPdfRawText = raw;
          } else {
            _nykyinenPdfRawText2 = raw;
          }
          return raw.fullText;
        }
      }
      final pageText = await searcher.loadText(pageNumber: sivuNumero);
      if (pageText != null && pageText.fullText.isNotEmpty) {
        final raw = PdfPageRawText(pageText.fullText, pageText.charRects);
        if (viewIndex == 1) {
          _nykyinenPdfRawText = raw;
        } else {
          _nykyinenPdfRawText2 = raw;
        }
        return pageText.fullText;
      }
      return '';
    } catch (e) {
      debugPrint('PDF-sivun tekstin luku epäonnistui: $e');
      return '';
    }
  }

  Future<void> _palautaPuhetilaJosOlemassa({int viewIndex = 1}) async {
    if (viewIndex == 1) {
      if (_ttsTilaPalautettu) return;
      _ttsTilaPalautettu = true;
    } else {
      if (_ttsTilaPalautettu2) return;
      _ttsTilaPalautettu2 = true;
    }

    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final suffix = viewIndex == 1 ? '' : 'view2';

    final ttsState = await BookTtsService.haeTallennettuTila(widget.tiedostoPolku, suffix: suffix);
    if (ttsState == null || !mounted) return;

    int savedPage = ttsState['page'] as int? ?? (viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2);
    if (_yhteensaSivuja > 0) {
      savedPage = savedPage.clamp(1, _yhteensaSivuja);
    } else if (savedPage < 1) {
      savedPage = 1;
    }
    final int savedOffset = ttsState['offset'] as int? ?? 0;
    final String savedWord = ttsState['word'] as String? ?? '';
    final String savedLang = ttsState['lang'] as String? ?? 'auto';

    // Siirrytään tallennetulle TTS-sivulle ennen tekstin hakua ja sanan korostusta
    final curPage = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    if (savedPage != curPage && ctrl.isReady) {
      await ctrl.goToPage(pageNumber: savedPage, duration: Duration.zero);
      if (!mounted) return;
      setState(() {
        if (viewIndex == 1) {
          _nykyinenSivu = savedPage;
        } else {
          _nykyinenSivu2 = savedPage;
        }
      });
      if (viewIndex == 1) {
        ReadingPositionService.paivitaLukukohtaMuistissa(
          bookPath: widget.tiedostoPolku,
          pageNumber: savedPage,
          isPdf: true,
        );
      }
    }

    final rawText = await _haePdfSivunTeksti(savedPage, viewIndex: viewIndex);
    final text = BookTtsService.valmistelePdfTekstiPuheeksi(rawText);
    if (!mounted || text.isEmpty) return;

    // Näkymä 1 alkaa puhua automaattisesti; näkymä 2 palautetaan taukotilaan jos näkymä 1 jo puhuu
    final bool aloitaHeti = viewIndex == 1 || !_ttsService.isPlaying;
    final restored = tts.asetaPalautettuTila(
      bookPath: widget.tiedostoPolku,
      pageNumber: savedPage,
      teksti: text,
      offset: savedOffset,
      word: savedWord,
      wasPaused: !aloitaHeti,
      lang: savedLang,
    );
    if (restored == null) return;

    if (restored.word.isNotEmpty) {
      _paivitaPdfTtsKorostusJaKeskitus(
        restored.word,
        restored.start,
        restored.end,
        viewIndex: viewIndex,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && tts.isSpeechActive) {
          _paivitaPdfTtsKorostusJaKeskitus(
            restored.word,
            restored.start,
            restored.end,
            viewIndex: viewIndex,
          );
        }
      });
    }

    if (aloitaHeti && mounted && tts.isPlaying) {
      final int jatkoOffset = BookTtsService.etsiPysaytyssananAlku(text, restored.start);
      await tts.aloitaTaiJatkaPuhetta(
        teksti: text,
        bookPath: widget.tiedostoPolku,
        pageNumber: savedPage,
        aloitusOffset: jatkoOffset,
      );
    }
  }

  /// Listaa kaikki PDF-sivunumerot (1-pohjaiset), jotka leikkaavat parhaillaan näkyvää aluetta.
  List<int> _haeNakyvatPdfSivut(int viewIndex) {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!ctrl.isReady) return const [];
    try {
      final Rect visible = ctrl.visibleRect;
      final List<Rect> layouts = ctrl.layout.pageLayouts;
      final List<int> sivut = [];
      for (int i = 0; i < layouts.length; i++) {
        final r = layouts[i];
        if (r.bottom > visible.top + 0.5 && r.top < visible.bottom - 0.5) {
          sivut.add(i + 1);
        }
      }
      return sivut;
    } catch (_) {
      return const [];
    }
  }

  /// Ratkaisee TTS:lle oikean näkyvän PDF-sivun viewportin ja sivulayoutien perusteella
  /// (korjaa pdfrx:n sticky-sivulogiikan, kun käyttäjä on vierittänyt seuraavan sivun
  /// yläosan näkyviin ja painaa Start/Play).
  int _ratkaiseTtsSivuPdf(int viewIndex) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final int fallback = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    if (!ctrl.isReady) return fallback;
    try {
      final Rect visible = ctrl.visibleRect;
      final List<Rect> layouts = ctrl.layout.pageLayouts;
      if (layouts.isEmpty) return ctrl.pageNumber ?? fallback;
      final int? edellinenTtsSivu = tts.currentPageNumber > 0
          ? tts.currentPageNumber
          : (tts.lastStoppedPageNumber > 0 ? tts.lastStoppedPageNumber : null);
      final bounds = layouts
          .map((r) => (top: r.top, bottom: r.bottom))
          .toList(growable: false);
      return BookNavigationHelper.ratkaiseNakyvaPdfSivu(
        viewportTop: visible.top,
        viewportBottom: visible.bottom,
        pageBounds: bounds,
        fallbackSivu: ctrl.pageNumber ?? fallback,
        edellinenTtsSivu: edellinenTtsSivu,
      );
    } catch (_) {
      return ctrl.pageNumber ?? fallback;
    }
  }

  void _paivitaNykyinenPdfSivuJosMuuttui(int viewIndex, int uusiSivu) {
    if (uusiSivu < 1) return;
    final int vanha = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    if (vanha == uusiSivu) return;
    if (mounted) {
      setState(() {
        if (viewIndex == 1) {
          _nykyinenSivu = uusiSivu;
        } else {
          _nykyinenSivu2 = uusiSivu;
        }
      });
    } else {
      if (viewIndex == 1) {
        _nykyinenSivu = uusiSivu;
      } else {
        _nykyinenSivu2 = uusiSivu;
      }
    }
    if (viewIndex == 1) {
      ReadingPositionService.paivitaLukukohtaMuistissa(
        bookPath: widget.tiedostoPolku,
        pageNumber: uusiSivu,
        isPdf: true,
      );
    }
  }

  Future<void> _aloitaPuheNykyiseltaSivulta({int startOffset = 0, int viewIndex = 1, int? pakotaSivu}) async {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int sivu = pakotaSivu ?? _ratkaiseTtsSivuPdf(viewIndex);
    _paivitaNykyinenPdfSivuJosMuuttui(viewIndex, sivu);
    if (viewIndex == 1) {
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = sivu;
    } else {
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = sivu;
    }
    final rawText = await _haePdfSivunTeksti(sivu, viewIndex: viewIndex);
    final text = BookTtsService.valmistelePdfTekstiPuheeksi(rawText);
    if (text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sivulta ei löytynyt luettavaa tekstiä.')),
        );
      }
      return;
    }

    tts.aloitaTaiJatkaPuhetta(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: startOffset,
    );
  }

  Future<void> _jatkaPuhetta([int viewIndex = 1]) async {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (tts.currentFullText.trim().isEmpty || tts.currentPageNumber < 1) {
      final int sivu = _ratkaiseTtsSivuPdf(viewIndex);
      _aloitaPuheNykyiseltaSivulta(viewIndex: viewIndex, pakotaSivu: sivu);
      return;
    }

    final int ttsSivu = tts.currentPageNumber;
    final int visSivu = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (ttsSivu != visSivu && ctrl.isReady) {
      if (mounted) {
        setState(() {
          if (viewIndex == 1) {
            _nykyinenSivu = ttsSivu;
          } else {
            _nykyinenSivu2 = ttsSivu;
          }
        });
      }
      await ctrl.goToPage(pageNumber: ttsSivu);
    }
    if (!mounted) return;
    _keskitaPdfTtsSanaan(viewIndex, pakota: true);
    await tts.resume();
  }

  /// Tallentaa PDF-kirjan lukupaikan ja molempien näkymien TTS-puhetilat levylle.
  void _tallennaLukupaikkaJaPuhetila() {
    final bool ttsAktiivinen = _ttsService.isSpeechActive;
    final int tallennettavaSivu =
        (ttsAktiivinen && _ttsService.currentPageNumber > 0)
            ? _ttsService.currentPageNumber
            : _nykyinenSivu;
    final double tallennettavaRatio =
        ttsAktiivinen ? _ttsService.currentProgressRatio : 0.0;

    _ttsService.tallennaTila();
    if (_ttsService2.isSpeechActive) {
      _ttsService2.tallennaTila();
    }
    ReadingPositionService.tallennaLevylle(
      bookPath: widget.tiedostoPolku,
      pageNumber: tallennettavaSivu,
      scrollOffsetRatio: tallennettavaRatio,
      isPdf: true,
    );
    if (_yhteensaSivuja > 0) {
      final double kumulatiivinen =
          (((tallennettavaSivu - 1).clamp(0, _yhteensaSivuja)) +
                  tallennettavaRatio.clamp(0.0, 1.0)) /
              _yhteensaSivuja;
      IndexedBookScanner.paivitaLukuedistyminen(
        widget.tiedostoPolku,
        yhteensaSivuja: _yhteensaSivuja,
        edistymisSuhde: kumulatiivinen,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _tallennaLukupaikkaJaPuhetila();
    } else if (state == AppLifecycleState.resumed) {
      BookTtsService.nollaaAaniValimuisti();
      _ttsService.nollaaPuuttuvatKieliIlmoitukset();
      _ttsService2.nollaaPuuttuvatKieliIlmoitukset();
      for (final viewIdx in [1, if (_kaksiNayttoa) 2]) {
        final tts = viewIdx == 1 ? _ttsService : _ttsService2;
        final ctrl = viewIdx == 1 ? _pdfController1 : _pdfController2;
        if (tts.isSpeechActive && tts.currentPageNumber >= 1 && ctrl.isReady) {
          final visPage = viewIdx == 1 ? _nykyinenSivu : _nykyinenSivu2;
          if (visPage != tts.currentPageNumber) {
            ctrl.goToPage(pageNumber: tts.currentPageNumber, duration: Duration.zero);
          }
          _keskitaPdfTtsSanaan(viewIdx, pakota: true);
        }
      }
    }
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ttsService.stateNotifier.removeListener(_onTtsStateChanged1);
    _ttsService2.stateNotifier.removeListener(_onTtsStateChanged2);
    // Tallennetaan puhetilat ja lukukohta levylle ennen TTS:ien vapauttamista
    _tallennaLukupaikkaJaPuhetila();
    _ttsService.dispose();
    _ttsService2.dispose();
    _ilmoitusAjastin?.cancel();
    _textSearcher1.removeListener(_onSearchChanged);
    _textSearcher2.removeListener(_onSearchChanged);
    _textSearcher1.dispose();
    _textSearcher2.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _kaynnistaValintaAjastin() {
    // Valintapaneeli pysyy näkyvissä kunnes käyttäjä valitsee toiminnon tai sulkee valinnan.
    _ilmoitusAjastin?.cancel();
  }

  void _nollaaValinta() {
    _ilmoitusAjastin?.cancel();
    _progressiveSelector.reset();
    _tyhjennaNatiiviPdfValintaJaYlavalikko();
    setState(() {
      _valintaIlmoitus = null;
      _progressiveResult = null;
      _viimeisinValittuTeksti = '';
      _viimeisinValittuPdfSivu = null;
      _viimeisinValittuPdfCharStart = null;
      _viimeisinValittuPdfRawLen = null;
      _pdfValintaKorostusSivu = 0;
      _pdfValintaKorostusAlku = 0;
      _pdfValintaKorostusLoppu = 0;
    });
    if (_pdfController1.isReady) _pdfController1.invalidate();
    if (_kaksiNayttoa && _pdfController2.isReady) _pdfController2.invalidate();
  }

  Future<void> _alustaPdfValintaAlue({
    required String selectedText,
    required int pageNumber,
    required int viewIndex,
    int? hintOffset,
  }) async {
    final rawText = await _haePdfSivunTeksti(pageNumber, viewIndex: viewIndex);
    if (!mounted || rawText.isEmpty || _viimeisinValittuTeksti != selectedText.trim()) return;
    final rangeRes = _progressiveSelector.initFromSelection(
      fullText: rawText,
      selectedText: selectedText,
      hintOffset: hintOffset,
    );
    if (rangeRes == null || !mounted) return;
    setState(() {
      _progressiveResult = rangeRes;
      _valintaIlmoitus = rangeRes.noticeText;
      _pdfValintaKorostusSivu = pageNumber;
      _pdfValintaKorostusAlku = rangeRes.startOffset;
      _pdfValintaKorostusLoppu = rangeRes.endOffset;
    });
  }

  void _tyhjennaNatiiviPdfValintaJaYlavalikko() {
    for (final ctrl in [_pdfController1, if (_kaksiNayttoa) _pdfController2]) {
      if (!ctrl.isReady) continue;
      try {
        if (ctrl.textSelectionDelegate.hasSelectedText) {
          ctrl.textSelectionDelegate.clearTextSelection();
        }
      } catch (_) {}
    }
  }

  void _paivitaPdfProgressiveTulos(ProgressiveSelectionResult? result) {
    if (result == null) return;
    final int sivu = _viimeisinValittuPdfSivu ??
        (_valinnanNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2);
    setState(() {
      _progressiveResult = result;
      _viimeisinValittuTeksti = result.selectedText;
      _valintaIlmoitus = result.noticeText;
      _pdfValintaKorostusSivu = sivu;
      _pdfValintaKorostusAlku = result.startOffset;
      _pdfValintaKorostusLoppu = result.endOffset;
      _viimeisinValittuPdfCharStart = result.startOffset;
    });
    final ctrl = _valinnanNakyma == 1 ? _pdfController1 : _pdfController2;
    if (ctrl.isReady) ctrl.invalidate();
  }

  Future<void> _laajennaPdfValintaa() async {
    if (!_progressiveSelector.hasRangeSelection && _viimeisinValittuTeksti.isNotEmpty) {
      final int sivu = _viimeisinValittuPdfSivu ??
          (_valinnanNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2);
      await _alustaPdfValintaAlue(
        selectedText: _viimeisinValittuTeksti,
        pageNumber: sivu,
        viewIndex: _valinnanNakyma,
        hintOffset: _viimeisinValittuPdfCharStart,
      );
    }
    _paivitaPdfProgressiveTulos(_progressiveSelector.expandSelection());
  }

  void _vahennaPdfValintaa() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaPdfProgressiveTulos(_progressiveSelector.shrinkSelection());
    }
  }

  void _siirraPdfValintaaVasemmalle() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaPdfProgressiveTulos(_progressiveSelector.shiftSelectionLeft());
    }
  }

  void _siirraPdfValintaaOikealle() {
    if (_progressiveSelector.hasRangeSelection) {
      _paivitaPdfProgressiveTulos(_progressiveSelector.shiftSelectionRight());
    }
  }

  Future<void> _vaihdaPdfValintaYksikko(SelectionUnit unit) async {
    if (!_progressiveSelector.hasRangeSelection && _viimeisinValittuTeksti.isNotEmpty) {
      final int sivu = _viimeisinValittuPdfSivu ??
          (_valinnanNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2);
      await _alustaPdfValintaAlue(
        selectedText: _viimeisinValittuTeksti,
        pageNumber: sivu,
        viewIndex: _valinnanNakyma,
        hintOffset: _viimeisinValittuPdfCharStart,
      );
    }
    _paivitaPdfProgressiveTulos(_progressiveSelector.setSelectionUnit(unit));
  }

  void _naytaValintaIlmoitus(String teksti, {int? viewIndex, int? pageNumber, int? hintOffset}) {
    final clean = teksti.trim();
    if (clean.isEmpty) return;
    final int kohde = viewIndex ?? _kohdeNakyma;
    final int sivu = pageNumber ?? _viimeisinValittuPdfSivu ?? (kohde == 1 ? _nykyinenSivu : _nykyinenSivu2);
    _viimeisinValittuTeksti = clean;

    ProgressiveSelectionResult? rangeRes;
    final cachedRaw = _pdfRawTextCache[sivu];
    if (cachedRaw != null && cachedRaw.fullText.isNotEmpty) {
      rangeRes = _progressiveSelector.initFromSelection(
        fullText: cachedRaw.fullText,
        selectedText: clean,
        hintOffset: hintOffset ?? _viimeisinValittuPdfCharStart,
      );
    }

    final ilmoitus = rangeRes?.noticeText ?? ProgressiveTextSelector.muodostaIlmoitusteksti(clean);
    final sanat = clean.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).length;
    final lauseet = clean.split(RegExp(r'[.!?]+(?:\s+|\n+|$)')).where((l) => l.trim().isNotEmpty).length;
    final level = sanat <= 1 ? '1 sana' : (lauseet <= 1 ? '$sanat sanaa' : '$lauseet lausetta');

    setState(() {
      _valinnanNakyma = kohde;
      if (_kaksiNayttoa) _aktiivinenNakyma = kohde;
      _valintaIlmoitus = ilmoitus;
      _progressiveResult = rangeRes ??
          ProgressiveSelectionResult(
            selectedText: clean,
            noticeText: ilmoitus,
            levelText: level,
            sentenceCount: lauseet,
            paragraphCount: 1,
            wordCount: sanat,
            canShrink: sanat > 1,
            canExpand: true,
          );
      if (rangeRes != null) {
        _pdfValintaKorostusSivu = sivu;
        _pdfValintaKorostusAlku = rangeRes.startOffset;
        _pdfValintaKorostusLoppu = rangeRes.endOffset;
      }
    });
    _kaynnistaValintaAjastin();
    if (rangeRes == null) {
      _alustaPdfValintaAlue(
        selectedText: clean,
        pageNumber: sivu,
        viewIndex: kohde,
        hintOffset: hintOffset ?? _viimeisinValittuPdfCharStart,
      );
    }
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

  Future<void> _lataaTallennetutMerkit() async {
    final merkit = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
    if (mounted) {
      setState(() {
        _tallennetutMerkit = merkit;
      });
      if (_pdfController1.isReady) _pdfController1.invalidate();
      if (_kaksiNayttoa && _pdfController2.isReady) _pdfController2.invalidate();
    }
  }

  /// Piirtää käyttäjän tallentamat pysyvät yliviivaukset (Highlights) PDF-sivun kankaalle.
  void _pdfHighlightsPaintCallback(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final sivunKorostukset = _tallennetutMerkit
        .where((m) => m.pageNumber == page.pageNumber && m.isHighlight)
        .toList();
    if (sivunKorostukset.isEmpty) return;

    final raw = _pdfRawTextCache[page.pageNumber];
    if (raw == null || raw.fullText.isEmpty || raw.charRects.isEmpty) {
      // Ladataan sivun teksti taustalla ja piirretään uudelleen kun valmis
      _lataaPdfSivunRaakaTeksti(page).then((loaded) {
        if (loaded != null && mounted) {
          if (_pdfController1.isReady) _pdfController1.invalidate();
          if (_kaksiNayttoa && _pdfController2.isReady) _pdfController2.invalidate();
        }
      });
      return;
    }

    final lowerFull = raw.fullText.toLowerCase();
    for (final m in sivunKorostukset) {
      final needle = m.selectedText.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
      if (needle.length < 2) continue;
      final shortNeedle = needle.length > 60 ? needle.substring(0, 60) : needle;
      int idx = lowerFull.indexOf(shortNeedle);
      if (idx == -1) {
        final firstWords = shortNeedle.split(' ').take(3).join(' ');
        if (firstWords.length >= 3) {
          idx = lowerFull.indexOf(firstWords);
        }
      }
      if (idx == -1) continue;

      final int cStart = idx.clamp(0, raw.charRects.length - 1);
      final int cEnd = (idx + shortNeedle.length).clamp(cStart + 1, raw.charRects.length);
      final PdfRect pdfRect = raw.charRects.boundingRect(start: cStart, end: cEnd);
      if (pdfRect.isEmpty) continue;

      final rect = pdfRect
          .toRect(page: page, scaledPageSize: pageRect.size)
          .translate(pageRect.left, pageRect.top);
      final color = (m.highlightColor ?? const Color(0xFFFDE047)).withValues(alpha: 0.38);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(1.5), const Radius.circular(2.5)),
        Paint()..color = color,
      );
    }
  }

  /// Aloittaa PDF:ssä TTS-luvun suoraan valitusta tekstikohdasta ("Lue tästä") valitussa näkymässä.
  /// Käyttää ensisijaisesti valinnan tarkkaa PDF-sivunumeroa ([pakotaSivu]) ja merkkioffsetia
  /// `getSelectedTextRanges()`-tuloksesta, jotta lukeminen alkaa täsmälleen maalatulta sivulta
  /// ja sanasta vaikka yläpuolinen sivu näkyisi yhä osittain ruudulla.
  Future<void> _aloitaPuheValitustaTekstista(
    String valittuTeksti, {
    int viewIndex = 1,
    int? pakotaSivu,
    int? rawCharStart,
    int? rawFullTextLength,
  }) async {
    _asetaAktiivinenNakyma(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    int sivu = pakotaSivu ?? _ratkaiseTtsSivuPdf(viewIndex);
    String rawText = await _haePdfSivunTeksti(sivu, viewIndex: viewIndex);
    String text = BookTtsService.valmistelePdfTekstiPuheeksi(rawText);

    final double vihje = (rawCharStart != null &&
            rawFullTextLength != null &&
            rawFullTextLength > 0)
        ? (rawCharStart / rawFullTextLength).clamp(0.0, 1.0)
        : 0.0;

    int offset = BookTtsService.etsiValitunTekstinOffset(
      text,
      valittuTeksti,
      vihjeRatio: vihje,
    );

    // Varaverkko: jos valinnan sivunumeroa ei saatu delegaatilta eikä valittu teksti
    // löytynyt oletussivulta, etsitään se muilta parhaillaan ruudulla näkyviltä sivuilta.
    final cleanValinta = valittuTeksti.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final bool loytyiOletussivulta = cleanValinta.isEmpty ||
        text.toLowerCase().contains(
            cleanValinta.length > 30 ? cleanValinta.substring(0, 30) : cleanValinta) ||
        offset > 0;
    if (pakotaSivu == null && !loytyiOletussivulta && cleanValinta.isNotEmpty) {
      final nakyvatSivut = _haeNakyvatPdfSivut(viewIndex);
      for (final ehdokasSivu in nakyvatSivut) {
        if (ehdokasSivu == sivu) continue;
        final candRaw = await _haePdfSivunTeksti(ehdokasSivu, viewIndex: viewIndex);
        final candText = BookTtsService.valmistelePdfTekstiPuheeksi(candRaw);
        if (candText.isEmpty) continue;
        final probe = cleanValinta.length > 30 ? cleanValinta.substring(0, 30) : cleanValinta;
        final firstWord = cleanValinta.split(' ').first;
        if (candText.toLowerCase().contains(probe) ||
            (firstWord.length >= 3 && candText.toLowerCase().contains(firstWord))) {
          sivu = ehdokasSivu;
          rawText = candRaw;
          text = candText;
          offset = BookTtsService.etsiValitunTekstinOffset(text, valittuTeksti);
          break;
        }
      }
      // Jos mikään muu näkyvä sivu ei täsmännyt, palautetaan alkuperäisen sivun rawText
      if (sivu == (viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2)) {
        await _haePdfSivunTeksti(sivu, viewIndex: viewIndex);
      }
    }

    if (text.isEmpty || !mounted) return;

    _paivitaNykyinenPdfSivuJosMuuttui(viewIndex, sivu);
    if (viewIndex == 1) {
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = sivu;
    } else {
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = sivu;
    }

    await tts.aloitaTaiJatkaPuhetta(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: offset,
    );
  }

  /// Tallentaa annetun PDF-näkymän (1 tai 2) nykyisen sivun lähtökohdaksi kyseisen
  /// näkymän 10 viimeisen lähtökohdan historiaan ennen sivuhyppyä.
  void _tallennaLahtokohtaHistoriaan(int viewIndex, {String syy = ''}) {
    final int sivu = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    final manager = viewIndex == 1 ? _jumpHistory1 : _jumpHistory2;
    manager.lisaaLahtokohta(pageNumber: sivu, reason: syy);
  }

  Future<void> _lisaaKirjanmerkki({String? valittuTeksti, int? viewIndex, int? pakotaSivu}) async {
    final int kohde = viewIndex ?? _kohdeNakyma;
    final sivu = pakotaSivu ?? (kohde == 1 ? _nykyinenSivu : _nykyinenSivu2);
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
    await BookmarkService.avaaKirjanmerkitSheet(
      context,
      bookPath: widget.tiedostoPolku,
      bookTitle: _paivitettyOtsikko ?? '',
      nykyinenSivu: _nykyinenSivu,
      onMuuttunut: _lataaTallennetutMerkit,
      onSiirryKohtaan: (BookBookmark bookmark) {
        _tallennaLahtokohtaHistoriaan(1, syy: 'Kirjanmerkki');
        _pdfController1.goToPage(pageNumber: bookmark.pageNumber, duration: Duration.zero);
        if (_kaksiNayttoa) {
          _tallennaLahtokohtaHistoriaan(2, syy: 'Kirjanmerkki');
          _pdfController2.goToPage(pageNumber: bookmark.pageNumber, duration: Duration.zero);
        }
        if (bookmark.selectedText.isNotEmpty) {
          _naytaValintaIlmoitus(bookmark.selectedText);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Siirrytty kirjanmerkkiin: ${bookmark.title} (Sivu ${bookmark.pageNumber})'),
            duration: const Duration(seconds: 2),
          ),
        );
      },
      onLisaaUusi: () async {
        await _lisaaKirjanmerkki();
      },
    );
  }

  void _vaihdaKaksiNayttoa(bool? arvo) {
    final uusi = arvo ?? false;
    if (!uusi && _ttsService2.isPlaying) {
      _ttsService2.pause();
    }
    setState(() {
      _kaksiNayttoa = uusi;
      if (_kaksiNayttoa) {
        if (!_nakyma2Kaytetty) {
          _nykyinenSivu2 = _nykyinenSivu;
          _nakyma2Kaytetty = true;
        }
        _ttsTilaPalautettu2 = false;
      } else {
        _aktiivinenNakyma = 1;
        _valinnanNakyma = 1;
      }
    });
  }

  /// Rakentaa näkymäkohtaisen (1 tai 2) oman TTS Play/Pause- ja Stop-painikeparin 2-näkymän tilaan.
  Widget _rakennaNakymaTtsPainikkeet(int viewIndex) {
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
                    ? Colors.amber.shade900
                    : (isPaused ? Colors.blue.shade800 : Colors.black87),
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

  /// Käsittelee PDF-dokumentin upotetun linkin (esim. sisällysluettelo- tai indeksilinkki).
  /// 2-näkymän tilassa linkki siirtää TOISEN näkymän kohdesivulle.
  Future<void> _kasittelePdfLinkki(PdfLink link, int sourceViewIndex) async {
    final dest = link.dest;
    if (dest == null) return;

    final int targetViewIndex = BookNavigationHelper.laskeKohdeNakyma(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _kaksiNayttoa,
    );
    await _siirryPdfKohteeseen(
      targetViewIndex: targetViewIndex,
      dest: dest,
      pageNumber: dest.pageNumber,
    );
  }

  /// Siirtää valitun PDF-näkymän (1 tai 2) annetulle sivulle tai PdfDest-kohteeseen.
  Future<void> _siirryPdfKohteeseen({
    required int targetViewIndex,
    PdfDest? dest,
    required int pageNumber,
    int? painettuSivuNumero,
    bool tallennaLahtokohta = true,
    String syy = 'Linkki',
  }) async {
    final targetController = targetViewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!targetController.isReady) return;

    final int clampedPage = _yhteensaSivuja > 0
        ? pageNumber.clamp(1, _yhteensaSivuja)
        : (pageNumber < 1 ? 1 : pageNumber);

    final int nykyinenTargetSivu = targetViewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
    if (tallennaLahtokohta && nykyinenTargetSivu != clampedPage) {
      _tallennaLahtokohtaHistoriaan(targetViewIndex, syy: syy);
    }

    bool moved = false;
    if (dest != null) {
      try {
        moved = await targetController.goToDest(dest);
      } catch (_) {}
    }
    if (!moved) {
      await targetController.goToPage(pageNumber: clampedPage);
    }

    if (!mounted) return;
    setState(() {
      if (targetViewIndex == 1) {
        _nykyinenSivu = clampedPage;
      } else {
        _nykyinenSivu2 = clampedPage;
      }
    });

    if (targetViewIndex == 1) {
      ReadingPositionService.paivitaLukukohtaMuistissa(
        bookPath: widget.tiedostoPolku,
        pageNumber: clampedPage,
        isPdf: true,
      );
    }

    if (_kaksiNayttoa && mounted) {
      final sivuInfo = (painettuSivuNumero != null && painettuSivuNumero != clampedPage)
          ? 'sivu $clampedPage (painettu s. $painettuSivuNumero)'
          : 'sivu $clampedPage';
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

  Future<PdfPageRawText?> _lataaPdfSivunRaakaTeksti(PdfPage page) async {
    final cached = _pdfRawTextCache[page.pageNumber];
    if (cached != null) return cached;
    try {
      final loaded = page.isLoaded ? page : await page.waitForLoaded();
      if (loaded == null) return null;
      final raw = await loaded.loadText();
      if (raw != null) {
        _pdfRawTextCache[page.pageNumber] = raw;
      }
      return raw;
    } catch (_) {
      return null;
    }
  }

  /// Arvioi kerran per PDF-tiedosto painetun sivunumeron ja fyysisen PDF-sivun välisen offsetin.
  Future<int> _haeTaiLaskePdfSivuOffset(PdfViewerController controller) async {
    if (_pdfPainettuSivuOffset != null) return _pdfPainettuSivuOffset!;
    try {
      final samples = await controller.useDocument<List<({int fyysinenSivu, String teksti})>>(
        (document) async {
          final List<({int fyysinenSivu, String teksti})> list = [];
          final int maxCheck = document.pages.length < 25 ? document.pages.length : 25;
          for (int pNum = 2; pNum <= maxCheck; pNum++) {
            final page = document.pages[pNum - 1];
            final raw = await _lataaPdfSivunRaakaTeksti(page);
            if (raw != null && raw.fullText.trim().isNotEmpty) {
              list.add((fyysinenSivu: pNum, teksti: raw.fullText));
            }
          }
          return list;
        },
      );
      _pdfPainettuSivuOffset =
          samples != null ? BookNavigationHelper.arvioiPainettuSivuOffset(samples) : 0;
    } catch (_) {
      _pdfPainettuSivuOffset = 0;
    }
    return _pdfPainettuSivuOffset ?? 0;
  }

  /// Poimii PDF-sivun charRects-koordinaateista napautetun visuaalisen rivin
  /// (huomioiden myös 2-palstaiset indeksit ja oikealle tasatut TOC-sivunumerot)
  /// sekä tarkasti napautetun sanan/numeron.
  ({String rivi, String napautettuSana})? _poimiPdfNapautettuRiviJaSana(
    PdfPageRawText raw,
    PdfPoint point,
    double pageWidth,
  ) {
    final text = raw.fullText;
    final rects = raw.charRects;
    final int len = text.length < rects.length ? text.length : rects.length;
    if (len == 0) return null;

    // 1. Etsitään lähin merkki napautuspisteestä
    int bestIdx = -1;
    double bestScore = double.infinity;
    for (int i = 0; i < len; i++) {
      final ch = text[i];
      if (ch == '\r' || ch == '\n') continue;
      final r = rects[i];
      if (r.isEmpty) continue;
      final double dx = point.x < r.left
          ? (r.left - point.x)
          : (point.x > r.right ? (point.x - r.right) : 0.0);
      final double dy = point.y < r.bottom
          ? (r.bottom - point.y)
          : (point.y > r.top ? (point.y - r.top) : 0.0);
      // Sallitaan kohtuullinen kosketustoleranssi (PDF-pisteinä)
      if (dy > 14.0 || dx > 28.0) continue;
      final double score = dy * 3.0 + dx;
      if (score < bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }
    if (bestIdx == -1) return null;

    final tappedRect = rects[bestIdx];
    final double tappedCenterY = (tappedRect.top + tappedRect.bottom) / 2.0;
    final double lineHeight = (tappedRect.top - tappedRect.bottom).abs().clamp(6.0, 24.0);
    final double yTol = (lineHeight * 0.65).clamp(5.0, 14.0);

    // 2. Kerätään samalla visuaalisella rivillä olevat merkit vasemmalta oikealle
    final List<int> rowIndices = [];
    for (int i = 0; i < len; i++) {
      final ch = text[i];
      if (ch == '\r' || ch == '\n') continue;
      final r = rects[i];
      if (r.isEmpty) continue;
      final double cy = (r.top + r.bottom) / 2.0;
      if ((cy - tappedCenterY).abs() <= yTol) {
        rowIndices.add(i);
      }
    }
    if (rowIndices.isEmpty) return null;
    rowIndices.sort((a, b) => rects[a].left.compareTo(rects[b].left));

    final int tappedPos = rowIndices.indexOf(bestIdx);
    if (tappedPos == -1) return null;

    // 3. Rajataan rivi napautettuun palstaan (estää 2-palstaisen indeksin palstojen sekoittumisen),
    // mutta pidetään mukana oikealle tasattu yksittäinen sivunumero (TOC-rivit).
    final double colGapThreshold = (pageWidth * 0.075).clamp(32.0, 60.0);

    int startPos = tappedPos;
    while (startPos > 0) {
      final prevRect = rects[rowIndices[startPos - 1]];
      final curRect = rects[rowIndices[startPos]];
      final gap = curRect.left - prevRect.right;
      if (gap > colGapThreshold) {
        // Jos käyttäjä painoi oikealle tasattua sivunumeroa, otetaan TOC-otsikko mukaan
        final rightStr = rowIndices.sublist(startPos).map((idx) => text[idx]).join().trim();
        if (!RegExp(r'^\d{1,4}$').hasMatch(rightStr)) {
          break;
        }
      }
      startPos--;
    }

    int endPos = tappedPos;
    while (endPos + 1 < rowIndices.length) {
      final curRect = rects[rowIndices[endPos]];
      final nextRect = rects[rowIndices[endPos + 1]];
      final gap = nextRect.left - curRect.right;
      if (gap > colGapThreshold) {
        // Pidetään oikeanpuoleinen osa mukana vain, jos se on pelkkä sivunumero (TOC)
        final tailStr = rowIndices.sublist(endPos + 1).map((idx) => text[idx]).join().trim();
        if (!RegExp(r'^\d{1,4}$').hasMatch(tailStr)) {
          break;
        }
      }
      endPos++;
    }

    // 4. Rakennetaan siisti riviteksti ja poimitaan tarkasti napautettu sana/numero
    final StringBuffer lineBuf = StringBuffer();
    int tappedCharPosInLine = 0;
    for (int k = startPos; k <= endPos; k++) {
      final idx = rowIndices[k];
      if (k > startPos) {
        final prevR = rects[rowIndices[k - 1]];
        final curR = rects[idx];
        final gap = curR.left - prevR.right;
        if (gap > 2.2 && !lineBuf.toString().endsWith(' ')) {
          lineBuf.write(' ');
        }
      }
      if (k == tappedPos) {
        tappedCharPosInLine = lineBuf.length;
      }
      lineBuf.write(text[idx]);
    }

    final lineStr = lineBuf.toString().trim();
    if (lineStr.isEmpty) return null;

    // Etsitään napautettu token (sana tai numero/sivuväli)
    int tStart = tappedCharPosInLine.clamp(0, lineStr.length - 1);
    int tEnd = tStart;
    bool isTokenChar(String c) => !RegExp(r'[\s,;()]').hasMatch(c);
    while (tStart > 0 && isTokenChar(lineStr[tStart - 1])) {
      tStart--;
    }
    while (tEnd < lineStr.length && isTokenChar(lineStr[tEnd])) {
      tEnd++;
    }
    final token = lineStr.substring(tStart, tEnd).trim();
    return (rivi: lineStr, napautettuSana: token);
  }

  /// Käsittelee PDF-sivun tekstipainalluksen linkittämättömillä sisällysluettelo- ja indeksisivuilla.
  Future<void> _kasittelePdfTekstiViittausNapautus(
    PdfViewerController controller,
    int sourceViewIndex,
    Offset docPosition,
  ) async {
    if (!controller.isReady) return;
    final hit = controller.getPdfPageHitTestResult(
      docPosition,
      useDocumentLayoutCoordinates: true,
    );
    if (hit == null) return;

    final raw = await _lataaPdfSivunRaakaTeksti(hit.page);
    if (raw == null || raw.fullText.trim().isEmpty || !mounted) return;

    final bool onSisallysTaiIndeksi = BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
      teksti: raw.fullText,
    );

    final tapped = _poimiPdfNapautettuRiviJaSana(raw, hit.offset, hit.page.width);
    if (tapped == null) return;

    final ref = BookNavigationHelper.puraSivuViittaus(
      rivi: tapped.rivi,
      napautettuSana: tapped.napautettuSana,
      maxSivu: _yhteensaSivuja > 0 ? _yhteensaSivuja : null,
      onSisallysTaiIndeksi: onSisallysTaiIndeksi,
    );
    if (!ref.hasResult || !mounted) return;

    final int offset = await _haeTaiLaskePdfSivuOffset(controller);
    if (!mounted) return;

    final int targetViewIndex = BookNavigationHelper.laskeKohdeNakyma(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _kaksiNayttoa,
    );

    if (ref.directPage != null) {
      final int fyysinenSivu = (ref.directPage! + offset).clamp(
        1,
        _yhteensaSivuja > 0 ? _yhteensaSivuja : ref.directPage! + offset,
      );
      await _siirryPdfKohteeseen(
        targetViewIndex: targetViewIndex,
        pageNumber: fyysinenSivu,
        painettuSivuNumero: ref.directPage,
      );
    } else if (ref.candidatePages.length > 1) {
      _naytaPdfSivuValitsin(
        otsikko: ref.entryLabel,
        painetutSivut: ref.candidatePages,
        offset: offset,
        targetViewIndex: targetViewIndex,
      );
    }
  }

  void _naytaPdfSivuValitsin({
    required String otsikko,
    required List<int> painetutSivut,
    required int offset,
    required int targetViewIndex,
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
                children: painetutSivut
                    .map(
                      (painettu) {
                        final int fyysinen = (painettu + offset).clamp(
                          1,
                          _yhteensaSivuja > 0 ? _yhteensaSivuja : painettu + offset,
                        );
                        return ActionChip(
                          avatar: const Icon(Icons.picture_as_pdf, size: 16),
                          label: Text(
                            'Sivu $painettu',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          backgroundColor: Colors.red.shade50,
                          onPressed: () {
                            Navigator.pop(ctx);
                            _siirryPdfKohteeseen(
                              targetViewIndex: targetViewIndex,
                              pageNumber: fyysinen,
                              painettuSivuNumero: painettu,
                            );
                          },
                        );
                      },
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<({PdfOutlineNode node, int depth})> _litistaOutline(
    List<PdfOutlineNode> nodes, [
    int depth = 0,
  ]) {
    final List<({PdfOutlineNode node, int depth})> out = [];
    for (final n in nodes) {
      out.add((node: n, depth: depth));
      if (n.children.isNotEmpty) {
        out.addAll(_litistaOutline(n.children, depth + 1));
      }
    }
    return out;
  }

  Future<List<PdfOutlineNode>> _lataaPdfOutline({bool pakota = false}) async {
    if (!pakota && _pdfOutline != null && _pdfOutline!.isNotEmpty) {
      return _pdfOutline!;
    }
    final candidates = [
      if (_pdfController1.isReady) _pdfController1,
      if (_kaksiNayttoa && _pdfController2.isReady) _pdfController2,
    ];
    for (final ctrl in candidates) {
      try {
        final loaded = await ctrl.useDocument<List<PdfOutlineNode>>(
          (doc) => doc.loadOutline(),
        );
        if (loaded != null && loaded.isNotEmpty) {
          _pdfOutline = loaded;
          return loaded;
        }
      } catch (_) {}
    }
    return const [];
  }

  /// Avaa PDF-sisällysluettelon (Outline) ja pikahypyn sivunumerolla + arvioidun lukuajan.
  Future<void> _avaaPdfSisallysluettelo(int oletusKohdeNakyma) async {
    int kohdeNakyma = _kaksiNayttoa ? oletusKohdeNakyma : 1;

    final List<PdfOutlineNode> outline = await _lataaPdfOutline();
    if (!mounted) return;

    List<({PdfOutlineNode node, int depth})> flatOutline = _litistaOutline(outline);
    bool lataaOutlineUudelleen = false;
    final pageJumpCtrl = TextEditingController();
    PdfDocument? pdfDoc;
    if (_pdfController1.isReady) {
      try {
        pdfDoc = _pdfController1.document;
      } catch (_) {}
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final int nykyinen = kohdeNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2;
          final viewTts = kohdeNakyma == 1 ? _ttsService : _ttsService2;
          final double sivuSuhde = (viewTts.isSpeechActive && viewTts.currentPageNumber == nykyinen)
              ? viewTts.currentProgressRatio
              : 0.0;
          final int jaljellaSivuja = (_yhteensaSivuja - nykyinen).clamp(0, _yhteensaSivuja);
          final int arvioMin = (jaljellaSivuja * 1.5).ceil();
          final int luettuProsentti = _yhteensaSivuja > 0
              ? ((((nykyinen - 1).clamp(0, _yhteensaSivuja) + sivuSuhde) / _yhteensaSivuja)
                      .clamp(0.0, 1.0) *
                  100)
                  .round()
              : 0;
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
                        const Icon(Icons.toc, color: Colors.redAccent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Sisällysluettelo (PDF)',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                'Luettu $luettuProsentti% • Jäljellä $jaljellaSivuja sivua (~$arvioMin min)',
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
                  // 6 sivun pienennetyt PDF-sivulayoutit (2 riviä × 3 saraketta) + ylälaidan vaakaslider
                  if (_yhteensaSivuja > 0)
                    TocPageThumbnailStrip(
                      totalPages: _yhteensaSivuja,
                      currentPage: nykyinen,
                      accentColor: Colors.red.shade700,
                      onPageSelected: (pageNumber) {
                        Navigator.pop(ctx);
                        _siirryPdfKohteeseen(
                          targetViewIndex: kohdeNakyma,
                          pageNumber: pageNumber,
                          syy: 'Sisällysluettelo',
                        );
                      },
                      pagePreviewBuilder: (context, pageNumber, isCurrent) {
                        if (pdfDoc == null) {
                          return Center(
                            child: Text(
                              'S. $pageNumber',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.blueGrey.shade600,
                              ),
                            ),
                          );
                        }
                        return ReaderSettingsService.sovellaPdfTeema(
                          mode: appearance.themeMode,
                          child: Container(
                            color: Colors.white,
                            padding: const EdgeInsets.only(bottom: 14),
                            child: PdfPageView(
                              document: pdfDoc,
                              pageNumber: pageNumber,
                              maximumDpi: 96,
                              alignment: Alignment.center,
                              decoration: const BoxDecoration(color: Colors.white),
                            ),
                          ),
                        );
                      },
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: pageJumpCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: 'Siirry sivulle (1..$_yhteensaSivuja)...',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            final p = int.tryParse(pageJumpCtrl.text.trim());
                            if (p != null && p >= 1) {
                              Navigator.pop(ctx);
                              _siirryPdfKohteeseen(
                                targetViewIndex: kohdeNakyma,
                                pageNumber: p,
                                syy: 'Sisällysluettelo',
                              );
                            }
                          },
                          child: const Text('Siirry'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  if (flatOutline.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Tässä PDF-tiedostossa ei ole upotettua sisällysluettelopuuta. Voit käyttää yllä olevaa sivuhyppyä tai napauttaa kirjan omaa sisällysluettelo- tai indeksisivua.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: Colors.blueGrey),
                          ),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: lataaOutlineUudelleen
                                ? null
                                : () async {
                                    setSheetState(() => lataaOutlineUudelleen = true);
                                    final reloaded = await _lataaPdfOutline(pakota: true);
                                    if (!ctx.mounted) return;
                                    setSheetState(() {
                                      lataaOutlineUudelleen = false;
                                      flatOutline = _litistaOutline(reloaded);
                                    });
                                  },
                            icon: lataaOutlineUudelleen
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.refresh, size: 18),
                            label: const Text('Yritä ladata sisällysluettelo uudelleen'),
                          ),
                        ],
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: flatOutline.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, idx) {
                          final item = flatOutline[idx];
                          final pageNum = item.node.dest?.pageNumber;
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.only(
                              left: 16.0 + (item.depth.clamp(0, 4) * 14.0),
                              right: 16.0,
                            ),
                            title: Text(
                              item.node.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: item.depth == 0 ? 13.5 : 12.5,
                                fontWeight: item.depth == 0 ? FontWeight.w600 : FontWeight.normal,
                              ),
                            ),
                            trailing: pageNum != null
                                ? Text(
                                    'S. $pageNum',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.red.shade700,
                                    ),
                                  )
                                : null,
                            onTap: pageNum != null
                                ? () {
                                    Navigator.pop(ctx);
                                    _siirryPdfKohteeseen(
                                      targetViewIndex: kohdeNakyma,
                                      dest: item.node.dest,
                                      pageNumber: pageNum,
                                      syy: 'Sisällysluettelo',
                                    );
                                  }
                                : null,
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
    pageJumpCtrl.dispose();
  }

  /// Rakentaa PDF-sivuliukuman oikealle puolelle lähtökohtahistoria-ikonin (10 viimeistä lähtökohtaa),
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
                  color: Colors.red.shade700,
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
        _siirryPdfKohteeseen(
          targetViewIndex: viewIndex,
          pageNumber: entry.pageNumber,
          tallennaLahtokohta: false,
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
                Icon(Icons.undo, size: 16, color: Colors.red.shade700),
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

  void _suoritaHaku(String text) {
    if (text.isEmpty) {
      _textSearcher1.resetTextSearch();
      _textSearcher2.resetTextSearch();
    } else {
      _textSearcher1.startTextSearch(text, searchImmediately: true);
      if (_kaksiNayttoa) {
        _textSearcher2.startTextSearch(text, searchImmediately: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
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
              ? '${_paivitettyOtsikko != null ? "$_paivitettyOtsikko • " : ""}N$_kohdeNakyma: S.${_kohdeNakyma == 1 ? _nykyinenSivu : _nykyinenSivu2}/$_yhteensaSivuja'
              : (_paivitettyOtsikko != null
                  ? '$_paivitettyOtsikko - Sivu $_nykyinenSivu / $_yhteensaSivuja'
                  : 'Sivu $_nykyinenSivu / $_yhteensaSivuja'),
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Colors.black87),
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: Colors.red.shade100,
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
                      color: isActive ? Colors.yellow.shade900 : Colors.black26,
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
                  _textSearcher1.resetTextSearch();
                  _textSearcher2.resetTextSearch();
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
        // 2. rivi: Yötila/Sepia, Kirjanmerkit ja 2 näkymää -valinta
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
                  tooltip: 'Yötila ja Sepia',
                  onPressed: () => ReaderSettingsService.avaaTeemaAsetukset(context, onEpub: false),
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
      body: SafeArea(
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
                            border: const OutlineInputBorder(),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.mic, color: Colors.deepOrange),
                              tooltip: 'Äänihaku',
                              onPressed: _avaaAanihaku,
                            ),
                          ),
                          onSubmitted: (value) => _suoritaHaku(value),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: _textSearcher1.hasMatches
                            ? () => _textSearcher1.goToPrevMatch()
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_downward),
                        onPressed: _textSearcher1.hasMatches
                            ? () => _textSearcher1.goToNextMatch()
                            : null,
                      ),
                      Text(
                        _textSearcher1.hasMatches
                            ? '${(_textSearcher1.currentIndex ?? 0) + 1} / ${_textSearcher1.matches.length}'
                            : (_textSearcher1.isSearching ? 'Haetaan...' : '0/0'),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: Column(
                  children: [
                    Expanded(
                      key: const ValueKey<String>('pdf_pane_1'),
                      child: _buildPdfView(1),
                    ),
                    if (_kaksiNayttoa) ...[
                      const Divider(height: 2, thickness: 2, color: Colors.black26),
                      Expanded(
                        key: const ValueKey<String>('pdf_pane_2'),
                        child: _buildPdfView(2),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (_progressiveResult != null)
            SelectionControlPanel(
              result: _progressiveResult,
              onUnitChanged: _vaihdaPdfValintaYksikko,
              onExpand: _laajennaPdfValintaa,
              onShrink: _vahennaPdfValintaa,
              onShiftLeft: _siirraPdfValintaaVasemmalle,
              onShiftRight: _siirraPdfValintaaOikealle,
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
                if (_viimeisinValittuTeksti.isNotEmpty) {
                  final selText = _viimeisinValittuTeksti;
                  final selView = _valinnanNakyma;
                  final selPage = _viimeisinValittuPdfSivu;
                  final selChar = _viimeisinValittuPdfCharStart;
                  final selLen = _viimeisinValittuPdfRawLen;
                  _nollaaValinta();
                  _aloitaPuheValitustaTekstista(
                    selText,
                    viewIndex: selView,
                    pakotaSivu: selPage,
                    rawCharStart: selChar,
                    rawFullTextLength: selLen,
                  );
                }
              },
              onBookmark: () {
                final sel = _viimeisinValittuTeksti;
                final selView = _valinnanNakyma;
                final selPage = _viimeisinValittuPdfSivu;
                if (sel.isNotEmpty) {
                  _nollaaValinta();
                  _lisaaKirjanmerkki(
                    valittuTeksti: sel,
                    viewIndex: selView,
                    pakotaSivu: selPage,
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
                      pakotaSivu: _viimeisinValittuPdfSivu,
                    ),
                    onAsetaMetaotsikoksi: () => _asetaMetaotsikoksi(_viimeisinValittuTeksti),
                    onLueTasta: () {
                      final selText = _viimeisinValittuTeksti;
                      final selView = _valinnanNakyma;
                      final selPage = _viimeisinValittuPdfSivu;
                      final selChar = _viimeisinValittuPdfCharStart;
                      final selLen = _viimeisinValittuPdfRawLen;
                      _nollaaValinta();
                      _aloitaPuheValitustaTekstista(
                        selText,
                        viewIndex: selView,
                        pakotaSivu: selPage,
                        rawCharStart: selChar,
                        rawFullTextLength: selLen,
                      );
                    },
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
  );
}

  Widget _buildPdfView(int viewIndex) {
    final controller = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final textSearcher = viewIndex == 1 ? _textSearcher1 : _textSearcher2;
    final nykyinen = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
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
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
                  icon: const Icon(Icons.toc, size: 20, color: Colors.black87),
                  tooltip: 'Sisällysluettelo ja lukuaika',
                  onPressed: () {
                    _asetaAktiivinenNakyma(viewIndex);
                    _avaaPdfSisallysluettelo(viewIndex);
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
                  _rakennaNakymaTtsPainikkeet(viewIndex),
                ],
              Expanded(
                child: _yhteensaSivuja > 1
                    ? Slider(
                        value: nykyinen.toDouble().clamp(1.0, _yhteensaSivuja.toDouble()),
                        min: 1,
                        max: _yhteensaSivuja.toDouble(),
                        divisions: _yhteensaSivuja - 1,
                        label: nykyinen.toString(),
                        onChangeStart: (_) {
                          _tallennaLahtokohtaHistoriaan(viewIndex, syy: 'Liukusäädin');
                        },
                        onChanged: (double value) {
                          final int target = value.round().clamp(1, _yhteensaSivuja);
                          setState(() {
                            if (viewIndex == 1) {
                              _nykyinenSivu = target;
                            } else {
                              _nykyinenSivu2 = target;
                            }
                          });
                          if (controller.isReady) {
                            controller.goToPage(pageNumber: target, duration: Duration.zero);
                          }
                        },
                      )
                    : Center(
                        child: Text(
                          'Sivu $nykyinen / $_yhteensaSivuja',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
              ),
              _rakennaLahtokohtaHistoriaNappi(viewIndex),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<ReaderAppearanceSettings>(
            valueListenable: ReaderSettingsService.notifier,
            builder: (_, appearance, _) {
              final viewerWidget = _latausVirhe != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: Text(
                          _latausVirhe!,
                          style: TextStyle(color: Colors.red.shade700),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : _paikallinenPdfPolku == null
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 12),
                              Text('Avataan PDF-kirjaa...'),
                            ],
                          ),
                        )
                      : PdfViewer.file(
                          _paikallinenPdfPolku!,
                          key: ValueKey<String>('pdf_viewer_$viewIndex'),
                          controller: controller,
                          initialPageNumber: viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2,
                          params: PdfViewerParams(
                            onInteractionStart: (_) {
                              if (viewIndex == 1) {
                                _isUserInteracting1 = true;
                              } else {
                                _isUserInteracting2 = true;
                              }
                            },
                            onInteractionEnd: (_) {
                              if (viewIndex == 1) {
                                _isUserInteracting1 = false;
                              } else {
                                _isUserInteracting2 = false;
                              }
                              if (controller.isReady) {
                                controller.invalidate();
                              }
                              // Vain puheen ollessa oikeasti käynnissä (playing) keskitetään eleen jälkeen
                              // takaisin puhuttuun sanaan; Pause- ja Stop-tiloissa vieritys ja zoomaus
                              // ovat täysin vapaat ilman takaisinvetoa.
                              if (viewTts.isPlaying) {
                                final int visPage = viewIndex == 1 ? _nykyinenSivu : _nykyinenSivu2;
                                if (visPage == viewTts.currentPageNumber) {
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    if (mounted && viewTts.isPlaying) {
                                      _keskitaPdfTtsSanaan(viewIndex, pakota: true);
                                    }
                                  });
                                }
                              }
                            },
                            linkHandlerParams: PdfLinkHandlerParams(
                              onLinkTap: (PdfLink link) {
                                _kasittelePdfLinkki(link, viewIndex);
                              },
                            ),
                            onGeneralTap: (context, tapController, details) {
                              if (details.type == PdfViewerGeneralTapType.tap) {
                                if (details.tapOn == PdfViewerPart.selectedText) {
                                  if (_progressiveResult == null && _viimeisinValittuTeksti.isNotEmpty) {
                                    _naytaValintaIlmoitus(_viimeisinValittuTeksti, viewIndex: viewIndex);
                                  }
                                  return true;
                                }
                                _kasittelePdfTekstiViittausNapautus(
                                  tapController,
                                  viewIndex,
                                  details.documentPosition,
                                );
                              }
                              return false;
                            },
                            pagePaintCallbacks: [
                              textSearcher.pageTextMatchPaintCallback,
                              _pdfHighlightsPaintCallback,
                              _rakennaPdfValintaPaintCallback(viewIndex),
                              _rakennaTtsWordPaintCallback(viewIndex),
                            ],
                            textSelectionParams: PdfTextSelectionParams(
                              enabled: true,
                              enableSelectionHandles: true,
                              showContextMenuAutomatically: true,
                              onTextSelectionChange: (PdfTextSelection selection) {
                                final text = selection.selectedTextIfLoaded;
                                if (text != null && text.trim().isNotEmpty) {
                                  _naytaValintaIlmoitus(text, viewIndex: viewIndex);
                                }
                                selection.getSelectedTextRanges().then((ranges) {
                                  if (!mounted) return;
                                  if (ranges.isNotEmpty) {
                                    _viimeisinValittuPdfSivu = ranges.first.pageNumber;
                                    _viimeisinValittuPdfCharStart = ranges.first.start;
                                    _viimeisinValittuPdfRawLen =
                                        ranges.first.pageText.fullText.length;
                                  }
                                }).catchError((_) {});
                              },
                            ),
                            buildContextMenu: (menuCtx, params) {
                              if (!params.isTextSelectionEnabled ||
                                  !params.textSelectionDelegate.hasSelectedText) {
                                return null;
                              }
                              Future<String> haeAjantasainenTeksti() async {
                                if (_progressiveSelector.hasRangeSelection &&
                                    _viimeisinValittuTeksti.trim().isNotEmpty) {
                                  return _viimeisinValittuTeksti;
                                }
                                return await params.textSelectionDelegate.getSelectedText();
                              }

                              final buttonItems = <ContextMenuButtonItem>[
                                if (params.textSelectionDelegate.isCopyAllowed)
                                  ContextMenuButtonItem(
                                    type: ContextMenuButtonType.copy,
                                    label: 'Kopioi',
                                    onPressed: () async {
                                      final text = await haeAjantasainenTeksti();
                                      params.dismissContextMenu();
                                      if (!mounted) return;
                                      _nollaaValinta();
                                      TextActionHelper.kopioiLeikepoydalle(context, text);
                                    },
                                  ),
                                ContextMenuButtonItem(
                                  label: 'Verkkohaku',
                                  onPressed: () async {
                                    final text = await haeAjantasainenTeksti();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    TextActionHelper.avaaVerkkohaku(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Tekoälyhaku',
                                  onPressed: () async {
                                    final text = await haeAjantasainenTeksti();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    TextActionHelper.avaaTekoalyhaku(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Käännä / Sanakirja',
                                  onPressed: () async {
                                    final text = await haeAjantasainenTeksti();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    TextActionHelper.avaaKaannosTaiSanakirja(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Lue tästä (TTS)',
                                  onPressed: () async {
                                    final ranges = await params.textSelectionDelegate.getSelectedTextRanges();
                                    final text = await haeAjantasainenTeksti();
                                    final bool hasRange = _progressiveSelector.hasRangeSelection;
                                    final int? selectedPage = hasRange && _viimeisinValittuPdfSivu != null
                                        ? _viimeisinValittuPdfSivu
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageNumber
                                            : (params.a?.page.pageNumber ??
                                                params.b?.page.pageNumber ??
                                                _viimeisinValittuPdfSivu));
                                    final int? selectedCharStart = hasRange && _viimeisinValittuPdfCharStart != null
                                        ? _viimeisinValittuPdfCharStart
                                        : (ranges.isNotEmpty
                                            ? ranges.first.start
                                            : (params.a?.index ?? _viimeisinValittuPdfCharStart));
                                    final int? selectedRawLen = hasRange && _viimeisinValittuPdfRawLen != null
                                        ? _viimeisinValittuPdfRawLen
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageText.fullText.length
                                            : (params.a?.page.fullText.length ??
                                                _viimeisinValittuPdfRawLen));
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    await _aloitaPuheValitustaTekstista(
                                      text,
                                      viewIndex: viewIndex,
                                      pakotaSivu: selectedPage,
                                      rawCharStart: selectedCharStart,
                                      rawFullTextLength: selectedRawLen,
                                    );
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Kirjanmerkki',
                                  onPressed: () async {
                                    final ranges = await params.textSelectionDelegate.getSelectedTextRanges();
                                    final text = await haeAjantasainenTeksti();
                                    final int? selectedPage = (_progressiveSelector.hasRangeSelection &&
                                            _viimeisinValittuPdfSivu != null)
                                        ? _viimeisinValittuPdfSivu
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageNumber
                                            : (params.a?.page.pageNumber ?? params.b?.page.pageNumber));
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    _lisaaKirjanmerkki(
                                      valittuTeksti: text,
                                      viewIndex: viewIndex,
                                      pakotaSivu: selectedPage,
                                    );
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Metaotsikkoon',
                                  onPressed: () async {
                                    final text = await haeAjantasainenTeksti();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _nollaaValinta();
                                    _asetaMetaotsikoksi(text);
                                  },
                                ),
                              ];

                              // Kun valittua sanaa painetaan uudelleen (anchorB == null),
                              // lasketaan ankkurit maalatun sanan ylä- ja alareunasta alkuperäisen
                              // valinnan tapaan, jotta valkoinen valikko ei siirry sanan päälle.
                              Offset primaryAnchor = params.anchorA;
                              Offset? secondaryAnchor = params.anchorB;
                              if (secondaryAnchor == null) {
                                final aAnchor = params.a;
                                final bAnchor = params.b ?? aAnchor;
                                if (aAnchor != null && bAnchor != null && controller.isReady) {
                                  final Rect vis = controller.visibleRect;
                                  final Size? boxSize = menuCtx.size;
                                  if (vis.width > 0 && boxSize != null && boxSize.width > 0) {
                                    final double scale = boxSize.width / vis.width;
                                    final Rect rA = aAnchor.rect;
                                    final Rect rB = bAnchor.rect;
                                    primaryAnchor = Offset(
                                      ((rA.left - vis.left) * scale).clamp(16.0, boxSize.width - 16.0),
                                      ((rA.top - vis.top) * scale).clamp(16.0, boxSize.height - 40.0),
                                    );
                                    secondaryAnchor = Offset(
                                      ((rB.left - vis.left) * scale).clamp(16.0, boxSize.width - 16.0),
                                      ((rB.bottom - vis.top) * scale).clamp(24.0, boxSize.height - 16.0),
                                    );
                                  } else {
                                    primaryAnchor = Offset(params.anchorA.dx, params.anchorA.dy - 22);
                                    secondaryAnchor = Offset(params.anchorA.dx, params.anchorA.dy + 22);
                                  }
                                } else {
                                  primaryAnchor = Offset(params.anchorA.dx, params.anchorA.dy - 22);
                                  secondaryAnchor = Offset(params.anchorA.dx, params.anchorA.dy + 22);
                                }
                              }

                              return Align(
                                alignment: Alignment.topLeft,
                                child: AdaptiveTextSelectionToolbar.buttonItems(
                                  anchors: TextSelectionToolbarAnchors(
                                    primaryAnchor: primaryAnchor,
                                    secondaryAnchor: secondaryAnchor,
                                  ),
                                  buttonItems: buttonItems,
                                ),
                              );
                            },
                            onViewerReady: (document, readyController) {
                              if (mounted) {
                                setState(() {
                                  _yhteensaSivuja = document.pages.length;
                                });
                                final int sivuja = document.pages.length;
                                final double alkuEdistyminen = sivuja > 0
                                    ? (((_nykyinenSivu - 1).clamp(0, sivuja)) / sivuja).clamp(0.0, 1.0)
                                    : 0.0;
                                IndexedBookScanner.paivitaLukuedistyminen(
                                  widget.tiedostoPolku,
                                  yhteensaSivuja: sivuja,
                                  edistymisSuhde: alkuEdistyminen,
                                );
                                if (viewIndex == 1 && !_ttsTilaPalautettu && !_ttsService.isSpeechActive) {
                                  _palautaPuhetilaJosOlemassa(viewIndex: 1);
                                } else if (viewIndex == 2) {
                                  if (_nykyinenSivu2 > 1 && readyController.pageNumber != _nykyinenSivu2) {
                                    readyController.goToPage(
                                      pageNumber: _nykyinenSivu2.clamp(1, sivuja),
                                      duration: Duration.zero,
                                    );
                                  }
                                  if (!_ttsTilaPalautettu2 && !_ttsService2.isSpeechActive) {
                                    _palautaPuhetilaJosOlemassa(viewIndex: 2);
                                  }
                                }
                              }
                            },
                            onPageChanged: (int? pageNumber) async {
                              if (pageNumber == null) return;
                              setState(() {
                                if (viewIndex == 1) {
                                  _nykyinenSivu = pageNumber;
                                } else {
                                  _nykyinenSivu2 = pageNumber;
                                }
                              });
                              if (viewIndex == 1) {
                                // Päivitetään lukukohta RAM-muistissa ilman levykirjoitusta
                                ReadingPositionService.paivitaLukukohtaMuistissa(
                                  bookPath: widget.tiedostoPolku,
                                  pageNumber: pageNumber,
                                  isPdf: true,
                                );
                              }
                            },
                          ),
                        );

              final themedViewer = ReaderSettingsService.sovellaPdfTeema(
                mode: appearance.themeMode,
                child: viewerWidget,
              );
              // Pidetään Stack-rakenne aina samana, jotta 2-näkymän kytkentä ei koskaan
              // pura ja luo uudelleen 1. näkymän PdfViewer-instanssia!
              // Leijuva TTS-ohjainpalkki näkyy 2-näkymässä fokusoidun näkymän alareunassa.
              return Stack(
                children: [
                  Positioned.fill(child: themedViewer),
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
                  if (!_kokoNaytto && _kaksiNayttoa && isFocused)
                    viewTts.rakennaAlapalkinOhjain(
                      compact: true,
                      viewLabel: 'N$viewIndex',
                      onResume: () => _jatkaPuhetta(viewIndex),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    ),
    );
  }
}
