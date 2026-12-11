import 'package:epub_plus/epub_plus.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// Sivun tai kappaleen viittauksen purkutulos (sisällysluettelo tai hakemisto/indeksi).
class BookPageRefResult {
  /// Jos käyttäjä painoi suoraan tiettyä sivunumeroa tai rivillä on tasan yksi kohdesivu.
  final int? directPage;

  /// Riviltä löydetyt uniikit sivunumerot järjestyksessä (esim. indeksisana "Flutter, 12, 45, 108").
  final List<int> candidatePages;

  /// Puhdistettu otsikko tai indeksisana (esim. "Chapter 3" tai "Flutter").
  final String entryLabel;

  const BookPageRefResult({
    this.directPage,
    this.candidatePages = const [],
    this.entryLabel = '',
  });

  bool get hasResult => directPage != null || candidatePages.isNotEmpty;
}

/// Apuluokka EPUB- ja PDF-kirjojen sisällysluettelo- ja indeksisiirtymiin
/// sekä 1- että 2-näkymän tilassa.
class BookNavigationHelper {
  static final RegExp _tocHeadingRegex = RegExp(
    r'\b(sis[aä]llysluettelo|sis[aä]llys|table\s+of\s+contents|contents|inhaltsverzeichnis|sommaire|table\s+des\s+mati[eè]res|inneh[aå]llsf[oö]rteckning|inneh[aå]ll|indhold|[ií]ndice\s+general)\b',
    caseSensitive: false,
  );

  static final RegExp _indexHeadingRegex = RegExp(
    r'\b(asiahakemisto|henkil[oö]hakemisto|hakemisto|indeksi|subject\s+index|name\s+index|author\s+index|general\s+index|index|stichwortverzeichnis|sachregister|sakregister|register)\b',
    caseSensitive: false,
  );

  /// Sisällysluettelorivi: otsikko + pisteviiva tai välilyönti + sivunumero lopussa.
  static final RegExp _tocLineRegex = RegExp(
    r'^\s*(.+?)(?:\s*[.\u2024\u2026·•_-]{2,}\s*|\s{2,}|\t|\s+)(\d{1,4})\s*$',
  );

  /// Indeksirivi: hakusana + pilkku/välilyönti + yksi tai useampi sivunumero tai sivuväli.
  static final RegExp _indexLineRegex = RegExp(
    r'^\s*([^\d\r\n][^\r\n]{0,80}?)(?:,|\s{1,4})(\d{1,4}(?:\s*[-–—]\s*\d{1,4})?(?:\s*,\s*\d{1,4}(?:\s*[-–—]\s*\d{1,4})?)*)\s*\.?\s*$',
  );

  /// Eksplisiittinen sivuviittaus tekstissä (esim. "s. 45", "sivu 45", "p. 45", "page 45").
  static final RegExp _explicitPageRefRegex = RegExp(
    r'\b(?:sivu(?:lla|lle)?|s\.|pages?|pp?\.|seite|sid\.?)\s*(\d{1,4})\b',
    caseSensitive: false,
  );

  /// Päättää kohdenäkymän indeksin (1 tai 2):
  /// - 2-näkymän tilassa siirtymä kohdistuu aina TOISEEN näkymään, jotta
  ///   sisällysluettelo tai indeksi pysyy näkyvissä lähdenäkymässä.
  /// - 1-näkymän tilassa siirtymä kohdistuu samaan näkymään.
  static int laskeKohdeNakyma({
    required int lahdeNakyma,
    required bool kaksiNayttoa,
  }) {
    if (!kaksiNayttoa) return lahdeNakyma;
    return lahdeNakyma == 1 ? 2 : 1;
  }

