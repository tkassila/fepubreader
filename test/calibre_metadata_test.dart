import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/data/indexed_book_scanner.dart';
import 'package:fepubreader/util/book_import_service.dart';
import 'package:fepubreader/util/book_search_service.dart';
import 'package:fepubreader/util/book_storage_service.dart';
import 'package:fepubreader/util/calibre_metadata_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('CalibreMetadataService (/Books/calibre_metadata.json)', () {
    test('parsii calibre_metadata.example.json -tiedoston kaikki kentät oikein', () async {
      final exampleFile = File('calibre_metadata.example.json');
      expect(await exampleFile.exists(), isTrue);

      final content = await exampleFile.readAsString();
      final catalog = CalibreMetadataService.parseJson(content, sourceModifiedTimestamp: 123456);

      expect(catalog, isNotNull);
      expect(catalog!.schemaVersion, equals(1));
      expect(catalog.generatedBy, equals('ReceiveCalibreBooks'));
      expect(catalog.bookCount, equals(3));

      // 1. PDF book (HTML description cleaned, pubDate -> year 2011, ISBN, rating, languages)
      final spring = catalog.findForBook('Craig Walls - Spring in Action, Third Edition.pdf');
      expect(spring, isNotNull);
      expect(spring!.title, equals('Spring in Action, Third Edition'));
      expect(spring.authorString, equals('Craig Walls'));
      expect(spring.publisher, equals('Manning Publications'));
      expect(spring.publishYear, equals(2011));
      expect(spring.publishDateText, equals('2011-06-15'));
      expect(spring.tags, containsAll(['Java', 'Spring', 'Software Engineering']));
      expect(spring.description, contains('Comprehensive guide to the Spring Framework'));
      expect(spring.description, isNot(contains('<p>')));
      expect(spring.languages, equals(['eng']));
      expect(spring.isbn, equals('9781935182351'));
      expect(spring.rating, equals(4.5));
      expect(spring.metadataSha256, isNotEmpty);

      // 2. EPUB book (series + series number 1.0 -> "1", Finnish language)
      final linna = catalog.findForBook('/storage/emulated/0/Books/Väinö Linna - Täällä Pohjantähden alla.epub');
      expect(linna, isNotNull);
      expect(linna!.title, equals('Täällä Pohjantähden alla'));
      expect(linna.authorString, equals('Väinö Linna'));
      expect(linna.series, equals('Täällä Pohjantähden alla'));
      expect(linna.seriesNumber, equals('1'));
      expect(linna.publishYear, equals(1959));
      expect(linna.languages, equals(['fin']));
      expect(linna.rating, equals(5.0));

      // 3. MOBI -> EPUB conversion stem match and case-insensitive lookup
      final convertedEpub = catalog.findForBook('Tuntematon - Vanha muistiinpano.epub');
      expect(convertedEpub, isNotNull);
      expect(convertedEpub!.title, equals('Vanha muistiinpano'));
      expect(convertedEpub.publisher, equals('Tuntematon'));
      expect(convertedEpub.publishYear, equals(0));
      expect(convertedEpub.rating, isNull);

      final caseInsensitive = catalog.findForBook('craig walls - spring in action, third edition.pdf');
      expect(caseInsensitive?.title, equals('Spring in Action, Third Edition'));
    });

    test('lataaKansiosta lukee tiedoston suoraan kansiosta ja palauttaa null kun tiedosto puuttuu', () async {
      final tempDir = await Directory.systemTemp.createTemp('fepub_calibre_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      // Missing file -> returns null (fallback to book's embedded metadata)
      expect(await CalibreMetadataService.loadFromFolder(tempDir.path), isNull);

      // Copy example as /Books/calibre_metadata.json
      final exampleContent = await File('calibre_metadata.example.json').readAsString();
      await File(p.join(tempDir.path, 'calibre_metadata.json')).writeAsString(exampleContent);

      final loaded = await CalibreMetadataService.loadFromFolder(tempDir.path);
      expect(loaded, isNotNull);
      expect(loaded!.bookCount, equals(3));
      expect(loaded.sourceModifiedTimestamp, greaterThan(0));
    });

    test('sovellaCalibreMetatiedot säilyttää käyttäjän lukutiedot ja tukee hakua uusilla kentillä', () async {
      final exampleContent = await File('calibre_metadata.example.json').readAsString();
      final catalog = CalibreMetadataService.parseJson(exampleContent)!;
      final meta = catalog.findForBook('Craig Walls - Spring in Action, Third Edition.pdf')!;

      final previous = IndexedBook(
        title: 'Vanha otsikko',
        path: '/Books/Craig Walls - Spring in Action, Third Edition.pdf',
        isPdf: true,
        thumbnailPath: 'thumb.png',
        lastReadPage: 42,
        lastReadScrollRatio: 0.35,
        lastReadTimestamp: 999999,
        totalPages: 400,
        readProgressRatio: 0.25,
        isFavorite: true,
        isFinished: false,
        collections: const ['Ohjelmointi'],
      );

      final updated = IndexedBookScanner.applyCalibreMetadata(
        calibreMeta: meta,
        path: previous.path,
        isPdf: true,
        thumbnailPath: previous.thumbnailPath,
        fileModifiedTimestamp: 500000,
        lastReadPage: previous.lastReadPage,
        lastReadScrollRatio: previous.lastReadScrollRatio,
        lastReadTimestamp: previous.lastReadTimestamp,
        vanhaKirja: previous,
      );

      // Calibre metadata was updated
      expect(updated.title, equals('Spring in Action, Third Edition'));
      expect(updated.metadataSource, equals('calibre'));
      expect(updated.calibreMetadataSha256, equals(meta.metadataSha256));
      expect(updated.isbn, equals('9781935182351'));
      expect(updated.languages, equals(['eng']));
      expect(updated.rating, equals(4.5));

      // User's own reading data remained untouched
      expect(updated.lastReadPage, equals(42));
      expect(updated.readProgressRatio, equals(0.25));
      expect(updated.totalPages, equals(400));
      expect(updated.isFavorite, isTrue);
      expect(updated.collections, equals(['Ohjelmointi']));

      // JSON serialization preserves the new fields
      final roundTrip = IndexedBook.fromJson(updated.toJson());
      expect(roundTrip.description, equals(updated.description));
      expect(roundTrip.isbn, equals('9781935182351'));
      expect(roundTrip.languages, equals(['eng']));
      expect(roundTrip.rating, equals(4.5));
      expect(roundTrip.metadataSource, equals('calibre'));
      expect(roundTrip.calibreMetadataSha256, equals(meta.metadataSha256));

      // Search page filtering also works with description, ISBN, and language
      expect(
        BookSearchService.filterBooks(
          [roundTrip],
          const [
            BookSearchCriterion(field: BookMetaField.description, query: 'dependency injection'),
            BookSearchCriterion(field: BookMetaField.isbn, query: '9781935182351'),
            BookSearchCriterion(field: BookMetaField.languages, query: 'eng'),
          ],
        ),
        hasLength(1),
      );
    });

    test('eriformaattinen käsin tuotu tiedosto (esim. .pdf) ei peri .epub-kirjan Calibre-metatietoja', () async {
      final exampleContent = await File('calibre_metadata.example.json').readAsString();
      final catalog = CalibreMetadataService.parseJson(exampleContent)!;

      // .mobi -> .epub conversion still matches
      expect(catalog.findForBook('Tuntematon - Vanha muistiinpano.epub'), isNotNull);

      // But a manually imported PDF with the same stem as a Calibre EPUB must NOT inherit the EPUB's metadata
      expect(
        catalog.findForBook('Väinö Linna - Täällä Pohjantähden alla.pdf'),
        isNull,
      );
    });

    test('käsin tuodut uudet kirjat ja calibre_metadata.json toimivat saumattomasti yhdessä', () async {
      final rootDir = await Directory.systemTemp.createTemp('fepub_import_calibre_');
      final booksDir = Directory(p.join(rootDir.path, 'Books'))..createSync(recursive: true);
      final importSrcDir = Directory(p.join(rootDir.path, 'ImportSource'))..createSync(recursive: true);
      final appSupportDir = Directory(p.join(rootDir.path, 'AppSupport'))..createSync(recursive: true);

      const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
        switch (call.method) {
          case 'getApplicationSupportDirectory':
          case 'getApplicationDocumentsDirectory':
          case 'getTemporaryDirectory':
            return appSupportDir.path;
          default:
            return null;
        }
      });

      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (await rootDir.exists()) {
          await rootDir.delete(recursive: true);
        }
      });

      SharedPreferences.setMockInitialValues({});
      await BookStorageService.instance.initialize(booksDir.path);

      // 1. Create a Calibre book + calibre_metadata.json in the /Books folder
      const calibreFileName = 'Väinö Linna - Täällä Pohjantähden alla.epub';
      await File(p.join(booksDir.path, calibreFileName)).writeAsBytes(utf8.encode('dummy epub bytes'));

      final calibreJsonV1 = {
        'schemaVersion': 1,
        'generatedBy': 'ReceiveCalibreBooks',
        'updatedAt': '2026-12-10T06:00:00Z',
        'bookCount': 1,
        'booksByFileName': {
          calibreFileName: {
            'fileName': calibreFileName,
            'format': 'epub',
            'metadataSha256': 'hash-v1',
            'bookUid': 'uid-linna-1',
            'title': 'Täällä Pohjantähden alla',
            'authors': ['Väinö Linna'],
            'publisher': 'WSOY',
            'pubDate': '1959-01-01T00:00:00Z',
            'tags': ['Klassikot'],
            'languages': ['fin'],
          },
        },
      };
      final metaFile = File(p.join(booksDir.path, CalibreMetadataService.metadataFileName));
      await metaFile.writeAsString(jsonEncode(calibreJsonV1));

      // Initial scan: Calibre book gets metadata directly from JSON
      final initialBooks = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(initialBooks, hasLength(1));
      expect(initialBooks.first.title, equals('Täällä Pohjantähden alla'));
      expect(initialBooks.first.author, equals('Väinö Linna'));
      expect(initialBooks.first.metadataSource, equals('calibre'));

      // 2. User manually imports a new PDF book that is not in calibre_metadata.json
      final manualPdf = File(p.join(importSrcDir.path, 'Oma_Kasikirja.pdf'));
      await manualPdf.writeAsBytes(
        utf8.encode(
          '%PDF-1.4\n'
          '1 0 obj\n'
          '<< /Title (Oma Kasikirja) /Author (Matti Meikalainen) /Producer (Test) >>\n'
          'endobj\n'
          'trailer\n'
          '<< /Info 1 0 R >>\n'
          '%%EOF\n',
        ),
      );

      final importResult = await BookImportService.instance.importFiles(
        tiedostoPolut: [manualPdf.path],
        kohdeHakemisto: booksDir.path,
        nykyisetKirjat: initialBooks,
      );

      expect(importResult.importedCount, equals(1));
      expect(importResult.skipped, isEmpty);
      expect(importResult.updatedBooks, hasLength(2));

      final calibreBook = importResult.updatedBooks.firstWhere(
        (b) => p.basename(b.path) == calibreFileName,
      );
      final manualBook = importResult.updatedBooks.firstWhere(
        (b) => p.basename(b.path) == 'Oma_Kasikirja.pdf',
      );

      // Calibre book remained untouched and manually imported book read embedded PDF metadata
      expect(calibreBook.metadataSource, equals('calibre'));
      expect(calibreBook.title, equals('Täällä Pohjantähden alla'));
      expect(manualBook.metadataSource, equals('embedded'));
      expect(manualBook.title, equals('Oma Kasikirja'));
      expect(manualBook.author, equals('Matti Meikalainen'));

      // 3. Later ReceiveCalibreBooks sends an updated calibre_metadata.json
      await Future.delayed(const Duration(milliseconds: 1100));
      final calibreJsonV2 = {
        'schemaVersion': 1,
        'generatedBy': 'ReceiveCalibreBooks',
        'updatedAt': '2026-12-10T06:30:00Z',
        'bookCount': 1,
        'booksByFileName': {
          calibreFileName: {
            'fileName': calibreFileName,
            'format': 'epub',
            'metadataSha256': 'hash-v2',
            'bookUid': 'uid-linna-1',
            'title': 'Täällä Pohjantähden alla (Uudistettu)',
            'authors': ['Väinö Linna'],
            'publisher': 'WSOY',
            'pubDate': '1959-01-01T00:00:00Z',
            'tags': ['Klassikot', 'Historia'],
            'languages': ['fin'],
          },
        },
      };
      await metaFile.writeAsString(jsonEncode(calibreJsonV2));

      // synkronoiKirjahakemisto detects the updated JSON even though book files did not change
      final syncedBooks = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(syncedBooks, hasLength(2));

      final updatedCalibre = syncedBooks.firstWhere(
        (b) => p.basename(b.path) == calibreFileName,
      );
      final keptManual = syncedBooks.firstWhere(
        (b) => p.basename(b.path) == 'Oma_Kasikirja.pdf',
      );

      expect(updatedCalibre.title, equals('Täällä Pohjantähden alla (Uudistettu)'));
      expect(updatedCalibre.tags, contains('Historia'));
      expect(updatedCalibre.metadataSource, equals('calibre'));

      // Manually imported book preserved its own embedded metadata
      expect(keptManual.title, equals('Oma Kasikirja'));
      expect(keptManual.author, equals('Matti Meikalainen'));
      expect(keptManual.metadataSource, equals('embedded'));
    });

    test('tyhjennaKirjakansio poistaa sekä orvot metatiedot, orvot kirjatiedostot että calibre_metadata.json:n', () async {
      final rootDir = await Directory.systemTemp.createTemp('fepub_clear_books_');
      final booksDir = Directory(p.join(rootDir.path, 'Books'))..createSync(recursive: true);
      final appSupportDir = Directory(p.join(rootDir.path, 'AppSupport'))..createSync(recursive: true);

      const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
        switch (call.method) {
          case 'getApplicationSupportDirectory':
          case 'getApplicationDocumentsDirectory':
          case 'getTemporaryDirectory':
            return appSupportDir.path;
          default:
            return null;
        }
      });

      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (await rootDir.exists()) {
          await rootDir.delete(recursive: true);
        }
      });

      SharedPreferences.setMockInitialValues({});
      await BookStorageService.instance.initialize(booksDir.path);

      // 1. Orphan book file on disk with NO metadata in the index
      final orphanBookFile = File(p.join(booksDir.path, 'OrpoKirja.epub'));
      await orphanBookFile.writeAsBytes(utf8.encode('orphan epub'));

      // 2. calibre_metadata.json on disk
      final metaJsonFile = File(p.join(booksDir.path, CalibreMetadataService.metadataFileName));
      await metaJsonFile.writeAsString('{"schemaVersion":1,"booksByFileName":{}}');

      // 3. Orphan metadata record in the index whose book file is NOT on disk
      await IndexedBookScanner.saveIndex([
        IndexedBook(
          title: 'Kadonnut kirja',
          path: p.join(booksDir.path, 'EiOlemassa.pdf'),
          thumbnailPath: '',
          isPdf: true,
        ),
      ]);
      expect(await IndexedBookScanner.lueIndeksi(), hasLength(1));

      // Clear /Books and the index
      final deletedCount = await IndexedBookScanner.clearBookFolder(booksDir.path);

      expect(deletedCount, equals(2));
      expect(await orphanBookFile.exists(), isFalse);
      expect(await metaJsonFile.exists(), isFalse);
      expect(await IndexedBookScanner.lueIndeksi(), isEmpty);
    });

    test('tyhjennaKirjakansio poistaa myös vanhan documents-migraatioindeksin eikä lista palaa henkiin', () async {
      final rootDir = await Directory.systemTemp.createTemp('fepub_legacy_index_');
      final booksDir = Directory(p.join(rootDir.path, 'Books'))..createSync(recursive: true);
      final appSupportDir = Directory(p.join(rootDir.path, 'AppSupport'))..createSync(recursive: true);
      final appDocsDir = Directory(p.join(rootDir.path, 'AppDocs'))..createSync(recursive: true);

      const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
        switch (call.method) {
          case 'getApplicationSupportDirectory':
            return appSupportDir.path;
          case 'getApplicationDocumentsDirectory':
            return appDocsDir.path;
          case 'getTemporaryDirectory':
            return appSupportDir.path;
          default:
            return null;
        }
      });

      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (await rootDir.exists()) {
          await rootDir.delete(recursive: true);
        }
      });

      SharedPreferences.setMockInitialValues({});
      await BookStorageService.instance.initialize(booksDir.path);

      final bookFile = File(p.join(booksDir.path, 'TestiKirja.epub'));
      await bookFile.writeAsBytes(utf8.encode('epub'));

      // Write the index to both the new and legacy (documents) directory
      final staleJson = jsonEncode([
        IndexedBook(
          title: 'Vanha Kirja',
          path: bookFile.path,
          thumbnailPath: '',
          isPdf: false,
        ).toJson(),
      ]);
      await File(p.join(appSupportDir.path, 'kirja_indeksi.json')).writeAsString(staleJson);
      await File(p.join(appDocsDir.path, 'kirja_indeksi.json')).writeAsString(staleJson);

      final events = <BookScanEvent>[];
      final sub = IndexedBookScanner.scanEvents.listen(events.add);
      addTearDown(sub.cancel);

      await IndexedBookScanner.clearBookFolder(booksDir.path);

      // Neither index file remains and _lueIndeksi does not resurrect the old book list
      expect(await File(p.join(appSupportDir.path, 'kirja_indeksi.json')).exists(), isFalse);
      expect(await File(p.join(appDocsDir.path, 'kirja_indeksi.json')).exists(), isFalse);
      expect(await IndexedBookScanner.lueIndeksi(), isEmpty);
      expect(events, isNotEmpty);
      expect(events.last.books, isEmpty);
      expect(events.last.isScanning, isFalse);

      // Also when books are deleted externally from /Books, sync clears the shelf immediately
      await IndexedBookScanner.saveIndex([
        IndexedBook(
          title: 'Ulkoisesti Poistettu',
          path: p.join(booksDir.path, 'Poistettu.epub'),
          thumbnailPath: '',
          isPdf: false,
        ),
      ]);
      expect(await IndexedBookScanner.checkForChangesInBackground(booksDir.path, await IndexedBookScanner.lueIndeksi()), isTrue);
      final syncResult = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(syncResult, isEmpty);
      expect(await IndexedBookScanner.lueIndeksi(), isEmpty);
    });
  });
}
