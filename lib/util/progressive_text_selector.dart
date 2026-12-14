import 'package:flutter/material.dart';
import 'app_locale_service.dart';

enum SelectionUnit {
  word,
  sentence,
  paragraph,
  headingSection,
}

class ProgressiveSelectionResult {
  final String selectedText;
  final String noticeText;
  final String levelText;
  final SelectionUnit unit;
  final int sentenceCount;
  final int paragraphCount;
  final int wordCount;
  final bool canShrink;
  final bool canExpand;
  final bool canShiftLeft;
  final bool canShiftRight;
  final int startOffset;
  final int endOffset;

  ProgressiveSelectionResult({
    required this.selectedText,
    required this.noticeText,
    required this.levelText,
    this.unit = SelectionUnit.word,
    required this.sentenceCount,
    required this.paragraphCount,
    required this.wordCount,
    required this.canShrink,
    required this.canExpand,
    this.canShiftLeft = false,
    this.canShiftRight = false,
    this.startOffset = 0,
    this.endOffset = 0,
  });
}

class TextParagraph {
  final int paragraphIndex;
  final String text;
  final List<String> sentences;

  TextParagraph({
    required this.paragraphIndex,
    required this.text,
    required this.sentences,
  });
}

class TextSelectionScope {
  final String fullText;
  final List<TextParagraph> paragraphs;

  TextSelectionScope({required this.fullText, required this.paragraphs});

  factory TextSelectionScope.fromText(String text) {
    final rawParas = text.split(RegExp(r'\n\s*\n+'));
    List<TextParagraph> paras = [];
    int pCounter = 0;
    for (int i = 0; i < rawParas.length; i++) {
      final pText = rawParas[i].trim();
      if (pText.isEmpty) continue;

      // Etsitään lauseet: päättyvät pisteeseen, huutomerkkiin tai kysymysmerkkiin
      final sentenceRegex = RegExp(r'[^.!?]+[.!?]+(?:\s+|$)|[^.!?]+$');
      final matches = sentenceRegex.allMatches(pText);
      List<String> sentences = [];
      for (final m in matches) {
        final s = m.group(0)?.trim() ?? '';
        if (s.isNotEmpty) sentences.add(s);
      }
      if (sentences.isEmpty) sentences.add(pText);

      paras.add(TextParagraph(
        paragraphIndex: pCounter++,
        text: pText,
        sentences: sentences,
      ));
    }
    return TextSelectionScope(fullText: text, paragraphs: paras);
  }
}

class ProgressiveTextSelector {
  int _currentParagraphIndex = 0;
  int _startSentenceIndex = 0;
  int _endSentenceIndex = 0;
  int _startParagraphIndex = 0;
  int _endParagraphIndex = 0;
  bool _isParagraphMode = false;
  bool _hasActiveSelection = false;
  DateTime _lastLongPressTime = DateTime.fromMillisecondsSinceEpoch(0);

  // Tarkka merkkipohjainen valintatila (EPUB + PDF + sana/lause/kappale/otsikon kappaleet + << / >> -siirrot)
  String _rangeFullText = '';
  List<({int start, int end})> _words = const [];
  List<({int start, int end})> _sentences = const [];
  List<({int start, int end})> _paragraphs = const [];
  List<({int start, int end})> _headingSections = const [];
  SelectionUnit _unitMode = SelectionUnit.word;
  int _unitStart = 0;
  int _unitEnd = 0;
  bool _hasRangeSelection = false;

  bool get hasActiveSelection => _hasActiveSelection || _hasRangeSelection;
  bool get hasRangeSelection => _hasRangeSelection;

  void reset() {
    _currentParagraphIndex = 0;
    _startSentenceIndex = 0;
    _endSentenceIndex = 0;
    _startParagraphIndex = 0;
    _endParagraphIndex = 0;
    _isParagraphMode = false;
    _hasActiveSelection = false;
    _rangeFullText = '';
    _words = const [];
    _sentences = const [];
    _paragraphs = const [];
    _headingSections = const [];
    _unitMode = SelectionUnit.word;
    _unitStart = 0;
    _unitEnd = 0;
    _hasRangeSelection = false;
  }

  static List<({int start, int end})> _tokenize(String text, RegExp regex) {
    final res = <({int start, int end})>[];
    for (final m in regex.allMatches(text)) {
      final s = m.group(0)?.trim() ?? '';
      if (s.isEmpty) continue;
      int a = m.start;
      int b = m.end;
      while (a < b && text[a].trim().isEmpty) {
        a++;
      }
      while (b > a && text[b - 1].trim().isEmpty) {
        b--;
      }
      if (b > a) {
        res.add((start: a, end: b));
      }
    }
    return res;
  }

