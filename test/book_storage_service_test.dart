import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/util/book_storage_service.dart';
import 'package:fepubreader/util/reading_position_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BookStorageService URI- ja tunnistelogiikka', () {
    test('normalisoiTunniste yhdistää primary:Books SAF-URIn ja suoran polun samaksi', () {
      const directPath = '/storage/emulated/0/Books/Alikansio/Kirja äö.pdf';
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FAlikansio%2FKirja%20%C3%A4%C3%B6.pdf';

      expect(BookStorageService.normalizeIdentifier(directPath), directPath);
      expect(BookStorageService.normalizeIdentifier(safUri), directPath);
    });

    test('puraTiedostonimi toimii sekä suoralle polulle että SAF-URI:lle', () {
      expect(
        BookStorageService.extractFileName('/storage/emulated/0/Books/Testi.epub'),
        'Testi.epub',
      );
      expect(
        BookStorageService.extractFileName(
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FMets%C3%A4.pdf',
        ),
        'Metsä.pdf',
      );
    });

    test('ReadingPositionService löytää saman lukukohdan sekä suoraluvulla että SAF-URI:lla', () async {
      SharedPreferences.setMockInitialValues({});
      const directPath = '/storage/emulated/0/Books/Romaani.epub';
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FRomaani.epub';

      await ReadingPositionService.saveToDisk(
        bookPath: directPath,
        pageNumber: 17,
        scrollOffsetRatio: 0.42,
        isPdf: false,
      );

      final prefs = await SharedPreferences.getInstance();
      final safPos = ReadingPositionService.getSavedPositionSync(safUri, prefs);
      expect(safPos, isNotNull);
      expect(safPos!.pageNumber, 17);
      expect(safPos.scrollOffsetRatio, closeTo(0.42, 0.0001));
    });

    test('mimeTypeTiedostonimelle palauttaa oikeat MIME-tyypit', () {
      expect(BookStorageService.mimeTypeForFileName('a.pdf'), 'application/pdf');
      expect(BookStorageService.mimeTypeForFileName('a.epub'), 'application/epub+zip');
      expect(BookStorageService.mimeTypeForFileName('a.mobi'), 'application/x-mobipocket-ebook');
    });
  });

  group('BookStorageService suoraluku ja atomiset kirjoitukset', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('book_storage_test_');
      SharedPreferences.setMockInitialValues({});
      await BookStorageService.instance.initialize(tempDir.path);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('kirjoittaa tavut atomisesti, estää duplikaatit ja suodattaa .part/.tmp tiedostot', () async {
      final storage = BookStorageService.instance;
      final data1 = Uint8List.fromList([1, 2, 3, 4]);
      final data2 = Uint8List.fromList([9, 8, 7, 6, 5]);

      // Write a new file
      final filePath = await storage.writeBytes(data1, 'uusi.epub');
      expect(filePath, isNotNull);
      expect(await storage.findBookByName('uusi.epub'), filePath);

      // Duplicate without overwrite=true returns null and does not replace content
      final duplicate = await storage.writeBytes(data2, 'uusi.epub', ylikirjoita: false);
      expect(duplicate, isNull);
      expect(await storage.readBytes(filePath!), data1);

      // Overwrite with overwrite=true replaces content cleanly
      final overwritten = await storage.writeBytes(data2, 'uusi.epub', ylikirjoita: true);
      expect(overwritten, filePath);
      expect(await storage.readBytes(filePath), data2);

      // Add incomplete .part/.tmp files -> listaaKirjat must not return them
      await File(p.join(tempDir.path, 'kesken.epub.part')).writeAsBytes([0, 1]);
      await File(p.join(tempDir.path, 'kesken2.tmp')).writeAsBytes([0, 1]);

      final books = await storage.listaaKirjat();
      expect(books.length, 1);
      expect(books.first.name, 'uusi.epub');

      // Delete
      expect(await storage.deleteFile(filePath), isTrue);
      expect(await storage.fileExists(filePath), isFalse);
    });
  });
}
