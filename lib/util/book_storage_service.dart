import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'permission_helper.dart';

/// Aktiivinen tallennustapa kirjakansiolle.
enum BookStorageMode {
  /// Suora tiedostojärjestelmän luku ja kirjoitus (Android <= 10, Desktop tai MANAGE_EXTERNAL_STORAGE).
  direct,

  /// Android Storage Access Framework (ACTION_OPEN_DOCUMENT_TREE, Android 11+ / Google Play -yhteensopiva).
  saf,
}

/// Yhtenäinen kuvaus kirjatiedostosta riippumatta siitä, luetaanko se
/// suoraan levyltä vai SAF:n (content://) kautta.
class StoredBookFile {
  /// Tiedoston osoite: suoraluvussa tiedostopolku, SAF:ssa content://-URI.
  final String location;

  /// Tiedoston nimi päätteineen (esim. "Kirja.epub").
  final String name;

  /// Suhteellinen polku kirjakansion juuresta (esim. "Scifi/Kirja.epub").
  final String relativePath;

  /// Viimeisin muokkausaika millisekunteina epochista.
  final int lastModified;

  /// Tiedoston koko tavuina.
  final int size;

  const StoredBookFile({
    required this.location,
    required this.name,
    required this.relativePath,
    required this.lastModified,
    this.size = 0,
  });

  bool get isSaf => location.startsWith('content://');

  String get extension => p.extension(name).toLowerCase();

  String get nameWithoutExtension => p.basenameWithoutExtension(name);
}

/// Hybridimallinen tallennuspalvelu kirjoille (SAF + suoraluku).
///
/// Toimintaperiaate:
/// - Desktop / Android <= 10 (API <= 29): käyttää suoraa hakemistolukua (`/Books`).
/// - Android 11+ (API >= 30):
///   - Jos käyttäjä on valinnut SAF-kansion ja lupa on voimassa -> käyttää SAF:ia.
///   - Jos MANAGE_EXTERNAL_STORAGE on myönnetty eikä SAF-kansiota ole valittu -> käyttää suoralukua.
///   - Käyttäjä voi vaihtaa SAF-kansion ja suoraluvun välillä asetuksista.
///
/// Suunniteltu täysin uudelleenkäytettäväksi myös toisessa Flutter-sovelluksessa,
/// joka kirjoittaa kirjoja `/Books`-hakemistoon (atomiset `.part` -> rename -kirjoitukset
/// ja duplikaattien esto ilman Androidin automaattisia `(1)`-päätteitä).
class BookStorageService {
  BookStorageService._();
  static final BookStorageService instance = BookStorageService._();

  static const MethodChannel _channel =
      MethodChannel('com.metait.fepubreader/book_storage');

  static const String _prefSafTreeUri = 'book_storage_saf_tree_uri';
  static const String _prefMode = 'book_storage_mode'; // 'auto' | 'saf' | 'direct'

  static const List<String> defaultBookExtensions = ['.pdf', '.epub', '.mobi', '.prc'];

  String _directDirectoryPath = '';
  String? _safTreeUri;
  int _androidSdkInt = 0;
  BookStorageMode _activeMode = BookStorageMode.direct;
  bool _initialized = false;

  BookStorageMode get activeMode => _activeMode;
  bool get isSafMode => _activeMode == BookStorageMode.saf && _safTreeUri != null && _safTreeUri!.isNotEmpty;
  String get directDirectoryPath => _directDirectoryPath;
  String? get safTreeUri => _safTreeUri;
  int get androidSdkInt => _androidSdkInt;
  bool get isInitialized => _initialized;

  /// Onko laite Android 11+ (API 30+), jossa SAF on suositeltu ensisijainen malli.
  bool get isAndroid11OrNewer => Platform.isAndroid && _androidSdkInt >= 30;

