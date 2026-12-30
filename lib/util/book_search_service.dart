import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/indexed_book_scanner.dart';
import 'book_storage_service.dart';

/// Book metadata field targeted by a search criterion.
enum BookMetaField {
  title('title', 'Nimike (Title)'),
  author('author', 'Kirjailija (Author)'),
  publisher('publisher', 'Kustantaja (Publisher)'),
  series('series', 'Sarja (Series)'),
  seriesNumber('seriesNumber', 'Sarjanumero'),
  tags('tags', 'Tagit / Aiheet (Tags)'),
  description('description', 'Kuvaus (Description)'),
  languages('languages', 'Kieli (Language)'),
  isbn('isbn', 'ISBN'),
  rating('rating', 'Arvosana (Rating)'),
  publishYear('publishYear', 'Julkaisuvuosi'),
  publishDateText('publishDateText', 'Julkaisuaika'),
  format('format', 'Tiedostomuoto (PDF / EPUB)'),
  fileName('fileName', 'Tiedostonimi / Polku'),
  all('all', 'Kaikki metatiedot');

  final String key;
  final String label;
  const BookMetaField(this.key, this.label);

  static BookMetaField fromKey(String? key) {
    if (key == null) return BookMetaField.title;
    for (final field in BookMetaField.values) {
      if (field.key == key) return field;
    }
    return BookMetaField.title;
  }
}

/// A single search criterion (query text + selected metadata field).
class BookSearchCriterion {
  final BookMetaField field;
  final String query;

  const BookSearchCriterion({
    required this.field,
    this.query = '',
  });

  BookSearchCriterion copyWith({
    BookMetaField? field,
    String? query,
  }) {
    return BookSearchCriterion(
      field: field ?? this.field,
      query: query ?? this.query,
    );
  }

  Map<String, dynamic> toJson() => {
        'field': field.key,
        'query': query,
      };

  factory BookSearchCriterion.fromJson(Map<String, dynamic> json) {
    return BookSearchCriterion(
      field: BookMetaField.fromKey(json['field']?.toString()),
      query: json['query']?.toString() ?? '',
    );
  }
}

/// Service for multi-criteria bookshelf metadata search, remembering session
/// search results, and persisting search criteria (but not results) to disk.
class BookSearchService {
  static const String _prefsKey = 'book_search_criteria_v1';

  // Per-session cache (RAM): remembers the previous search and results
  // across book reading until a new search is performed.
  static List<BookSearchCriterion>? _sessionCriteria;
  static bool _sessionCaseSensitive = false;
  static List<String>? _sessionResultPaths;

  /// Returns whether a remembered search and results exist in the current session.
  static bool get hasSessionSearch =>
      _sessionCriteria != null && _sessionResultPaths != null;

  /// Returns a sensible default metadata field for a newly added criterion.
  static BookMetaField oletusKenttaIndeksille(int index) {
    const order = [
      BookMetaField.title,
      BookMetaField.author,
      BookMetaField.tags,
      BookMetaField.publisher,
      BookMetaField.series,
      BookMetaField.publishYear,
      BookMetaField.all,
    ];
    return order[index % order.length];
  }

  /// Returns all active (non-deleted) books that share the same title across
  /// different editions or formats (groups of 2 or more).
  static List<IndexedBook> findDuplicatesByTitle(
    List<IndexedBook> books, {
    bool caseSensitive = false,
  }) {
    String normTitle(String title) {
      final collapsed = title.trim().replaceAll(RegExp(r'\s+'), ' ');
      return caseSensitive ? collapsed : collapsed.toLowerCase();
    }

    final Map<String, List<IndexedBook>> groups = {};
    for (final book in books) {
      if (book.isDeletedByUser) continue;
      final key = normTitle(book.title);
      if (key.isEmpty) continue;
      groups.putIfAbsent(key, () => []).add(book);
    }

    final List<IndexedBook> duplicates = [];
    for (final entry in groups.entries) {
      if (entry.value.length >= 2) {
        entry.value.sort((a, b) {
          final fmt = (a.isPdf ? 'pdf' : 'epub').compareTo(b.isPdf ? 'pdf' : 'epub');
          if (fmt != 0) return fmt;
          final yr = a.publishYear.compareTo(b.publishYear);
          if (yr != 0) return yr;
          return a.path.compareTo(b.path);
        });
        duplicates.addAll(entry.value);
      }
    }

    duplicates.sort((a, b) {
      final cmp = normTitle(a.title).compareTo(normTitle(b.title));
      if (cmp != 0) return cmp;
      final fmt = (a.isPdf ? 'pdf' : 'epub').compareTo(b.isPdf ? 'pdf' : 'epub');
      if (fmt != 0) return fmt;
      return a.publishYear.compareTo(b.publishYear);
    });
    return duplicates;
  }