  /// Laskee TTS-puheen puhutun sanan kohdekeskipisteen (X, Y) dokumenttikoordinaateissa.
  /// Kun näkymä on suurennettu niin, että näkyvä leveys ([viewportWidth]) on pienempi
  /// kuin rivin/sivun leveys ([lineWidth] tai [pageWidth]), keskittää puhutun sanan
  /// myös vaakasuunnassa rivin keskelle (rajattuna sivun reunoihin).
  static ({double targetX, double targetY, bool shouldMove}) laskeSuurennettuTtsKeskitys({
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
  }) {
    final double pageWidth = (pageRight - pageLeft).abs();
    final double effectiveLineWidth =
        (lineWidth != null && lineWidth > 0) ? lineWidth : pageWidth;

    final bool vaakasuunnassaSuurennettu =
        viewportWidth > 0 &&
        (viewportWidth < effectiveLineWidth - 4.0 || viewportWidth < pageWidth - 4.0);

    double targetX = currentCenterX;
    bool moveX = false;
    if (vaakasuunnassaSuurennettu) {
      final double halfView = viewportWidth / 2.0;
      final double minX = pageLeft + halfView;
      final double maxX = pageRight - halfView;
      if (minX <= maxX) {
        targetX = wordCenterX.clamp(minX, maxX);
      } else {
        targetX = wordCenterX;
      }
      moveX = (targetX - currentCenterX).abs() > 8.0;
    }

    // Rajataan pystykeskitys nykyisen sivun sisään, jotta sivun yläreunassa oleva
    // otsikko (esim. "Introduction") ei vedä edellistä sivua (esim. Copyright)
    // takaisin näkymän yläpuoliskoon eikä käännä sivunumeroa taaksepäin.
    double targetY = wordCenterY;
    if (viewportHeight != null &&
        viewportHeight > 0 &&
        pageTop != null &&
        pageBottom != null &&
        pageBottom > pageTop) {
      final double halfViewH = viewportHeight / 2.0;
      final double minY = pageTop + halfViewH;
      final double maxY = pageBottom - halfViewH;
      if (minY <= maxY) {
        targetY = wordCenterY.clamp(minY, maxY);
      } else {
        targetY = (pageTop + pageBottom) / 2.0;
      }
    }

    final bool moveY = (targetY - currentCenterY).abs() > 20.0;
    return (
      targetX: targetX,
      targetY: targetY,
      shouldMove: moveX || moveY,
    );
  }

  static final RegExp _sanaMerkkiRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Etsii puhutun sanan ([rawWord]) tarkimman osuman tekstistä ([haystack]).
  /// Suosii kokonaisia sanaosumia (estää esim. "in"/"on"/"ja" osumat muiden sanojen sisältä)
  /// ja etenee luonnollisesti lukusuuntaan [edellinenOsumaAlku]-kohdasta eteenpäin,
  /// mutta sallii hypyt liukusäätimellä/kelauksella [progressRatio]-suhteen mukaisesti.
  static ({int start, int end})? etsiTtsSanaOsuma({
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
      final bool leftOk = m.start == 0 || !_sanaMerkkiRegex.hasMatch(haystack[m.start - 1]);
      final bool rightOk =
          m.end >= haystack.length || !_sanaMerkkiRegex.hasMatch(haystack[m.end]);
      return leftOk && rightOk;
    }).toList();

    final candidates = wholeWordMatches.isNotEmpty ? wholeWordMatches : allMatches;
    final double clampedRatio = progressRatio.clamp(0.0, 1.0);

    // Jos luetaan peräkkäin eteenpäin, suositaan lähintä heti edellisen sanan jälkeistä
    // osumaa, kunhan sen suhteellinen sijainti ei poikkea rajusti progressRatiosta.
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

