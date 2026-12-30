import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/indexed_book_scanner.dart';
import 'book_storage_service.dart';

/// Saved reading position for a single book.
class ReadingPosition {
  final String bookPath;
  final int pageNumber;
  final double scrollOffsetRatio;
  final int timestamp;

  const ReadingPosition({
    required this.bookPath,
    required this.pageNumber,
    this.scrollOffsetRatio = 0.0,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    'bookPath': bookPath,
    'pageNumber': pageNumber,
    'scrollOffsetRatio': scrollOffsetRatio,
    'timestamp': timestamp,
  };

  factory ReadingPosition.fromJson(Map<String, dynamic> json) => ReadingPosition(
    bookPath: json['bookPath'] as String? ?? '',
    pageNumber: json['pageNumber'] as int? ?? 1,
    scrollOffsetRatio: (json['scrollOffsetRatio'] as num?)?.toDouble() ?? 0.0,
    timestamp: json['timestamp'] as int? ?? 0,
  );
}

/// Per-book reading position management service.
///
/// DURING READING: The reading position is updated only in RAM (0 disk writes),
/// keeping scrolling and page turns completely smooth and avoiding disk wear.
///
/// DISK WRITES: Data is written to SharedPreferences and kirja_indeksi.json
/// ONLY WHEN LEAVING THE BOOK or when the app moves to the background.
class ReadingPositionService {
  // In-memory cache for the active reading position
  static ReadingPosition? _cachedPosition;
  static bool _cachedIsPdf = true;
  static bool _hasUnsavedChanges = false;

  static String _hashPath(String path) {
    final canonical = BookStorageService.normalizeIdentifier(path);
    return sha256.convert(utf8.encode(canonical)).toString().substring(0, 32);
  }

  /// Synchronous lookup directly from SharedPreferences without touching the active
  /// in-memory cache or kirja_indeksi.json (used e.g. during scanning).
  static ReadingPosition? getSavedPositionSync(
    String bookPath,
    SharedPreferences prefs,
  ) {
    try {
      final key = _hashPath(bookPath);
      final page = prefs.getInt('readpos_page_$key');
      final scroll = prefs.getDouble('readpos_scroll_$key');
      final time = prefs.getInt('readpos_time_$key');

      if (page != null && page > 0) {
        return ReadingPosition(
          bookPath: bookPath,
          pageNumber: page,
          scrollOffsetRatio: scroll ?? 0.0,
          timestamp: time ?? 0,
        );
      }
    } catch (_) {}
    return null;
  }

  /// Fetches the saved reading position directly from SharedPreferences without
  /// touching the active in-memory cache or kirja_indeksi.json.
  static Future<ReadingPosition?> getSavedPositionFromPrefs(
    String bookPath, {
    SharedPreferences? prefs,
  }) async {
    try {
      final resolvedPrefs = prefs ?? await SharedPreferences.getInstance();
      return getSavedPositionSync(bookPath, resolvedPrefs);
    } catch (_) {
      return null;
    }
  }

  /// Fetches the latest saved reading position for the given book.
  /// Checks the fast in-memory cache first, then SharedPreferences, and finally the bookshelf index.
  static Future<ReadingPosition> getPosition(
    String bookPath, {
    int oletusSivu = 1,
    double oletusScrollRatio = 0.0,
  }) async {
    // 1. Check in-memory cache
    if (_cachedPosition != null && _cachedPosition!.bookPath == bookPath) {
      return _cachedPosition!;
    }

    // 2. Read from SharedPreferences
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _hashPath(bookPath);

      final page = prefs.getInt('readpos_page_$key');
      final scroll = prefs.getDouble('readpos_scroll_$key');
      final time = prefs.getInt('readpos_time_$key');

      if (page != null && page > 0) {
        final pos = ReadingPosition(
          bookPath: bookPath,
          pageNumber: page,
          scrollOffsetRatio: scroll ?? oletusScrollRatio,
          timestamp: time ?? 0,
        );
        _cachedPosition = pos;
        return pos;
      }
    } catch (_) {}

    // 3. Fallback lookup from indexed books
    try {
      final index = await IndexedBookScanner.lueIndeksi();
      final book = index.cast<IndexedBook?>().firstWhere(
            (k) => k?.path == bookPath,
            orElse: () => null,
          );
      if (book != null && book.lastReadPage > 0) {
        final pos = ReadingPosition(
          bookPath: bookPath,
          pageNumber: book.lastReadPage,
          scrollOffsetRatio: book.lastReadScrollRatio,
          timestamp: book.lastReadTimestamp,
        );
        _cachedPosition = pos;
        return pos;
      }
    } catch (_) {}

    return ReadingPosition(
      bookPath: bookPath,
      pageNumber: oletusSivu > 0 ? oletusSivu : 1,
      scrollOffsetRatio: oletusScrollRatio,
      timestamp: 0,
    );
  }