  static bool _isHeadingLine(String line) {
    final t = line.trim();
    if (t.isEmpty || t.length > 100 || t.contains('\n')) return false;
    final words = t.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words == 0 || words > 12) return false;
    if (!RegExp(r'\p{L}', unicode: true).hasMatch(t)) return false;
    if (!RegExp(r'^[\p{Lu}\p{N}]', unicode: true).hasMatch(t)) return false;
    final lastChar = t[t.length - 1];
    if (lastChar == '.' ||
        lastChar == ',' ||
        lastChar == ';' ||
        lastChar == '!' ||
        lastChar == '?' ||
        lastChar == '…') {
      return false;
    }
    return true;
  }

  /// Jakaa tekstin kappaleisiin tyhjien rivien (`\n\s*\n`) perusteella,
  /// tai jos tyhjiä rivejä ei ole (esim. EPUB-tekstierottelu), kappaleen
  /// lopettavien rivinvaihtojen ja otsikoiden perusteella.
  static List<({int start, int end})> _tokenizeParagraphs(String text) {
    final res = <({int start, int end})>[];
    final sepRegex = RegExp(r'\n\s*\n+');

    void lisaaTrimmatty(int rawStart, int rawEnd) {
      int a = rawStart;
      int b = rawEnd;
      while (a < b && text[a].trim().isEmpty) {
        a++;
      }
      while (b > a && text[b - 1].trim().isEmpty) {
        b--;
      }
      if (b > a) {
        res.add((start: a, end: b));
      }
    }

    if (sepRegex.hasMatch(text)) {
      int pos = 0;
      for (final m in sepRegex.allMatches(text)) {
        if (m.start > pos) {
          lisaaTrimmatty(pos, m.start);
        }
        pos = m.end;
      }
      if (pos < text.length) {
        lisaaTrimmatty(pos, text.length);
      }
      return res;
    }

    // Yksittäisillä rivinvaihdoilla eroteltu teksti (esim. EPUB valmisteleTekstiPuheeksi)
    int paraStart = 0;
    int lineStart = 0;
    while (lineStart < text.length) {
      final nl = text.indexOf('\n', lineStart);
      final lineEnd = nl == -1 ? text.length : nl;
      final line = text.substring(lineStart, lineEnd).trim();
      final nextStart = nl == -1 ? text.length : nl + 1;

      if (nl == -1) {
        break;
      }

      final nextNl = text.indexOf('\n', nextStart);
      final nextLine = text
          .substring(nextStart, nextNl == -1 ? text.length : nextNl)
          .trim();

      bool breakAfterLine = false;
      if (line.isNotEmpty) {
        final lastCh = line[line.length - 1];
        if (lastCh == '.' ||
            lastCh == '!' ||
            lastCh == '?' ||
            lastCh == '…' ||
            lastCh == ':') {
          breakAfterLine = true;
        } else if (_isHeadingLine(line) &&
            (nextLine.isEmpty ||
                RegExp(r'^[\p{Lu}\p{N}"\x27«(]', unicode: true)
                    .hasMatch(nextLine))) {
          breakAfterLine = true;
        } else if (_isHeadingLine(nextLine)) {
          breakAfterLine = true;
        }
      }

      if (breakAfterLine) {
        lisaaTrimmatty(paraStart, lineEnd);
        paraStart = nextStart;
      }
      lineStart = nextStart;
    }
    if (paraStart < text.length) {
      lisaaTrimmatty(paraStart, text.length);
    }
    return res;
  }

  /// Ryhmittelee tekstin otsikoittain (`otsikon kappaleet`): kukin otsikko ja
  /// sitä seuraavat leipätekstikappaleet muodostavat yhden valintayksikön.
  static List<({int start, int end})> _tokenizeHeadingSections(
    String text,
    List<({int start, int end})> paragraphs,
  ) {
    if (paragraphs.isEmpty) return const [];

    final List<int> headingStarts = [];
    bool prevWasHeading = false;

    for (int i = 0; i < paragraphs.length; i++) {
      final p = paragraphs[i];
      final pText = text.substring(p.start, p.end);
      final nlIdx = pText.indexOf('\n');

      bool isHeading = false;
      if (nlIdx == -1) {
        isHeading = _isHeadingLine(pText);
      } else {
        final firstLine = pText.substring(0, nlIdx).trim();
        final rest = pText.substring(nlIdx + 1).trim();
        if (rest.isNotEmpty &&
            _isHeadingLine(firstLine) &&
            RegExp(r'^[\p{Lu}\p{N}"\x27«(]', unicode: true).hasMatch(rest)) {
          // Otsikkorivi ja leipäteksti samassa kappalelohkossa
          if (!prevWasHeading) {
            headingStarts.add(p.start);
          }
          prevWasHeading = false;
          continue;
        }
      }

      if (isHeading) {
        if (!prevWasHeading) {
          headingStarts.add(p.start);
        }
        prevWasHeading = true;
      } else {
        prevWasHeading = false;
      }
    }

    if (headingStarts.isEmpty) {
      return [(start: paragraphs.first.start, end: paragraphs.last.end)];
    }

    final res = <({int start, int end})>[];
    if (paragraphs.first.start < headingStarts.first) {
      // Ennen ensimmäistä otsikkoa olevat kappaleet omana alkulohkonaan
      int endBefore = paragraphs.first.end;
      for (final p in paragraphs) {
        if (p.start < headingStarts.first) {
          endBefore = p.end;
        } else {
          break;
        }
      }
      res.add((start: paragraphs.first.start, end: endBefore));
    }

    for (int i = 0; i < headingStarts.length; i++) {
      final secStart = headingStarts[i];
      final nextStart =
          (i + 1 < headingStarts.length) ? headingStarts[i + 1] : text.length + 1;
      int secEnd = secStart;
      for (final p in paragraphs) {
        if (p.start >= secStart && p.start < nextStart) {
          secEnd = p.end;
        }
      }
      if (secEnd > secStart) {
        res.add((start: secStart, end: secEnd));
      }
    }

    return res.isEmpty
        ? [(start: paragraphs.first.start, end: paragraphs.last.end)]
        : res;
  }

  /// Jakaa tekstin lauseisiin niin, että yksittäinen rivinvaihto (`\n`) ei
  /// katkaise lausetta kesken rivin — lause päättyy vasta lauseenlopetusmerkkiin
  /// (`.`, `!`, `?`, `…`) tai kappaleenvaihtoon.
  static List<({int start, int end})> _tokenizeSentences(
    String text,
    List<({int start, int end})> paragraphs,
  ) {
    final res = <({int start, int end})>[];
    const closingChars = '"\'”’)]»';

    void lisaaTrimmatty(int rawStart, int rawEnd) {
      int a = rawStart;
      int b = rawEnd;
      while (a < b && text[a].trim().isEmpty) {
        a++;
      }
      while (b > a && text[b - 1].trim().isEmpty) {
        b--;
      }
      if (b > a) {
        res.add((start: a, end: b));
      }
    }

    for (final para in paragraphs) {
      int sentStart = para.start;
      int i = para.start;
      while (i < para.end) {
        final ch = text[i];
        if (ch == '.' || ch == '!' || ch == '?' || ch == '…') {
          // Ohitetaan desimaaliluvut ja versionumerot esim. 3.14
          if (ch == '.' &&
              i > para.start &&
              i + 1 < para.end &&
              RegExp(r'\d').hasMatch(text[i - 1]) &&
              RegExp(r'\d').hasMatch(text[i + 1])) {
            i++;
            continue;
          }
          // Ohitetaan numeroitu otsikko-/listanumero lauseen alussa esim. "1. Introduction"
          if (ch == '.' &&
              RegExp(r'^\d{1,3}$').hasMatch(text.substring(sentStart, i).trim())) {
            i++;
            continue;
          }
          // Kulutetaan peräkkäiset pisteet/merkinnät (esim. "..." tai "?!") ja sulkevat lainausmerkit
          int endIdx = i + 1;
          while (endIdx < para.end &&
              (text[endIdx] == '.' ||
                  text[endIdx] == '!' ||
                  text[endIdx] == '?' ||
                  text[endIdx] == '…')) {
            endIdx++;
          }
          while (endIdx < para.end && closingChars.contains(text[endIdx])) {
            endIdx++;
          }
          // Lause päättyy, jos lopetusmerkin jälkeen on välilyönti/rivinvaihto tai kappaleen loppu
          if (endIdx >= para.end || text[endIdx].trim().isEmpty) {
            lisaaTrimmatty(sentStart, endIdx);
            sentStart = endIdx;
            i = endIdx;
            continue;
          }
        }
        i++;
      }
      if (sentStart < para.end) {
        lisaaTrimmatty(sentStart, para.end);
      }
    }
    return res;
  }

  /// Alustaa merkkialuevalinnan annetusta tekstistä (`fullText`) ja maalatusta
  /// tekstinpätkästä (`selectedText`). Tukee laajennusta (`+ Laajenna` / `>`),
  /// supistusta (`- Vähennä` / `<`) ja siirtoa (`<<` / `>>`) saman yksikön verran.
  ProgressiveSelectionResult? initFromSelection({
    required String fullText,
    required String selectedText,
    int? hintOffset,
  }) {
    final cleanSel = selectedText.trim();
    if (fullText.trim().isEmpty || cleanSel.isEmpty) return null;

    _rangeFullText = fullText;
    _words = _tokenize(fullText, RegExp(r'\S+'));
    _paragraphs = _tokenizeParagraphs(fullText);
    if (_words.isEmpty) return null;
    if (_paragraphs.isEmpty) {
      _paragraphs = [(start: _words.first.start, end: _words.last.end)];
    }
    _sentences = _tokenizeSentences(fullText, _paragraphs);
    if (_sentences.isEmpty) {
      _sentences = [(start: _words.first.start, end: _words.last.end)];
    }
    _headingSections = _tokenizeHeadingSections(fullText, _paragraphs);

    int selStart = -1;
    int selEnd = -1;

    // 1. Jos hintOffset on annettu ja osuu lähelle selectedTextiä, haetaan lähin osuma
    final lowerFull = fullText.toLowerCase();
    final needle = cleanSel.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final firstWord = needle.split(' ').first;
    final List<int> candidates = [];
    int pos = 0;
    final probe = needle.length > 40 ? needle.substring(0, 40) : needle;
    while (probe.isNotEmpty) {
      final idx = lowerFull.indexOf(probe, pos);
      if (idx == -1) break;
      candidates.add(idx);
      pos = idx + probe.length;
    }
    if (candidates.isEmpty && firstWord.length >= 2) {
      pos = 0;
      while (true) {
        final idx = lowerFull.indexOf(firstWord, pos);
        if (idx == -1) break;
        candidates.add(idx);
        pos = idx + firstWord.length;
      }
    }

    if (candidates.isNotEmpty) {
      if (hintOffset != null && hintOffset >= 0) {
        candidates.sort((a, b) => (a - hintOffset).abs().compareTo((b - hintOffset).abs()));
      }
      selStart = candidates.first;
      selEnd = (selStart + cleanSel.length).clamp(selStart + 1, fullText.length);
    } else if (hintOffset != null && hintOffset >= 0 && hintOffset < fullText.length) {
      selStart = hintOffset;
      selEnd = (hintOffset + cleanSel.length).clamp(selStart + 1, fullText.length);
    } else {
      return null;
    }

    int wStart = 0;
    int wEnd = 0;
    for (int i = 0; i < _words.length; i++) {
      if (_words[i].end > selStart) {
        wStart = i;
        break;
      }
    }
    wEnd = wStart;
    for (int i = wStart; i < _words.length; i++) {
      if (_words[i].start < selEnd) {
        wEnd = i;
      } else {
        break;
      }
    }

    _unitMode = SelectionUnit.word;
    _unitStart = wStart;
    _unitEnd = wEnd.clamp(wStart, _words.length - 1);
    _hasRangeSelection = true;
    return _buildRangeResult();
  }

  /// Vaihtaa loogisen valintayksikön (`sana`, `lause`, `kappale`, `otsikon kappaleet`)
  /// säilyttäen valinnan alkukohdan ja valiten yhden uuden yksikön tästä kohdasta.
  ProgressiveSelectionResult? setSelectionUnit(SelectionUnit unit) {
    if (!_hasRangeSelection || _words.isEmpty) return null;
    if (_unitMode == unit) return _buildRangeResult();

    final curList = _unitListForMode;
    final int anchorChar = curList.isNotEmpty
        ? curList[_unitStart.clamp(0, curList.length - 1)].start
        : _words.first.start;

    _unitMode = unit;
    final newList = _unitListForMode;
    if (newList.isEmpty) return _buildRangeResult();

    final idx = _findUnitIndex(newList, anchorChar);
    _unitStart = idx;
    _unitEnd = idx;
    return _buildRangeResult();
  }

  /// Lisää valittujen yksiköiden määrää yhdellä (`>` / `+ Laajenna`).
  ProgressiveSelectionResult? expandSelection() {
    if (!_hasRangeSelection || _words.isEmpty) return null;
    final list = _unitListForMode;
    if (list.isEmpty) return null;

    if (_unitEnd + 1 < list.length) {
      _unitEnd++;
    } else if (_unitStart > 0) {
      _unitStart--;
    }
    return _buildRangeResult();
  }

  /// Vähentää valittujen yksiköiden määrää yhdellä (`<` / `Vähennä`).
  ProgressiveSelectionResult? shrinkSelection() {
    if (!_hasRangeSelection || _words.isEmpty) return null;
    if (_unitEnd > _unitStart) {
      _unitEnd--;
    }
    return _buildRangeResult();
  }

  /// Siirtää valittua kohtaa saman yksikön verran vasemmalle (`<<`).
  ProgressiveSelectionResult? shiftSelectionLeft() {
    if (!_hasRangeSelection) return null;
    final spanCount = (_unitEnd - _unitStart + 1).clamp(1, 999);
    if (_unitStart <= 0) return _buildRangeResult();
    final newStart = (_unitStart - spanCount).clamp(0, _unitStart);
    final newEnd = (newStart + spanCount - 1).clamp(newStart, _unitListForMode.length - 1);
    _unitStart = newStart;
    _unitEnd = newEnd;
    return _buildRangeResult();
  }

  /// Siirtää valittua kohtaa saman yksikön verran oikealle (`>>`).
  ProgressiveSelectionResult? shiftSelectionRight() {
    if (!_hasRangeSelection) return null;
    final list = _unitListForMode;
    if (list.isEmpty) return null;
    final spanCount = (_unitEnd - _unitStart + 1).clamp(1, 999);
    if (_unitEnd >= list.length - 1) return _buildRangeResult();
    final newEnd = (_unitEnd + spanCount).clamp(_unitEnd, list.length - 1);
    final newStart = (newEnd - spanCount + 1).clamp(0, newEnd);
    _unitStart = newStart;
    _unitEnd = newEnd;
    return _buildRangeResult();
  }

  List<({int start, int end})> get _unitListForMode {
    switch (_unitMode) {
      case SelectionUnit.word:
        return _words;
      case SelectionUnit.sentence:
        return _sentences;
      case SelectionUnit.paragraph:
        return _paragraphs;
      case SelectionUnit.headingSection:
        return _headingSections;
    }
  }

  static int _findUnitIndex(List<({int start, int end})> units, int charOffset) {
    if (units.isEmpty) return 0;
    for (int i = 0; i < units.length; i++) {
      if (units[i].end > charOffset) return i;
    }
    return units.length - 1;
  }

  ProgressiveSelectionResult _buildRangeResult() {
    final list = _unitListForMode;
    final sIdx = _unitStart.clamp(0, list.length - 1);
    final eIdx = _unitEnd.clamp(sIdx, list.length - 1);
    final charStart = list[sIdx].start;
    final charEnd = list[eIdx].end;
    final text = _rangeFullText.substring(charStart, charEnd).trim();
    final count = eIdx - sIdx + 1;
    final wordCount = _countWords(text);

    final String level;
    switch (_unitMode) {
      case SelectionUnit.word:
        level = count == 1 ? '1 sana' : '$count sanaa';
      case SelectionUnit.sentence:
        level = count == 1 ? '1 lause' : '$count lausetta';
      case SelectionUnit.paragraph:
        level = count == 1 ? '1 kappale' : '$count kappaletta';
      case SelectionUnit.headingSection:
        level = count == 1 ? '1 otsikon kappaleet' : '$count otsikon kappaleet';
    }

    final bool canShrink = count > 1;
    final bool canExpand = sIdx > 0 || eIdx < list.length - 1;
    final bool canShiftLeft = sIdx > 0;
    final bool canShiftRight = eIdx < list.length - 1;

    return ProgressiveSelectionResult(
      selectedText: text,
      noticeText: 'Valittu: $level ($wordCount sanaa)',
      levelText: level,
      unit: _unitMode,
      sentenceCount: _unitMode == SelectionUnit.sentence ? count : 1,
      paragraphCount: _unitMode == SelectionUnit.paragraph ? count : 1,
      wordCount: wordCount,
      canShrink: canShrink,
      canExpand: canExpand,
      canShiftLeft: canShiftLeft,
      canShiftRight: canShiftRight,
      startOffset: charStart,
      endOffset: charEnd,
    );
  }

  /// Valitsee heti tasan 1 lauseen kohdistuskohdasta (tuplatapautus tai 1. pitkä painallus)
  ProgressiveSelectionResult selectSentence({
    required TextSelectionScope scope,
    int? focusParagraphIndex,
    int? focusSentenceIndex,
  }) {
    if (scope.paragraphs.isEmpty) {
      return _emptyResult();
    }

    _currentParagraphIndex = (focusParagraphIndex ?? 0).clamp(0, scope.paragraphs.length - 1);
    final p = scope.paragraphs[_currentParagraphIndex];
    final sIdx = (focusSentenceIndex ?? 0).clamp(0, p.sentences.length - 1);

    _startSentenceIndex = sIdx;
    _endSentenceIndex = sIdx;
    _startParagraphIndex = _currentParagraphIndex;
    _endParagraphIndex = _currentParagraphIndex;
    _isParagraphMode = false;
    _hasActiveSelection = true;
    _lastLongPressTime = DateTime.now();

    return _buildResult(scope);
  }

  /// Laajentaa valintaa [+] askeleella:
  /// Lausemoodissa: +2 ympäröivää lausetta (tai koko kappale)
  /// Kappalemoodissa: +2 ympäröivää kappaletta
  ProgressiveSelectionResult expand({required TextSelectionScope scope}) {
    if (scope.paragraphs.isEmpty) return _emptyResult();
    if (!_hasActiveSelection) {
      return selectSentence(scope: scope);
    }

    final p = scope.paragraphs[_currentParagraphIndex];

    if (!_isParagraphMode) {
      final newStart = (_startSentenceIndex - 1).clamp(0, p.sentences.length - 1);
      final newEnd = (_endSentenceIndex + 1).clamp(0, p.sentences.length - 1);

      if (newStart == 0 && newEnd == p.sentences.length - 1) {
        _isParagraphMode = true;
        _startParagraphIndex = _currentParagraphIndex;
        _endParagraphIndex = _currentParagraphIndex;
      } else {
        _startSentenceIndex = newStart;
        _endSentenceIndex = newEnd;
      }
    } else {
      final newStartP = (_startParagraphIndex - 1).clamp(0, scope.paragraphs.length - 1);
      final newEndP = (_endParagraphIndex + 1).clamp(0, scope.paragraphs.length - 1);
      _startParagraphIndex = newStartP;
      _endParagraphIndex = newEndP;
    }

    return _buildResult(scope);
  }

  /// Supistaa valintaa [–] askeleella:
  /// Kappalemoodissa: supistaa kappaleita tai palaa lausemoodiin
  /// Lausemoodissa: supistaa 2 lausetta
  ProgressiveSelectionResult shrink({required TextSelectionScope scope}) {
    if (scope.paragraphs.isEmpty) return _emptyResult();
    if (!_hasActiveSelection) return _emptyResult();

    final p = scope.paragraphs[_currentParagraphIndex];

    if (_isParagraphMode) {
      if (_startParagraphIndex < _endParagraphIndex) {
        _startParagraphIndex = (_startParagraphIndex + 1).clamp(0, _endParagraphIndex);
        _endParagraphIndex = (_endParagraphIndex - 1).clamp(_startParagraphIndex, scope.paragraphs.length - 1);
      } else {
        // Palataan lausemoodiin
        _isParagraphMode = false;
        _startSentenceIndex = 0;
        _endSentenceIndex = (p.sentences.length - 1).clamp(0, p.sentences.length - 1);
      }
    } else {
      if (_startSentenceIndex < _endSentenceIndex) {
        _startSentenceIndex = (_startSentenceIndex + 1).clamp(0, _endSentenceIndex);
        _endSentenceIndex = (_endSentenceIndex - 1).clamp(_startSentenceIndex, p.sentences.length - 1);
      }
    }

    return _buildResult(scope);
  }

  /// Käsittelee peräkkäiset painallukset
  ProgressiveSelectionResult processLongPress({
    required TextSelectionScope scope,
    int? focusParagraphIndex,
    int? focusSentenceIndex,
  }) {
    if (scope.paragraphs.isEmpty) return _emptyResult();

    final now = DateTime.now();
    final isConsecutive = now.difference(_lastLongPressTime) < const Duration(milliseconds: 5000);
    _lastLongPressTime = now;

    if (!isConsecutive || !_hasActiveSelection) {
      return selectSentence(
        scope: scope,
        focusParagraphIndex: focusParagraphIndex,
        focusSentenceIndex: focusSentenceIndex,
      );
    } else {
      return expand(scope: scope);
    }
  }

  ProgressiveSelectionResult _buildResult(TextSelectionScope scope) {
    if (!_isParagraphMode) {
      final p = scope.paragraphs[_currentParagraphIndex];
      final sentences = p.sentences.sublist(_startSentenceIndex, _endSentenceIndex + 1);
      final text = sentences.join(' ');
      final sCount = sentences.length;
      final words = _countWords(text);

      final level = sCount == 1 ? '1 lause' : '$sCount lausetta';
      final canShrink = _startSentenceIndex < _endSentenceIndex;
      final canExpand = true;

      return ProgressiveSelectionResult(
        selectedText: text,
        noticeText: 'Valittu: $level ($words sanaa)',
        levelText: level,
        sentenceCount: sCount,
        paragraphCount: 1,
        wordCount: words,
        canShrink: canShrink,
        canExpand: canExpand,
      );
    } else {
      final paras = scope.paragraphs.sublist(_startParagraphIndex, _endParagraphIndex + 1);
      final text = paras.map((e) => e.text).join('\n\n');
      final pCount = paras.length;
      final words = _countWords(text);

      final level = pCount == 1 ? '1 kappale' : '$pCount kappaletta';
      final canShrink = true;
      final canExpand = _startParagraphIndex > 0 || _endParagraphIndex < scope.paragraphs.length - 1;

      return ProgressiveSelectionResult(
        selectedText: text,
        noticeText: 'Valittu: $level ($words sanaa)',
        levelText: level,
        sentenceCount: paras.fold<int>(0, (sum, p) => sum + p.sentences.length),
        paragraphCount: pCount,
        wordCount: words,
        canShrink: canShrink,
        canExpand: canExpand,
      );
    }
  }

  ProgressiveSelectionResult _emptyResult() {
    return ProgressiveSelectionResult(
      selectedText: '',
      noticeText: 'Ei valittavaa tekstiä',
      levelText: '0',
      sentenceCount: 0,
      paragraphCount: 0,
      wordCount: 0,
      canShrink: false,
      canExpand: false,
    );
  }

  /// Laskee valitun tekstin koon ja muodostaa ilmoitustekstin
  static String muodostaIlmoitusteksti(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return 'Ei valintaa';

    final sanat = _countWords(clean);
    final kappaleet = clean.split(RegExp(r'\n\s*\n+')).where((k) => k.trim().isNotEmpty).length;
    final lauseet = clean.split(RegExp(r'[.!?]+(?:\s+|\n+|$)')).where((l) => l.trim().isNotEmpty).length;

    if (kappaleet > 1) {
      return 'Valittu: $kappaleet tekstikappaletta ($sanat sanaa)';
    } else if (kappaleet == 1 && lauseet > 1) {
      return 'Valittu: $lauseet lausetta ($sanat sanaa)';
    } else if (lauseet <= 1 && sanat > 1) {
      return 'Valittu: 1 lause ($sanat sanaa)';
    } else {
      return 'Valittu: $sanat sanaa';
    }
  }

  static int _countWords(String text) {
    return text.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).length;
  }
}

