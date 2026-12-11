import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'book_storage_service.dart';
import 'text_encoding_helper.dart';

/// Yhden kirjan metatiedot `/Books/calibre_metadata.json`-tiedostosta
/// (esim. ReceiveCalibreBooks schemaVersion 1).
class CalibreBookMetadata {
  final String fileName;
  final String format;
  final int fileSize;
  final String fileSha256;
  final String metadataSha256;
  final String bookUid;
  final int? calibreId;
  final String calibreUuid;
  final String libraryName;
  final String title;
  final List<String> authors;
  final String series;
  final String seriesNumber;
  final List<String> tags;
  final String description;
  final String publisher;
  final List<String> languages;
  final String publishDateText;
  final int publishYear;
  final Map<String, String> identifiers;
  final double? rating;
  final bool hasCover;
  final String modifiedAt;
  final String syncedAt;

  const CalibreBookMetadata({
    required this.fileName,
    this.format = '',
    this.fileSize = 0,
    this.fileSha256 = '',
    this.metadataSha256 = '',
    this.bookUid = '',
    this.calibreId,
    this.calibreUuid = '',
    this.libraryName = '',
    required this.title,
    this.authors = const [],
    this.series = '',
    this.seriesNumber = '',
    this.tags = const [],
    this.description = '',
    this.publisher = 'Tuntematon',
    this.languages = const [],
    this.publishDateText = 'Tuntematon',
    this.publishYear = 0,
    this.identifiers = const {},
    this.rating,
    this.hasCover = false,
    this.modifiedAt = '',
    this.syncedAt = '',
  });

  String get authorString =>
      authors.isNotEmpty ? authors.join(', ') : 'Tuntematon';

  String get isbn => identifiers['isbn'] ?? identifiers['ISBN'] ?? '';

  /// Muotoilee sarjanumeron siististi (esim. 1.0 -> "1", 2.5 -> "2.5").
  static String muotoileSarjanumero(dynamic raw) {
    if (raw == null) return '';
    if (raw is num) {
      if (raw == raw.roundToDouble()) {
        return raw.toInt().toString();
      }
      return raw.toString();
    }
    final str = raw.toString().trim();
    if (str.isEmpty) return '';
    final parsed = double.tryParse(str);
    if (parsed != null && parsed == parsed.roundToDouble()) {
      return parsed.toInt().toString();
    }
    return str;
  }

