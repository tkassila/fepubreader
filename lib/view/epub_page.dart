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

class EpubReaderPage extends StatefulWidget {
  final String tiedostoPolku;
  final int aloitusSivu; 
  final double aloitusScrollRatio;

  const EpubReaderPage({
    super.key,
    required this.tiedostoPolku,
    required this.aloitusSivu,
    this.aloitusScrollRatio = 0.0,
  });

  @override
  State<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends State<EpubReaderPage> with WidgetsBindingObserver {
  late PageController _pageController;
  late PageController _pageController2;
  EpubBook? _book;
  List<EpubChapter> _chapters = [];
  bool _isLoading = true;
  int _currentPage = 1;
  int _currentPage2 = 1;
  bool _dualPane = false;
  bool _pane2Initialized = false;
  int _activePane = 1;
  int _selectionPane = 1;
  double _fontSize = 18.0;
  bool _isFullscreen = false;

  void _toggleFullscreen() {
    setState(() {
      _isFullscreen = !_isFullscreen;
    });
  }

  int get _targetPane => _dualPane ? _activePane : 1;
  BookTtsService get _activeTts => _targetPane == 2 ? _ttsService2 : _ttsService;

  void _setActivePane(int viewIndex) {
    final target = _dualPane ? viewIndex : 1;
    if (_activePane != target && mounted) {
      setState(() {
        _activePane = target;
      });
    }
  }
  String _selectedEpubText = '';
  String _lastNonEmptyEpubSelection = '';
  String? _updatedTitle;
  double _lastScrollRatio = 0.0;
  bool _initialPositionRestored = false;

  // Search-related state
  bool _showSearch = false;
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _searchResults = []; 
  int _currentSearchIndex = -1;
  String _searchQuery = "";
  
  // Separate scroll controllers for panes 1 and 2 (prevents ScrollController collisions in split screen)
  final Map<int, ScrollController> _scrollControllersView1 = {};
  final Map<int, ScrollController> _scrollControllersView2 = {};

  // Cache for processed HTML, preview text, and images (prevents UI thread jank)
  final Map<int, String> _chapterHtmlCache = {};
  final Map<int, String> _chapterPreviewCache = {};
  final Map<int, bool> _chapterHasImageCache = {};
  final Map<String, String> _imageBase64Cache = {};

  // Progressive text selection, 5s selection notice, and sentence controls
  ProgressiveSelectionResult? _progressiveResult;
  String? _selectionNotice;
  bool _selectionPanelDismissed = false;
  Timer? _selectionTimer;
  final ProgressiveTextSelector _progressiveSelector = ProgressiveTextSelector();
  final Map<int, TextSelectionScope> _chapterScopes = {};
  String _lastSelectedText = '';

  // Separate TTS services for panes 1 and 2 (each with its own position, highlight, and controller)
  late final BookTtsService _ttsService;
  late final BookTtsService _ttsService2;
  final GlobalKey _ttsAnchorKey1 = GlobalKey();
  final GlobalKey _ttsAnchorKey2 = GlobalKey();
  bool _isUserScrolling1 = false;
  bool _isUserScrolling2 = false;
  bool _followTtsWord1 = true;
  bool _followTtsWord2 = true;
  int _lastEpubMatchPlainOffset1 = -1;
  int _lastEpubMatchPlainOffset2 = -1;
  int _lastEpubMatchPage1 = -1;
  int _lastEpubMatchPage2 = -1;

  // Jump origin history separately for panes 1 and 2 (last 10 origins per pane)
  final JumpHistoryManager _jumpHistory1 = JumpHistoryManager(maxEntries: 10);
  final JumpHistoryManager _jumpHistory2 = JumpHistoryManager(maxEntries: 10);

  // Saved highlights and notes for this book
  List<BookBookmark> _savedBookmarks = [];

  // Per-chapter word counts for cumulative reading progress calculation (chapter 1 -> current position)
  List<int> _chapterWordCounts = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReaderSettingsService.loadSettings();
    _currentPage = widget.aloitusSivu;
    _currentPage2 = widget.aloitusSivu;
    _lastScrollRatio = widget.aloitusScrollRatio;

    // Initialize separate TTS services for panes 1 and 2
    _ttsService = _createEpubTtsInstance(viewIndex: 1, storageKeySuffix: '');
    _ttsService2 = _createEpubTtsInstance(viewIndex: 2, storageKeySuffix: 'view2');

    ReadingPositionService.updatePositionInMemory(
      bookPath: widget.tiedostoPolku,
      pageNumber: _currentPage,
      scrollOffsetRatio: _lastScrollRatio,
      isPdf: false,
    );

    _pageController = PageController(initialPage: widget.aloitusSivu - 1);
    _pageController2 = PageController(initialPage: widget.aloitusSivu - 1);
    _loadEpubContent();
  }

  /// Scrolls the EPUB chapter precisely to the spoken word anchor ([Scrollable.ensureVisible])
  /// at any font size/zoom level; falls back to proportional estimate [fallbackRatio] if the
  /// anchor has not been laid out yet.
  void _scrollTtsWordToCenter(
    int viewIndex, {
    double? fallbackRatio,
    bool pakota = false,
  }) {
    final bool isScrolling = viewIndex == 1 ? _isUserScrolling1 : _isUserScrolling2;
    final bool isFollowing = viewIndex == 1 ? _followTtsWord1 : _followTtsWord2;
    if ((isScrolling || !isFollowing) && !pakota) return;

    // Scroll the EPUB chapter so the spoken word anchor stays visible and at least
    // 2 lines above the floating black TTS control bar when it is shown.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tts = viewIndex == 1 ? _ttsService : _ttsService2;
      if (!tts.isSpeechActive) return;

      final int visPage = viewIndex == 1 ? _currentPage : _currentPage2;
      final int ttsPage = tts.currentPageNumber > 0 ? tts.currentPageNumber : visPage;
      if (!pakota && visPage != ttsPage) return;

      final bool showBarForPane = !_isFullscreen &&
          tts.isSpeechActive &&
          (!_dualPane || _activePane == viewIndex);
      final double lineHeightPx = _fontSize * ReaderSettingsService.notifier.value.lineHeight;
      final double minClearance = showBarForPane
          ? BookTtsService.floatingBarBottomInset(compact: _dualPane) + (2.0 * lineHeightPx)
          : 0.0;

      final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
      final sc = (ttsPage - 1 >= 0 && ttsPage - 1 < _chapters.length)
          ? ctrlMap[ttsPage - 1]
          : null;

      final anchorKey = viewIndex == 1 ? _ttsAnchorKey1 : _ttsAnchorKey2;
      final anchorCtx = anchorKey.currentContext;
      if (anchorCtx != null) {
        if (showBarForPane && sc != null && sc.hasClients) {
          final anchorBox = anchorCtx.findRenderObject() as RenderBox?;
          final viewportBox = sc.position.context.storageContext.findRenderObject() as RenderBox?;
          if (anchorBox != null &&
              viewportBox != null &&
              anchorBox.hasSize &&
              viewportBox.hasSize) {
            final double vpHeight = viewportBox.size.height;
            final double anchorTopInVp =
                anchorBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
            final double anchorBottomInVp = anchorTopInVp +
                (anchorBox.size.height > lineHeightPx ? anchorBox.size.height : lineHeightPx);
            final double maxAllowedBottom = vpHeight - minClearance;

            if (anchorBottomInVp > maxAllowedBottom) {
              final double delta = anchorBottomInVp - maxAllowedBottom;
              // Add a small extra buffer so the line is comfortably above the 2-line floor.
              final double targetOffset =
                  (sc.offset + delta + (lineHeightPx * 0.5)).clamp(0.0, sc.position.maxScrollExtent);
              if ((targetOffset - sc.offset).abs() > 2.0) {
                sc.animateTo(
                  targetOffset,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              }
              return;
            }
            if (!pakota && anchorTopInVp >= 16.0) {
              return;
            }
          }
        }
        Scrollable.ensureVisible(
          anchorCtx,
          alignment: showBarForPane ? 0.35 : 0.45,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        return;
      }

      final double ratio = fallbackRatio ?? tts.currentProgressRatio;
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        final double kokoKorkeus = sc.position.maxScrollExtent + sc.position.viewportDimension;
        final double sananSijainti = kokoKorkeus * ratio;
        final double desiredTop = showBarForPane
            ? ((sc.position.viewportDimension - minClearance) * 0.5)
                .clamp(24.0, sc.position.viewportDimension * 0.5)
            : (sc.position.viewportDimension / 2.0);
        final double target =
            (sananSijainti - desiredTop).clamp(0.0, sc.position.maxScrollExtent);
        if (pakota || (target - sc.offset).abs() > 20) {
          sc.animateTo(
            target,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        }
      }
    });
  }

