import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'permission_helper.dart';

/// Active storage mode for the book folder.
enum BookStorageMode {
  /// Direct filesystem read and write (Android <= 10, Desktop, or MANAGE_EXTERNAL_STORAGE).
  direct,

  /// Android Storage Access Framework (ACTION_OPEN_DOCUMENT_TREE, Android 11+ / Google Play compatible).
  saf,
}

/// Unified description of a book file regardless of whether it is read
/// directly from disk or through SAF (content://).
class StoredBookFile {
  /// File address: filesystem path for direct access, content:// URI for SAF.
  final String location;

  /// File name including extension (e.g. "Kirja.epub").
  final String name;

  /// Relative path from the root of the book folder (e.g. "Scifi/Kirja.epub").
  final String relativePath;

  /// Last modified timestamp in milliseconds since epoch.
  final int lastModified;

  /// File size in bytes.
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

/// Hybrid storage service for books (SAF + direct access).
///
/// Behavior:
/// - Desktop / Android <= 10 (API <= 29): uses direct directory access (`/Books`).
/// - Android 11+ (API >= 30):
///   - If the user has selected a SAF folder and permission is valid -> uses SAF.
///   - If MANAGE_EXTERNAL_STORAGE is granted and no SAF folder is selected -> uses direct access.
///   - The user can switch between the SAF folder and direct access in settings.
///
/// Designed to be fully reusable in another Flutter app that writes books to
/// `/Books` (atomic `.part` -> rename writes and duplicate prevention without
/// Android's automatic `(1)` suffixes).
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

  /// Whether the device runs Android 11+ (API 30+), where SAF is the recommended default.
  bool get isAndroid11OrNewer => Platform.isAndroid && _androidSdkInt >= 30;

  /// User-friendly description of the active book folder for the UI.
  String get activeLocationLabel {
    if (isSafMode && _safTreeUri != null) {
      final decoded = _decodeSafFolderName(_safTreeUri!);
      return 'SAF: $decoded';
    }
    return _directDirectoryPath;
  }

  /// Initializes the hybrid storage service on app startup.
  Future<BookStorageMode> initialize(String oletusSuoraPolku) async {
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

    String? savedUri;
    String savedMode = 'auto';
    try {
      final prefs = await SharedPreferences.getInstance();
      savedUri = prefs.getString(_prefSafTreeUri);
      savedMode = prefs.getString(_prefMode) ?? 'auto';
    } catch (_) {}

    // Android <= 10 uses direct access unless the user explicitly selected SAF
    if (_androidSdkInt > 0 && _androidSdkInt < 30 && savedMode != 'saf') {
      _activeMode = BookStorageMode.direct;
      _initialized = true;
      return _activeMode;
    }

    // Verify that the saved SAF permission is still valid
    if (savedUri != null && savedUri.isNotEmpty) {
      final bool permissionValid = await _isSafPermissionValid(savedUri);
      if (permissionValid) {
        _safTreeUri = savedUri;
        if (savedMode == 'saf' || savedMode == 'auto') {
          _activeMode = BookStorageMode.saf;
          _initialized = true;
          return _activeMode;
        }
      } else {
        _safTreeUri = null;
      }
    }

    // If direct storage permission is granted (or older Android), use direct access
    final bool hasDirectAccess = await PermissionHelper.hasStoragePermission();
    if (hasDirectAccess || _androidSdkInt < 30) {
      _activeMode = BookStorageMode.direct;
    } else {
      _activeMode = BookStorageMode.direct;
    }

    _initialized = true;
    return _activeMode;
  }

  /// Whether either SAF permission or direct storage permission is available.
  Future<bool> isBookFolderAccessible() async {
    if (!Platform.isAndroid) return true;
    if (isSafMode && _safTreeUri != null) {
      return await _isSafPermissionValid(_safTreeUri!);
    }
    return await PermissionHelper.hasStoragePermission();
  }

