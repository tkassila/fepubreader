import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:epub_plus/epub_plus.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../util/book_storage_service.dart';
import '../util/calibre_metadata_service.dart';
import '../util/mobi_to_epub_converter.dart';
import '../util/reading_position_service.dart';
import '../util/screen_wake_helper.dart';
import '../util/text_encoding_helper.dart';

/// Real-time event from background bookshelf scanning.
class BookScanEvent {
  final List<IndexedBook> books;
  final IndexedBook? latestScannedBook;
  final int current;
  final int total;
  final String currentBookName;
  final String statusText;
  final bool isScanning;

  const BookScanEvent({
    required this.books,
    this.latestScannedBook,
    required this.current,
    required this.total,
    required this.currentBookName,
    required this.statusText,
    required this.isScanning,
  });

  double get progressRatio => total > 0 ? (current / total).clamp(0.0, 1.0) : 0.0;
  int get progressPercent => (progressRatio * 100).toInt();
}

class _EpubScanRequest {
  final String filePath;
  final String coverPath;
  final bool shouldUpdateCover;
  final bool shouldReadMetadata;
  final String fileName;
  final String currentTitle;
  final String currentAuthor;
  final String currentPublisher;
  final String currentPublishDateText;
  final int currentPublishYear;
  final List<String> currentTags;
  final String currentSeries;
  final String currentSeriesNumber;
  final bool forceRescan;

  const _EpubScanRequest({
    required this.filePath,
    required this.coverPath,
    required this.shouldUpdateCover,
    required this.shouldReadMetadata,
    required this.fileName,
    required this.currentTitle,
    required this.currentAuthor,
    required this.currentPublisher,
    required this.currentPublishDateText,
    required this.currentPublishYear,
    required this.currentTags,
    required this.currentSeries,
    required this.currentSeriesNumber,
    required this.forceRescan,
  });
}

class _ScannedBookMeta {
  final String title;
  final String author;
  final String publisher;
  final String publishDateText;
  final int publishYear;
  final List<String> tags;
  final String series;
  final String seriesNumber;
  final bool coverSaved;

  const _ScannedBookMeta({
    required this.title,
    required this.author,
    required this.publisher,
    required this.publishDateText,
    required this.publishYear,
    required this.tags,
    required this.series,
    required this.seriesNumber,
    required this.coverSaved,
  });
}