/// Kelluva lausesäätimen ja pikatoimintojen ohjauspaneeli näytön alareunaan
class SelectionControlPanel extends StatelessWidget {
  final ProgressiveSelectionResult? result;
  final ValueChanged<SelectionUnit>? onUnitChanged;
  final VoidCallback? onExpand;
  final VoidCallback? onShrink;
  final VoidCallback? onShiftLeft;
  final VoidCallback? onShiftRight;
  final VoidCallback? onCopy;
  final VoidCallback? onWebSearch;
  final VoidCallback? onAiSearch;
  final VoidCallback? onTranslate;
  final VoidCallback? onReadFromHere;
  final VoidCallback? onBookmark;
  final VoidCallback? onMetaotsikko;
  final VoidCallback? onDismiss;

  const SelectionControlPanel({
    super.key,
    required this.result,
    this.onUnitChanged,
    this.onExpand,
    this.onShrink,
    this.onShiftLeft,
    this.onShiftRight,
    this.onCopy,
    this.onWebSearch,
    this.onAiSearch,
    this.onTranslate,
    this.onReadFromHere,
    this.onBookmark,
    this.onMetaotsikko,
    this.onDismiss,
  });

  static String _unitLabel(SelectionUnit unit) {
    switch (unit) {
      case SelectionUnit.word:
        return AppLocaleService.t('unitWord');
      case SelectionUnit.sentence:
        return AppLocaleService.t('unitSentence');
      case SelectionUnit.paragraph:
        return AppLocaleService.t('unitParagraph');
      case SelectionUnit.headingSection:
        return AppLocaleService.t('unitHeadingSection');
    }
  }