  /// Checks whether [hakusana] is found as a substring in [kohdeTeksti].
  static bool matchesSubstring(String kohdeTeksti, String hakusana, bool caseSensitive) {
    if (hakusana.isEmpty) return true;
    if (kohdeTeksti.isEmpty) return false;

    if (caseSensitive) {
      return kohdeTeksti.contains(hakusana);
    }

    final kohdeLower = kohdeTeksti.toLowerCase();
    final hakuLower = hakusana.toLowerCase();
    if (kohdeLower.contains(hakuLower)) return true;

    String normalize(String s) => s
        .replaceAll('ä', 'a')
        .replaceAll('å', 'a')
        .replaceAll('ö', 'o')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ü', 'u');

    return normalize(kohdeLower).contains(normalize(hakuLower));
  }

  /// Returns a book's values for the selected [BookMetaField] metadata field.
  static List<String> getFieldValues(IndexedBook k, BookMetaField field) {
    final String tiedostoNimi = BookStorageService.extractFileName(k.path);
    final String muoto = k.isPdf ? 'PDF' : 'EPUB';

    switch (field) {
      case BookMetaField.title:
        return [k.title];
      case BookMetaField.author:
        return [k.author];
      case BookMetaField.publisher:
        return [k.publisher];
      case BookMetaField.series:
        return [k.series];
      case BookMetaField.seriesNumber:
        return [k.seriesNumber];
      case BookMetaField.tags:
        return k.tags;
      case BookMetaField.description:
        return [if (k.description.isNotEmpty) k.description];
      case BookMetaField.languages:
        return k.languages;
      case BookMetaField.isbn:
        return [if (k.isbn.isNotEmpty) k.isbn];
      case BookMetaField.rating:
        return [
          if (k.rating != null) k.rating!.toString(),
          if (k.rating != null && k.rating! == k.rating!.roundToDouble())
            k.rating!.toInt().toString(),
        ];
      case BookMetaField.publishYear:
        return [if (k.publishYear > 0) k.publishYear.toString()];
      case BookMetaField.publishDateText:
        return [
          if (k.publishDateText.isNotEmpty && k.publishDateText != 'Tuntematon')
            k.publishDateText,
          if (k.publishYear > 0) k.publishYear.toString(),
        ];
      case BookMetaField.format:
        return [muoto];
      case BookMetaField.fileName:
        return [tiedostoNimi, k.path];
      case BookMetaField.all:
        return [
          k.title,
          k.author,
          k.publisher,
          k.series,
          k.seriesNumber,
          if (k.description.isNotEmpty) k.description,
          ...k.languages,
          if (k.isbn.isNotEmpty) k.isbn,
          if (k.rating != null) k.rating!.toString(),
          if (k.publishYear > 0) k.publishYear.toString(),
          if (k.publishDateText.isNotEmpty && k.publishDateText != 'Tuntematon')
            k.publishDateText,
          muoto,
          tiedostoNimi,
          ...k.tags,
        ];
    }
  }

