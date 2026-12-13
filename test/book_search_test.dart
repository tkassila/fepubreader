import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/data/indexed_book_scanner.dart';
import 'package:fepubreader/util/book_search_service.dart';
import 'package:fepubreader/view/book_search_page.dart';

List<IndexedBook> _luoTestiKirjat() => [
      IndexedBook(
        title: 'Tuntematon sotilas',
        path: '/storage/emulated/0/Books/tuntematon.epub',
        isPdf: false,
        thumbnailPath: '',
        author: 'Väinö Linna',
        publisher: 'WSOY',
        publishDateText: '1954',
        publishYear: 1954,
        tags: ['Sota', 'Klassikko', 'Historia'],
        series: '',
        seriesNumber: '',
        lastReadPage: 12,
      ),
      IndexedBook(
        title: 'Täällä Pohjantähden alla',
        path: '/storage/emulated/0/Books/pohjantahti.epub',
        isPdf: false,
        thumbnailPath: '',
        author: 'Väinö Linna',
        publisher: 'WSOY',
        publishDateText: '1959',
        publishYear: 1959,
        tags: ['Historia', 'Romaani'],
        series: 'Pohjantähti',
        seriesNumber: '1',
        lastReadPage: 5,
      ),
      IndexedBook(
        title: 'Sinuhe egyptiläinen',
        path: '/storage/emulated/0/Books/sinuhe.pdf',
        isPdf: true,
        thumbnailPath: '',
        author: 'Mika Waltari',
        publisher: 'WSOY',
        publishDateText: '1945',
        publishYear: 1945,
        tags: ['Historia', 'Klassikko'],
        series: '',
        seriesNumber: '',
        lastReadPage: 100,
      ),
    ];