  /// Laskee kirjan kumulatiivisen lukuedistymisen kirjan alusta alkaen kappale
  /// kerrallaan ([0 .. nykyinenSivu - 2] kokonaan + nykyinen kappale * [nykyinenSivuSuhde])
  /// suhteessa koko kirjan kokonaissanamäärään.
  static ({
    double progressRatio,
    int readWords,
    int totalWords,
    int readMinutes,
    int remainingMinutes,
    int currentChapterRemainingMinutes,
  }) laskeKumulatiivinenLukuedistyminen({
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

  /// Laskee yksittäisen HTML-kappaleen sanamäärän kumulatiivista lukuedistymistä varten.
  static int laskeHtmlSanamaara(String? html) {
    if (html == null || html.trim().isEmpty) return 0;
    final plain = html
        .replaceAll(RegExp(r'<(style|script|head)[^>]*>[\s\S]*?</\1>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .trim();
    if (plain.isEmpty) return 0;
    return plain.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
  }

  /// Tunnistaa otsikon tai sisällön rakenteen perusteella, onko sivu/luku
  /// sisällysluettelo (TOC) tai hakemisto (Index) — toimii myös monisivuisen
  /// sisällysluettelon tai indeksin jatkosivuilla.
  static bool onkoSisallysTaiIndeksiSivu({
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

    // Tarkistetaan sivun alkuosan otsikko (ensimmäiset ~350 merkkiä)
    final head = trimmed.length > 350 ? trimmed.substring(0, 350) : trimmed;
    final headLines = head.split(RegExp(r'\r?\n')).take(5).join('\n');
    if (_tocHeadingRegex.hasMatch(headLines) || _indexHeadingRegex.hasMatch(headLines)) {
      return true;
    }

    // Heuristiikka jatkosivuille: lasketaan kuinka moni rivi näyttää TOC- tai indeksiriviltä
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

  /// Purkaa yksittäisestä numerotokenista sivunumeron (esim. "45", "45,", "45–48" -> 45).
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

  /// Purkaa painetulta riviltä (ja mahdollisesti suoraan painetulta sanalta/numerolta)
  /// kohdesivunumeron tai ehdokassivunumerot.
  static BookPageRefResult puraSivuViittaus({
    required String rivi,
    String? napautettuSana,
    int? maxSivu,
    bool onSisallysTaiIndeksi = false,
  }) {
    final cleanLine = rivi.trim();
    if (cleanLine.isEmpty) return const BookPageRefResult();

    // 1. Jos käyttäjä painoi suoraan yksittäistä sivunumeroa (esim. "45" rivillä "Flutter, 12, 45, 108")
    if (onSisallysTaiIndeksi) {
      final suoraNumero = puraNumeroTokenista(napautettuSana, maxSivu: maxSivu);
      if (suoraNumero != null) {
        final label = _poimiRivinOtsikko(cleanLine);
        return BookPageRefResult(
          directPage: suoraNumero,
          candidatePages: [suoraNumero],
          entryLabel: label,
        );
      }
    }

    // 2. Indeksirivi (esim. "algorithm, 12, 45–48, 102" tai "Sockets 34, 89")
    if (onSisallysTaiIndeksi) {
      final indexMatch = _indexLineRegex.firstMatch(cleanLine);
      if (indexMatch != null) {
        final term = indexMatch.group(1)!.replaceAll(RegExp(r'[.\u2024\u2026·•,]+$'), '').trim();
        final numsPart = indexMatch.group(2)!;
        final pages = _poimiSivunumerotOsasta(numsPart, maxSivu: maxSivu);
        if (pages.isNotEmpty) {
          return BookPageRefResult(
            directPage: pages.length == 1 ? pages.first : null,
            candidatePages: pages,
            entryLabel: term,
          );
        }
      }

      // 3. Sisällysluettelorivi (esim. "Chapter 3: Networking ........ 45")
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

    // 4. Eksplisiittinen sivuviittaus (toimii kaikilla sivuilla, esim. "katso sivu 42" tai "see p. 18")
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

  static String _poimiRivinOtsikko(String line) {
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

  static List<int> _poimiSivunumerotOsasta(String numsPart, {int? maxSivu}) {
    final pages = <int>[];
    // Kukin pilkulla erotettu osa voi olla yksittäinen numero ("12") tai väli ("45–48")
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

  /// Arvioi konservatiivisesti painetun sivunumeron ja fyysisen PDF-sivunumeron
  /// välisen siirtymän (offset = fyysinenSivu - painettuSivu).
  /// Palauttaa nollasta poikkeavan offsetin vain, kun vähintään 2 eri sivua
  /// vahvistaa saman siirtymän ylä- tai alatunnisteen yksinäisellä sivunumerolla.
  static int arvioiPainettuSivuOffset(
    List<({int fyysinenSivu, String teksti})> naytesivut,
  ) {
    final Map<int, int> offsetVotes = {};

    for (final sivu in naytesivut) {
      final lines = sivu.teksti
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isEmpty) continue;

      // Tarkistetaan vain ensimmäiset 2 ja viimeiset 2 riviä (ylä- ja alatunniste)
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
        final diff = sivu.fyysinenSivu - printed;
        // Hyväksytään järkevä etusivujen määrä (-5 .. +60)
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

  /// Ratkaisee EPUB-linkin (`ch03.xhtml#sec2`, `../Text/05.html`, `#anchor`)
  /// kohdekappaleen indeksiksi (0-pohjainen) ja mahdolliseksi ankkuri-ID:ksi.
  static ({int chapterIndex, String? anchorId})? ratkaiseEpubLinkki({
    required String url,
    required int nykyinenKappaleIndeksi,
    required List<EpubChapter> kappaleet,
  }) {
    if (kappaleet.isEmpty) return null;

    final raw = url.trim();
    if (raw.isEmpty) return null;

    // Splitataan tiedosto-osa ja #ankkuri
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

    // 1. Pelkkä #ankkuri (esim. "#p45" tai "#sec_2")
    if (filePart.isEmpty && anchorId != null) {
      // Tarkistetaan ensin nykyinen luku
      if (nykyinenKappaleIndeksi >= 0 && nykyinenKappaleIndeksi < kappaleet.length) {
        final curHtml = kappaleet[nykyinenKappaleIndeksi].htmlContent ?? '';
        if (sisaltaaAnkkurin(curHtml, anchorId)) {
          return (chapterIndex: nykyinenKappaleIndeksi, anchorId: anchorId);
        }
      }
      // Tarkistetaan myös kappaleiden omat anchor-kentät ja HTML-sisällöt
      for (int i = 0; i < kappaleet.length; i++) {
        if (kappaleet[i].anchor == anchorId) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
      for (int i = 0; i < kappaleet.length; i++) {
        if (sisaltaaAnkkurin(kappaleet[i].htmlContent ?? '', anchorId)) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
      return null;
    }

    // Siivotaan suhteelliset polkuetuliitteet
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

    // 2. Jos ankkuri on annettu, suositaan osumaa jossa SEKÄ tiedostonimi ETTÄ ankkuri täsmäävät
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
                sisaltaaAnkkurin(kappaleet[i].htmlContent ?? '', anchorId))) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
    }

    // 3. Täsmäys tiedostonimen mukaan (tarkka, loppupolku tai tiedostonimi)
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

    // 4. Varavaihtoehto: jos pelkkä ankkuri löytyy jostain kappaleesta
    if (anchorId != null) {
      for (int i = 0; i < kappaleet.length; i++) {
        if (sisaltaaAnkkurin(kappaleet[i].htmlContent ?? '', anchorId)) {
          return (chapterIndex: i, anchorId: anchorId);
        }
      }
    }

    return null;
  }

  /// Ratkaisee EPUB-kirjasta sivunumeron (esim. painetun sisällysluettelon tai
  /// indeksin numero) kohdekappaleen indeksiksi ja mahdolliseksi ankkuriksi.
  static ({int chapterIndex, String? anchorId})? ratkaiseEpubSivuNumero({
    required int sivuNumero,
    required List<EpubChapter> kappaleet,
    int? suurinViitattuSivu,
  }) {
    if (kappaleet.isEmpty || sivuNumero < 1) return null;

    // 1. Etsitään eksplisiittinen EPUB-sivumerkki (id="page_45", id="page45", id="p45", id="pg45")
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

    // 2. Jos numero mahtuu suoraan EPUB:in lukujen/sivujen määrään
    if (sivuNumero <= kappaleet.length) {
      return (chapterIndex: sivuNumero - 1, anchorId: null);
    }

    // 3. Jos painettu sivunumero on suurempi kuin EPUB-lukujen määrä (esim. 120 / 25 lukua),
    // arvioidaan lähin luku suhteellisesti suurimman viitatun sivunumeron perusteella.
    if (suurinViitattuSivu != null && suurinViitattuSivu > kappaleet.length) {
      final ratio = (sivuNumero / suurinViitattuSivu).clamp(0.0, 1.0);
      final idx = (ratio * (kappaleet.length - 1)).round().clamp(0, kappaleet.length - 1);
      return (chapterIndex: idx, anchorId: null);
    }

    return (chapterIndex: kappaleet.length - 1, anchorId: null);
  }

  /// Tarkistaa sisältääkö HTML-kappale annetun `id`- tai `name`-ankkurin.
  static bool sisaltaaAnkkurin(String html, String anchorId) {
    if (html.isEmpty || anchorId.isEmpty) return false;
    final esc = RegExp.escape(anchorId);
    final pattern = RegExp('''(?:id|name)\\s*=\\s*["']$esc["']''', caseSensitive: false);
    return pattern.hasMatch(html);
  }

  /// Laskee ankkurin suhteellisen sijainnin (0.0 .. 1.0) luvun sisällä vieritystä varten.
  static double laskeAnkkurinSijainti(String html, String? anchorId) {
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

  /// Rikastaa pelkkänä tekstinä olevat sisällysluettelo- ja indeksirivit EPUB-HTML:ssä
  /// klikattaviksi sisäisiksi linkeiksi (`fepub-chapter://`, `fepub-page://`, `fepub-index://`),
  /// koskematta olemassa oleviin `<a>`-linkkeihin.
  static String linkitaSisallysJaIndeksiHtml(
    String html, {
    required List<String> kappaleOtsikot,
  }) {
    if (html.trim().isEmpty) return html;

    final doc = html_parser.parseFragment(html);
    final Map<String, int> normalisoidutOtsikot = {};
    for (int i = 0; i < kappaleOtsikot.length; i++) {
      final norm = _normalisoiOtsikko(kappaleOtsikot[i]);
      if (norm.length >= 3 && !normalisoidutOtsikot.containsKey(norm)) {
        normalisoidutOtsikot[norm] = i;
      }
    }

    _linkitaSolmut(doc, normalisoidutOtsikot);
    return doc.outerHtml;
  }

  static String _normalisoiOtsikko(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static int? _etsiKappaleOtsikolla(String label, Map<String, int> normalisoidutOtsikot) {
    final normLabel = _normalisoiOtsikko(label);
    if (normLabel.length < 3) return null;
    if (normalisoidutOtsikot.containsKey(normLabel)) {
      return normalisoidutOtsikot[normLabel];
    }
    for (final entry in normalisoidutOtsikot.entries) {
      if (entry.key.contains(normLabel) || normLabel.contains(entry.key)) {
        return entry.value;
      }
    }
    return null;
  }

  static void _linkitaSolmut(dom.Node parent, Map<String, int> normalisoidutOtsikot) {
    final children = List<dom.Node>.from(parent.nodes);
    for (final node in children) {
      if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        // Älä koske olemassa oleviin linkkeihin tai ei-tekstielementteihin
        if (tag == 'a' || tag == 'script' || tag == 'style' || tag == 'head') {
          continue;
        }
        _linkitaSolmut(node, normalisoidutOtsikot);
      } else if (node is dom.Text) {
        final text = node.text;
        if (text.trim().length < 3) continue;

        final replacementHtml = _muunnaTekstiLinkeiksi(text, normalisoidutOtsikot);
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

  static String? _muunnaTekstiLinkeiksi(String text, Map<String, int> normalisoidutOtsikot) {
    final lines = text.split('\n');
    bool anyChanged = false;
    final outLines = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.length < 3) {
        outLines.add(_escapeHtml(line));
        continue;
      }

      // 1. Sisällysluettelorivi (esim. "Chapter 3: Networking ....... 45" tai kappaleotsikko + numero)
      final tocMatch = _tocLineRegex.firstMatch(trimmed);
      if (tocMatch != null && !trimmed.contains(',')) {
        final labelRaw = tocMatch.group(1)!;
        final pageStr = tocMatch.group(2)!;
        final cleanLabel = labelRaw.replaceAll(RegExp(r'[.\u2024\u2026·•_-]+$'), '').trim();
        final matchedChapter = _etsiKappaleOtsikolla(cleanLabel, normalisoidutOtsikot);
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

      // 2. Indeksirivi (esim. "Flutter, 12, 45–48, 102" tai "Sockets 34")
      final idxMatch = _indexLineRegex.firstMatch(trimmed);
      if (idxMatch != null) {
        final termRaw = idxMatch.group(1)!;
        final numsPart = idxMatch.group(2)!;
        final pages = _poimiSivunumerotOsasta(numsPart);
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

      // 3. Yleinen TOC-rivi ilman pisteviivaa tai otsikkotäsmäystä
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

  /// Ratkaisee PDF-näkymässä näkyvän sivunumeron (1-pohjainen) viewportin
  /// pystysuuntaisen näkyvän alueen ja sivujen ylä/alareunojen perusteella.
  ///
  /// Korjaa `pdfrx`:n sticky-sivulogiikan tilanteissa, joissa käyttäjä on
  /// pysäyttänyt tai tauottanut TTS:n sivulla N (esim. Copyright) ja vierittänyt
  /// alaspäin niin, että seuraavan sivun (N+1, esim. Introduction) yläosa on
  /// näkyvissä ruudulla.
  static int ratkaiseNakyvaPdfSivu({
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
        nakyvat = [];
    for (int i = 0; i < pageBounds.length; i++) {
      final b = pageBounds[i];
      final double ovTop = b.top > viewportTop ? b.top : viewportTop;
      final double ovBot = b.bottom < viewportBottom ? b.bottom : viewportBottom;
      final double overlap = ovBot - ovTop;
      if (overlap > 0.5) {
        nakyvat.add((
          pageNum: i + 1,
          top: b.top,
          bottom: b.bottom,
          overlap: overlap,
          coverage: (overlap / vh).clamp(0.0, 1.0),
        ));
      }
    }

    if (nakyvat.isEmpty) {
      return fallbackSivu.clamp(1, pageBounds.length);
    }
    if (nakyvat.length == 1) {
      return nakyvat.first.pageNum;
    }

    // 1. Jos käyttäjä pysäytti/tauotti TTS:n sivulla `edellinenTtsSivu` ja vieritti
    // alaspäin niin, että seuraavan sivun yläosa on selvästi näkyvissä ruudulla:
    if (edellinenTtsSivu != null && edellinenTtsSivu > 0) {
      final prevVisible = nakyvat.where((p) => p.pageNum == edellinenTtsSivu).toList();
      final bool prevTopScrolledOff =
          prevVisible.isEmpty || prevVisible.first.top < viewportTop - 4.0;

      for (final p in nakyvat) {
        if (p.pageNum > edellinenTtsSivu) {
          final bool topVisible = p.top >= viewportTop - 2.0 && p.top < viewportBottom;
          if (topVisible &&
              ((prevTopScrolledOff && p.coverage >= 0.12) || p.coverage >= 0.30)) {
            return p.pageNum;
          }
        }
      }
    }

    // 2. Jos ylemmän näkyvän sivun yläreuna on jo vierinyt pois ruudulta ja alemman
    // sivun yläreuna on näkyvissä peittäen merkittävän osan ruudusta (>= 35 %),
    // käyttäjä on siirtynyt lukemaan uutta sivua.
    final first = nakyvat.first;
    if (first.top < viewportTop - 4.0) {
      for (int i = 1; i < nakyvat.length; i++) {
        final next = nakyvat[i];
        final bool topVisible = next.top >= viewportTop - 2.0 && next.top < viewportBottom;
        if (topVisible && next.coverage >= 0.35) {
          return next.pageNum;
        }
      }
    }

    // 3. Muuten valitaan sivu, joka peittää suurimman osan näkyvästä ruudusta.
    var best = nakyvat.first;
    for (int i = 1; i < nakyvat.length; i++) {
      final cand = nakyvat[i];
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