  BookTtsService _createEpubTtsInstance({
    required int viewIndex,
    required String storageKeySuffix,
  }) {
    return BookTtsService(
      storageKeySuffix: storageKeySuffix,
      onProgressRatio: (ratio, word) {
        _scrollTtsWordToCenter(viewIndex, fallbackRatio: ratio);
      },
      onPageFinished: () {
        if (!mounted) return;
        final tts = viewIndex == 1 ? _ttsService : _ttsService2;
        final int curSivu = tts.currentPageNumber > 0
            ? tts.currentPageNumber
            : (viewIndex == 1 ? _currentPage : _currentPage2);
        final PageController pageCtrl = viewIndex == 1 ? _pageController : _pageController2;
        int seuraavaSivu = curSivu + 1;
        int ohitetut = 0;
        while (seuraavaSivu <= _chapters.length && ohitetut < 5) {
          final html = _chapters[seuraavaSivu - 1].htmlContent ?? '';
          if (BookTtsService.prepareHtmlForSpeech(html).isNotEmpty) {
            break;
          }
          seuraavaSivu++;
          ohitetut++;
        }
        if (seuraavaSivu <= _chapters.length) {
          setState(() {
            if (viewIndex == 1) {
              _currentPage = seuraavaSivu;
              _lastScrollRatio = 0.0;
              _lastEpubMatchPlainOffset1 = -1;
              _lastEpubMatchPage1 = seuraavaSivu;
            } else {
              _currentPage2 = seuraavaSivu;
              _lastEpubMatchPlainOffset2 = -1;
              _lastEpubMatchPage2 = seuraavaSivu;
            }
          });
          // Reset the new chapter scroll position to the top before switching pages and starting speech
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
          // Start speech for the next chapter immediately without waiting for the animation,
          // so TTS continues seamlessly even when the screen is off.
          _startSpeechFromCurrentPage(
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
              onPressed: () => BookTtsService.openTtsVoiceInstall(context: context),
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

  /// Saves the book reading position and TTS speech states for both panes to disk.
  void _saveReadingPositionAndTtsState() {
    final bool ttsAktiivinen = _ttsService.isSpeechActive;
    final int tallennettavaSivu =
        (ttsAktiivinen && _ttsService.currentPageNumber > 0)
            ? _ttsService.currentPageNumber
            : _currentPage;
    final double tallennettavaRatio = ttsAktiivinen
        ? _ttsService.currentProgressRatio
        : _lastScrollRatio;

    _ttsService.saveState();
    if (_ttsService2.isSpeechActive) {
      _ttsService2.saveState();
    }
    ReadingPositionService.saveToDisk(
      bookPath: widget.tiedostoPolku,
      pageNumber: tallennettavaSivu,
      scrollOffsetRatio: tallennettavaRatio,
      isPdf: false,
    );
    if (_chapterWordCounts.isNotEmpty) {
      final edistyminen = BookNavigationHelper.computeCumulativeReadingProgress(
        kappaleSanamaarat: _chapterWordCounts,
        nykyinenSivu: tallennettavaSivu,
        nykyinenSivuSuhde: tallennettavaRatio,
      );
      IndexedBookScanner.updateReadingProgress(
        widget.tiedostoPolku,
        yhteensaSivuja: _chapters.length,
        edistymisSuhde: edistyminen.progressRatio,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _saveReadingPositionAndTtsState();
      IndexedBookScanner.exportReadBooksJson();
    } else if (state == AppLifecycleState.resumed) {
      // Refresh the voice cache so voices downloaded in Android TTS settings
      // become available immediately without restarting the app.
      BookTtsService.clearVoiceCache();
      _ttsService.clearMissingLanguageAlerts();
      _ttsService2.clearMissingLanguageAlerts();
      for (final viewIdx in [1, if (_dualPane) 2]) {
        final tts = viewIdx == 1 ? _ttsService : _ttsService2;
        if (tts.isSpeechActive &&
            tts.currentPageNumber >= 1 &&
            tts.currentPageNumber <= _chapters.length) {
          final pageCtrl = viewIdx == 1 ? _pageController : _pageController2;
          if (pageCtrl.hasClients && pageCtrl.page?.round() != tts.currentPageNumber - 1) {
            pageCtrl.jumpToPage(tts.currentPageNumber - 1);
          }
          _scrollTtsWordToCenter(viewIdx, fallbackRatio: tts.currentProgressRatio, pakota: true);
        }
      }
    }
  }

  Future<void> _loadEpubContent() async {
    try {
      final tavut = await BookStorageService.instance.readBytes(widget.tiedostoPolku);
      final epubKirja = await EpubReader.readBook(tavut);
      final ladatutKappaleet = _flattenChapters(epubKirja.chapters);
      final merkit = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
      final sanamaarat = ladatutKappaleet
          .map((k) => BookNavigationHelper.countHtmlWords(k.htmlContent))
          .toList();

      // Load saved reading position and any saved TTS speech state
      final pos = await ReadingPositionService.getPosition(
        widget.tiedostoPolku,
        oletusSivu: widget.aloitusSivu,
        oletusScrollRatio: widget.aloitusScrollRatio,
      );
      final ttsState = await BookTtsService.loadSavedState(widget.tiedostoPolku);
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
        final text = BookTtsService.prepareHtmlForSpeech(html);
        if (text.isNotEmpty) {
          // Resume TTS playback automatically after both playing and paused states
          final restored = _ttsService.applyRestoredState(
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
            palautettavaTtsOffset = BookTtsService.findPausedWordStart(text, restored.start);
          }
        }
      }

      if (tavoiteSivu > ladatutKappaleet.length) tavoiteSivu = ladatutKappaleet.length;
      if (tavoiteSivu < 1) tavoiteSivu = 1;

      // If PageView is not attached yet, initialize PageControllers directly at the target page
      if (tavoiteSivu != widget.aloitusSivu && !_pageController.hasClients) {
        _pageController.dispose();
        _pageController2.dispose();
        _pageController = PageController(initialPage: tavoiteSivu - 1);
        _pageController2 = PageController(initialPage: tavoiteSivu - 1);
      }

      setState(() {
        _book = epubKirja;
        _chapters = ladatutKappaleet;
        _chapterWordCounts = sanamaarat;
        _savedBookmarks = merkit;
        _isLoading = false;
        _currentPage = tavoiteSivu;
        _currentPage2 = tavoiteSivu;
        _lastScrollRatio = tavoiteScrollRatio;
      });

      // Save cumulative reading progress (chapter 1 -> current position) to the index
      final alkuEdistyminen = BookNavigationHelper.computeCumulativeReadingProgress(
        kappaleSanamaarat: sanamaarat,
        nykyinenSivu: tavoiteSivu,
        nykyinenSivuSuhde: tavoiteScrollRatio,
      );
      IndexedBookScanner.updateReadingProgress(
        widget.tiedostoPolku,
        yhteensaSivuja: ladatutKappaleet.length,
        edistymisSuhde: alkuEdistyminen.progressRatio,
      );

      // Ensure the reading position is updated in memory
      ReadingPositionService.updatePositionInMemory(
        bookPath: widget.tiedostoPolku,
        pageNumber: tavoiteSivu,
        scrollOffsetRatio: tavoiteScrollRatio,
        isPdf: false,
      );

      // Jump to the target page, center the TTS word/position, and start TTS playback
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pageController.hasClients && _pageController.page?.round() != (tavoiteSivu - 1)) {
          _pageController.jumpToPage(tavoiteSivu - 1);
        }

        if (keskitaTtsSana) {
          _initialPositionRestored = true;
          _restoreScrollPosition(tavoiteSivu, tavoiteScrollRatio, keskitetty: true);
        } else if (!_initialPositionRestored && tavoiteScrollRatio > 0.0) {
          _initialPositionRestored = true;
          _restoreScrollPosition(tavoiteSivu, tavoiteScrollRatio);
        }

        if (aloitaTtsAutomaattisesti && _ttsService.isPlaying && palautettavaTtsTeksti.isNotEmpty) {
          _ttsService.startOrResumeSpeech(
            teksti: palautettavaTtsTeksti,
            bookPath: widget.tiedostoPolku,
            pageNumber: tavoiteSivu,
            aloitusOffset: palautettavaTtsOffset,
          );
        }
      });
    } catch (e) {
      debugPrint("Error loading EPUB: $e");
    }
  }

  void _restoreScrollPosition(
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
        _restoreScrollPosition(sivu, ratio, keskitetty: keskitetty, yritykset: yritykset + 1);
      });
    }
  }

  List<EpubChapter> _flattenChapters(List<EpubChapter> chapters) {
    List<EpubChapter> all = [];
    for (var chapter in chapters) {
      all.add(chapter);
      if (chapter.subChapters.isNotEmpty) {
        all.addAll(_flattenChapters(chapter.subChapters));
      }
    }
    return all;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Save speech states and reading position to disk before disposing TTS instances
    _saveReadingPositionAndTtsState();
    _ttsService.dispose();
    _ttsService2.dispose();
    _selectionTimer?.cancel();
    _searchController.dispose();
    _pageController.dispose();
    _pageController2.dispose();
    for (var c in _scrollControllersView1.values) {
      c.dispose();
    }
    for (var c in _scrollControllersView2.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _startSelectionTimer() {
    // Selection panel stays visible until the user chooses an action or dismisses the selection.
    _selectionTimer?.cancel();
  }

  void _dismissSelectionPanel() {
    _selectionTimer?.cancel();
    setState(() {
      _selectionPanelDismissed = true;
    });
  }

  void _clearSelection() {
    _selectionTimer?.cancel();
    _progressiveSelector.reset();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _progressiveResult = null;
      _selectionNotice = null;
      _selectionPanelDismissed = false;
      _lastSelectedText = '';
    });
  }

  void _showSelectionNotice(String teksti, {int? viewIndex, int? chapterIndex}) {
    final clean = teksti.trim();
    if (clean.isEmpty) return;
    final int kohde = viewIndex ?? _targetPane;
    final int chIdx = chapterIndex ?? ((kohde == 1 ? _currentPage : _currentPage2) - 1);
    _lastSelectedText = clean;

    ProgressiveSelectionResult? rangeRes;
    if (chIdx >= 0 && chIdx < _chapters.length) {
      final plainText = BookTtsService.prepareHtmlForSpeech(
        _chapters[chIdx].htmlContent ?? '',
      );
      rangeRes = _progressiveSelector.initFromSelection(
        fullText: plainText,
        selectedText: clean,
      );
    }

    final ilmoitus = rangeRes?.noticeText ?? ProgressiveTextSelector.buildNoticeText(clean);
    final words = clean.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    setState(() {
      _selectionPane = kohde;
      if (_dualPane) _activePane = kohde;
      _selectionNotice = ilmoitus;
      _selectionPanelDismissed = false;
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
    _startSelectionTimer();
  }

  void _handleDoubleTap(int chapterIndex, Offset localOffset, {int viewIndex = 1}) {
    if (chapterIndex < 0 || chapterIndex >= _chapters.length) return;
    final rawHtml = _chapters[chapterIndex].htmlContent ?? '';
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
      _selectionPane = viewIndex;
      if (_dualPane) _activePane = viewIndex;
      _progressiveResult = result;
      _selectedEpubText = result.selectedText;
      _lastSelectedText = result.selectedText;
      _selectionNotice = result.noticeText;
      _selectionPanelDismissed = false;
    });
    _startSelectionTimer();
  }

  void _updateProgressiveResult(ProgressiveSelectionResult? result) {
    if (result == null) return;
    setState(() {
      _progressiveResult = result;
      _selectedEpubText = result.selectedText;
      _lastSelectedText = result.selectedText;
      _selectionNotice = result.noticeText;
      _selectionPanelDismissed = false;
    });
    _startSelectionTimer();
  }

  void _expandSelection() {
    if (_progressiveSelector.hasRangeSelection) {
      _updateProgressiveResult(_progressiveSelector.expandSelection());
      return;
    }
    final chapterIndex = (_selectionPane == 1 ? _currentPage : _currentPage2) - 1;
    final scope = _chapterScopes[chapterIndex];
    if (scope == null) return;
    _updateProgressiveResult(_progressiveSelector.expand(scope: scope));
  }

  void _shrinkSelection() {
    if (_progressiveSelector.hasRangeSelection) {
      _updateProgressiveResult(_progressiveSelector.shrinkSelection());
      return;
    }
    final chapterIndex = (_selectionPane == 1 ? _currentPage : _currentPage2) - 1;
    final scope = _chapterScopes[chapterIndex];
    if (scope == null) return;
    _updateProgressiveResult(_progressiveSelector.shrink(scope: scope));
  }

  void _shiftSelectionLeft() {
    if (_progressiveSelector.hasRangeSelection) {
      _updateProgressiveResult(_progressiveSelector.shiftSelectionLeft());
    }
  }

  void _shiftSelectionRight() {
    if (_progressiveSelector.hasRangeSelection) {
      _updateProgressiveResult(_progressiveSelector.shiftSelectionRight());
    }
  }

  void _changeSelectionUnit(SelectionUnit unit) {
    if (_progressiveSelector.hasRangeSelection) {
      _updateProgressiveResult(_progressiveSelector.setSelectionUnit(unit));
    }
  }

  /// Safely replaces matches only inside HTML text nodes (outside tags).
  /// Prevents expensive regex backtracking that could freeze the UI.
  String _replaceInTextNodesOnly(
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

  String _highlightSelectedRange(String html, String selectedText) {
    final trimmed = selectedText.trim();
    if (trimmed.length < 3) return html;
    final searchPart = trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;

    return _replaceInTextNodesOnly(
      html,
      searchPart,
      vainEnsimmainen: true,
      replacer: (match, _) =>
          '<mark style="background-color: #bfdbfe; color: #1e3a8a; border-radius: 4px; padding: 2px 4px; border-left: 3px solid #2563eb; border-right: 3px solid #2563eb; font-weight: 500;"><span style="color: #2563eb; font-weight: bold;">◀ </span>${match.group(0)}<span style="color: #2563eb; font-weight: bold;"> ▶</span></mark>',
    );
  }

  Future<void> _loadSavedBookmarks() async {
    final merkit = await BookmarkService.haeKirjanmerkit(widget.tiedostoPolku);
    if (mounted) {
      setState(() {
        _savedBookmarks = merkit;
      });
    }
  }

  /// Highlights persistent user-saved highlights inside the chapter HTML text.
  String _highlightSavedHighlights(String html, int sivuNumero) {
    final sivunKorostukset = _savedBookmarks
        .where((m) => m.pageNumber == sivuNumero && m.isHighlight)
        .toList();
    if (sivunKorostukset.isEmpty) return html;

    String result = html;
    for (final m in sivunKorostukset) {
      final trimmed = m.selectedText.trim();
      if (trimmed.length < 3) continue;
      final searchPart = trimmed.length > 90 ? trimmed.substring(0, 90) : trimmed;
      final bgHex = m.colorHex.isNotEmpty ? m.colorHex : '#FDE047';
      result = _replaceInTextNodesOnly(
        result,
        searchPart,
        vainEnsimmainen: true,
        replacer: (match, _) =>
            '<mark style="background-color: $bgHex; color: #111827; border-radius: 3px; padding: 1px 2px;">${match.group(0)}</mark>',
      );
    }
    return result;
  }

  Future<void> _addBookmark({String? valittuTeksti, int? viewIndex}) async {
    final int kohde = viewIndex ?? _targetPane;
    final sivu = kohde == 1 ? _currentPage : _currentPage2;
    final ctrlMap = kohde == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final scrollCtrl = ctrlMap[sivu - 1];
    double scrollRatio = 0.0;
    if (scrollCtrl != null && scrollCtrl.hasClients && scrollCtrl.position.maxScrollExtent > 0) {
      scrollRatio = (scrollCtrl.offset / scrollCtrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }

    final draft = await BookmarkService.promptBookmarkDetails(
      context,
      valittuTeksti: valittuTeksti,
      sivuNumero: sivu,
    );
    if (!mounted || draft == null) return;

    await BookmarkService.addBookmark(
      bookPath: widget.tiedostoPolku,
      title: draft.title,
      pageNumber: sivu,
      scrollOffsetRatio: scrollRatio,
      selectedText: valittuTeksti ?? '',
      note: draft.note,
      colorHex: draft.colorHex,
    );
    await _loadSavedBookmarks();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Tallennettu "${draft.title}" sivulle $sivu!'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  /// Sets the selected text as the book title (meta title) and re-sorts the bookshelf
  Future<void> _setAsMetaTitle(String valittuTeksti) async {
    final clean = valittuTeksti.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return;

    final onnistui = await IndexedBookScanner.updateBookTitle(widget.tiedostoPolku, clean);
    if (!mounted) return;

    if (onnistui) {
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
    final sivu = _currentPage;
    final scrollCtrl = _scrollControllersView1[sivu - 1];
    double scrollRatio = 0.0;
    if (scrollCtrl != null && scrollCtrl.hasClients && scrollCtrl.position.maxScrollExtent > 0) {
      scrollRatio = (scrollCtrl.offset / scrollCtrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }

    await BookmarkService.openBookmarksSheet(
      context,
      bookPath: widget.tiedostoPolku,
      bookTitle: _updatedTitle ?? _book?.title ?? '',
      nykyinenSivu: sivu,
      nykyinenScrollRatio: scrollRatio,
      onMuuttunut: _loadSavedBookmarks,
      onSiirryKohtaan: (BookBookmark bookmark) {
        final chapterIndex = bookmark.pageNumber - 1;
        if (chapterIndex >= 0 && chapterIndex < _chapters.length) {
          _saveJumpOrigin(1, syy: 'Kirjanmerkki');
          _pageController.jumpToPage(chapterIndex);
          if (_dualPane) {
            _saveJumpOrigin(2, syy: 'Kirjanmerkki');
            _pageController2.jumpToPage(chapterIndex);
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
            _showSelectionNotice(bookmark.selectedText);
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
        await _addBookmark();
      },
    );
  }

  Future<void> _openVoiceSearch() async {
    final teksti = await VoiceService.listenForSpeech(context);
    if (!mounted || teksti == null || teksti.trim().isEmpty) return;
    final clean = teksti.trim();
    setState(() {
      _searchController.text = clean;
    });
    _performSearch(clean);
  }

  void _performSearch(String query) {
    if (query.isEmpty || query.length < 3) return;
    
    List<Map<String, dynamic>> tulokset = [];
    for (int i = 0; i < _chapters.length; i++) {
      String content = _chapters[i].htmlContent ?? "";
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
      _searchResults = tulokset;
      _searchQuery = query;
      if (tulokset.isNotEmpty) {
        _currentSearchIndex = 0;
        _jumpToSearchMatch(0);
      } else {
        _currentSearchIndex = -1;
      }
    });
  }

  void _jumpToSearchMatch(int suunta) {
    if (_searchResults.isEmpty) return;
    
    int uusiIndeksi = _currentSearchIndex + suunta;
    if (uusiIndeksi < 0) uusiIndeksi = _searchResults.length - 1;
    if (uusiIndeksi >= _searchResults.length) uusiIndeksi = 0;

    setState(() {
      _currentSearchIndex = uusiIndeksi;
    });

    final osuma = _searchResults[uusiIndeksi];
    int tavoiteKappale = osuma['chapter'];

    if (_pageController.page?.round() != tavoiteKappale) {
      _saveJumpOrigin(1, syy: 'Tekstihaku');
      _pageController.jumpToPage(tavoiteKappale);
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

  void _toggleDualPane(bool? arvo) {
    final uusi = arvo ?? false;
    if (uusi == _dualPane) return;
    if (!uusi && _ttsService2.isPlaying) {
      _ttsService2.pause();
    }
    PageController? vanhaOhjain2;
    setState(() {
      _dualPane = uusi;
      if (_dualPane) {
        if (!_pane2Initialized) {
          _currentPage2 = _currentPage;
          _pane2Initialized = true;
        }
        vanhaOhjain2 = _pageController2;
        _pageController2 = PageController(
          initialPage: (_currentPage2 - 1).clamp(0, _chapters.isEmpty ? 0 : _chapters.length - 1),
        );
      } else {
        _activePane = 1;
        _selectionPane = 1;
      }
    });
    if (vanhaOhjain2 != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        vanhaOhjain2?.dispose();
      });
    }
    if (uusi) {
      _restorePane2TtsIfAvailable();
    }
  }

  Future<void> _restorePane2TtsIfAvailable() async {
    if (_chapters.isEmpty || _ttsService2.isSpeechActive) return;
    final ttsState = await BookTtsService.loadSavedState(
      widget.tiedostoPolku,
      suffix: 'view2',
    );
    if (ttsState == null || !mounted || !_dualPane) return;

    final int savedPage = (ttsState['page'] as int? ?? _currentPage2)
        .clamp(1, _chapters.length);
    final int savedOffset = ttsState['offset'] as int? ?? 0;
    final String savedWord = ttsState['word'] as String? ?? '';
    final String savedLang = ttsState['lang'] as String? ?? 'auto';

    final html = _chapters[savedPage - 1].htmlContent ?? '';
    final text = BookTtsService.prepareHtmlForSpeech(html);
    if (text.isEmpty) return;

    final restored = _ttsService2.applyRestoredState(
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
      _currentPage2 = savedPage;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pageController2.hasClients && _pageController2.page?.round() != (savedPage - 1)) {
        _pageController2.jumpToPage(savedPage - 1);
      }
      if (restored.ratio > 0.0) {
        _scrollPaneToRatio(2, savedPage - 1, restored.ratio);
      }
    });
  }

  /// Builds the per-pane (1 or 2) TTS Play/Pause and Stop button pair for split-screen mode.
  Widget _buildPaneTtsButtons(int viewIndex, Color textColor) {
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
                _setActivePane(viewIndex);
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

  /// Saves the current page of the given pane (1 or 2) as a jump origin in that pane's
  /// last-10 origin history before jumping.
  void _saveJumpOrigin(int viewIndex, {String syy = ''}) {
    final int sivu = viewIndex == 1 ? _currentPage : _currentPage2;
    final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;
    final ctrl = ctrlMap[sivu - 1];
    double ratio = 0.0;
    if (ctrl != null && ctrl.hasClients && ctrl.position.maxScrollExtent > 0) {
      ratio = (ctrl.offset / ctrl.position.maxScrollExtent).clamp(0.0, 1.0);
    }
    final manager = viewIndex == 1 ? _jumpHistory1 : _jumpHistory2;
    manager.addOrigin(
      pageNumber: sivu,
      scrollOffsetRatio: ratio,
      reason: syy,
    );
  }

  /// Starts TTS playback directly from the selected text in the given or current chapter ("Read from here").
  void _startSpeechFromSelectedText(
    String valittuTeksti, {
    int viewIndex = 1,
    int? pakotaSivu,
  }) {
    _setActivePane(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int sivu = pakotaSivu ?? _resolveVisibleEpubPage(viewIndex);
    if (_chapters.isEmpty || sivu < 1 || sivu > _chapters.length) return;
    if (viewIndex == 1) {
      if (_currentPage != sivu && mounted) {
        setState(() => _currentPage = sivu);
      }
      _lastEpubMatchPlainOffset1 = -1;
      _lastEpubMatchPage1 = sivu;
    } else {
      if (_currentPage2 != sivu && mounted) {
        setState(() => _currentPage2 = sivu);
      }
      _lastEpubMatchPlainOffset2 = -1;
      _lastEpubMatchPage2 = sivu;
    }
    final html = _chapters[sivu - 1].htmlContent ?? '';
    final text = BookTtsService.prepareHtmlForSpeech(html);
    if (text.isEmpty) return;
    double vihje = 0.0;
    if (viewIndex == 1) {
      final sc = _scrollControllersView1[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        vihje = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      } else {
        vihje = _lastScrollRatio;
      }
    } else {
      final sc = _scrollControllersView2[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        vihje = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      }
    }
    final offset = BookTtsService.findSelectedTextOffset(
      text,
      valittuTeksti,
      vihjeRatio: vihje,
    );
    tts.startOrResumeSpeech(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: offset,
    );
  }

  /// Returns the live 1-based page number of pane 1 or 2 from its PageController.
  int _resolveVisibleEpubPage(int viewIndex) {
    final pc = viewIndex == 1 ? _pageController : _pageController2;
    if (pc.hasClients && pc.page != null && _chapters.isNotEmpty) {
      return (pc.page!.round() + 1).clamp(1, _chapters.length);
    }
    return viewIndex == 1 ? _currentPage : _currentPage2;
  }

  /// Computes cumulative reading progress chapter by chapter from the start of the book to the current position.
  ({
    double progressRatio,
    int readWords,
    int totalWords,
    int readMinutes,
    int remainingMinutes,
    int currentChapterRemainingMinutes,
  }) _computeCumulativeProgress(int viewIndex) {
    final int sivu = viewIndex == 1 ? _currentPage : _currentPage2;
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    double ratio = 0.0;
    if (tts.isSpeechActive && tts.currentPageNumber == sivu) {
      ratio = tts.currentProgressRatio;
    } else if (viewIndex == 1) {
      ratio = _lastScrollRatio;
    } else {
      final sc = _scrollControllersView2[sivu - 1];
      if (sc != null && sc.hasClients && sc.position.maxScrollExtent > 0) {
        ratio = (sc.offset / sc.position.maxScrollExtent).clamp(0.0, 1.0);
      }
    }
    return BookNavigationHelper.computeCumulativeReadingProgress(
      kappaleSanamaarat: _chapterWordCounts,
      nykyinenSivu: sivu,
      nykyinenSivuSuhde: ratio,
    );
  }

  String _getChapterPreview(int chapterIndex) {
    return _chapterPreviewCache.putIfAbsent(chapterIndex, () {
      if (chapterIndex < 0 || chapterIndex >= _chapters.length) return '';
      return TocPageThumbnailStrip.tiivistaHtmlEsikatseluksi(_chapters[chapterIndex].htmlContent);
    });
  }

  bool _chapterHasImage(int chapterIndex) {
    return _chapterHasImageCache.putIfAbsent(chapterIndex, () {
      if (chapterIndex < 0 || chapterIndex >= _chapters.length) return false;
      final html = _chapters[chapterIndex].htmlContent ?? '';
      return RegExp(r'<img\b|<svg\b|<image\b', caseSensitive: false).hasMatch(html);
    });
  }

  /// Opens the Table of Contents (TOC) bottom sheet and shows cumulative reading progress
  /// chapter by chapter from the start of the book to the current position along with remaining reading time.
  void _openTableOfContents(int oletusKohdeNakyma) {
    if (_chapters.isEmpty) return;
    int kohdeNakyma = _dualPane ? oletusKohdeNakyma : 1;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final edistyminen = _computeCumulativeProgress(kohdeNakyma);
          final int prosentti = (edistyminen.progressRatio * 100).round();
          final int aktiivinenSivu = kohdeNakyma == 1 ? _currentPage : _currentPage2;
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
                        if (_dualPane)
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
                          tooltip: 'Sulje',
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  // 6 miniature page layout thumbnails (2 rows x 3 columns) + top horizontal slider
                  TocPageThumbnailStrip(
                    totalPages: _chapters.length,
                    currentPage: aktiivinenSivu,
                    accentColor: Colors.green.shade700,
                    onPageSelected: (pageNumber) {
                      Navigator.pop(ctx);
                      _navigateToEpubChapter(
                        pageNumber - 1,
                        targetViewIndex: kohdeNakyma,
                        syy: 'Sisällysluettelo',
                      );
                    },
                    pagePreviewBuilder: (context, pageNumber, isCurrent) {
                      final idx = pageNumber - 1;
                      final ch = _chapters[idx];
                      final title = (ch.title != null && ch.title!.trim().isNotEmpty)
                          ? ch.title!.trim()
                          : 'Luku $pageNumber';
                      return TocEpubMiniPagePreview(
                        title: title,
                        previewText: _getChapterPreview(idx),
                        hasImage: _chapterHasImage(idx),
                        appearance: appearance,
                      );
                    },
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _chapters.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, idx) {
                        final ch = _chapters[idx];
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
                            _navigateToEpubChapter(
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

  /// Builds the jump history icon (last 10 origins) to the right of the page slider,
  /// always scoped to its own pane (top or bottom).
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
        final idx = (entry.pageNumber - 1).clamp(0, _chapters.length - 1);
        _navigateToEpubChapter(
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

  void _changeZoom(double kerroin) {
    setState(() {
      _fontSize = (_fontSize * kerroin).clamp(10.0, 50.0);
    });
    // Only recenter on the spoken word after zooming while speech is actively playing;
    // in Pause and Stop states zooming and scrolling are completely free.
    if (_ttsService.isPlaying) {
      _scrollTtsWordToCenter(1, fallbackRatio: _ttsService.currentProgressRatio, pakota: true);
    }
    if (_dualPane && _ttsService2.isPlaying) {
      _scrollTtsWordToCenter(2, fallbackRatio: _ttsService2.currentProgressRatio, pakota: true);
    }
  }

  // 2a) Speech starts from the top of the visible page (or current scroll position) in the selected pane (1 or 2)
  void _startSpeechFromCurrentPage({int startOffset = 0, int viewIndex = 1, int? pakotaSivu}) {
    _setActivePane(viewIndex);
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    final int sivu = pakotaSivu ?? _resolveVisibleEpubPage(viewIndex);
    final ctrlMap = viewIndex == 1 ? _scrollControllersView1 : _scrollControllersView2;

    if (viewIndex == 1) {
      if (_currentPage != sivu && mounted) {
        setState(() => _currentPage = sivu);
      }
      _lastEpubMatchPlainOffset1 = -1;
      _lastEpubMatchPage1 = sivu;
    } else {
      if (_currentPage2 != sivu && mounted) {
        setState(() => _currentPage2 = sivu);
      }
      _lastEpubMatchPlainOffset2 = -1;
      _lastEpubMatchPage2 = sivu;
    }

    if (_chapters.isEmpty || sivu < 1 || sivu > _chapters.length) return;
    final html = _chapters[sivu - 1].htmlContent ?? '';
    final text = BookTtsService.prepareHtmlForSpeech(html);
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
      // User has scrolled down a long chapter: start from the visible top position
      final double totalH = sc.position.maxScrollExtent + sc.position.viewportDimension;
      final double visibleTopRatio = totalH > 0 ? (sc.offset / totalH).clamp(0.0, 0.95) : 0.0;
      effectiveOffset = BookTtsService.findPausedWordStart(
        text,
        (text.length * visibleTopRatio).round(),
      );
    } else if (startOffset == 0 && sc != null && sc.hasClients) {
      sc.jumpTo(0);
    }

    tts.startOrResumeSpeech(
      teksti: text,
      bookPath: widget.tiedostoPolku,
      pageNumber: sivu,
      aloitusOffset: effectiveOffset,
    );
  }

  // 2d) Resumes speech for the selected pane (1 or 2) from the paused word
  // and returns to the pause location even if the reader scrolled elsewhere.
  void _jumpToTtsWord(int viewIndex) {
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (!tts.isSpeechActive ||
        tts.currentPageNumber < 1 ||
        tts.currentPageNumber > _chapters.length) {
      return;
    }
    if (viewIndex == 1) {
      _followTtsWord1 = true;
    } else {
      _followTtsWord2 = true;
    }
    final int ttsPage = tts.currentPageNumber;
    final int visPage = _resolveVisibleEpubPage(viewIndex);
    final pageCtrl = viewIndex == 1 ? _pageController : _pageController2;
    if (ttsPage != visPage && pageCtrl.hasClients) {
      setState(() {
        if (viewIndex == 1) {
          _currentPage = ttsPage;
        } else {
          _currentPage2 = ttsPage;
        }
      });
      pageCtrl.jumpToPage(ttsPage - 1);
    }
    _scrollTtsWordToCenter(viewIndex, fallbackRatio: tts.currentProgressRatio, pakota: true);
  }

  void _resumeSpeech([int viewIndex = 1]) {
    _setActivePane(viewIndex);
    if (viewIndex == 1) {
      _followTtsWord1 = true;
    } else {
      _followTtsWord2 = true;
    }
    final tts = viewIndex == 1 ? _ttsService : _ttsService2;
    if (_chapters.isEmpty) return;

    if (tts.currentFullText.trim().isEmpty ||
        tts.currentPageNumber < 1 ||
        tts.currentPageNumber > _chapters.length) {
      final int sivu = _resolveVisibleEpubPage(viewIndex);
      if (sivu >= 1 && sivu <= _chapters.length) {
        _startSpeechFromCurrentPage(viewIndex: viewIndex, pakotaSivu: sivu);
      }
      return;
    }

    final int ttsSivu = tts.currentPageNumber;
    final int visSivu = _resolveVisibleEpubPage(viewIndex);
    final pageCtrl = viewIndex == 1 ? _pageController : _pageController2;
    if (ttsSivu != visSivu && pageCtrl.hasClients) {
      setState(() {
        if (viewIndex == 1) {
          _currentPage = ttsSivu;
        } else {
          _currentPage2 = ttsSivu;
        }
      });
      pageCtrl.jumpToPage(ttsSivu - 1);
    }

    _scrollTtsWordToCenter(viewIndex, fallbackRatio: tts.currentProgressRatio, pakota: true);
    tts.resume();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          _saveReadingPositionAndTtsState();
        }
      },
      child: Scaffold(
      appBar: _isFullscreen
          ? null
          : AppBar(
        automaticallyImplyLeading: true,
        leading: const BackButton(color: Colors.black87),
        toolbarHeight: 42,
        titleSpacing: 0,
        title: Text(
          _dualPane
              ? '${_updatedTitle ?? _book?.title ?? "EPUB"} • N$_targetPane: S.${_targetPane == 1 ? _currentPage : _currentPage2}'
              : '${_updatedTitle ?? _book?.title ?? "EPUB"} - Sivu $_currentPage',
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: Colors.black87),
        ),
        backgroundColor: Colors.greenAccent,
        elevation: 0,
        actions: [
          // Row 1: Speak / Pause / Resume, Stop, and Search icons (scoped to the focused pane N1 / N2)
          ListenableBuilder(
            listenable: Listenable.merge([
              _ttsService.stateNotifier,
              _ttsService2.stateNotifier,
            ]),
            builder: (context, _) {
              final int kohde = _targetPane;
              final tts = _activeTts;
              final bool isPlaying = tts.state == BookTtsState.playing;
              final bool isPaused = tts.state == BookTtsState.paused;
              final bool isActive = tts.isSpeechActive;

              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_dualPane)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _setActivePane(kohde == 1 ? 2 : 1),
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
                      final valittu = await tts.openLanguageMenu(context);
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
                          _resumeSpeech(kohde);
                        } else {
                          _startSpeechFromCurrentPage(viewIndex: kohde);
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
            icon: Icon(_showSearch ? Icons.search_off : Icons.search, color: Colors.black87, size: 22),
            tooltip: 'Etsi tekstistä',
            onPressed: () {
              setState(() {
                _showSearch = !_showSearch;
                if (!_showSearch) {
                  _searchQuery = "";
                  _searchResults = [];
                  _currentSearchIndex = -1;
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
            onPressed: _toggleFullscreen,
          ),
          const SizedBox(width: 4),
        ],
        // Row 2: Theme, Bookmarks, Zoom controls, and split-screen toggle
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
                  onPressed: () => ReaderSettingsService.openThemeSettings(context, onEpub: true),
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
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: const Icon(Icons.zoom_out, color: Colors.black87, size: 21),
                      onPressed: () => _changeZoom(0.9),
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
                      onPressed: () => _changeZoom(1.1),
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
                        value: _dualPane,
                        onChanged: _toggleDualPane,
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
            top: _isFullscreen,
            bottom: false,
            child: Stack(
              children: [
                Column(
                  children: [
                    if (_showSearch && !_isFullscreen)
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
                                  onPressed: _openVoiceSearch,
                                ),
                              ),
                              onSubmitted: _performSearch,
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.arrow_upward, color: appearance.themeMode.textColor),
                            tooltip: 'Edellinen osuma',
                            onPressed: _searchResults.isNotEmpty ? () => _jumpToSearchMatch(-1) : null,
                          ),
                          IconButton(
                            icon: Icon(Icons.arrow_downward, color: appearance.themeMode.textColor),
                            tooltip: 'Seuraava osuma',
                            onPressed: _searchResults.isNotEmpty ? () => _jumpToSearchMatch(1) : null,
                          ),
                          Text(
                            _searchResults.isNotEmpty
                                ? '${_currentSearchIndex + 1} / ${_searchResults.length}'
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
                          child: _buildEpubView(_pageController, 1, appearance),
                        ),
                        if (_dualPane) ...[
                          const Divider(height: 2, thickness: 2, color: Colors.black26),
                          Expanded(
                            key: const ValueKey<String>('epub_pane_2'),
                            child: _buildEpubView(_pageController2, 2, appearance),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              // Floating sentence selector and quick actions
              if (_progressiveResult != null && !_selectionPanelDismissed)
                SelectionControlPanel(
                  result: _progressiveResult,
                  onUnitChanged: _changeSelectionUnit,
                  onExpand: _expandSelection,
                  onShrink: _shrinkSelection,
                  onShiftLeft: _shiftSelectionLeft,
                  onShiftRight: _shiftSelectionRight,
                  onCopy: () {
                    final sel = _lastSelectedText;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      TextActionHelper.copyToClipboard(context, sel);
                    }
                  },
                  onWebSearch: () {
                    final sel = _lastSelectedText;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      TextActionHelper.openWebSearch(context, sel);
                    }
                  },
                  onAiSearch: () {
                    final sel = _lastSelectedText;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      TextActionHelper.openAiSearch(context, sel);
                    }
                  },
                  onTranslate: () {
                    final sel = _lastSelectedText;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      TextActionHelper.openTranslateOrDictionary(context, sel);
                    }
                  },
                  onReadFromHere: () {
                    final sel = _lastSelectedText;
                    final view = _selectionPane;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      _startSpeechFromSelectedText(sel, viewIndex: view);
                    }
                  },
                  onBookmark: () {
                    final sel = _lastSelectedText;
                    final view = _selectionPane;
                    if (sel.isNotEmpty) {
                      _clearSelection();
                      _addBookmark(
                        valittuTeksti: sel,
                        viewIndex: view,
                      );
                    }
                  },
                  onMetaotsikko: () {
                    final sel = _lastSelectedText;
                    if (sel.isNotEmpty) {
                      _clearSelection();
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
                          valittuTeksti: _lastSelectedText,
                          viewIndex: _selectionPane,
                        ),
                        onAsetaMetaotsikoksi: () => _setAsMetaTitle(_lastSelectedText),
                        onLueTasta: () => _startSpeechFromSelectedText(
                          _lastSelectedText,
                          viewIndex: _selectionPane,
                        ),
                      );
                    }
                  },
                ),

              // 2e) Single-pane bottom TTS control bar; in dual-pane mode each pane has its own bar
              if (!_isFullscreen && !_dualPane)
                _ttsService.buildBottomControlBar(
                  onResume: () => _resumeSpeech(1),
                  onJumpToWord: () => _jumpToTtsWord(1),
                ),
            ],
          ),
          ),
        ),
      ),
    ),
  );
}

  Widget _buildEpubView(PageController controller, int viewIndex, ReaderAppearanceSettings appearance) {
    int nykyinen = viewIndex == 1 ? _currentPage : _currentPage2;
    int yhteensa = _chapters.length;
    final viewTts = viewIndex == 1 ? _ttsService : _ttsService2;
    final bool isFocused = !_dualPane || _activePane == viewIndex;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setActivePane(viewIndex),
      child: Column(
        children: [
          if (_dualPane)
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
                    _setActivePane(viewIndex);
                    _openTableOfContents(viewIndex);
                  },
                ),
                if (_dualPane) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _setActivePane(viewIndex),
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
                  _buildPaneTtsButtons(viewIndex, appearance.themeMode.textColor),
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
                          _saveJumpOrigin(viewIndex, syy: 'Liukusäädin');
                        },
                        onChanged: (double value) {
                          final int sivu = value.round().clamp(1, yhteensa);
                          setState(() {
                            if (viewIndex == 1) {
                              _currentPage = sivu;
                            } else {
                              _currentPage2 = sivu;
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
              _buildJumpHistoryButton(viewIndex),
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
                  _currentPage = uusiSivu;
                  _lastScrollRatio = 0.0;
                } else {
                  _currentPage2 = uusiSivu;
                }
              });
              if (viewIndex == 1) {
                // Update reading position in memory only (avoid disk writes while reading)
                ReadingPositionService.updatePositionInMemory(
                  bookPath: widget.tiedostoPolku,
                  pageNumber: uusiSivu,
                  scrollOffsetRatio: 0.0,
                  isPdf: false,
                );
              }
            },
            itemBuilder: (context, index) {
              final kappale = _chapters[index];
              String html = _prepareHtml(index, kappale.htmlContent ?? '');

              // Highlight saved persistent highlights
              html = _highlightSavedHighlights(html, index + 1);

              // Highlight the selected range and add visible marker tags ◀ ▶
              if (viewIndex == _selectionPane &&
                  index == ((viewIndex == 1 ? _currentPage : _currentPage2) - 1) &&
                  _progressiveResult != null &&
                  _progressiveResult!.selectedText.isNotEmpty) {
                html = _highlightSelectedRange(html, _progressiveResult!.selectedText);
              }

              if (viewIndex == 1 && _searchQuery.length >= 3) {
                // Check whether this chapter contains the active search match
                int aktiivinenOsumaLuvussa = -1;
                if (_currentSearchIndex != -1) {
                  final osuma = _searchResults[_currentSearchIndex];
                  if (osuma['chapter'] == index) {
                    // Determine the match ordinal within THIS chapter
                    aktiivinenOsumaLuvussa = 0;
                    for (int i = 0; i < _currentSearchIndex; i++) {
                      if (_searchResults[i]['chapter'] == index) {
                        aktiivinenOsumaLuvussa++;
                      }
                    }
                  }
                }
                html = _searchAndHighlight(html, _searchQuery, aktiivinenOsumaLuvussa);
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
                        _followTtsWord1 = false;
                      } else {
                        _isUserScrolling2 = true;
                        _followTtsWord2 = false;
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
                      _lastScrollRatio = ratio;
                      // Update reading position in memory only while scrolling to avoid disk I/O
                      ReadingPositionService.updatePositionInMemory(
                        bookPath: widget.tiedostoPolku,
                        pageNumber: _currentPage,
                        scrollOffsetRatio: ratio,
                        isPdf: false,
                      );
                    }
                    return false;
                  },
                  child: SingleChildScrollView(
                    controller: controllersMap[index],
                    padding: EdgeInsets.only(
                      bottom: (!_isFullscreen &&
                              viewTts.isSpeechActive &&
                              (!_dualPane || isFocused))
                          ? BookTtsService.floatingBarBottomInset(compact: _dualPane) +
                              (2.0 * _fontSize * appearance.lineHeight)
                          : 0.0,
                    ),
                    child: SelectionArea(
                    onSelectionChanged: (content) {
                      final text = content?.plainText ?? '';
                      _selectedEpubText = text;
                      if (text.trim().isNotEmpty) {
                        _lastNonEmptyEpubSelection = text;
                        _showSelectionNotice(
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
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            TextActionHelper.copyToClipboard(context, valittu);
                          },
                        );
                      }

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Verkkohaku',
                          onPressed: () {
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            TextActionHelper.openWebSearch(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Tekoälyhaku',
                          onPressed: () {
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            TextActionHelper.openAiSearch(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Käännä / Sanakirja',
                          onPressed: () {
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            TextActionHelper.openTranslateOrDictionary(context, valittu);
                          },
                        ),
                      );

                      buttonItems.add(
                        ContextMenuButtonItem(
                          label: 'Lue tästä (TTS)',
                          onPressed: () {
                            // Capture the selected text BEFORE calling hideToolbar(),
                            // so closing the menu does not clear the selection prematurely.
                            final String valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            _startSpeechFromSelectedText(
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
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            _addBookmark(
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
                            final valittu = _selectedEpubText.trim().isNotEmpty
                                ? _selectedEpubText
                                : _lastNonEmptyEpubSelection;
                            selectableRegionState.hideToolbar();
                            _clearSelection();
                            _setAsMetaTitle(valittu);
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
                        _handleDoubleTap(index, details.localPosition, viewIndex: viewIndex);
                      },
                      onLongPressStart: (details) {
                        _handleDoubleTap(index, details.localPosition, viewIndex: viewIndex);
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
                            renderedHtml = _highlightTtsWord(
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
                              _handleLink(url, viewIndex, index);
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
              // In fullscreen mode, a small toggle icon floats directly below the slider bar
              if (_isFullscreen && viewIndex == 1)
                Positioned(
                  top: 6,
                  right: 10,
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(16),
                    elevation: 2,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: _toggleFullscreen,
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
              // Floating TTS control bar shown at the bottom of the focused pane in dual-pane mode
              if (!_isFullscreen && _dualPane && isFocused)
                viewTts.buildBottomControlBar(
                  compact: true,
                  viewLabel: 'N$viewIndex',
                  onResume: () => _resumeSpeech(viewIndex),
                  onJumpToWord: () => _jumpToTtsWord(viewIndex),
                ),
            ],
          ),
        ),
      ],
    ),
    );
  }

  void _handleLink(String url, int sourceViewIndex, int sourceChapterIndex) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || _chapters.isEmpty) return;

    final int targetViewIndex = BookNavigationHelper.resolveTargetPane(
      lahdeNakyma: sourceViewIndex,
      kaksiNayttoa: _dualPane,
    );

    // 1. Direct chapter link from an enriched table of contents
    if (trimmed.startsWith('fepub-chapter://')) {
      final idx = int.tryParse(trimmed.substring('fepub-chapter://'.length));
      if (idx != null && idx >= 0 && idx < _chapters.length) {
        _navigateToEpubChapter(idx, targetViewIndex: targetViewIndex);
      }
      return;
    }

    // 2. Multi-page picker for an enriched index term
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
        _navigateToEpubPageNumber(
          pages.first,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      } else if (pages.length > 1) {
        _showEpubPagePicker(
          otsikko: term,
          sivut: pages,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      }
      return;
    }

    // 3. Page number link from an enriched table of contents or index
    if (trimmed.startsWith('fepub-page://')) {
      final pageNum = int.tryParse(trimmed.substring('fepub-page://'.length));
      if (pageNum != null && pageNum >= 1) {
        _navigateToEpubPageNumber(
          pageNum,
          targetViewIndex: targetViewIndex,
          sourceChapterIndex: sourceChapterIndex,
        );
      }
      return;
    }

    // 4. Standard internal EPUB hyperlink (file and/or #anchor)
    final resolved = BookNavigationHelper.resolveEpubLink(
      url: trimmed,
      nykyinenKappaleIndeksi: sourceChapterIndex,
      kappaleet: _chapters,
    );
    if (resolved != null) {
      _navigateToEpubChapter(
        resolved.chapterIndex,
        targetViewIndex: targetViewIndex,
        anchorId: resolved.anchorId,
      );
    }
  }

  int? _findMaxReferencedPageInChapter(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= _chapters.length) return null;
    final raw = _chapters[chapterIndex].htmlContent ?? '';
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

  void _navigateToEpubPageNumber(
    int sivuNumero, {
    required int targetViewIndex,
    required int sourceChapterIndex,
  }) {
    final maxRef = _findMaxReferencedPageInChapter(sourceChapterIndex);
    final resolved = BookNavigationHelper.resolveEpubPageNumber(
      sivuNumero: sivuNumero,
      kappaleet: _chapters,
      suurinViitattuSivu: maxRef,
    );
    if (resolved != null) {
      _navigateToEpubChapter(
        resolved.chapterIndex,
        targetViewIndex: targetViewIndex,
        anchorId: resolved.anchorId,
        viitattuSivuNumero: sivuNumero,
      );
    }
  }

  void _showEpubPagePicker({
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
              if (_dualPane)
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
                          _navigateToEpubPageNumber(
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

  void _navigateToEpubChapter(
    int targetChapterIndex, {
    required int targetViewIndex,
    String? anchorId,
    int? viitattuSivuNumero,
    bool tallennaLahtokohta = true,
    String syy = 'Linkki',
    double? scrollRatio,
  }) {
    if (targetChapterIndex < 0 || targetChapterIndex >= _chapters.length) return;

    final int nykyinenTargetSivu = targetViewIndex == 1 ? _currentPage : _currentPage2;
    if (tallennaLahtokohta && nykyinenTargetSivu != (targetChapterIndex + 1)) {
      _saveJumpOrigin(targetViewIndex, syy: syy);
    }

    final PageController targetController =
        targetViewIndex == 1 ? _pageController : _pageController2;
    final int targetSivu = targetChapterIndex + 1;

    setState(() {
      if (targetViewIndex == 1) {
        _currentPage = targetSivu;
      } else {
        _currentPage2 = targetSivu;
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
      ReadingPositionService.updatePositionInMemory(
        bookPath: widget.tiedostoPolku,
        pageNumber: targetSivu,
        scrollOffsetRatio: scrollRatio ?? 0.0,
        isPdf: false,
      );
    }

    // Scroll to the anchor or saved jump origin within the chapter
    if (scrollRatio != null && scrollRatio > 0.0) {
      _scrollPaneToRatio(targetViewIndex, targetChapterIndex, scrollRatio);
    } else if (anchorId != null && anchorId.isNotEmpty) {
      final targetHtml = _chapters[targetChapterIndex].htmlContent ?? '';
      final ratio = BookNavigationHelper.estimateAnchorPosition(targetHtml, anchorId);
      if (ratio > 0.0) {
        _scrollPaneToRatio(targetViewIndex, targetChapterIndex, ratio);
      }
    }

    if (_dualPane && mounted) {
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

  void _scrollPaneToRatio(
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
        _scrollPaneToRatio(viewIndex, chapterIdx, ratio, yritykset + 1);
      });
    }
  }

  String _prepareHtml(int index, String rawHtml) {
    if (_chapterHtmlCache.containsKey(index)) {
      return _chapterHtmlCache[index]!;
    }

    String processedHtml = TextEncodingHelper.fixEncodingErrors(rawHtml);
    if (_book != null && _book!.content?.images != null) {
      final images = _book!.content!.images;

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

    // If the chapter is a table of contents or index, also enrich unlinked
    // page references and index terms into clickable links.
    if (index >= 0 && index < _chapters.length) {
      final plainText = BookTtsService.prepareHtmlForSpeech(processedHtml);
      if (BookNavigationHelper.isTocOrIndexPage(
        teksti: plainText,
        otsikko: _chapters[index].title,
      )) {
        processedHtml = BookNavigationHelper.linkTocAndIndexHtml(
          processedHtml,
          kappaleOtsikot: _chapters.map((k) => k.title ?? '').toList(),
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

  String _searchAndHighlight(String html, String query, int activeMatchIndex) {
    if (query.trim().isEmpty) return html;

    return _replaceInTextNodesOnly(
      html,
      query,
      vainEnsimmainen: false,
      replacer: (match, counter) {
        String color = (counter == activeMatchIndex) ? "orange" : "yellow";
        return '<mark style="background-color: $color; color: black;">${match.group(0)}</mark>';
      },
    );
  }

  /// Highlights the word currently being spoken by TTS in the HTML text.
  /// Prefers whole-word matches and advances sequentially in reading order,
  /// scaling automatically with the current font size/zoom level (font-size: inherit)
  /// and inserting an anchor for accurate scroll centering.
  String _highlightTtsWord(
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

    final osuma = BookNavigationHelper.findTtsWordMatch(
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

    // Locate the match inside the original HTML string without touching tags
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