void main() {
  setUp(() {
    BookSearchService.nollaaIstunto();
    SharedPreferences.setMockInitialValues({});
  });

  group('BookSearchService moniehdollinen suodatus ja tallennus', () {
    test('hakukontrollit rajaavat tulosta kumulatiivisesti (AND) eri metatietokentistä', () {
      final kirjat = _luoTestiKirjat();

      // Ehto 1: Kustantaja = WSOY -> kaikki 3
      final ehto1 = [const BookSearchCriterion(field: BookMetaField.publisher, query: 'WSOY')];
      expect(BookSearchService.suodataKirjat(kirjat, ehto1).length, equals(3));

      // Ehto 1 + Ehto 2: Kirjailija = vaino linna (ääkkösneutraali) -> 2 kirjaa
      final ehto1Ja2 = [
        ...ehto1,
        const BookSearchCriterion(field: BookMetaField.author, query: 'vaino linna'),
      ];
      expect(BookSearchService.suodataKirjat(kirjat, ehto1Ja2).length, equals(2));

      // Ehto 1 + Ehto 2 + Ehto 3: Julkaisuvuosi = 1959 -> vain 1 kirja
      final ehto123 = [
        ...ehto1Ja2,
        const BookSearchCriterion(field: BookMetaField.publishYear, query: '1959'),
      ];
      final tulos = BookSearchService.suodataKirjat(kirjat, ehto123);
      expect(tulos.length, equals(1));
      expect(tulos.first.title, equals('Täällä Pohjantähden alla'));
    });

    test('tallennaHakuehdotLevylle tallentaa vain ehdot (ei tuloksia) ja istunto muistaa molemmat', () async {
      final kirjat = _luoTestiKirjat();
      final ehdot = [
        const BookSearchCriterion(field: BookMetaField.author, query: 'Linna'),
        const BookSearchCriterion(field: BookMetaField.tags, query: 'Sota'),
      ];
      final tulokset = BookSearchService.suodataKirjat(kirjat, ehdot);
      expect(tulokset.length, equals(1));

      BookSearchService.tallennaIstuntoon(
        ehdot: ehdot,
        caseSensitive: false,
        tulokset: tulokset,
      );
      await BookSearchService.tallennaHakuehdotLevylle(
        ehdot: ehdot,
        caseSensitive: false,
      );

      // Istunto palauttaa ehdot + tulokset päivitetyllä lukukohdalla
      final paivitetytKirjat = _luoTestiKirjat();
      paivitetytKirjat.first.lastReadPage = 77;
      final istunto = BookSearchService.haeIstunnosta(paivitetytKirjat);
      expect(istunto, isNotNull);
      expect(istunto!.ehdot.length, equals(2));
      expect(istunto.tulokset.length, equals(1));
      expect(istunto.tulokset.first.lastReadPage, equals(77));

      // Uudelleenkäynnistyksen simulointi (istunto tyhjä, levyllä vain hakuehdot)
      BookSearchService.nollaaIstunto();
      expect(BookSearchService.hasSessionSearch, isFalse);

      final levylta = await BookSearchService.lataaHakuehdotLevylta();
      expect(levylta, isNotNull);
      expect(levylta!.ehdot.length, equals(2));
      expect(levylta.ehdot[0].field, equals(BookMetaField.author));
      expect(levylta.ehdot[0].query, equals('Linna'));
      expect(levylta.ehdot[1].field, equals(BookMetaField.tags));
      expect(levylta.ehdot[1].query, equals('Sota'));
    });
  });

  group('BookSearchPage käyttöliittymätestit', () {
    testWidgets('hakukontrollien lisäys/poisto, metatietojen avaus lyhyellä ja kirjan avaus pitkällä painalluksella', (tester) async {
      final kirjat = _luoTestiKirjat();
      IndexedBook? avattuKirja;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  avattuKirja = await Navigator.push<IndexedBook>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BookSearchPage(kirjat: kirjat),
                    ),
                  );
                },
                child: const Text('Avaa haku'),
              ),
            ),
          ),
        ),
      );

      // Avataan hakusivu
      await tester.tap(find.text('Avaa haku'));
      await tester.pumpAndSettle();

      // Ensimmäistä hakukontrollia ei voi poistaa
      expect(find.byIcon(Icons.remove_circle_outline), findsNothing);
      expect(find.text('Hakuehto 1'), findsOneWidget);

      // Lisätään toinen hakukontrolli (oletuksena Kirjailija)
      await tester.tap(find.text('Lisää hakuehto'));
      await tester.pumpAndSettle();
      expect(find.text('Hakuehto 2 (rajaa tulosta)'), findsOneWidget);
      expect(find.byIcon(Icons.remove_circle_outline), findsOneWidget);

      // Kirjoitetaan 2. kenttään "Linna" ja painetaan Hae
      final tekstikentat = find.byType(TextField);
      await tester.enterText(tekstikentat.at(1), 'Linna');
      await tester.tap(find.text('Hae'));
      await tester.pumpAndSettle();

      // Löytyy 2 kirjaa (Tuntematon sotilas + Täällä Pohjantähden alla)
      expect(find.text('Tuntematon sotilas'), findsOneWidget);
      expect(find.text('Täällä Pohjantähden alla'), findsOneWidget);
      expect(find.text('Sinuhe egyptiläinen'), findsNothing);

      // Lyhyt painallus 1. kirjaan avaa sen metatiedot rivin alle
      await tester.tap(find.text('Tuntematon sotilas'));
      await tester.pumpAndSettle();
      expect(find.text('Sota, Klassikko, Historia'), findsOneWidget);

      // Vieritetään 2. kirja näkyviin ja avataan sen metatiedot rivin alle
      await tester.scrollUntilVisible(
        find.text('Täällä Pohjantähden alla'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Täällä Pohjantähden alla'));
      await tester.pumpAndSettle();
      expect(find.text('Pohjantähti (#1)'), findsOneWidget);
      expect(find.text('Sota, Klassikko, Historia'), findsNothing);

      // Vieritetään ylös ja poistetaan 2. hakuehto -> tuloslista laajenee takaisin 3 kirjaan
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byIcon(Icons.remove_circle_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.remove_circle_outline));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Sinuhe egyptiläinen'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Sinuhe egyptiläinen'));
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);

      // Pitkä painallus kirjaan palauttaa kirjan lukemista varten
      await tester.longPress(find.text('Sinuhe egyptiläinen'));
      await tester.pumpAndSettle();
      expect(avattuKirja, isNotNull);
      expect(avattuKirja!.title, equals('Sinuhe egyptiläinen'));

      // Avataan hakusivu uudelleen -> muistaa edellisen haun ja tulokset heti
      await tester.tap(find.text('Avaa haku'));
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);
      expect(find.textContaining('Hakutulokset: 3 / 3'), findsOneWidget);
    });

    testWidgets('sovelluksen uudelleenkäynnistyksen jälkeen lataa vain hakuehdot ilman vanhoja tuloksia', (tester) async {
      final kirjat = _luoTestiKirjat();
      await BookSearchService.tallennaHakuehdotLevylle(
        ehdot: const [
          BookSearchCriterion(field: BookMetaField.author, query: 'Waltari'),
        ],
        caseSensitive: false,
      );
      BookSearchService.nollaaIstunto();

      await tester.pumpWidget(
        MaterialApp(home: BookSearchPage(kirjat: kirjat)),
      );
      await tester.pumpAndSettle();

      // Ehdot on ladattu kenttään, mutta tuloksia ei näytetä ennen Hae-painallusta
      expect(find.text('Waltari'), findsOneWidget);
      expect(find.text('Sinuhe egyptiläinen'), findsNothing);
      expect(find.textContaining('Aiemmat hakuehdot ladattu'), findsOneWidget);

      // Painetaan Hae -> uusi haku tuottaa tuloksen
      await tester.tap(find.text('Hae'));
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);
    });

    testWidgets('dynaaminen haku näyttää heti 0 kirjaa alapuolisessa listassa ilman Hae-napin painamista', (tester) async {
      final kirjat = _luoTestiKirjat();

      await tester.pumpWidget(
        MaterialApp(home: BookSearchPage(kirjat: kirjat)),
      );
      await tester.pumpAndSettle();

      // Kirjoitetaan teksti, jolla ei löydy yhtään kirjaa -> listan tulee päivittyä heti 0 kirjaan
      await tester.enterText(find.byType(TextField).first, 'olematonkirja123');
      await tester.pumpAndSettle();

      expect(find.text('Hakutulokset: 0 / 3 kirjaa'), findsOneWidget);
      expect(
        find.text('0 kirjaa — hakuehdoilla ei löytynyt yhtään kirjaa.'),
        findsOneWidget,
      );
    });

    testWidgets('hakutulosrivillä on metatietojen muokkausikoni ja poistoikoni vahvistuksella', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('fepub_search_edit_');
      const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async => tempDir.path);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final kirjat = _luoTestiKirjat();
      IndexedBook? paivitettyKirja;
      IndexedBook? poistettuKirja;

      await tester.pumpWidget(
        MaterialApp(
          home: BookSearchPage(
            kirjat: kirjat,
            onKirjaPaivitetty: (k) => paivitettyKirja = k,
            onKirjaPoistettu: (k) => poistettuKirja = k,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Haetaan "Sinuhe" -> yksi hakutulosrivi
      await tester.enterText(find.byType(TextField).first, 'Sinuhe');
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);

      // Rivilta löytyvät sekä muokkaus- että poistoikoni
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);

      // 1. Testataan metatietojen muokkausdialogi
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Muokkaa kirjan tietoja'), findsOneWidget);

      final titleField = find.widgetWithText(TextField, 'Sinuhe egyptiläinen');
      expect(titleField, findsOneWidget);
      await tester.enterText(titleField, 'Sinuhe (Uusi laitos)');
      Future<void> tyhjennaIo() async {
        for (int i = 0; i < 12; i++) {
          await tester.pump();
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 10)));
        }
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Tallenna'));
      await tyhjennaIo();
      await tester.pump(const Duration(milliseconds: 350));

      expect(paivitettyKirja?.title, equals('Sinuhe (Uusi laitos)'));
      expect(find.text('Sinuhe (Uusi laitos)'), findsOneWidget);

      // 2. Testataan poistoikoni ja vahvistusdialogi: ensin Peruuta -> kirja säilyy
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      expect(find.text('Poistetaanko kirja?'), findsOneWidget);
      expect(find.text('Ei (Peruuta)'), findsOneWidget);
      expect(find.text('Kyllä, poista'), findsOneWidget);

      await tester.tap(find.text('Ei (Peruuta)'));
      await tester.pumpAndSettle();
      expect(poistettuKirja, isNull);
      expect(find.text('Sinuhe (Uusi laitos)'), findsOneWidget);

      // 3. Vahvistetaan poisto -> kirja poistuu tuloksista ja callback kutsutaan
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kyllä, poista'));
      await tyhjennaIo();

      expect(poistettuKirja?.path, equals('/storage/emulated/0/Books/sinuhe.pdf'));
      expect(find.text('Sinuhe (Uusi laitos)'), findsNothing);
    });
  });
}
