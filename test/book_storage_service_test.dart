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
      const suoraPolku = '/storage/emulated/0/Books/Alikansio/Kirja äö.pdf';
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FAlikansio%2FKirja%20%C3%A4%C3%B6.pdf';

      expect(BookStorageService.normalisoiTunniste(suoraPolku), suoraPolku);
      expect(BookStorageService.normalisoiTunniste(safUri), suoraPolku);
    });

    test('puraTiedostonimi toimii sekä suoralle polulle että SAF-URI:lle', () {
      expect(
        BookStorageService.puraTiedostonimi('/storage/emulated/0/Books/Testi.epub'),
        'Testi.epub',
      );
      expect(
        BookStorageService.puraTiedostonimi(
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FMets%C3%A4.pdf',
        ),
        'Metsä.pdf',
      );
    });

    test('ReadingPositionService löytää saman lukukohdan sekä suoraluvulla että SAF-URI:lla', () async {
      SharedPreferences.setMockInitialValues({});
      const suoraPolku = '/storage/emulated/0/Books/Romaani.epub';
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ABooks/document/primary%3ABooks%2FRomaani.epub';

      await ReadingPositionService.tallennaLevylle(
        bookPath: suoraPolku,
        pageNumber: 17,
        scrollOffsetRatio: 0.42,
        isPdf: false,
      );

      final prefs = await SharedPreferences.getInstance();
      final safPos = ReadingPositionService.haeTallennettuLukukohtaSynkronisesti(safUri, prefs);
      expect(safPos, isNotNull);
      expect(safPos!.pageNumber, 17);
      expect(safPos.scrollOffsetRatio, closeTo(0.42, 0.0001));
    });

    test('mimeTypeTiedostonimelle palauttaa oikeat MIME-tyypit', () {
      expect(BookStorageService.mimeTypeTiedostonimelle('a.pdf'), 'application/pdf');
      expect(BookStorageService.mimeTypeTiedostonimelle('a.epub'), 'application/epub+zip');
      expect(BookStorageService.mimeTypeTiedostonimelle('a.mobi'), 'application/x-mobipocket-ebook');
    });
  });

  group('BookStorageService suoraluku ja atomiset kirjoitukset', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('book_storage_test_');
      SharedPreferences.setMockInitialValues({});
      await BookStorageService.instance.alusta(tempDir.path);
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

      // Kirjoitetaan uusi tiedosto
      final polku = await storage.kirjoitaTavut(data1, 'uusi.epub');
      expect(polku, isNotNull);
      expect(await storage.etsiKirjaNimella('uusi.epub'), polku);

      // Duplikaatti ilman overwrite=true palauttaa null eikä korvaa sisältöä
      final duplikaatti = await storage.kirjoitaTavut(data2, 'uusi.epub', ylikirjoita: false);
      expect(duplikaatti, isNull);
      expect(await storage.lueTavut(polku!), data1);

      // Ylikirjoitus overwrite=true korvaa sisällön puhtaasti
      final ylikirjoitettu = await storage.kirjoitaTavut(data2, 'uusi.epub', ylikirjoita: true);
      expect(ylikirjoitettu, polku);
      expect(await storage.lueTavut(polku), data2);

      // Lisätään keskeneräinen .part-tiedosto -> listaaKirjat ei saa palauttaa sitä
      await File(p.join(tempDir.path, 'kesken.epub.part')).writeAsBytes([0, 1]);
      await File(p.join(tempDir.path, 'kesken2.tmp')).writeAsBytes([0, 1]);

      final kirjat = await storage.listaaKirjat();
      expect(kirjat.length, 1);
      expect(kirjat.first.name, 'uusi.epub');

      // Poisto
      expect(await storage.poistaTiedosto(polku), isTrue);
      expect(await storage.tiedostoOlemassa(polku), isFalse);
    });
  });
}
