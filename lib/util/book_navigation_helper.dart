import 'package:epub_plus/epub_plus.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// Result of parsing a page or chapter reference (table of contents or index).
class BookPageRefResult {
  /// If the user tapped a specific page number directly or the line has a single target page.
  final int? directPage;

  /// Unique page numbers found on the line in order (e.g. index term "Flutter, 12, 45, 108").
  final List<int> candidatePages;

  /// Cleaned heading or index term (e.g. "Chapter 3" or "Flutter").
  final String entryLabel;

  const BookPageRefResult({
    this.directPage,
    this.candidatePages = const [],
    this.entryLabel = '',
  });

  bool get hasResult => directPage != null || candidatePages.isNotEmpty;
}

/// Helper class for table-of-contents and index navigation in EPUB and PDF books
/// in both 1-pane and 2-pane modes.
class BookNavigationHelper {
  static final RegExp _tocHeadingRegex = RegExp(
    r'\b(sis[aä]llysluettelo|sis[aä]llys|table\s+of\s+contents|contents|inhaltsverzeichnis|sommaire|table\s+des\s+mati[eè]res|inneh[aå]llsf[oö]rteckning|inneh[aå]ll|indhold|[ií]ndice\s+general)\b',
    caseSensitive: false,
  );

  static final RegExp _indexHeadingRegex = RegExp(
    r'\b(asiahakemisto|henkil[oö]hakemisto|hakemisto|indeksi|subject\s+index|name\s+index|author\s+index|general\s+index|index|stichwortverzeichnis|sachregister|sakregister|register)\b',
    caseSensitive: false,
  );

  /// Table of contents line: heading + leader dots or whitespace + page number at the end.
  static final RegExp _tocLineRegex = RegExp(
    r'^\s*(.+?)(?:\s*[.\u2024\u2026·•_-]{2,}\s*|\s{2,}|\t|\s+)(\d{1,4})\s*$',
  );

  /// Index line: term + comma/whitespace + one or more page numbers or page ranges.
  static final RegExp _indexLineRegex = RegExp(
    r'^\s*([^\d\r\n][^\r\n]{0,80}?)(?:,|\s{1,4})(\d{1,4}(?:\s*[-–—]\s*\d{1,4})?(?:\s*,\s*\d{1,4}(?:\s*[-–—]\s*\d{1,4})?)*)\s*\.?\s*$',
  );

  /// Explicit page reference in text (e.g. "s. 45", "sivu 45", "p. 45", "page 45").
  static final RegExp _explicitPageRefRegex = RegExp(
    r'\b(?:sivu(?:lla|lle)?|s\.|pages?|pp?\.|seite|sid\.?)\s*(\d{1,4})\b',
    caseSensitive: false,
  );

  /// Determines the target pane index (1 or 2):
  /// - In 2-pane mode, navigation always targets the OTHER pane so that
  ///   the table of contents or index remains visible in the source pane.
  /// - In 1-pane mode, navigation targets the same pane.
  static int resolveTargetPane({
    required int lahdeNakyma,
    required bool kaksiNayttoa,
  }) {
    if (!kaksiNayttoa) return lahdeNakyma;
    return lahdeNakyma == 1 ? 2 : 1;
  }

