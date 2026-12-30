import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../data/indexed_book_scanner.dart';
import 'book_storage_service.dart';
import 'mobi_to_epub_converter.dart';
import 'screen_wake_helper.dart';
import 'text_encoding_helper.dart';

/// Details of a rejected/skipped book during import
class SkippedBook {
  final String title;
  final String reason;
  SkippedBook(this.title, this.reason);
}

/// Import phases
enum ImportPhase { copying, indexing, completed, error }

/// Real-time import progress state
class BookImportProgress {
  final ImportPhase phase;
  final int current;
  final int total;
  final String currentItemName;
  final String statusText;
  final bool isRunning;
  final List<SkippedBook> skipped;
  final int importedCount;

  const BookImportProgress({
    required this.phase,
    required this.current,
    required this.total,
    required this.currentItemName,
    required this.statusText,
    required this.isRunning,
    this.skipped = const [],
    this.importedCount = 0,
  });

  double get progressRatio => total > 0 ? (current / total).clamp(0.0, 1.0) : 0.0;
  int get progressPercent => (progressRatio * 100).toInt();
}

/// Final result of an import operation
class BookImportResult {
  final int importedCount;
  final List<SkippedBook> skipped;
  final List<IndexedBook> updatedBooks;

  const BookImportResult({
    required this.importedCount,
    required this.skipped,
    required this.updatedBooks,
  });
}

/// GUI-independent bulk book import service (Singleton).
///
/// Handles file copying, duplicate checks, and background
/// IndexedBookScanner metadata and cover scanning without freezing the UI.
class BookImportService {
  BookImportService._();
  static final BookImportService instance = BookImportService._();

  final ValueNotifier<BookImportProgress?> progressNotifier = ValueNotifier(null);

  bool _isCancelled = false;

  bool get isImporting => progressNotifier.value?.isRunning ?? false;

  /// Resets the progress notification (e.g., when the user dismisses the banner)
  void resetState() {
    if (!isImporting) {
      progressNotifier.value = null;
    }
  }

  /// Cancels the ongoing import
  void cancel() {
    _isCancelled = true;
  }

  /// Imports the selected file paths into the target directory
  Future<BookImportResult> importFiles({
    required List<String> tiedostoPolut,
    required String kohdeHakemisto,
    List<IndexedBook>? nykyisetKirjat,
  }) async {
    if (isImporting) {
      return BookImportResult(
        importedCount: 0,
        skipped: [SkippedBook('Kaikki', 'Tuonti on jo käynnissä')],
        updatedBooks: nykyisetKirjat ?? [],
      );
    }

    _isCancelled = false;
    final List<SkippedBook> skipped = [];
    int lisatytMaara = 0;
    final int totalFiles = tiedostoPolut.length;

    if (totalFiles == 0) {
      return BookImportResult(importedCount: 0, skipped: [], updatedBooks: nykyisetKirjat ?? []);
    }

    await ScreenWakeHelper.setKeepScreenOn(true);
    try {
      // Ensure the target directory exists (in direct file mode)
      if (!BookStorageService.instance.isSafMode) {
        final kohdeDir = Directory(kohdeHakemisto);
        if (!await kohdeDir.exists()) {
          await kohdeDir.create(recursive: true);
        }
      }

      // Fetch current books for duplicate checking
      List<IndexedBook> vertailuKirjat = nykyisetKirjat ?? await IndexedBookScanner.lueIndeksi();
      final Set<String> tuodutTiedostonimet = {};
      final Set<String> tuodutNimikkeet = {};
      final Map<String, ({String originalName, String sourceDir, String sourceUrl})> tuodutLahteet = {};
      final String normalizedTargetDir = p.normalize(kohdeHakemisto);

      // ── PHASE 1: File verification and copying ──
      for (int i = 0; i < totalFiles; i++) {
        if (_isCancelled) {
          skipped.add(SkippedBook('Loput tiedostot', 'Käyttäjä keskeytti tuonnin'));
          break;
        }

        final lahdePolku = tiedostoPolut[i];
        final bool onMobi = MobiToEpubConverter.isMobiFile(lahdePolku);
        final fileName = p.basename(lahdePolku);
        final nimiIlmanPaatetta = TextEncodingHelper.fixEncodingErrors(p.basenameWithoutExtension(fileName));
        final String kohdeTiedostonimi = onMobi ? '$nimiIlmanPaatetta.epub' : fileName;
        final String kohdeNimiLower = kohdeTiedostonimi.toLowerCase();
        final kohdePolku = p.join(kohdeHakemisto, kohdeTiedostonimi);
        final String normSourcePath = p.normalize(lahdePolku);
        final String normTargetPath = p.normalize(kohdePolku);

        progressNotifier.value = BookImportProgress(
          phase: ImportPhase.copying,
          current: i + 1,
          total: totalFiles,
          currentItemName: fileName,
          statusText: onMobi
              ? 'Muunnetaan MOBI -> EPUB (${i + 1} / $totalFiles)...'
              : 'Kopioidaan tiedostoja (${i + 1} / $totalFiles)...',
          isRunning: true,
          skipped: List.unmodifiable(skipped),
          importedCount: lisatytMaara,
        );

        // Skip files that are already located in the target folder
        if (normSourcePath == normTargetPath ||
            p.dirname(normSourcePath) == normalizedTargetDir) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, 'Tiedosto on jo kohdekansiossa'));
          continue;
        }