  /// Checks whether a single book matches one search criterion.
  static bool bookMatchesCriterion(
    IndexedBook kirja,
    BookSearchCriterion ehto, {
    bool caseSensitive = false,
  }) {
    final hakusanat = ehto.query
        .trim()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (hakusanat.isEmpty) return true;

    final kentat = getFieldValues(kirja, ehto.field);
    return hakusanat.every((termi) {
      return kentat.any((kentta) => matchesSubstring(kentta, termi, caseSensitive));
    });
  }

  /// Filters all books cumulatively (AND): each criterion further narrows
  /// the results of the previous criteria.
  static List<IndexedBook> filterBooks(
    List<IndexedBook> kirjat,
    List<BookSearchCriterion> ehdot, {
    bool caseSensitive = false,
  }) {
    List<IndexedBook> tulos = kirjat.where((k) => !k.isDeletedByUser).toList();
    for (final ehto in ehdot) {
      if (ehto.query.trim().isEmpty) continue;
      tulos = tulos
          .where((k) => bookMatchesCriterion(k, ehto, caseSensitive: caseSensitive))
          .toList();
    }
    tulos.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return tulos;
  }

  /// Saves the executed search criteria and results into session memory (RAM).
  static void saveToSession({
    required List<BookSearchCriterion> ehdot,
    required bool caseSensitive,
    required List<IndexedBook> tulokset,
  }) {
    _sessionCriteria = ehdot
        .map((e) => BookSearchCriterion(field: e.field, query: e.query))
        .toList();
    _sessionCaseSensitive = caseSensitive;
    _sessionResultPaths = tulokset.map((k) => k.path).toList();
  }

  /// Restores the remembered session search and results mapped to up-to-date
  /// book objects (e.g., updated reading position after reading a book).
  static ({
    List<BookSearchCriterion> ehdot,
    bool caseSensitive,
    List<IndexedBook> tulokset,
  })? loadFromSession(List<IndexedBook> nykyisetKirjat) {
    if (!hasSessionSearch) return null;

    final Map<String, IndexedBook> polkuKartta = {
      for (final k in nykyisetKirjat) k.path: k,
    };
    final Map<String, IndexedBook> kanoninenKartta = {
      for (final k in nykyisetKirjat) BookStorageService.normalizeIdentifier(k.path): k,
    };

    final List<IndexedBook> palautetutTulokset = [];
    for (final polku in _sessionResultPaths!) {
      final kirja = polkuKartta[polku] ??
          kanoninenKartta[BookStorageService.normalizeIdentifier(polku)];
      if (kirja != null) {
        palautetutTulokset.add(kirja);
      }
    }

    return (
      ehdot: _sessionCriteria!
          .map((e) => BookSearchCriterion(field: e.field, query: e.query))
          .toList(),
      caseSensitive: _sessionCaseSensitive,
      tulokset: palautetutTulokset,
    );
  }

  /// Clears the remembered session search (e.g., for tests or full reset).
  static void clearSession() {
    _sessionCriteria = null;
    _sessionCaseSensitive = false;
    _sessionResultPaths = null;
  }

  /// Saves the search criteria (not results) to SharedPreferences on disk so
  /// an earlier search can be re-run after restarting the app.
  static Future<void> saveCriteriaToDisk({
    required List<BookSearchCriterion> ehdot,
    required bool caseSensitive,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode({
        'caseSensitive': caseSensitive,
        'criteria': ehdot.map((e) => e.toJson()).toList(),
      });
      await prefs.setString(_prefsKey, payload);
    } catch (_) {}
  }

  /// Loads previously saved search criteria (without results) from disk.
  static Future<({List<BookSearchCriterion> ehdot, bool caseSensitive})?>
      lataaHakuehdotLevylta() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.trim().isEmpty) return null;

      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;

      final bool caseSensitive = decoded['caseSensitive'] == true;
      final listRaw = decoded['criteria'];
      if (listRaw is! List) return null;

      final ehdot = listRaw
          .whereType<Map>()
          .map((m) => BookSearchCriterion.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      if (ehdot.isEmpty) return null;

      return (ehdot: ehdot, caseSensitive: caseSensitive);
    } catch (_) {
      return null;
    }
  }
}
