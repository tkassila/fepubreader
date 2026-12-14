import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/data/indexed_book_scanner.dart';
import 'package:fepubreader/util/app_locale_service.dart';
import 'package:fepubreader/util/backup_service.dart';
import 'package:fepubreader/util/book_navigation_helper.dart';
import 'package:fepubreader/util/book_tts_service.dart';
import 'package:fepubreader/util/bookmark_service.dart';
import 'package:fepubreader/util/jump_history_manager.dart';
import 'package:fepubreader/util/progressive_text_selector.dart';
import 'package:fepubreader/util/reader_settings_service.dart';
import 'package:fepubreader/view/toc_page_thumbnail_strip.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  group('JumpHistoryManager (10 viimeistä lähtökohtaa per näkymä)', () {
    test('tallentaa enintään 10 viimeistä lähtökohtaa uusin ensin ja estää peräkkäiset duplikaatit', () {
      final hist1 = JumpHistoryManager(maxEntries: 10);
      final hist2 = JumpHistoryManager(maxEntries: 10);

      for (int sivu = 1; sivu <= 12; sivu++) {
        hist1.lisaaLahtokohta(pageNumber: sivu, reason: 'Linkki');
      }
      // Peräkkäinen sama sivu ei monistu
      hist1.lisaaLahtokohta(pageNumber: 12, reason: 'Linkki');

      expect(hist1.length, equals(10));
      expect(hist1.entries.first.pageNumber, equals(12));
      expect(hist1.entries.last.pageNumber, equals(3));

      // Toisen näkymän historia on täysin erillinen
      hist2.lisaaLahtokohta(pageNumber: 99, reason: 'Indeksi');
      expect(hist2.length, equals(1));
      expect(hist2.entries.first.pageNumber, equals(99));
      expect(hist1.entries.first.pageNumber, equals(12));
    });
  });

  group('ReaderSettingsService (Yötila, Sepia, riviväli ja fontti)', () {
    test('tallentaa ja palauttaa lukuasetukset', () async {
      const uusi = ReaderAppearanceSettings(
        themeMode: ReaderThemeMode.dark,
        lineHeight: 1.8,
        fontFamily: ReaderFontFamily.serif,
      );
      await ReaderSettingsService.paivitaAsetukset(uusi);

      expect(ReaderSettingsService.notifier.value.themeMode, equals(ReaderThemeMode.dark));
      expect(ReaderSettingsService.notifier.value.lineHeight, closeTo(1.8, 0.001));
      expect(ReaderSettingsService.notifier.value.fontFamily, equals(ReaderFontFamily.serif));
    });
  });

  group('BookmarkService (Yliviivaukset, muistiinpanot ja Markdown-vienti)', () {
    test('tallentaa korostusvärin + muistiinpanon ja muodostaa Markdown-viennin', () async {
      const bookPath = '/storage/emulated/0/Books/notes_test.epub';
      await BookmarkService.lisaaKirjanmerkki(
        bookPath: bookPath,
        title: 'Tärkeä määritelmä',
        pageNumber: 14,
        selectedText: 'Algoritmi on täsmällinen toimintaohje.',
        note: 'Kertaa tenttiä varten!',
        colorHex: '#86EFAC',
      );

      final merkit = await BookmarkService.haeKirjanmerkit(bookPath);
      expect(merkit.length, equals(1));
      expect(merkit.first.isHighlight, isTrue);
      expect(merkit.first.colorHex, equals('#86EFAC'));
      expect(merkit.first.note, equals('Kertaa tenttiä varten!'));

      final md = BookmarkService.muodostaMarkdownVienti(
        kirjanOtsikko: 'Tietorakenteet',
        merkit: merkit,
      );
      expect(md, contains('# Tietorakenteet'));
      expect(md, contains('Sivu 14: Tärkeä määritelmä (Yliviivaus)'));
      expect(md, contains('> Algoritmi on täsmällinen toimintaohje.'));
      expect(md, contains('Kertaa tenttiä varten!'));
    });
  });

  group('BookTtsService (Lue tästä -offset & Uniajastin)', () {
    test('etsiValitunTekstinOffset löytää lähimmän esiintymän vierityssuhteen perusteella', () {
      const teksti =
          'Kissa istui puussa. Koirat haukkuivat pihalla. '
          'Myöhemmin kissa istui puussa uudelleen ilta-auringossa.';
      final eka = BookTtsService.etsiValitunTekstinOffset(
        teksti,
        'kissa istui puussa',
        vihjeRatio: 0.05,
      );
      final toka = BookTtsService.etsiValitunTekstinOffset(
        teksti,
        'kissa istui puussa',
        vihjeRatio: 0.85,
      );
      expect(eka, equals(0));
      expect(toka, greaterThan(40));
    });

    test('uniajastin asettaa, muotoilee ja peruuttaa tilan oikein', () {
      final tts = BookTtsService();
      tts.asetaUniajastin(const Duration(minutes: 15));
      expect(tts.sleepTimerRemainingNotifier.value, equals(const Duration(minutes: 15)));
      expect(BookTtsService.muotoileUniajastin(const Duration(minutes: 14, seconds: 5)), equals('14:05'));

      tts.asetaUniajastinLuvunLoppuun(true);
      expect(tts.sleepTimerRemainingNotifier.value, isNull);
      expect(tts.sleepAtEndOfChapterNotifier.value, isTrue);

      tts.peruutaUniajastin();
      expect(tts.sleepTimerRemainingNotifier.value, isNull);
      expect(tts.sleepAtEndOfChapterNotifier.value, isFalse);
      tts.dispose();
    });
  });

  group('BookBackupService ja IndexedBook kokoelmat/edistyminen', () {
    test('IndexedBook laskee lukuedistymisen ja säilyttää suosikit ja kokoelmat JSONissa', () {
      final kirja = IndexedBook(
        title: 'Dart Opas',
        path: '/storage/emulated/0/Books/dart.pdf',
        isPdf: true,
        thumbnailPath: '',
        lastReadPage: 25,
        lastReadScrollRatio: 0.5,
        lastReadTimestamp: 1700000000000,
        totalPages: 100,
        readProgressRatio: 0.42,
        isFavorite: true,
        isFinished: false,
        collections: ['Tekniikka', 'Ohjelmointi'],
      );

      expect(kirja.progressRatio, closeTo(0.42, 0.001));
      expect(kirja.isInProgress, isTrue);

      final kopio = IndexedBook.fromJson(kirja.toJson());
      expect(kopio.totalPages, equals(100));
      expect(kopio.readProgressRatio, closeTo(0.42, 0.001));
      expect(kopio.isFavorite, isTrue);
      expect(kopio.collections, equals(['Tekniikka', 'Ohjelmointi']));
    });

    test('laskeKumulatiivinenLukuedistyminen summaa kappale kerrallaan kirjan alusta lukukohtaan', () {
      // Kansi 10 sanaa, Esipuhe 90 sanaa, Luku 1: 400 sanaa, Luku 2: 500 sanaa (yht. 1000 sanaa)
      final sanamaarat = [10, 90, 400, 500];

      // Luvun 3 (Luku 1, sivu=3) puolivälissä: 10 + 90 + (400 * 0.5) = 300 / 1000 = 30%
      final tulos = BookNavigationHelper.laskeKumulatiivinenLukuedistyminen(
        kappaleSanamaarat: sanamaarat,
        nykyinenSivu: 3,
        nykyinenSivuSuhde: 0.5,
      );
      expect(tulos.totalWords, equals(1000));
      expect(tulos.readWords, equals(300));
      expect(tulos.progressRatio, closeTo(0.30, 0.001));
      expect(tulos.remainingMinutes, equals(4)); // 700 / 220 -> ceil = 4 min
      expect(tulos.currentChapterRemainingMinutes, equals(1)); // 200 / 220 -> ceil = 1 min

      // Luvun 2 (Esipuhe) alussa: vain kansi 10 / 1000 = 1% (eikä 2/4 = 50%!)
      final alku = BookNavigationHelper.laskeKumulatiivinenLukuedistyminen(
        kappaleSanamaarat: sanamaarat,
        nykyinenSivu: 2,
        nykyinenSivuSuhde: 0.0,
      );
      expect(alku.readWords, equals(10));
      expect(alku.progressRatio, closeTo(0.01, 0.001));
    });

    test('luoVarmuuskopioJson ja palautaVarmuuskopioJson siirtävät asetukset ja kirjanmerkit', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('read_pos_abc', 42);
      await prefs.setStringList('user_book_collections_v1', ['Tekniikka', 'Romaanit']);

      final jsonStr = await BookBackupService.luoVarmuuskopioJson(kirjat: []);
      final parsed = jsonDecode(jsonStr) as Map<String, dynamic>;
      expect(parsed['app'], equals('fepubreader'));
      expect((parsed['preferences'] as Map)['read_pos_abc'], equals(42));

      // Tyhjennetään prefs ja palautetaan varmuuskopio
      SharedPreferences.setMockInitialValues({});
      final res = await BookBackupService.palautaVarmuuskopioJson(
        jsonStr,
        paivitaIndeksi: false,
      );
      expect(res.prefsCount, greaterThanOrEqualTo(2));

      final restoredPrefs = await SharedPreferences.getInstance();
      expect(restoredPrefs.getInt('read_pos_abc'), equals(42));
      expect(
        restoredPrefs.getStringList('user_book_collections_v1'),
        equals(['Tekniikka', 'Romaanit']),
      );
    });
  });

  group('Suurennetun rivin TTS-vaakakeskitys ja 2 näkymän itsenäinen TTS', () {
    test('laskeSuurennettuTtsKeskitys keskittää puhutun sanan vaakasuunnassa kun rivi on näyttöä leveämpi', () {
      // Sivu 0..600, rivi 500 leveä, mutta suurennettu näkyvä alue vain 240 leveä
      final keskella = BookNavigationHelper.laskeSuurennettuTtsKeskitys(
        wordCenterX: 350,
        wordCenterY: 200,
        currentCenterX: 150,
        currentCenterY: 200,
        viewportWidth: 240,
        pageLeft: 0,
        pageRight: 600,
        lineWidth: 500,
      );
      expect(keskella.shouldMove, isTrue);
      expect(keskella.targetX, closeTo(350, 0.01));
      expect(keskella.targetY, closeTo(200, 0.01));

      // Oikeassa reunassa oleva sana rajataan sivun reunaan (600 - 120 = 480)
      final oikeaReuna = BookNavigationHelper.laskeSuurennettuTtsKeskitys(
        wordCenterX: 560,
        wordCenterY: 200,
        currentCenterX: 300,
        currentCenterY: 200,
        viewportWidth: 240,
        pageLeft: 0,
        pageRight: 600,
        lineWidth: 500,
      );
      expect(oikeaReuna.shouldMove, isTrue);
      expect(oikeaReuna.targetX, closeTo(480, 0.01));

      // Ei suurennettu (näkyvä leveys 650 >= sivu 600) -> X ei siirry
      final normaali = BookNavigationHelper.laskeSuurennettuTtsKeskitys(
        wordCenterX: 520,
        wordCenterY: 200,
        currentCenterX: 300,
        currentCenterY: 200,
        viewportWidth: 650,
        pageLeft: 0,
        pageRight: 600,
        lineWidth: 500,
      );
      expect(normaali.shouldMove, isFalse);
      expect(normaali.targetX, closeTo(300, 0.01));
    });

    test('etsiTtsSanaOsuma suosii kokonaisia sanoja, etenee lukujärjestyksessä ja säilyy vakaana zoomatessa', () {
      const text = 'The window in the hall is open in the morning.';

      // "in" ei saa osua sanan "window" sisään, vaan kokonaiseen sanaan "in"
      final firstIn = BookNavigationHelper.etsiTtsSanaOsuma(
        haystack: text,
        rawWord: 'in',
        progressRatio: 0.25,
      );
      expect(firstIn, isNotNull);
      expect(firstIn!.start, equals(text.indexOf(' in ') + 1));

      // Uudelleenpiirto (esim. zoomaus samalla sanalla) pitää maalauksen täsmälleen samassa kohdassa
      final sameInOnZoom = BookNavigationHelper.etsiTtsSanaOsuma(
        haystack: text,
        rawWord: 'in',
        progressRatio: 0.25,
        edellinenOsumaAlku: firstIn.start,
      );
      expect(sameInOnZoom?.start, equals(firstIn.start));

      // Seuraava "in" (myöhemmin lauseessa) etenee eteenpäin eikä palaa ensimmäiseen
      final hallIdx = text.indexOf('hall');
      final secondIn = BookNavigationHelper.etsiTtsSanaOsuma(
        haystack: text,
        rawWord: 'in',
        progressRatio: 0.68,
        edellinenOsumaAlku: hallIdx,
      );
      expect(secondIn, isNotNull);
      expect(secondIn!.start, equals(text.lastIndexOf(' in ') + 1));

      // Taaksepäin hyppy sliderilla palauttaa alkuosan sanan
      final backToFirstThe = BookNavigationHelper.etsiTtsSanaOsuma(
        haystack: text,
        rawWord: 'The',
        progressRatio: 0.0,
        edellinenOsumaAlku: secondIn.start,
      );
      expect(backToFirstThe?.start, equals(0));
    });

    test('2 näkymän TTS-instanssit tallentavat ja palauttavat omat puhekohtansa erillään', () async {
      const bookPath = '/storage/emulated/0/Books/dual_view_tts.epub';
      final tts1 = BookTtsService(storageKeySuffix: '');
      final tts2 = BookTtsService(storageKeySuffix: 'view2');

      tts1.asetaPalautettuTila(
        bookPath: bookPath,
        pageNumber: 3,
        teksti: 'Ensimmäinen näkymä lukee kolmatta lukua.',
        offset: 12,
        word: 'näkymä',
        wasPaused: true,
      );
      tts2.asetaPalautettuTila(
        bookPath: bookPath,
        pageNumber: 15,
        teksti: 'Toinen näkymä lukee viidettätoista lukua.',
        offset: 20,
        word: 'viidettätoista',
        wasPaused: true,
      );

      final f1 = tts1.tallennaTila();
      final f2 = tts2.tallennaTila();
      tts1.dispose();
      tts2.dispose();
      await Future.wait([f1, f2]);

      final s1 = await BookTtsService.haeTallennettuTila(bookPath);
      final s2 = await BookTtsService.haeTallennettuTila(bookPath, suffix: 'view2');

      expect(s1, isNotNull);
      expect(s2, isNotNull);
      expect(s1!['page'], equals(3));
      expect(s1['word'], equals('näkymä'));
      expect(s2!['page'], equals(15));
      expect(s2['word'], equals('viidettätoista'));
    });
  });

  group('TocPageThumbnailStrip (6 sivun 2-rivinen sivulayout + ylälaidan vaakaslider)', () {
    test('laskeKeskitysOffset ja laskeKeskisivuOffsetista keskittävät näkyvän sivun 6 sivun näkymään', () {
      const double viewportWidth = 360.0;
      final double tileWidth = TocPageThumbnailStrip.laskeRuudunLeveys(viewportWidth);
      const int totalPages = 20;
      final int totalCols = TocPageThumbnailStrip.sarakkeitaYhteensa(totalPages);
      final double contentWidth =
          (TocPageThumbnailStrip.horizontalPadding * 2) +
          (totalCols * tileWidth) +
          ((totalCols - 1) * TocPageThumbnailStrip.columnSpacing);
      final double maxScroll = contentWidth - viewportWidth;

      // Sivu 10 kuuluu sarakkeeseen 4 -> sen keskikohta osuu viewportin keskelle
      final double offset10 = TocPageThumbnailStrip.laskeKeskitysOffset(
        targetPage: 10,
        totalPages: totalPages,
        viewportWidth: viewportWidth,
        tileWidth: tileWidth,
        maxScrollExtent: maxScroll,
      );
      expect(offset10, greaterThan(0.0));
      expect(offset10, lessThan(maxScroll));

      final int keskiSivu = TocPageThumbnailStrip.laskeKeskisivuOffsetista(
        scrollOffset: offset10,
        maxScrollExtent: maxScroll,
        viewportWidth: viewportWidth,
        tileWidth: tileWidth,
        totalPages: totalPages,
        preferredPageInColumn: 10,
      );
      expect(keskiSivu, equals(10));

      // Sivu 1 rajautuu alkuun (0.0) ja viimeinen sivu loppuun (maxScroll)
      expect(
        TocPageThumbnailStrip.laskeKeskitysOffset(
          targetPage: 1,
          totalPages: totalPages,
          viewportWidth: viewportWidth,
          tileWidth: tileWidth,
          maxScrollExtent: maxScroll,
        ),
        equals(0.0),
      );
      expect(
        TocPageThumbnailStrip.laskeKeskitysOffset(
          targetPage: totalPages,
          totalPages: totalPages,
          viewportWidth: viewportWidth,
          tileWidth: tileWidth,
          maxScrollExtent: maxScroll,
        ),
        closeTo(maxScroll, 0.01),
      );

      // HTML-esikatselun siivous poistaa tyylit, skriptit ja tagit
      final preview = TocPageThumbnailStrip.tiivistaHtmlEsikatseluksi(
        '<head><style>p{color:red}</style></head><body><h1>Luku 1</h1><p>Hei&nbsp;maailma!</p><script>x()</script></body>',
      );
      expect(preview, contains('Luku 1'));
      expect(preview, contains('Hei maailma!'));
      expect(preview, isNot(contains('color:red')));
      expect(preview, isNot(contains('x()')));
    });

    testWidgets('näyttää 2 rivissä 6 sivulayoutia, keskittää nykyisen sivun, slider vierittää ja vasta klikkaus vaihtaa sivua', (
      WidgetTester tester,
    ) async {
      final List<int> valitutSivut = [];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 380,
                child: TocPageThumbnailStrip(
                  totalPages: 24,
                  currentPage: 10,
                  accentColor: Colors.green,
                  onPageSelected: valitutSivut.add,
                  pagePreviewBuilder: (context, pageNumber, isCurrent) => Center(
                    child: Text('Esikatselu $pageNumber'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const Key('toc_thumbnail_grid'));
      final sliderFinder = find.byKey(const Key('toc_thumbnail_slider'));
      expect(gridFinder, findsOneWidget);
      expect(sliderFinder, findsOneWidget);

      // Nykyinen sivu 10 on näkyvissä ja keskimmäisessä sarakkeessa (2 riviä × 3 saraketta)
      final page10Finder = find.byKey(const ValueKey<String>('toc_thumb_page_10'));
      expect(page10Finder, findsOneWidget);
      final gridRect = tester.getRect(gridFinder);
      final page10Rect = tester.getRect(page10Finder);
      expect((page10Rect.center.dx - gridRect.center.dx).abs(), lessThan(8.0));

      // Ylälaidan sliderin vetäminen oikealle vierittää vain sivulayoutia, EI vaihda kirjan sivua
      final sliderRect = tester.getRect(sliderFinder);
      await tester.dragFrom(sliderRect.center, Offset(sliderRect.width * 0.35, 0));
      await tester.pumpAndSettle();
      expect(valitutSivut, isEmpty);

      // Listan vaakavieritys sormella päivittää slideria, EI vaihda kirjan sivua
      await tester.drag(gridFinder, const Offset(220, 0));
      await tester.pumpAndSettle();
      expect(valitutSivut, isEmpty);

      // Vasta klikkaus pienennettyyn sivulayoutiin kutsuu onPageSelected-takaisinkutsua
      final visibleTile = find.byWidgetPredicate(
        (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('toc_thumb_page_'),
      );
      expect(visibleTile, findsWidgets);
      final firstTileKey = (tester.widget(visibleTile.first).key as ValueKey<String>).value;
      final expectedPage = int.parse(firstTileKey.replaceFirst('toc_thumb_page_', ''));
      await tester.tap(visibleTile.first);
      await tester.pumpAndSettle();

      expect(valitutSivut, equals([expectedPage]));
    });
  });

  group('ProgressiveTextSelector & SelectionControlPanel', () {
    test('initFromSelection, expandSelection (+ Laajenna), shrinkSelection (<) ja shift (<< / >>) toimivat sanoilla ja lauseilla', () {
      const fullText =
          'Ensimmäinen lause alkaa tästä hienosti nyt. Toinen lause jatkaa heti perään.\n\nKolmas kappale tuo uuden aiheen.';
      final selector = ProgressiveTextSelector();

      final init = selector.initFromSelection(
        fullText: fullText,
        selectedText: 'lause',
      );
      expect(init, isNotNull);
      expect(init!.selectedText, equals('lause'));
      expect(init.levelText, equals('1 sana'));
      expect(init.canShrink, isFalse);
      expect(init.canExpand, isTrue);
      expect(init.canShiftLeft, isTrue);
      expect(init.canShiftRight, isTrue);

      // Siirretään 1 sana vasemmalle (<<) -> "Ensimmäinen"
      final shiftedLeft = selector.shiftSelectionLeft();
      expect(shiftedLeft!.selectedText, equals('Ensimmäinen'));
      expect(shiftedLeft.levelText, equals('1 sana'));
      expect(shiftedLeft.canShiftLeft, isFalse);

      // Siirretään 1 sana oikealle (>>) -> "lause"
      final shiftedRight = selector.shiftSelectionRight();
      expect(shiftedRight!.selectedText, equals('lause'));
      expect(shiftedRight.levelText, equals('1 sana'));

      // Laajennetaan (+ Laajenna / >) -> pysyy sanayksikössä: 2 sanaa -> 3 sanaa -> 4 sanaa -> 5 sanaa
      final exp1 = selector.expandSelection();
      expect(exp1!.selectedText, equals('lause alkaa'));
      expect(exp1.levelText, equals('2 sanaa'));
      expect(exp1.unit, equals(SelectionUnit.word));
      expect(exp1.canShrink, isTrue);

      final exp2 = selector.expandSelection();
      expect(exp2!.selectedText, equals('lause alkaa tästä'));
      expect(exp2.levelText, equals('3 sanaa'));

      final exp3 = selector.expandSelection();
      expect(exp3!.levelText, equals('4 sanaa'));
      final exp4 = selector.expandSelection();
      expect(exp4!.levelText, equals('5 sanaa'));

      // Supistetaan (< / Vähennä) -> 4 sanaa
      final shrunkWord = selector.shrinkSelection();
      expect(shrunkWord!.levelText, equals('4 sanaa'));

      // Vaihdetaan yksiköksi 'lause' -> 1 lause
      final asSentence = selector.setSelectionUnit(SelectionUnit.sentence);
      expect(asSentence!.unit, equals(SelectionUnit.sentence));
      expect(asSentence.levelText, equals('1 lause'));
      expect(asSentence.selectedText, contains('Ensimmäinen lause alkaa tästä hienosti nyt.'));

      // Siirretään 1 lause oikealle (>>) -> toinen lause
      final nextSentence = selector.shiftSelectionRight();
      expect(nextSentence!.levelText, equals('1 lause'));
      expect(nextSentence.selectedText, contains('Toinen lause jatkaa'));

      // Lisätään lauseiden määrää (>) -> 2 lausetta
      final twoSentences = selector.expandSelection();
      expect(twoSentences!.levelText, equals('2 lausetta'));

      // Vaihdetaan yksiköksi 'kappale' -> 1 kappale
      final asParagraph = selector.setSelectionUnit(SelectionUnit.paragraph);
      expect(asParagraph!.unit, equals(SelectionUnit.paragraph));
      expect(asParagraph.levelText, equals('1 kappale'));

      // Monirivinen lause ja otsikon kappaleet:
      const multiLinePdfText =
          '1. Introduction\n\n'
          'First sentence starts here\nand continues across a line break.\n'
          'Second sentence begins on\nthe next line and ends here!\n\n'
          '2. Methods\n\n'
          'New paragraph starts with 3.14 decimal.';
      final ml = ProgressiveTextSelector();
      ml.initFromSelection(fullText: multiLinePdfText, selectedText: 'continues');
      final mlSentence = ml.setSelectionUnit(SelectionUnit.sentence);
      expect(mlSentence!.levelText, equals('1 lause'));
      expect(
        mlSentence.selectedText,
        equals('First sentence starts here\nand continues across a line break.'),
      );

      final mlNext = ml.shiftSelectionRight();
      expect(mlNext!.levelText, equals('1 lause'));
      expect(
        mlNext.selectedText,
        equals('Second sentence begins on\nthe next line and ends here!'),
      );

      final mlThird = ml.shiftSelectionRight();
      expect(mlThird!.selectedText, equals('2. Methods'));

      // Vaihdetaan yksiköksi 'otsikon kappaleet'
      final mlHeading = ml.setSelectionUnit(SelectionUnit.headingSection);
      expect(mlHeading!.unit, equals(SelectionUnit.headingSection));
      expect(mlHeading.levelText, equals('1 otsikon kappaleet'));
      expect(mlHeading.selectedText, contains('2. Methods'));
      expect(mlHeading.selectedText, contains('New paragraph starts with 3.14 decimal.'));

      // Siirretään otsikon kappaleet vasemmalle (<<) -> ensimmäinen otsikko + sen kappaleet
      final prevHeading = ml.shiftSelectionLeft();
      expect(prevHeading!.selectedText, contains('1. Introduction'));
      expect(prevHeading.selectedText, contains('Second sentence begins on'));
    });

    testWidgets('SelectionControlPanel näyttää suurennetut << < [yksikkö] > >> ja yksikkövalikon', (tester) async {
      await AppLocaleService.asetaKieli('fi');
      int shiftLeftCount = 0;
      int shrinkCount = 0;
      int expandCount = 0;
      int shiftRightCount = 0;
      SelectionUnit? pickedUnit;

      final res = ProgressiveSelectionResult(
        selectedText: 'Introduction',
        noticeText: 'Valittu: 1 sana (1 sanaa)',
        levelText: '1 sana',
        unit: SelectionUnit.word,
        sentenceCount: 1,
        paragraphCount: 1,
        wordCount: 1,
        canShrink: true,
        canExpand: true,
        canShiftLeft: true,
        canShiftRight: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                SelectionControlPanel(
                  result: res,
                  onUnitChanged: (u) => pickedUnit = u,
                  onShiftLeft: () => shiftLeftCount++,
                  onShrink: () => shrinkCount++,
                  onExpand: () => expandCount++,
                  onShiftRight: () => shiftRightCount++,
                  onDismiss: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('1 sana'), findsOneWidget);
      expect(find.text('+ Laajenna'), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_double_arrow_left), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_double_arrow_right), findsOneWidget);

      await tester.tap(find.byIcon(Icons.keyboard_double_arrow_left));
      await tester.tap(find.byIcon(Icons.chevron_left));
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.tap(find.byIcon(Icons.keyboard_double_arrow_right));
      await tester.tap(find.text('+ Laajenna'));
      await tester.pump();

      expect(shiftLeftCount, equals(1));
      expect(shrinkCount, equals(1));
      expect(expandCount, equals(2));
      expect(shiftRightCount, equals(1));

      // Avataan yksikkövalikko keskeltä ja valitaan 'otsikon kappaleet'
      await tester.tap(find.text('1 sana'));
      await tester.pumpAndSettle();
      expect(find.text('sana'), findsOneWidget);
      expect(find.text('lause'), findsOneWidget);
      expect(find.text('kappale'), findsOneWidget);
      expect(find.text('otsikon kappaleet'), findsOneWidget);
      await tester.tap(find.text('otsikon kappaleet'));
      await tester.pumpAndSettle();
      expect(pickedUnit, equals(SelectionUnit.headingSection));
    });
  });

  group('AppLocaleService (GUI & Help monikielisyys)', () {
    test('resolveSystemLanguage tukee fi, en, de, fr, sv, es ja palauttaa en muille', () {
      expect(AppLocaleService.resolveSystemLanguage(const Locale('fi')), equals('fi'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('en')), equals('en'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('de')), equals('de'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('fr')), equals('fr'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('sv')), equals('sv'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('es')), equals('es'));
      expect(AppLocaleService.resolveSystemLanguage(const Locale('ja')), equals('en'));
    });

    test('asetaKieli vaihtaa GUI- ja Help-tekstit kaikkiin 6 kieleen ja tallentaa valinnan', () async {
      final expectedBookshelf = {
        'fi': 'Kirjahylly',
        'en': 'Bookshelf',
        'de': 'Bücherregal',
        'fr': 'Bibliothèque',
        'sv': 'Bokhylla',
        'es': 'Biblioteca',
      };
      final expectedHelp = {
        'fi': 'fepubreader – Käyttöohje',
        'en': 'fepubreader – User Guide',
        'de': 'fepubreader – Benutzerhandbuch',
        'fr': 'fepubreader – Guide d’utilisation',
        'sv': 'fepubreader – Användarguide',
        'es': 'fepubreader – Guía de uso',
      };

      for (final code in AppLocaleService.supportedLanguages) {
        await AppLocaleService.asetaKieli(code);
        expect(AppLocaleService.selectedCode, equals(code));
        expect(AppLocaleService.lang, equals(code));
        expect(AppLocaleService.localeNotifier.value, equals(Locale(code)));
        expect(AppLocaleService.t('bookshelfTitle'), equals(expectedBookshelf[code]));
        expect(AppLocaleService.t('helpTitle'), equals(expectedHelp[code]));
        expect(AppLocaleService.t('helpSec1Title'), isNotEmpty);
        expect(AppLocaleService.t('helpSec5Body'), isNotEmpty);
      }

      await AppLocaleService.asetaKieli('de');
      await AppLocaleService.alusta();
      expect(AppLocaleService.selectedCode, equals('de'));
      expect(AppLocaleService.lang, equals('de'));

      await AppLocaleService.asetaKieli('auto');
      expect(AppLocaleService.selectedCode, equals('auto'));
    });
  });
}
