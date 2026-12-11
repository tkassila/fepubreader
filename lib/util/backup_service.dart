import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/indexed_book_scanner.dart';
import 'book_storage_service.dart';
import 'reader_settings_service.dart';

/// Varmuuskopiointipalvelu lukukohtien, TTS-kohtien, kirjanmerkkien/yliviivausten/
/// muistiinpanojen, kokoelmien, suosikkien, lukuasetusten ja mukautettujen
/// metatietojen vientiin ja palautukseen yhtenä JSON-tiedostona.
class BookBackupService {
  static const int backupFormatVersion = 1;

  static bool _onVarmuuskopioitavaAvain(String key) {
    return key.startsWith('read_pos_') ||
        key.startsWith('read_ratio_') ||
        key.startsWith('read_time_') ||
        key.startsWith('tts_') ||
        key.startsWith('bookmarks_') ||
        key.startsWith('reader_') ||
        key == 'book_search_criteria_v1' ||
        key == 'user_book_collections_v1';
  }

  /// Muodostaa koko sovelluksen käyttäjätiedoista JSON-varmuuskopion.
  static Future<String> luoVarmuuskopioJson({
    List<IndexedBook>? kirjat,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final Map<String, dynamic> prefsData = {};

    for (final key in prefs.getKeys()) {
      if (!_onVarmuuskopioitavaAvain(key)) continue;
      final val = prefs.get(key);
      if (val is String || val is int || val is double || val is bool) {
        prefsData[key] = val;
      } else if (val is List<String>) {
        prefsData[key] = val;
      }
    }

    final bookList = kirjat ?? await IndexedBookScanner.lueIndeksi();
    final List<Map<String, dynamic>> bookMetaList = bookList
        .map((k) => {
              'canonicalId': BookStorageService.normalisoiTunniste(k.path),
              'path': k.path,
              'title': k.title,
              'author': k.author,
              'publisher': k.publisher,
              'publishDateText': k.publishDateText,
              'publishYear': k.publishYear,
              'tags': k.tags,
              'series': k.series,
              'seriesNumber': k.seriesNumber,
              'hasCustomMetadata': k.hasCustomMetadata,
              'totalPages': k.totalPages,
              'readProgressRatio': k.readProgressRatio,
              'lastReadPage': k.lastReadPage,
              'lastReadScrollRatio': k.lastReadScrollRatio,
              'lastReadTimestamp': k.lastReadTimestamp,
              'isFavorite': k.isFavorite,
              'isFinished': k.isFinished,
              'collections': k.collections,
            })
        .toList();

    final payload = {
      'app': 'fepubreader',
      'version': backupFormatVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'preferences': prefsData,
      'books': bookMetaList,
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Palauttaa JSON-varmuuskopion SharedPreferencesiin ja yhdistää mukautetut
  /// metatiedot, suosikit, kokoelmat ja lukukohdat olemassa olevaan kirjaindeksiin.
  static Future<({int prefsCount, int booksUpdated})> palautaVarmuuskopioJson(
    String jsonStr, {
    bool paivitaIndeksi = true,
  }) async {
    final decoded = jsonDecode(jsonStr);
    if (decoded is! Map<String, dynamic> || decoded['app'] != 'fepubreader') {
      throw const FormatException('Tiedosto ei ole kelvollinen fepubreader-varmuuskopio.');
    }

    final prefs = await SharedPreferences.getInstance();
    int prefsCount = 0;

    final rawPrefs = decoded['preferences'];
    if (rawPrefs is Map) {
      for (final entry in rawPrefs.entries) {
        final key = entry.key.toString();
        if (!_onVarmuuskopioitavaAvain(key)) continue;
        final val = entry.value;
        if (val is bool) {
          await prefs.setBool(key, val);
          prefsCount++;
        } else if (val is int) {
          await prefs.setInt(key, val);
          prefsCount++;
        } else if (val is double) {
          await prefs.setDouble(key, val);
          prefsCount++;
        } else if (val is String) {
          await prefs.setString(key, val);
          prefsCount++;
        } else if (val is List) {
          await prefs.setStringList(key, val.map((e) => e.toString()).toList());
          prefsCount++;
        }
      }
    }

    // Päivitetään lukuasetukset heti muistiin
    await ReaderSettingsService.lataaAsetukset();

    int booksUpdated = 0;
    final rawBooks = decoded['books'];
    if (paivitaIndeksi && rawBooks is List && rawBooks.isNotEmpty) {
      final currentBooks = await IndexedBookScanner.lueIndeksi();
      final Map<String, Map<String, dynamic>> backupByCanonical = {};
      for (final item in rawBooks.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final cid = (map['canonicalId']?.toString().isNotEmpty == true)
            ? map['canonicalId'].toString()
            : BookStorageService.normalisoiTunniste(map['path']?.toString() ?? '');
        if (cid.isNotEmpty) {
          backupByCanonical[cid] = map;
        }
      }

      for (final book in currentBooks) {
        final cid = BookStorageService.normalisoiTunniste(book.path);
        final b = backupByCanonical[cid];
        if (b == null) continue;

        if (b['hasCustomMetadata'] == true) {
          book.title = b['title']?.toString() ?? book.title;
          book.author = b['author']?.toString() ?? book.author;
          book.publisher = b['publisher']?.toString() ?? book.publisher;
          book.publishDateText = b['publishDateText']?.toString() ?? book.publishDateText;
          book.publishYear = (b['publishYear'] as num?)?.toInt() ?? book.publishYear;
          book.series = b['series']?.toString() ?? book.series;
          book.seriesNumber = b['seriesNumber']?.toString() ?? book.seriesNumber;
          if (b['tags'] is List) {
            book.tags = (b['tags'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
          }
          book.hasCustomMetadata = true;
          book.metadataSource = 'custom';
        }
        book.isFavorite = b['isFavorite'] == true;
        book.isFinished = b['isFinished'] == true;
        if (b['collections'] is List) {
          book.collections = (b['collections'] as List)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList();
        }
        final int bTotal = (b['totalPages'] as num?)?.toInt() ?? 0;
        if (bTotal > 0 && book.totalPages <= 0) {
          book.totalPages = bTotal;
        }
        final double bProgress = (b['readProgressRatio'] as num?)?.toDouble() ?? -1.0;
        if (bProgress >= 0.0 && bProgress > book.readProgressRatio) {
          book.readProgressRatio = bProgress;
        }
        final int bTime = (b['lastReadTimestamp'] as num?)?.toInt() ?? 0;
        if (bTime > book.lastReadTimestamp) {
          book.lastReadPage = (b['lastReadPage'] as num?)?.toInt() ?? book.lastReadPage;
          book.lastReadScrollRatio =
              (b['lastReadScrollRatio'] as num?)?.toDouble() ?? book.lastReadScrollRatio;
          book.lastReadTimestamp = bTime;
        }
        booksUpdated++;
      }

      if (booksUpdated > 0) {
        await IndexedBookScanner.tallennaIndeksi(currentBooks);
      }
    }

    return (prefsCount: prefsCount, booksUpdated: booksUpdated);
  }
}