  /// Siivoaa HTML-tagit ja entiteetit Calibren `description`-kentästä.
  static String siivoaKuvaus(dynamic raw) {
    if (raw == null) return '';
    final str = raw.toString().trim();
    if (str.isEmpty) return '';
    final cleaned = str
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r' *\n *'), '\n')
        .replaceAll(RegExp(r'\n{2,}'), '\n')
        .trim();
    return TextEncodingHelper.korjaaMerkistovirheet(cleaned);
  }

  /// Parsii ISO-8601-päivämäärän (esim. "2011-06-15T00:00:00Z") siistiksi tekstiksi ja vuodeksi.
  static ({String dateText, int year}) parsiJulkaisuaika(dynamic raw) {
    if (raw == null) return (dateText: 'Tuntematon', year: 0);
    final str = raw.toString().trim();
    if (str.isEmpty) return (dateText: 'Tuntematon', year: 0);

    final isoPrefix = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(str);
    final String dateText = isoPrefix != null ? isoPrefix.group(1)! : str;

    final yearMatch = RegExp(r'\b(18|19|20)\d{2}\b').firstMatch(dateText);
    final int year = yearMatch != null ? (int.tryParse(yearMatch.group(0)!) ?? 0) : 0;
    return (dateText: dateText, year: year);
  }

  factory CalibreBookMetadata.fromJson(
    Map<String, dynamic> json, {
    String? fallbackFileName,
  }) {
    final String fileName =
        (json['fileName'] ?? json['filename'] ?? fallbackFileName ?? '').toString().trim();
    final String rawTitle = (json['title'] ?? '').toString().trim();
    final String title = TextEncodingHelper.korjaaMerkistovirheet(rawTitle);

    final List<String> authors = [];
    final rawAuthors = json['authors'];
    if (rawAuthors is List) {
      for (final a in rawAuthors) {
        final cleaned = TextEncodingHelper.korjaaMerkistovirheet(a?.toString().trim() ?? '');
        if (cleaned.isNotEmpty) authors.add(cleaned);
      }
    } else if (json['author'] != null && json['author'].toString().trim().isNotEmpty) {
      authors.add(TextEncodingHelper.korjaaMerkistovirheet(json['author'].toString().trim()));
    }

    final List<String> tags = [];
    final rawTags = json['tags'];
    if (rawTags is List) {
      for (final t in rawTags) {
        final cleaned = TextEncodingHelper.korjaaMerkistovirheet(t?.toString().trim() ?? '');
        if (cleaned.isNotEmpty) tags.add(cleaned);
      }
    }

    final List<String> languages = [];
    final rawLangs = json['languages'];
    if (rawLangs is List) {
      for (final l in rawLangs) {
        final cleaned = l?.toString().trim() ?? '';
        if (cleaned.isNotEmpty) languages.add(cleaned);
      }
    }

    final Map<String, String> identifiers = {};
    final rawIds = json['identifiers'];
    if (rawIds is Map) {
      rawIds.forEach((k, v) {
        final key = k.toString().trim();
        final val = v?.toString().trim() ?? '';
        if (key.isNotEmpty && val.isNotEmpty) {
          identifiers[key] = val;
        }
      });
    }

    final rawPub = (json['publisher'] ?? '').toString().trim();
    final String publisher = rawPub.isNotEmpty
        ? TextEncodingHelper.korjaaMerkistovirheet(rawPub)
        : 'Tuntematon';

    final rawSeries = (json['series'] ?? '').toString().trim();
    final String series = rawSeries.isNotEmpty
        ? TextEncodingHelper.korjaaMerkistovirheet(rawSeries)
        : '';

    final String seriesNumber =
        muotoileSarjanumero(json['seriesIndex'] ?? json['series_index']);

    final pubInfo = parsiJulkaisuaika(json['pubDate'] ?? json['pubdate']);

    final num? rawRating = json['rating'] is num
        ? json['rating'] as num
        : double.tryParse(json['rating']?.toString() ?? '');

    return CalibreBookMetadata(
      fileName: fileName,
      format: (json['format'] ?? '').toString().trim().toLowerCase(),
      fileSize: (json['fileSize'] as num?)?.toInt() ?? 0,
      fileSha256: (json['fileSha256'] ?? '').toString().trim(),
      metadataSha256: (json['metadataSha256'] ?? '').toString().trim(),
      bookUid: (json['bookUid'] ?? '').toString().trim(),
      calibreId: (json['calibreId'] as num?)?.toInt(),
      calibreUuid: (json['calibreUuid'] ?? '').toString().trim(),
      libraryName: (json['libraryName'] ?? '').toString().trim(),
      title: title,
      authors: authors,
      series: series,
      seriesNumber: seriesNumber,
      tags: tags,
      description: siivoaKuvaus(json['description'] ?? json['comments']),
      publisher: publisher,
      languages: languages,
      publishDateText: pubInfo.dateText,
      publishYear: pubInfo.year,
      identifiers: identifiers,
      rating: rawRating?.toDouble(),
      hasCover: json['hasCover'] == true,
      modifiedAt: (json['modifiedAt'] ?? '').toString().trim(),
      syncedAt: (json['syncedAt'] ?? '').toString().trim(),
    );
  }
}

/// Ladattu `/Books/calibre_metadata.json`-luettelo indeksoituna nopeaa hakua varten.
class CalibreMetadataCatalog {
  final int schemaVersion;
  final String generatedBy;
  final String updatedAt;
  final int bookCount;
  final int sourceModifiedTimestamp;
  final Map<String, CalibreBookMetadata> byExactFileName;
  final Map<String, CalibreBookMetadata> byLowerFileName;
  final Map<String, CalibreBookMetadata> byMobiStem;

  const CalibreMetadataCatalog({
    required this.schemaVersion,
    required this.generatedBy,
    required this.updatedAt,
    required this.bookCount,
    required this.sourceModifiedTimestamp,
    required this.byExactFileName,
    required this.byLowerFileName,
    required this.byMobiStem,
  });

  bool get isEmpty => byExactFileName.isEmpty;

  /// Etsii kirjatiedostolle vastaavan Calibre-metatietueen 3-portaisella haulla:
  /// 1) Täsmällinen tiedostonimi (`booksByFileName[fileName]`)
  /// 2) Kirjainkoosta riippumaton tiedostonimi
  /// 3) MOBI/PRC -> EPUB -muunnoksen runko-osuma (vain kun kohde on `.epub` ja
  ///    luettelossa oleva tietue on `.mobi`/`.prc`, jotta eriformaattinen käsin
  ///    tuotu tiedosto esim. `Kirja.pdf` ei peri `Kirja.epub`-tietueen metatietoja)
  CalibreBookMetadata? etsiKirjalle(String fileNameOrPath) {
    if (fileNameOrPath.trim().isEmpty || byExactFileName.isEmpty) return null;
    final String baseName = fileNameOrPath.contains('/') || fileNameOrPath.contains('\\')
        ? p.basename(fileNameOrPath)
        : fileNameOrPath.trim();

    final exact = byExactFileName[baseName];
    if (exact != null) return exact;

    final lower = baseName.toLowerCase();
    final lowerMatch = byLowerFileName[lower];
    if (lowerMatch != null) return lowerMatch;

    if (p.extension(lower) == '.epub') {
      final stem = p.basenameWithoutExtension(baseName).toLowerCase().trim();
      if (stem.isNotEmpty) {
        return byMobiStem[stem];
      }
    }
    return null;
  }
}