        // Block re-importing books that were marked as deleted by the user
        final bool isUserDeleted = vertailuKirjat.any((k) =>
            k.isDeletedByUser &&
            (k.path == kohdePolku ||
                BookStorageService.normalizeIdentifier(k.path) ==
                    BookStorageService.normalizeIdentifier(kohdePolku) ||
                BookStorageService.extractFileName(k.path).toLowerCase() ==
                    kohdeNimiLower));
        if (isUserDeleted) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, 'Poistettu aiemmin käyttäjän toimesta'));
          continue;
        }

        // a) Duplicate file check against current import batch and library index
        if (tuodutTiedostonimet.contains(kohdeNimiLower)) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, 'Sama tiedostonimi on jo tuontierässä'));
          continue;
        }

        final bool hasDuplicateFileInLibrary = vertailuKirjat.any((k) =>
            !k.isDeletedByUser &&
            (k.path == kohdePolku ||
                BookStorageService.normalizeIdentifier(k.path) ==
                    BookStorageService.normalizeIdentifier(kohdePolku) ||
                BookStorageService.extractFileName(k.path).toLowerCase() == kohdeNimiLower));
        if (hasDuplicateFileInLibrary) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, 'Sama tiedostonimi on jo kirjastossa'));
          continue;
        }

        // Duplicate file check physically in target (SAF or direct file mode)
        final String? olemassa = await BookStorageService.instance.findBookByName(
          kohdeTiedostonimi,
          suoraPolkuOverride: kohdeHakemisto,
        );
        if (olemassa != null) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, 'Tiedosto on jo olemassa'));
          continue;
        }

        // b) Duplicate title check from book metadata (same normalization as BookSearchService)
        final String? metaTitle = await IndexedBookScanner.extractTitleForImport(File(lahdePolku));
        final String effectiveTitle = (metaTitle != null && metaTitle.trim().isNotEmpty)
            ? metaTitle.trim()
            : nimiIlmanPaatetta;
        final String normEffectiveTitle = _normalizeTitle(effectiveTitle);
        final String normFileStem = _normalizeTitle(nimiIlmanPaatetta);

        if (normEffectiveTitle.isNotEmpty) {
          if (tuodutNimikkeet.contains(normEffectiveTitle)) {
            skipped.add(
              SkippedBook(
                effectiveTitle,
                'Samanniminen kirja on jo tuontierässä (metatieto)',
              ),
            );
            continue;
          }

          final bool hasDuplicateTitleInLibrary = vertailuKirjat.any((k) {
            if (k.isDeletedByUser) return false;
            final existingTitle = _normalizeTitle(k.title);
            if (existingTitle.isEmpty) return false;
            return existingTitle == normEffectiveTitle ||
                (normFileStem.isNotEmpty && existingTitle == normFileStem);
          });
          if (hasDuplicateTitleInLibrary) {
            final reason = (metaTitle != null && metaTitle.trim().isNotEmpty)
                ? 'Samanniminen kirja on jo kirjastossa (metatieto: "$effectiveTitle")'
                : 'Kirja on jo kirjastossa';
            skipped.add(SkippedBook(effectiveTitle, reason));
            continue;
          }
        }

        // Physical processing: MOBI is converted to EPUB first, others copied atomically (.part -> final)
        try {
          String? kirjoitettu;
          if (onMobi) {
            if (BookStorageService.instance.isSafMode) {
              final tempDir = await getTemporaryDirectory();
              final tempEpub = p.join(
                tempDir.path,
                'import_${DateTime.now().millisecondsSinceEpoch}_$kohdeTiedostonimi',
              );
              try {
                await MobiToEpubConverter.convertToEpub(
                  File(lahdePolku),
                  kohdeEpubPolku: tempEpub,
                );
                kirjoitettu = await BookStorageService.instance.writeFileFromPath(
                  tempEpub,
                  kohdeTiedostonimi,
                );
              } finally {
                final f = File(tempEpub);
                if (await f.exists()) {
                  try {
                    await f.delete();
                  } catch (_) {}
                }
              }
            } else {
              await MobiToEpubConverter.convertToEpub(
                File(lahdePolku),
                kohdeEpubPolku: kohdePolku,
              );
              kirjoitettu = await File(kohdePolku).exists() ? kohdePolku : null;
            }
          } else {
            kirjoitettu = await BookStorageService.instance.writeFileFromPath(
              lahdePolku,
              kohdeTiedostonimi,
              suoraPolkuOverride: kohdeHakemisto,
            );
          }
          if (kirjoitettu != null) {
            tuodutTiedostonimet.add(kohdeNimiLower);
            tuodutLahteet[kohdeNimiLower] = (
              originalName: fileName,
              sourceDir: p.dirname(lahdePolku),
              sourceUrl: lahdePolku,
            );
            if (normEffectiveTitle.isNotEmpty) {
              tuodutNimikkeet.add(normEffectiveTitle);
            }
            lisatytMaara++;
          } else {
            skipped.add(SkippedBook(effectiveTitle, 'Tiedosto on jo olemassa'));
          }
        } catch (e) {
          skipped.add(SkippedBook(nimiIlmanPaatetta, onMobi ? 'MOBI-muunnos epäonnistui: $e' : 'Kopiointivirhe: $e'));
        }

        // Give the UI thread a chance to render a frame smoothly
        await Future.delayed(const Duration(milliseconds: 10));
      }

      // ── PHASE 2: Indexing and cover generation ──
      List<IndexedBook> paivitetytKirjat = vertailuKirjat;

      if (lisatytMaara > 0 || await IndexedBookScanner.checkForChangesInBackground(kohdeHakemisto, vertailuKirjat)) {
        progressNotifier.value = BookImportProgress(
          phase: ImportPhase.indexing,
          current: 0,
          total: totalFiles,
          currentItemName: '',
          statusText: 'Luodaan kansikuvia ja luetaan tietoja...',
          isRunning: true,
          skipped: List.unmodifiable(skipped),
          importedCount: lisatytMaara,
        );

        paivitetytKirjat = await IndexedBookScanner.odotaUudelleenSkannaus(
          kohdeHakemisto,
          onProgress: (current, total, bookName, phase) {
            progressNotifier.value = BookImportProgress(
              phase: ImportPhase.indexing,
              current: current,
              total: total,
              currentItemName: bookName,
              statusText: 'Käsitellään kirjaa $current / $total...',
              isRunning: true,
              skipped: List.unmodifiable(skipped),
              importedCount: lisatytMaara,
            );
          },
        );
        if (tuodutLahteet.isNotEmpty) {
          paivitetytKirjat = await IndexedBookScanner.saveImportOrigins(tuodutLahteet);
        }
      }

      // ── PHASE 3: Completed ──
      final result = BookImportResult(
        importedCount: lisatytMaara,
        skipped: skipped,
        updatedBooks: paivitetytKirjat,
      );

      progressNotifier.value = BookImportProgress(
        phase: ImportPhase.completed,
        current: totalFiles,
        total: totalFiles,
        currentItemName: '',
        statusText: lisatytMaara > 0
            ? 'Valmis: $lisatytMaara uutta kirjaa tuotu onnistuneesti!'
            : 'Valmis: Ei uusia tuotuja kirjoja.',
        isRunning: false,
        skipped: List.unmodifiable(skipped),
        importedCount: lisatytMaara,
      );

      return result;
    } finally {
      await ScreenWakeHelper.setKeepScreenOn(false);
    }
  }

  static String _normalizeTitle(String title) {
    return title.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  }

  /// Resilient recursive directory walk that skips unreadable subfolders
  /// (e.g. Android/data), hidden files/dirs, temp files, and the target folder itself.
  static List<String> _collectBookFilesRecursively(
    Directory rootDir, {
    required String targetDirPath,
    required List<SkippedBook> folderWarnings,
  }) {
    final List<String> foundPaths = [];
    final String normalizedTarget = p.normalize(targetDirPath);
    final List<Directory> stack = [rootDir];

    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      final normCurrent = p.normalize(current.path);
      if (normCurrent == normalizedTarget) continue;

      List<FileSystemEntity> entities;
      try {
        entities = current.listSync(recursive: false, followLinks: false);
      } catch (e) {
        folderWarnings.add(SkippedBook(current.path, 'Ei lukuoikeutta kansioon: $e'));
        continue;
      }

      for (final entity in entities) {
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;

        if (entity is Directory) {
          stack.add(entity);
        } else if (entity is File) {
          final lower = name.toLowerCase();
          if (lower.endsWith('.part') || lower.endsWith('.tmp')) continue;
          final ext = p.extension(lower);
          if (ext == '.pdf' || ext == '.epub' || ext == '.mobi' || ext == '.prc') {
            foundPaths.add(entity.path);
          }
        }
      }
    }

    foundPaths.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return foundPaths;
  }

  /// Imports all .pdf, .epub, and .mobi books from an entire folder
  Future<BookImportResult> importFromFolder({
    required String lahdeKansio,
    required String kohdeHakemisto,
    List<IndexedBook>? nykyisetKirjat,
  }) async {
    if (lahdeKansio.startsWith('content://')) {
      final msg = 'Järjestelmän palauttamaa sisältökansiota ei voida lukea suoraan: $lahdeKansio. '
          'Käytä paikallista tallennustilaa tai valitse tiedostot yksitellen.';
      final skipped = [SkippedBook(lahdeKansio, msg)];
      progressNotifier.value = BookImportProgress(
        phase: ImportPhase.error,
        current: 0,
        total: 0,
        currentItemName: '',
        statusText: 'Kansion tuonti epäonnistui',
        isRunning: false,
        skipped: List.unmodifiable(skipped),
      );
      return BookImportResult(
        importedCount: 0,
        skipped: skipped,
        updatedBooks: nykyisetKirjat ?? [],
      );
    }

    final dir = Directory(lahdeKansio);
    if (!await dir.exists()) {
      final skipped = [SkippedBook(lahdeKansio, 'Kansiota ei löydy')];
      progressNotifier.value = BookImportProgress(
        phase: ImportPhase.error,
        current: 0,
        total: 0,
        currentItemName: '',
        statusText: 'Kansiota ei löydy',
        isRunning: false,
        skipped: List.unmodifiable(skipped),
      );
      return BookImportResult(
        importedCount: 0,
        skipped: skipped,
        updatedBooks: nykyisetKirjat ?? [],
      );
    }

    final List<SkippedBook> folderWarnings = [];
    final List<String> loydetytPolut = _collectBookFilesRecursively(
      dir,
      targetDirPath: kohdeHakemisto,
      folderWarnings: folderWarnings,
    );

    if (loydetytPolut.isEmpty) {
      progressNotifier.value = BookImportProgress(
        phase: ImportPhase.completed,
        current: 0,
        total: 0,
        currentItemName: '',
        statusText: 'Kansiosta ei löytynyt .pdf / .epub / .mobi -kirjoja.',
        isRunning: false,
        skipped: List.unmodifiable(folderWarnings),
      );
      return BookImportResult(
        importedCount: 0,
        skipped: folderWarnings,
        updatedBooks: nykyisetKirjat ?? [],
      );
    }

    final result = await importFiles(
      tiedostoPolut: loydetytPolut,
      kohdeHakemisto: kohdeHakemisto,
      nykyisetKirjat: nykyisetKirjat,
    );
    if (folderWarnings.isEmpty) return result;

    return BookImportResult(
      importedCount: result.importedCount,
      skipped: [...folderWarnings, ...result.skipped],
      updatedBooks: result.updatedBooks,
    );
  }
}
