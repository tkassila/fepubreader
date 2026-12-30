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

class PdfReaderPage extends StatefulWidget {
  final String tiedostoPolku;
  final int aloitusSivu;

  const PdfReaderPage({
    super.key,
    required this.tiedostoPolku,
    required this.aloitusSivu,
  });

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> with WidgetsBindingObserver {
  late PdfViewerController _pdfController1;
  late PdfViewerController _pdfController2;
  late PdfTextSearcher _textSearcher1;
  late PdfTextSearcher _textSearcher2;
  int _currentPage = 1;
  int _currentPage2 = 1;
  int _totalPages = 0;
  String? _updatedTitle;
  String? _localPdfPath;
  String? _loadError;
  bool _splitView = false;
  bool _view2Used = false;
  int _activeView = 1;
  int _selectionView = 1;
  bool _showSearch = false;
  bool _isFullScreen = false;

  void _toggleFullScreen() {
    setState(() {
      _isFullScreen = !_isFullScreen;
    });
  }

  int get _targetView => _splitView ? _activeView : 1;
  BookTtsService get _activeTts => _targetView == 2 ? _ttsService2 : _ttsService;

  void _setActiveView(int viewIndex) {
    final target = _splitView ? viewIndex : 1;
    if (_activeView != target && mounted) {
      setState(() {
        _activeView = target;
      });
    }
  }
  final TextEditingController _searchController = TextEditingController();

  // Selection notice and sentence-expansion panel state
  final ProgressiveTextSelector _progressiveSelector = ProgressiveTextSelector();
  ProgressiveSelectionResult? _progressiveResult;
  String? _selectionNotice;
  bool _selectionPanelDismissed = false;
  Timer? _noticeTimer;
  String _lastSelectedText = '';
  int? _lastSelectedPdfPage;
  int? _lastSelectedPdfCharStart;
  int? _lastSelectedPdfRawLen;
  int _pdfSelectionHighlightPage = 0;
  int _pdfSelectionHighlightStart = 0;
  int _pdfSelectionHighlightEnd = 0;

  // Separate TTS services for views 1 and 2 (each keeps its own speech position, highlight, and centering)
  late final BookTtsService _ttsService;
  late final BookTtsService _ttsService2;
  PdfPageRawText? _currentPdfRawText;
  PdfPageRawText? _currentPdfRawText2;
  PdfRect? _ttsHighlightRect;
  PdfRect? _ttsHighlightRect2;
  int _ttsHighlightPage = 1;
  int _ttsHighlightPage2 = 1;
  bool _ttsStateRestored = false;
  bool _ttsStateRestored2 = false;
  bool _isUserInteracting1 = false;
  bool _isUserInteracting2 = false;
  bool _followTtsWord1 = true;
  bool _followTtsWord2 = true;
  double? _gestureStartZoom1;
  double? _gestureStartZoom2;
  Offset? _gestureStartCenter1;
  Offset? _gestureStartCenter2;
  double? _userTtsZoom1;
  double? _userTtsZoom2;
  int _lastPdfMatchIndex1 = -1;
  int _lastPdfMatchIndex2 = -1;
  int _lastPdfMatchPage1 = -1;
  int _lastPdfMatchPage2 = -1;

  // Cache for TOC and index navigation (raw page text and printed-page offset)
  final Map<int, PdfPageRawText> _pdfRawTextCache = {};
  int? _pdfPrintedPageOffset;

  // Separate jump-origin history for views 1 and 2 (last 10 origins per view)
  final JumpHistoryManager _jumpHistory1 = JumpHistoryManager(maxEntries: 10);
  final JumpHistoryManager _jumpHistory2 = JumpHistoryManager(maxEntries: 10);

  // Saved bookmarks/highlights and PDF outline (table of contents)
  List<BookBookmark> _savedBookmarks = [];
  List<PdfOutlineNode>? _pdfOutline;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReaderSettingsService.loadSettings();
    _loadSavedBookmarks();
    _currentPage = widget.aloitusSivu;
    _currentPage2 = widget.aloitusSivu;

    _ttsService = _createPdfTtsInstance(viewIndex: 1, storageKeySuffix: '');
    _ttsService2 = _createPdfTtsInstance(viewIndex: 2, storageKeySuffix: 'view2');
    _ttsService.stateNotifier.addListener(_onTtsStateChanged1);
    _ttsService2.stateNotifier.addListener(_onTtsStateChanged2);

    _pdfController1 = PdfViewerController();
    _pdfController2 = PdfViewerController();

    _textSearcher1 = PdfTextSearcher(_pdfController1);
    _textSearcher2 = PdfTextSearcher(_pdfController2);

    _textSearcher1.addListener(_onSearchChanged);
    _textSearcher2.addListener(_onSearchChanged);

    // Initialize starting page in RAM (avoid disk writes while reading)
    ReadingPositionService.updatePositionInMemory(
      bookPath: widget.tiedostoPolku,
      pageNumber: _currentPage,
      isPdf: true,
    );

    // Prepare PDF file (immediate for direct file paths, via cache copy for SAF content URIs)
    if (!widget.tiedostoPolku.startsWith('content://')) {
      _localPdfPath = widget.tiedostoPolku;
    } else {
      _prepareSafPdf();
    }
  }

  Future<void> _prepareSafPdf() async {
    try {
      final localPath = await BookStorageService.instance.prepareReadableFile(
        widget.tiedostoPolku,
      );
      if (mounted) {
        setState(() {
          _localPdfPath = localPath;
          _loadError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadError = 'PDF-tiedoston avaaminen epäonnistui: $e';
        });
      }
    }
  }

