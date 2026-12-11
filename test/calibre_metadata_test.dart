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
      final catalog = CalibreMetadataService.parsiJson(content, sourceModifiedTimestamp: 123456);

      expect(catalog, isNotNull);
      expect(catalog!.schemaVersion, equals(1));
      expect(catalog.generatedBy, equals('ReceiveCalibreBooks'));
      expect(catalog.bookCount, equals(3));

      // 1. PDF-kirja (HTML-kuvaus siivottu, pubDate -> vuosi 2011, ISBN, rating, kielet)
      final spring = catalog.etsiKirjalle('Craig Walls - Spring in Action, Third Edition.pdf');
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

      // 2. EPUB-kirja (sarja + sarjanumero 1.0 -> "1", suomen kieli)
      final linna = catalog.etsiKirjalle('/storage/emulated/0/Books/Väinö Linna - Täällä Pohjantähden alla.epub');
      expect(linna, isNotNull);
      expect(linna!.title, equals('Täällä Pohjantähden alla'));
      expect(linna.authorString, equals('Väinö Linna'));
      expect(linna.series, equals('Täällä Pohjantähden alla'));
      expect(linna.seriesNumber, equals('1'));
      expect(linna.publishYear, equals(1959));
      expect(linna.languages, equals(['fin']));
      expect(linna.rating, equals(5.0));

      // 3. MOBI -> EPUB -muunnoksen runko-osuma sekä kirjainkoosta riippumaton haku
      final convertedEpub = catalog.etsiKirjalle('Tuntematon - Vanha muistiinpano.epub');
      expect(convertedEpub, isNotNull);
      expect(convertedEpub!.title, equals('Vanha muistiinpano'));
      expect(convertedEpub.publisher, equals('Tuntematon'));
      expect(convertedEpub.publishYear, equals(0));
      expect(convertedEpub.rating, isNull);

      final caseInsensitive = catalog.etsiKirjalle('craig walls - spring in action, third edition.pdf');
      expect(caseInsensitive?.title, equals('Spring in Action, Third Edition'));
    });

    test('lataaKansiosta lukee tiedoston suoraan kansiosta ja palauttaa null kun tiedosto puuttuu', () async {
      final tempDir = await Directory.systemTemp.createTemp('fepub_calibre_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      // Puuttuva tiedosto -> palauttaa null (fallback kirjan sisäisiin metatietoihin)
      expect(await CalibreMetadataService.lataaKansiosta(tempDir.path), isNull);

      // Kopioidaan esimerkki /Books/calibre_metadata.json -nimellä
      final exampleContent = await File('calibre_metadata.example.json').readAsString();
      await File(p.join(tempDir.path, 'calibre_metadata.json')).writeAsString(exampleContent);

      final loaded = await CalibreMetadataService.lataaKansiosta(tempDir.path);
      expect(loaded, isNotNull);
      expect(loaded!.bookCount, equals(3));
      expect(loaded.sourceModifiedTimestamp, greaterThan(0));
    });

    test('sovellaCalibreMetatiedot säilyttää käyttäjän lukutiedot ja tukee hakua uusilla kentillä', () async {
      final exampleContent = await File('calibre_metadata.example.json').readAsString();
      final catalog = CalibreMetadataService.parsiJson(exampleContent)!;
      final meta = catalog.etsiKirjalle('Craig Walls - Spring in Action, Third Edition.pdf')!;

      final aiempi = IndexedBook(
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

      final paivitetty = IndexedBookScanner.sovellaCalibreMetatiedot(
        calibreMeta: meta,
        path: aiempi.path,
        isPdf: true,
        thumbnailPath: aiempi.thumbnailPath,
        fileModifiedTimestamp: 500000,
        lastReadPage: aiempi.lastReadPage,
        lastReadScrollRatio: aiempi.lastReadScrollRatio,
        lastReadTimestamp: aiempi.lastReadTimestamp,
        vanhaKirja: aiempi,
      );

      // Calibren metatiedot päivittyivät
      expect(paivitetty.title, equals('Spring in Action, Third Edition'));
      expect(paivitetty.metadataSource, equals('calibre'));
      expect(paivitetty.calibreMetadataSha256, equals(meta.metadataSha256));
      expect(paivitetty.isbn, equals('9781935182351'));
      expect(paivitetty.languages, equals(['eng']));
      expect(paivitetty.rating, equals(4.5));

      // Käyttäjän omat lukutiedot säilyivät koskemattomina
      expect(paivitetty.lastReadPage, equals(42));
      expect(paivitetty.readProgressRatio, equals(0.25));
      expect(paivitetty.totalPages, equals(400));
      expect(paivitetty.isFavorite, isTrue);
      expect(paivitetty.collections, equals(['Ohjelmointi']));

      // JSON-serialisointi säilyttää uudet kentät
      final roundTrip = IndexedBook.fromJson(paivitetty.toJson());
      expect(roundTrip.description, equals(paivitetty.description));
      expect(roundTrip.isbn, equals('9781935182351'));
      expect(roundTrip.languages, equals(['eng']));
      expect(roundTrip.rating, equals(4.5));
      expect(roundTrip.metadataSource, equals('calibre'));
      expect(roundTrip.calibreMetadataSha256, equals(meta.metadataSha256));

      // Hakusivun suodatus toimii myös kuvauksella, ISBN:llä ja kielellä
      expect(
        BookSearchService.suodataKirjat(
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
      final catalog = CalibreMetadataService.parsiJson(exampleContent)!;

      // .mobi -> .epub muunnos täsmää edelleen
      expect(catalog.etsiKirjalle('Tuntematon - Vanha muistiinpano.epub'), isNotNull);

      // Mutta käsin tuotu PDF samalla rungolla kuin Calibren EPUB EI saa periä EPUBin metatietoja
      expect(
        catalog.etsiKirjalle('Väinö Linna - Täällä Pohjantähden alla.pdf'),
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
      await BookStorageService.instance.alusta(booksDir.path);

      // 1. Luodaan /Books-kansioon Calibre-kirja + calibre_metadata.json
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

      // Alkuskannaus: Calibre-kirja saa metatiedot suoraan JSONista
      final alkuKirjat = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(alkuKirjat, hasLength(1));
      expect(alkuKirjat.first.title, equals('Täällä Pohjantähden alla'));
      expect(alkuKirjat.first.author, equals('Väinö Linna'));
      expect(alkuKirjat.first.metadataSource, equals('calibre'));

      // 2. Käyttäjä importtaa käsin uuden PDF-kirjan, jota ei ole calibre_metadata.json:ssa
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

      final importResult = await BookImportService.instance.tuoTiedostot(
        tiedostoPolut: [manualPdf.path],
        kohdeHakemisto: booksDir.path,
        nykyisetKirjat: alkuKirjat,
      );

      expect(importResult.importedCount, equals(1));
      expect(importResult.skipped, isEmpty);
      expect(importResult.updatedBooks, hasLength(2));

      final calibreKirja = importResult.updatedBooks.firstWhere(
        (b) => p.basename(b.path) == calibreFileName,
      );
      final kasinKirja = importResult.updatedBooks.firstWhere(
        (b) => p.basename(b.path) == 'Oma_Kasikirja.pdf',
      );

      // Calibre-kirja säilyi koskemattomana ja käsin tuotu luki sisäiset PDF-metatiedot
      expect(calibreKirja.metadataSource, equals('calibre'));
      expect(calibreKirja.title, equals('Täällä Pohjantähden alla'));
      expect(kasinKirja.metadataSource, equals('embedded'));
      expect(kasinKirja.title, equals('Oma Kasikirja'));
      expect(kasinKirja.author, equals('Matti Meikalainen'));

      // 3. Myöhemmin ReceiveCalibreBooks lähettää päivittyneen calibre_metadata.json:n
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

      // synkronoiKirjahakemisto havaitsee päivittyneen JSONin vaikka kirjatiedostot eivät muuttuneet
      final synkKirjat = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(synkKirjat, hasLength(2));

      final paivitettyCalibre = synkKirjat.firstWhere(
        (b) => p.basename(b.path) == calibreFileName,
      );
      final sailytettyKasin = synkKirjat.firstWhere(
        (b) => p.basename(b.path) == 'Oma_Kasikirja.pdf',
      );

      expect(paivitettyCalibre.title, equals('Täällä Pohjantähden alla (Uudistettu)'));
      expect(paivitettyCalibre.tags, contains('Historia'));
      expect(paivitettyCalibre.metadataSource, equals('calibre'));

      // Käsin tuotu kirja säilytti omat sisäiset metatietonsa
      expect(sailytettyKasin.title, equals('Oma Kasikirja'));
      expect(sailytettyKasin.author, equals('Matti Meikalainen'));
      expect(sailytettyKasin.metadataSource, equals('embedded'));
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
      await BookStorageService.instance.alusta(booksDir.path);

      // 1. Orpo kirjatiedosto levyllä, jolla EI ole metatietoa indeksissä
      final orphanBookFile = File(p.join(booksDir.path, 'OrpoKirja.epub'));
      await orphanBookFile.writeAsBytes(utf8.encode('orphan epub'));

      // 2. calibre_metadata.json levyllä
      final metaJsonFile = File(p.join(booksDir.path, CalibreMetadataService.metadataFileName));
      await metaJsonFile.writeAsString('{"schemaVersion":1,"booksByFileName":{}}');

      // 3. Orpo metatietue indeksissä, jonka kirjatiedostoa EI ole levyllä
      await IndexedBookScanner.tallennaIndeksi([
        IndexedBook(
          title: 'Kadonnut kirja',
          path: p.join(booksDir.path, 'EiOlemassa.pdf'),
          thumbnailPath: '',
          isPdf: true,
        ),
      ]);
      expect(await IndexedBookScanner.lueIndeksi(), hasLength(1));

      // Tyhjennetään /Books ja indeksi
      final poistettu = await IndexedBookScanner.tyhjennaKirjakansio(booksDir.path);

      expect(poistettu, equals(2));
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
      await BookStorageService.instance.alusta(booksDir.path);

      final bookFile = File(p.join(booksDir.path, 'TestiKirja.epub'));
      await bookFile.writeAsBytes(utf8.encode('epub'));

      // Kirjoitetaan indeksi sekä uuteen että vanhaan (documents) hakemistoon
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

      await IndexedBookScanner.tyhjennaKirjakansio(booksDir.path);

      // Kumpikaan indeksitiedosto ei jää jäljelle eikä _lueIndeksi palauta vanhaa kirjalistaa
      expect(await File(p.join(appSupportDir.path, 'kirja_indeksi.json')).exists(), isFalse);
      expect(await File(p.join(appDocsDir.path, 'kirja_indeksi.json')).exists(), isFalse);
      expect(await IndexedBookScanner.lueIndeksi(), isEmpty);
      expect(events, isNotEmpty);
      expect(events.last.books, isEmpty);
      expect(events.last.isScanning, isFalse);

      // Myös kun kirjat poistetaan ulkoisesti /Books-kansiosta, synkronointi tyhjentää hyllyn heti
      await IndexedBookScanner.tallennaIndeksi([
        IndexedBook(
          title: 'Ulkoisesti Poistettu',
          path: p.join(booksDir.path, 'Poistettu.epub'),
          thumbnailPath: '',
          isPdf: false,
        ),
      ]);
      expect(await IndexedBookScanner.tarkistaMuutoksetTaustalla(booksDir.path, await IndexedBookScanner.lueIndeksi()), isTrue);
      final synkTulos = await IndexedBookScanner.synkronoiKirjahakemisto(booksDir.path);
      expect(synkTulos, isEmpty);
      expect(await IndexedBookScanner.lueIndeksi(), isEmpty);
    });
  });
}
