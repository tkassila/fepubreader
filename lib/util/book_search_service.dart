import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/indexed_book_scanner.dart';
import 'book_storage_service.dart';

/// Kirjan metatietokenttä, johon hakuehto kohdistuu.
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

/// Yksi hakukontrollin hakuehto (hakuteksti + valittu metatietokenttä).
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

/// Palvelu kirjahyllyn moniehdolliseen metatietohakuun, istunnon hakutulosten
/// muistamiseen sekä hakuehtojen (mutta ei tulosten) tallentamiseen levylle.
class BookSearchService {
  static const String _prefsKey = 'book_search_criteria_v1';

  // Istuntokohtainen välimuisti (RAM): muistaa edellisen haun ja tulokset
  // kirjan lukemisen yli, kunnes uusi haku suoritetaan.
  static List<BookSearchCriterion>? _sessionCriteria;
  static bool _sessionCaseSensitive = false;
  static List<String>? _sessionResultPaths;

  /// Kertoo onko käynnissä olevassa istunnossa muistettu haku ja tulokset.
  static bool get hasSessionSearch =>
      _sessionCriteria != null && _sessionResultPaths != null;

  /// Palauttaa järkevän oletusmetatietokentän uudelle lisättävälle hakuehdolle.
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

  /// Tarkistaa löytyykö [hakusana] osa-arvona kohteesta [kohdeTeksti].
  static bool tasmaaOsaArvo(String kohdeTeksti, String hakusana, bool caseSensitive) {
    if (hakusana.isEmpty) return true;
    if (kohdeTeksti.isEmpty) return false;

    if (caseSensitive) {
      return kohdeTeksti.contains(hakusana);
    }

    final kohdeLower = kohdeTeksti.toLowerCase();
    final hakuLower = hakusana.toLowerCase();
    if (kohdeLower.contains(hakuLower)) return true;

    String normalisoi(String s) => s
        .replaceAll('ä', 'a')
        .replaceAll('å', 'a')
        .replaceAll('ö', 'o')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ü', 'u');

    return normalisoi(kohdeLower).contains(normalisoi(hakuLower));
  }

  /// Palauttaa kirjan arvot valitun [BookMetaField]-metatiedon perusteella.
  static List<String> haeKentanArvot(IndexedBook k, BookMetaField field) {
    final String tiedostoNimi = BookStorageService.puraTiedostonimi(k.path);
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

  /// Tarkistaa täsmääkö yksittäinen kirja yhteen hakuehtoon.
  static bool kirjaTasmaaEhtoon(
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

    final kentat = haeKentanArvot(kirja, ehto.field);
    return hakusanat.every((termi) {
      return kentat.any((kentta) => tasmaaOsaArvo(kentta, termi, caseSensitive));
    });
  }

  /// Suodattaa kaikki kirjat kumulatiivisesti (AND): jokainen hakukontrolli
  /// rajaa edellisten kontrollien hakutulosta edelleen.
  static List<IndexedBook> suodataKirjat(
    List<IndexedBook> kirjat,
    List<BookSearchCriterion> ehdot, {
    bool caseSensitive = false,
  }) {
    List<IndexedBook> tulos = List<IndexedBook>.from(kirjat);
    for (final ehto in ehdot) {
      if (ehto.query.trim().isEmpty) continue;
      tulos = tulos
          .where((k) => kirjaTasmaaEhtoon(k, ehto, caseSensitive: caseSensitive))
          .toList();
    }
    tulos.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return tulos;
  }

  /// Tallentaa suoritetun haun ehdot ja tulokset istunnon muistiin (RAM).
  static void tallennaIstuntoon({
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

  /// Palauttaa istunnossa muistetun haun ja tulokset yhdistettynä ajantasaisiin
  /// kirjaolioihin (esim. päivittynyt lukukohta kirjan lukemisen jälkeen).
  static ({
    List<BookSearchCriterion> ehdot,
    bool caseSensitive,
    List<IndexedBook> tulokset,
  })? haeIstunnosta(List<IndexedBook> nykyisetKirjat) {
    if (!hasSessionSearch) return null;

    final Map<String, IndexedBook> polkuKartta = {
      for (final k in nykyisetKirjat) k.path: k,
    };
    final Map<String, IndexedBook> kanoninenKartta = {
      for (final k in nykyisetKirjat) BookStorageService.normalisoiTunniste(k.path): k,
    };

    final List<IndexedBook> palautetutTulokset = [];
    for (final polku in _sessionResultPaths!) {
      final kirja = polkuKartta[polku] ??
          kanoninenKartta[BookStorageService.normalisoiTunniste(polku)];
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

  /// Nollaa istunnon muistetun haun (esim. testejä tai täyttä tyhjennystä varten).
  static void nollaaIstunto() {
    _sessionCriteria = null;
    _sessionCaseSensitive = false;
    _sessionResultPaths = null;
  }

  /// Tallentaa hakusivun ehdot (ei tuloksia) levylle SharedPreferencesiin,
  /// jotta vanhemmankin haun voi suorittaa uudelleen sovelluksen uudelleenkäynnistyksen jälkeen.
  static Future<void> tallennaHakuehdotLevylle({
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

  /// Lataa aiemmin tallennetut hakuehdot (ilman tuloksia) levyltä.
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