  /// Computes the target center point (X, Y) in document coordinates for a spoken TTS word.
  /// When the view is zoomed in so that the visible width ([viewportWidth]) is smaller
  /// than the line/page width ([lineWidth] or [pageWidth]), also centers the spoken word
  /// horizontally (clamped to page edges).
  ///
  /// When [bottomObstruction] is positive (e.g. the floating black TTS control bar height
  /// converted to document coordinates), ensures the spoken word's line stays at least
  /// 2 lines above the top of that obstruction.
  static ({double targetX, double targetY, bool shouldMove}) computeZoomedTtsCentering({
    required double wordCenterX,
    required double wordCenterY,
    required double currentCenterX,
    required double currentCenterY,
    required double viewportWidth,
    required double pageLeft,
    required double pageRight,
    double? lineWidth,
    double? viewportHeight,
    double? pageTop,
    double? pageBottom,
    double? bottomObstruction,
    double? wordBottomY,
    double? lineHeight,
  }) {
    final double pageWidth = (pageRight - pageLeft).abs();
    final double effectiveLineWidth =
        (lineWidth != null && lineWidth > 0) ? lineWidth : pageWidth;

    final bool horizontallyZoomed =
        viewportWidth > 0 &&
        (viewportWidth < effectiveLineWidth - 4.0 || viewportWidth < pageWidth - 4.0);

    double targetX = currentCenterX;
    bool moveX = false;
    if (horizontallyZoomed) {
      final double halfView = viewportWidth / 2.0;
      final double minX = pageLeft + halfView;
      final double maxX = pageRight - halfView;
      if (minX <= maxX) {
        targetX = wordCenterX.clamp(minX, maxX);
      } else {
        targetX = wordCenterX;
      }
      moveX = (targetX - currentCenterX).abs() > 2.0;
    }

    // Clamp vertical centering inside the current page so a heading near the top
    // (e.g. "Introduction") does not pull the previous page (e.g. Copyright) back
    // into the upper half of the viewport or flip the page number backwards.
    // When a bottom obstruction (floating TTS bar) is visible, lift the word so
    // its line stays at least 2 lines above the bar.
    final double effectiveLineH = (lineHeight != null && lineHeight > 0) ? lineHeight : 0.0;
    final double minClearance = (bottomObstruction != null && bottomObstruction > 0)
        ? bottomObstruction + (2.0 * effectiveLineH)
        : 0.0;

    double targetY = wordCenterY;
    bool needsLift = false;
    if (viewportHeight != null && viewportHeight > 0) {
      final double halfViewH = viewportHeight / 2.0;
      final double neededCenterY = minClearance > 0
          ? (wordBottomY ?? wordCenterY) + minClearance - halfViewH
          : double.negativeInfinity;

      if (pageTop != null && pageBottom != null && pageBottom > pageTop) {
        final double minY = pageTop + halfViewH;
        double maxY = pageBottom - halfViewH;
        if (minClearance > 0 && neededCenterY > maxY) {
          maxY = neededCenterY;
        }
        if (minY <= maxY) {
          targetY = wordCenterY.clamp(minY, maxY);
        } else {
          targetY = (pageTop + pageBottom) / 2.0;
        }
      }

      if (minClearance > 0 && targetY < neededCenterY) {
        targetY = neededCenterY;
      }
      needsLift = minClearance > 0 && currentCenterY < neededCenterY - 2.0;
    }

    final bool moveY = needsLift || (targetY - currentCenterY).abs() > 20.0;
    return (
      targetX: targetX,
      targetY: targetY,
      shouldMove: moveX || moveY,
    );
  }