  /// Käyttäjäystävällinen kuvaus aktiivisesta kirjakansiosta UI:hin.
  String get activeLocationLabel {
    if (isSafMode && _safTreeUri != null) {
      final decoded = _puraSafKansionNimi(_safTreeUri!);
      return 'SAF: $decoded';
    }
    return _directDirectoryPath;
  }

  /// Alustaa hybriditallennuspalvelun sovelluksen käynnistyksessä.
  Future<BookStorageMode> alusta(String oletusSuoraPolku) async {
    _directDirectoryPath = oletusSuoraPolku;

    if (!Platform.isAndroid) {
      _activeMode = BookStorageMode.direct;
      _initialized = true;
      return _activeMode;
    }

    try {
      _androidSdkInt = await _channel.invokeMethod<int>('getAndroidSdkInt') ?? 0;
    } catch (_) {
      _androidSdkInt = 0;
    }

    String? tallennettuUri;
    String tallennettuTila = 'auto';
    try {
      final prefs = await SharedPreferences.getInstance();
      tallennettuUri = prefs.getString(_prefSafTreeUri);
      tallennettuTila = prefs.getString(_prefMode) ?? 'auto';
    } catch (_) {}

    // Android <= 10 käyttää suoralukua, ellei käyttäjä nimenomaan valinnut SAF:ia
    if (_androidSdkInt > 0 && _androidSdkInt < 30 && tallennettuTila != 'saf') {
      _activeMode = BookStorageMode.direct;
      _initialized = true;
      return _activeMode;
    }

    // Tarkistetaan tallennetun SAF-luvan voimassaolo
    if (tallennettuUri != null && tallennettuUri.isNotEmpty) {
      final bool lupaVoimassa = await _onkoSafLupaVoimassa(tallennettuUri);
      if (lupaVoimassa) {
        _safTreeUri = tallennettuUri;
        if (tallennettuTila == 'saf' || tallennettuTila == 'auto') {
          _activeMode = BookStorageMode.saf;
          _initialized = true;
          return _activeMode;
        }
      } else {
        _safTreeUri = null;
      }
    }

    // Jos suoralukuoikeus on myönnetty (tai vanhempi Android), käytetään suoralukua
    final bool suoraOikeus = await PermissionHelper.onkoTallennustilaOikeus();
    if (suoraOikeus || _androidSdkInt < 30) {
      _activeMode = BookStorageMode.direct;
    } else {
      _activeMode = BookStorageMode.direct;
    }

    _initialized = true;
    return _activeMode;
  }

  /// Onko joko SAF-lupa tai suoralukuoikeus kunnossa.
  Future<bool> onkoKirjakansioKaytettavissa() async {
    if (!Platform.isAndroid) return true;
    if (isSafMode && _safTreeUri != null) {
      return await _onkoSafLupaVoimassa(_safTreeUri!);
    }
    return await PermissionHelper.onkoTallennustilaOikeus();
  }