/// Palvelu `/Books/calibre_metadata.json`-metatietotiedoston lataamiseen ja parsimiseen
/// sekä suoraluvussa että Android SAF -tilassa.
class CalibreMetadataService {
  static const String metadataFileName = 'calibre_metadata.json';

  /// Parsii JSON-merkkijonosta [CalibreMetadataCatalog]-luettelon.
  /// Tukee ensisijaisesti `booksByFileName`-rakennetta (`schemaVersion: 1`)
  /// sekä varalta taulukkomuotoista `books`-listaa.
  static CalibreMetadataCatalog? parsiJson(
    String jsonContent, {
    int sourceModifiedTimestamp = 0,
  }) {
    if (jsonContent.trim().isEmpty) return null;
    try {
      final dynamic decoded = jsonDecode(jsonContent);
      if (decoded is! Map<String, dynamic>) return null;

      final Map<String, CalibreBookMetadata> byExact = {};
      final Map<String, CalibreBookMetadata> byLower = {};
      final Map<String, CalibreBookMetadata> byMobiStem = {};

      void lisaaKirja(CalibreBookMetadata meta, {String? mapKey}) {
        final String keyName = meta.fileName.isNotEmpty ? meta.fileName : (mapKey ?? '');
        if (keyName.isEmpty) return;
        final String baseName = p.basename(keyName);
        final String lowerBase = baseName.toLowerCase();
        byExact[baseName] = meta;
        byLower[lowerBase] = meta;
        final String ext = p.extension(lowerBase);
        final bool onMobi =
            ext == '.mobi' || ext == '.prc' || meta.format == 'mobi' || meta.format == 'prc';
        if (onMobi) {
          final String stem = p.basenameWithoutExtension(baseName).toLowerCase().trim();
          if (stem.isNotEmpty) {
            byMobiStem[stem] = meta;
          }
        }
      }

      final rawByFileName = decoded['booksByFileName'];
      if (rawByFileName is Map) {
        rawByFileName.forEach((key, value) {
          if (value is Map) {
            final mapVal = value.map((k, v) => MapEntry(k.toString(), v));
            final meta = CalibreBookMetadata.fromJson(
              mapVal,
              fallbackFileName: key.toString(),
            );
            lisaaKirja(meta, mapKey: key.toString());
          }
        });
      } else if (decoded['books'] is List) {
        for (final item in decoded['books'] as List) {
          if (item is Map) {
            final mapVal = item.map((k, v) => MapEntry(k.toString(), v));
            final meta = CalibreBookMetadata.fromJson(mapVal);
            lisaaKirja(meta);
          }
        }
      }

      return CalibreMetadataCatalog(
        schemaVersion: (decoded['schemaVersion'] as num?)?.toInt() ?? 1,
        generatedBy: (decoded['generatedBy'] ?? '').toString(),
        updatedAt: (decoded['updatedAt'] ?? '').toString(),
        bookCount: (decoded['bookCount'] as num?)?.toInt() ?? byExact.length,
        sourceModifiedTimestamp: sourceModifiedTimestamp,
        byExactFileName: byExact,
        byLowerFileName: byLower,
        byMobiStem: byMobiStem,
      );
    } catch (e) {
      debugPrint('Virhe calibre_metadata.json -tiedoston parsimisessa: $e');
      return null;
    }
  }

  /// Lataa `/Books/calibre_metadata.json`-tiedoston hybriditallennuspalvelun kautta
  /// (toimii sekä suoralle `/Books`-hakemistolle että Android SAF -kansiossa).
  /// Palauttaa `null`, jos tiedostoa ei ole tai sitä ei voida lukea.
  static Future<CalibreMetadataCatalog?> lataaKansiosta(String kirjakansioPolku) async {
    try {
      final storage = BookStorageService.instance;
      final String? location = await storage.etsiKirjaNimella(
        metadataFileName,
        suoraPolkuOverride: kirjakansioPolku,
      );
      if (location == null || location.isEmpty) return null;

      final int mtime = await storage.haeMuokkausaika(location);
      final bytes = await storage.lueTavut(location);
      if (bytes.isEmpty) return null;

      final String content = utf8.decode(bytes, allowMalformed: true);
      return parsiJson(content, sourceModifiedTimestamp: mtime);
    } catch (e) {
      debugPrint('calibre_metadata.json ei luettavissa: $e');
      return null;
    }
  }
}
