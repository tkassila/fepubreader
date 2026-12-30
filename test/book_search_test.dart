import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/data/indexed_book_scanner.dart';
import 'package:fepubreader/util/book_search_service.dart';
import 'package:fepubreader/view/book_search_page.dart';

List<IndexedBook> _createTestBooks() => [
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
    BookSearchService.clearSession();
    SharedPreferences.setMockInitialValues({});
  });

  group('BookSearchService moniehdollinen suodatus ja tallennus', () {
    test('hakukontrollit rajaavat tulosta kumulatiivisesti (AND) eri metatietokentistä', () {
      final books = _createTestBooks();

      // Criterion 1: Publisher = WSOY -> all 3
      final criterion1 = [const BookSearchCriterion(field: BookMetaField.publisher, query: 'WSOY')];
      expect(BookSearchService.filterBooks(books, criterion1).length, equals(3));

      // Criterion 1 + Criterion 2: Author = vaino linna (diacritic-insensitive) -> 2 books
      final criteria1And2 = [
        ...criterion1,
        const BookSearchCriterion(field: BookMetaField.author, query: 'vaino linna'),
      ];
      expect(BookSearchService.filterBooks(books, criteria1And2).length, equals(2));

      // Criterion 1 + Criterion 2 + Criterion 3: Publish year = 1959 -> only 1 book
      final criteria123 = [
        ...criteria1And2,
        const BookSearchCriterion(field: BookMetaField.publishYear, query: '1959'),
      ];
      final result = BookSearchService.filterBooks(books, criteria123);
      expect(result.length, equals(1));
      expect(result.first.title, equals('Täällä Pohjantähden alla'));
    });

    test('tallennaHakuehdotLevylle tallentaa vain ehdot (ei tuloksia) ja istunto muistaa molemmat', () async {
      final books = _createTestBooks();
      final criteria = [
        const BookSearchCriterion(field: BookMetaField.author, query: 'Linna'),
        const BookSearchCriterion(field: BookMetaField.tags, query: 'Sota'),
      ];
      final results = BookSearchService.filterBooks(books, criteria);
      expect(results.length, equals(1));

      BookSearchService.saveToSession(
        ehdot: criteria,
        caseSensitive: false,
        tulokset: results,
      );
      await BookSearchService.saveCriteriaToDisk(
        ehdot: criteria,
        caseSensitive: false,
      );

      // Session restores criteria + results with updated reading position
      final updatedBooks = _createTestBooks();
      updatedBooks.first.lastReadPage = 77;
      final session = BookSearchService.loadFromSession(updatedBooks);
      expect(session, isNotNull);
      expect(session!.ehdot.length, equals(2));
      expect(session.tulokset.length, equals(1));
      expect(session.tulokset.first.lastReadPage, equals(77));

      // Simulate restart (empty session, only search criteria on disk)
      BookSearchService.clearSession();
      expect(BookSearchService.hasSessionSearch, isFalse);

      final fromDisk = await BookSearchService.lataaHakuehdotLevylta();
      expect(fromDisk, isNotNull);
      expect(fromDisk!.ehdot.length, equals(2));
      expect(fromDisk.ehdot[0].field, equals(BookMetaField.author));
      expect(fromDisk.ehdot[0].query, equals('Linna'));
      expect(fromDisk.ehdot[1].field, equals(BookMetaField.tags));
      expect(fromDisk.ehdot[1].query, equals('Sota'));
    });
  });

  group('BookSearchPage käyttöliittymätestit', () {
    testWidgets('hakukontrollien lisäys/poisto, metatietojen avaus lyhyellä ja kirjan avaus pitkällä painalluksella', (tester) async {
      final books = _createTestBooks();
      IndexedBook? openedBook;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  openedBook = await Navigator.push<IndexedBook>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BookSearchPage(kirjat: books),
                    ),
                  );
                },
                child: const Text('Avaa haku'),
              ),
            ),
          ),
        ),
      );

      // Open the search page
      await tester.tap(find.text('Avaa haku'));
      await tester.pumpAndSettle();

      // The first search control cannot be removed
      expect(find.byIcon(Icons.remove_circle_outline), findsNothing);
      expect(find.text('Hakuehto 1'), findsOneWidget);

      // Add a second search control (defaults to Author)
      await tester.tap(find.text('Lisää hakuehto'));
      await tester.pumpAndSettle();
      expect(find.text('Hakuehto 2 (rajaa tulosta)'), findsOneWidget);
      expect(find.byIcon(Icons.remove_circle_outline), findsOneWidget);

      // Type "Linna" into the 2nd field and press Search
      final textFields = find.byType(TextField);
      await tester.enterText(textFields.at(1), 'Linna');
      await tester.tap(find.text('Hae'));
      await tester.pumpAndSettle();

      // Finds 2 books (Tuntematon sotilas + Täällä Pohjantähden alla)
      expect(find.text('Tuntematon sotilas'), findsOneWidget);
      expect(find.text('Täällä Pohjantähden alla'), findsOneWidget);
      expect(find.text('Sinuhe egyptiläinen'), findsNothing);

      // Short tap on the 1st book expands its metadata under the row
      await tester.tap(find.text('Tuntematon sotilas'));
      await tester.pumpAndSettle();
      expect(find.text('Sota, Klassikko, Historia'), findsOneWidget);

      // Scroll the 2nd book into view and expand its metadata under the row
      await tester.scrollUntilVisible(
        find.text('Täällä Pohjantähden alla'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Täällä Pohjantähden alla'));
      await tester.pumpAndSettle();
      expect(find.text('Pohjantähti (#1)'), findsOneWidget);
      expect(find.text('Sota, Klassikko, Historia'), findsNothing);

      // Scroll up and remove the 2nd criterion -> result list expands back to 3 books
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

      // Short tap expands metadata (without the old long-press hint) and tapping
      // "Avaa kirja lukuun" returns the book for reading
      await tester.tap(find.text('Sinuhe egyptiläinen'));
      await tester.pumpAndSettle();
      expect(find.text('Pitkä painallus rivillä avaa kirjan lukemista varten'), findsNothing);
      await tester.ensureVisible(find.text('Avaa kirja lukuun'));
      await tester.tap(find.text('Avaa kirja lukuun'));
      await tester.pumpAndSettle();
      expect(openedBook, isNotNull);
      expect(openedBook!.title, equals('Sinuhe egyptiläinen'));

      // Reopen the search page -> remembers the previous search and results immediately
      await tester.tap(find.text('Avaa haku'));
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);
      expect(find.textContaining('Hakutulokset: 3 / 3'), findsOneWidget);
    });

    testWidgets('sovelluksen uudelleenkäynnistyksen jälkeen lataa vain hakuehdot ilman vanhoja tuloksia', (tester) async {
      final books = _createTestBooks();
      await BookSearchService.saveCriteriaToDisk(
        ehdot: const [
          BookSearchCriterion(field: BookMetaField.author, query: 'Waltari'),
        ],
        caseSensitive: false,
      );
      BookSearchService.clearSession();

      await tester.pumpWidget(
        MaterialApp(home: BookSearchPage(kirjat: books)),
      );
      await tester.pumpAndSettle();

      // Criteria are loaded into the field, but results are not shown before pressing Search
      expect(find.text('Waltari'), findsOneWidget);
      expect(find.text('Sinuhe egyptiläinen'), findsNothing);
      expect(find.textContaining('Aiemmat hakuehdot ladattu'), findsOneWidget);

      // Press Search -> new search produces the result
      await tester.tap(find.text('Hae'));
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);
    });

    testWidgets('dynaaminen haku näyttää heti 0 kirjaa alapuolisessa listassa ilman Hae-napin painamista', (tester) async {
      final books = _createTestBooks();

      await tester.pumpWidget(
        MaterialApp(home: BookSearchPage(kirjat: books)),
      );
      await tester.pumpAndSettle();

      // Enter text that matches no books -> the list must update immediately to 0 books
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

      final books = _createTestBooks();
      IndexedBook? updatedBook;
      IndexedBook? deletedBook;

      await tester.pumpWidget(
        MaterialApp(
          home: BookSearchPage(
            kirjat: books,
            onKirjaPaivitetty: (b) => updatedBook = b,
            onKirjaPoistettu: (b) => deletedBook = b,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search "Sinuhe" -> one result row
      await tester.enterText(find.byType(TextField).first, 'Sinuhe');
      await tester.pumpAndSettle();
      expect(find.text('Sinuhe egyptiläinen'), findsOneWidget);

      // The row has both edit and delete icons
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);

      // 1. Test the metadata edit dialog
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Muokkaa kirjan tietoja'), findsOneWidget);

      final titleField = find.widgetWithText(TextField, 'Sinuhe egyptiläinen');
      expect(titleField, findsOneWidget);
      await tester.enterText(titleField, 'Sinuhe (Uusi laitos)');
      Future<void> flushIo() async {
        for (int i = 0; i < 12; i++) {
          await tester.pump();
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 10)));
        }
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Tallenna'));
      await flushIo();
      await tester.pump(const Duration(milliseconds: 350));

      expect(updatedBook?.title, equals('Sinuhe (Uusi laitos)'));
      expect(find.text('Sinuhe (Uusi laitos)'), findsOneWidget);

      // 2. Test the delete icon and confirmation dialog: first Cancel -> book remains
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      expect(find.text('Poistetaanko kirja?'), findsOneWidget);
      expect(find.text('Ei (Peruuta)'), findsOneWidget);
      expect(find.text('Kyllä, poista'), findsOneWidget);

      await tester.tap(find.text('Ei (Peruuta)'));
      await tester.pumpAndSettle();
      expect(deletedBook, isNull);
      expect(find.text('Sinuhe (Uusi laitos)'), findsOneWidget);

      // 3. Confirm deletion -> book is removed from results and callback is called
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kyllä, poista'));
      await flushIo();

      expect(deletedBook?.path, equals('/storage/emulated/0/Books/sinuhe.pdf'));
      expect(find.text('Sinuhe (Uusi laitos)'), findsNothing);
    });

    test('findDuplicatesByTitle löytää samannimiset kirjat eri formaateissa ja painoksissa', () {
      final books = [
        IndexedBook(title: 'Dune', path: '/Books/dune.epub', isPdf: false, thumbnailPath: '', publishYear: 1965),
        IndexedBook(title: 'dune', path: '/Books/dune_2nd.pdf', isPdf: true, thumbnailPath: '', publishYear: 2020),
        IndexedBook(title: 'Unique Book', path: '/Books/unique.epub', isPdf: false, thumbnailPath: ''),
        IndexedBook(
          title: 'Dune',
          path: '/Books/dune_deleted.epub',
          isPdf: false,
          thumbnailPath: '',
          isDeletedByUser: true,
        ),
      ];

      final incase = BookSearchService.findDuplicatesByTitle(books, caseSensitive: false);
      expect(incase.length, equals(2));
      expect(incase.map((b) => b.path).toSet(), equals({'/Books/dune.epub', '/Books/dune_2nd.pdf'}));

      final sensitive = BookSearchService.findDuplicatesByTitle(books, caseSensitive: true);
      expect(sensitive, isEmpty);

      final roundTrip = IndexedBook.fromJson(books.last.toJson());
      expect(roundTrip.isDeletedByUser, isTrue);
    });

    testWidgets('Hae duplikaateja -ikoni ja Poistetut kirjat -ikoni toimivat hakusivulla', (tester) async {
      final sampleBooks = [
        IndexedBook(title: 'Dune', path: '/Books/dune.epub', isPdf: false, thumbnailPath: '', author: 'Frank Herbert'),
        IndexedBook(title: 'Dune', path: '/Books/dune.pdf', isPdf: true, thumbnailPath: '', author: 'Frank Herbert', publishYear: 2021),
        IndexedBook(title: 'Other Book', path: '/Books/other.epub', isPdf: false, thumbnailPath: '', author: 'Jane Doe'),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: BookSearchPage(kirjat: sampleBooks),
        ),
      );
      await tester.pumpAndSettle();

      // Tap "Hae duplikaateja" icon
      await tester.tap(find.byTooltip('Hae duplikaateja'));
      await tester.pumpAndSettle();

      expect(find.text('Dune'), findsNWidgets(2));
      expect(find.text('Other Book'), findsNothing);

      // Narrow duplicate results using the title search field
      await tester.enterText(find.byType(TextField).first, 'Dune');
      await tester.pumpAndSettle();
      // 1 EditableText in the search field + 2 matching result rows
      expect(find.text('Dune'), findsNWidgets(3));

      // Entering a non-matching query empties the duplicate list
      await tester.enterText(find.byType(TextField).first, 'Nonexistent');
      await tester.pumpAndSettle();
      expect(find.text('Dune'), findsNothing);

      // Open "Poistetut kirjat" page
      await tester.tap(find.byTooltip('Poistetut kirjat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      for (int i = 0; i < 10; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(find.text('Poistetut kirjat (0)'), findsOneWidget);
      expect(find.text('Ei käyttäjän poistamia kirjoja.'), findsOneWidget);
      expect(find.byTooltip('Kirjoita user_deleted_books.json /Books-hakemistoon'), findsOneWidget);
    });
  });
}
