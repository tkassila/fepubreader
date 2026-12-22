import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'book_storage_service.dart';
import 'text_encoding_helper.dart';

/// Metadata for a single book from `/Books/calibre_metadata.json`
/// (e.g., ReceiveCalibreBooks schemaVersion 1).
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

  /// Formats the series index cleanly (e.g., 1.0 -> "1", 2.5 -> "2.5").
  static String formatSeriesIndex(dynamic raw) {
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

  /// Strips HTML tags and entities from Calibre's `description` field.
  static String cleanDescription(dynamic raw) {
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
    return TextEncodingHelper.fixEncodingErrors(cleaned);
  }

  /// Parses an ISO-8601 date (e.g., "2011-06-15T00:00:00Z") into clean text and year.
  static ({String dateText, int year}) parsePublishDate(dynamic raw) {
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
    final String title = TextEncodingHelper.fixEncodingErrors(rawTitle);

    final List<String> authors = [];
    final rawAuthors = json['authors'];
    if (rawAuthors is List) {
      for (final a in rawAuthors) {
        final cleaned = TextEncodingHelper.fixEncodingErrors(a?.toString().trim() ?? '');
        if (cleaned.isNotEmpty) authors.add(cleaned);
      }
    } else if (json['author'] != null && json['author'].toString().trim().isNotEmpty) {
      authors.add(TextEncodingHelper.fixEncodingErrors(json['author'].toString().trim()));
    }

    final List<String> tags = [];
    final rawTags = json['tags'];
    if (rawTags is List) {
      for (final t in rawTags) {
        final cleaned = TextEncodingHelper.fixEncodingErrors(t?.toString().trim() ?? '');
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
        ? TextEncodingHelper.fixEncodingErrors(rawPub)
        : 'Tuntematon';

    final rawSeries = (json['series'] ?? '').toString().trim();
    final String series = rawSeries.isNotEmpty
        ? TextEncodingHelper.fixEncodingErrors(rawSeries)
        : '';

    final String seriesNumber =
        formatSeriesIndex(json['seriesIndex'] ?? json['series_index']);

    final pubInfo = parsePublishDate(json['pubDate'] ?? json['pubdate']);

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
      description: cleanDescription(json['description'] ?? json['comments']),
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

/// Loaded `/Books/calibre_metadata.json` catalog indexed for fast lookup.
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

  /// Looks up the matching Calibre metadata entry for a book file using 3-tier matching:
  /// 1) Exact filename (`booksByFileName[fileName]`)
  /// 2) Case-insensitive filename
  /// 3) MOBI/PRC -> EPUB conversion stem match (only when the target is `.epub` and
  ///    the catalog entry is `.mobi`/`.prc`, so a manually imported file with a different
  ///    format such as `Book.pdf` does not inherit `Book.epub` metadata)
  CalibreBookMetadata? findForBook(String fileNameOrPath) {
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

/// Service for loading and parsing `/Books/calibre_metadata.json`
/// in both direct file mode and Android SAF mode.
class CalibreMetadataService {
  static const String metadataFileName = 'calibre_metadata.json';

  /// Parses a [CalibreMetadataCatalog] from a JSON string.
  /// Primarily supports the `booksByFileName` structure (`schemaVersion: 1`)
  /// and falls back to the array-based `books` list.
  static CalibreMetadataCatalog? parseJson(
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

      void addBook(CalibreBookMetadata meta, {String? mapKey}) {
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
            addBook(meta, mapKey: key.toString());
          }
        });
      } else if (decoded['books'] is List) {
        for (final item in decoded['books'] as List) {
          if (item is Map) {
            final mapVal = item.map((k, v) => MapEntry(k.toString(), v));
            final meta = CalibreBookMetadata.fromJson(mapVal);
            addBook(meta);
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
      debugPrint('Error parsing calibre_metadata.json: $e');
      return null;
    }
  }

  /// Loads `/Books/calibre_metadata.json` via the hybrid storage service
  /// (works for both a direct `/Books` directory and Android SAF folders).
  /// Returns `null` if the file does not exist or cannot be read.
  static Future<CalibreMetadataCatalog?> loadFromFolder(String kirjakansioPolku) async {
    try {
      final storage = BookStorageService.instance;
      final String? location = await storage.findBookByName(
        metadataFileName,
        suoraPolkuOverride: kirjakansioPolku,
      );
      if (location == null || location.isEmpty) return null;

      final int mtime = await storage.getModifiedTime(location);
      final bytes = await storage.readBytes(location);
      if (bytes.isEmpty) return null;

      final String content = utf8.decode(bytes, allowMalformed: true);
      return parseJson(content, sourceModifiedTimestamp: mtime);
    } catch (e) {
      debugPrint('calibre_metadata.json is not readable: $e');
      return null;
    }
  }
}