  /// Opens the Android SAF folder picker (pre-navigated to the Books folder) and
  /// enables persistent SAF mode.
  Future<bool> selectSafFolder({String oletusAlikansio = 'Books'}) async {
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
      debugPrint('Failed to select SAF folder: $e');
      return false;
    }
  }

  /// Switches the storage mode back to direct filesystem access (`/Books`).
  Future<bool> switchToDirectAccess({bool pyydaOikeus = true}) async {
    if (Platform.isAndroid && pyydaOikeus) {
      final ok = await PermissionHelper.requestStoragePermission();
      if (!ok) return false;
    }
    _activeMode = BookStorageMode.direct;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefMode, 'direct');
    } catch (_) {}
    return true;
  }

  Future<bool> _isSafPermissionValid(String treeUri) async {
    try {
      final res = await _channel.invokeMethod<bool>('hasPersistedUriPermission', {
        'treeUri': treeUri,
      });
      return res == true;
    } catch (_) {
      return false;
    }
  }

  /// Lists all book files in the active book folder (SAF or direct access).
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

    // Direct read from disk
    final String dirPath = suoraPolkuOverride ?? _directDirectoryPath;
    if (dirPath.isEmpty) return [];
    Directory dir = Directory(dirPath);
    if (!await dir.exists() && Platform.isAndroid) {
      final alt = Directory('/sdcard/Books');
      if (await alt.exists()) dir = alt;
    }
    if (!await dir.exists()) return [];

    final List<StoredBookFile> results = [];
    final lowerExts = paatteet.map((e) => e.toLowerCase()).toSet();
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
        if (lowerExts.isNotEmpty && !lowerExts.contains(ext)) continue;

        int mod = 0;
        int size = 0;
        try {
          final stat = entity.statSync();
          mod = stat.modified.millisecondsSinceEpoch;
          size = stat.size;
        } catch (_) {}

        final rel = entity.path.length > baseLen ? entity.path.substring(baseLen) : name;
        results.add(StoredBookFile(
          location: entity.path,
          name: name,
          relativePath: rel,
          lastModified: mod,
          size: size,
        ));
      }
    } catch (e) {
      debugPrint('Error listing directory directly: $e');
    }

    return results;
  }

  /// Checks whether a book file with the same name already exists in the target folder.
  /// Returns the existing file's address (path or SAF URI) or null.
  Future<String?> findBookByName(String tiedostonimi, {String? suoraPolkuOverride}) async {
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

    final filePath = p.join(suoraPolkuOverride ?? _directDirectoryPath, tiedostonimi);
    if (await File(filePath).exists()) return filePath;
    if (Platform.isAndroid) {
      final alt = p.join('/sdcard/Books', tiedostonimi);
      if (await File(alt).exists()) return alt;
    }
    return null;
  }

  /// Checks whether the given book address (path or SAF URI) still exists.
  Future<bool> fileExists(String location) async {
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

  /// Gets the file's last modified timestamp in milliseconds.
  Future<int> getModifiedTime(String location) async {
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

  /// Reads the book file's contents as bytes (works for both direct paths and SAF URIs).
  Future<Uint8List> readBytes(String location) async {
    if (location.startsWith('content://')) {
      final Uint8List? bytes = await _channel.invokeMethod<Uint8List>('readBytes', {
        'documentUri': location,
      });
      if (bytes == null) {
        throw FileSystemException('Failed to read SAF file', location);
      }
      return bytes;
    }
    return await File(location).readAsBytes();
  }

  /// Prepares a local file path for the reader (e.g. pdfrx) or scanner.
  /// - In direct mode, returns the original path directly (0 copies).
  /// - In SAF mode, copies the file to the app cache (`cache/saf_books`) if needed
  ///   and reuses the cached copy if the file has not changed.
  Future<String> prepareReadableFile(
    String location, {
    String? tiedostonimi,
    int? muokkausaika,
  }) async {
    if (!location.startsWith('content://')) {
      return location;
    }

    final cacheDir = await _getSafCacheDirectory();
    final ext = p.extension(tiedostonimi ?? extractFileName(location)).toLowerCase();
    final safeExt = ext.isNotEmpty ? ext : '.bin';
    final int mtime = muokkausaika ?? await getModifiedTime(location);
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

    // Clean up older cached copies in the background so the cache does not grow unbounded
    _cleanupSafCacheInBackground(cacheDir, maxFiles: 12);

    return destPath;
  }

  /// Atomically writes a local file to the active book folder (.part -> final name).
  /// Returns the created file's address (path or SAF URI), or null if the file already exists
  /// and [ylikirjoita] is false.
  Future<String?> writeFileFromPath(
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
        'mimeType': mimeTypeForFileName(tiedostonimi),
        'overwrite': ylikirjoita,
      });
    }

    final targetFolder = suoraPolkuOverride ?? _directDirectoryPath;
    final dir = Directory(targetFolder);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final targetPath = p.join(targetFolder, tiedostonimi);
    final targetFile = File(targetPath);
    if (!ylikirjoita && await targetFile.exists()) {
      return null;
    }

    // Write to a .part file first, then rename to the final name
    final partPath = '$targetPath.part';
    final partFile = File(partPath);
    try {
      await File(lahdePolku).copy(partPath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetPath);
      return targetPath;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Atomically writes a byte array directly to the active book folder (.part -> final name).
  /// Especially useful in a companion writer Flutter app.
  Future<String?> writeBytes(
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
        'mimeType': mimeTypeForFileName(tiedostonimi),
        'overwrite': ylikirjoita,
      });
    }

    final targetFolder = suoraPolkuOverride ?? _directDirectoryPath;
    final dir = Directory(targetFolder);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final targetPath = p.join(targetFolder, tiedostonimi);
    final targetFile = File(targetPath);
    if (!ylikirjoita && await targetFile.exists()) {
      return null;
    }

    final partPath = '$targetPath.part';
    final partFile = File(partPath);
    try {
      await partFile.writeAsBytes(tavut, flush: true);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetPath);
      return targetPath;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Deletes a single book file (direct access or SAF).
  Future<bool> deleteFile(String location) async {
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

  /// Deletes all book files (as well as calibre_metadata.json) from the active book folder (SAF or direct access).
  Future<int> clearBookFolder({
    String? suoraPolkuOverride,
    List<String> paatteet = defaultBookExtensions,
  }) async {
    if (isSafMode && _safTreeUri != null) {
      int deletedCount = 0;
      try {
        final count = await _channel.invokeMethod<int>('clearDirectory', {
          'treeUri': _safTreeUri,
          'extensions': paatteet,
        });
        deletedCount = count ?? 0;
      } catch (_) {}
      // Also delete calibre_metadata.json if present, so SAF matches direct access
      try {
        final calibreLoc = await findBookByName('calibre_metadata.json');
        if (calibreLoc != null && await deleteFile(calibreLoc)) {
          deletedCount++;
        }
      } catch (_) {}
      return deletedCount;
    }

    int deletedCount = 0;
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
              deletedCount++;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return deletedCount;
  }

  Future<Directory> _getSafCacheDirectory() async {
    final tempDir = await getTemporaryDirectory();
    final cacheDir = Directory(p.join(tempDir.path, 'saf_books'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  void _cleanupSafCacheInBackground(Directory cacheDir, {int maxFiles = 12}) {
    Future(() async {
      try {
        final files = cacheDir
            .listSync()
            .whereType<File>()
            .map((f) => MapEntry(f, f.statSync().modified.millisecondsSinceEpoch))
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        if (files.length > maxFiles) {
          for (final entry in files.skip(maxFiles)) {
            try {
              await entry.key.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
    });
  }

  /// Extracts a clean file name from either a regular path or a SAF content:// URI.
  static String extractFileName(String location) {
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

  /// Normalizes a book's location into a stable canonical key for reading positions,
  /// bookmarks, and TTS state.
  ///
  /// If an Android ExternalStorageProvider SAF URI points to internal storage
  /// (`primary:Books/kirja.pdf`), it is normalized to
  /// `/storage/emulated/0/Books/kirja.pdf` so reading data and bookmarks remain
  /// 100% compatible when switching between direct access and SAF.
  static String normalizeIdentifier(String location) {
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

  static String mimeTypeForFileName(String tiedostonimi) {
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

  static String _decodeSafFolderName(String treeUri) {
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