  BookTtsService _createPdfTtsInstance({
    required int viewIndex,
    required String storageKeySuffix,
  }) {
    return BookTtsService(
      storageKeySuffix: storageKeySuffix,
      onWordSpoken: (word, startOffset, endOffset) {
        _updatePdfTtsHighlightAndCenter(
          word,
          startOffset,
          endOffset,
          viewIndex: viewIndex,
        );
      },
      onPageFinished: () {
        if (!mounted) return;
        _goToNextPdfPageForTts(viewIndex);
      },
      onError: (message) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.red.shade700,
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Lataa ääni',
              textColor: Colors.white,
              onPressed: () => BookTtsService.openTtsVoiceInstall(context: context),
            ),
          ),
        );
      },
      onMissingLanguagePack: (code, languageName) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Kielen $languageName ($code) offline-äänipaketti puuttuu laitteelta.'),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 7),
            action: SnackBarAction(
              label: 'Lataa ääni',
              textColor: Colors.white,
              onPressed: () => BookTtsService.openTtsVoiceInstall(context: context),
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

  /// Advances smoothly to the next PDF page containing text after the current page finishes,
  /// preserving the user's current zoom level and centering on the first word of the new page.
  Future<void> _goToNextPdfPageForTts(int viewIndex) async {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!ctrl.isReady || _totalPages <= 0) return;

    final int curPage = tts.currentPageNumber > 0
        ? tts.currentPageNumber
        : (viewIndex == 1 ? _currentPage : _currentPage2);
    if (curPage >= _totalPages) return;

    final double savedZoom =
        (viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2) ?? ctrl.currentZoom;

    // Find the next page with readable text (skip at most 5 empty/image-only pages)
    int nextPage = curPage + 1;
    String nextText = '';
    int skipped = 0;
    while (nextPage <= _totalPages && skipped < 5) {
      final rawText = await _fetchPdfPageText(nextPage, viewIndex: viewIndex);
      final cleaned = BookTtsService.preparePdfTextForSpeech(rawText);
      if (cleaned.isNotEmpty) {
        nextText = cleaned;
        break;
      }
      nextPage++;
      skipped++;
    }
    if (!mounted || nextPage > _totalPages || nextText.isEmpty) return;

    // Reset the previous page's highlight and word search cursor
    if (viewIndex == 1) {
      _ttsHighlightRect = null;
      _ttsHighlightPage = nextPage;
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = nextPage;
      _currentPage = nextPage;
    } else {
      _ttsHighlightRect2 = null;
      _ttsHighlightPage2 = nextPage;
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = nextPage;
      _currentPage2 = nextPage;
    }
    if (mounted) setState(() {});

    // Jump to the top / first word of the new page while PRESERVING the current zoom.
    // When the screen is off, skip vsync animation so speech continues immediately.
    final bool isScreenOn =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final pageLayouts = ctrl.layout.pageLayouts;
    if (nextPage >= 1 && nextPage <= pageLayouts.length) {
      final pageLayout = pageLayouts[nextPage - 1];
      final raw = viewIndex == 1 ? _currentPdfRawText : _currentPdfRawText2;
      final firstWord = BookTtsService.computeWordJump(nextText, 0, 0);
      Offset target = Offset(
        pageLayout.center.dx,
        (pageLayout.top + (ctrl.visibleRect.height / 2.0))
            .clamp(pageLayout.top, pageLayout.bottom),
      );
      if (raw != null && raw.charRects.isNotEmpty && firstWord != null) {
        final match = BookNavigationHelper.findTtsWordMatch(
          haystack: raw.fullText,
          rawWord: firstWord.word,
          progressRatio: 0.0,
        );
        if (match != null) {
          final cStart = match.start.clamp(0, raw.charRects.length - 1);
          final cEnd = match.end.clamp(cStart + 1, raw.charRects.length);
          final firstRect = raw.charRects.boundingRect(start: cStart, end: cEnd);
          final docRect = ctrl.calcRectForRectInsidePage(pageNumber: nextPage, rect: firstRect);
          final double barObstructionDoc =
              _ttsBottomObstructionDoc(viewIndex, savedZoom);
          final centering = BookNavigationHelper.computeZoomedTtsCentering(
            wordCenterX: docRect.center.dx,
            wordCenterY: docRect.center.dy,
            currentCenterX: pageLayout.center.dx,
            currentCenterY: docRect.center.dy,
            viewportWidth: ctrl.visibleRect.width,
            pageLeft: pageLayout.left,
            pageRight: pageLayout.right,
            viewportHeight: ctrl.visibleRect.height,
            pageTop: pageLayout.top,
            pageBottom: pageLayout.bottom,
            bottomObstruction: barObstructionDoc,
            wordBottomY: docRect.bottom,
            lineHeight: docRect.height,
          );
          target = Offset(centering.targetX, centering.targetY);
        }
      }
      final targetMatrix = ctrl.calcMatrixFor(target, zoom: savedZoom);
      if (isScreenOn) {
        unawaited(ctrl.goTo(targetMatrix, duration: const Duration(milliseconds: 280)));
      } else {
        unawaited(ctrl.goTo(targetMatrix, duration: Duration.zero));
      }
    } else {
      unawaited(ctrl.goToPage(
        pageNumber: nextPage,
        duration: isScreenOn ? const Duration(milliseconds: 200) : Duration.zero,
      ));
    }

    if (!mounted) return;
    await tts.startOrResumeSpeech(
      teksti: nextText,
      bookPath: widget.tiedostoPolku,
      pageNumber: nextPage,
      aloitusOffset: 0,
    );
  }

  /// Navigates to [targetPage] in [viewIndex] while preserving the user's current zoom level.
  /// If a TTS word highlight already exists on [targetPage], centers directly on that word
  /// (including horizontal centering when a line is wider than the viewport).
  Future<void> _goToTtsPagePreservingZoom(
    int viewIndex,
    int targetPage, {
    bool animate = true,
  }) async {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!ctrl.isReady || targetPage < 1) return;
    final pageLayouts = ctrl.layout.pageLayouts;
    if (targetPage > pageLayouts.length) return;

    final double savedZoom =
        (viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2) ?? ctrl.currentZoom;
    final Rect pageLayout = pageLayouts[targetPage - 1];
    final Rect visibleRect = ctrl.visibleRect;
    final Offset currentCenter = ctrl.centerPosition;
    final hlRect = viewIndex == 1 ? _ttsHighlightRect : _ttsHighlightRect2;
    final int hlPage = viewIndex == 1 ? _ttsHighlightPage : _ttsHighlightPage2;

    Offset target;
    if (hlRect != null && hlPage == targetPage) {
      final docRect = ctrl.calcRectForRectInsidePage(
        pageNumber: targetPage,
        rect: hlRect,
      );
      final double? lineDocWidth = _computeLineDocWidth(viewIndex, targetPage, hlRect);
      final double barObstructionDoc =
          _ttsBottomObstructionDoc(viewIndex, savedZoom);
      final centering = BookNavigationHelper.computeZoomedTtsCentering(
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
        bottomObstruction: barObstructionDoc,
        wordBottomY: docRect.bottom,
        lineHeight: docRect.height,
      );
      target = Offset(centering.targetX, centering.targetY);
    } else {
      final double halfViewW = visibleRect.width > 0 ? visibleRect.width / 2.0 : 0.0;
      final double halfViewH = visibleRect.height > 0 ? visibleRect.height / 2.0 : 0.0;
      final double minX = pageLayout.left + halfViewW;
      final double maxX = pageLayout.right - halfViewW;
      final double targetX = minX <= maxX
          ? currentCenter.dx.clamp(minX, maxX)
          : pageLayout.center.dx;
      final double minY = pageLayout.top + halfViewH;
      final double maxY = pageLayout.bottom - halfViewH;
      final double targetY = minY <= maxY ? minY : pageLayout.center.dy;
      target = Offset(targetX, targetY);
    }

    if (mounted) {
      setState(() {
        if (viewIndex == 1) {
          _currentPage = targetPage;
        } else {
          _currentPage2 = targetPage;
        }
      });
    } else {
      if (viewIndex == 1) {
        _currentPage = targetPage;
      } else {
        _currentPage2 = targetPage;
      }
    }

    final targetMatrix = ctrl.calcMatrixFor(target, zoom: savedZoom);
    await ctrl.goTo(
      targetMatrix,
      duration: animate ? const Duration(milliseconds: 180) : Duration.zero,
    );
  }

  double? _computeLineDocWidth(int viewIndex, int targetPage, PdfRect hlRect) {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final raw = viewIndex == 1 ? _currentPdfRawText : _currentPdfRawText2;
    if (!ctrl.isReady || raw == null || raw.charRects.isEmpty) return null;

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
      return lineDocRect.width;
    }
    return null;
  }

  /// Returns the height of the floating black TTS control bar converted into
  /// PDF document coordinates at [zoom], or `0.0` when the bar is not visible
  /// for [viewIndex].
  double _ttsBottomObstructionDoc(int viewIndex, double zoom) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final bool showBar = !_isFullScreen &&
        tts.isSpeechActive &&
        (!_splitView || _activeView == viewIndex);
    if (!showBar || zoom <= 0) return 0.0;
    return BookTtsService.floatingBarBottomInset(compact: _splitView) / zoom;
  }

  /// Centers the PDF viewport on the currently TTS-highlighted word in the given view,
  /// preserving the user's active zoom level (including when zoomed horizontally).
  void _centerPdfOnTtsWord(
    int viewIndex, {
    bool force = false,
    double? preserveZoom,
    Duration? duration,
  }) {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final hlRect = viewIndex == 1 ? _ttsHighlightRect : _ttsHighlightRect2;
    final int targetPage = viewIndex == 1 ? _ttsHighlightPage : _ttsHighlightPage2;

    if (!ctrl.isReady || hlRect == null || targetPage < 1) return;
    final pageLayouts = ctrl.layout.pageLayouts;
    if (targetPage > pageLayouts.length) return;

    final docRect = ctrl.calcRectForRectInsidePage(
      pageNumber: targetPage,
      rect: hlRect,
    );
    final double? lineDocWidth = _computeLineDocWidth(viewIndex, targetPage, hlRect);

    final Rect pageLayout = pageLayouts[targetPage - 1];
    final Rect visibleRect = ctrl.visibleRect;
    final Offset currentCenter = ctrl.centerPosition;
    final double effectiveZoom = preserveZoom ??
        (viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2) ??
        ctrl.currentZoom;
    final double barObstructionDoc =
        _ttsBottomObstructionDoc(viewIndex, effectiveZoom);

    final centering = BookNavigationHelper.computeZoomedTtsCentering(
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
      bottomObstruction: barObstructionDoc,
      wordBottomY: docRect.bottom,
      lineHeight: docRect.height,
    );

    if (force || centering.shouldMove) {
      final targetMatrix = ctrl.calcMatrixFor(
        Offset(centering.targetX, centering.targetY),
        zoom: effectiveZoom,
      );
      ctrl.goTo(
        targetMatrix,
        duration: duration ?? const Duration(milliseconds: 120),
      );
    }
  }

  /// Finds the spoken word's position in the PDF page's charRects,
  /// highlights the word, and scrolls the PDF viewport so the spoken word stays
  /// centered — including horizontally when the page is zoomed narrower than a line.
  void _updatePdfTtsHighlightAndCenter(
    String rawWord,
    int startOffset,
    int endOffset, {
    int viewIndex = 1,
    bool forceCenter = false,
  }) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final raw = viewIndex == 1 ? _currentPdfRawText : _currentPdfRawText2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final int visiblePage = viewIndex == 1 ? _currentPage : _currentPage2;
    // Always use TTS's actual reading page so browsing to another page
    // never draws one page's coordinates on top of a different page.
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

    final match = BookNavigationHelper.findTtsWordMatch(
      haystack: raw.fullText,
      rawWord: rawWord,
      progressRatio: progressRatio,
      edellinenOsumaAlku: prevMatchIdx,
    );
    if (match == null) return;

    final int cStart = match.start.clamp(0, raw.charRects.length - 1);
    final int cEnd = match.end.clamp(cStart + 1, raw.charRects.length);
    final PdfRect wordRect = raw.charRects.boundingRect(start: cStart, end: cEnd);

    if (viewIndex == 1) {
      _ttsHighlightRect = wordRect;
      _ttsHighlightPage = targetPage;
      _lastPdfMatchIndex1 = match.start;
      _lastPdfMatchPage1 = targetPage;
    } else {
      _ttsHighlightRect2 = wordRect;
      _ttsHighlightPage2 = targetPage;
      _lastPdfMatchIndex2 = match.start;
      _lastPdfMatchPage2 = targetPage;
    }

    if (ctrl.isReady) {
      ctrl.invalidate();
      final bool isInteracting = viewIndex == 1 ? _isUserInteracting1 : _isUserInteracting2;
      final bool isFollowing = viewIndex == 1 ? _followTtsWord1 : _followTtsWord2;
      // Do not interrupt free browsing/scrolling/zooming; auto-center only while following TTS.
      if (forceCenter || (!isInteracting && isFollowing && visiblePage == targetPage)) {
        _centerPdfOnTtsWord(viewIndex, force: forceCenter);
      }
    }
  }

  /// Paints the TTS speech highlight for the given view (1 or 2) onto the PDF page canvas.
  /// Coordinates are converted via toRectInDocument so the highlight scales accurately
  /// and stays locked to the spoken word across all zoom levels and scroll positions.
  PdfViewerPagePaintCallback _buildTtsWordPaintCallback(int viewIndex) {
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

  /// Paints the expanded/shifted PDF text selection line by line
  /// so the highlight starts and ends precisely at the sentence/word boundaries.
  PdfViewerPagePaintCallback _buildPdfSelectionPaintCallback(int viewIndex) {
    return (ui.Canvas canvas, Rect pageRect, PdfPage page) {
      if (_progressiveResult == null ||
          !_progressiveSelector.hasRangeSelection ||
          _selectionView != viewIndex ||
          _pdfSelectionHighlightPage != page.pageNumber ||
          _pdfSelectionHighlightEnd <= _pdfSelectionHighlightStart) {
        return;
      }
      final raw = _pdfRawTextCache[page.pageNumber];
      if (raw == null || raw.charRects.isEmpty) return;

      final int maxIdx = raw.charRects.length;
      final int s = _pdfSelectionHighlightStart.clamp(0, maxIdx - 1);
      final int e = _pdfSelectionHighlightEnd.clamp(s + 1, maxIdx);

      // Group characters by line so multi-line sentences don't paint trailing empty space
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

  /// Fetches the PDF page's text content and character coordinates directly from the document
  Future<String> _fetchPdfPageText(int pageNumber, {int viewIndex = 1}) async {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    // If view 2's controller is not ready yet, read the same PDF document via controller 1
    final activeCtrl = ctrl.isReady ? ctrl : (_pdfController1.isReady ? _pdfController1 : ctrl);
    final searcher = viewIndex == 1 ? _textSearcher1 : _textSearcher2;
    try {
      if (activeCtrl.isReady) {
        final raw = await activeCtrl.useDocument<PdfPageRawText?>((document) async {
          if (pageNumber < 1 || pageNumber > document.pages.length) return null;
          final page = document.pages[pageNumber - 1];
          final loaded = page.isLoaded ? page : await page.waitForLoaded();
          if (loaded == null) return null;
          return await loaded.loadText();
        });
        if (raw != null && raw.fullText.trim().isNotEmpty) {
          if (viewIndex == 1) {
            _currentPdfRawText = raw;
          } else {
            _currentPdfRawText2 = raw;
          }
          return raw.fullText;
        }
      }
      final pageText = await searcher.loadText(pageNumber: pageNumber);
      if (pageText != null && pageText.fullText.isNotEmpty) {
        final raw = PdfPageRawText(pageText.fullText, pageText.charRects);
        if (viewIndex == 1) {
          _currentPdfRawText = raw;
        } else {
          _currentPdfRawText2 = raw;
        }
        return pageText.fullText;
      }
      return '';
    } catch (e) {
      debugPrint('Failed to read PDF page text: $e');
      return '';
    }
  }

  Future<void> _restoreSpeechStateIfPresent({int viewIndex = 1}) async {
    if (viewIndex == 1) {
      if (_ttsStateRestored) return;
      _ttsStateRestored = true;
    } else {
      if (_ttsStateRestored2) return;
      _ttsStateRestored2 = true;
    }

    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final suffix = viewIndex == 1 ? '' : 'view2';

    final ttsState = await BookTtsService.loadSavedState(widget.tiedostoPolku, suffix: suffix);
    if (ttsState == null || !mounted) return;

    int savedPage = ttsState['page'] as int? ?? (viewIndex == 1 ? _currentPage : _currentPage2);
    if (_totalPages > 0) {
      savedPage = savedPage.clamp(1, _totalPages);
    } else if (savedPage < 1) {
      savedPage = 1;
    }
    final int savedOffset = ttsState['offset'] as int? ?? 0;
    final String savedWord = ttsState['word'] as String? ?? '';
    final String savedLang = ttsState['lang'] as String? ?? 'auto';

    // Navigate to the saved TTS page before loading text and highlighting the word
    final curPage = viewIndex == 1 ? _currentPage : _currentPage2;
    if (savedPage != curPage && ctrl.isReady) {
      await ctrl.goToPage(pageNumber: savedPage, duration: Duration.zero);
      if (!mounted) return;
      setState(() {
        if (viewIndex == 1) {
          _currentPage = savedPage;
        } else {
          _currentPage2 = savedPage;
        }
      });
      if (viewIndex == 1) {
        ReadingPositionService.updatePositionInMemory(
          bookPath: widget.tiedostoPolku,
          pageNumber: savedPage,
          isPdf: true,
        );
      }
    }

    final rawText = await _fetchPdfPageText(savedPage, viewIndex: viewIndex);
    final text = BookTtsService.preparePdfTextForSpeech(rawText);
    if (!mounted || text.isEmpty) return;

    // View 1 resumes speaking automatically; view 2 restores paused if view 1 is already speaking
    final bool startImmediately = viewIndex == 1 || !_ttsService.isPlaying;
    final restored = tts.applyRestoredState(
      bookPath: widget.tiedostoPolku,
      pageNumber: savedPage,
      teksti: text,
      offset: savedOffset,
      word: savedWord,
      wasPaused: !startImmediately,
      lang: savedLang,
    );
    if (restored == null) return;

    if (restored.word.isNotEmpty) {
      _updatePdfTtsHighlightAndCenter(
        restored.word,
        restored.start,
        restored.end,
        viewIndex: viewIndex,
        forceCenter: true,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && tts.isSpeechActive) {
          _updatePdfTtsHighlightAndCenter(
            restored.word,
            restored.start,
            restored.end,
            viewIndex: viewIndex,
            forceCenter: true,
          );
        }
      });
    }

    if (startImmediately && mounted && tts.isPlaying) {
      final int resumeOffset = BookTtsService.findPausedWordStart(text, restored.start);
      await tts.startOrResumeSpeech(
        teksti: text,
        bookPath: widget.tiedostoPolku,
        pageNumber: savedPage,
        aloitusOffset: resumeOffset,
      );
    }
  }

  /// Lists all 1-based PDF page numbers that currently intersect the visible viewport.
  List<int> _getVisiblePdfPages(int viewIndex) {
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!ctrl.isReady) return const [];
    try {
      final Rect visible = ctrl.visibleRect;
      final List<Rect> layouts = ctrl.layout.pageLayouts;
      final List<int> pages = [];
      for (int i = 0; i < layouts.length; i++) {
        final r = layouts[i];
        if (r.bottom > visible.top + 0.5 && r.top < visible.bottom - 0.5) {
          pages.add(i + 1);
        }
      }
      return pages;
    } catch (_) {
      return const [];
    }
  }

  /// Resolves the appropriate visible PDF page for TTS from viewport and page layouts
  /// (works around pdfrx's sticky-page behavior when the user scrolls the top of the next
  /// page into view and presses Start/Play).
  int _resolveTtsPdfPage(int viewIndex) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final int fallback = viewIndex == 1 ? _currentPage : _currentPage2;
    if (!ctrl.isReady) return fallback;
    try {
      final Rect visible = ctrl.visibleRect;
      final List<Rect> layouts = ctrl.layout.pageLayouts;
      if (layouts.isEmpty) return ctrl.pageNumber ?? fallback;
      final int? previousTtsPage = tts.currentPageNumber > 0
          ? tts.currentPageNumber
          : (tts.lastStoppedPageNumber > 0 ? tts.lastStoppedPageNumber : null);
      final bounds = layouts
          .map((r) => (top: r.top, bottom: r.bottom))
          .toList(growable: false);
      return BookNavigationHelper.resolveVisiblePdfPage(
        viewportTop: visible.top,
        viewportBottom: visible.bottom,
        pageBounds: bounds,
        fallbackSivu: ctrl.pageNumber ?? fallback,
        edellinenTtsSivu: previousTtsPage,
      );
    } catch (_) {
      return ctrl.pageNumber ?? fallback;
    }
  }

  void _updateCurrentPdfPageIfChanged(int viewIndex, int newPage) {
    if (newPage < 1) return;
    final int oldPage = viewIndex == 1 ? _currentPage : _currentPage2;
    if (oldPage == newPage) return;
    if (mounted) {
      setState(() {
        if (viewIndex == 1) {
          _currentPage = newPage;
        } else {
          _currentPage2 = newPage;
        }
      });
    } else {
      if (viewIndex == 1) {
        _currentPage = newPage;
      } else {
        _currentPage2 = newPage;
      }
    }
    if (viewIndex == 1) {
      ReadingPositionService.updatePositionInMemory(
        bookPath: widget.tiedostoPolku,
        pageNumber: newPage,
        isPdf: true,
      );
    }
  }

  Future<void> _startSpeechFromCurrentPage({int startOffset = 0, int viewIndex = 1, int? forcePage}) async {
    _setActiveView(viewIndex);
    if (viewIndex == 1) {
      _followTtsWord1 = true;
    } else {
      _followTtsWord2 = true;
    }
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int page = forcePage ?? _resolveTtsPdfPage(viewIndex);
    _updateCurrentPdfPageIfChanged(viewIndex, page);
    if (viewIndex == 1) {
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = page;
    } else {
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = page;
    }
    final rawText = await _fetchPdfPageText(page, viewIndex: viewIndex);
    final text = BookTtsService.preparePdfTextForSpeech(rawText);
    if (text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sivulta ei löytynyt luettavaa tekstiä.')),
        );
      }
      return;
    }

    tts.startOrResumeSpeech(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: page,
      aloitusOffset: startOffset,
    );
  }

  Future<void> _jumpToTtsWord(int viewIndex) async {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (!tts.isSpeechActive || tts.currentPageNumber < 1) return;
    if (viewIndex == 1) {
      _followTtsWord1 = true;
    } else {
      _followTtsWord2 = true;
    }
    final int ttsPage = tts.currentPageNumber;
    final int visPage = viewIndex == 1 ? _currentPage : _currentPage2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final double? savedZoom =
        (viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2) ??
            (ctrl.isReady ? ctrl.currentZoom : null);
    if (ttsPage != visPage && ctrl.isReady) {
      await _goToTtsPagePreservingZoom(viewIndex, ttsPage);
    }
    if (!mounted) return;
    _centerPdfOnTtsWord(
      viewIndex,
      force: true,
      preserveZoom: savedZoom,
      duration: Duration.zero,
    );
  }

  Future<void> _resumeSpeech([int viewIndex = 1]) async {
    _setActiveView(viewIndex);
    if (viewIndex == 1) {
      _followTtsWord1 = true;
    } else {
      _followTtsWord2 = true;
    }
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (tts.currentFullText.trim().isEmpty || tts.currentPageNumber < 1) {
      final int page = _resolveTtsPdfPage(viewIndex);
      _startSpeechFromCurrentPage(viewIndex: viewIndex, forcePage: page);
      return;
    }

    final int ttsPage = tts.currentPageNumber;
    final int visPage = viewIndex == 1 ? _currentPage : _currentPage2;
    final ctrl = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final double? savedZoom =
        (viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2) ??
            (ctrl.isReady ? ctrl.currentZoom : null);
    if (ttsPage != visPage && ctrl.isReady) {
      await _goToTtsPagePreservingZoom(viewIndex, ttsPage);
    }
    if (!mounted) return;
    _centerPdfOnTtsWord(
      viewIndex,
      force: true,
      preserveZoom: savedZoom,
      duration: Duration.zero,
    );
    await tts.resume();
  }

  /// Saves the PDF reading position and both views' TTS speech states to disk.
  void _saveReadingPositionAndSpeechState() {
    final bool isTtsActive = _ttsService.isSpeechActive;
    final int pageToSave =
        (isTtsActive && _ttsService.currentPageNumber > 0)
            ? _ttsService.currentPageNumber
            : _currentPage;
    final double ratioToSave =
        isTtsActive ? _ttsService.currentProgressRatio : 0.0;

    _ttsService.saveState();
    if (_ttsService2.isSpeechActive) {
      _ttsService2.saveState();
    }
    ReadingPositionService.saveToDisk(
      bookPath: widget.tiedostoPolku,
      pageNumber: pageToSave,
      scrollOffsetRatio: ratioToSave,
      isPdf: true,
    );
    if (_totalPages > 0) {
      final double cumulative =
          (((pageToSave - 1).clamp(0, _totalPages)) +
                  ratioToSave.clamp(0.0, 1.0)) /
              _totalPages;
      IndexedBookScanner.updateReadingProgress(
        widget.tiedostoPolku,
        yhteensaSivuja: _totalPages,
        edistymisSuhde: cumulative,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _saveReadingPositionAndSpeechState();
      IndexedBookScanner.exportReadBooksJson();
    } else if (state == AppLifecycleState.resumed) {
      BookTtsService.clearVoiceCache();
      _ttsService.clearMissingLanguageAlerts();
      _ttsService2.clearMissingLanguageAlerts();
      for (final viewIdx in [1, if (_splitView) 2]) {
        final tts = viewIdx == 1 ? _ttsService : _ttsService2;
        final ctrl = viewIdx == 1 ? _pdfController1 : _pdfController2;
        if (tts.isSpeechActive && tts.currentPageNumber >= 1 && ctrl.isReady) {
          final visPage = viewIdx == 1 ? _currentPage : _currentPage2;
          final double savedZoom = ctrl.currentZoom;
          if (visPage != tts.currentPageNumber) {
            _goToTtsPagePreservingZoom(viewIdx, tts.currentPageNumber, animate: false);
          } else {
            _centerPdfOnTtsWord(
              viewIdx,
              force: true,
              preserveZoom: savedZoom,
              duration: Duration.zero,
            );
          }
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
    // Persist speech states and reading position to disk before disposing TTS instances
    _saveReadingPositionAndSpeechState();
    _ttsService.dispose();
    _ttsService2.dispose();
    _noticeTimer?.cancel();
    _textSearcher1.removeListener(_onSearchChanged);
    _textSearcher2.removeListener(_onSearchChanged);
    _textSearcher1.dispose();
    _textSearcher2.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _startSelectionTimer() {
    // Keep the selection panel visible until the user chooses an action or dismisses it.
    _noticeTimer?.cancel();
  }

  void _dismissSelectionPanel() {
    _noticeTimer?.cancel();
    setState(() {
      _selectionPanelDismissed = true;
    });
  }

  void _resetSelection() {
    _noticeTimer?.cancel();
    _progressiveSelector.reset();
    _clearNativePdfSelectionAndToolbar();
    setState(() {
      _selectionNotice = null;
      _selectionPanelDismissed = false;
      _progressiveResult = null;
      _lastSelectedText = '';
      _lastSelectedPdfPage = null;
      _lastSelectedPdfCharStart = null;
      _lastSelectedPdfRawLen = null;
      _pdfSelectionHighlightPage = 0;
      _pdfSelectionHighlightStart = 0;
      _pdfSelectionHighlightEnd = 0;
    });
    if (_pdfController1.isReady) _pdfController1.invalidate();
    if (_splitView && _pdfController2.isReady) _pdfController2.invalidate();
  }

  Future<void> _initPdfSelectionRange({
    required String selectedText,
    required int pageNumber,
    required int viewIndex,
    int? hintOffset,
  }) async {
    final rawText = await _fetchPdfPageText(pageNumber, viewIndex: viewIndex);
    if (!mounted || rawText.isEmpty || _lastSelectedText != selectedText.trim()) return;
    final rangeRes = _progressiveSelector.initFromSelection(
      fullText: rawText,
      selectedText: selectedText,
      hintOffset: hintOffset,
    );
    if (rangeRes == null || !mounted) return;
    setState(() {
      _progressiveResult = rangeRes;
      _selectionNotice = rangeRes.noticeText;
      _pdfSelectionHighlightPage = pageNumber;
      _pdfSelectionHighlightStart = rangeRes.startOffset;
      _pdfSelectionHighlightEnd = rangeRes.endOffset;
    });
  }

  void _clearNativePdfSelectionAndToolbar() {
    for (final ctrl in [_pdfController1, if (_splitView) _pdfController2]) {
      if (!ctrl.isReady) continue;
      try {
        if (ctrl.textSelectionDelegate.hasSelectedText) {
          ctrl.textSelectionDelegate.clearTextSelection();
        }
      } catch (_) {}
    }
  }

  void _updatePdfProgressiveResult(ProgressiveSelectionResult? result) {
    if (result == null) return;
    final int page = _lastSelectedPdfPage ??
        (_selectionView == 1 ? _currentPage : _currentPage2);
    setState(() {
      _progressiveResult = result;
      _lastSelectedText = result.selectedText;
      _selectionNotice = result.noticeText;
      _selectionPanelDismissed = false;
      _pdfSelectionHighlightPage = page;
      _pdfSelectionHighlightStart = result.startOffset;
      _pdfSelectionHighlightEnd = result.endOffset;
      _lastSelectedPdfCharStart = result.startOffset;
    });
    final ctrl = _selectionView == 1 ? _pdfController1 : _pdfController2;
    if (ctrl.isReady) ctrl.invalidate();
  }

  Future<void> _expandPdfSelection() async {
    if (!_progressiveSelector.hasRangeSelection && _lastSelectedText.isNotEmpty) {
      final int page = _lastSelectedPdfPage ??
          (_selectionView == 1 ? _currentPage : _currentPage2);
      await _initPdfSelectionRange(
        selectedText: _lastSelectedText,
        pageNumber: page,
        viewIndex: _selectionView,
        hintOffset: _lastSelectedPdfCharStart,
      );
    }
    _updatePdfProgressiveResult(_progressiveSelector.expandSelection());
  }

  void _shrinkPdfSelection() {
    if (_progressiveSelector.hasRangeSelection) {
      _updatePdfProgressiveResult(_progressiveSelector.shrinkSelection());
    }
  }

  void _shiftPdfSelectionLeft() {
    if (_progressiveSelector.hasRangeSelection) {
      _updatePdfProgressiveResult(_progressiveSelector.shiftSelectionLeft());
    }
  }

  void _shiftPdfSelectionRight() {
    if (_progressiveSelector.hasRangeSelection) {
      _updatePdfProgressiveResult(_progressiveSelector.shiftSelectionRight());
    }
  }

  Future<void> _changePdfSelectionUnit(SelectionUnit unit) async {
    if (!_progressiveSelector.hasRangeSelection && _lastSelectedText.isNotEmpty) {
      final int page = _lastSelectedPdfPage ??
          (_selectionView == 1 ? _currentPage : _currentPage2);
      await _initPdfSelectionRange(
        selectedText: _lastSelectedText,
        pageNumber: page,
        viewIndex: _selectionView,
        hintOffset: _lastSelectedPdfCharStart,
      );
    }
    _updatePdfProgressiveResult(_progressiveSelector.setSelectionUnit(unit));
  }

  void _showSelectionNotice(String text, {int? viewIndex, int? pageNumber, int? hintOffset}) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final int target = viewIndex ?? _targetView;
    final int page = pageNumber ?? _lastSelectedPdfPage ?? (target == 1 ? _currentPage : _currentPage2);
    _lastSelectedText = clean;

    ProgressiveSelectionResult? rangeRes;
    final cachedRaw = _pdfRawTextCache[page];
    if (cachedRaw != null && cachedRaw.fullText.isNotEmpty) {
      rangeRes = _progressiveSelector.initFromSelection(
        fullText: cachedRaw.fullText,
        selectedText: clean,
        hintOffset: hintOffset ?? _lastSelectedPdfCharStart,
      );
    }

    final notice = rangeRes?.noticeText ?? ProgressiveTextSelector.buildNoticeText(clean);
    final words = clean.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).length;
    final sentences = clean.split(RegExp(r'[.!?]+(?:\s+|\n+|$)')).where((l) => l.trim().isNotEmpty).length;
    final level = words <= 1 ? '1 sana' : (sentences <= 1 ? '$words sanaa' : '$sentences lausetta');

    setState(() {
      _selectionView = target;
      if (_splitView) _activeView = target;
      _selectionNotice = notice;
      _selectionPanelDismissed = false;
      _progressiveResult = rangeRes ??
          ProgressiveSelectionResult(
            selectedText: clean,
            noticeText: notice,
            levelText: level,
            sentenceCount: sentences,
            paragraphCount: 1,
            wordCount: words,
            canShrink: words > 1,
            canExpand: true,
          );
      if (rangeRes != null) {
        _pdfSelectionHighlightPage = page;
        _pdfSelectionHighlightStart = rangeRes.startOffset;
        _pdfSelectionHighlightEnd = rangeRes.endOffset;
      }
    });
    _startSelectionTimer();
    if (rangeRes == null) {
      _initPdfSelectionRange(
        selectedText: clean,
        pageNumber: page,
        viewIndex: target,
        hintOffset: hintOffset ?? _lastSelectedPdfCharStart,
      );
    }
  }

  Future<void> _openVoiceSearch() async {
    final text = await VoiceService.listenForSpeech(context);
    if (!mounted || text == null || text.trim().isEmpty) return;
    final clean = text.trim();
    setState(() {
      _searchController.text = clean;
    });
    _performSearch(clean);
  }

  Future<void> _loadSavedBookmarks() async {
    final bookmarks = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
    if (mounted) {
      setState(() {
        _savedBookmarks = bookmarks;
      });
      if (_pdfController1.isReady) _pdfController1.invalidate();
      if (_splitView && _pdfController2.isReady) _pdfController2.invalidate();
    }
  }

  /// Draws the user's saved persistent highlights onto the PDF page canvas.
  void _pdfHighlightsPaintCallback(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final pageHighlights = _savedBookmarks
        .where((m) => m.pageNumber == page.pageNumber && m.isHighlight)
        .toList();
    if (pageHighlights.isEmpty) return;

    final raw = _pdfRawTextCache[page.pageNumber];
    if (raw == null || raw.fullText.isEmpty || raw.charRects.isEmpty) {
      // Load the page text in the background and repaint when ready
      _loadPdfPageRawText(page).then((loaded) {
        if (loaded != null && mounted) {
          if (_pdfController1.isReady) _pdfController1.invalidate();
          if (_splitView && _pdfController2.isReady) _pdfController2.invalidate();
        }
      });
      return;
    }

    final lowerFull = raw.fullText.toLowerCase();
    for (final m in pageHighlights) {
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

  /// Starts PDF TTS reading directly from the selected text ("Lue tästä") in the given view.
  /// Primarily uses the selection's exact PDF page number ([forcePage]) and character offset
  /// from `getSelectedTextRanges()` so reading begins on the exact highlighted page and word
  /// even when the preceding page is still partially visible.
  Future<void> _startSpeechFromSelectedText(
    String selectedText, {
    int viewIndex = 1,
    int? forcePage,
    int? rawCharStart,
    int? rawFullTextLength,
  }) async {
    _setActiveView(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    int page = forcePage ?? _resolveTtsPdfPage(viewIndex);
    String rawText = await _fetchPdfPageText(page, viewIndex: viewIndex);
    String text = BookTtsService.preparePdfTextForSpeech(rawText);

    final double hintRatio = (rawCharStart != null &&
            rawFullTextLength != null &&
            rawFullTextLength > 0)
        ? (rawCharStart / rawFullTextLength).clamp(0.0, 1.0)
        : 0.0;

    int offset = BookTtsService.findSelectedTextOffset(
      text,
      selectedText,
      vihjeRatio: hintRatio,
    );

    // Fallback: if the selection's page number wasn't provided by the delegate and the text
    // wasn't found on the default page, search the other currently visible pages.
    final cleanSelection = selectedText.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final bool foundOnDefaultPage = cleanSelection.isEmpty ||
        text.toLowerCase().contains(
            cleanSelection.length > 30 ? cleanSelection.substring(0, 30) : cleanSelection) ||
        offset > 0;
    if (forcePage == null && !foundOnDefaultPage && cleanSelection.isNotEmpty) {
      final visiblePages = _getVisiblePdfPages(viewIndex);
      for (final candidatePage in visiblePages) {
        if (candidatePage == page) continue;
        final candRaw = await _fetchPdfPageText(candidatePage, viewIndex: viewIndex);
        final candText = BookTtsService.preparePdfTextForSpeech(candRaw);
        if (candText.isEmpty) continue;
        final probe = cleanSelection.length > 30 ? cleanSelection.substring(0, 30) : cleanSelection;
        final firstWord = cleanSelection.split(' ').first;
        if (candText.toLowerCase().contains(probe) ||
            (firstWord.length >= 3 && candText.toLowerCase().contains(firstWord))) {
          page = candidatePage;
          rawText = candRaw;
          text = candText;
          offset = BookTtsService.findSelectedTextOffset(text, selectedText);
          break;
        }
      }
      // If no other visible page matched, restore the original page's rawText
      if (page == (viewIndex == 1 ? _currentPage : _currentPage2)) {
        await _fetchPdfPageText(page, viewIndex: viewIndex);
      }
    }

    if (text.isEmpty || !mounted) return;

    _updateCurrentPdfPageIfChanged(viewIndex, page);
    if (viewIndex == 1) {
      _lastPdfMatchIndex1 = -1;
      _lastPdfMatchPage1 = page;
    } else {
      _lastPdfMatchIndex2 = -1;
      _lastPdfMatchPage2 = page;
    }

    await tts.startOrResumeSpeech(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: page,
      aloitusOffset: offset,
    );
  }

  /// Saves the given PDF view's (1 or 2) current page as a jump origin in that view's
  /// 10-entry origin history before jumping to another page.
  void _saveOriginToHistory(int viewIndex, {String reason = ''}) {
    final int page = viewIndex == 1 ? _currentPage : _currentPage2;
    final manager = viewIndex == 1 ? _jumpHistory1 : _jumpHistory2;
    manager.addOrigin(pageNumber: page, reason: reason);
  }

  Future<void> _addBookmark({String? selectedText, int? viewIndex, int? forcePage}) async {
    final int target = viewIndex ?? _targetView;
    final page = forcePage ?? (target == 1 ? _currentPage : _currentPage2);
    final draft = await BookmarkService.promptBookmarkDetails(
      context,
      valittuTeksti: selectedText,
      sivuNumero: page,
    );
    if (!mounted || draft == null) return;

    await BookmarkService.addBookmark(
      bookPath: widget.tiedostoPolku,
      title: draft.title,
      pageNumber: page,
      selectedText: selectedText ?? '',
      note: draft.note,
      colorHex: draft.colorHex,
    );
    await _loadSavedBookmarks();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Tallennettu "${draft.title}" sivulle $page!'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  /// Sets the selected text as the book's metadata title and re-sorts the library shelf.
  Future<void> _setAsMetaTitle(String selectedText) async {
    final clean = selectedText.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return;

    final success = await IndexedBookScanner.updateBookTitle(widget.tiedostoPolku, clean);
    if (!mounted) return;

    if (success) {
      setState(() {
        _updatedTitle = clean;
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

  Future<void> _openBookmarks() async {
    await BookmarkService.openBookmarksSheet(
      context,
      bookPath: widget.tiedostoPolku,
      bookTitle: _updatedTitle ?? '',
      nykyinenSivu: _currentPage,
      onMuuttunut: _loadSavedBookmarks,
      onSiirryKohtaan: (BookBookmark bookmark) {
        _saveOriginToHistory(1, reason: 'Kirjanmerkki');
        _pdfController1.goToPage(pageNumber: bookmark.pageNumber, duration: Duration.zero);
        if (_splitView) {
          _saveOriginToHistory(2, reason: 'Kirjanmerkki');
          _pdfController2.goToPage(pageNumber: bookmark.pageNumber, duration: Duration.zero);
        }
        if (bookmark.selectedText.isNotEmpty) {
          _showSelectionNotice(bookmark.selectedText);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Siirrytty kirjanmerkkiin: ${bookmark.title} (Sivu ${bookmark.pageNumber})'),
            duration: const Duration(seconds: 2),
          ),
        );
      },
      onLisaaUusi: () async {
        await _addBookmark();
      },
    );
  }

  void _toggleSplitView(bool? value) {
    final enabled = value ?? false;
    if (!enabled && _ttsService2.isPlaying) {
      _ttsService2.pause();
    }
    setState(() {
      _splitView = enabled;
      if (_splitView) {
        if (!_view2Used) {
          _currentPage2 = _currentPage;
          _view2Used = true;
        }
        _ttsStateRestored2 = false;
      } else {
        _activeView = 1;
        _selectionView = 1;
      }
    });
  }

  /// Builds the per-view (1 or 2) TTS Play/Pause and Stop button pair for split-view mode.
  Widget _buildViewTtsButtons(int viewIndex) {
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
                _setActiveView(viewIndex);
                if (isPlaying) {
                  tts.pause();
                } else if (isPaused) {
                  _resumeSpeech(viewIndex);
                } else {
                  _startSpeechFromCurrentPage(viewIndex: viewIndex);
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

  /// Handles an embedded PDF link (e.g., table of contents or index link).
  /// In split-view mode, the link navigates the OTHER pane to the destination page.
  Future<void> _handlePdfLink(PdfLink link, int sourceViewIndex) async {
    final dest = link.dest;
    if (dest == null) return;

    final int targetViewIndex = BookNavigationHelper.resolveTargetPane(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _splitView,
    );
    await _navigateToPdfTarget(
      targetViewIndex: targetViewIndex,
      dest: dest,
      pageNumber: dest.pageNumber,
    );
  }

  /// Navigates the given PDF view (1 or 2) to the specified page or PdfDest target.
  Future<void> _navigateToPdfTarget({
    required int targetViewIndex,
    PdfDest? dest,
    required int pageNumber,
    int? printedPageNumber,
    bool saveOrigin = true,
    String reason = 'Linkki',
  }) async {
    final targetController = targetViewIndex == 1 ? _pdfController1 : _pdfController2;
    if (!targetController.isReady) return;

    final int clampedPage = _totalPages > 0
        ? pageNumber.clamp(1, _totalPages)
        : (pageNumber < 1 ? 1 : pageNumber);

    final int currentTargetPage = targetViewIndex == 1 ? _currentPage : _currentPage2;
    if (saveOrigin && currentTargetPage != clampedPage) {
      _saveOriginToHistory(targetViewIndex, reason: reason);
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
        _currentPage = clampedPage;
      } else {
        _currentPage2 = clampedPage;
      }
    });

    if (targetViewIndex == 1) {
      ReadingPositionService.updatePositionInMemory(
        bookPath: widget.tiedostoPolku,
        pageNumber: clampedPage,
        isPdf: true,
      );
    }

    if (_splitView && mounted) {
      final pageInfo = (printedPageNumber != null && printedPageNumber != clampedPage)
          ? 'sivu $clampedPage (painettu s. $printedPageNumber)'
          : 'sivu $clampedPage';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Näkymä $targetViewIndex → $pageInfo'),
            duration: const Duration(milliseconds: 1400),
          ),
        );
    }
  }

  Future<PdfPageRawText?> _loadPdfPageRawText(PdfPage page) async {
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

  /// Estimates once per PDF file the offset between printed page numbers and physical PDF pages.
  Future<int> _getOrComputePdfPageOffset(PdfViewerController controller) async {
    if (_pdfPrintedPageOffset != null) return _pdfPrintedPageOffset!;
    try {
      final samples = await controller.useDocument<List<({int fyysinenSivu, String teksti})>>(
        (document) async {
          final List<({int fyysinenSivu, String teksti})> list = [];
          final int maxCheck = document.pages.length < 25 ? document.pages.length : 25;
          for (int pNum = 2; pNum <= maxCheck; pNum++) {
            final page = document.pages[pNum - 1];
            final raw = await _loadPdfPageRawText(page);
            if (raw != null && raw.fullText.trim().isNotEmpty) {
              list.add((fyysinenSivu: pNum, teksti: raw.fullText));
            }
          }
          return list;
        },
      );
      _pdfPrintedPageOffset =
          samples != null ? BookNavigationHelper.estimatePrintedPageOffset(samples) : 0;
    } catch (_) {
      _pdfPrintedPageOffset = 0;
    }
    return _pdfPrintedPageOffset ?? 0;
  }

  /// Extracts the tapped visual line from PDF charRects (handling 2-column indexes
  /// and right-aligned TOC page numbers) as well as the exact tapped word/number.
  ({String line, String tappedWord})? _extractTappedPdfLineAndWord(
    PdfPageRawText raw,
    PdfPoint point,
    double pageWidth,
  ) {
    final text = raw.fullText;
    final rects = raw.charRects;
    final int len = text.length < rects.length ? text.length : rects.length;
    if (len == 0) return null;

    // 1. Find the character closest to the tap point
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
      // Allow a reasonable touch tolerance (in PDF points)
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

    // 2. Collect characters on the same visual line from left to right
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

    // 3. Bound the line to the tapped column (prevents merging columns in 2-column indexes),
    // while keeping a right-aligned standalone page number (TOC rows).
    final double colGapThreshold = (pageWidth * 0.075).clamp(32.0, 60.0);

    int startPos = tappedPos;
    while (startPos > 0) {
      final prevRect = rects[rowIndices[startPos - 1]];
      final curRect = rects[rowIndices[startPos]];
      final gap = curRect.left - prevRect.right;
      if (gap > colGapThreshold) {
        // If the user tapped a right-aligned page number, include the TOC title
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
        // Only include the right-hand part if it is a standalone page number (TOC)
        final tailStr = rowIndices.sublist(endPos + 1).map((idx) => text[idx]).join().trim();
        if (!RegExp(r'^\d{1,4}$').hasMatch(tailStr)) {
          break;
        }
      }
      endPos++;
    }

    // 4. Build a clean line string and extract the exact tapped word/number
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

    // Locate the tapped token (word or number/page range)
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
    return (line: lineStr, tappedWord: token);
  }

  /// Handles tapping text references on unlinked table-of-contents and index PDF pages.
  Future<void> _handlePdfTextReferenceTap(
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

    final raw = await _loadPdfPageRawText(hit.page);
    if (raw == null || raw.fullText.trim().isEmpty || !mounted) return;

    final bool isTocOrIndex = BookNavigationHelper.isTocOrIndexPage(
      teksti: raw.fullText,
    );

    final tapped = _extractTappedPdfLineAndWord(raw, hit.offset, hit.page.width);
    if (tapped == null) return;

    final ref = BookNavigationHelper.parsePageReference(
      rivi: tapped.line,
      napautettuSana: tapped.tappedWord,
      maxSivu: _totalPages > 0 ? _totalPages : null,
      onSisallysTaiIndeksi: isTocOrIndex,
    );
    if (!ref.hasResult || !mounted) return;

    final int offset = await _getOrComputePdfPageOffset(controller);
    if (!mounted) return;

    final int targetViewIndex = BookNavigationHelper.resolveTargetPane(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _splitView,
    );

    if (ref.directPage != null) {
      final int physicalPage = (ref.directPage! + offset).clamp(
        1,
        _totalPages > 0 ? _totalPages : ref.directPage! + offset,
      );
      await _navigateToPdfTarget(
        targetViewIndex: targetViewIndex,
        pageNumber: physicalPage,
        printedPageNumber: ref.directPage,
      );
    } else if (ref.candidatePages.length > 1) {
      _showPdfPagePicker(
        title: ref.entryLabel,
        printedPages: ref.candidatePages,
        offset: offset,
        targetViewIndex: targetViewIndex,
      );
    }
  }

  void _showPdfPagePicker({
    required String title,
    required List<int> printedPages,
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
                title.isNotEmpty
                    ? 'Indeksi: "$title" — valitse kohdesivu'
                    : 'Valitse kohdesivu',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              if (_splitView)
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
                children: printedPages
                    .map(
                      (printed) {
                        final int physical = (printed + offset).clamp(
                          1,
                          _totalPages > 0 ? _totalPages : printed + offset,
                        );
                        return ActionChip(
                          avatar: const Icon(Icons.picture_as_pdf, size: 16),
                          label: Text(
                            'Sivu $printed',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          backgroundColor: Colors.red.shade50,
                          onPressed: () {
                            Navigator.pop(ctx);
                            _navigateToPdfTarget(
                              targetViewIndex: targetViewIndex,
                              pageNumber: physical,
                              printedPageNumber: printed,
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

  List<({PdfOutlineNode node, int depth})> _flattenOutline(
    List<PdfOutlineNode> nodes, [
    int depth = 0,
  ]) {
    final List<({PdfOutlineNode node, int depth})> out = [];
    for (final n in nodes) {
      out.add((node: n, depth: depth));
      if (n.children.isNotEmpty) {
        out.addAll(_flattenOutline(n.children, depth + 1));
      }
    }
    return out;
  }

  Future<List<PdfOutlineNode>> _loadPdfOutline({bool force = false}) async {
    if (!force && _pdfOutline != null && _pdfOutline!.isNotEmpty) {
      return _pdfOutline!;
    }
    final candidates = [
      if (_pdfController1.isReady) _pdfController1,
      if (_splitView && _pdfController2.isReady) _pdfController2,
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

  /// Opens the PDF table of contents (Outline) with quick page jump and estimated reading time.
  Future<void> _openPdfTableOfContents(int defaultTargetView) async {
    int targetView = _splitView ? defaultTargetView : 1;

    final List<PdfOutlineNode> outline = await _loadPdfOutline();
    if (!mounted) return;

    List<({PdfOutlineNode node, int depth})> flatOutline = _flattenOutline(outline);
    bool isReloadingOutline = false;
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
          final int currentPage = targetView == 1 ? _currentPage : _currentPage2;
          final viewTts = targetView == 1 ? _ttsService : _ttsService2;
          final double pageRatio = (viewTts.isSpeechActive && viewTts.currentPageNumber == currentPage)
              ? viewTts.currentProgressRatio
              : 0.0;
          final int remainingPages = (_totalPages - currentPage).clamp(0, _totalPages);
          final int estimatedMin = (remainingPages * 1.5).ceil();
          final int readPercent = _totalPages > 0
              ? ((((currentPage - 1).clamp(0, _totalPages) + pageRatio) / _totalPages)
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
                                'Luettu $readPercent% • Jäljellä $remainingPages sivua (~$estimatedMin min)',
                                style: TextStyle(fontSize: 11.5, color: Colors.blueGrey.shade700),
                              ),
                            ],
                          ),
                        ),
                        if (_splitView)
                          SegmentedButton<int>(
                            segments: const [
                              ButtonSegment(value: 1, label: Text('1', style: TextStyle(fontSize: 11))),
                              ButtonSegment(value: 2, label: Text('2', style: TextStyle(fontSize: 11))),
                            ],
                            selected: {targetView},
                            showSelectedIcon: false,
                            style: const ButtonStyle(visualDensity: VisualDensity.compact),
                            onSelectionChanged: (sel) {
                              setSheetState(() => targetView = sel.first);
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
                  // 6-page PDF thumbnail strip (2 rows × 3 columns) + top horizontal slider
                  if (_totalPages > 0)
                    TocPageThumbnailStrip(
                      totalPages: _totalPages,
                      currentPage: currentPage,
                      accentColor: Colors.red.shade700,
                      onPageSelected: (pageNumber) {
                        Navigator.pop(ctx);
                        _navigateToPdfTarget(
                          targetViewIndex: targetView,
                          pageNumber: pageNumber,
                          reason: 'Sisällysluettelo',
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
                        return ReaderSettingsService.applyPdfTheme(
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
                              hintText: 'Siirry sivulle (1..$_totalPages)...',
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
                              _navigateToPdfTarget(
                                targetViewIndex: targetView,
                                pageNumber: p,
                                reason: 'Sisällysluettelo',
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
                            onPressed: isReloadingOutline
                                ? null
                                : () async {
                                    setSheetState(() => isReloadingOutline = true);
                                    final reloaded = await _loadPdfOutline(force: true);
                                    if (!ctx.mounted) return;
                                    setSheetState(() {
                                      isReloadingOutline = false;
                                      flatOutline = _flattenOutline(reloaded);
                                    });
                                  },
                            icon: isReloadingOutline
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
                                    _navigateToPdfTarget(
                                      targetViewIndex: targetView,
                                      dest: item.node.dest,
                                      pageNumber: pageNum,
                                      reason: 'Sisällysluettelo',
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

  /// Builds the jump-origin history icon (last 10 origins) placed to the right of the
  /// PDF page slider, scoped to its own pane (top or bottom view).
  Widget _buildJumpHistoryButton(int viewIndex) {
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
        _navigateToPdfTarget(
          targetViewIndex: viewIndex,
          pageNumber: entry.pageNumber,
          saveOrigin: false,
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
          final reasonText = e.reason.isNotEmpty ? ' • ${e.reason}' : '';
          return PopupMenuItem<JumpOriginEntry>(
            value: e,
            height: 40,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.undo, size: 16, color: Colors.red.shade700),
                const SizedBox(width: 8),
                Text(
                  'Sivu ${e.pageNumber}$reasonText ($hh:$mm)',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          );
        }).toList();
      },
    );
  }

  void _performSearch(String text) {
    if (text.isEmpty) {
      _textSearcher1.resetTextSearch();
      _textSearcher2.resetTextSearch();
    } else {
      _textSearcher1.startTextSearch(text, searchImmediately: true);
      if (_splitView) {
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
          _saveReadingPositionAndSpeechState();
        }
      },
      child: Scaffold(
      appBar: _isFullScreen
          ? null
          : AppBar(
        automaticallyImplyLeading: true,
        leading: const BackButton(color: Colors.black87),
        toolbarHeight: 42,
        titleSpacing: 0,
        title: Text(
          _splitView
              ? '${_updatedTitle != null ? "$_updatedTitle • " : ""}N$_targetView: S.${_targetView == 1 ? _currentPage : _currentPage2}/$_totalPages'
              : (_updatedTitle != null
                  ? '$_updatedTitle - Sivu $_currentPage / $_totalPages'
                  : 'Sivu $_currentPage / $_totalPages'),
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Colors.black87),
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: Colors.red.shade100,
        elevation: 0,
        actions: [
          // Row 1: Speech / Pause / Resume, Stop, and Search icons (targeting the focused pane N1 / N2)
          ListenableBuilder(
            listenable: Listenable.merge([
              _ttsService.stateNotifier,
              _ttsService2.stateNotifier,
            ]),
            builder: (context, _) {
              final int target = _targetView;
              final tts = _activeTts;
              final bool isPlaying = tts.state == BookTtsState.playing;
              final bool isPaused = tts.state == BookTtsState.paused;
              final bool isActive = tts.isSpeechActive;

              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_splitView)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _setActiveView(target == 1 ? 2 : 1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        margin: const EdgeInsets.only(right: 2),
                        decoration: BoxDecoration(
                          color: target == 1 ? Colors.orange.shade700 : Colors.blue.shade700,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'N$target',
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
                      final selected = await tts.openLanguageMenu(context);
                      if (selected != null && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Puhekieleksi asetettu: $selected'),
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
                          ? 'Pysäytä näkymän $target puhe (Pause)\nPidä pohjassa valitaksesi kielen'
                          : (isPaused
                              ? 'Jatka näkymän $target puhetta\nPidä pohjassa valitaksesi kielen'
                              : 'Lue näkymä $target ääneen (TTS)\nPidä pohjassa valitaksesi kielen'),
                      onPressed: () {
                        if (isPlaying) {
                          tts.pause();
                        } else if (isPaused) {
                          _resumeSpeech(target);
                        } else {
                          _startSpeechFromCurrentPage(viewIndex: target);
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
                    tooltip: isActive ? 'Pysäytä näkymän $target puhemoodi' : 'Puhe ei ole päällä',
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
            icon: Icon(_showSearch ? Icons.search_off : Icons.search, color: Colors.black87, size: 22),
            tooltip: 'Etsi tekstistä',
            onPressed: () {
              setState(() {
                _showSearch = !_showSearch;
                if (!_showSearch) {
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
            onPressed: _toggleFullScreen,
          ),
          const SizedBox(width: 4),
        ],
        // Row 2: Night mode/Sepia, Bookmarks, and split-view toggle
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
                  onPressed: () => ReaderSettingsService.openThemeSettings(context, onEpub: false),
                ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 38, minHeight: 34),
                  icon: const Icon(Icons.bookmark_border, color: Colors.black87, size: 21),
                  tooltip: 'Kirjanmerkit ja muistiinpanot',
                  onPressed: _openBookmarks,
                ),
                const Spacer(),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text("2 s", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black87)),
                    Transform.scale(
                      scale: 0.85,
                      child: Checkbox(
                        value: _splitView,
                        onChanged: _toggleSplitView,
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
        top: _isFullScreen,
        bottom: false,
        child: Stack(
          children: [
            Column(
              children: [
                if (_showSearch && !_isFullScreen)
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
                              onPressed: _openVoiceSearch,
                            ),
                          ),
                          onSubmitted: (value) => _performSearch(value),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_upward),
                        tooltip: 'Edellinen osuma',
                        onPressed: _textSearcher1.hasMatches
                            ? () => _textSearcher1.goToPrevMatch()
                            : null,
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_downward),
                        tooltip: 'Seuraava osuma',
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
                    if (_splitView) ...[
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
          if (_progressiveResult != null && !_selectionPanelDismissed)
            SelectionControlPanel(
              result: _progressiveResult,
              onUnitChanged: _changePdfSelectionUnit,
              onExpand: _expandPdfSelection,
              onShrink: _shrinkPdfSelection,
              onShiftLeft: _shiftPdfSelectionLeft,
              onShiftRight: _shiftPdfSelectionRight,
              onCopy: () {
                final sel = _lastSelectedText;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  TextActionHelper.copyToClipboard(context, sel);
                }
              },
              onWebSearch: () {
                final sel = _lastSelectedText;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  TextActionHelper.openWebSearch(context, sel);
                }
              },
              onAiSearch: () {
                final sel = _lastSelectedText;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  TextActionHelper.openAiSearch(context, sel);
                }
              },
              onTranslate: () {
                final sel = _lastSelectedText;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  TextActionHelper.openTranslateOrDictionary(context, sel);
                }
              },
              onReadFromHere: () {
                if (_lastSelectedText.isNotEmpty) {
                  final selText = _lastSelectedText;
                  final selView = _selectionView;
                  final selPage = _lastSelectedPdfPage;
                  final selChar = _lastSelectedPdfCharStart;
                  final selLen = _lastSelectedPdfRawLen;
                  _resetSelection();
                  _startSpeechFromSelectedText(
                    selText,
                    viewIndex: selView,
                    forcePage: selPage,
                    rawCharStart: selChar,
                    rawFullTextLength: selLen,
                  );
                }
              },
              onBookmark: () {
                final sel = _lastSelectedText;
                final selView = _selectionView;
                final selPage = _lastSelectedPdfPage;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  _addBookmark(
                    selectedText: sel,
                    viewIndex: selView,
                    forcePage: selPage,
                  );
                }
              },
              onMetaotsikko: () {
                final sel = _lastSelectedText;
                if (sel.isNotEmpty) {
                  _resetSelection();
                  _setAsMetaTitle(sel);
                }
              },
              onDismiss: _dismissSelectionPanel,
            )
          else if (_selectionNotice != null && !_selectionPanelDismissed)
            SelectionNoticeOverlay(
              noticeText: _selectionNotice,
              onTap: () {
                if (_lastSelectedText.isNotEmpty) {
                  TextActionHelper.showSelectionQuickMenu(
                    context,
                    _lastSelectedText,
                    onLisaaKirjanmerkki: () => _addBookmark(
                      selectedText: _lastSelectedText,
                      viewIndex: _selectionView,
                      forcePage: _lastSelectedPdfPage,
                    ),
                    onAsetaMetaotsikoksi: () => _setAsMetaTitle(_lastSelectedText),
                    onLueTasta: () {
                      final selText = _lastSelectedText;
                      final selView = _selectionView;
                      final selPage = _lastSelectedPdfPage;
                      final selChar = _lastSelectedPdfCharStart;
                      final selLen = _lastSelectedPdfRawLen;
                      _resetSelection();
                      _startSpeechFromSelectedText(
                        selText,
                        viewIndex: selView,
                        forcePage: selPage,
                        rawCharStart: selChar,
                        rawFullTextLength: selLen,
                      );
                    },
                  );
                }
              },
            ),

          // In single-view mode show the bottom TTS bar; in split-view each pane renders its own bar
          if (!_isFullScreen && !_splitView)
            _ttsService.buildBottomControlBar(
              onResume: () => _resumeSpeech(1),
              onJumpToWord: () => _jumpToTtsWord(1),
            ),
        ],
      ),
      ),
    ),
  );
}

  Widget _buildPdfView(int viewIndex) {
    final controller = viewIndex == 1 ? _pdfController1 : _pdfController2;
    final textSearcher = viewIndex == 1 ? _textSearcher1 : _textSearcher2;
    final currentPage = viewIndex == 1 ? _currentPage : _currentPage2;
    final viewTts = viewIndex == 1 ? _ttsService : _ttsService2;
    final bool isFocused = !_splitView || _activeView == viewIndex;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setActiveView(viewIndex),
      child: Column(
        children: [
          if (_splitView)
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
                    _setActiveView(viewIndex);
                    _openPdfTableOfContents(viewIndex);
                  },
                ),
                if (_splitView) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _setActiveView(viewIndex),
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
                        'N$viewIndex:$currentPage',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: isFocused ? Colors.white : Colors.black54,
                        ),
                      ),
                    ),
                  ),
                  _buildViewTtsButtons(viewIndex),
                ],
              Expanded(
                child: _totalPages > 1
                    ? Slider(
                        value: currentPage.toDouble().clamp(1.0, _totalPages.toDouble()),
                        min: 1,
                        max: _totalPages.toDouble(),
                        divisions: _totalPages - 1,
                        label: currentPage.toString(),
                        onChangeStart: (_) {
                          _saveOriginToHistory(viewIndex, reason: 'Liukusäädin');
                        },
                        onChanged: (double value) {
                          final int target = value.round().clamp(1, _totalPages);
                          setState(() {
                            if (viewIndex == 1) {
                              _currentPage = target;
                            } else {
                              _currentPage2 = target;
                            }
                          });
                          if (controller.isReady) {
                            controller.goToPage(pageNumber: target, duration: Duration.zero);
                          }
                        },
                      )
                    : Center(
                        child: Text(
                          'Sivu $currentPage / $_totalPages',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
              ),
              _buildJumpHistoryButton(viewIndex),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<ReaderAppearanceSettings>(
            valueListenable: ReaderSettingsService.notifier,
            builder: (_, appearance, _) {
              final viewerWidget = _loadError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: Text(
                          _loadError!,
                          style: TextStyle(color: Colors.red.shade700),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : _localPdfPath == null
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
                          _localPdfPath!,
                          key: ValueKey<String>('pdf_viewer_$viewIndex'),
                          controller: controller,
                          initialPageNumber: viewIndex == 1 ? _currentPage : _currentPage2,
                          params: PdfViewerParams(
                            onInteractionStart: (_) {
                              final double? z =
                                  controller.isReady ? controller.currentZoom : null;
                              final Offset? c =
                                  controller.isReady ? controller.centerPosition : null;
                              if (viewIndex == 1) {
                                _isUserInteracting1 = true;
                                _gestureStartZoom1 = z;
                                _gestureStartCenter1 = c;
                              } else {
                                _isUserInteracting2 = true;
                                _gestureStartZoom2 = z;
                                _gestureStartCenter2 = c;
                              }
                            },
                            onInteractionEnd: (_) {
                              final double? startZoom = viewIndex == 1
                                  ? _gestureStartZoom1
                                  : _gestureStartZoom2;
                              final Offset? startCenter = viewIndex == 1
                                  ? _gestureStartCenter1
                                  : _gestureStartCenter2;
                              if (viewIndex == 1) {
                                _isUserInteracting1 = false;
                                _gestureStartZoom1 = null;
                                _gestureStartCenter1 = null;
                              } else {
                                _isUserInteracting2 = false;
                                _gestureStartZoom2 = null;
                                _gestureStartCenter2 = null;
                              }
                              if (controller.isReady) {
                                controller.invalidate();
                              }
                              if (!controller.isReady) return;

                              final double newZoom = controller.currentZoom;
                              final double? prevSavedZoom =
                                  viewIndex == 1 ? _userTtsZoom1 : _userTtsZoom2;
                              final bool zoomChanged = (startZoom != null &&
                                      (newZoom - startZoom).abs() > 0.01) ||
                                  (startZoom == null &&
                                      prevSavedZoom != null &&
                                      (newZoom - prevSavedZoom).abs() > 0.01);

                              // Compute pan distance in logical viewport pixels so the threshold
                              // behaves identically at all zoom levels.
                              final double panPixels = startCenter != null
                                  ? (controller.centerPosition - startCenter).distance * newZoom
                                  : 0.0;
                              final bool pannedSignificantly = panPixels > 40.0;

                              if (zoomChanged) {
                                // Zooming updates the preferred TTS zoom and keeps line tracking
                                // active on the spoken word (even if one finger lifts slightly late).
                                if (viewIndex == 1) {
                                  _userTtsZoom1 = newZoom;
                                } else {
                                  _userTtsZoom2 = newZoom;
                                }
                                if (viewTts.isPlaying) {
                                  final int visPage = viewIndex == 1 ? _currentPage : _currentPage2;
                                  if (visPage == viewTts.currentPageNumber) {
                                    if (viewIndex == 1) {
                                      _followTtsWord1 = true;
                                    } else {
                                      _followTtsWord2 = true;
                                    }
                                    WidgetsBinding.instance.addPostFrameCallback((_) {
                                      if (mounted && viewTts.isPlaying) {
                                        _centerPdfOnTtsWord(
                                          viewIndex,
                                          force: true,
                                          preserveZoom: newZoom,
                                        );
                                      }
                                    });
                                  }
                                }
                              } else if (pannedSignificantly) {
                                // Deliberate pan/scroll enables free browsing; Icons.my_location
                                // jumps back to the spoken word without losing zoom.
                                if (viewIndex == 1) {
                                  _followTtsWord1 = false;
                                } else {
                                  _followTtsWord2 = false;
                                }
                              }
                            },
                            linkHandlerParams: PdfLinkHandlerParams(
                              onLinkTap: (PdfLink link) {
                                _handlePdfLink(link, viewIndex);
                              },
                            ),
                            onGeneralTap: (context, tapController, details) {
                              if (details.type == PdfViewerGeneralTapType.tap) {
                                if (details.tapOn == PdfViewerPart.selectedText) {
                                  if ((_progressiveResult == null || _selectionPanelDismissed) &&
                                      _lastSelectedText.isNotEmpty) {
                                    _showSelectionNotice(_lastSelectedText, viewIndex: viewIndex);
                                  }
                                  return true;
                                }
                                _handlePdfTextReferenceTap(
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
                              _buildPdfSelectionPaintCallback(viewIndex),
                              _buildTtsWordPaintCallback(viewIndex),
                            ],
                            textSelectionParams: PdfTextSelectionParams(
                              enabled: true,
                              enableSelectionHandles: true,
                              showContextMenuAutomatically: true,
                              onTextSelectionChange: (PdfTextSelection selection) {
                                final text = selection.selectedTextIfLoaded;
                                if (text != null && text.trim().isNotEmpty) {
                                  _showSelectionNotice(text, viewIndex: viewIndex);
                                }
                                selection.getSelectedTextRanges().then((ranges) {
                                  if (!mounted) return;
                                  if (ranges.isNotEmpty) {
                                    _lastSelectedPdfPage = ranges.first.pageNumber;
                                    _lastSelectedPdfCharStart = ranges.first.start;
                                    _lastSelectedPdfRawLen =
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
                              Future<String> getCurrentText() async {
                                if (_progressiveSelector.hasRangeSelection &&
                                    _lastSelectedText.trim().isNotEmpty) {
                                  return _lastSelectedText;
                                }
                                return await params.textSelectionDelegate.getSelectedText();
                              }

                              final buttonItems = <ContextMenuButtonItem>[
                                if (params.textSelectionDelegate.isCopyAllowed)
                                  ContextMenuButtonItem(
                                    type: ContextMenuButtonType.copy,
                                    label: 'Kopioi',
                                    onPressed: () async {
                                      final text = await getCurrentText();
                                      params.dismissContextMenu();
                                      if (!mounted) return;
                                      _resetSelection();
                                      TextActionHelper.copyToClipboard(context, text);
                                    },
                                  ),
                                ContextMenuButtonItem(
                                  label: 'Verkkohaku',
                                  onPressed: () async {
                                    final text = await getCurrentText();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    TextActionHelper.openWebSearch(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Tekoälyhaku',
                                  onPressed: () async {
                                    final text = await getCurrentText();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    TextActionHelper.openAiSearch(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Käännä / Sanakirja',
                                  onPressed: () async {
                                    final text = await getCurrentText();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    TextActionHelper.openTranslateOrDictionary(context, text);
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Lue tästä (TTS)',
                                  onPressed: () async {
                                    final ranges = await params.textSelectionDelegate.getSelectedTextRanges();
                                    final text = await getCurrentText();
                                    final bool hasRange = _progressiveSelector.hasRangeSelection;
                                    final int? selectedPage = hasRange && _lastSelectedPdfPage != null
                                        ? _lastSelectedPdfPage
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageNumber
                                            : (params.a?.page.pageNumber ??
                                                params.b?.page.pageNumber ??
                                                _lastSelectedPdfPage));
                                    final int? selectedCharStart = hasRange && _lastSelectedPdfCharStart != null
                                        ? _lastSelectedPdfCharStart
                                        : (ranges.isNotEmpty
                                            ? ranges.first.start
                                            : (params.a?.index ?? _lastSelectedPdfCharStart));
                                    final int? selectedRawLen = hasRange && _lastSelectedPdfRawLen != null
                                        ? _lastSelectedPdfRawLen
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageText.fullText.length
                                            : (params.a?.page.fullText.length ??
                                                _lastSelectedPdfRawLen));
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    await _startSpeechFromSelectedText(
                                      text,
                                      viewIndex: viewIndex,
                                      forcePage: selectedPage,
                                      rawCharStart: selectedCharStart,
                                      rawFullTextLength: selectedRawLen,
                                    );
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Kirjanmerkki',
                                  onPressed: () async {
                                    final ranges = await params.textSelectionDelegate.getSelectedTextRanges();
                                    final text = await getCurrentText();
                                    final int? selectedPage = (_progressiveSelector.hasRangeSelection &&
                                            _lastSelectedPdfPage != null)
                                        ? _lastSelectedPdfPage
                                        : (ranges.isNotEmpty
                                            ? ranges.first.pageNumber
                                            : (params.a?.page.pageNumber ?? params.b?.page.pageNumber));
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    _addBookmark(
                                      selectedText: text,
                                      viewIndex: viewIndex,
                                      forcePage: selectedPage,
                                    );
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Metaotsikkoon',
                                  onPressed: () async {
                                    final text = await getCurrentText();
                                    params.dismissContextMenu();
                                    if (!mounted) return;
                                    _resetSelection();
                                    _setAsMetaTitle(text);
                                  },
                                ),
                              ];

                              // When tapping an already selected word (anchorB == null),
                              // compute anchors from the word's top and bottom edges just like the
                              // original selection so the context menu does not overlap the word.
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
                                  _totalPages = document.pages.length;
                                });
                                final int pageCount = document.pages.length;
                                final double initialProgress = pageCount > 0
                                    ? (((_currentPage - 1).clamp(0, pageCount)) / pageCount).clamp(0.0, 1.0)
                                    : 0.0;
                                IndexedBookScanner.updateReadingProgress(
                                  widget.tiedostoPolku,
                                  yhteensaSivuja: pageCount,
                                  edistymisSuhde: initialProgress,
                                );
                                if (viewIndex == 1 && !_ttsStateRestored && !_ttsService.isSpeechActive) {
                                  _restoreSpeechStateIfPresent(viewIndex: 1);
                                } else if (viewIndex == 2) {
                                  if (_currentPage2 > 1 && readyController.pageNumber != _currentPage2) {
                                    readyController.goToPage(
                                      pageNumber: _currentPage2.clamp(1, pageCount),
                                      duration: Duration.zero,
                                    );
                                  }
                                  if (!_ttsStateRestored2 && !_ttsService2.isSpeechActive) {
                                    _restoreSpeechStateIfPresent(viewIndex: 2);
                                  }
                                }
                              }
                            },
                            onPageChanged: (int? pageNumber) async {
                              if (pageNumber == null) return;
                              setState(() {
                                if (viewIndex == 1) {
                                  _currentPage = pageNumber;
                                } else {
                                  _currentPage2 = pageNumber;
                                }
                              });
                              if (viewIndex == 1) {
                                // Update reading position in RAM without writing to disk
                                ReadingPositionService.updatePositionInMemory(
                                  bookPath: widget.tiedostoPolku,
                                  pageNumber: pageNumber,
                                  isPdf: true,
                                );
                              }
                            },
                          ),
                        );

              final themedViewer = ReaderSettingsService.applyPdfTheme(
                mode: appearance.themeMode,
                child: viewerWidget,
              );
              // Keep the Stack structure constant so toggling split-view never
              // unmounts and recreates view 1's PdfViewer instance.
              // The floating TTS control bar shows at the bottom of the focused pane in split-view.
              return Stack(
                children: [
                  Positioned.fill(child: themedViewer),
                  if (_isFullScreen && viewIndex == 1)
                    Positioned(
                      top: 6,
                      right: 10,
                      child: Material(
                        color: Colors.black.withValues(alpha: 0.42),
                        borderRadius: BorderRadius.circular(16),
                        elevation: 2,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: _toggleFullScreen,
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
                  if (!_isFullScreen && _splitView && isFocused)
                    viewTts.buildBottomControlBar(
                      compact: true,
                      viewLabel: 'N$viewIndex',
                      onResume: () => _resumeSpeech(viewIndex),
                      onJumpToWord: () => _jumpToTtsWord(viewIndex),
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