  static final RegExp _wordCharRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Finds the most accurate match for the spoken word ([rawWord]) in the text ([haystack]).
  /// Prefers whole-word matches (preventing e.g. "in"/"on"/"ja" from matching inside other words)
  /// and advances naturally forward in reading order from [edellinenOsumaAlku],
  /// while still allowing slider/seek jumps according to [progressRatio].
  static ({int start, int end})? findTtsWordMatch({
    required String haystack,
    required String rawWord,
    required double progressRatio,
    int edellinenOsumaAlku = -1,
  }) {
    if (haystack.isEmpty) return null;
    final cleanWord = rawWord
        .trim()
        .replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
    if (cleanWord.isEmpty) return null;

    final pattern = RegExp(RegExp.escape(cleanWord), caseSensitive: false);
    final allMatches = pattern.allMatches(haystack).toList();
    if (allMatches.isEmpty) return null;

    final wholeWordMatches = allMatches.where((m) {
      final bool leftOk = m.start == 0 || !_wordCharRegex.hasMatch(haystack[m.start - 1]);
      final bool rightOk =
          m.end >= haystack.length || !_wordCharRegex.hasMatch(haystack[m.end]);
      return leftOk && rightOk;
    }).toList();

    final candidates = wholeWordMatches.isNotEmpty ? wholeWordMatches : allMatches;
    final double clampedRatio = progressRatio.clamp(0.0, 1.0);

    // When reading sequentially forward, prefer the nearest match right after the
    // previous word as long as its relative position does not deviate drastically from progressRatio.
    if (edellinenOsumaAlku >= 0 && edellinenOsumaAlku < haystack.length) {
      Match? bestForward;
      int bestForwardDelta = 1 << 30;
      for (final m in candidates) {
        final int delta = m.start - edellinenOsumaAlku;
        if (delta >= 0 && delta <= 140) {
          final double ratio = m.start / haystack.length;
          if ((ratio - clampedRatio).abs() <= 0.22 && delta < bestForwardDelta) {
            bestForwardDelta = delta;
            bestForward = m;
          }
        }
      }
      if (bestForward != null) {
        return (start: bestForward.start, end: bestForward.end);
      }
    }

    Match bestMatch = candidates.first;
    double bestDiff = 999.0;
    for (final m in candidates) {
      final double ratio = m.start / haystack.length;
      final double diff = (ratio - clampedRatio).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestMatch = m;
      }
    }
    return (start: bestMatch.start, end: bestMatch.end);
  }

  /// Computes cumulative reading progress from the start of the book chapter by chapter
  /// ([0 .. nykyinenSivu - 2] in full + current chapter * [nykyinenSivuSuhde])
  /// relative to the total word count of the book.
  static ({
    double progressRatio,
    int readWords,
    int totalWords,
    int readMinutes,
    int remainingMinutes,
    int currentChapterRemainingMinutes,
  }) computeCumulativeReadingProgress({
    required List<int> kappaleSanamaarat,
    required int nykyinenSivu,
    double nykyinenSivuSuhde = 0.0,
    int sanojaMinuutissa = 220,
  }) {
    if (kappaleSanamaarat.isEmpty) {
      return (
        progressRatio: 0.0,
        readWords: 0,
        totalWords: 0,
        readMinutes: 0,
        remainingMinutes: 0,
        currentChapterRemainingMinutes: 0,
      );
    }

    int totalWords = 0;
    for (final w in kappaleSanamaarat) {
      if (w > 0) totalWords += w;
    }

    final int curIdx = (nykyinenSivu - 1).clamp(0, kappaleSanamaarat.length - 1);
    final double clampedRatio = nykyinenSivuSuhde.clamp(0.0, 1.0);

    int readBeforeCurrent = 0;
    for (int i = 0; i < curIdx; i++) {
      if (kappaleSanamaarat[i] > 0) {
        readBeforeCurrent += kappaleSanamaarat[i];
      }
    }

    final int curWords = kappaleSanamaarat[curIdx] > 0 ? kappaleSanamaarat[curIdx] : 0;
    final int readInCurrent = (curWords * clampedRatio).round().clamp(0, curWords);
    final int readWords = (readBeforeCurrent + readInCurrent).clamp(0, totalWords);
    final int remainingWords = (totalWords - readWords).clamp(0, totalWords);
    final int curRemainingWords = (curWords - readInCurrent).clamp(0, curWords);

    final double progressRatio = totalWords > 0
        ? (readWords / totalWords).clamp(0.0, 1.0)
        : (((curIdx + clampedRatio) / kappaleSanamaarat.length).clamp(0.0, 1.0));

    final int wpm = sanojaMinuutissa > 0 ? sanojaMinuutissa : 220;
    return (
      progressRatio: progressRatio,
      readWords: readWords,
      totalWords: totalWords,
      readMinutes: readWords > 0 ? (readWords / wpm).round() : 0,
      remainingMinutes: remainingWords > 0 ? (remainingWords / wpm).ceil() : 0,
      currentChapterRemainingMinutes:
          curRemainingWords > 0 ? (curRemainingWords / wpm).ceil() : 0,
    );
  }

  /// Counts the words in a single HTML chapter for cumulative reading progress.
  static int countHtmlWords(String? html) {
    if (html == null || html.trim().isEmpty) return 0;
    final plain = html
        .replaceAll(RegExp(r'<(style|script|head)[^>]*>[\s\S]*?</\1>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .trim();
    if (plain.isEmpty) return 0;
    return plain.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
  }

  /// Detects from the title or content structure whether a page/chapter is a
  /// table of contents (TOC) or index — also works on continuation pages of
  /// multi-page tables of contents or indexes.
  static bool isTocOrIndexPage({
    required String teksti,
    String? otsikko,
  }) {
    final cleanTitle = (otsikko ?? '').trim();
    if (cleanTitle.isNotEmpty &&
        (_tocHeadingRegex.hasMatch(cleanTitle) || _indexHeadingRegex.hasMatch(cleanTitle))) {
      return true;
    }

    final trimmed = teksti.trim();
    if (trimmed.isEmpty) return false;

    // Check the heading at the start of the page (first ~350 characters)
    final head = trimmed.length > 350 ? trimmed.substring(0, 350) : trimmed;
    final headLines = head.split(RegExp(r'\r?\n')).take(5).join('\n');
    if (_tocHeadingRegex.hasMatch(headLines) || _indexHeadingRegex.hasMatch(headLines)) {
      return true;
    }

    // Heuristic for continuation pages: count how many lines look like TOC or index entries
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.length >= 4)
        .toList();
    if (lines.length < 3) return false;

    int matchingLines = 0;
    for (final line in lines) {
      if (_tocLineRegex.hasMatch(line) || _indexLineRegex.hasMatch(line)) {
        matchingLines++;
      }
    }

    return matchingLines >= 3 && (matchingLines / lines.length) >= 0.30;
  }

  /// Extracts a page number from a single numeric token (e.g. "45", "45,", "45–48" -> 45).
  static int? puraNumeroTokenista(String? token, {int? maxSivu}) {
    if (token == null) return null;
    final cleaned = token.trim();
    if (cleaned.isEmpty) return null;
    final m = RegExp(r'^[\(\[\s]*(\d{1,4})(?:\s*[-–—]\s*\d{1,4})?[\)\],.;:\s]*$').firstMatch(cleaned);
    if (m == null) return null;
    final numVal = int.tryParse(m.group(1)!);
    if (numVal == null || numVal < 1) return null;
    if (maxSivu != null && maxSivu > 0 && numVal > maxSivu) return null;
    return numVal;
  }

  /// Parses the target page number or candidate page numbers from a tapped line
  /// (and optionally from the directly tapped word/number).
  static BookPageRefResult parsePageReference({
    required String rivi,
    String? napautettuSana,
    int? maxSivu,
    bool onSisallysTaiIndeksi = false,
  }) {
    final cleanLine = rivi.trim();
    if (cleanLine.isEmpty) return const BookPageRefResult();

    // 1. If the user tapped a single page number directly (e.g. "45" on "Flutter, 12, 45, 108")
    if (onSisallysTaiIndeksi) {
      final directNumber = puraNumeroTokenista(napautettuSana, maxSivu: maxSivu);
      if (directNumber != null) {
        final label = _extractLineTitle(cleanLine);
        return BookPageRefResult(
          directPage: directNumber,
          candidatePages: [directNumber],
          entryLabel: label,
        );
      }
    }

    // 2. Index line (e.g. "algorithm, 12, 45–48, 102" or "Sockets 34, 89")
    if (onSisallysTaiIndeksi) {
      final indexMatch = _indexLineRegex.firstMatch(cleanLine);
      if (indexMatch != null) {
        final term = indexMatch.group(1)!.replaceAll(RegExp(r'[.\u2024\u2026·•,]+$'), '').trim();
        final numsPart = indexMatch.group(2)!;
        final pages = _extractPageNumbersFromPart(numsPart, maxSivu: maxSivu);
        if (pages.isNotEmpty) {
          return BookPageRefResult(
            directPage: pages.length == 1 ? pages.first : null,
            candidatePages: pages,
            entryLabel: term,
          );
        }
      }

      // 3. Table of contents line (e.g. "Chapter 3: Networking ........ 45")
      final tocMatch = _tocLineRegex.firstMatch(cleanLine);
      if (tocMatch != null) {
        final label = tocMatch.group(1)!.replaceAll(RegExp(r'[.\u2024\u2026·•_-]+$'), '').trim();
        final page = int.tryParse(tocMatch.group(2)!);
        if (page != null && page >= 1 && (maxSivu == null || maxSivu <= 0 || page <= maxSivu)) {
          return BookPageRefResult(
            directPage: page,
            candidatePages: [page],
            entryLabel: label,
          );
        }
      }
    }

    // 4. Explicit page reference (works on all pages, e.g. "katso sivu 42" or "see p. 18")
    final explicitMatches = _explicitPageRefRegex.allMatches(cleanLine).toList();
    if (explicitMatches.isNotEmpty) {
      final pages = <int>[];
      for (final m in explicitMatches) {
        final p = int.tryParse(m.group(1)!);
        if (p != null && p >= 1 && (maxSivu == null || maxSivu <= 0 || p <= maxSivu)) {
          if (!pages.contains(p)) pages.add(p);
        }
      }
      if (pages.isNotEmpty) {
        return BookPageRefResult(
          directPage: pages.length == 1 ? pages.first : null,
          candidatePages: pages,
          entryLabel: cleanLine.length > 60 ? '${cleanLine.substring(0, 57)}...' : cleanLine,
        );
      }
    }

    return const BookPageRefResult();
  }

  static String _extractLineTitle(String line) {
    final idxMatch = _indexLineRegex.firstMatch(line);
    if (idxMatch != null) {
      return idxMatch.group(1)!.replaceAll(RegExp(r'[.\u2024\u2026·•,]+$'), '').trim();
    }
    final tocMatch = _tocLineRegex.firstMatch(line);
    if (tocMatch != null) {
      return tocMatch.group(1)!.replaceAll(RegExp(r'[.\u2024\u2026·•_-]+$'), '').trim();
    }
    return line;
  }

  static List<int> _extractPageNumbersFromPart(String numsPart, {int? maxSivu}) {
    final pages = <int>[];
    // Each comma-separated segment may be a single number ("12") or a range ("45–48")
    for (final segment in numsPart.split(',')) {
      final m = RegExp(r'^\s*(\d{1,4})(?:\s*[-–—]\s*\d{1,4})?\s*$').firstMatch(segment);
      if (m == null) continue;
      final page = int.tryParse(m.group(1)!);
      if (page == null || page < 1) continue;
      if (maxSivu != null && maxSivu > 0 && page > maxSivu) continue;
      if (!pages.contains(page)) {
        pages.add(page);
      }
    }
    return pages;
  }

  /// Conservatively estimates the offset between the printed page number and the
  /// physical PDF page number (offset = physicalPage - printedPage).
  /// Returns a non-zero offset only when at least 2 distinct pages confirm the same
  /// offset with a standalone page number in the header or footer.
  static int estimatePrintedPageOffset(
    List<({int fyysinenSivu, String teksti})> naytesivut,
  ) {
    final Map<int, int> offsetVotes = {};

    for (final pageSample in naytesivut) {
      final lines = pageSample.teksti
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isEmpty) continue;

      // Check only the first 2 and last 2 lines (header and footer)
      final candidateLines = <String>[
        ...lines.take(2),
        if (lines.length > 2) ...lines.skip(lines.length - 2),
      ];

      final Set<int> pageOffsets = {};
      for (final line in candidateLines) {
        final m = RegExp(r'^[-–—\s]*(\d{1,4})[-–—\s]*$').firstMatch(line);
        if (m == null) continue;
        final printed = int.tryParse(m.group(1)!);
        if (printed == null || printed < 1) continue;
        final diff = pageSample.fyysinenSivu - printed;
        // Accept a reasonable front-matter offset (-5 .. +60)
        if (diff >= -5 && diff <= 60) {
          pageOffsets.add(diff);
        }
      }

      for (final diff in pageOffsets) {
        offsetVotes[diff] = (offsetVotes[diff] ?? 0) + 1;
      }
    }

    int bestOffset = 0;
    int bestCount = 0;
    offsetVotes.forEach((offset, count) {
      if (count > bestCount || (count == bestCount && offset.abs() < bestOffset.abs())) {
        bestCount = count;
        bestOffset = offset;
      }
    });

    return bestCount >= 2 ? bestOffset : 0;
  }

  /// Resolves an EPUB link (`ch03.xhtml#sec2`, `../Text/05.html`, `#anchor`)
  /// to a target chapter index (0-based) and optional anchor ID.
  static ({int chapterIndex, String? anchorId})? resolveEpubLink({
    required String url,
    required int nykyinenKappaleIndeksi,
    required List<EpubChapter> kappaleet,
  }) {
    if (kappaleet.isEmpty) return null;

    final raw = url.trim();
    if (raw.isEmpty) return null;

    // Split into file part and #anchor
    String filePart = raw;
    String? anchorId;
    final hashIdx = raw.indexOf('#');
    if (hashIdx != -1) {
      filePart = raw.substring(0, hashIdx);
      final frag = raw.substring(hashIdx + 1).trim();
      if (frag.isNotEmpty) {
        anchorId = Uri.decodeComponent(frag);
      }
    }

    // 1. Bare #anchor (e.g. "#p45" or "#sec_2")
    if (filePart.isEmpty && anchorId != null) {
      // Check the current chapter first
      if (nykyinenKappaleIndeksi >= 0 && nykyinenKappaleIndeksi < kappaleet.length) {
        final curHtml = kappaleet[nykyinenKappaleIndeksi].htmlContent ?? '';
        if (containsAnchor(curHtml, anchorId)) {
          return (chapterIndex: nykyinenKappaleIndeksi, anchorId: anchorId);
        }
      }
      // Also check chapters' own anchor fields and HTML contents
      for (int i = 0; i < kappaleet.length; i++) {
        if (kappaleet[i].anchor == anchorId) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
      for (int i = 0; i < kappaleet.length; i++) {
        if (containsAnchor(kappaleet[i].htmlContent ?? '', anchorId)) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
      return null;
    }

    // Strip relative path prefixes
    String cleanFile = Uri.decodeComponent(filePart).replaceAll('\\', '/');
    while (cleanFile.startsWith('../') || cleanFile.startsWith('./') || cleanFile.startsWith('/')) {
      if (cleanFile.startsWith('../')) {
        cleanFile = cleanFile.substring(3);
      } else if (cleanFile.startsWith('./')) {
        cleanFile = cleanFile.substring(2);
      } else {
        cleanFile = cleanFile.substring(1);
      }
    }
    final cleanBase = cleanFile.split('/').last.toLowerCase();
    final cleanLower = cleanFile.toLowerCase();

    // 2. When an anchor is given, prefer a match where BOTH filename AND anchor match
    if (anchorId != null) {
      for (int i = 0; i < kappaleet.length; i++) {
        final cf = (kappaleet[i].contentFileName ?? '').replaceAll('\\', '/').toLowerCase();
        if (cf.isEmpty) continue;
        final fileMatch = cf == cleanLower ||
            cf.endsWith('/$cleanLower') ||
            cleanLower.endsWith('/$cf') ||
            cf.split('/').last == cleanBase;
        if (fileMatch &&
            (kappaleet[i].anchor == anchorId ||
                containsAnchor(kappaleet[i].htmlContent ?? '', anchorId))) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
    }

    // 3. Match by filename (exact, trailing path, or basename)
    for (int i = 0; i < kappaleet.length; i++) {
      final cf = (kappaleet[i].contentFileName ?? '').replaceAll('\\', '/').toLowerCase();
      if (cf.isEmpty) continue;
      if (cf == cleanLower || cf.endsWith('/$cleanLower') || cleanLower.endsWith('/$cf')) {
        return (chapterIndex: i, anchorId: anchorId);
      }
    }
    for (int i = 0; i < kappaleet.length; i++) {
      final cf = (kappaleet[i].contentFileName ?? '').replaceAll('\\', '/').toLowerCase();
      if (cf.isNotEmpty && cf.split('/').last == cleanBase) {
        return (chapterIndex: i, anchorId: anchorId);
      }
    }

    // 4. Fallback: if the anchor alone is found in any chapter
    if (anchorId != null) {
      for (int i = 0; i < kappaleet.length; i++) {
        if (containsAnchor(kappaleet[i].htmlContent ?? '', anchorId)) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
    }

    return null;
  }

  /// Resolves a page number in an EPUB book (e.g. from a printed table of contents
  /// or index) to a target chapter index and optional anchor ID.
  static ({int chapterIndex, String? anchorId})? resolveEpubPageNumber({
    required int sivuNumero,
    required List<EpubChapter> kappaleet,
    int? suurinViitattuSivu,
  }) {
    if (kappaleet.isEmpty || sivuNumero < 1) return null;

    // 1. Look for an explicit EPUB page marker (id="page_45", id="page45", id="p45", id="pg45")
    final pageAnchorPattern = RegExp(
      r'''(?:id|name)\s*=\s*["']((?:page[_-]?|pg[_-]?|p[_-]?|pagebreak[_-]?)'''
      '${RegExp.escape(sivuNumero.toString())}'
      r''')["']''',
      caseSensitive: false,
    );
    for (int i = 0; i < kappaleet.length; i++) {
      final html = kappaleet[i].htmlContent ?? '';
      final match = pageAnchorPattern.firstMatch(html);
      if (match != null) {
        return (chapterIndex: i, anchorId: match.group(1));
      }
    }

    // 2. If the number fits directly within the EPUB chapter/page count
    if (sivuNumero <= kappaleet.length) {
      return (chapterIndex: sivuNumero - 1, anchorId: null);
    }

    // 3. If the printed page number exceeds the EPUB chapter count (e.g. 120 / 25 chapters),
    // estimate the closest chapter proportionally based on the largest referenced page number.
    if (suurinViitattuSivu != null && suurinViitattuSivu > kappaleet.length) {
      final ratio = (sivuNumero / suurinViitattuSivu).clamp(0.0, 1.0);
      final idx = (ratio * (kappaleet.length - 1)).round().clamp(0, kappaleet.length - 1);
      return (chapterIndex: idx, anchorId: null);
    }

    return (chapterIndex: kappaleet.length - 1, anchorId: null);
  }

  /// Checks whether the HTML chapter contains the given `id` or `name` anchor.
  static bool containsAnchor(String html, String anchorId) {
    if (html.isEmpty || anchorId.isEmpty) return false;
    final esc = RegExp.escape(anchorId);
    final pattern = RegExp('''(?:id|name)\\s*=\\s*["']$esc["']''', caseSensitive: false);
    return pattern.hasMatch(html);
  }

  /// Computes the relative position (0.0 .. 1.0) of an anchor inside a chapter for scrolling.
  static double estimateAnchorPosition(String html, String? anchorId) {
    if (html.isEmpty || anchorId == null || anchorId.isEmpty) return 0.0;
    final esc = RegExp.escape(anchorId);
    final pattern = RegExp('''(?:id|name)\\s*=\\s*["']$esc["']''', caseSensitive: false);
    final match = pattern.firstMatch(html);
    if (match == null) return 0.0;

    final beforeText = html
        .substring(0, match.start)
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final totalText = html
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (totalText.isEmpty) return 0.0;
    return (beforeText.length / totalText.length).clamp(0.0, 1.0);
  }

  /// Enriches plain-text table-of-contents and index lines in EPUB HTML into
  /// clickable internal links (`fepub-chapter://`, `fepub-page://`, `fepub-index://`),
  /// without modifying existing `<a>` links.
  static String linkTocAndIndexHtml(
    String html, {
    required List<String> kappaleOtsikot,
  }) {
    if (html.trim().isEmpty) return html;

    final doc = html_parser.parseFragment(html);
    final Map<String, int> normalizedTitles = {};
    for (int i = 0; i < kappaleOtsikot.length; i++) {
      final norm = _normalizeTitle(kappaleOtsikot[i]);
      if (norm.length >= 3 && !normalizedTitles.containsKey(norm)) {
        normalizedTitles[norm] = i;
      }
    }

    _linkNodes(doc, normalizedTitles);
    return doc.outerHtml;
  }

  static String _normalizeTitle(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static int? _findChapterByTitle(String label, Map<String, int> normalizedTitles) {
    final normLabel = _normalizeTitle(label);
    if (normLabel.length < 3) return null;
    if (normalizedTitles.containsKey(normLabel)) {
      return normalizedTitles[normLabel];
    }
    for (final entry in normalizedTitles.entries) {
      if (entry.key.contains(normLabel) || normLabel.contains(entry.key)) {
        return entry.value;
      }
    }
    return null;
  }

  static void _linkNodes(dom.Node parent, Map<String, int> normalizedTitles) {
    final children = List<dom.Node>.from(parent.nodes);
    for (final node in children) {
      if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        // Do not touch existing links or non-text elements
        if (tag == 'a' || tag == 'script' || tag == 'style' || tag == 'head') {
          continue;
        }
        _linkNodes(node, normalizedTitles);
      } else if (node is dom.Text) {
        final text = node.text;
        if (text.trim().length < 3) continue;

        final replacementHtml = _convertTextToLinks(text, normalizedTitles);
        if (replacementHtml != null) {
          final frag = html_parser.parseFragment(replacementHtml);
          final idx = parent.nodes.indexOf(node);
          if (idx != -1) {
            node.remove();
            final newNodes = List<dom.Node>.from(frag.nodes);
            for (int j = 0; j < newNodes.length; j++) {
              parent.nodes.insert(idx + j, newNodes[j]);
            }
          }
        }
      }
    }
  }

  static String? _convertTextToLinks(String text, Map<String, int> normalizedTitles) {
    final lines = text.split('\n');
    bool anyChanged = false;
    final outLines = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.length < 3) {
        outLines.add(_escapeHtml(line));
        continue;
      }

      // 1. Table of contents line (e.g. "Chapter 3: Networking ....... 45" or chapter title + number)
      final tocMatch = _tocLineRegex.firstMatch(trimmed);
      if (tocMatch != null && !trimmed.contains(',')) {
        final labelRaw = tocMatch.group(1)!;
        final pageStr = tocMatch.group(2)!;
        final cleanLabel = labelRaw.replaceAll(RegExp(r'[.\u2024\u2026·•_-]+$'), '').trim();
        final matchedChapter = _findChapterByTitle(cleanLabel, normalizedTitles);
        if (matchedChapter != null || RegExp(r'[.\u2024\u2026·•_-]{2,}').hasMatch(trimmed)) {
          final href = matchedChapter != null
              ? 'fepub-chapter://$matchedChapter'
              : 'fepub-page://$pageStr';
          anyChanged = true;
          final leadingSpace = line.substring(0, line.indexOf(trimmed));
          outLines.add('$leadingSpace<a href="$href">${_escapeHtml(trimmed)}</a>');
          continue;
        }
      }

      // 2. Index line (e.g. "Flutter, 12, 45–48, 102" or "Sockets 34")
      final idxMatch = _indexLineRegex.firstMatch(trimmed);
      if (idxMatch != null) {
        final termRaw = idxMatch.group(1)!;
        final numsPart = idxMatch.group(2)!;
        final pages = _extractPageNumbersFromPart(numsPart);
        if (pages.isNotEmpty) {
          anyChanged = true;
          final leadingSpace = line.substring(0, line.indexOf(trimmed));
          final cleanTerm = termRaw.replaceAll(RegExp(r'[.\u2024\u2026·•,]+$'), '').trim();
          final pagesParam = pages.join(',');
          final termHref = pages.length == 1
              ? 'fepub-page://${pages.first}'
              : 'fepub-index://${Uri.encodeComponent(cleanTerm)}?pages=$pagesParam';

          final linkedNums = numsPart.replaceAllMapped(
            RegExp(r'(\d{1,4})(\s*[-–—]\s*\d{1,4})?'),
            (m) {
              final numStr = m.group(1)!;
              final fullStr = m.group(0)!;
              return '<a href="fepub-page://$numStr">${_escapeHtml(fullStr)}</a>';
            },
          );

          final separator = trimmed.substring(termRaw.length, trimmed.length - numsPart.length);
          outLines.add(
            '$leadingSpace<a href="$termHref">${_escapeHtml(termRaw)}</a>${_escapeHtml(separator)}$linkedNums',
          );
          continue;
        }
      }

      // 3. Generic TOC line without leader dots or title match
      if (tocMatch != null) {
        final pageStr = tocMatch.group(2)!;
        anyChanged = true;
        final leadingSpace = line.substring(0, line.indexOf(trimmed));
        outLines.add('$leadingSpace<a href="fepub-page://$pageStr">${_escapeHtml(trimmed)}</a>');
        continue;
      }

      outLines.add(_escapeHtml(line));
    }

    return anyChanged ? outLines.join('\n') : null;
  }

  static String _escapeHtml(String s) {
    return s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
  }

  /// Resolves the visible PDF page number (1-based) from the viewport's vertical
  /// visible range and the top/bottom bounds of each page.
  ///
  /// Fixes `pdfrx`'s sticky page logic in cases where the user stopped or paused
  /// TTS on page N (e.g. Copyright) and scrolled down so that the top of the next
  /// page (N+1, e.g. Introduction) is visible on screen.
  static int resolveVisiblePdfPage({
    required double viewportTop,
    required double viewportBottom,
    required List<({double top, double bottom})> pageBounds,
    required int fallbackSivu,
    int? edellinenTtsSivu,
  }) {
    if (pageBounds.isEmpty) return fallbackSivu;
    final double vh = viewportBottom - viewportTop;
    if (vh <= 0) {
      return fallbackSivu.clamp(1, pageBounds.length);
    }

    final List<({int pageNum, double top, double bottom, double overlap, double coverage})>
        visible = [];
    for (int i = 0; i < pageBounds.length; i++) {
      final b = pageBounds[i];
      final double ovTop = b.top > viewportTop ? b.top : viewportTop;
      final double ovBot = b.bottom < viewportBottom ? b.bottom : viewportBottom;
      final double overlap = ovBot - ovTop;
      if (overlap > 0.5) {
        visible.add((
          pageNum: i + 1,
          top: b.top,
          bottom: b.bottom,
          overlap: overlap,
          coverage: (overlap / vh).clamp(0.0, 1.0),
        ));
      }
    }

    if (visible.isEmpty) {
      return fallbackSivu.clamp(1, pageBounds.length);
    }
    if (visible.length == 1) {
      return visible.first.pageNum;
    }

    // 1. If the user stopped/paused TTS on `edellinenTtsSivu` and scrolled down
    // so that the top of the next page is clearly visible on screen:
    if (edellinenTtsSivu != null && edellinenTtsSivu > 0) {
      final prevVisible = visible.where((p) => p.pageNum == edellinenTtsSivu).toList();
      final bool prevTopScrolledOff =
          prevVisible.isEmpty || prevVisible.first.top < viewportTop - 4.0;

      for (final p in visible) {
        if (p.pageNum > edellinenTtsSivu) {
          final bool topVisible = p.top >= viewportTop - 2.0 && p.top < viewportBottom;
          if (topVisible &&
              ((prevTopScrolledOff && p.coverage >= 0.12) || p.coverage >= 0.30)) {
            return p.pageNum;
          }
        }
      }
    }

    // 2. If the top edge of the upper visible page has already scrolled off screen
    // and the top edge of the lower page is visible covering a significant portion (>= 35%),
    // the user has moved on to reading the new page.
    final first = visible.first;
    if (first.top < viewportTop - 4.0) {
      for (int i = 1; i < visible.length; i++) {
        final next = visible[i];
        final bool topVisible = next.top >= viewportTop - 2.0 && next.top < viewportBottom;
        if (topVisible && next.coverage >= 0.35) {
          return next.pageNum;
        }
      }
    }

    // 3. Otherwise choose the page that covers the largest portion of the viewport.
    var best = visible.first;
    for (int i = 1; i < visible.length; i++) {
      final cand = visible[i];
      if (cand.overlap > best.overlap + 1.0) {
        best = cand;
      } else if ((cand.overlap - best.overlap).abs() <= 1.0 &&
          edellinenTtsSivu != null &&
          best.pageNum == edellinenTtsSivu &&
          cand.pageNum > edellinenTtsSivu) {
        best = cand;
      }
    }
    return best.pageNum;
  }
}