  Widget _buildUnitPill(BuildContext context) {
    final pillContent = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.blueAccent.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Colors.blueAccent.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              result!.levelText,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.amberAccent,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (onUnitChanged != null) ...[
            const SizedBox(width: 2),
            const Icon(Icons.arrow_drop_down, color: Colors.amberAccent, size: 18),
          ],
        ],
      ),
    );

    if (onUnitChanged == null) {
      return Flexible(child: pillContent);
    }

    return Flexible(
      child: PopupMenuButton<SelectionUnit>(
        tooltip: 'Vaihda valintayksikköä',
        color: const Color(0xFF262B36),
        initialValue: result!.unit,
        onSelected: onUnitChanged,
        itemBuilder: (context) => SelectionUnit.values.map((u) {
          final isSelected = u == result!.unit;
          return PopupMenuItem<SelectionUnit>(
            value: u,
            child: Row(
              children: [
                Icon(
                  isSelected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 16,
                  color: isSelected ? Colors.amberAccent : Colors.white54,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _unitLabel(u),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isSelected ? Colors.amberAccent : Colors.white,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
        child: pillContent,
      ),
    );
  }

  Widget _buildArrowButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool enabled = true,
  }) {
    final bool active = enabled && onPressed != null;
    return Material(
      color: active
          ? Colors.blueAccent.withValues(alpha: 0.22)
          : Colors.white.withValues(alpha: 0.04),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: active ? onPressed : null,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 42,
            height: 38,
            child: Icon(
              icon,
              size: 24,
              color: active ? Colors.lightBlueAccent : Colors.white24,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (result == null || result!.selectedText.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    return Positioned(
      bottom: 20,
      left: 12,
      right: 12,
      child: Center(
        child: Material(
          elevation: 10,
          borderRadius: BorderRadius.circular(16),
          color: const Color(0xFF1E222B),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 500),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.4), width: 1.2),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Ylärivi: Valintatieto ja sulkupainike
                Row(
                  children: [
                    const Icon(Icons.format_quote_rounded, color: Colors.amberAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        result!.noticeText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (onDismiss != null)
                      IconButton(
                        icon: const Icon(Icons.close, color: Colors.white70, size: 18),
                        visualDensity: VisualDensity.compact,
                        tooltip: AppLocaleService.t('closeSelection'),
                        onPressed: onDismiss,
                      ),
                  ],
                ),
                const SizedBox(height: 6),

                // Keskirivi: <<  <  [yksikkö]  >  >>  sekä  - Vähennä / + Laajenna
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _buildArrowButton(
                            icon: Icons.keyboard_double_arrow_left,
                            tooltip: 'Siirrä valintaa vasemmalle (<<)',
                            onPressed: onShiftLeft,
                            enabled: result!.canShiftLeft,
                          ),
                          const SizedBox(width: 4),
                          _buildArrowButton(
                            icon: Icons.chevron_left,
                            tooltip: 'Vähennä valittuja yksiköitä (<)',
                            onPressed: onShrink,
                            enabled: result!.canShrink,
                          ),
                          const SizedBox(width: 6),
                          _buildUnitPill(context),
                          const SizedBox(width: 6),
                          _buildArrowButton(
                            icon: Icons.chevron_right,
                            tooltip: 'Lisää valittuja yksiköitä (>)',
                            onPressed: onExpand,
                            enabled: result!.canExpand,
                          ),
                          const SizedBox(width: 4),
                          _buildArrowButton(
                            icon: Icons.keyboard_double_arrow_right,
                            tooltip: 'Siirrä valintaa oikealle (>>)',
                            onPressed: onShiftRight,
                            enabled: result!.canShiftRight,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.remove_circle_outline, size: 17),
                            label: Text(AppLocaleService.t('shrink')),
                            style: TextButton.styleFrom(
                              foregroundColor: result!.canShrink ? Colors.white : Colors.white30,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: result!.canShrink ? onShrink : null,
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.add_circle_outline, size: 17),
                            label: Text(AppLocaleService.t('expand')),
                            style: TextButton.styleFrom(
                              foregroundColor: result!.canExpand ? Colors.white : Colors.white30,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: result!.canExpand ? onExpand : null,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Alarivi: Pikatoiminnot (Kopioi, Verkkohaku, Tekoäly, Käännä, Lue tästä, Kirjanmerkki, Metaotsikkoon)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    _ActionButton(
                      icon: Icons.copy,
                      label: AppLocaleService.t('copy'),
                      color: Colors.white,
                      onTap: onCopy,
                    ),
                    _ActionButton(
                      icon: Icons.search,
                      label: AppLocaleService.t('webSearch'),
                      color: Colors.lightBlueAccent,
                      onTap: onWebSearch,
                    ),
                    _ActionButton(
                      icon: Icons.auto_awesome,
                      label: AppLocaleService.t('aiSearch'),
                      color: Colors.purpleAccent,
                      isAccent: true,
                      onTap: onAiSearch,
                    ),
                    if (onTranslate != null)
                      _ActionButton(
                        icon: Icons.translate,
                        label: AppLocaleService.t('translate'),
                        color: Colors.indigoAccent,
                        onTap: onTranslate,
                      ),
                    if (onReadFromHere != null)
                      _ActionButton(
                        icon: Icons.record_voice_over,
                        label: AppLocaleService.t('readFromHere'),
                        color: Colors.orangeAccent,
                        onTap: onReadFromHere,
                      ),
                    if (onBookmark != null)
                      _ActionButton(
                        icon: Icons.bookmark_add,
                        label: AppLocaleService.t('bookmark'),
                        color: Colors.amberAccent,
                        onTap: onBookmark,
                      ),
                    if (onMetaotsikko != null)
                      _ActionButton(
                        icon: Icons.title,
                        label: AppLocaleService.t('setMetaTitle'),
                        color: Colors.tealAccent,
                        onTap: onMetaotsikko,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isAccent;
  final VoidCallback? onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.color,
    this.isAccent = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isAccent ? Colors.purple.withValues(alpha: 0.35) : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: isAccent ? Border.all(color: Colors.purpleAccent.withValues(alpha: 0.5)) : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Yhteensopivuusluokka vanhalle ilmoitukselle
class SelectionNoticeOverlay extends StatelessWidget {
  final String? noticeText;
  final VoidCallback? onTap;

  const SelectionNoticeOverlay({
    super.key,
    required this.noticeText,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (noticeText == null) return const SizedBox.shrink();

    return Positioned(
      bottom: 24,
      left: 20,
      right: 20,
      child: Center(
        child: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(30),
          color: Colors.black87,
          child: InkWell(
            borderRadius: BorderRadius.circular(30),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.check_circle, color: Colors.amberAccent, size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      noticeText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (onTap != null) ...[
                    const SizedBox(width: 8),
                    const Icon(Icons.touch_app, color: Colors.amberAccent, size: 16),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
