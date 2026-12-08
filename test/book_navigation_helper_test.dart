import 'package:epub_plus/epub_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fepubreader/util/book_navigation_helper.dart';

void main() {
  group('BookNavigationHelper 2-näkymän kohdenäkymän valinta', () {
    test('1-näkymän tilassa siirtyy samaan näkymään, 2-näkymän tilassa toiseen näkymään', () {
      expect(
        BookNavigationHelper.laskeKohdeNakyma(lahdeNakyma: 1, kaksiNayttoa: false),
        equals(1),
      );
      expect(
        BookNavigationHelper.laskeKohdeNakyma(lahdeNakyma: 1, kaksiNayttoa: true),
        equals(2),
      );
      expect(
        BookNavigationHelper.laskeKohdeNakyma(lahdeNakyma: 2, kaksiNayttoa: true),
        equals(1),
      );
    });
  });

  group('BookNavigationHelper sisällysluettelo- ja indeksisivujen tunnistus', () {
    test('tunnistaa sisällysluettelon ja indeksin otsikosta sekä jatkosivuilta', () {
      expect(
        BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
          teksti: 'Sisällysluettelo\n1. Johdanto .... 5\n2. Historia .... 18',
        ),
        isTrue,
      );
      expect(
        BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
          teksti: 'Index\nalgorithm, 12, 45\nFlutter, 22',
        ),
        isTrue,
      );
      // Jatkosivu ilman otsikkoa tunnistetaan rivirakenteesta
      expect(
        BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
          teksti: 'networking, 14, 52\nsockets, 34, 88\nTCP/IP, 91–95\nUDP, 104',
        ),
        isTrue,
      );
      // Tavallinen leipäteksti ei laukea
      expect(
        BookNavigationHelper.onkoSisallysTaiIndeksiSivu(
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
      final res = BookNavigationHelper.puraSivuViittaus(
        rivi: 'Chapter 3: Networking ............. 45',
        napautettuSana: 'Networking',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(res.directPage, equals(45));
      expect(res.entryLabel, equals('Chapter 3: Networking'));
    });

    test('purkaa indeksiriviltä suoraan painetun sivunumeron sekä indeksisanan kaikki sivut', () {
      const rivi = 'algorithm, 12, 45–48, 102';

      // Käyttäjä painaa suoraan kohtaa "45–48" -> suora hyppy sivulle 45
      final suora = BookNavigationHelper.puraSivuViittaus(
        rivi: rivi,
        napautettuSana: '45–48,',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(suora.directPage, equals(45));

      // Käyttäjä painaa indeksisanaa "algorithm" -> kaikki 3 ehdokassivua
      final sana = BookNavigationHelper.puraSivuViittaus(
        rivi: rivi,
        napautettuSana: 'algorithm',
        maxSivu: 300,
        onSisallysTaiIndeksi: true,
      );
      expect(sana.directPage, isNull);
      expect(sana.candidatePages, equals([12, 45, 102]));
      expect(sana.entryLabel, equals('algorithm'));
    });

    test('ei aiheuta virhehyppyjä tavallisessa leipätekstissä, mutta tunnistaa eksplisiittisen sivuviitteen', () {
      final vuosi = BookNavigationHelper.puraSivuViittaus(
        rivi: 'Kirja julkaistiin vuonna 1954 Helsingissä.',
        napautettuSana: '1954',
        maxSivu: 300,
        onSisallysTaiIndeksi: false,
      );
      expect(vuosi.hasResult, isFalse);

      final eksplisiittinen = BookNavigationHelper.puraSivuViittaus(
        rivi: 'Katso tarkemmin sivu 88.',
        napautettuSana: '88',
        maxSivu: 300,
        onSisallysTaiIndeksi: false,
      );
      expect(eksplisiittinen.directPage, equals(88));
    });

    test('arvioi painetun sivunumeron ja fyysisen PDF-sivun offsetin luotettavasti', () {
      final offset = BookNavigationHelper.arvioiPainettuSivuOffset([
        (fyysinenSivu: 11, teksti: 'Luku 1\nTekstiä...\n1'),
        (fyysinenSivu: 12, teksti: 'Lisää tekstiä...\n2'),
        (fyysinenSivu: 13, teksti: 'Kolmas sivu...\n3'),
      ]);
      expect(offset, equals(10));

      // Yksittäinen epäselvä numero ei riitä muuttamaan offsetia
      final epaselva = BookNavigationHelper.arvioiPainettuSivuOffset([
        (fyysinenSivu: 5, teksti: 'Kansi\n1999'),
      ]);
      expect(epaselva, equals(0));
    });
  });

  group('BookNavigationHelper EPUB-linkkien, ankkurien ja tekstisisällysluetteloiden käsittely', () {
    final kappaleet = [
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
      final resolved = BookNavigationHelper.ratkaiseEpubLinkki(
        url: '../Text/ch01.xhtml#sec_verkko',
        nykyinenKappaleIndeksi: 0,
        kappaleet: kappaleet,
      );
      expect(resolved, isNotNull);
      expect(resolved!.chapterIndex, equals(1));
      expect(resolved.anchorId, equals('sec_verkko'));

      final ratio = BookNavigationHelper.laskeAnkkurinSijainti(
        kappaleet[1].htmlContent!,
        resolved.anchorId,
      );
      expect(ratio, greaterThan(0.1));
      expect(ratio, lessThan(0.9));
    });

    test('ratkaisee EPUB-sivunumeron page_45 ankkurista tai kappaleindeksistä', () {
      final byAnchor = BookNavigationHelper.ratkaiseEpubSivuNumero(
        sivuNumero: 45,
        kappaleet: kappaleet,
      );
      expect(byAnchor, isNotNull);
      expect(byAnchor!.chapterIndex, equals(2));
      expect(byAnchor.anchorId, equals('page_45'));

      final byChapter = BookNavigationHelper.ratkaiseEpubSivuNumero(
        sivuNumero: 2,
        kappaleet: kappaleet,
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
      final enriched = BookNavigationHelper.linkitaSisallysJaIndeksiHtml(
        html,
        kappaleOtsikot: kappaleet.map((k) => k.title ?? '').toList(),
      );

      // Valmis linkki säilyy ennallaan
      expect(enriched, contains('href="ch01.xhtml"'));
      // TOC-rivi täsmää kappaleeseen 2 (Verkko-ohjelmointi)
      expect(enriched, contains('href="fepub-chapter://2"'));
      // Indeksirivi linkittää sekä indeksisanan että yksittäiset sivunumerot
      expect(enriched, contains('href="fepub-index://Sockets?pages=12,45"'));
      expect(enriched, contains('href="fepub-page://12"'));
      expect(enriched, contains('href="fepub-page://45"'));
    });
  });
}