  /// Updates the reading position in RAM ONLY during reading (0 disk writes).
  /// This ensures a lag-free reading experience and prevents disk thrashing.
  static void updatePositionInMemory({
    required String bookPath,
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    required bool isPdf,
  }) {
    final clampedRatio = scrollOffsetRatio.clamp(0.0, 1.0);
    final clampedPage = pageNumber > 0 ? pageNumber : 1;

    _cachedPosition = ReadingPosition(
      bookPath: bookPath,
      pageNumber: clampedPage,
      scrollOffsetRatio: clampedRatio,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
    _cachedIsPdf = isPdf;
    _hasUnsavedChanges = true;
  }

  /// Compatibility method for previous callers: updates RAM only.
  static void savePositionDebounced({
    required String bookPath,
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    required bool isPdf,
    Duration delay = const Duration(milliseconds: 500),
  }) {
    updatePositionInMemory(
      bookPath: bookPath,
      pageNumber: pageNumber,
      scrollOffsetRatio: scrollOffsetRatio,
      isPdf: isPdf,
    );
  }

  /// Compatibility method: forwards to in-memory update (or writes to disk only if explicitly requested).
  static Future<void> savePosition({
    required String bookPath,
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    required bool isPdf,
    bool paivitaIndeksiTiedosto = false,
  }) async {
    updatePositionInMemory(
      bookPath: bookPath,
      pageNumber: pageNumber,
      scrollOffsetRatio: scrollOffsetRatio,
      isPdf: isPdf,
    );

    if (paivitaIndeksiTiedosto) {
      await saveToDisk();
    }
  }

  /// Writes the reading position to disk (SharedPreferences + kirja_indeksi.json)
  /// ONLY WHEN LEAVING THE BOOK or when the app moves to the background.
  static Future<void>? _activeSaveFuture;

  /// Waits for any in-flight `saveToDisk()` call (for example started inside a
  /// reader page's `dispose()`) to finish writing both SharedPreferences and
  /// `kirja_indeksi.json`.
  static Future<void> waitForPendingSaves() async {
    final pending = _activeSaveFuture;
    if (pending != null) {
      await pending;
    }
  }

  static Future<void> saveToDisk({
    String? bookPath,
    int? pageNumber,
    double? scrollOffsetRatio,
    bool? isPdf,
  }) async {
    if (bookPath != null && pageNumber != null) {
      updatePositionInMemory(
        bookPath: bookPath,
        pageNumber: pageNumber,
        scrollOffsetRatio: scrollOffsetRatio ?? 0.0,
        isPdf: isPdf ?? _cachedIsPdf,
      );
    }

    if (_cachedPosition == null || !_hasUnsavedChanges) {
      await waitForPendingSaves();
      return;
    }

    final pos = _cachedPosition!;
    final path = pos.bookPath;
    final page = pos.pageNumber;
    final ratio = pos.scrollOffsetRatio;
    final now = DateTime.now().millisecondsSinceEpoch;
    final wasPdf = isPdf ?? _cachedIsPdf;

    _hasUnsavedChanges = false;

    final previous = _activeSaveFuture;
    final future = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      // 1. Write to SharedPreferences
      try {
        final prefs = await SharedPreferences.getInstance();
        final key = _hashPath(path);

        await prefs.setInt('readpos_page_$key', page);
        await prefs.setDouble('readpos_scroll_$key', ratio);
        await prefs.setInt('readpos_time_$key', now);

        await prefs.setString('viimeksi_luettu_polku', path);
        await prefs.setInt('viimeksi_luettu_sivu', page);
        await prefs.setDouble('viimeksi_luettu_offset', ratio);
        await prefs.setBool('viimeksi_luettu_olipdf', wasPdf);
        await prefs.setInt('viimeksi_luettu_aikaleima', now);
      } catch (_) {}

      // 2. Update the bookshelf's kirja_indeksi.json on disk
      try {
        await IndexedBookScanner.updateReadingStatus(
          path,
          page,
          scrollRatio: ratio,
        );
      } catch (_) {}
    }();
    _activeSaveFuture = future;
    try {
      await future;
    } finally {
      if (identical(_activeSaveFuture, future)) {
        _activeSaveFuture = null;
      }
    }
  }

  /// Flushes the in-memory state and writes to disk immediately on exit.
  static Future<void> flushAndSave({
    required String bookPath,
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    required bool isPdf,
  }) async {
    await saveToDisk(
      bookPath: bookPath,
      pageNumber: pageNumber,
      scrollOffsetRatio: scrollOffsetRatio,
      isPdf: isPdf,
    );
  }

  /// Deletes the saved reading position for a book from SharedPreferences and memory.
  static Future<void> deletePosition(String bookPath) async {
    if (_cachedPosition != null && _cachedPosition!.bookPath == bookPath) {
      _cachedPosition = null;
      _hasUnsavedChanges = false;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _hashPath(bookPath);
      await prefs.remove('readpos_page_$key');
      await prefs.remove('readpos_scroll_$key');
      await prefs.remove('readpos_time_$key');

      final lastRead = prefs.getString('viimeksi_luettu_polku');
      if (lastRead == bookPath) {
        await prefs.remove('viimeksi_luettu_polku');
        await prefs.remove('viimeksi_luettu_sivu');
        await prefs.remove('viimeksi_luettu_offset');
        await prefs.remove('viimeksi_luettu_olipdf');
        await prefs.remove('viimeksi_luettu_aikaleima');
      }
    } catch (_) {}
  }
}
