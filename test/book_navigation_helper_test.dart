import 'package:epub_plus/epub_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fepubreader/util/book_navigation_helper.dart';

void main() {
  group('BookNavigationHelper 2-näkymän kohdenäkymän valinta', () {
    test('1-näkymän tilassa siirtyy samaan näkymään, 2-näkymän tilassa toiseen näkymään', () {
      expect(
        BookNavigationHelper.resolveTargetPane(lahdeNakyma: 1, kaksiNayttoa: false),
        equals(1),
      );
      expect(
        BookNavigationHelper.resolveTargetPane(lahdeNakyma: 1, kaksiNayttoa: true),
        equals(2),
      );
      expect(
        BookNavigationHelper.resolveTargetPane(lahdeNakyma: 2, kaksiNayttoa: true),
        equals(1),
      );
    });
  });

  group('BookNavigationHelper sisällysluettelo- ja indeksisivujen tunnistus', () {
    test('tunnistaa sisällysluettelon ja indeksin otsikosta sekä jatkosivuilta', () {
      expect(
        BookNavigationHelper.isTocOrIndexPage(
          teksti: 'Sisällysluettelo\n1. Johdanto .... 5\n2. Historia .... 18',
        ),
        isTrue,
      );
      expect(
        BookNavigationHelper.isTocOrIndexPage(
          teksti: 'Index\nalgorithm, 12, 45\nFlutter, 22',
        ),
        isTrue,
      );
      // Continuation page without a heading is recognized from line structure
      expect(
        BookNavigationHelper.isTocOrIndexPage(
          teksti: 'networking, 14, 52\nsockets, 34, 88\nTCP/IP, 91–95\nUDP, 104',
        ),
        isTrue,
      );
      // Regular body text does not trigger
      expect(
        BookNavigationHelper.isTocOrIndexPage(
          teksti: 'Tämä on tavallinen romaanin kappale vuodelta 1954.\n'
              'Tarina jatkuu rauhallisesti ilman luettelomaisia sivunumeroita.\n'
              'Luvussa kerrotaan päähenkilön matkasta pohjoiseen.',
        ),
        isFalse,
      );
    });
  });

  group('BookNavigationHelper sivuviittausten purku', () {
    test('purkaa sisällysluettelorivin sivunumeron', () {
      final res = BookNavigationHelper.parsePageReference(
        rivi: 'Chapter 3: Networking ............. 45',
        napautettuSana: 'Networking',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(res.directPage, equals(45));
      expect(res.entryLabel, equals('Chapter 3: Networking'));
    });

    test('purkaa indeksiriviltä suoraan painetun sivunumeron sekä indeksisanan kaikki sivut', () {
      const line = 'algorithm, 12, 45–48, 102';

      // User taps directly on "45–48" -> direct jump to page 45
      final direct = BookNavigationHelper.parsePageReference(
        rivi: line,
        napautettuSana: '45–48,',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(direct.directPage, equals(45));

      // User taps index term "algorithm" -> all 3 candidate pages
      final word = BookNavigationHelper.parsePageReference(
        rivi: line,
        napautettuSana: 'algorithm',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(word.directPage, isNull);
      expect(word.candidatePages, equals([12, 45, 102]));
      expect(word.entryLabel, equals('algorithm'));
    });

    test('ei aiheuta virhehyppyjä tavallisessa leipätekstissä, mutta tunnistaa eksplisiittisen sivuviitteen', () {
      final year = BookNavigationHelper.parsePageReference(
        rivi: 'Kirja julkaistiin vuonna 1954 Helsingissä.',
        napautettuSana: '1954',
        maxSivu: 300,
        onSisallysTaiIndeksi: false,
      );
      expect(year.hasResult, isFalse);

      final explicit = BookNavigationHelper.parsePageReference(
        rivi: 'Katso tarkemmin sivu 88.',
        napautettuSana: '88',
        maxSivu: 300,
        onSisallysTaiIndeksi: false,
      );
      expect(explicit.directPage, equals(88));
    });

    test('arvioi painetun sivunumeron ja fyysisen PDF-sivun offsetin luotettavasti', () {
      final offset = BookNavigationHelper.estimatePrintedPageOffset([
        (fyysinenSivu: 11, teksti: 'Luku 1\nTekstiä...\n1'),
        (fyysinenSivu: 12, teksti: 'Lisää tekstiä...\n2'),
        (fyysinenSivu: 13, teksti: 'Kolmas sivu...\n3'),
      ]);
      expect(offset, equals(10));

      // A single ambiguous number is not enough to change the offset
      final ambiguous = BookNavigationHelper.estimatePrintedPageOffset([
        (fyysinenSivu: 5, teksti: 'Kansi\n1999'),
      ]);
      expect(ambiguous, equals(0));
    });
  });

  group('BookNavigationHelper EPUB-linkkien, ankkurien ja tekstisisällysluetteloiden käsittely', () {
    final chapters = [
      const EpubChapter(
        title: 'Sisällysluettelo',
        contentFileName: 'Text/toc.xhtml',
        htmlContent: '<h1>Sisällysluettelo</h1><p>Johdanto .... 2</p>',
      ),
      const EpubChapter(
        title: 'Johdanto',
        contentFileName: 'Text/ch01.xhtml',
        htmlContent:
            '<h1>Johdanto</h1><p>Alkutekstiä.</p><h2 id="sec_verkko">Verkko</h2><p>Lisää tekstiä lopussa.</p>',
      ),
      const EpubChapter(
        title: 'Verkko-ohjelmointi',
        contentFileName: 'Text/ch02.xhtml',
        htmlContent:
            '<p>Sivun alku.</p><span id="page_45"></span><p>Sivu 45 alkaa tästä.</p>',
      ),
    ];

    test('ratkaisee EPUB-linkin tiedostonimen ja ankkurin sekä laskee ankkurin sijainnin', () {
      final resolved = BookNavigationHelper.resolveEpubLink(
        url: '../Text/ch01.xhtml#sec_verkko',
        nykyinenKappaleIndeksi: 0,
        kappaleet: chapters,
      );
      expect(resolved, isNotNull);
      expect(resolved!.chapterIndex, equals(1));
      expect(resolved.anchorId, equals('sec_verkko'));

      final ratio = BookNavigationHelper.estimateAnchorPosition(
        chapters[1].htmlContent!,
        resolved.anchorId,
      );
      expect(ratio, greaterThan(0.1));
      expect(ratio, lessThan(0.9));
    });

    test('ratkaisee EPUB-sivunumeron page_45 ankkurista tai kappaleindeksistä', () {
      final byAnchor = BookNavigationHelper.resolveEpubPageNumber(
        sivuNumero: 45,
        kappaleet: chapters,
      );
      expect(byAnchor, isNotNull);
      expect(byAnchor!.chapterIndex, equals(2));
      expect(byAnchor.anchorId, equals('page_45'));

      final byChapter = BookNavigationHelper.resolveEpubPageNumber(
        sivuNumero: 2,
        kappaleet: chapters,
      );
      expect(byChapter, isNotNull);
      expect(byChapter!.chapterIndex, equals(1));
    });

    test('linkittää pelkkänä tekstinä olevat TOC- ja indeksirivit koskematta olemassa oleviin a-tageihin', () {
      const html = '''
        <p><a href="ch01.xhtml">Valmis linkki .... 2</a></p>
        <p>Verkko-ohjelmointi .......... 3</p>
        <p>Sockets, 12, 45–48</p>
      ''';
      final enriched = BookNavigationHelper.linkTocAndIndexHtml(
        html,
        kappaleOtsikot: chapters.map((c) => c.title ?? '').toList(),
      );

      // Existing link remains unchanged
      expect(enriched, contains('href="ch01.xhtml"'));
      // TOC line matches chapter 2 (Verkko-ohjelmointi)
      expect(enriched, contains('href="fepub-chapter://2"'));
      // Index line links both the index term and individual page numbers
      expect(enriched, contains('href="fepub-index://Sockets?pages=12,45"'));
      expect(enriched, contains('href="fepub-page://12"'));
      expect(enriched, contains('href="fepub-page://45"'));
    });
  });
}
