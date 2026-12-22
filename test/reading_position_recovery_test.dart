import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/data/indexed_book_scanner.dart';
import 'package:fepubreader/util/reading_position_service.dart';

String _hashPath(String path) {
  return sha256.convert(utf8.encode(path)).toString().substring(0, 32);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Lukutietojen palautus SharedPreferencesistä skannauksen aikana', () {
    const bookPath = '/storage/emulated/0/Books/testikirja.pdf';

    test('palauttaa lukukohdan ja aikaleiman, kun indeksi on tyhjennetty (vanhaKirja == null)', () async {
      final key = _hashPath(bookPath);
      SharedPreferences.setMockInitialValues({
        'readpos_page_$key': 42,
        'readpos_scroll_$key': 0.65,
        'readpos_time_$key': 1700000000000,
      });

      final prefs = await SharedPreferences.getInstance();
      final result = IndexedBookScanner.restoreReadingData(bookPath, null, prefs);

      expect(result.page, 42);
      expect(result.scrollRatio, closeTo(0.65, 0.0001));
      expect(result.timestamp, 1700000000000);
    });

    test('käyttää SharedPreferences-tietoja, jos ne ovat uudempia kuin indeksissä', () async {
      final key = _hashPath(bookPath);
      SharedPreferences.setMockInitialValues({
        'readpos_page_$key': 88,
        'readpos_scroll_$key': 0.3,
        'readpos_time_$key': 1700000500000,
      });

      final previous = IndexedBook(
        title: 'Testi',
        path: bookPath,
        isPdf: true,
        thumbnailPath: '',
        lastReadPage: 10,
        lastReadScrollRatio: 0.1,
        lastReadTimestamp: 1700000100000,
      );

      final prefs = await SharedPreferences.getInstance();
      final result = IndexedBookScanner.restoreReadingData(bookPath, previous, prefs);

      expect(result.page, 88);
      expect(result.scrollRatio, closeTo(0.3, 0.0001));
      expect(result.timestamp, 1700000500000);
    });

    test('säilyttää indeksin tiedot, jos indeksi on uudempi kuin SharedPreferences', () async {
      final key = _hashPath(bookPath);
      SharedPreferences.setMockInitialValues({
        'readpos_page_$key': 12,
        'readpos_scroll_$key': 0.2,
        'readpos_time_$key': 1700000100000,
      });

      final previous = IndexedBook(
        title: 'Testi',
        path: bookPath,
        isPdf: true,
        thumbnailPath: '',
        lastReadPage: 55,
        lastReadScrollRatio: 0.8,
        lastReadTimestamp: 1700000900000,
      );

      final prefs = await SharedPreferences.getInstance();
      final result = IndexedBookScanner.restoreReadingData(bookPath, previous, prefs);

      expect(result.page, 55);
      expect(result.scrollRatio, closeTo(0.8, 0.0001));
      expect(result.timestamp, 1700000900000);
    });

    test('palauttaa oletusarvot, jos tallennettua lukukohtaa ei ole', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(
        ReadingPositionService.getSavedPositionSync(bookPath, prefs),
        isNull,
      );

      final result = IndexedBookScanner.restoreReadingData(bookPath, null, prefs);
      expect(result.page, 1);
      expect(result.scrollRatio, 0.0);
      expect(result.timestamp, 0);
    });
  });
}
