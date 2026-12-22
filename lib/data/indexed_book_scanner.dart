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
  String description;     // Book description (e.g. Calibre description)
  List<String> languages; // Book languages (e.g. ["fin"], ["eng"])
  String isbn;            // ISBN identifier (e.g. Calibre identifiers.isbn)
  double? rating;         // Rating (e.g. 4.5 / 5.0)
  String metadataSource;  // 'calibre' | 'embedded' | 'custom'
  String calibreMetadataSha256; // Hash of Calibre record for fast change detection
  String bookUid;         // Calibre / sync bookUid identifier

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
    this.description = '',
    this.languages = const [],
    this.isbn = '',
    this.rating,
    this.metadataSource = 'embedded',
    this.calibreMetadataSha256 = '',
    this.bookUid = '',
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
    'description': description,
    'languages': languages,
    'isbn': isbn,
    'rating': rating,
    'metadataSource': metadataSource,
    'calibreMetadataSha256': calibreMetadataSha256,
    'bookUid': bookUid,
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
      description: calibreMeta.description,
      languages: List<String>.from(calibreMeta.languages),
      isbn: calibreMeta.isbn,
      rating: calibreMeta.rating,
      metadataSource: 'calibre',
      calibreMetadataSha256: calibreMeta.metadataSha256,
      bookUid: calibreMeta.bookUid,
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

      // If /Books contains no books, clear the index and bookshelf immediately
      if (filesOnDisk.isEmpty) {
        if (index.isNotEmpty) {
          await clearIndex(keskeytaSkannaukset: false);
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
        for (final f in filesOnDisk) f.path: f.modifiedTime,
      };
      final Set<String> indexedPaths = index.map((k) => k.path).toSet();
      final Set<String> diskPaths = diskModifiedTimes.keys.toSet();

      // 2. Compare lists: are there new books without metadata or removed files?
      final bool hasNewBooks = diskPaths.any((path) => !indexedPaths.contains(path));
      final bool hasRemovedBooks = indexedPaths.any((path) => !diskPaths.contains(path));

      // 3. Have any files been modified? (Books edited by the user are not treated as changed)
      bool hasModifiedBooks = false;
      for (final book in index) {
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
      if (_scanEpoch != myEpoch) return await _readIndex();

      // If new files, removed files, modifications, or an updated calibre_metadata.json
      // are detected, create/update metadata
      if (hasNewBooks || hasRemovedBooks || hasModifiedBooks || hasCalibreChanged || index.isEmpty) {
        return await odotaUudelleenSkannaus(
          kirjakansioPolku,
          pakotaUudelleenSkannaus: false,
          onProgress: onProgress,
        );
      }

      final sorted = _sortBooks(index);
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
      final Map<String, IndexedBook> oldBooksMap = {};
      for (final k in oldIndex) {
        oldBooksMap[k.path] = k;
        final canonical = BookStorageService.normalizeIdentifier(k.path);
        oldBooksMap.putIfAbsent(canonical, () => k);
      }

      // Base map of existing indexed books still present on disk
      final Map<String, IndexedBook> readyBooks = {};
      final List<_BookScanCandidate> toScan = [];

      for (final fileInfo in discoveredFiles) {
        final String canonical = BookStorageService.normalizeIdentifier(fileInfo.path);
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
        await _saveIndex(finalList, filesDir: filesDir);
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
            isPdf: candidate.ext == '.pdf',
          );
        }

        if (_scanEpoch != myEpoch) return await _readIndex();
        readyBooks[candidate.file.path] = scannedBook;
        final updatedList = _sortBooks(readyBooks.values);

        // Save the disk index periodically (every 5th book + at the end)
        if ((i + 1) % 5 == 0) {
          await _saveIndex(updatedList, filesDir: filesDir);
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

      if (_scanEpoch != myEpoch) return await _readIndex();
      final finalList = _sortBooks(readyBooks.values);
      await _saveIndex(finalList, filesDir: filesDir);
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