/// Extracts EPUB metadata and cover image in a background isolate without blocking the main thread.
Future<_ScannedBookMeta> _scanEpubInIsolate(_EpubScanRequest req) async {
  String bookTitle = req.currentTitle;
  String author = req.currentAuthor;
  String publisher = req.currentPublisher;
  String publishDateText = req.currentPublishDateText;
  int publishYear = req.currentPublishYear;
  List<String> tags = List<String>.from(req.currentTags);
  String series = req.currentSeries;
  String seriesNumber = req.currentSeriesNumber;
  bool coverSaved = File(req.coverPath).existsSync();

  final List<int> epubBytes = await File(req.filePath).readAsBytes();
  final EpubBook epub = await EpubReader.readBook(epubBytes);

  if (req.shouldUpdateCover && epub.coverImage != null) {
    img.Image cover = epub.coverImage!;
    if (cover.width > 320) {
      cover = img.copyResize(cover, width: 320);
    }
    final Uint8List pngBytes = Uint8List.fromList(img.encodePng(cover));
    File(req.coverPath).writeAsBytesSync(pngBytes);
    coverSaved = true;
  }

  if (req.shouldReadMetadata) {
    if (epub.title != null &&
        epub.title!.trim().isNotEmpty &&
        (bookTitle == req.fileName || bookTitle.isEmpty || req.forceRescan)) {
      bookTitle = epub.title!.trim();
    }
    if (epub.author != null &&
        epub.author!.trim().isNotEmpty &&
        (author == 'Tuntematon' || req.forceRescan)) {
      author = epub.author!.trim();
    } else if (epub.authors.isNotEmpty &&
        epub.authors.first != null &&
        (author == 'Tuntematon' || req.forceRescan)) {
      author = epub.authors.whereType<String>().join(', ').trim();
    }
    if (epub.schema?.package?.metadata?.publishers.isNotEmpty ?? false) {
      if (publisher == 'Tuntematon' || req.forceRescan) {
        publisher = epub.schema!.package!.metadata!.publishers.join(', ').trim();
      }
    }
    if (epub.schema?.package?.metadata?.dates.isNotEmpty ?? false) {
      if (publishDateText == 'Tuntematon' || req.forceRescan) {
        publishDateText = epub.schema!.package!.metadata!.dates.first.date ?? 'Tuntematon';
      }
    }
    final yearMatch = RegExp(r'\b(18|19|20)\d{2}\b').firstMatch(publishDateText);
    if (yearMatch != null && (publishYear == 0 || req.forceRescan)) {
      publishYear = int.tryParse(yearMatch.group(0)!) ?? 0;
    }
    if ((epub.schema?.package?.metadata?.subjects.isNotEmpty ?? false) &&
        (tags.isEmpty || req.forceRescan)) {
      tags = epub.schema!.package!.metadata!.subjects
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    if (epub.schema?.package?.metadata?.metaItems.isNotEmpty ?? false) {
      for (final meta in epub.schema!.package!.metadata!.metaItems) {
        final mName = meta.name?.toLowerCase() ?? '';
        final mProp = meta.property?.toLowerCase() ?? '';
        if ((series.isEmpty || req.forceRescan) &&
            (mName == 'calibre:series' || mProp == 'belongs-to-collection')) {
          series = meta.content ?? '';
        }
        if ((seriesNumber.isEmpty || req.forceRescan) &&
            (mName == 'calibre:series_index' || mProp == 'group-position')) {
          seriesNumber = meta.content ?? '';
        }
      }
    }
  }

  return _ScannedBookMeta(
    title: TextEncodingHelper.fixEncodingErrors(bookTitle),
    author: TextEncodingHelper.fixEncodingErrors(author),
    publisher: TextEncodingHelper.fixEncodingErrors(publisher),
    publishDateText: publishDateText,
    publishYear: publishYear,
    tags: tags.map(TextEncodingHelper.fixEncodingErrors).where((s) => s.isNotEmpty).toList(),
    series: TextEncodingHelper.fixEncodingErrors(series),
    seriesNumber: seriesNumber,
    coverSaved: coverSaved,
  );
}

class _DiscoveredBookFile {
  final String path;
  final String displayName;
  final String ext;
  final int modifiedTime;
  final String coverFileName;
  final String coverPath;
  final bool coverExists;

  const _DiscoveredBookFile({
    required this.path,
    required this.displayName,
    required this.ext,
    required this.modifiedTime,
    required this.coverFileName,
    required this.coverPath,
    required this.coverExists,
  });
}

/// Lists .pdf and .epub files in a directory and reads their modification times
/// in a background isolate so Android's FUSE filesystem does not block the main thread.
List<_DiscoveredBookFile> _listBookFilesInIsolate(
  String dirPath,
  String thumbnailsDirPath,
) {
  final dir = Directory(dirPath);
  final List<_DiscoveredBookFile> results = [];
  List<FileSystemEntity> entities = [];
  try {
    entities = dir.listSync(recursive: true);
  } catch (_) {
    return results;
  }

  for (final entity in entities) {
    if (entity is! File) continue;
    final String ext = p.extension(entity.path).toLowerCase();
    if (ext != '.pdf' && ext != '.epub') continue;
    try {
      final int modifiedTime = entity.statSync().modified.millisecondsSinceEpoch;
      final String cacheKey = md5.convert(utf8.encode(entity.path)).toString();
      final String coverFileName = '$cacheKey.png';
      final String coverPath =
          thumbnailsDirPath.isNotEmpty ? p.join(thumbnailsDirPath, coverFileName) : '';
      final bool coverExists =
          coverPath.isNotEmpty && File(coverPath).existsSync();
      results.add(_DiscoveredBookFile(
        path: entity.path,
        displayName: p.basename(entity.path),
        ext: ext,
        modifiedTime: modifiedTime,
        coverFileName: coverFileName,
        coverPath: coverPath,
        coverExists: coverExists,
      ));
    } catch (_) {}
  }

  return results;
}

/// Lists .mobi/.prc file paths in a directory in a background isolate.
List<String> _listMobiPathsInIsolate(String dirPath) {
  final dir = Directory(dirPath);
  final List<String> results = [];
  try {
    final entities = dir.listSync(recursive: true);
    for (final entity in entities) {
      if (entity is File && MobiToEpubConverter.isMobiFile(entity.path)) {
        results.add(entity.path);
      }
    }
  } catch (_) {}
  return results;
}

class IndexedBook {
  String title;
  final String path;
  final bool isPdf;
  String thumbnailPath; // Stored path or file name
  int lastReadPage;
  double lastReadScrollRatio;
  int lastReadTimestamp;
  int fileModifiedTimestamp;
  int fileAddedTimestamp; // Import / added timestamp
  String author;          // Author
  String publisher;       // Publisher
  String publishDateText; // Publish date as text
  int publishYear;        // Publish year for sorting
  List<String> tags;      // Tags / subjects
  String series;          // Book series
  String seriesNumber;    // Series index number
  bool hasCustomMetadata; // Whether the user has edited/saved metadata
  int totalPages;         // Total page count or EPUB chapter count
  double readProgressRatio; // Cumulative reading progress from start to current position (0.0..1.0, -1 = not calculated)
  bool isFavorite;        // Favorite
  bool isFinished;        // Finished reading
  List<String> collections; // User's custom collections / shelves
  Map<String, int> collectionAddedTimestamps; // collectionName -> epoch ms when book was added
  String description;     // Book description (e.g. Calibre description)
  List<String> languages; // Book languages (e.g. ["fin"], ["eng"])
  String isbn;            // ISBN identifier (e.g. Calibre identifiers.isbn)
  double? rating;         // Rating (e.g. 4.5 / 5.0)
  String metadataSource;  // 'calibre' | 'embedded' | 'custom'
  String calibreMetadataSha256; // Hash of Calibre record for fast change detection
  String bookUid;         // Calibre / sync bookUid identifier
  bool isDeletedByUser;   // User deleted this book (keep metadata, block re-loading)
  int? deletedAtMs;       // Timestamp when user marked the book deleted
  String importedFromDir;      // Source directory path when manually imported
  String importedOriginalName; // Original filename when manually imported
  String importedSourceUrl;    // Full source path or URI (local, SAF, Drive, URL)

  IndexedBook({
    required this.title,
    required this.path,
    required this.isPdf,
    required this.thumbnailPath,
    this.lastReadPage = 1,
    this.lastReadScrollRatio = 0.0,
    this.lastReadTimestamp = 0,
    this.fileModifiedTimestamp = 0,
    this.fileAddedTimestamp = 0,
    this.author = 'Tuntematon',
    this.publisher = 'Tuntematon',
    this.publishDateText = 'Tuntematon',
    this.publishYear = 0,
    this.tags = const [],
    this.series = '',
    this.seriesNumber = '',
    this.hasCustomMetadata = false,
    this.totalPages = 0,
    this.readProgressRatio = -1.0,
    this.isFavorite = false,
    this.isFinished = false,
    this.collections = const [],
    this.collectionAddedTimestamps = const {},
    this.description = '',
    this.languages = const [],
    this.isbn = '',
    this.rating,
    this.metadataSource = 'embedded',
    this.calibreMetadataSha256 = '',
    this.bookUid = '',
    this.isDeletedByUser = false,
    this.deletedAtMs,
    this.importedFromDir = '',
    this.importedOriginalName = '',
    this.importedSourceUrl = '',
  });

  /// Cumulative reading progress from the start of the book to the current position (0.0 .. 1.0).
  /// Primarily uses [readProgressRatio] calculated chapter by chapter.
  double? get progressRatio {
    if (isFinished) return 1.0;
    if (readProgressRatio >= 0.0) {
      return readProgressRatio.clamp(0.0, 1.0);
    }
    if (totalPages <= 0) return null;
    if (lastReadTimestamp <= 0 && lastReadPage <= 1 && lastReadScrollRatio <= 0.0) {
      return 0.0;
    }
    final double cumulative =
        ((lastReadPage - 1).clamp(0, totalPages) + lastReadScrollRatio.clamp(0.0, 1.0)) /
            totalPages;
    return cumulative.clamp(0.0, 1.0);
  }

  bool get isInProgress {
    if (isFinished) return false;
    return lastReadTimestamp > 0 || lastReadPage > 1;
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'path': path,
    'isPdf': isPdf,
    'thumbnailPath': thumbnailPath,
    'lastReadPage': lastReadPage,
    'lastReadScrollRatio': lastReadScrollRatio,
    'lastReadTimestamp': lastReadTimestamp,
    'fileModifiedTimestamp': fileModifiedTimestamp,
    'fileAddedTimestamp': fileAddedTimestamp,
    'author': author,
    'publisher': publisher,
    'publishDateText': publishDateText,
    'publishYear': publishYear,
    'tags': tags,
    'series': series,
    'seriesNumber': seriesNumber,
    'hasCustomMetadata': hasCustomMetadata,
    'totalPages': totalPages,
    'readProgressRatio': readProgressRatio,
    'isFavorite': isFavorite,
    'isFinished': isFinished,
    'collections': collections,
    if (collectionAddedTimestamps.isNotEmpty)
      'collectionAddedTimestamps': collectionAddedTimestamps,
    'description': description,
    'languages': languages,
    'isbn': isbn,
    'rating': rating,
    'metadataSource': metadataSource,
    'calibreMetadataSha256': calibreMetadataSha256,
    'bookUid': bookUid,
    'isDeletedByUser': isDeletedByUser,
    if (deletedAtMs != null) 'deletedAtMs': deletedAtMs,
    if (importedFromDir.isNotEmpty) 'importedFromDir': importedFromDir,
    if (importedOriginalName.isNotEmpty) 'importedOriginalName': importedOriginalName,
    if (importedSourceUrl.isNotEmpty) 'importedSourceUrl': importedSourceUrl,
  };

  factory IndexedBook.fromJson(Map<String, dynamic> json) => IndexedBook(
    title: TextEncodingHelper.fixEncodingErrors(json['title'] ?? ''),
    path: json['path'] ?? '',
    isPdf: json['isPdf'] ?? false,
    thumbnailPath: json['thumbnailPath'] ?? '',
    lastReadPage: json['lastReadPage'] ?? 1,
    lastReadScrollRatio: (json['lastReadScrollRatio'] as num?)?.toDouble() ?? 0.0,
    lastReadTimestamp: json['lastReadTimestamp'] ?? 0,
    fileModifiedTimestamp: json['fileModifiedTimestamp'] ?? 0,
    fileAddedTimestamp: json['fileAddedTimestamp'] ?? json['fileModifiedTimestamp'] ?? 0,
    author: TextEncodingHelper.fixEncodingErrors(json['author'] ?? 'Tuntematon'),
    publisher: TextEncodingHelper.fixEncodingErrors(json['publisher'] ?? 'Tuntematon'),
    publishDateText: TextEncodingHelper.fixEncodingErrors(json['publishDateText'] ?? 'Tuntematon'),
    publishYear: json['publishYear'] ?? 0,
    tags: (json['tags'] as List<dynamic>?)
            ?.map((e) => TextEncodingHelper.fixEncodingErrors(e.toString()))
            .where((e) => e.isNotEmpty)
            .toList() ??
        const [],
    series: TextEncodingHelper.fixEncodingErrors(json['series'] ?? ''),
    seriesNumber: json['seriesNumber']?.toString() ?? '',
    hasCustomMetadata: json['hasCustomMetadata'] == true,
    totalPages: (json['totalPages'] as num?)?.toInt() ?? 0,
    readProgressRatio: (json['readProgressRatio'] as num?)?.toDouble() ?? -1.0,
    isFavorite: json['isFavorite'] == true,
    isFinished: json['isFinished'] == true,
    collections: (json['collections'] as List<dynamic>?)
            ?.map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const [],
    collectionAddedTimestamps: (json['collectionAddedTimestamps'] is Map)
        ? Map<String, int>.fromEntries(
            (json['collectionAddedTimestamps'] as Map).entries.map(
                  (e) => MapEntry(
                    e.key.toString().trim(),
                    (e.value as num?)?.toInt() ?? 0,
                  ),
                ),
          )
        : const {},
    description: TextEncodingHelper.fixEncodingErrors(json['description']?.toString() ?? ''),
    languages: (json['languages'] as List<dynamic>?)
            ?.map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const [],
    isbn: json['isbn']?.toString().trim() ?? '',
    rating: (json['rating'] as num?)?.toDouble(),
    metadataSource: json['metadataSource']?.toString().trim().isNotEmpty == true
        ? json['metadataSource'].toString().trim()
        : (json['hasCustomMetadata'] == true ? 'custom' : 'embedded'),
    calibreMetadataSha256: json['calibreMetadataSha256']?.toString().trim() ?? '',
    bookUid: json['bookUid']?.toString().trim() ?? '',
    isDeletedByUser: json['isDeletedByUser'] == true,
    deletedAtMs: (json['deletedAtMs'] as num?)?.toInt(),
    importedFromDir: json['importedFromDir']?.toString().trim() ?? '',
    importedOriginalName: json['importedOriginalName']?.toString().trim() ?? '',
    importedSourceUrl: json['importedSourceUrl']?.toString().trim() ?? '',
  );

  /// Returns the cover image path synchronously from cache without disk or
  /// MethodChannel calls, keeping bookshelf rendering smooth.
  String? getCachedThumbnailPath() {
    if (thumbnailPath.isEmpty) return null;
    final String? thumbsDir = IndexedBookScanner._cachedThumbnailsDirPath;
    if (thumbsDir == null) return null;
    final String baseName =
        (thumbnailPath.contains('/') || thumbnailPath.contains('\\'))
            ? p.basename(thumbnailPath)
            : thumbnailPath;
    if (IndexedBookScanner._thumbnailsCacheInitialized &&
        !IndexedBookScanner._existingThumbnailFiles.contains(baseName)) {
      return null;
    }
    return p.join(thumbsDir, baseName);
  }

  // Returns the absolute path to the thumbnail in the app's files/thumbnails directory
  Future<String> getFullThumbnailPath() async {
    if (thumbnailPath.isEmpty) return '';
    if (thumbnailPath.contains('/') || thumbnailPath.contains('\\')) {
      thumbnailPath = p.basename(thumbnailPath);
    }
    final filesDir = await IndexedBookScanner.getAppFilesDirectory();
    final thumbFile = File(p.join(filesDir.path, 'thumbnails', thumbnailPath));
    if (await thumbFile.exists()) {
      IndexedBookScanner._existingThumbnailFiles.add(thumbnailPath);
      return thumbFile.path;
    }
    // Secondary fallback to the previous temp cache
    final tempDir = await getTemporaryDirectory();
    return p.join(tempDir.path, thumbnailPath);
  }
}

class _BookScanCandidate {
  final File file;
  final String displayName;
  final String ext;
  final String coverFileName;
  final String coverPath;
  final int modifiedTime;
  final IndexedBook? existingBook;
  final bool shouldUpdateCover;
  final bool shouldReadMetadata;

  const _BookScanCandidate({
    required this.file,
    required this.displayName,
    required this.ext,
    required this.coverFileName,
    required this.coverPath,
    required this.modifiedTime,
    required this.existingBook,
    required this.shouldUpdateCover,
    required this.shouldReadMetadata,
  });
}

class IndexedBookScanner {
  static String? _cachedThumbnailsDirPath;
  static final Set<String> _existingThumbnailFiles = {};
  static bool _thumbnailsCacheInitialized = false;
  static int _scanEpoch = 0;

  static final StreamController<BookScanEvent> _scanEventController =
      StreamController<BookScanEvent>.broadcast();

  /// Real-time event stream of scanned books and scan progress.
  static Stream<BookScanEvent> get scanEvents => _scanEventController.stream;

  /// Latest background scan progress state.
  static final ValueNotifier<BookScanEvent?> scanProgressNotifier =
      ValueNotifier<BookScanEvent?>(null);

  static void _emitScanEvent(BookScanEvent event) {
    scanProgressNotifier.value = event.isScanning ? event : null;
    if (!_scanEventController.isClosed) {
      _scanEventController.add(event);
    }
  }

  static List<IndexedBook> _sortBooks(Iterable<IndexedBook> books) {
    final list = books.toList();
    list.sort((a, b) {
      int cmp = b.lastReadTimestamp.compareTo(a.lastReadTimestamp);
      if (cmp == 0) return a.title.compareTo(b.title);
      return cmp;
    });
    return list;
  }

  static Future<void> _refreshThumbnailCache(String thumbsPath) async {
    _cachedThumbnailsDirPath = thumbsPath;
    try {
      final dir = Directory(thumbsPath);
      if (await dir.exists()) {
        final names = await Isolate.run(() {
          return dir
              .listSync()
              .whereType<File>()
              .map((f) => p.basename(f.path))
              .toSet();
        });
        _existingThumbnailFiles
          ..clear()
          ..addAll(names);
      } else {
        _existingThumbnailFiles.clear();
      }
      _thumbnailsCacheInitialized = true;
    } catch (_) {}
  }

  /// Gets the app's own 'files' data directory where kirja_indeksi.json
  /// and cover thumbnails are stored.
  static Future<Directory> getAppFilesDirectory() async {
    Directory filesDir;
    try {
      filesDir = await getApplicationSupportDirectory();
    } catch (_) {
      filesDir = await getApplicationDocumentsDirectory();
    }

    if (!await filesDir.exists()) {
      await filesDir.create(recursive: true);
    }
    _cachedThumbnailsDirPath ??= p.join(filesDir.path, 'thumbnails');
    return filesDir;
  }

  static Future<List<IndexedBook>> lueIndeksi() => _readIndex();

  static Future<List<IndexedBook>> _readIndex() async {
    try {
      final filesDir = await getAppFilesDirectory();
      final thumbsPath = p.join(filesDir.path, 'thumbnails');
      _cachedThumbnailsDirPath = thumbsPath;
      if (!_thumbnailsCacheInitialized) {
        await _refreshThumbnailCache(thumbsPath);
      }

      final indexFile = File('${filesDir.path}/kirja_indeksi.json');
      if (!await indexFile.exists()) {
        // Check the old documents directory for a one-time migration
        try {
          final docDir = await getApplicationDocumentsDirectory();
          if (docDir.path != filesDir.path) {
            final oldFile = File('${docDir.path}/kirja_indeksi.json');
            if (await oldFile.exists()) {
              final String oldContent = await oldFile.readAsString();
              await indexFile.writeAsString(oldContent);
              // Delete the old copy after migration so clearing does not resurrect it
              try {
                await oldFile.delete();
              } catch (_) {}
              final List<dynamic> jsonList = jsonDecode(oldContent);
              return jsonList.map((item) => IndexedBook.fromJson(item)).toList();
            }
          }
        } catch (_) {}
        return [];
      }

      final String content = await indexFile.readAsString();
      final List<dynamic> jsonList = jsonDecode(content);
      return jsonList.map((item) => IndexedBook.fromJson(item)).toList();
    } catch (e) {
      return [];
    }
  }

  static const String _prefCalibreMetadataMtime = 'calibre_metadata_last_mtime_v1';

  /// Creates or updates an [IndexedBook] from a `/Books/calibre_metadata.json` record
  /// while preserving all user reading data (position, progress, favorites, collections, cover).
  static IndexedBook applyCalibreMetadata({
    required CalibreBookMetadata calibreMeta,
    required String path,
    required bool isPdf,
    required String thumbnailPath,
    required int fileModifiedTimestamp,
    required int lastReadPage,
    required double lastReadScrollRatio,
    required int lastReadTimestamp,
    IndexedBook? vanhaKirja,
  }) {
    return IndexedBook(
      title: calibreMeta.title.isNotEmpty
          ? calibreMeta.title
          : (vanhaKirja?.title.isNotEmpty == true
              ? vanhaKirja!.title
              : p.basenameWithoutExtension(BookStorageService.extractFileName(path))),
      path: path,
      isPdf: isPdf,
      thumbnailPath: thumbnailPath,
      lastReadPage: lastReadPage,
      lastReadScrollRatio: lastReadScrollRatio,
      lastReadTimestamp: lastReadTimestamp,
      fileModifiedTimestamp: fileModifiedTimestamp,
      fileAddedTimestamp: (vanhaKirja != null && vanhaKirja.fileAddedTimestamp > 0)
          ? vanhaKirja.fileAddedTimestamp
          : fileModifiedTimestamp,
      author: calibreMeta.authorString,
      publisher: calibreMeta.publisher,
      publishDateText: calibreMeta.publishDateText,
      publishYear: calibreMeta.publishYear,
      tags: List<String>.from(calibreMeta.tags),
      series: calibreMeta.series,
      seriesNumber: calibreMeta.seriesNumber,
      hasCustomMetadata: false,
      totalPages: vanhaKirja?.totalPages ?? 0,
      readProgressRatio: vanhaKirja?.readProgressRatio ?? -1.0,
      isFavorite: vanhaKirja?.isFavorite ?? false,
      isFinished: vanhaKirja?.isFinished ?? false,
      collections: vanhaKirja != null ? List<String>.from(vanhaKirja.collections) : const [],
      collectionAddedTimestamps: vanhaKirja != null
          ? Map<String, int>.from(vanhaKirja.collectionAddedTimestamps)
          : const {},
      description: calibreMeta.description,
      languages: List<String>.from(calibreMeta.languages),
      isbn: calibreMeta.isbn,
      rating: calibreMeta.rating,
      metadataSource: 'calibre',
      calibreMetadataSha256: calibreMeta.metadataSha256,
      bookUid: calibreMeta.bookUid,
      importedFromDir: vanhaKirja?.importedFromDir ?? '',
      importedOriginalName: vanhaKirja?.importedOriginalName ?? '',
      importedSourceUrl: vanhaKirja?.importedSourceUrl ?? '',
    );
  }

  static Future<void> _saveIndex(List<IndexedBook> books, {Directory? filesDir}) async {
    final dir = filesDir ?? await getAppFilesDirectory();
    final indexFile = File('${dir.path}/kirja_indeksi.json');
    final tempFile = File('${dir.path}/kirja_indeksi.json.tmp');
    final String jsonContent = jsonEncode(books.map((k) => k.toJson()).toList());
    // Atomic write (.tmp -> rename) prevents index corruption on sudden shutdown
    await tempFile.writeAsString(jsonContent, flush: true);
    try {
      await tempFile.rename(indexFile.path);
    } catch (_) {
      await indexFile.writeAsString(jsonContent, flush: true);
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  /// Converts .mobi/.prc files in the directory to EPUB in the background
  /// (supports both direct file access and SAF mode).
  static Future<void> _convertMobiFilesToEpubInBackground(Directory? dir) async {
    if (BookStorageService.instance.isSafMode) {
      final mobis = await BookStorageService.instance.listaaKirjat(
        paatteet: const ['.mobi', '.prc'],
      );
      if (mobis.isEmpty) return;

      final tempDir = await getTemporaryDirectory();
      for (final mobi in mobis) {
        String? tempEpubPath;
        try {
          final String epubName = '${mobi.nameWithoutExtension}.epub';
          final String? existing = await BookStorageService.instance.findBookByName(epubName);
          if (existing == null) {
            final localMobi = await BookStorageService.instance.prepareReadableFile(
              mobi.location,
              tiedostonimi: mobi.name,
              muokkausaika: mobi.lastModified,
            );
            tempEpubPath = p.join(
              tempDir.path,
              'mobi_conv_${DateTime.now().millisecondsSinceEpoch}_$epubName',
            );
            final String target = tempEpubPath;
            await Isolate.run(() async {
              await MobiToEpubConverter.convertToEpub(
                File(localMobi),
                kohdeEpubPolku: target,
              );
            }).timeout(const Duration(seconds: 20));

            if (await File(target).exists()) {
              final writtenUri = await BookStorageService.instance.writeFileFromPath(
                target,
                epubName,
              );
              if (writtenUri != null) {
                await BookStorageService.instance.deleteFile(mobi.location);
              }
            }
          } else {
            await BookStorageService.instance.deleteFile(mobi.location);
          }
        } catch (_) {
        } finally {
          if (tempEpubPath != null) {
            try {
              final f = File(tempEpubPath);
              if (await f.exists()) await f.delete();
            } catch (_) {}
          }
        }
      }
      return;
    }

    if (dir == null) return;
    final String dirPath = dir.path;
    final List<String> mobiPaths =
        await Isolate.run(() => _listMobiPathsInIsolate(dirPath));

    for (final mobiPath in mobiPaths) {
      try {
        final String epubPath = p.setExtension(mobiPath, '.epub');
        if (!await File(epubPath).exists()) {
          await Isolate.run(() async {
            await MobiToEpubConverter.convertToEpub(
              File(mobiPath),
              kohdeEpubPolku: epubPath,
            );
          }).timeout(const Duration(seconds: 20));
        }
        if (await File(epubPath).exists()) {
          await File(mobiPath).delete();
        }
      } catch (_) {}
    }
  }

  /// Lists .pdf and .epub files in the book folder using hybrid mode (SAF or direct access).
  static Future<List<_DiscoveredBookFile>> _listBookFilesHybrid(
    String bookFolderPath,
    String thumbsPath,
  ) async {
    if (BookStorageService.instance.isSafMode) {
      final safBooks = await BookStorageService.instance.listaaKirjat(
        paatteet: const ['.pdf', '.epub'],
      );
      final List<_DiscoveredBookFile> results = [];
      for (final f in safBooks) {
        final canonical = BookStorageService.normalizeIdentifier(f.location);
        final cacheKey = md5.convert(utf8.encode(canonical)).toString();
        final coverFileName = '$cacheKey.png';
        final coverPath = thumbsPath.isNotEmpty ? p.join(thumbsPath, coverFileName) : '';
        final coverExists = coverPath.isNotEmpty && File(coverPath).existsSync();
        results.add(_DiscoveredBookFile(
          path: f.location,
          displayName: f.name,
          ext: f.extension,
          modifiedTime: f.lastModified,
          coverFileName: coverFileName,
          coverPath: coverPath,
          coverExists: coverExists,
        ));
      }
      return results;
    }

    Directory dir = Directory(bookFolderPath);
    if (!await dir.exists() && Platform.isAndroid) {
      final alt = Directory('/sdcard/Books');
      if (await alt.exists()) dir = alt;
    }
    if (!await dir.exists()) return [];

    final String dirPath = dir.path;
    return await Isolate.run(
      () => _listBookFilesInIsolate(dirPath, thumbsPath),
    );
  }

  /// Deletes the bookshelf index file (and any legacy documents copy) and cover thumbnails from disk.
  static Future<void> clearIndex({bool keskeytaSkannaukset = true}) async {
    if (keskeytaSkannaukset) {
      _scanEpoch++;
    }
    try {
      final filesDir = await getAppFilesDirectory();
      for (final name in const ['kirja_indeksi.json', 'kirja_indeksi.json.tmp']) {
        final f = File('${filesDir.path}/$name');
        if (await f.exists()) {
          await f.delete();
        }
      }
      // Also delete any legacy migration file in the documents directory,
      // so _readIndex() does not restore deleted books after clearing
      try {
        final docDir = await getApplicationDocumentsDirectory();
        if (docDir.path != filesDir.path) {
          for (final name in const ['kirja_indeksi.json', 'kirja_indeksi.json.tmp']) {
            final f = File('${docDir.path}/$name');
            if (await f.exists()) {
              await f.delete();
            }
          }
        }
      } catch (_) {}
      final thumbsDir = Directory(p.join(filesDir.path, 'thumbnails'));
      if (await thumbsDir.exists()) {
        await thumbsDir.delete(recursive: true);
      }
      _existingThumbnailFiles.clear();
      _thumbnailsCacheInitialized = true;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefCalibreMetadataMtime);
      } catch (_) {}
    } catch (_) {}
  }

  /// Empties the books folder of all files, resets the bookshelf index,
  /// and immediately notifies listeners of an empty library.
  static Future<int> clearBookFolder(String kirjakansioPolku) async {
    _scanEpoch++;
    final int removedCount = await BookStorageService.instance.clearBookFolder(
      suoraPolkuOverride: kirjakansioPolku,
    );
    await clearIndex(keskeytaSkannaukset: true);
    _emitScanEvent(const BookScanEvent(
      books: [],
      current: 0,
      total: 0,
      currentBookName: '',
      statusText: 'Kirjasto tyhjä',
      isScanning: false,
    ));
    return removedCount;
  }

  static const String userDeletedBooksFileName = 'user_deleted_books.json';
  static const String readBooksFileName = 'read_books.json';
  static const String _prefReadBooksLastUpdated = 'read_books_json_last_updated_at';
  static const String userCollectionsPrefKey = 'user_book_collections_v1';
  static const String collectionTimestampsPrefKey = 'user_book_collections_meta_v1';

  /// Loads per-collection `updatedAt` timestamps (epoch ms) from SharedPreferences.
  static Future<Map<String, int>> loadCollectionTimestamps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(collectionTimestampsPrefKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return Map<String, int>.fromEntries(
        decoded.entries
            .map((e) => MapEntry(e.key.toString().trim(), (e.value as num?)?.toInt() ?? 0))
            .where((e) => e.key.isNotEmpty),
      );
    } catch (_) {
      return {};
    }
  }

  /// Persists per-collection `updatedAt` timestamps (epoch ms) to SharedPreferences.
  static Future<void> saveCollectionTimestamps(Map<String, int> timestamps) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(collectionTimestampsPrefKey, jsonEncode(timestamps));
    } catch (_) {}
  }

  /// Updates the `updatedAt` timestamp of [collectionName].
  static Future<void> touchCollectionTimestamp(
    String collectionName, {
    int? timestampMs,
  }) async {
    final name = collectionName.trim();
    if (name.isEmpty) return;
    final map = await loadCollectionTimestamps();
    map[name] = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    await saveCollectionTimestamps(map);
  }

  /// Renames a collection entry in the persisted collection timestamp map.
  static Future<void> renameCollectionTimestamp(String oldName, String newName) async {
    final map = await loadCollectionTimestamps();
    map.remove(oldName);
    map[newName] = DateTime.now().millisecondsSinceEpoch;
    await saveCollectionTimestamps(map);
  }

  /// Removes a deleted collection from the persisted collection timestamp map.
  static Future<void> removeCollectionTimestamp(String name) async {
    final map = await loadCollectionTimestamps();
    if (map.remove(name) != null) {
      await saveCollectionTimestamps(map);
    }
  }

  /// Checks whether `/Books/read_books.json` has been updated since the last import,
  /// and merges reading positions into the local index and `ReadingPositionService`:
  /// 1) If the remote entry has a newer `lastReadTimestamp` AND a greater `lastReadPage`,
  ///    the local reading position is updated.
  /// 2) If the book exists locally without a reading position, the remote reading position
  ///    is added locally.
  static Future<int> importReadBooksJsonIfNewer({
    String? directDirOverride,
    bool ignoreStamp = false,
  }) async {
    final bool hasTarget = directDirOverride != null ||
        BookStorageService.instance.isSafMode ||
        BookStorageService.instance.directDirectoryPath.isNotEmpty;
    if (!hasTarget) return 0;

    try {
      final String? filePath = await BookStorageService.instance.findBookByName(
        readBooksFileName,
        suoraPolkuOverride: directDirOverride,
      );
      if (filePath == null || filePath.isEmpty) return 0;

      final bytes = await BookStorageService.instance.readBytes(filePath);
      if (bytes.isEmpty) return 0;

      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return 0;
      final List<dynamic> rawList =
          (decoded['readBooks'] as List<dynamic>?) ?? const [];
      final List<dynamic> rawCollections =
          (decoded['collections'] as List<dynamic>?) ?? const [];
      if (rawList.isEmpty && rawCollections.isEmpty) return 0;

      final String remoteUpdatedAt = decoded['updatedAt']?.toString().trim() ?? '';
      final int fileMtime = await BookStorageService.instance.getModifiedTime(filePath);
      final String stamp = remoteUpdatedAt.isNotEmpty
          ? '$remoteUpdatedAt|mtime:$fileMtime'
          : 'mtime:$fileMtime';

      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {}

      final String? lastImportedStamp = prefs?.getString(_prefReadBooksLastUpdated);
      if (!ignoreStamp && stamp.isNotEmpty && lastImportedStamp == stamp) {
        return 0;
      }

      final List<IndexedBook> localIndex = await _readIndex();
      if (localIndex.isEmpty) {
        // Still persist any collection names even if no books are indexed locally yet.
        final Set<String> incomingNames = {};
        for (final item in rawCollections) {
          if (item is Map<String, dynamic>) {
            final name = item['name']?.toString().trim() ?? '';
            if (name.isNotEmpty) incomingNames.add(name);
          }
        }
        for (final item in rawList) {
          if (item is Map<String, dynamic> && item['collections'] is List) {
            for (final c in item['collections'] as List) {
              final name = c?.toString().trim() ?? '';
              if (name.isNotEmpty) incomingNames.add(name);
            }
          }
        }
        if (incomingNames.isNotEmpty) {
          final List<String> userCollections =
              List<String>.from(prefs?.getStringList(userCollectionsPrefKey) ?? const []);
          bool addedAny = false;
          for (final name in incomingNames) {
            if (!userCollections.contains(name)) {
              userCollections.add(name);
              addedAny = true;
            }
          }
          if (addedAny) {
            userCollections.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
            await prefs?.setStringList(userCollectionsPrefKey, userCollections);
            return incomingNames.length;
          }
        }
        return 0;
      }

      final Map<String, IndexedBook> byUid = {};
      final Map<String, IndexedBook> byFileName = {};
      final Map<String, IndexedBook> byCanonical = {};
      for (final book in localIndex) {
        if (book.isDeletedByUser) continue;
        if (book.bookUid.isNotEmpty) {
          byUid[book.bookUid] = book;
        }
        final fn = BookStorageService.extractFileName(book.path).toLowerCase();
        if (fn.isNotEmpty) {
          byFileName[fn] = book;
        }
        byCanonical[BookStorageService.normalizeIdentifier(book.path)] = book;
      }

      int updatedCount = 0;
      final List<({IndexedBook book, List<String> collections, int remoteTs})>
          fallbackReadBookCollections = [];

      for (final item in rawList) {
        if (item is! Map<String, dynamic>) continue;
        final String rUid = item['bookUid']?.toString().trim() ?? '';
        final String rPath = item['path']?.toString().trim() ?? '';
        final String rFileName = (item['fileName']?.toString().trim().isNotEmpty == true
                ? item['fileName'].toString().trim()
                : BookStorageService.extractFileName(rPath))
            .toLowerCase();

        IndexedBook? local;
        if (rUid.isNotEmpty) local = byUid[rUid];
        if (local == null && rFileName.isNotEmpty) local = byFileName[rFileName];
        if (local == null && rPath.isNotEmpty) {
          local = byCanonical[BookStorageService.normalizeIdentifier(rPath)];
        }
        if (local == null) continue;

        final int remoteTs = (item['lastReadTimestamp'] as num?)?.toInt() ?? 0;

        // Collect per-book collection names from readBooks entries so they are also
        // imported when missing from the top-level `collections` array.
        if (item['collections'] is List) {
          final colNames = (item['collections'] as List)
              .map((c) => c?.toString().trim() ?? '')
              .where((c) => c.isNotEmpty)
              .toList();
          if (colNames.isNotEmpty) {
            fallbackReadBookCollections.add((
              book: local,
              collections: colNames,
              remoteTs: remoteTs,
            ));
          }
        }

        final int remotePage = (item['lastReadPage'] as num?)?.toInt() ?? 1;
        final double remoteRatio =
            (item['lastReadScrollRatio'] as num?)?.toDouble() ?? 0.0;
        final int remoteTotal = (item['totalPages'] as num?)?.toInt() ?? 0;
        final double remoteProgress =
            (item['readProgressRatio'] as num?)?.toDouble() ?? -1.0;

        final bool localMissingPos = local.lastReadTimestamp <= 0 &&
            local.lastReadPage <= 1 &&
            local.lastReadScrollRatio <= 0.0;
        final bool remoteHasPos =
            remoteTs > 0 || remotePage > 1 || remoteRatio > 0.0;

        final bool shouldUpdate = (localMissingPos && remoteHasPos) ||
            (remoteTs > local.lastReadTimestamp && remotePage > local.lastReadPage);

        if (!shouldUpdate) continue;

        local.lastReadPage = remotePage;
        local.lastReadScrollRatio = remoteRatio;
        local.lastReadTimestamp =
            remoteTs > 0 ? remoteTs : DateTime.now().millisecondsSinceEpoch;
        if (remoteTotal > 0 && local.totalPages <= 0) {
          local.totalPages = remoteTotal;
        }
        if (remoteProgress >= 0.0) {
          local.readProgressRatio = remoteProgress;
        }
        if (item['isFinished'] == true) {
          local.isFinished = true;
        }
        if (item['isFavorite'] == true) {
          local.isFavorite = true;
        }

        await ReadingPositionService.savePosition(
          bookPath: local.path,
          pageNumber: remotePage,
          scrollOffsetRatio: remoteRatio,
          isPdf: local.isPdf,
        );
        updatedCount++;
      }

      // Merge synced book collections from `collections` array in read_books.json
      // (and any per-book `collections` in `readBooks` entries not covered there).
      // Rule when both local and remote have the same collection name:
      // take the book set from the collection with MORE books (on tie, prefer the
      // newer collection `updatedAt` timestamp), keeping the latest per-book `addedAt`.
      bool collectionsChanged = false;
      final bool hasAnyCollections =
          rawCollections.isNotEmpty || fallbackReadBookCollections.isNotEmpty;
      if (hasAnyCollections) {
        final List<String> userCollections =
            List<String>.from(prefs?.getStringList(userCollectionsPrefKey) ?? const []);
        final Map<String, int> colTimestamps = await loadCollectionTimestamps();
        final Set<String> handledTopLevelCollections = {};

        // Build local collection -> list of IndexedBooks map
        final Map<String, List<IndexedBook>> localColBooks = {};
        for (final book in localIndex) {
          if (book.isDeletedByUser) continue;
          for (final c in book.collections) {
            final name = c.trim();
            if (name.isEmpty) continue;
            localColBooks.putIfAbsent(name, () => []).add(book);
          }
        }

        final int nowMs = DateTime.now().millisecondsSinceEpoch;
        for (final item in rawCollections) {
          if (item is! Map<String, dynamic>) continue;
          final String colName = item['name']?.toString().trim() ?? '';
          if (colName.isEmpty) continue;
          handledTopLevelCollections.add(colName);

          final int remoteUpdatedAt = (item['updatedAt'] as num?)?.toInt() ?? 0;
          final List<dynamic> remoteBookItems =
              (item['books'] as List<dynamic>?) ?? const [];

          // Match remote books to local index books: bookUid -> fileName -> normalized path
          final Map<String, int> remoteAddedByPath = {};
          final Map<String, IndexedBook> matchedRemoteBooks = {};
          for (final rb in remoteBookItems) {
            if (rb is! Map<String, dynamic>) continue;
            final String rUid = rb['bookUid']?.toString().trim() ?? '';
            final String rPath = rb['path']?.toString().trim() ?? '';
            final String rFileName = (rb['fileName']?.toString().trim().isNotEmpty == true
                    ? rb['fileName'].toString().trim()
                    : BookStorageService.extractFileName(rPath))
                .toLowerCase();
            final int addedAt = (rb['addedAt'] as num?)?.toInt() ?? 0;

            IndexedBook? local;
            if (rUid.isNotEmpty) local = byUid[rUid];
            if (local == null && rFileName.isNotEmpty) local = byFileName[rFileName];
            if (local == null && rPath.isNotEmpty) {
              local = byCanonical[BookStorageService.normalizeIdentifier(rPath)];
            }
            if (local == null) continue;

            matchedRemoteBooks[local.path] = local;
            final int prevAdded = remoteAddedByPath[local.path] ?? 0;
            if (addedAt > prevAdded) {
              remoteAddedByPath[local.path] = addedAt;
            }
          }

          final bool existsLocally =
              userCollections.contains(colName) || localColBooks.containsKey(colName);
          final List<IndexedBook> localBooks = localColBooks[colName] ?? const [];
          final int localUpdatedAt = colTimestamps[colName] ?? 0;

          if (!userCollections.contains(colName)) {
            userCollections.add(colName);
            collectionsChanged = true;
          }

          final bool useRemoteBookSet = !existsLocally ||
              matchedRemoteBooks.length > localBooks.length ||
              (matchedRemoteBooks.length == localBooks.length &&
                  remoteUpdatedAt > localUpdatedAt);

          if (useRemoteBookSet) {
            // Remove books that were only in the local copy of this collection
            for (final book in localBooks) {
              if (!matchedRemoteBooks.containsKey(book.path)) {
                book.collections = book.collections.where((c) => c != colName).toList();
                final newTsMap = Map<String, int>.from(book.collectionAddedTimestamps)
                  ..remove(colName);
                book.collectionAddedTimestamps = newTsMap;
                collectionsChanged = true;
                updatedCount++;
              }
            }
            // Add/update books from the remote copy of this collection
            for (final entry in matchedRemoteBooks.entries) {
              final book = entry.value;
              final int remoteAdded = remoteAddedByPath[book.path] ?? 0;
              final int localAdded = book.collectionAddedTimestamps[colName] ?? 0;
              final int mergedAdded =
                  (remoteAdded >= localAdded ? remoteAdded : localAdded) > 0
                      ? (remoteAdded >= localAdded ? remoteAdded : localAdded)
                      : (remoteUpdatedAt > 0 ? remoteUpdatedAt : nowMs);

              if (!book.collections.contains(colName)) {
                book.collections = [...book.collections, colName];
                collectionsChanged = true;
                updatedCount++;
              }
              if (book.collectionAddedTimestamps[colName] != mergedAdded) {
                final newTsMap = Map<String, int>.from(book.collectionAddedTimestamps);
                newTsMap[colName] = mergedAdded;
                book.collectionAddedTimestamps = newTsMap;
                collectionsChanged = true;
                updatedCount++;
              }
            }
          } else {
            // Keep local book set, but update per-book addedAt when remote is newer
            for (final book in localBooks) {
              final int remoteAdded = remoteAddedByPath[book.path] ?? 0;
              final int localAdded = book.collectionAddedTimestamps[colName] ?? 0;
              if (remoteAdded > localAdded) {
                final newTsMap = Map<String, int>.from(book.collectionAddedTimestamps);
                newTsMap[colName] = remoteAdded;
                book.collectionAddedTimestamps = newTsMap;
                collectionsChanged = true;
                updatedCount++;
              }
            }
          }

          final int mergedColTs =
              remoteUpdatedAt > localUpdatedAt ? remoteUpdatedAt : localUpdatedAt;
          if (mergedColTs > 0 && colTimestamps[colName] != mergedColTs) {
            colTimestamps[colName] = mergedColTs;
            collectionsChanged = true;
          }
        }

        // Also import any collections listed only inside readBooks[i].collections
        // (e.g. schemaVersion 1 or external sync tools that didn't rebuild top-level `collections`).
        for (final entry in fallbackReadBookCollections) {
          for (final colName in entry.collections) {
            if (handledTopLevelCollections.contains(colName)) continue;

            if (!userCollections.contains(colName)) {
              userCollections.add(colName);
              collectionsChanged = true;
            }
            if (!entry.book.collections.contains(colName)) {
              entry.book.collections = [...entry.book.collections, colName];
              final newTsMap =
                  Map<String, int>.from(entry.book.collectionAddedTimestamps);
              newTsMap.putIfAbsent(
                colName,
                () => entry.remoteTs > 0 ? entry.remoteTs : nowMs,
              );
              entry.book.collectionAddedTimestamps = newTsMap;
              collectionsChanged = true;
              updatedCount++;
            }
            if (!colTimestamps.containsKey(colName)) {
              colTimestamps[colName] = entry.remoteTs > 0 ? entry.remoteTs : nowMs;
              collectionsChanged = true;
            }
          }
        }

        if (collectionsChanged) {
          userCollections.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
          await prefs?.setStringList(userCollectionsPrefKey, userCollections);
          await saveCollectionTimestamps(colTimestamps);
        }
      }

      if (updatedCount > 0) {
        await _saveIndex(localIndex);
      }
      if (stamp.isNotEmpty) {
        await prefs?.setString(_prefReadBooksLastUpdated, stamp);
      }
      debugPrint(
        'Imported $readBooksFileName: readBooks=${rawList.length}, '
        'collections=${rawCollections.length}, '
        'fallbackCollections=${fallbackReadBookCollections.length}, '
        'updated=$updatedCount, collectionsChanged=$collectionsChanged',
      );
      return updatedCount > 0 ? updatedCount : (collectionsChanged ? 1 : 0);
    } catch (e) {
      debugPrint('Failed to import $readBooksFileName: $e');
      return 0;
    }
  }

  /// Writes reading progress and status of all read/started books to `/Books/read_books.json`
  /// so an external sync tool can propagate reading positions to other devices.
  static Future<String?> exportReadBooksJson({
    String? directDirOverride,
  }) async {
    final bool hasTarget = directDirOverride != null ||
        BookStorageService.instance.isSafMode ||
        BookStorageService.instance.directDirectoryPath.isNotEmpty;
    if (!hasTarget) return null;

    try {
      final List<IndexedBook> allBooks = await _readIndex();
      final List<Map<String, dynamic>> readEntries = [];

      for (final book in allBooks) {
        if (book.isDeletedByUser) continue;
        final bool hasReadingActivity = book.lastReadTimestamp > 0 ||
            book.lastReadPage > 1 ||
            book.lastReadScrollRatio > 0.0 ||
            book.readProgressRatio > 0.0 ||
            book.isFinished ||
            book.isFavorite ||
            book.collections.isNotEmpty;
        if (!hasReadingActivity) continue;

        final fileName = BookStorageService.extractFileName(book.path);
        readEntries.add({
          if (book.bookUid.isNotEmpty) 'bookUid': book.bookUid,
          'fileName': fileName,
          'path': book.path,
          'title': book.title,
          'author': book.author,
          'isPdf': book.isPdf,
          'lastReadPage': book.lastReadPage,
          'lastReadScrollRatio': book.lastReadScrollRatio,
          'lastReadTimestamp': book.lastReadTimestamp,
          'totalPages': book.totalPages,
          'readProgressRatio': book.readProgressRatio,
          'isFavorite': book.isFavorite,
          'isFinished': book.isFinished,
          'collections': book.collections,
        });
      }

      readEntries.sort((a, b) => ((b['lastReadTimestamp'] as num?)?.toInt() ?? 0)
          .compareTo((a['lastReadTimestamp'] as num?)?.toInt() ?? 0));

      // Build collections array with per-collection `updatedAt` and per-book `addedAt`.
      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {}
      final List<String> savedCollectionNames =
          prefs?.getStringList(userCollectionsPrefKey) ?? const [];
      final Map<String, int> colTimestamps = await loadCollectionTimestamps();
      final Map<String, List<Map<String, dynamic>>> colBooksMap = {};

      for (final name in savedCollectionNames) {
        final trimmed = name.trim();
        if (trimmed.isNotEmpty) {
          colBooksMap.putIfAbsent(trimmed, () => []);
        }
      }

      for (final book in allBooks) {
        if (book.isDeletedByUser) continue;
        final fileName = BookStorageService.extractFileName(book.path);
        for (final rawCol in book.collections) {
          final colName = rawCol.trim();
          if (colName.isEmpty) continue;
          final int addedAt = book.collectionAddedTimestamps[colName] ?? 0;
          colBooksMap.putIfAbsent(colName, () => []).add({
            if (book.bookUid.isNotEmpty) 'bookUid': book.bookUid,
            'fileName': fileName,
            'path': book.path,
            'addedAt': addedAt,
          });
        }
      }

      final List<Map<String, dynamic>> collectionEntries = [];
      final sortedColNames = colBooksMap.keys.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      for (final colName in sortedColNames) {
        final booksList = colBooksMap[colName]!;
        booksList.sort((a, b) => ((b['addedAt'] as num?)?.toInt() ?? 0)
            .compareTo((a['addedAt'] as num?)?.toInt() ?? 0));
        int maxBookAddedAt = 0;
        for (final b in booksList) {
          final ts = (b['addedAt'] as num?)?.toInt() ?? 0;
          if (ts > maxBookAddedAt) maxBookAddedAt = ts;
        }
        final int savedTs = colTimestamps[colName] ?? 0;
        final int colUpdatedAt = savedTs > maxBookAddedAt ? savedTs : maxBookAddedAt;
        collectionEntries.add({
          'name': colName,
          'updatedAt': colUpdatedAt,
          'bookCount': booksList.length,
          'books': booksList,
        });
      }

      final payload = <String, dynamic>{
        'schemaVersion': 2,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'count': readEntries.length,
        'readBooks': readEntries,
        'collections': collectionEntries,
      };
      final bytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)),
      );
      return await BookStorageService.instance.writeBytes(
        bytes,
        readBooksFileName,
        ylikirjoita: true,
        suoraPolkuOverride: directDirOverride,
      );
    } catch (e) {
      debugPrint('Failed to write $readBooksFileName: $e');
      return null;
    }
  }

  /// Writes metadata of user-deleted books to `/Books/user_deleted_books.json`.
  /// When [extraDeletedBook] is provided (e.g. from `deleteSingleBook`), it is
  /// merged alongside existing records so no previously deleted metadata is lost.
  static Future<String?> exportUserDeletedBooksJson({
    IndexedBook? extraDeletedBook,
    String? removeBookPath,
    String? removeBookUid,
    String? directDirOverride,
  }) async {
    final bool hasTarget = directDirOverride != null ||
        BookStorageService.instance.isSafMode ||
        BookStorageService.instance.directDirectoryPath.isNotEmpty;
    if (!hasTarget) return null;

    try {
      final List<IndexedBook> currentDeleted = await getDeletedBooks();
      final Map<String, Map<String, dynamic>> byKey = {};

      String keyFor(String path, String fileName, {String bookUid = ''}) {
        final uid = bookUid.trim();
        if (uid.isNotEmpty) return 'uid:$uid';
        final fn = fileName.trim().toLowerCase();
        if (fn.isNotEmpty) return fn;
        return BookStorageService.normalizeIdentifier(path);
      }

      // Lazily load /Books/calibre_metadata.json only when an entry is missing bookUid
      // so legacy deleted-book records get backfilled automatically before keying.
      CalibreMetadataCatalog? calibreCatalog;
      bool calibreCatalogLoaded = false;

      Future<String> resolveBookUid(String currentUid, String fileName, String path) async {
        final trimmed = currentUid.trim();
        if (trimmed.isNotEmpty) return trimmed;
        if (!calibreCatalogLoaded) {
          calibreCatalogLoaded = true;
          try {
            final String? metaPath = await BookStorageService.instance.findBookByName(
              CalibreMetadataService.metadataFileName,
              suoraPolkuOverride: directDirOverride,
            );
            if (metaPath != null && metaPath.isNotEmpty) {
              final metaBytes = await BookStorageService.instance.readBytes(metaPath);
              if (metaBytes.isNotEmpty) {
                calibreCatalog = CalibreMetadataService.parseJson(
                  utf8.decode(metaBytes, allowMalformed: true),
                );
              }
            }
          } catch (_) {}
        }
        final lookupName = fileName.trim().isNotEmpty ? fileName.trim() : path;
        final match = calibreCatalog?.findForBook(lookupName);
        return match?.bookUid.trim() ?? '';
      }

      // 1. Load any existing entries from /Books/user_deleted_books.json so
      // books deleted via deleteSingleBook are preserved across updates.
      try {
        final String? existingPath = await BookStorageService.instance.findBookByName(
          userDeletedBooksFileName,
          suoraPolkuOverride: directDirOverride,
        );
        if (existingPath != null && existingPath.isNotEmpty) {
          final existingBytes = await BookStorageService.instance.readBytes(existingPath);
          if (existingBytes.isNotEmpty) {
            final decoded = jsonDecode(utf8.decode(existingBytes));
            if (decoded is Map<String, dynamic> && decoded['deletedBooks'] is List) {
              for (final item in decoded['deletedBooks'] as List) {
                if (item is Map<String, dynamic>) {
                  final path = item['path']?.toString() ?? '';
                  final fn = item['fileName']?.toString() ??
                      BookStorageService.extractFileName(path);
                  final uid = await resolveBookUid(
                    item['bookUid']?.toString() ?? '',
                    fn,
                    path,
                  );
                  if (path.isNotEmpty || fn.isNotEmpty || uid.isNotEmpty) {
                    final copy = Map<String, dynamic>.from(item);
                    if (uid.isNotEmpty) copy['bookUid'] = uid;
                    byKey[keyFor(path, fn, bookUid: uid)] = copy;
                  }
                }
              }
            }
          }
        }
      } catch (_) {}

      // 2. Overlay current index entries marked isDeletedByUser = true
      for (final book in currentDeleted) {
        final fn = BookStorageService.extractFileName(book.path);
        final uid = await resolveBookUid(book.bookUid, fn, book.path);
        final map = book.toJson()
          ..['fileName'] = fn
          ..['isDeletedByUser'] = true
          ..['deletedAtMs'] = book.deletedAtMs ?? DateTime.now().millisecondsSinceEpoch;
        if (uid.isNotEmpty) map['bookUid'] = uid;
        byKey[keyFor(book.path, fn, bookUid: uid)] = map;
      }

      // 3. Merge newly deleted book (e.g. from bookshelf deleteSingleBook)
      if (extraDeletedBook != null) {
        final fn = BookStorageService.extractFileName(extraDeletedBook.path);
        final uid = await resolveBookUid(extraDeletedBook.bookUid, fn, extraDeletedBook.path);
        final map = extraDeletedBook.toJson()
          ..['fileName'] = fn
          ..['isDeletedByUser'] = true
          ..['deletedAtMs'] =
              extraDeletedBook.deletedAtMs ?? DateTime.now().millisecondsSinceEpoch;
        if (uid.isNotEmpty) map['bookUid'] = uid;
        byKey[keyFor(extraDeletedBook.path, fn, bookUid: uid)] = map;
      }

      // 4. Remove permanently deleted metadata entry if requested
      if ((removeBookPath != null && removeBookPath.isNotEmpty) ||
          (removeBookUid != null && removeBookUid.trim().isNotEmpty)) {
        final fn = removeBookPath != null
            ? BookStorageService.extractFileName(removeBookPath)
            : '';
        final uid = removeBookUid?.trim() ?? '';
        if (uid.isNotEmpty) {
          byKey.remove('uid:$uid');
        }
        if (removeBookPath != null && removeBookPath.isNotEmpty) {
          byKey.remove(keyFor(removeBookPath, fn));
          byKey.removeWhere((_, entry) {
            final entryPath = entry['path']?.toString() ?? '';
            final entryFn = (entry['fileName']?.toString() ??
                    BookStorageService.extractFileName(entryPath))
                .trim()
                .toLowerCase();
            final entryUid = entry['bookUid']?.toString().trim() ?? '';
            return (uid.isNotEmpty && entryUid == uid) ||
                (fn.isNotEmpty && entryFn == fn.trim().toLowerCase()) ||
                (entryPath.isNotEmpty &&
                    BookStorageService.normalizeIdentifier(entryPath) ==
                        BookStorageService.normalizeIdentifier(removeBookPath));
          });
        }
      }

      final entries = byKey.values.toList()
        ..sort((a, b) => ((b['deletedAtMs'] as num?)?.toInt() ?? 0)
            .compareTo((a['deletedAtMs'] as num?)?.toInt() ?? 0));

      final payload = <String, dynamic>{
        'schemaVersion': 1,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'count': entries.length,
        'deletedBooks': entries,
      };
      final bytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)),
      );
      return await BookStorageService.instance.writeBytes(
        bytes,
        userDeletedBooksFileName,
        ylikirjoita: true,
        suoraPolkuOverride: directDirOverride,
      );
    } catch (e) {
      debugPrint('Failed to write $userDeletedBooksFileName: $e');
      return null;
    }
  }

  /// Deletes a single book file from disk/SAF while preserving its metadata record
  /// with `isDeletedByUser = true` so the book will not be loaded again as a new book.
  static Future<bool> markBookDeletedByUser(IndexedBook book) async {
    bool fileDeleted = false;
    try {
      fileDeleted = await BookStorageService.instance.deleteFile(book.path);
    } catch (e) {
      debugPrint('Error deleting duplicate book file: $e');
    }

    final canonical = BookStorageService.normalizeIdentifier(book.path);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final List<IndexedBook> current = await _readIndex();
    final idx = current.indexWhere(
      (k) =>
          k.path == book.path ||
          BookStorageService.normalizeIdentifier(k.path) == canonical,
    );
    if (idx != -1) {
      current[idx].isDeletedByUser = true;
      current[idx].deletedAtMs = nowMs;
    } else {
      book.isDeletedByUser = true;
      book.deletedAtMs = nowMs;
      current.add(book);
    }
    await _saveIndex(current);

    final activeBooks = _sortBooks(current.where((k) => !k.isDeletedByUser));
    _emitScanEvent(BookScanEvent(
      books: List.unmodifiable(activeBooks),
      current: activeBooks.length,
      total: activeBooks.length,
      currentBookName: '',
      statusText: 'Kirja merkitty poistetuksi',
      isScanning: false,
    ));
    await exportUserDeletedBooksJson();
    return fileDeleted;
  }

  /// Returns all books marked as deleted by the user (newest deleted first).
  /// Saves the original filename, source directory, and full source path/URI
  /// for manually imported books into `kirja_indeksi.json` (matched by lowercased target filename).
  static Future<List<IndexedBook>> saveImportOrigins(
    Map<String, ({String originalName, String sourceDir, String sourceUrl})> originsByTargetFileName,
  ) async {
    final List<IndexedBook> current = await _readIndex();
    if (originsByTargetFileName.isEmpty) {
      return current.where((k) => !k.isDeletedByUser).toList();
    }
    bool changed = false;
    for (final book in current) {
      final fnLower = BookStorageService.extractFileName(book.path).toLowerCase();
      final origin = originsByTargetFileName[fnLower];
      if (origin != null) {
        if (book.importedOriginalName != origin.originalName ||
            book.importedFromDir != origin.sourceDir ||
            book.importedSourceUrl != origin.sourceUrl) {
          book.importedOriginalName = origin.originalName;
          book.importedFromDir = origin.sourceDir;
          book.importedSourceUrl = origin.sourceUrl;
          changed = true;
        }
      }
    }
    if (changed) {
      await _saveIndex(current);
    }
    return current.where((k) => !k.isDeletedByUser).toList();
  }

  static Future<List<IndexedBook>> getDeletedBooks() async {
    final current = await _readIndex();
    final deleted = current.where((k) => k.isDeletedByUser).toList();
    deleted.sort((a, b) => (b.deletedAtMs ?? 0).compareTo(a.deletedAtMs ?? 0));
    return deleted;
  }

  /// Permanently removes a user-deleted book's metadata record from the index
  /// so that the book can be loaded/imported again as a new book.
  static Future<void> permanentlyDeleteMetadata(String bookPath) async {
    final canonical = BookStorageService.normalizeIdentifier(bookPath);
    final List<IndexedBook> current = await _readIndex();
    final targetIdx = current.indexWhere(
      (k) =>
          k.path == bookPath ||
          BookStorageService.normalizeIdentifier(k.path) == canonical,
    );
    if (targetIdx != -1) {
      final target = current[targetIdx];
      try {
        final thumbPath = await target.getFullThumbnailPath();
        if (thumbPath.isNotEmpty) {
          final thumbFile = File(thumbPath);
          if (await thumbFile.exists()) {
            await thumbFile.delete();
          }
          _existingThumbnailFiles.remove(p.basename(thumbPath));
        }
      } catch (_) {}
      current.removeAt(targetIdx);
      await _saveIndex(current);
      await exportUserDeletedBooksJson(
        removeBookPath: bookPath,
        removeBookUid: target.bookUid,
      );
    }
  }

  /// Deletes a single book from disk (direct access or SAF), its cover image, and its index entry.
  static Future<bool> deleteSingleBook(IndexedBook kirja) async {
    bool fileDeleted = false;
    try {
      fileDeleted = await BookStorageService.instance.deleteFile(kirja.path);
    } catch (e) {
      debugPrint('Error deleting book file: $e');
    }

    // Delete cover image
    try {
      final thumbPath = await kirja.getFullThumbnailPath();
      if (thumbPath.isNotEmpty) {
        final thumbFile = File(thumbPath);
        if (await thumbFile.exists()) {
          await thumbFile.delete();
        }
        _existingThumbnailFiles.remove(p.basename(thumbPath));
      }
    } catch (_) {}

    // Remove from index metadata
    try {
      List<IndexedBook> current = await _readIndex();
      current.removeWhere((k) => k.path == kirja.path);
      await _saveIndex(current);
    } catch (_) {}

    // Update /Books/user_deleted_books.json with the deleted book's metadata
    kirja.isDeletedByUser = true;
    kirja.deletedAtMs = DateTime.now().millisecondsSinceEpoch;
    await exportUserDeletedBooksJson(extraDeletedBook: kirja);

    return fileDeleted;
  }

  /// Fetches books and synchronizes files on disk (/Books) with the metadata index.
  /// If a book file is found without metadata, creates metadata and updates the index automatically.
  static Future<List<IndexedBook>> synkronoiKirjahakemisto(
    String kirjakansioPolku, {
    void Function(int current, int total, String bookName, String phase)? onProgress,
  }) async {
    final int myEpoch = ++_scanEpoch;
    await ScreenWakeHelper.setKeepScreenOn(true);
    try {
      Directory? dir;
      if (!BookStorageService.instance.isSafMode) {
        dir = Directory(kirjakansioPolku);
        if (!await dir.exists()) {
          try {
            await dir.create(recursive: true);
          } catch (_) {}
        }
        if (!await dir.exists() && Platform.isAndroid) {
          final alt = Directory('/sdcard/Books');
          if (await alt.exists()) {
            dir = alt;
          }
        }
      }

      // 0. Automatically convert .mobi/.prc files copied directly into /Books to EPUB
      await _convertMobiFilesToEpubInBackground(dir);
      if (_scanEpoch != myEpoch) return await _readIndex();

      final List<IndexedBook> index = await _readIndex();

      // 1. Read files from the book directory (SAF or direct access in an isolate)
      final List<_DiscoveredBookFile> filesOnDisk =
          await _listBookFilesHybrid(dir?.path ?? kirjakansioPolku, '');
      if (_scanEpoch != myEpoch) return await _readIndex();

      final List<IndexedBook> deletedEntries =
          index.where((k) => k.isDeletedByUser).toList();
      final List<IndexedBook> activeIndex =
          index.where((k) => !k.isDeletedByUser).toList();
      final Set<String> deletedIds = {
        for (final d in deletedEntries) BookStorageService.normalizeIdentifier(d.path),
      };
      final Set<String> deletedNames = {
        for (final d in deletedEntries)
          BookStorageService.extractFileName(d.path).toLowerCase(),
      };

      // If /Books contains no active books, clear active index while keeping deleted records
      if (filesOnDisk.isEmpty) {
        if (activeIndex.isNotEmpty) {
          await _saveIndex(deletedEntries);
        }
        _emitScanEvent(const BookScanEvent(
          books: [],
          current: 0,
          total: 0,
          currentBookName: '',
          statusText: 'Kirjasto tyhjä',
          isScanning: false,
        ));
        return [];
      }

      final Map<String, int> diskModifiedTimes = {
        for (final f in filesOnDisk)
          if (!deletedIds.contains(BookStorageService.normalizeIdentifier(f.path)) &&
              !deletedNames.contains(BookStorageService.extractFileName(f.path).toLowerCase()))
            f.path: f.modifiedTime,
      };
      final Set<String> indexedPaths = activeIndex.map((k) => k.path).toSet();
      final Set<String> diskPaths = diskModifiedTimes.keys.toSet();

      // 2. Compare lists: are there new books without metadata or removed files?
      final bool hasNewBooks = diskPaths.any((path) => !indexedPaths.contains(path));
      final bool hasRemovedBooks = indexedPaths.any((path) => !diskPaths.contains(path));

      // 3. Have any files been modified? (Books edited by the user are not treated as changed)
      bool hasModifiedBooks = false;
      for (final book in activeIndex) {
        if (book.hasCustomMetadata) continue;
        final int? mtime = diskModifiedTimes[book.path];
        if (mtime != null && mtime > book.fileModifiedTimestamp) {
          hasModifiedBooks = true;
          break;
        }
      }

      // 4. Has /Books/calibre_metadata.json appeared, changed, or been removed?
      final bool hasCalibreChanged =
          await _hasCalibreMetadataChanged(dir?.path ?? kirjakansioPolku);
      if (_scanEpoch != myEpoch) {
        return (await _readIndex()).where((k) => !k.isDeletedByUser).toList();
      }

      // If new files, removed files, modifications, or an updated calibre_metadata.json
      // are detected, create/update metadata
      if (hasNewBooks || hasRemovedBooks || hasModifiedBooks || hasCalibreChanged || activeIndex.isEmpty) {
        return await odotaUudelleenSkannaus(
          kirjakansioPolku,
          pakotaUudelleenSkannaus: false,
          onProgress: onProgress,
        );
      }

      final sorted = _sortBooks(activeIndex);
      _emitScanEvent(BookScanEvent(
        books: List.unmodifiable(sorted),
        current: sorted.length,
        total: sorted.length,
        currentBookName: '',
        statusText: 'Kirjasto ajan tasalla',
        isScanning: false,
      ));

      return sorted;
    } finally {
      await ScreenWakeHelper.setKeepScreenOn(false);
    }
  }

  static Future<List<IndexedBook>> haeKirjat(String kirjakansioPolku) async {
    return await synkronoiKirjahakemisto(kirjakansioPolku);
  }

  static Future<void> saveIndex(List<IndexedBook> kirjat) => _saveIndex(kirjat);

  static Future<void> updatePageCount(String tiedostoPolku, int yhteensaSivuja) async {
    await updateReadingProgress(tiedostoPolku, yhteensaSivuja: yhteensaSivuja);
  }

  /// Updates the book's total page count and/or cumulative reading progress ratio
  /// (0.0 .. 1.0) calculated from the start of the book in the index.
  static Future<void> updateReadingProgress(
    String tiedostoPolku, {
    int? yhteensaSivuja,
    double? edistymisSuhde,
  }) async {
    if ((yhteensaSivuja == null || yhteensaSivuja <= 0) && edistymisSuhde == null) return;
    final currentBooks = await _readIndex();
    final canonical = BookStorageService.normalizeIdentifier(tiedostoPolku);
    final idx = currentBooks.indexWhere(
      (k) => k.path == tiedostoPolku || BookStorageService.normalizeIdentifier(k.path) == canonical,
    );
    if (idx == -1) return;

    bool changed = false;
    if (yhteensaSivuja != null &&
        yhteensaSivuja > 0 &&
        currentBooks[idx].totalPages != yhteensaSivuja) {
      currentBooks[idx].totalPages = yhteensaSivuja;
      changed = true;
    }
    if (edistymisSuhde != null) {
      final clamped = edistymisSuhde.clamp(0.0, 1.0);
      if ((currentBooks[idx].readProgressRatio - clamped).abs() > 0.0005) {
        currentBooks[idx].readProgressRatio = clamped;
        changed = true;
      }
      if (clamped >= 0.995 && !currentBooks[idx].isFinished) {
        currentBooks[idx].isFinished = true;
        changed = true;
      }
    }
    if (changed) {
      await _saveIndex(currentBooks);
    }
  }

  static Future<void> updateReadingStatus(String tiedostoPolku, int sivu, {double scrollRatio = 0.0}) async {
    List<IndexedBook> currentBooks = await _readIndex();
    int index = currentBooks.indexWhere((k) => k.path == tiedostoPolku);

    if (index != -1) {
      currentBooks[index].lastReadPage = sivu;
      currentBooks[index].lastReadScrollRatio = scrollRatio;
      currentBooks[index].lastReadTimestamp = DateTime.now().millisecondsSinceEpoch;
      if (currentBooks[index].totalPages > 0 &&
          sivu >= currentBooks[index].totalPages) {
        currentBooks[index].isFinished = true;
      }
      await _saveIndex(currentBooks);
    }
  }

  static Future<void> updateBookMetadata(IndexedBook paivitettyKirja) async {
    List<IndexedBook> currentBooks = await _readIndex();
    int index = currentBooks.indexWhere((k) => k.path == paivitettyKirja.path);

    if (index != -1) {
      paivitettyKirja.hasCustomMetadata = true;
      paivitettyKirja.metadataSource = 'custom';
      final int mtime = await BookStorageService.instance.getModifiedTime(paivitettyKirja.path);
      if (mtime > 0) {
        paivitettyKirja.fileModifiedTimestamp = mtime;
      }
      currentBooks[index] = paivitettyKirja;
      await _saveIndex(currentBooks);
    }
  }

  /// Updates the book title (metadata title) and saves it.
  static Future<bool> updateBookTitle(String tiedostoPolku, String uusiOtsikko) async {
    final cleanTitle = uusiOtsikko.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleanTitle.isEmpty) return false;

    List<IndexedBook> currentBooks = await _readIndex();
    int index = currentBooks.indexWhere((k) => k.path == tiedostoPolku);

    if (index != -1) {
      final book = currentBooks[index];
      book.title = cleanTitle;
      book.hasCustomMetadata = true;
      book.metadataSource = 'custom';
      final int mtime = await BookStorageService.instance.getModifiedTime(book.path);
      if (mtime > 0) {
        book.fileModifiedTimestamp = mtime;
      }
      await _saveIndex(currentBooks);
      return true;
    }
    return false;
  }

  static Future<bool> _hasCalibreMetadataChanged(String bookFolderPath) async {
    try {
      final storage = BookStorageService.instance;
      final String? calibreLoc = await storage.findBookByName(
        CalibreMetadataService.metadataFileName,
        suoraPolkuOverride: bookFolderPath,
      );
      final int currentCalibreMtime =
          calibreLoc != null ? await storage.getModifiedTime(calibreLoc) : 0;
      final prefs = await SharedPreferences.getInstance();
      final int previousCalibreMtime = prefs.getInt(_prefCalibreMetadataMtime) ?? -1;
      return currentCalibreMtime != previousCalibreMtime;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> checkForChangesInBackground(String kirjakansioPolku, List<IndexedBook> nykyinenIndeksi) async {
    final filesDir = await getAppFilesDirectory();
    final String thumbsPath = p.join(filesDir.path, 'thumbnails');

    // 0. Check if /Books/calibre_metadata.json has appeared, changed, or been removed
    if (await _hasCalibreMetadataChanged(kirjakansioPolku)) {
      return true;
    }

    final List<_DiscoveredBookFile> filesOnDisk =
        await _listBookFilesHybrid(kirjakansioPolku, thumbsPath);

    // 1. File count has changed
    if (filesOnDisk.length != nykyinenIndeksi.length) return true;

    final Map<String, _DiscoveredBookFile> diskMap = {
      for (final f in filesOnDisk) f.path: f,
    };

    // 2. Check if files were modified or if a thumbnail was deleted
    for (final book in nykyinenIndeksi) {
      final diskFile = diskMap[book.path];
      if (diskFile == null) return true; // File missing

      if (diskFile.modifiedTime > book.fileModifiedTimestamp) return true;

      if (book.thumbnailPath.isNotEmpty && !diskFile.coverExists) return true;
    }

    return false;
  }

  static String? _cleanPdfString(String? raw) {
    if (raw == null) return null;
    return TextEncodingHelper.decodePdfString(raw);
  }

  /// Extracts a key's value from PDF dictionary content, respecting balanced parentheses and hex strings.
  static String? _extractPdfDictEntry(String content, String key) {
    final keyPattern = RegExp('/$key(?=[\\s(/<])');
    final matches = keyPattern.allMatches(content);
    if (matches.isEmpty) return null;

    for (final match in matches) {
      int idx = match.end;
      while (idx < content.length &&
          (content[idx] == ' ' ||
           content[idx] == '\t' ||
           content[idx] == '\r' ||
           content[idx] == '\n')) {
        idx++;
      }
      if (idx >= content.length) continue;

      if (content[idx] == '(') {
        // Read string literal (...) handling balanced and escaped parentheses
        int depth = 0;
        bool escaped = false;
        final int start = idx + 1;
        for (int i = idx; i < content.length; i++) {
          final c = content[i];
          if (escaped) {
            escaped = false;
            continue;
          }
          if (c == '\\') {
            escaped = true;
            continue;
          }
          if (c == '(') {
            depth++;
          } else if (c == ')') {
            depth--;
            if (depth == 0) {
              final raw = content.substring(start, i);
              final cleaned = _cleanPdfString(raw);
              if (cleaned != null && cleaned.trim().isNotEmpty) {
                return cleaned.trim();
              }
              break;
            }
          }
        }
      } else if (content[idx] == '<' && idx + 1 < content.length && content[idx + 1] != '<') {
        // Hexadecimal string <...>
        final end = content.indexOf('>', idx);
        if (end != -1) {
          final raw = content.substring(idx, end + 1);
          final cleaned = _cleanPdfString(raw);
          if (cleaned != null && cleaned.trim().isNotEmpty) {
            return cleaned.trim();
          }
        }
      }
    }
    return null;
  }

  /// Filters and cleans a title extracted from PDF metadata.
  /// Rejects generic junk titles (Untitled, Document1, Chapter 1, Cover, etc.)
  /// so a clean filename is not overwritten by poor metadata.
  static String? _cleanPdfTitle(String? rawTitle, String fileName) {
    if (rawTitle == null) return null;
    String title = TextEncodingHelper.fixEncodingErrors(rawTitle).trim();
    if (title.isEmpty) return null;

    // 1. Strip "Microsoft Word - " prefix
    if (title.toLowerCase().startsWith('microsoft word - ')) {
      title = title.substring(17).trim();
    }
    // Strip LibreOffice / OpenOffice prefixes
    if (title.toLowerCase().startsWith('libreoffice ') || title.toLowerCase().startsWith('openoffice ')) {
      title = title.replaceFirst(RegExp(r'^(?:libreoffice|openoffice)\s+[\d.]*\s*[-–—:]*\s*', caseSensitive: false), '').trim();
    }

    // 2. Strip trailing file extension if present
    title = title.replaceFirst(RegExp(r'\.(?:pdf|docx?|odt|rtf|epub|txt)$', caseSensitive: false), '').trim();

    // 3. Strip directory path if the title was a file path
    if (title.contains('/') || title.contains(r'\')) {
      title = p.basenameWithoutExtension(title).trim();
    }

    // 4. Strip surrounding quotes or parentheses
    if ((title.startsWith('"') && title.endsWith('"')) ||
        (title.startsWith("'") && title.endsWith("'")) ||
        (title.startsWith('(') && title.endsWith(')'))) {
      if (title.length >= 2) {
        title = title.substring(1, title.length - 1).trim();
      }
    }

    if (title.isEmpty) return null;

    // 5. Check for junk titles (digits only or punctuation only)
    if (RegExp(r'^\d+$').hasMatch(title) || RegExp(r'^[^a-zA-Z0-9äöåÄÖÅ]+$').hasMatch(title)) {
      return null;
    }

    final lower = title.toLowerCase();

    // Known generic junk titles
    const junkTitles = {
      'untitled',
      'nimetön',
      'ei nimeä',
      'no title',
      'unknown',
      'tuntematon',
      'adobe pdf',
      'pdf document',
      'portable document format',
      'scan',
      'scanner',
      'scanned',
      'skannaus',
      'skannattu',
      'skannattu asiakirja',
      'document',
      'asiakirja',
      'uusi asiakirja',
      'print',
      'tuloste',
      'tulostus',
      'output',
      'temp',
      'temporary',
      'merged',
      'yhdistetty',
      'cover',
      'kansi',
      'etukansi',
      'takakansi',
      'contents',
      'table of contents',
      'sisällys',
      'sisällysluettelo',
      'chapter',
      'luku',
      'osa',
      'introduction',
      'johdanto',
      'alkusanat',
      'preface',
      'foreword',
      'index',
      'hakemisto',
      'appendix',
      'liite',
      'pdf',
      'test',
    };

    if (junkTitles.contains(lower)) return null;

    // Check numbered junk titles (e.g. "Document1", "Chapter 1", "Luku 1", "Slide 1")
    if (RegExp(r'^(?:document|doc|asiakirja|slide|dia|page|sivu|chapter|luku|osa)\s*\d+$', caseSensitive: false).hasMatch(title)) {
      return null;
    }

    return title;
  }

  /// Filters out generic authors (e.g. "Administrator", "User", "Scanner").
  static String? _cleanPdfAuthor(String? rawAuthor) {
    if (rawAuthor == null) return null;
    final author = TextEncodingHelper.fixEncodingErrors(rawAuthor).trim();
    if (author.isEmpty) return null;

    final lower = author.toLowerCase();
    const junkAuthors = {
      'administrator',
      'admin',
      'user',
      'kayttaja',
      'käyttäjä',
      'owner',
      'scanner',
      'hp scanner',
      'epson scanner',
      'canon',
      'unknown',
      'tuntematon',
      'root',
    };
    if (junkAuthors.contains(lower)) return null;
    return author;
  }

  /// Reads only the book's metadata title for fast duplicate checking during import.
  /// Returns null if no reliable metadata title can be extracted.
  static Future<String?> extractTitleForImport(File file) async {
    try {
      final path = file.path;
      final fileName = p.basename(path);
      final ext = p.extension(fileName).toLowerCase();

      if (ext == '.pdf') {
        final meta = _extractPdfMetadata(file, fileName: fileName);
        final title = (meta['title'] as String?)?.trim();
        if (title != null && title.isNotEmpty) {
          return TextEncodingHelper.fixEncodingErrors(title);
        }
        return null;
      }

      if (ext == '.mobi' || ext == '.prc') {
        final meta = await MobiToEpubConverter.readMetadata(file);
        final title = meta.title.trim();
        if (title.isNotEmpty) {
          return TextEncodingHelper.fixEncodingErrors(title);
        }
        return null;
      }

      if (ext == '.epub') {
        final bytes = await file.readAsBytes();
        final epubRef = await EpubReader.openBook(bytes);
        final title = epubRef.title?.trim();
        if (title != null && title.isNotEmpty) {
          return TextEncodingHelper.fixEncodingErrors(title);
        }
        return null;
      }
    } catch (e) {
      debugPrint('Could not read metadata title for import (${file.path}): $e');
    }
    return null;
  }

  static Map<String, dynamic> _extractPdfMetadata(File file, {String fileName = ''}) {
    try {
      final length = file.lengthSync();
      final headerLength = length < 131072 ? length : 131072;
      final raf = file.openSync(mode: FileMode.read);
      final headerBytes = raf.readSync(headerLength);
      List<int> tailBytes = [];
      if (length > 131072) {
        final tailStart = length > 262144 ? length - 131072 : headerLength;
        raf.setPositionSync(tailStart);
        tailBytes = raf.readSync(length - tailStart);
      }

      // 1. Read XMP metadata packet (if present, always standard UTF-8)
      String? xmpTitle;
      String? xmpAuthor;
      String? xmpPublisher;
      try {
        final allBytes = [...headerBytes, ...tailBytes];
        final xmpSample = utf8.decode(allBytes, allowMalformed: true);
        if (xmpSample.contains('<x:xmpmeta') || xmpSample.contains('<?xpacket')) {
          // dc:title
          final xTitleLi = RegExp(r'<dc:title[^>]*>[\s\S]*?<rdf:li[^>]*>([\s\S]*?)</rdf:li>', caseSensitive: false).firstMatch(xmpSample);
          String? rawXmpTitle = xTitleLi?.group(1);
          if (rawXmpTitle == null) {
            final xTitleSimple = RegExp(r'<dc:title[^>]*>([\s\S]*?)</dc:title>', caseSensitive: false).firstMatch(xmpSample);
            rawXmpTitle = xTitleSimple?.group(1);
          }
          if (rawXmpTitle == null) {
            final pdfTitle = RegExp(r'<pdf:Title[^>]*>([\s\S]*?)</pdf:Title>', caseSensitive: false).firstMatch(xmpSample);
            rawXmpTitle = pdfTitle?.group(1);
          }
          if (rawXmpTitle != null) {
            final cleaned = rawXmpTitle.replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '').trim();
            xmpTitle = _cleanPdfTitle(cleaned, fileName);
          }

          // dc:creator / author
          final xAuthLi = RegExp(r'<dc:creator[^>]*>[\s\S]*?<rdf:li[^>]*>([\s\S]*?)</rdf:li>', caseSensitive: false).firstMatch(xmpSample);
          String? rawXmpAuth = xAuthLi?.group(1);
          if (rawXmpAuth == null) {
            final xAuthSimple = RegExp(r'<dc:creator[^>]*>([\s\S]*?)</dc:creator>', caseSensitive: false).firstMatch(xmpSample);
            rawXmpAuth = xAuthSimple?.group(1);
          }
          if (rawXmpAuth != null) {
            final cleaned = rawXmpAuth.replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '').trim();
            xmpAuthor = _cleanPdfAuthor(cleaned);
          }

          // dc:publisher
          final xPubLi = RegExp(r'<dc:publisher[^>]*>[\s\S]*?<rdf:li[^>]*>([\s\S]*?)</rdf:li>', caseSensitive: false).firstMatch(xmpSample);
          String? rawXmpPub = xPubLi?.group(1);
          if (rawXmpPub == null) {
            final xPubSimple = RegExp(r'<dc:publisher[^>]*>([\s\S]*?)</dc:publisher>', caseSensitive: false).firstMatch(xmpSample);
            rawXmpPub = xPubSimple?.group(1);
          }
          if (rawXmpPub != null) {
            xmpPublisher = TextEncodingHelper.fixEncodingErrors(rawXmpPub.replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '').trim());
          }
        }
      } catch (_) {}

      // 2. Read PDF Info Dictionary (/Title, /Author, etc.)
      String sample = latin1.decode(headerBytes, allowInvalid: true) +
          (tailBytes.isNotEmpty ? latin1.decode(tailBytes, allowInvalid: true) : '');

      // Look up Info object: /Info X 0 R
      String? infoDictContent;
      final infoRefMatch = RegExp(r'/Info\s+(\d+)\s+(\d+)\s+R').firstMatch(sample);
      if (infoRefMatch != null) {
        final objNum = infoRefMatch.group(1)!;
        final objGen = infoRefMatch.group(2)!;
        final objPattern = RegExp('$objNum\\s+$objGen\\s+obj\\s*<<([\\s\\S]*?)>>\\s*(?:endobj|stream)');
        var objMatch = objPattern.firstMatch(sample);

        // If the Info object was not in the head or tail chunk of a larger file,
        // look it up via the xref table or read the object offset directly
        if (objMatch == null && length > 262144) {
          try {
            final startXrefMatch = RegExp(r'startxref\s+(\d+)\s+%%EOF').firstMatch(sample);
            if (startXrefMatch != null) {
              final xrefOffset = int.tryParse(startXrefMatch.group(1)!);
              final targetObjIndex = int.tryParse(objNum);
              if (xrefOffset != null && targetObjIndex != null && xrefOffset < length) {
                raf.setPositionSync(xrefOffset);
                final xrefBytes = raf.readSync(4096);
                final xrefSample = latin1.decode(xrefBytes, allowInvalid: true);
                final xrefLinePattern = RegExp(r'(\d{10})\s+(\d{5})\s+[nf]');
                final matches = xrefLinePattern.allMatches(xrefSample).toList();
                if (matches.length > targetObjIndex) {
                  final targetOffset = int.tryParse(matches[targetObjIndex].group(1)!);
                  if (targetOffset != null && targetOffset > 0 && targetOffset < length) {
                    raf.setPositionSync(targetOffset);
                    final objBytes = raf.readSync(4096);
                    final objStr = latin1.decode(objBytes, allowInvalid: true);
                    final directMatch = RegExp(r'<<([\s\S]*?)>>').firstMatch(objStr);
                    if (directMatch != null) {
                      infoDictContent = directMatch.group(1);
                    }
                  }
                }
              }
            }
          } catch (_) {}
        } else if (objMatch != null) {
          infoDictContent = objMatch.group(1);
        }
      }

      // If no specific Info dictionary was found, search for /Info << ... >> directly
      if (infoDictContent == null) {
        final directInfoMatch = RegExp(r'/Info\s*<<([\s\S]*?)>>').firstMatch(sample);
        if (directInfoMatch != null) {
          infoDictContent = directInfoMatch.group(1);
        }
      }

      raf.closeSync();

      // Extract values: prefer the Info dictionary
      String? title;
      String? author;
      String? publisher;
      String? dateText;
      int year = 0;
      List<String> tags = [];

      if (infoDictContent != null) {
        final rawTitle = _extractPdfDictEntry(infoDictContent, 'Title');
        title = _cleanPdfTitle(rawTitle, fileName);

        final rawAuthor = _extractPdfDictEntry(infoDictContent, 'Author');
        author = _cleanPdfAuthor(rawAuthor);

        publisher = _extractPdfDictEntry(infoDictContent, 'Producer') ??
            _extractPdfDictEntry(infoDictContent, 'Creator');

        final creationDate = _extractPdfDictEntry(infoDictContent, 'CreationDate');
        if (creationDate != null) {
          final ym = RegExp(r'D:(\d{4})').firstMatch(creationDate);
          if (ym != null) {
            year = int.tryParse(ym.group(1)!) ?? 0;
            dateText = year > 0 ? year.toString() : null;
          }
        }

        final kw = _extractPdfDictEntry(infoDictContent, 'Keywords');
        if (kw != null && kw.isNotEmpty) {
          tags = kw.split(RegExp(r'[,;]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        }
      }

      // If the Info dictionary had no title, try the XMP title
      if (title == null || title.isEmpty) {
        title = xmpTitle;
      }

      // If still no title, scan dictionaries that are NOT bookmarks (no /Parent or /Dest)
      if (title == null || title.isEmpty) {
        final allDicts = RegExp(r'<<([\s\S]*?)>>').allMatches(sample);
        for (final dMatch in allDicts) {
          final dictStr = dMatch.group(1)!;
          // Skip outline and link dictionaries
          if (dictStr.contains('/Parent') ||
              dictStr.contains('/Dest') ||
              dictStr.contains('/Next') ||
              dictStr.contains('/Prev') ||
              dictStr.contains('/A ') ||
              dictStr.contains('/Type /Annot')) {
            continue;
          }
          if (dictStr.contains('/Title')) {
            final candidateTitle = _extractPdfDictEntry(dictStr, 'Title');
            final cleaned = _cleanPdfTitle(candidateTitle, fileName);
            if (cleaned != null && cleaned.isNotEmpty) {
              title = cleaned;
              break;
            }
          }
        }
      }

      if (author == null || author.isEmpty) author = xmpAuthor;
      if (publisher == null || publisher.isEmpty) publisher = xmpPublisher;

      return {
        if (title != null && title.isNotEmpty) 'title': title,
        if (author != null && author.isNotEmpty) 'author': author,
        if (publisher != null && publisher.isNotEmpty) 'publisher': publisher,
        if (dateText != null && dateText.isNotEmpty) 'publishDateText': dateText,
        if (year > 0) 'publishYear': year,
        if (tags.isNotEmpty) 'tags': tags,
      };
    } catch (_) {
      return {};
    }
  }

  /// Combines any existing index reading data with the saved SharedPreferences reading position.
  /// Ensures reading data is automatically restored to the bookshelf even after
  /// /Books or kirja_indeksi.json has been cleared and books are re-imported.
  static ({int page, double scrollRatio, int timestamp}) restoreReadingData(
    String bookPath,
    IndexedBook? vanhaKirja,
    SharedPreferences? prefs,
  ) {
    int lastReadPage = vanhaKirja?.lastReadPage ?? 1;
    double lastReadScrollRatio = vanhaKirja?.lastReadScrollRatio ?? 0.0;
    int lastReadTimestamp = vanhaKirja?.lastReadTimestamp ?? 0;

    if (prefs != null) {
      final savedPos = ReadingPositionService.getSavedPositionSync(
        bookPath,
        prefs,
      );
      if (savedPos != null) {
        final bool usePrefs = vanhaKirja == null ||
            savedPos.timestamp > lastReadTimestamp ||
            (lastReadTimestamp == 0 &&
                (savedPos.timestamp > 0 ||
                    savedPos.pageNumber > 1 ||
                    savedPos.scrollOffsetRatio > 0.0));
        if (usePrefs) {
          lastReadPage = savedPos.pageNumber;
          lastReadScrollRatio = savedPos.scrollOffsetRatio;
          lastReadTimestamp = savedPos.timestamp > 0
              ? savedPos.timestamp
              : (lastReadTimestamp > 0 ? lastReadTimestamp : 1);
        }
      }
    }

    return (
      page: lastReadPage,
      scrollRatio: lastReadScrollRatio,
      timestamp: lastReadTimestamp,
    );
  }

  static Future<IndexedBook> _scanSingleBook(
    _BookScanCandidate candidate, {
    required bool forceRescan,
    SharedPreferences? prefs,
  }) async {
    final String entityPath = candidate.file.path;
    final String fileName = p.basenameWithoutExtension(candidate.displayName);
    final IndexedBook? existingBook = candidate.existingBook;
    final File coverFile = File(candidate.coverPath);

    // In SAF mode, prepare a local cached file for reading
    final String localReadPath = entityPath.startsWith('content://')
        ? await BookStorageService.instance.prepareReadableFile(
            entityPath,
            tiedostonimi: candidate.displayName,
            muokkausaika: candidate.modifiedTime,
          )
        : entityPath;

    final bool keepOldMeta =
        (!forceRescan || !candidate.shouldReadMetadata) && existingBook != null;
    String bookTitle =
        (keepOldMeta && existingBook.title.isNotEmpty)
            ? existingBook.title
            : fileName;
    String author = keepOldMeta ? existingBook.author : 'Tuntematon';
    String publisher = keepOldMeta ? existingBook.publisher : 'Tuntematon';
    String publishDateText = keepOldMeta ? existingBook.publishDateText : 'Tuntematon';
    int publishYear = keepOldMeta ? existingBook.publishYear : 0;
    List<String> tags = keepOldMeta ? List<String>.from(existingBook.tags) : [];
    String series = keepOldMeta ? existingBook.series : '';
    String seriesNumber = keepOldMeta ? existingBook.seriesNumber : '';
    final int importTime =
        existingBook?.fileAddedTimestamp != null && existingBook!.fileAddedTimestamp > 0
            ? existingBook.fileAddedTimestamp
            : candidate.modifiedTime;

    if (candidate.ext == '.pdf') {
      if (candidate.shouldUpdateCover) {
        try {
          final document = await PdfDocument.openFile(localReadPath);
          try {
            if (document.pages.isNotEmpty) {
              final page = document.pages[0];
              const int targetWidth = 300;
              final int targetHeight = page.width > 0
                  ? (targetWidth * (page.height / page.width)).round().clamp(100, 800)
                  : 420;
              final pageImage = await page.render(
                width: targetWidth,
                height: targetHeight,
              );
              if (pageImage != null) {
                final Uint8List bgraPixels;
                final int w;
                final int h;
                try {
                  bgraPixels = Uint8List.fromList(pageImage.pixels);
                  w = pageImage.width;
                  h = pageImage.height;
                } finally {
                  pageImage.dispose();
                }

                // Encode PDF cover image to PNG in a background isolate (no main-thread ui.Image lock)
                final String targetCoverPath = candidate.coverPath;
                await Isolate.run(() {
                  final image = img.Image.fromBytes(
                    width: w,
                    height: h,
                    bytes: bgraPixels.buffer,
                    numChannels: 4,
                    order: img.ChannelOrder.bgra,
                  );
                  final pngBytes = Uint8List.fromList(img.encodePng(image));
                  File(targetCoverPath).writeAsBytesSync(pngBytes);
                });
                IndexedBookScanner._existingThumbnailFiles.add(candidate.coverFileName);
                await FileImage(coverFile).evict();
              }
            }
          } finally {
            await document.dispose();
          }
        } catch (_) {
          if (coverFile.existsSync()) coverFile.deleteSync();
          IndexedBookScanner._existingThumbnailFiles.remove(candidate.coverFileName);
        }
      }

      // Extract PDF metadata in a background isolate
      if (candidate.shouldReadMetadata) {
        final meta = await Isolate.run(() => _extractPdfMetadata(File(localReadPath), fileName: fileName));
        if (meta['title'] != null &&
            (bookTitle == fileName ||
                bookTitle.isEmpty ||
                forceRescan)) {
          bookTitle = meta['title'];
        }
        if (meta['author'] != null &&
            (author == 'Tuntematon' || forceRescan)) {
          author = meta['author'];
        }
        if (meta['publisher'] != null &&
            (publisher == 'Tuntematon' || forceRescan)) {
          publisher = meta['publisher'];
        }
        if (meta['publishDateText'] != null &&
            (publishDateText == 'Tuntematon' || forceRescan)) {
          publishDateText = meta['publishDateText'];
        }
        if (meta['publishYear'] != null &&
            (publishYear == 0 || forceRescan)) {
          publishYear = meta['publishYear'];
        }
        if (meta['tags'] != null && (tags.isEmpty || forceRescan)) {
          tags = List<String>.from(meta['tags']);
        }
      }
    } else if (candidate.ext == '.epub') {
      try {
        final request = _EpubScanRequest(
          filePath: localReadPath,
          coverPath: candidate.coverPath,
          shouldUpdateCover: candidate.shouldUpdateCover,
          shouldReadMetadata: candidate.shouldReadMetadata,
          fileName: fileName,
          currentTitle: bookTitle,
          currentAuthor: author,
          currentPublisher: publisher,
          currentPublishDateText: publishDateText,
          currentPublishYear: publishYear,
          currentTags: tags,
          currentSeries: series,
          currentSeriesNumber: seriesNumber,
          forceRescan: forceRescan,
        );
        final meta = await Isolate.run(() => _scanEpubInIsolate(request));
        if (meta.coverSaved) {
          IndexedBookScanner._existingThumbnailFiles.add(candidate.coverFileName);
          if (candidate.shouldUpdateCover) {
            await FileImage(coverFile).evict();
          }
        }
        bookTitle = meta.title;
        author = meta.author;
        publisher = meta.publisher;
        publishDateText = meta.publishDateText;
        publishYear = meta.publishYear;
        tags = meta.tags;
        series = meta.series;
        seriesNumber = meta.seriesNumber;
      } catch (_) {
        if (candidate.shouldUpdateCover && coverFile.existsSync()) {
          coverFile.deleteSync();
          IndexedBookScanner._existingThumbnailFiles.remove(candidate.coverFileName);
        }
      }
    }

    bookTitle = TextEncodingHelper.fixEncodingErrors(bookTitle);
    author = TextEncodingHelper.fixEncodingErrors(author);
    publisher = TextEncodingHelper.fixEncodingErrors(publisher);
    series = TextEncodingHelper.fixEncodingErrors(series);
    tags = tags
        .map(TextEncodingHelper.fixEncodingErrors)
        .where((s) => s.isNotEmpty)
        .toList();

    final bool coverExists = await coverFile.exists();
    if (coverExists) {
      IndexedBookScanner._existingThumbnailFiles.add(candidate.coverFileName);
    }

    final readingData = restoreReadingData(entityPath, existingBook, prefs);

    return IndexedBook(
      title: bookTitle.isNotEmpty ? bookTitle : fileName,
      path: entityPath,
      thumbnailPath: coverExists ? candidate.coverFileName : '',
      lastReadPage: readingData.page,
      lastReadScrollRatio: readingData.scrollRatio,
      lastReadTimestamp: readingData.timestamp,
      fileModifiedTimestamp: candidate.modifiedTime,
      fileAddedTimestamp: importTime,
      author: author,
      publisher: publisher,
      publishDateText: publishDateText,
      publishYear: publishYear,
      tags: tags,
      series: series,
      seriesNumber: seriesNumber,
      hasCustomMetadata: (existingBook?.hasCustomMetadata ?? false) && !forceRescan,
      totalPages: existingBook?.totalPages ?? 0,
      readProgressRatio: existingBook?.readProgressRatio ?? -1.0,
      isFavorite: existingBook?.isFavorite ?? false,
      isFinished: existingBook?.isFinished ?? false,
      collections: existingBook != null ? List<String>.from(existingBook.collections) : const [],
      description: existingBook?.description ?? '',
      languages: existingBook != null ? List<String>.from(existingBook.languages) : const [],
      isbn: existingBook?.isbn ?? '',
      rating: existingBook?.rating,
      metadataSource: (existingBook?.hasCustomMetadata == true && !forceRescan)
          ? 'custom'
          : (!candidate.shouldReadMetadata && existingBook != null
              ? existingBook.metadataSource
              : 'embedded'),
      calibreMetadataSha256: (!candidate.shouldReadMetadata && existingBook != null)
          ? existingBook.calibreMetadataSha256
          : '',
      bookUid: existingBook?.bookUid ?? '',
      importedFromDir: existingBook?.importedFromDir ?? '',
      importedOriginalName: existingBook?.importedOriginalName ?? '',
      importedSourceUrl: existingBook?.importedSourceUrl ?? '',
      isPdf: candidate.ext == '.pdf',
    );
  }

  static Future<List<IndexedBook>> odotaUudelleenSkannaus(
    String kirjakansioPolku, {
    bool pakotaUudelleenSkannaus = false,
    void Function(int current, int total, String bookName, String phase)? onProgress,
  }) async {
    final int myEpoch = ++_scanEpoch;
    await ScreenWakeHelper.setKeepScreenOn(true);
    try {
      final List<IndexedBook> oldIndex = await _readIndex();
      Directory? dir;
      if (!BookStorageService.instance.isSafMode) {
        dir = Directory(kirjakansioPolku);
        if (!await dir.exists()) {
          try {
            await dir.create(recursive: true);
          } catch (_) {}
        }
        if (!await dir.exists() && Platform.isAndroid) {
          final alt = Directory('/sdcard/Books');
          if (await alt.exists()) dir = alt;
        }
        if (!await dir.exists()) {
          _emitScanEvent(const BookScanEvent(
            books: [],
            current: 0,
            total: 0,
            currentBookName: '',
            statusText: 'Kirjakansiota ei löydy',
            isScanning: false,
          ));
          return [];
        }
      }

      final filesDir = await getAppFilesDirectory();
      final thumbnailsDir = Directory(p.join(filesDir.path, 'thumbnails'));
      if (!await thumbnailsDir.exists()) {
        await thumbnailsDir.create(recursive: true);
      }
      await _refreshThumbnailCache(thumbnailsDir.path);

      // Convert any .mobi/.prc files to EPUB first (in the background)
      await _convertMobiFilesToEpubInBackground(dir);

      final String thumbsPath = thumbnailsDir.path;
      final String activeFolderPath = dir?.path ?? kirjakansioPolku;
      final List<_DiscoveredBookFile> discoveredFiles =
          await _listBookFilesHybrid(activeFolderPath, thumbsPath);

      // Load primary metadata source /Books/calibre_metadata.json (if present)
      final CalibreMetadataCatalog? calibreCatalog =
          await CalibreMetadataService.loadFromFolder(activeFolderPath);

      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {}

      // Index existing books by both direct path and canonical identifier so
      // switching between direct access and SAF preserves all metadata and covers.
      final List<IndexedBook> deletedEntries =
          oldIndex.where((k) => k.isDeletedByUser).toList();
      final Set<String> deletedIds = {
        for (final d in deletedEntries) BookStorageService.normalizeIdentifier(d.path),
      };
      final Set<String> deletedNames = {
        for (final d in deletedEntries)
          BookStorageService.extractFileName(d.path).toLowerCase(),
      };
      final Map<String, IndexedBook> oldBooksMap = {};
      for (final k in oldIndex) {
        if (k.isDeletedByUser) continue;
        oldBooksMap[k.path] = k;
        final canonical = BookStorageService.normalizeIdentifier(k.path);
        oldBooksMap.putIfAbsent(canonical, () => k);
      }

      // Base map of existing indexed books still present on disk
      final Map<String, IndexedBook> readyBooks = {};
      final List<_BookScanCandidate> toScan = [];

      for (final fileInfo in discoveredFiles) {
        final String canonical = BookStorageService.normalizeIdentifier(fileInfo.path);
        final String lowerName = BookStorageService.extractFileName(fileInfo.path).toLowerCase();
        // Skip files that the user previously deleted (metadata preserved in deletedEntries)
        if (deletedIds.contains(canonical) || deletedNames.contains(lowerName)) {
          continue;
        }
        final IndexedBook? existingBook =
            oldBooksMap[fileInfo.path] ?? oldBooksMap[canonical];
        final readingData = restoreReadingData(fileInfo.path, existingBook, prefs);

        final CalibreBookMetadata? calibreMeta =
            calibreCatalog?.findForBook(fileInfo.displayName);
        final bool userEdited =
            existingBook?.hasCustomMetadata == true && !pakotaUudelleenSkannaus;
        final bool useCalibre =
            calibreMeta != null && calibreMeta.title.isNotEmpty && !userEdited;

        final bool shouldUpdateCover = pakotaUudelleenSkannaus ||
            existingBook == null ||
            fileInfo.modifiedTime > existingBook.fileModifiedTimestamp ||
            (existingBook.thumbnailPath.isNotEmpty && !fileInfo.coverExists);

        if (useCalibre) {
          // Primary path: read metadata directly from /Books/calibre_metadata.json
          // without heavy parsing of embedded EPUB/PDF metadata.
          final String thumbName = fileInfo.coverExists
              ? fileInfo.coverFileName
              : (existingBook?.thumbnailPath ?? '');
          final bool calibreChanged = pakotaUudelleenSkannaus ||
              existingBook == null ||
              existingBook.metadataSource != 'calibre' ||
              calibreMeta.metadataSha256.isEmpty ||
              existingBook.calibreMetadataSha256 != calibreMeta.metadataSha256 ||
              existingBook.bookUid != calibreMeta.bookUid ||
              existingBook.path != fileInfo.path;

          final IndexedBook calibreBook = calibreChanged
              ? applyCalibreMetadata(
                  calibreMeta: calibreMeta,
                  path: fileInfo.path,
                  isPdf: fileInfo.ext == '.pdf',
                  thumbnailPath: thumbName,
                  fileModifiedTimestamp: fileInfo.modifiedTime,
                  lastReadPage: readingData.page,
                  lastReadScrollRatio: readingData.scrollRatio,
                  lastReadTimestamp: readingData.timestamp,
                  vanhaKirja: existingBook,
                )
              : existingBook;

          if (!calibreChanged) {
            calibreBook.lastReadPage = readingData.page;
            calibreBook.lastReadScrollRatio = readingData.scrollRatio;
            calibreBook.lastReadTimestamp = readingData.timestamp;
            calibreBook.fileModifiedTimestamp = fileInfo.modifiedTime;
          }

          readyBooks[fileInfo.path] = calibreBook;

          // If only the cover image is missing or needs updating, scan only the cover
          // (shouldReadMetadata: false -> Calibre metadata remains untouched)
          if (shouldUpdateCover) {
            toScan.add(_BookScanCandidate(
              file: File(fileInfo.path),
              displayName: fileInfo.displayName,
              ext: fileInfo.ext,
              coverFileName: fileInfo.coverFileName,
              coverPath: fileInfo.coverPath,
              modifiedTime: fileInfo.modifiedTime,
              existingBook: calibreBook,
              shouldUpdateCover: true,
              shouldReadMetadata: false,
            ));
          }
          continue;
        }

        // Fallback path: calibre_metadata.json is missing or does not contain this book ->
        // read embedded metadata from the book file.
        final bool shouldReadMetadata = (pakotaUudelleenSkannaus ||
                existingBook == null ||
                fileInfo.modifiedTime > existingBook.fileModifiedTimestamp) &&
            !userEdited;

        if (existingBook != null) {
          if (existingBook.path == fileInfo.path) {
            existingBook.lastReadPage = readingData.page;
            existingBook.lastReadScrollRatio = readingData.scrollRatio;
            existingBook.lastReadTimestamp = readingData.timestamp;
            readyBooks[fileInfo.path] = existingBook;
          } else {
            // Location changed between direct access and SAF -> update path while preserving data
            readyBooks[fileInfo.path] = IndexedBook(
              title: existingBook.title,
              path: fileInfo.path,
              isPdf: existingBook.isPdf,
              thumbnailPath: fileInfo.coverExists ? fileInfo.coverFileName : existingBook.thumbnailPath,
              lastReadPage: readingData.page,
              lastReadScrollRatio: readingData.scrollRatio,
              lastReadTimestamp: readingData.timestamp,
              fileModifiedTimestamp: fileInfo.modifiedTime,
              fileAddedTimestamp: existingBook.fileAddedTimestamp,
              author: existingBook.author,
              publisher: existingBook.publisher,
              publishDateText: existingBook.publishDateText,
              publishYear: existingBook.publishYear,
              tags: List<String>.from(existingBook.tags),
              series: existingBook.series,
              seriesNumber: existingBook.seriesNumber,
              hasCustomMetadata: existingBook.hasCustomMetadata,
              totalPages: existingBook.totalPages,
              readProgressRatio: existingBook.readProgressRatio,
              isFavorite: existingBook.isFavorite,
              isFinished: existingBook.isFinished,
              collections: List<String>.from(existingBook.collections),
              description: existingBook.description,
              languages: List<String>.from(existingBook.languages),
              isbn: existingBook.isbn,
              rating: existingBook.rating,
              metadataSource: existingBook.metadataSource,
              calibreMetadataSha256: existingBook.calibreMetadataSha256,
              bookUid: existingBook.bookUid,
              importedFromDir: existingBook.importedFromDir,
              importedOriginalName: existingBook.importedOriginalName,
              importedSourceUrl: existingBook.importedSourceUrl,
            );
          }
        }

        if (shouldUpdateCover || shouldReadMetadata) {
          toScan.add(_BookScanCandidate(
            file: File(fileInfo.path),
            displayName: fileInfo.displayName,
            ext: fileInfo.ext,
            coverFileName: fileInfo.coverFileName,
            coverPath: fileInfo.coverPath,
            modifiedTime: fileInfo.modifiedTime,
            existingBook: existingBook,
            shouldUpdateCover: shouldUpdateCover,
            shouldReadMetadata: shouldReadMetadata,
          ));
        }
      }

      if (toScan.isEmpty) {
        if (_scanEpoch != myEpoch) return await _readIndex();
        final finalList = _sortBooks(readyBooks.values);
        await _saveIndex([...finalList, ...deletedEntries], filesDir: filesDir);
        try {
          await prefs?.setInt(
            _prefCalibreMetadataMtime,
            calibreCatalog?.sourceModifiedTimestamp ?? 0,
          );
        } catch (_) {}
        _emitScanEvent(BookScanEvent(
          books: List.unmodifiable(finalList),
          current: 0,
          total: 0,
          currentBookName: '',
          statusText: calibreCatalog != null
              ? 'Metatiedot päivitetty (calibre_metadata.json)'
              : 'Kirjahylly ajan tasalla',
          isScanning: false,
        ));
        return finalList;
      }

      if (_scanEpoch != myEpoch) return await _readIndex();
      final int totalToScan = toScan.length;
      _emitScanEvent(BookScanEvent(
        books: List.unmodifiable(_sortBooks(readyBooks.values)),
        current: 0,
        total: totalToScan,
        currentBookName: '',
        statusText: 'Skannataan kirjoja (0 / $totalToScan)...',
        isScanning: true,
      ));

      for (int i = 0; i < totalToScan; i++) {
        if (_scanEpoch != myEpoch) return await _readIndex();
        final candidate = toScan[i];
        final String fileName = p.basenameWithoutExtension(candidate.displayName);

        _emitScanEvent(BookScanEvent(
          books: List.unmodifiable(_sortBooks(readyBooks.values)),
          current: i + 1,
          total: totalToScan,
          currentBookName: fileName,
          statusText: 'Luetaan metatietoja (${i + 1} / $totalToScan)...',
          isScanning: true,
        ));
        onProgress?.call(
          i + 1,
          totalToScan,
          fileName,
          'Käsitellään kirjaa ${i + 1} / $totalToScan...',
        );

        // Short yield keeps the Android UI thread responsive
        await Future.delayed(const Duration(milliseconds: 25));

        IndexedBook scannedBook;
        try {
          scannedBook = await _scanSingleBook(
            candidate,
            forceRescan: pakotaUudelleenSkannaus,
            prefs: prefs,
          ).timeout(const Duration(seconds: 12));
        } catch (e) {
          debugPrint('Book scan failed (${candidate.file.path}): $e');
          final IndexedBook? old = candidate.existingBook;
          final readingData = restoreReadingData(candidate.file.path, old, prefs);
          scannedBook = IndexedBook(
            title: old?.title.isNotEmpty == true ? old!.title : fileName,
            path: candidate.file.path,
            thumbnailPath:
                File(candidate.coverPath).existsSync() ? candidate.coverFileName : '',
            lastReadPage: readingData.page,
            lastReadScrollRatio: readingData.scrollRatio,
            lastReadTimestamp: readingData.timestamp,
            fileModifiedTimestamp: candidate.modifiedTime,
            fileAddedTimestamp: old?.fileAddedTimestamp ?? candidate.modifiedTime,
            author: old?.author ?? 'Tuntematon',
            publisher: old?.publisher ?? 'Tuntematon',
            publishDateText: old?.publishDateText ?? 'Tuntematon',
            publishYear: old?.publishYear ?? 0,
            tags: old?.tags ?? const [],
            series: old?.series ?? '',
            seriesNumber: old?.seriesNumber ?? '',
            hasCustomMetadata: old?.hasCustomMetadata ?? false,
            totalPages: old?.totalPages ?? 0,
            readProgressRatio: old?.readProgressRatio ?? -1.0,
            isFavorite: old?.isFavorite ?? false,
            isFinished: old?.isFinished ?? false,
            collections: old != null ? List<String>.from(old.collections) : const [],
            description: old?.description ?? '',
            languages: old != null ? List<String>.from(old.languages) : const [],
            isbn: old?.isbn ?? '',
            rating: old?.rating,
            metadataSource: old?.metadataSource ?? 'embedded',
            calibreMetadataSha256: old?.calibreMetadataSha256 ?? '',
            bookUid: old?.bookUid ?? '',
            importedFromDir: old?.importedFromDir ?? '',
            importedOriginalName: old?.importedOriginalName ?? '',
            importedSourceUrl: old?.importedSourceUrl ?? '',
            isPdf: candidate.ext == '.pdf',
          );
        }

        if (_scanEpoch != myEpoch) return await _readIndex();
        readyBooks[candidate.file.path] = scannedBook;
        final updatedList = _sortBooks(readyBooks.values);

        // Save the disk index periodically (every 5th book + at the end), preserving deleted metadata
        if ((i + 1) % 5 == 0) {
          await _saveIndex([...updatedList, ...deletedEntries], filesDir: filesDir);
        }

        // Emit a real-time event to the bookshelf immediately
        _emitScanEvent(BookScanEvent(
          books: List.unmodifiable(updatedList),
          latestScannedBook: scannedBook,
          current: i + 1,
          total: totalToScan,
          currentBookName: scannedBook.title,
          statusText: 'Skannattu (${i + 1} / $totalToScan): ${scannedBook.title}',
          isScanning: true,
        ));
      }

      if (_scanEpoch != myEpoch) {
        return (await _readIndex()).where((k) => !k.isDeletedByUser).toList();
      }
      final finalList = _sortBooks(readyBooks.values);
      await _saveIndex([...finalList, ...deletedEntries], filesDir: filesDir);
      try {
        await prefs?.setInt(
          _prefCalibreMetadataMtime,
          calibreCatalog?.sourceModifiedTimestamp ?? 0,
        );
      } catch (_) {}

      _emitScanEvent(BookScanEvent(
        books: List.unmodifiable(finalList),
        current: totalToScan,
        total: totalToScan,
        currentBookName: '',
        statusText: 'Skannaus valmis',
        isScanning: false,
      ));

      return finalList;
    } finally {
      await ScreenWakeHelper.setKeepScreenOn(false);
    }
  }
}