  /// Avaa Androidin SAF-kansionvalitsimen (esiohjattuna Books-kansioon) ja
  /// kytkee pysyvän SAF-tilan käyttöön.
  Future<bool> valitseSafKansio({String oletusAlikansio = 'Books'}) async {
    if (!Platform.isAndroid) return false;
    try {
      final String? treeUri = await _channel.invokeMethod<String>('pickDirectory', {
        'initialRelativePath': oletusAlikansio,
      });
      if (treeUri == null || treeUri.isEmpty) {
        return false;
      }
      _safTreeUri = treeUri;
      _activeMode = BookStorageMode.saf;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefSafTreeUri, treeUri);
      await prefs.setString(_prefMode, 'saf');
      return true;
    } catch (e) {
      debugPrint('SAF-kansion valinta epäonnistui: $e');
      return false;
    }
  }

  /// Vaihtaa tallennustilan takaisin suoraan levyhakemistoon (`/Books`).
  Future<bool> vaihdaSuoralukuun({bool pyydaOikeus = true}) async {
    if (Platform.isAndroid && pyydaOikeus) {
      final ok = await PermissionHelper.pyydaTallennustilaOikeus();
      if (!ok) return false;
    }
    _activeMode = BookStorageMode.direct;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefMode, 'direct');
    } catch (_) {}
    return true;
  }

  Future<bool> _onkoSafLupaVoimassa(String treeUri) async {
    try {
      final res = await _channel.invokeMethod<bool>('hasPersistedUriPermission', {
        'treeUri': treeUri,
      });
      return res == true;
    } catch (_) {
      return false;
    }
  }

  /// Listaa kaikki kirjatiedostot aktiivisesta kirjakansiosta (SAF tai suoraluku).
  Future<List<StoredBookFile>> listaaKirjat({
    String? suoraPolkuOverride,
    List<String> paatteet = defaultBookExtensions,
  }) async {
    if (isSafMode && _safTreeUri != null) {
      final List<dynamic>? rawList = await _channel.invokeMethod<List<dynamic>>('listFiles', {
        'treeUri': _safTreeUri,
        'extensions': paatteet,
      });
      if (rawList == null) return [];
      return rawList.map((item) {
        final map = Map<String, dynamic>.from(item as Map);
        return StoredBookFile(
          location: (map['uri'] ?? '').toString(),
          name: (map['name'] ?? '').toString(),
          relativePath: (map['relativePath'] ?? map['name'] ?? '').toString(),
          lastModified: (map['lastModified'] as num?)?.toInt() ?? 0,
          size: (map['size'] as num?)?.toInt() ?? 0,
        );
      }).toList();
    }

    // Suoraluku levyltä
    final String polku = suoraPolkuOverride ?? _directDirectoryPath;
    if (polku.isEmpty) return [];
    Directory dir = Directory(polku);
    if (!await dir.exists() && Platform.isAndroid) {
      final alt = Directory('/sdcard/Books');
      if (await alt.exists()) dir = alt;
    }
    if (!await dir.exists()) return [];

    final List<StoredBookFile> tulokset = [];
    final lowerPaatteet = paatteet.map((e) => e.toLowerCase()).toSet();
    final baseLen = dir.path.endsWith(Platform.pathSeparator) ? dir.path.length : dir.path.length + 1;

    try {
      final entities = dir.listSync(recursive: true, followLinks: false);
      for (final entity in entities) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        final lower = name.toLowerCase();
        if (lower.endsWith('.part') || lower.endsWith('.tmp')) continue;
        final ext = p.extension(lower);
        if (lowerPaatteet.isNotEmpty && !lowerPaatteet.contains(ext)) continue;

        int mod = 0;
        int size = 0;
        try {
          final stat = entity.statSync();
          mod = stat.modified.millisecondsSinceEpoch;
          size = stat.size;
        } catch (_) {}

        final rel = entity.path.length > baseLen ? entity.path.substring(baseLen) : name;
        tulokset.add(StoredBookFile(
          location: entity.path,
          name: name,
          relativePath: rel,
          lastModified: mod,
          size: size,
        ));
      }
    } catch (e) {
      debugPrint('Virhe hakemiston suorassa listauksessa: $e');
    }

    return tulokset;
  }

  /// Tarkistaa onko samanniminen kirjatiedosto jo olemassa kohdekansiossa.
  /// Palauttaa olemassa olevan tiedoston osoitteen (polku tai SAF URI) tai null.
  Future<String?> etsiKirjaNimella(String tiedostonimi, {String? suoraPolkuOverride}) async {
    if (isSafMode && _safTreeUri != null) {
      try {
        return await _channel.invokeMethod<String>('exists', {
          'treeUri': _safTreeUri,
          'fileName': tiedostonimi,
        });
      } catch (_) {
        return null;
      }
    }

    final polku = p.join(suoraPolkuOverride ?? _directDirectoryPath, tiedostonimi);
    if (await File(polku).exists()) return polku;
    if (Platform.isAndroid) {
      final alt = p.join('/sdcard/Books', tiedostonimi);
      if (await File(alt).exists()) return alt;
    }
    return null;
  }

  /// Tarkistaa onko annettu kirjan osoite (polku tai SAF URI) yhä olemassa.
  Future<bool> tiedostoOlemassa(String location) async {
    if (location.isEmpty) return false;
    if (location.startsWith('content://')) {
      if (!Platform.isAndroid) return false;
      try {
        final res = await _channel.invokeMethod<Map>('getDocumentInfo', {
          'documentUri': location,
        });
        return res != null && res['exists'] == true;
      } catch (_) {
        return false;
      }
    }
    return File(location).exists();
  }

  /// Hakee tiedoston viimeisimmän muokkausajan millisekunteina.
  Future<int> haeMuokkausaika(String location) async {
    if (location.isEmpty) return 0;
    if (location.startsWith('content://')) {
      if (!Platform.isAndroid) return 0;
      try {
        final res = await _channel.invokeMethod<Map>('getDocumentInfo', {
          'documentUri': location,
        });
        if (res != null && res['exists'] == true) {
          return (res['lastModified'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {}
      return 0;
    }
    try {
      final f = File(location);
      if (await f.exists()) {
        return (await f.lastModified()).millisecondsSinceEpoch;
      }
    } catch (_) {}
    return 0;
  }

  /// Lukee kirjatiedoston sisällön tavuina (toimii sekä suoralle polulle että SAF URI:lle).
  Future<Uint8List> lueTavut(String location) async {
    if (location.startsWith('content://')) {
      final Uint8List? bytes = await _channel.invokeMethod<Uint8List>('readBytes', {
        'documentUri': location,
      });
      if (bytes == null) {
        throw FileSystemException('SAF-tiedoston luku epäonnistui', location);
      }
      return bytes;
    }
    return await File(location).readAsBytes();
  }

  /// Valmistelee paikallisen tiedostopolun lukijalle (esim. pdfrx) tai skannerille.
  /// - Suoraluvussa palauttaa suoraan alkuperäisen polun (0 kopiointia).
  /// - SAF-tilassa kopioi tiedoston tarvittaessa sovelluksen välimuistiin (`cache/saf_books`)
  ///   ja käyttää samaa välimuistikopiota, jos tiedosto ei ole muuttunut.
  Future<String> valmisteleLukuTiedosto(
    String location, {
    String? tiedostonimi,
    int? muokkausaika,
  }) async {
    if (!location.startsWith('content://')) {
      return location;
    }

    final cacheDir = await _haeSafValimuistiHakemisto();
    final ext = p.extension(tiedostonimi ?? puraTiedostonimi(location)).toLowerCase();
    final safeExt = ext.isNotEmpty ? ext : '.bin';
    final int mtime = muokkausaika ?? await haeMuokkausaika(location);
    final hash = sha256.convert(utf8.encode('$location|$mtime')).toString().substring(0, 24);
    final destPath = p.join(cacheDir.path, 'book_$hash$safeExt');

    final destFile = File(destPath);
    if (await destFile.exists() && (await destFile.length()) > 0) {
      return destPath;
    }

    await _channel.invokeMethod<String>('copyToLocalFile', {
      'documentUri': location,
      'destPath': destPath,
    });

    // Siivotaan vanhimpia välimuistikopioita taustalla, ettei cache kasva rajattomasti
    _siivoaSafValimuistiTaustalla(cacheDir, maxTiedostoja: 12);

    return destPath;
  }

  /// Kirjoittaa paikallisen tiedoston aktiiviseen kirjakansioon atomisesti (.part -> lopullinen nimi).
  /// Palauttaa luodun tiedoston osoitteen (polku tai SAF URI) tai null, jos tiedosto on jo olemassa
  /// eikä [ylikirjoita] ole päällä.
  Future<String?> kirjoitaTiedostoPolusta(
    String lahdePolku,
    String tiedostonimi, {
    bool ylikirjoita = false,
    String? suoraPolkuOverride,
  }) async {
    if (isSafMode && _safTreeUri != null) {
      return await _channel.invokeMethod<String>('writeFileFromLocal', {
        'treeUri': _safTreeUri,
        'localSourcePath': lahdePolku,
        'fileName': tiedostonimi,
        'mimeType': mimeTypeTiedostonimelle(tiedostonimi),
        'overwrite': ylikirjoita,
      });
    }

    final kohdeKansio = suoraPolkuOverride ?? _directDirectoryPath;
    final dir = Directory(kohdeKansio);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final kohdePolku = p.join(kohdeKansio, tiedostonimi);
    final kohdeFile = File(kohdePolku);
    if (!ylikirjoita && await kohdeFile.exists()) {
      return null;
    }

    // Kirjoitetaan ensin .part-tiedostoon ja nimetään valmiiksi lopuksi
    final partPath = '$kohdePolku.part';
    final partFile = File(partPath);
    try {
      await File(lahdePolku).copy(partPath);
      if (await kohdeFile.exists()) {
        await kohdeFile.delete();
      }
      await partFile.rename(kohdePolku);
      return kohdePolku;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Kirjoittaa tavutaulukon suoraan aktiiviseen kirjakansioon atomisesti (.part -> lopullinen nimi).
  /// Erityisesti hyödyllinen kirjoittavassa Flutter-sovelluksessa.
  Future<String?> kirjoitaTavut(
    Uint8List tavut,
    String tiedostonimi, {
    bool ylikirjoita = false,
    String? suoraPolkuOverride,
  }) async {
    if (isSafMode && _safTreeUri != null) {
      return await _channel.invokeMethod<String>('writeBytes', {
        'treeUri': _safTreeUri,
        'bytes': tavut,
        'fileName': tiedostonimi,
        'mimeType': mimeTypeTiedostonimelle(tiedostonimi),
        'overwrite': ylikirjoita,
      });
    }

    final kohdeKansio = suoraPolkuOverride ?? _directDirectoryPath;
    final dir = Directory(kohdeKansio);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final kohdePolku = p.join(kohdeKansio, tiedostonimi);
    final kohdeFile = File(kohdePolku);
    if (!ylikirjoita && await kohdeFile.exists()) {
      return null;
    }

    final partPath = '$kohdePolku.part';
    final partFile = File(partPath);
    try {
      await partFile.writeAsBytes(tavut, flush: true);
      if (await kohdeFile.exists()) {
        await kohdeFile.delete();
      }
      await partFile.rename(kohdePolku);
      return kohdePolku;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Poistaa yhden kirjatiedoston (suoraluku tai SAF).
  Future<bool> poistaTiedosto(String location) async {
    if (location.isEmpty) return false;
    if (location.startsWith('content://')) {
      try {
        final deleted = await _channel.invokeMethod<bool>('deleteDocument', {
          'documentUri': location,
        });
        return deleted == true;
      } catch (_) {
        return false;
      }
    }

    try {
      final f = File(location);
      if (await f.exists()) {
        await f.delete();
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Poistaa kaikki kirjatiedostot (sekä calibre_metadata.json:n) aktiivisesta kirjakansiosta (SAF tai suoraluku).
  Future<int> tyhjennaKirjakansio({
    String? suoraPolkuOverride,
    List<String> paatteet = defaultBookExtensions,
  }) async {
    if (isSafMode && _safTreeUri != null) {
      int poistettu = 0;
      try {
        final count = await _channel.invokeMethod<int>('clearDirectory', {
          'treeUri': _safTreeUri,
          'extensions': paatteet,
        });
        poistettu = count ?? 0;
      } catch (_) {}
      // Poistetaan myös mahdollinen calibre_metadata.json, jotta SAF vastaa suoralukua
      try {
        final calibreLoc = await etsiKirjaNimella('calibre_metadata.json');
        if (calibreLoc != null && await poistaTiedosto(calibreLoc)) {
          poistettu++;
        }
      } catch (_) {}
      return poistettu;
    }

    int poistettu = 0;
    try {
      Directory dir = Directory(suoraPolkuOverride ?? _directDirectoryPath);
      if (!await dir.exists() && Platform.isAndroid) {
        final alt = Directory('/sdcard/Books');
        if (await alt.exists()) dir = alt;
      }
      if (await dir.exists()) {
        final entities = dir.listSync(recursive: true);
        for (final entity in entities) {
          if (entity is File) {
            try {
              await entity.delete();
              poistettu++;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return poistettu;
  }

  Future<Directory> _haeSafValimuistiHakemisto() async {
    final tempDir = await getTemporaryDirectory();
    final cacheDir = Directory(p.join(tempDir.path, 'saf_books'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  void _siivoaSafValimuistiTaustalla(Directory cacheDir, {int maxTiedostoja = 12}) {
    Future(() async {
      try {
        final files = cacheDir
            .listSync()
            .whereType<File>()
            .map((f) => MapEntry(f, f.statSync().modified.millisecondsSinceEpoch))
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        if (files.length > maxTiedostoja) {
          for (final entry in files.skip(maxTiedostoja)) {
            try {
              await entry.key.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
    });
  }

  /// Purkaa puhtaan tiedostonimen joko tavallisesta polusta tai SAF content://-URI:sta.
  static String puraTiedostonimi(String location) {
    if (!location.startsWith('content://')) {
      return p.basename(location);
    }
    try {
      final decoded = Uri.decodeComponent(location);
      final slashIdx = decoded.lastIndexOf('/');
      final colonIdx = decoded.lastIndexOf(':');
      final idx = slashIdx > colonIdx ? slashIdx : colonIdx;
      if (idx >= 0 && idx + 1 < decoded.length) {
        return decoded.substring(idx + 1);
      }
    } catch (_) {}
    return p.basename(location);
  }

  /// Normalisoi kirjan sijainnin vakaaksi kanoniseksi avaimeksi lukukohdille,
  /// kirjanmerkeille ja TTS-tilalle.
  ///
  /// Jos Androidin ExternalStorageProviderin SAF-URI osoittaa sisäiseen muistiin
  /// (`primary:Books/kirja.pdf`), se normalisoidaan muotoon
  /// `/storage/emulated/0/Books/kirja.pdf` — näin lukutiedot ja kirjanmerkit
  /// säilyvät 100 % yhteensopivina vaihdettaessa suoraluvun ja SAF:n välillä!
  static String normalisoiTunniste(String location) {
    if (!location.startsWith('content://')) {
      return location;
    }
    try {
      final decoded = Uri.decodeComponent(location);
      final docMarker = '/document/';
      final docIdx = decoded.indexOf(docMarker);
      if (docIdx != -1) {
        final docId = decoded.substring(docIdx + docMarker.length);
        if (docId.startsWith('primary:')) {
          final rel = docId.substring('primary:'.length).replaceAll(RegExp(r'^/+'), '');
          return '/storage/emulated/0/$rel';
        }
      }
    } catch (_) {}
    return location;
  }

  static String mimeTypeTiedostonimelle(String tiedostonimi) {
    switch (p.extension(tiedostonimi).toLowerCase()) {
      case '.pdf':
        return 'application/pdf';
      case '.epub':
        return 'application/epub+zip';
      case '.mobi':
      case '.prc':
        return 'application/x-mobipocket-ebook';
      default:
        return 'application/octet-stream';
    }
  }

  static String _puraSafKansionNimi(String treeUri) {
    try {
      final decoded = Uri.decodeComponent(treeUri);
      final idx = decoded.indexOf('/tree/');
      if (idx != -1) {
        final treeId = decoded.substring(idx + '/tree/'.length);
        if (treeId.startsWith('primary:')) {
          return '/${treeId.substring('primary:'.length)}';
        }
        return treeId;
      }
    } catch (_) {}
    return treeUri;
  }
}
