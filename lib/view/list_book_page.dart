import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

// Import previously created service classes and reader views
import '../data/indexed_book_scanner.dart';
import '../util/app_locale_service.dart';
import '../util/backup_service.dart';
import '../util/book_import_service.dart';
import '../util/book_search_service.dart';
import '../util/book_storage_service.dart';
import '../util/book_tts_service.dart';
import '../util/permission_helper.dart';
import '../util/reading_position_service.dart';
import 'book_item_dialogs.dart';
import 'package:permission_handler/permission_handler.dart';
import 'pdf_page.dart';
import 'epub_page.dart';
import 'book_search_page.dart';
import 'collections_page.dart';
import 'local_file_picker_page.dart';

enum BookSortCriteria {
  lastRead('Lukuajankohta'),
  title('Nimi'),
  author('Kirjailija'),
  importDate('Tuontiaika'),
  publishDate('Julkaisuaika/-vuosi'),
  publisher('Kustantaja'),
  tags('Tagi / Aihe'),
  series('Sarja');

  final String label;
  const BookSortCriteria(this.label);
}

enum BookshelfStatusFilter {
  all('Kaikki'),
  inProgress('Kesken'),
  favorites('Suosikit'),
  finished('Luetut');

  final String label;
  const BookshelfStatusFilter(this.label);
}

class ListBookPage extends StatefulWidget {
  final String directoryPath;

  const ListBookPage({super.key, required this.directoryPath});

  @override
  State<ListBookPage> createState() => _ListBookPageState();
}

class _ListBookPageState extends State<ListBookPage> with WidgetsBindingObserver {
  List<IndexedBook> _books = [];
  List<SkippedBook> _skippedBooks = [];
  bool _isInitialLoading = true;
  bool _isScanningInBackground = false;
  bool _isCheckingOnResume = false;
  StreamSubscription<BookScanEvent>? _scanSubscription;
  BookScanEvent? _activeScanEvent;

  // Sorting, reading status filtering, and user collections
  BookSortCriteria _selectedSort = BookSortCriteria.lastRead;
  bool _sortAscending = false;
  BookshelfStatusFilter _statusFilter = BookshelfStatusFilter.all;
  String? _selectedCollection;
  List<String> _userCollections = [];
  static const String _collectionsPrefKey = 'user_book_collections_v1';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BookImportService.instance.progressNotifier.addListener(_onImportProgressChanged);
    _scanSubscription = IndexedBookScanner.scanEvents.listen(_onBookScanEvent);
    _loadUserCollections();
    _startAutomaticLoad();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkForChangesOnResume();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      IndexedBookScanner.exportReadBooksJson();
    }
  }

  /// When the user returns to the app from another app (e.g., a file manager
  /// or ReceiveCalibreBooks cleared/modified the /Books folder), check for
  /// changes and automatically sync the bookshelf.
  Future<void> _checkForChangesOnResume() async {
    if (!mounted ||
        _isScanningInBackground ||
        _isCheckingOnResume ||
        BookImportService.instance.isImporting) {
      return;
    }
    // If a book reader view or similar is on top, don't sync in the background while reading
    if (ModalRoute.of(context)?.isCurrent != true) return;

    _isCheckingOnResume = true;
    try {
      final int importedRead =
          await IndexedBookScanner.importReadBooksJsonIfNewer();
      if (importedRead > 0 && mounted) {
        await _loadUserCollections();
      }
      final bool hasChanged = await IndexedBookScanner.checkForChangesInBackground(
        widget.directoryPath,
        _books,
      );
      if ((importedRead > 0 || hasChanged) &&
          mounted &&
          !_isScanningInBackground &&
          !BookImportService.instance.isImporting) {
        await _startAutomaticLoad();
      }
    } catch (_) {
    } finally {
      _isCheckingOnResume = false;
    }
  }

  Future<void> _loadUserCollections() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_collectionsPrefKey) ?? [];
      if (mounted) {
        setState(() {
          _userCollections = List<String>.from(saved);
        });
      }
    } catch (_) {}
  }

  Future<void> _saveUserCollections() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_collectionsPrefKey, _userCollections);
    } catch (_) {}
  }

  List<String> _getAllCollections() {
    final Set<String> all = {..._userCollections};
    for (final book in _books) {
      all.addAll(book.collections);
    }
    final list = all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  }

  Future<void> _openCollectionsPage() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => CollectionsPage(
          books: _books,
          userCollections: _userCollections,
          onCollectionsChanged: (updated) {
            if (!mounted) return;
            setState(() {
              _userCollections = updated;
              if (_selectedCollection != null &&
                  !_getAllCollections().contains(_selectedCollection)) {
                _selectedCollection = null;
              }
            });
            _saveUserCollections();
          },
          onBooksUpdated: () {
            if (!mounted) return;
            setState(() {});
          },
        ),
      ),
    );
    if (mounted) {
      setState(() {});
    }
  }

  /// Opens a collection selection menu on long-press to attach [book] to a collection.
  /// Checks if the book is already in the chosen collection and avoids duplicates.
  Future<void> _showAddToCollectionMenu(IndexedBook book) async {
    await BookItemDialogs.showAddToCollectionMenu(
      context: context,
      book: book,
      collections: _getAllCollections(),
      onEdit: () => _showEditDialog(book),
      onCreateNewCollection: _showNewCollectionDialog,
      onBookUpdated: () {
        if (mounted) {
          setState(() {});
        }
      },
    );
  }

  Future<void> _showNewCollectionDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Uusi kokoelma / hylly'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Esim. Tekniikka, Romaanit...',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Peruuta')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Lisää'),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 250), ctrl.dispose);
    if (name != null && name.isNotEmpty && mounted) {
      if (!_userCollections.contains(name)) {
        setState(() {
          _userCollections.add(name);
          _selectedCollection = name;
          _statusFilter = BookshelfStatusFilter.all;
        });
        await _saveUserCollections();
        await IndexedBookScanner.touchCollectionTimestamp(name);
      } else {
        setState(() {
          _selectedCollection = name;
          _statusFilter = BookshelfStatusFilter.all;
        });
      }
    }
  }

  Future<void> _exportBackup() async {
    try {
      final jsonStr = await BookBackupService.createBackupJson(kirjat: _books);
      final now = DateTime.now();
      String pad(int n) => n.toString().padLeft(2, '0');
      final fileName =
          'fepubreader_backup_${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}.json';

      String? savedPath;
      try {
        final Uri? savedUri = await FilePicker.saveFile(
          dialogTitle: 'Tallenna varmuuskopio (JSON)',
          fileName: fileName,
          mimeType: 'application/json',
          bytes: Uint8List.fromList(utf8.encode(jsonStr)),
        );
        if (savedUri != null) {
          savedPath = savedUri.toString();
        }
      } catch (_) {}

      if (savedPath == null || savedPath.isEmpty) {
        final filesDir = await IndexedBookScanner.getAppFilesDirectory();
        final fallbackFile = File(p.join(filesDir.path, fileName));
        await fallbackFile.writeAsString(jsonStr);
        savedPath = fallbackFile.path;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Varmuuskopio tallennettu: $savedPath'),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 5),
            action: SnackBarAction(
              label: 'Kopioi JSON',
              textColor: Colors.white,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: jsonStr));
              },
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Varmuuskopion vienti epäonnistui: $e'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    }
  }

  Future<void> _restoreBackup() async {
    try {
      final List<PlatformFile> files = await FilePicker.pickFiles(
        dialogTitle: 'Valitse fepubreader-varmuuskopiotiedosto (.json)',
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (files.isEmpty) return;

      final pickedPath = files.first.path;
      if (pickedPath == null || pickedPath.isEmpty) return;
      final jsonStr = await File(pickedPath).readAsString();

      final result = await BookBackupService.restoreBackupJson(jsonStr);
      await _loadUserCollections();
      final updatedBooks = await IndexedBookScanner.lueIndeksi();
      if (mounted) {
        setState(() {
          _books = updatedBooks;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Varmuuskopio palautettu: ${result.booksUpdated} kirjaa, ${result.prefsCount} asetusta/lukukohtaa.',
            ),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Varmuuskopion palautus epäonnistui: $e'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    }
  }

  void _onBookScanEvent(BookScanEvent event) {
    if (!mounted) return;
    setState(() {
      if (event.latestScannedBook != null || !event.isScanning || _books.isEmpty) {
        _books = List.from(event.books);
      }
      _isInitialLoading = false;
      _isScanningInBackground = event.isScanning;
      _activeScanEvent = event.isScanning ? event : null;
    });
  }

  void _onImportProgressChanged() {
    final progress = BookImportService.instance.progressNotifier.value;
    if (progress != null && !progress.isRunning && mounted) {
      _startAutomaticLoad();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanSubscription?.cancel();
    BookImportService.instance.progressNotifier.removeListener(_onImportProgressChanged);
    super.dispose();
  }

  // Two-phase automatic load:
  // 1. Display the saved kirja_indeksi.json immediately without blocking the UI.
  // 2. Sync the /Books directory in the background and update the shelf as scan events arrive.
  Future<void> _startAutomaticLoad() async {
    final oldIndex = await IndexedBookScanner.lueIndeksi();

    if (mounted) {
      setState(() {
        _books = oldIndex;
        _isInitialLoading = false;
        _isScanningInBackground = true;
      });
    }

    if (Platform.isAndroid &&
        !BookStorageService.instance.isSafMode &&
        !await PermissionHelper.hasStoragePermission()) {
      await PermissionHelper.requestStoragePermission();
    }

    try {
      var updatedList =
          await IndexedBookScanner.synkronoiKirjahakemisto(widget.directoryPath);

      // After syncing book files into the index (and ensuring storage permission),
      // import any updated reading positions and collections from /Books/read_books.json
      // so newly arrived books and collections are both visible in the combo immediately.
      final int importedRead = await IndexedBookScanner.importReadBooksJsonIfNewer(
        directDirOverride:
            BookStorageService.instance.isSafMode ? null : widget.directoryPath,
        ignoreStamp: true,
      );
      if (importedRead > 0) {
        updatedList = await IndexedBookScanner.lueIndeksi();
      }
      await _loadUserCollections();

      if (mounted) {
        setState(() {
          _books = updatedList;
          _isScanningInBackground = false;
          _activeScanEvent = null;
        });
      }
    } catch (e) {
      debugPrint('Error during automatic bookshelf load: $e');
      if (mounted) {
        setState(() {
          _isScanningInBackground = false;
          _activeScanEvent = null;
        });
      }
    }
  }

  // Menu for importing new books: choose between local storage and Google Drive
  Future<void> _showAddBooksSheet() async {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.add_circle, color: Colors.blueAccent),
                  const SizedBox(width: 8),
                  const Text(
                    'Tuo kirjoja /Books-kansioon',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.help_outline, color: Colors.blueAccent),
                    tooltip: 'Käyttöohje',
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showHelpDialog();
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Sulje',
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Text(
                'Valitse tallennustila ja tuontitapa:',
                style: TextStyle(fontSize: 13, color: Colors.blueGrey),
              ),
              const SizedBox(height: 12),

              // SECTION 1: LOCAL STORAGE
              Container(
                decoration: BoxDecoration(
                  color: Colors.blue.shade50.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.blue.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      child: Row(
                        children: [
                          Icon(Icons.phone_android, size: 18, color: Colors.blue.shade800),
                          const SizedBox(width: 6),
                          Text(
                            'Paikallinen tallennustila (Sisäinen muisti)',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.blue.shade900),
                          ),
                        ],
                      ),
                    ),
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Colors.blue.shade100,
                        child: Icon(Icons.file_open, color: Colors.blue.shade800, size: 20),
                      ),
                      title: const Text('Valitse tiedostoja (.pdf, .epub, .mobi)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: const Text('Selaa laitteen kansioita ja valitse kirjat Valmis-painikkeella', style: TextStyle(fontSize: 12)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.pop(ctx);
                        _importFromLocalStorage(isFolder: false);
                      },
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Colors.amber.shade100,
                        child: Icon(Icons.folder_copy, color: Colors.amber.shade900, size: 20),
                      ),
                      title: const Text('Valitse kokonainen kansio', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: const Text('Selaa laitteelta kansio ja tuo kaikki sen kirjat Valmis-painikkeella', style: TextStyle(fontSize: 12)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.pop(ctx);
                        _importFromLocalStorage(isFolder: true);
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // SECTION 2: GOOGLE DRIVE AND SYSTEM STORAGE
              Container(
                decoration: BoxDecoration(
                  color: Colors.green.shade50.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.green.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      child: Row(
                        children: [
                          Icon(Icons.cloud, size: 18, color: Colors.green.shade800),
                          const SizedBox(width: 6),
                          Text(
                            'Google Drive & Järjestelmän selain',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.green.shade900),
                          ),
                        ],
                      ),
                    ),
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Colors.green.shade100,
                        child: Icon(Icons.cloud_upload, color: Colors.green.shade800, size: 20),
                      ),
                      title: const Text('Google Drive / Pilvitiedostot', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: const Text('Valitse tiedostoja Google Drivesta tai järjestelmän selaimesta', style: TextStyle(fontSize: 12)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.pop(ctx);
                        _importFromGoogleDrive(isFolder: false);
                      },
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Colors.teal.shade100,
                        child: Icon(Icons.cloud_sync, color: Colors.teal.shade800, size: 20),
                      ),
                      title: const Text('Google Drive / Pilvikansio', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: const Text('Valitse kansio Google Drivesta tai järjestelmän selaimesta', style: TextStyle(fontSize: 12)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.pop(ctx);
                        _importFromGoogleDrive(isFolder: true);
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  // 1A. Import from local storage (internal storage browser + Done button)
  Future<void> _importFromLocalStorage({required bool isFolder}) async {
    if (Platform.isAndroid && !await PermissionHelper.hasStoragePermission()) {
      if (BookStorageService.instance.isSafMode) {
        if (!mounted) return;
        await _importFromGoogleDrive(isFolder: isFolder);
        return;
      }
      final granted = await PermissionHelper.requestStoragePermission();
      if (!granted) {
        if (!mounted) return;
        await _importFromGoogleDrive(isFolder: isFolder);
        return;
      }
    }

    if (!mounted) return;

    if (!isFolder) {
      final List<String>? selectedPaths = await Navigator.push<List<String>>(
        context,
        MaterialPageRoute(
          builder: (_) => const LocalFilePickerPage(isFolderPicker: false),
        ),
      );

      if (selectedPaths != null && selectedPaths.isNotEmpty) {
        await _executeFileImport(selectedPaths);
      }
    } else {
      final String? selectedFolder = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder: (_) => const LocalFilePickerPage(isFolderPicker: true),
        ),
      );

      if (selectedFolder != null && selectedFolder.isNotEmpty) {
        await _executeFolderImport(selectedFolder);
      }
    }
  }

  // 1B. Import from Google Drive / system browser + Done confirmation button
  Future<void> _importFromGoogleDrive({required bool isFolder}) async {
    if (!isFolder) {
      final List<PlatformFile> files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'epub', 'mobi', 'prc'],
      );

      if (files.isEmpty || !mounted) return;
      final paths = files.map((f) => f.path).whereType<String>().toList();
      if (paths.isEmpty) return;

      // Show selected files and Done confirmation button
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (dlgCtx) => AlertDialog(
          title: Row(
            children: const [
              Icon(Icons.cloud_done, color: Colors.green),
              SizedBox(width: 8),
              Text('Google Drive / Valinta', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Valittu ${paths.length} kirjaa tuotavaksi /Books-kansioon:'),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: paths.map((p) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2.0),
                      child: Text('• ${p.split('/').last}', style: const TextStyle(fontSize: 12)),
                    )).toList(),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Peruuta'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
              icon: const Icon(Icons.check_circle, size: 18),
              label: Text('Valmis (${paths.length})'),
              onPressed: () => Navigator.pop(dlgCtx, true),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        await _executeFileImport(paths);
      }
    } else {
      final String? selectedDir = await FilePicker.getDirectoryPath();
      if (selectedDir == null || selectedDir.isEmpty || !mounted) return;

      // Show selected folder and Done confirmation button
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (dlgCtx) => AlertDialog(
          title: Row(
            children: const [
              Icon(Icons.cloud_done, color: Colors.green),
              SizedBox(width: 8),
              Text('Google Drive / Valittu kansio', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Tuodaanko kaikki kirjat valitusta kansiosta /Books-hakemistoon?'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(6)),
                child: Text(selectedDir, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Peruuta'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
              icon: const Icon(Icons.check_circle, size: 18),
              label: const Text('Valmis – Tuo kansio'),
              onPressed: () => Navigator.pop(dlgCtx, true),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        await _executeFolderImport(selectedDir);
      }
    }
  }

  Future<void> _executeFileImport(List<String> paths) async {
    final importResult = await BookImportService.instance.importFiles(
      tiedostoPolut: paths,
      kohdeHakemisto: widget.directoryPath,
      nykyisetKirjat: _books,
    );

    if (mounted) {
      setState(() {
        _books = importResult.updatedBooks;
        _skippedBooks = List.from(importResult.skipped);
      });

      if (importResult.importedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              importResult.skipped.isNotEmpty
                  ? '${importResult.importedCount} kirjaa lisätty /Books-kansioon (${importResult.skipped.length} ohitettu).'
                  : '${importResult.importedCount} kirjaa lisätty /Books-kansioon!',
            ),
          ),
        );
      } else if (importResult.skipped.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ei uusia kirjoja tuotu (${importResult.skipped.length} ohitettu).'),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ei uusia .pdf / .epub / .mobi -kirjoja tuotavaksi.'),
          ),
        );
      }

      if (importResult.skipped.isNotEmpty) {
        _showSkippedBooksPage();
      }
    }
  }

  Future<void> _executeFolderImport(String folderPath) async {
    final importResult = await BookImportService.instance.importFromFolder(
      lahdeKansio: folderPath,
      kohdeHakemisto: widget.directoryPath,
      nykyisetKirjat: _books,
    );

    if (mounted) {
      setState(() {
        _books = importResult.updatedBooks;
        _skippedBooks = List.from(importResult.skipped);
      });

      if (importResult.importedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              importResult.skipped.isNotEmpty
                  ? '${importResult.importedCount} kirjaa lisätty /Books-kansioon (${importResult.skipped.length} ohitettu).'
                  : '${importResult.importedCount} kirjaa lisätty /Books-kansioon!',
            ),
          ),
        );
      } else if (importResult.skipped.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ei uusia kirjoja tuotu (${importResult.skipped.length} ohitettu).'),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Kansiosta ei löytynyt .pdf / .epub / .mobi -kirjoja.'),
          ),
        );
      }

      if (importResult.skipped.isNotEmpty) {
        _showSkippedBooksPage();
      }
    }
  }

  Future<void> _openBook(IndexedBook book) async {
    final pos = await ReadingPositionService.getPosition(
      book.path,
      oletusSivu: book.lastReadPage,
      oletusScrollRatio: book.lastReadScrollRatio,
    );
    if (!mounted) return;
    final int openedAtMs = DateTime.now().millisecondsSinceEpoch;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => book.isPdf
            ? PdfReaderPage(
                tiedostoPolku: book.path,
                aloitusSivu: pos.pageNumber,
              )
            : EpubReaderPage(
                tiedostoPolku: book.path,
                aloitusSivu: pos.pageNumber,
                aloitusScrollRatio: pos.scrollOffsetRatio,
              ),
      ),
    );
    if (!mounted) return;
    // Update the just-read book's timestamp immediately so the bookshelf shows it
    // as the newest book without waiting for async reader dispose() disk writes.
    final int returnedAtMs = DateTime.now().millisecondsSinceEpoch;
    final int freshReadTs = returnedAtMs > openedAtMs ? returnedAtMs : openedAtMs;
    setState(() {
      final idx = _books.indexWhere((k) => k.path == book.path);
      if (idx != -1 && _books[idx].lastReadTimestamp < freshReadTs) {
        _books[idx].lastReadTimestamp = freshReadTs;
      }
    });

    await ReadingPositionService.saveToDisk();
    await ReadingPositionService.waitForPendingSaves();
    final index = await IndexedBookScanner.lueIndeksi();
    if (!mounted) return;
    final int freshIdx = index.indexWhere((k) => k.path == book.path);
    if (freshIdx != -1 && index[freshIdx].lastReadTimestamp < freshReadTs) {
      index[freshIdx].lastReadTimestamp = freshReadTs;
    }
    setState(() {
      _books = index;
    });
  }

  /// Opens the dedicated metadata search page. If the user opens a book from the
  /// search page with a long press, open it directly from here so leaving the
  /// reader returns normally to the bookshelf.
  Future<void> _openSearchPage() async {
    final IndexedBook? selectedBook = await Navigator.push<IndexedBook>(
      context,
      MaterialPageRoute(
        builder: (context) => BookSearchPage(
          kirjat: _books,
          kaikkiKokoelmat: _getAllCollections(),
          onKokoelmaLuotu: (newCol) {
            if (!mounted || _userCollections.contains(newCol)) return;
            setState(() {
              _userCollections.add(newCol);
            });
            _saveUserCollections();
            IndexedBookScanner.touchCollectionTimestamp(newCol);
          },
          onKirjaPaivitetty: (updated) {
            if (!mounted) return;
            setState(() {
              final idx = _books.indexWhere((k) => k.path == updated.path);
              if (idx != -1) {
                _books[idx] = updated;
              }
            });
          },
          onKirjaPoistettu: (deleted) {
            if (!mounted) return;
            setState(() {
              _books.removeWhere((k) => k.path == deleted.path);
            });
          },
        ),
      ),
    );
    if (selectedBook != null && mounted) {
      await _openBook(selectedBook);
    }
  }

  void _showSkippedBooksPage() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => SkippedBooksPage(skippedBooks: _skippedBooks),
      ),
    );
  }

  void _showHelpDialog() {
    showDialog<void>(
      context: context,
      builder: (dlgCtx) => ValueListenableBuilder<String>(
        valueListenable: AppLocaleService.effectiveLangNotifier,
        builder: (context, activeLang, _) {
          final sections = [
            ('helpSec1Title', 'helpSec1Body'),
            ('helpSec2Title', 'helpSec2Body'),
            ('helpSec3Title', 'helpSec3Body'),
            ('helpSec4Title', 'helpSec4Body'),
            ('helpSec5Title', 'helpSec5Body'),
            ('helpSec6Title', 'helpSec6Body'),
          ];
          return AlertDialog(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(Icons.help_outline, color: Colors.blueAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppLocaleService.t('helpTitle', activeLang),
                        style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: AppLocaleService.selectedCode,
                  isDense: true,
                  decoration: InputDecoration(
                    labelText: AppLocaleService.t('langLabel', activeLang),
                    prefixIcon: const Icon(Icons.language, size: 18),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  items: [
                    DropdownMenuItem<String>(
                      value: 'auto',
                      child: Text(AppLocaleService.menuLanguageName('auto', activeLang)),
                    ),
                    ...AppLocaleService.supportedLanguages.map(
                      (code) => DropdownMenuItem<String>(
                        value: code,
                        child: Text(AppLocaleService.menuLanguageName(code, activeLang)),
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      AppLocaleService.setLanguage(val);
                    }
                  },
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < sections.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    Text(
                      AppLocaleService.t(sections[i].$1, activeLang),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      AppLocaleService.t(sections[i].$2, activeLang),
                      style: const TextStyle(fontSize: 12.5, height: 1.35),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dlgCtx),
                child: Text(AppLocaleService.t('close', activeLang)),
              ),
            ],
          );
        },
      ),
    );
  }

  // Settings and maintenance dialog
  void _openSettings() {
    BookTtsService.loadSpeechRate();
    BookTtsService.loadKeepScreenOn();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => ValueListenableBuilder<String>(
        valueListenable: AppLocaleService.effectiveLangNotifier,
        builder: (context, activeLang, _) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.settings, color: Colors.blueAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppLocaleService.t('settingsTitle', activeLang),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.help_outline, color: Colors.blueAccent),
                      tooltip: AppLocaleService.t('helpTooltip', activeLang),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showHelpDialog();
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: AppLocaleService.t('close', activeLang),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const Divider(),
                // App language selection (Auto / fi / en / de / fr / sv / es)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10.0),
                  child: DropdownButtonFormField<String>(
                    initialValue: AppLocaleService.selectedCode,
                    decoration: InputDecoration(
                      labelText: AppLocaleService.t('langLabel', activeLang),
                      prefixIcon: const Icon(Icons.language, color: Colors.blueAccent),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    items: [
                      DropdownMenuItem<String>(
                        value: 'auto',
                        child: Text(AppLocaleService.menuLanguageName('auto', activeLang)),
                      ),
                      ...AppLocaleService.supportedLanguages.map(
                        (code) => DropdownMenuItem<String>(
                          value: code,
                          child: Text(AppLocaleService.menuLanguageName(code, activeLang)),
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        AppLocaleService.setLanguage(val);
                      }
                    },
                  ),
                ),
              // Directory info and hybrid storage mode (SAF / direct access)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          BookStorageService.instance.isSafMode
                              ? Icons.folder_special
                              : Icons.folder,
                          size: 18,
                          color: BookStorageService.instance.isSafMode
                              ? Colors.teal.shade700
                              : Colors.blueGrey,
                        ),
                        const SizedBox(width: 6),
                        const Text('Kirjakansio (/Books):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        const Spacer(),
                        Text('${_books.length} kirjaa', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueAccent, fontSize: 13)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      BookStorageService.instance.activeLocationLabel.isNotEmpty
                          ? BookStorageService.instance.activeLocationLabel
                          : widget.directoryPath,
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontFamily: 'monospace'),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: BookStorageService.instance.isSafMode
                            ? Colors.teal.shade50
                            : Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: BookStorageService.instance.isSafMode
                              ? Colors.teal.shade200
                              : Colors.blue.shade200,
                        ),
                      ),
                      child: Text(
                        BookStorageService.instance.isSafMode
                            ? 'Tila: SAF (Android-kansionvalitsin, API ${BookStorageService.instance.androidSdkInt})'
                            : Platform.isAndroid
                                ? 'Tila: Suoraluku levyltä (API ${BookStorageService.instance.androidSdkInt})'
                                : 'Tila: Suoraluku levyltä',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: BookStorageService.instance.isSafMode
                              ? Colors.teal.shade900
                              : Colors.blue.shade900,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '• Kirjatiedostot (.pdf, .epub): Valittu kirjakansio (/Books)\n• Indeksi & kansikuvat: Ohjelman oma files-hakemisto',
                      style: TextStyle(fontSize: 11, color: Colors.blueGrey.shade700),
                    ),
                    if (Platform.isAndroid) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.teal.shade700,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                            icon: const Icon(Icons.folder_open, size: 16),
                            label: Text(
                              BookStorageService.instance.isSafMode
                                  ? 'Vaihda SAF-kansio'
                                  : 'Valitse kansio (SAF)',
                            ),
                            onPressed: () async {
                              final ok = await BookStorageService.instance.selectSafFolder();
                              if (!ctx.mounted) return;
                              Navigator.pop(ctx);
                              if (ok && mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('SAF-kirjakansio aktivoitu: ${BookStorageService.instance.activeLocationLabel}'),
                                    backgroundColor: Colors.teal.shade700,
                                  ),
                                );
                                _startAutomaticLoad();
                              }
                            },
                          ),
                          if (BookStorageService.instance.isSafMode)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.blueGrey.shade800,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                textStyle: const TextStyle(fontSize: 12),
                              ),
                              icon: const Icon(Icons.sd_storage, size: 16),
                              label: const Text('Käytä suoralukua (/Books)'),
                              onPressed: () async {
                                final ok = await BookStorageService.instance.switchToDirectAccess();
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                if (ok && mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Vaihdettu suoralukuun (/Books).'),
                                    ),
                                  );
                                  _startAutomaticLoad();
                                }
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // 2) Speech rate slider, keep screen on, and unified TTS settings
              BookTtsService.buildSpeechRateSlider(),
              const SizedBox(height: 6),
              BookTtsService.buildKeepScreenOnSwitch(),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  icon: const Icon(Icons.record_voice_over, size: 18),
                  label: const Text('Puheasetukset, kieli ja ääni (TTS)...'),
                  onPressed: () async {
                    final current = await BookTtsService.getDefaultTtsLanguage();
                    if (!ctx.mounted) return;
                    final selected = await BookTtsService.openLanguageSelector(
                      ctx,
                      nykyinenKoodi: current,
                    );
                    if (selected != null) {
                      await BookTtsService.setDefaultTtsLanguage(selected);
                    }
                  },
                ),
              ),
              const SizedBox(height: 8),
              // Action 1: Fetch metadata and cover images from /Books
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.blue.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.sync, color: Colors.blue.shade800, size: 20),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Kirjojen metatiedot ja kansikuvat',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Lukee kirjat /Books-hakemistosta, muodostaa kansikuvat ja tallentaa metatiedot ohjelman files-kansioon (lukukohdat säilyvät).',
                      style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade800),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.blue.shade700,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                            icon: const Icon(Icons.find_in_page, size: 16),
                            label: const Text(
                              'Hae vain puuttuvat metatiedot',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12),
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _refreshMetadata(forceAll: false);
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.blue.shade900,
                              side: BorderSide(color: Colors.blue.shade400),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                            icon: const Icon(Icons.refresh, size: 16),
                            label: const Text(
                              'Lue kaikki uudelleen',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12),
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _refreshMetadata(forceAll: true);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(),
              // Action 1b: Backup and restore (JSON)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.green.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.backup, color: Colors.green.shade800, size: 20),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Varmuuskopiointi ja palautus (JSON)',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Vie tai palauta lukukohdat, TTS-kohdat, kirjanmerkit, yliviivaukset, muistiinpanot, kokoelmat ja mukautetut metatiedot yhtenä JSON-tiedostona.',
                      style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade800),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green.shade700,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                            icon: const Icon(Icons.upload_file, size: 16),
                            label: const Text('Vie JSON', style: TextStyle(fontSize: 12)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _exportBackup();
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.green.shade900,
                              side: BorderSide(color: Colors.green.shade400),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                            icon: const Icon(Icons.download, size: 16),
                            label: const Text('Palauta JSON', style: TextStyle(fontSize: 12)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _restoreBackup();
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(),
              // Action 2: Clear the /Books directory
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: Colors.red.shade800, size: 22),
                        const SizedBox(width: 8),
                        Text(
                          'Tyhjennä /Books-hakemisto',
                          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red.shade900, fontSize: 14),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Poistaa pysyvästi kaikki kirjat (.pdf ja .epub) /Books-kansiosta ja tyhjentää kirjahyllyn. Ennen toimenpidettä kysytään vahvistus.',
                      style: TextStyle(fontSize: 12, color: Colors.red.shade900),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red.shade700,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.delete_forever, size: 18),
                        label: const Text('Tyhjennä /Books...'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _confirmAndClearBooks();
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
      ),
    );
  }

  // Fetches metadata and cover images either only for books missing them or for all books in /Books
  Future<void> _refreshMetadata({required bool forceAll}) async {
    if (forceAll) {
      if (!mounted) return;
      final bool? confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dlgCtx) => AlertDialog(
          icon: const Icon(Icons.refresh, color: Colors.blueAccent, size: 42),
          title: const Text(
            'Lue kaikki metatiedot uudelleen?',
            style: TextStyle(fontWeight: FontWeight.bold),
            textAlign: TextAlign.center,
          ),
          content: const Text(
            'Tämä lukee kaikkien /Books-kansion kirjojen metatiedot ja kansikuvat '
            'uudelleen tiedostoista.\n\n'
            'Mahdolliset käsin muokatut metatiedot (kuten kirjan nimi, kirjailija tai tagit) '
            'korvautuvat tiedostojen omilla tiedoilla, mutta lukukohdat säilyvät.',
            style: TextStyle(fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Ei (Peruuta)'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue.shade700,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.check, size: 16),
              label: const Text('Kyllä, lue kaikki'),
              onPressed: () => Navigator.pop(dlgCtx, true),
            ),
          ],
        ),
      );

      if (confirmed != true) return;
    }

    // 1. Ensure storage access permission (SAF grant or direct read permission)
    final bool hasPermission = BookStorageService.instance.isSafMode
        ? await BookStorageService.instance.isBookFolderAccessible()
        : await PermissionHelper.requestStoragePermission();
    if (!hasPermission && mounted) {
      final String? choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.folder_special, color: Colors.amber, size: 40),
          title: const Text('Käyttöoikeus tarvitaan', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Text(
            'Kirjakansion (${widget.directoryPath}) lukeminen vaatii joko '
            'SAF-kansionvalinnan (suositeltu Android 11+) tai laitteen tallennustilaoikeuden.',
            style: const TextStyle(fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Peruuta'),
            ),
            if (Platform.isAndroid)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal.shade700,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.folder_open, size: 18),
                label: const Text('Valitse kansio (SAF)'),
                onPressed: () => Navigator.pop(ctx, 'saf'),
              ),
            OutlinedButton.icon(
              icon: const Icon(Icons.settings, size: 18),
              label: const Text('Avaa asetukset'),
              onPressed: () => Navigator.pop(ctx, 'settings'),
            ),
          ],
        ),
      );

      if (choice == 'saf') {
        final safOk = await BookStorageService.instance.selectSafFolder();
        if (!safOk) return;
      } else if (choice == 'settings') {
        await openAppSettings();
        return;
      } else {
        return;
      }
    }

    if (!mounted) return;

    setState(() {
      _isScanningInBackground = true;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          forceAll
              ? 'Luetaan kaikkien kirjojen metatiedot ja kansikuvat uudelleen hakemistosta ${widget.directoryPath}...'
              : 'Haetaan puuttuvat metatiedot ja kansikuvat hakemistosta ${widget.directoryPath}...',
        ),
        duration: const Duration(seconds: 2),
      ),
    );

    try {
      final result = await IndexedBookScanner.odotaUudelleenSkannaus(
        widget.directoryPath,
        pakotaUudelleenSkannaus: forceAll,
      );

      if (mounted) {
        setState(() {
          _books = result;
          _isScanningInBackground = false;
        });

        if (result.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Metatiedot luettu onnistuneesti (${result.length} kirjaa löydetty /Books-kansiosta)!'),
              backgroundColor: Colors.green.shade700,
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ei löytynyt .pdf, .epub tai .mobi -kirjoja hakemistosta: ${widget.directoryPath}'),
              backgroundColor: Colors.orange.shade800,
              duration: const Duration(seconds: 4),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isScanningInBackground = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Virhe metatietojen luvussa: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Warning and Yes/No confirmation for clearing the /Books directory
  Future<void> _confirmAndClearBooks() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 48),
        title: const Text(
          'VAROITUS: Tyhjennetäänkö /Books-hakemisto?',
          style: TextStyle(fontWeight: FontWeight.bold),
          textAlign: TextAlign.center,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Olet tyhjentämässä sisäisen muistin /Books-kansion. Tämä toiminto poistaa:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text('• Kaikki ${_books.length} kirjaa (.pdf ja .epub)'),
            const Text('• Kaikki ohjelman files-hakemiston hyllytiedot ja kansikuvat'),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Text(
                'Hakemisto: ${widget.directoryPath}\n\nTÄTÄ TOIMINTOA EI VOI PERUUTTAA!',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.red.shade900,
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Haluatko varmasti jatkaa ja poistaa kaikki kirjat?',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.black87,
              side: const BorderSide(color: Colors.grey),
            ),
            child: const Text('Ei, peruuta'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Kyllä, poista kaikki kirjat'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isScanningInBackground = true;
    });

    int deletedCount = 0;
    try {
      deletedCount = await IndexedBookScanner.clearBookFolder(widget.directoryPath);
      BookSearchService.clearSession();
    } finally {
      if (mounted) {
        setState(() {
          _books = [];
          _skippedBooks = [];
          _selectedCollection = null;
          _statusFilter = BookshelfStatusFilter.all;
          _activeScanEvent = null;
          _isScanningInBackground = false;
        });
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('/Books-kansio tyhjennetty ($deletedCount tiedostoa poistettu).'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  // Confirmation dialog for deleting a single book (Yes / No)
  Future<void> _confirmAndDeleteBook(IndexedBook book) async {
    final bool deleted = await BookItemDialogs.vahvistaJaPoistaKirja(context, book);
    if (deleted && mounted) {
      setState(() {
        _books.removeWhere((k) => k.path == book.path);
      });
    }
  }

  // Edit dialog for book metadata (e.g., when a PDF is missing author, series, or tags)
  Future<void> _showEditDialog(IndexedBook book) async {
    final bool saved = await BookItemDialogs.naytaMuokkausDialogi(
      context,
      book,
      kaikkiKokoelmat: _getAllCollections(),
    );
    if (saved && mounted) {
      setState(() {
        final idx = _books.indexWhere((k) => k.path == book.path);
        if (idx != -1) {
          _books[idx] = book;
        }
      });
    }
  }

  // Filtering (reading status + collections) and sorting
  List<IndexedBook> _getFilteredAndSortedBooks() {
    List<IndexedBook> list = List<IndexedBook>.from(_books);

    if (_selectedCollection != null) {
      list = list.where((k) => k.collections.contains(_selectedCollection)).toList();
    } else {
      switch (_statusFilter) {
        case BookshelfStatusFilter.all:
          break;
        case BookshelfStatusFilter.inProgress:
          list = list.where((k) => k.isInProgress).toList();
          break;
        case BookshelfStatusFilter.favorites:
          list = list.where((k) => k.isFavorite).toList();
          break;
        case BookshelfStatusFilter.finished:
          list = list.where((k) => k.isFinished).toList();
          break;
      }
    }

    // Sort by selected criteria
    list.sort((a, b) {
      int cmp = 0;
      switch (_selectedSort) {
        case BookSortCriteria.lastRead:
          cmp = a.lastReadTimestamp.compareTo(b.lastReadTimestamp);
          break;
        case BookSortCriteria.title:
          cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
          break;
        case BookSortCriteria.author:
          final aAuth = (a.author.isEmpty || a.author == 'Tuntematon') ? 'zzz' : a.author.toLowerCase();
          final bAuth = (b.author.isEmpty || b.author == 'Tuntematon') ? 'zzz' : b.author.toLowerCase();
          cmp = aAuth.compareTo(bAuth);
          break;
        case BookSortCriteria.importDate:
          final aTime = a.fileAddedTimestamp > 0 ? a.fileAddedTimestamp : a.fileModifiedTimestamp;
          final bTime = b.fileAddedTimestamp > 0 ? b.fileAddedTimestamp : b.fileModifiedTimestamp;
          cmp = aTime.compareTo(bTime);
          break;
        case BookSortCriteria.publishDate:
          if (a.publishYear > 0 && b.publishYear > 0) {
            cmp = a.publishYear.compareTo(b.publishYear);
          } else if (a.publishYear > 0) {
            cmp = 1;
          } else if (b.publishYear > 0) {
            cmp = -1;
          } else {
            cmp = a.publishDateText.compareTo(b.publishDateText);
          }
          break;
        case BookSortCriteria.publisher:
          final aPub = a.publisher == 'Tuntematon' ? 'zzz' : a.publisher.toLowerCase();
          final bPub = b.publisher == 'Tuntematon' ? 'zzz' : b.publisher.toLowerCase();
          cmp = aPub.compareTo(bPub);
          break;
        case BookSortCriteria.tags:
          final aTag = a.tags.isNotEmpty ? a.tags.first.toLowerCase() : 'zzz';
          final bTag = b.tags.isNotEmpty ? b.tags.first.toLowerCase() : 'zzz';
          cmp = aTag.compareTo(bTag);
          break;
        case BookSortCriteria.series:
          final aSer = a.series.isEmpty ? 'zzz' : a.series.toLowerCase();
          final bSer = b.series.isEmpty ? 'zzz' : b.series.toLowerCase();
          cmp = aSer.compareTo(bSer);
          if (cmp == 0) {
            cmp = a.seriesNumber.compareTo(b.seriesNumber);
          }
          break;
      }

      // Secondary sort is always by title
      if (cmp == 0) {
        cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      }

      return _sortAscending ? cmp : -cmp;
    });

    return list;
  }

  String _getSortDirectionLabel() {
    switch (_selectedSort) {
      case BookSortCriteria.lastRead:
      case BookSortCriteria.importDate:
      case BookSortCriteria.publishDate:
        return _sortAscending ? 'Vanhin ensin' : 'Uusin ensin';
      case BookSortCriteria.title:
      case BookSortCriteria.author:
      case BookSortCriteria.publisher:
      case BookSortCriteria.tags:
      case BookSortCriteria.series:
        return _sortAscending ? 'A → Z' : 'Z → A';
    }
  }

  Widget _buildProgressBannerCard({
    required Color backgroundColor,
    required Color borderColor,
    required IconData icon,
    required Color iconColor,
    required String title,
    required Color titleColor,
    required String subtitle,
    required bool showProgressBar,
    required double? progressValue,
    required Color progressBackgroundColor,
    required Color progressColor,
    Widget? trailingAction,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
        boxShadow: const [
          BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: iconColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                    color: titleColor,
                  ),
                ),
              ),
              ?trailingAction,
            ],
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: Colors.grey[700], fontStyle: FontStyle.italic),
            ),
          ],
          if (showProgressBar) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progressValue,
                minHeight: 5,
                backgroundColor: progressBackgroundColor,
                valueColor: AlwaysStoppedAnimation<Color>(progressColor),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildImportProgressBanner() {
    return ValueListenableBuilder<BookImportProgress?>(
      valueListenable: BookImportService.instance.progressNotifier,
      builder: (context, progress, _) {
        if (progress != null) {
          final isRunning = progress.isRunning;
          return _buildProgressBannerCard(
            backgroundColor: isRunning
                ? Colors.blue.shade50
                : (progress.importedCount > 0 ? Colors.green.shade50 : Colors.grey.shade100),
            borderColor: isRunning
                ? Colors.blue.shade300
                : (progress.importedCount > 0 ? Colors.green.shade300 : Colors.grey.shade300),
            icon: isRunning
                ? Icons.sync
                : (progress.importedCount > 0 ? Icons.check_circle : Icons.info_outline),
            iconColor: isRunning
                ? Colors.blue.shade700
                : (progress.importedCount > 0 ? Colors.green.shade700 : Colors.grey.shade700),
            title: progress.statusText,
            titleColor: isRunning
                ? Colors.blue.shade900
                : (progress.importedCount > 0 ? Colors.green.shade900 : Colors.grey.shade800),
            subtitle: progress.currentItemName,
            showProgressBar: isRunning,
            progressValue: progress.total > 0 ? progress.progressRatio : null,
            progressBackgroundColor: Colors.blue.shade100,
            progressColor: Colors.blue.shade600,
            trailingAction: isRunning
                ? TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => BookImportService.instance.cancel(),
                    child: const Text('Peruuta', style: TextStyle(color: Colors.red, fontSize: 12)),
                  )
                : IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Sulje ilmoitus',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => BookImportService.instance.resetState(),
                  ),
          );
        }

        final scan = _activeScanEvent;
        if (scan == null || !scan.isScanning) {
          return const SizedBox.shrink();
        }

        return _buildProgressBannerCard(
          backgroundColor: Colors.amber.shade50,
          borderColor: Colors.amber.shade300,
          icon: Icons.sync,
          iconColor: Colors.orange.shade800,
          title: scan.statusText,
          titleColor: Colors.orange.shade900,
          subtitle: scan.currentBookName,
          showProgressBar: true,
          progressValue: scan.total > 0 ? scan.progressRatio : null,
          progressBackgroundColor: Colors.amber.shade100,
          progressColor: Colors.orange.shade700,
          trailingAction: scan.total > 0
              ? Text(
                  '${scan.progressPercent}%',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    color: Colors.orange.shade900,
                  ),
                )
              : null,
        );
      },
    );
  }

  Widget _buildCollectionSelectorRow(String activeLang, {bool inlineInTitle = false}) {
    final allCols = _getAllCollections();
    final String? activeValue =
        (_selectedCollection != null && allCols.contains(_selectedCollection))
            ? _selectedCollection
            : null;
    final row = Row(
      mainAxisSize: inlineInTitle ? MainAxisSize.min : MainAxisSize.max,
      children: [
        const Icon(Icons.folder_special, size: 18, color: Colors.white),
        const SizedBox(width: 8),
        Flexible(
          fit: inlineInTitle ? FlexFit.loose : FlexFit.tight,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String?>(
              value: activeValue,
              isExpanded: !inlineInTitle,
              isDense: true,
              dropdownColor: Colors.blue.shade800,
              iconEnabledColor: Colors.white,
              style: TextStyle(
                color: Colors.white,
                fontSize: inlineInTitle ? 16 : 14,
                fontWeight: FontWeight.w600,
              ),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(
                    AppLocaleService.t('bookshelfTitle', activeLang),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ...allCols.map(
                  (col) => DropdownMenuItem<String?>(
                    value: col,
                    child: Text(
                      col,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: (val) {
                setState(() {
                  _selectedCollection = val;
                });
              },
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          icon: const Icon(Icons.collections_bookmark, color: Colors.white, size: 22),
          tooltip: 'Hallitse kokoelmia',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          onPressed: _openCollectionsPage,
        ),
      ],
    );
    if (inlineInTitle) return row;
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.blue.shade700.withValues(alpha: 0.35),
      ),
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final filteredBooks = _getFilteredAndSortedBooks();

    final isDefaultSort = _selectedSort == BookSortCriteria.lastRead && !_sortAscending;
    final latestBook = (isDefaultSort && filteredBooks.isNotEmpty && filteredBooks.first.lastReadTimestamp > 0)
        ? filteredBooks.first
        : null;
    final otherBooks = latestBook != null ? filteredBooks.skip(1).toList() : filteredBooks;
    final bool isNarrow = MediaQuery.of(context).size.width < 600;

    return ValueListenableBuilder<String>(
      valueListenable: AppLocaleService.effectiveLangNotifier,
      builder: (context, activeLang, _) => Scaffold(
      appBar: AppBar(
        title: isNarrow
            ? Text(AppLocaleService.t('bookshelfTitle', activeLang))
            : _buildCollectionSelectorRow(activeLang, inlineInTitle: true),
        backgroundColor: Colors.blueAccent,
        bottom: isNarrow
            ? PreferredSize(
                preferredSize: Size.fromHeight(_isScanningInBackground ? 46 : 42),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildCollectionSelectorRow(activeLang),
                    if (_isScanningInBackground)
                      const LinearProgressIndicator(
                        minHeight: 4,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.orange),
                      ),
                  ],
                ),
              )
            : (_isScanningInBackground
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(4),
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.orange),
                    ),
                  )
                : null),
        actions: [
          IconButton(
            icon: const Icon(Icons.search, color: Colors.black),
            tooltip: AppLocaleService.t('searchTooltip', activeLang),
            onPressed: _openSearchPage,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Kirjojen polku: ${widget.directoryPath}',
            child: IconButton(
              icon: const Icon(Icons.folder_open, color: Colors.black),
              onPressed: () {},
              style: IconButton.styleFrom(
                backgroundColor: Colors.white10,
                shape: const CircleBorder(),
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (_skippedBooks.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.history, color: Colors.black),
              tooltip: AppLocaleService.t('skippedTooltip', activeLang),
              onPressed: _showSkippedBooksPage,
              style: IconButton.styleFrom(
                backgroundColor: Colors.white10,
                shape: const CircleBorder(),
              ),
            ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.add, color: Colors.black),
            tooltip: AppLocaleService.t('importTooltip', activeLang),
            onPressed: _showAddBooksSheet,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.black),
            tooltip: AppLocaleService.t('refreshTooltip', activeLang),
            onPressed: () => _startAutomaticLoad(),
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.help_outline, color: Colors.black),
            tooltip: AppLocaleService.t('helpTooltip', activeLang),
            onPressed: _showHelpDialog,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.black),
            tooltip: AppLocaleService.t('settingsTooltip', activeLang),
            onPressed: _openSettings,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _isInitialLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _buildImportProgressBanner(),

                // Reading status and collection filters (All / In progress / Favorites / Finished + User collections)
                Container(
                  color: Colors.blue.shade50.withValues(alpha: 0.65),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ...BookshelfStatusFilter.values.map((filter) {
                          final isSelected =
                              _selectedCollection == null && _statusFilter == filter;
                          return Padding(
                            padding: const EdgeInsets.only(right: 6.0),
                            child: ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                switch (filter) {
                                  BookshelfStatusFilter.all => AppLocaleService.t('filterAll', activeLang),
                                  BookshelfStatusFilter.inProgress => AppLocaleService.t('filterInProgress', activeLang),
                                  BookshelfStatusFilter.favorites => AppLocaleService.t('filterFavorites', activeLang),
                                  BookshelfStatusFilter.finished => AppLocaleService.t('filterFinished', activeLang),
                                },
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                  color: isSelected ? Colors.white : Colors.black87,
                                ),
                              ),
                              selected: isSelected,
                              selectedColor: Colors.blueAccent,
                              onSelected: (_) {
                                setState(() {
                                  _selectedCollection = null;
                                  _statusFilter = filter;
                                });
                              },
                            ),
                          );
                        }),
                        ..._getAllCollections().map((collection) {
                          final isSelected = _selectedCollection == collection;
                          return Padding(
                            padding: const EdgeInsets.only(right: 6.0),
                            child: ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                Icons.folder_special,
                                size: 14,
                                color: isSelected ? Colors.white : Colors.teal.shade700,
                              ),
                              label: Text(
                                collection,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                  color: isSelected ? Colors.white : Colors.teal.shade900,
                                ),
                              ),
                              selected: isSelected,
                              selectedColor: Colors.teal.shade700,
                              onSelected: (_) {
                                setState(() {
                                  _selectedCollection = isSelected ? null : collection;
                                  _statusFilter = BookshelfStatusFilter.all;
                                });
                              },
                            ),
                          );
                        }),
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(Icons.create_new_folder_outlined, size: 15, color: Colors.blue.shade800),
                          label: const Text('+ Kokoelma', style: TextStyle(fontSize: 11.5)),
                          backgroundColor: Colors.white,
                          onPressed: _showNewCollectionDialog,
                        ),
                      ],
                    ),
                  ),
                ),

                // Sort bar (scrollable filter chips and direction button)
                Container(
                  color: Colors.grey.shade100,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Sort direction button (Ascending / Descending)
                        ActionChip(
                          avatar: Icon(
                            _sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
                            size: 16,
                            color: Colors.blueAccent,
                          ),
                          label: Text(
                            _getSortDirectionLabel(),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          backgroundColor: Colors.white,
                          onPressed: () {
                            setState(() {
                              _sortAscending = !_sortAscending;
                            });
                          },
                        ),
                        const SizedBox(width: 8),
                        // Sort criteria
                        ...BookSortCriteria.values.map((criteria) {
                          final isSelected = _selectedSort == criteria;
                          return Padding(
                            padding: const EdgeInsets.only(right: 6.0),
                            child: FilterChip(
                              selected: isSelected,
                              label: Text(criteria.label, style: const TextStyle(fontSize: 12)),
                              selectedColor: Colors.blue.shade100,
                              checkmarkColor: Colors.blueAccent,
                              onSelected: (selected) {
                                if (selected) {
                                  setState(() {
                                    _selectedSort = criteria;
                                    switch (criteria) {
                                      case BookSortCriteria.title:
                                      case BookSortCriteria.author:
                                      case BookSortCriteria.publisher:
                                      case BookSortCriteria.tags:
                                      case BookSortCriteria.series:
                                        _sortAscending = true; // A-Z
                                        break;
                                      case BookSortCriteria.lastRead:
                                      case BookSortCriteria.importDate:
                                      case BookSortCriteria.publishDate:
                                        _sortAscending = false; // Newest first
                                        break;
                                    }
                                  });
                                }
                              },
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ),

                // Book listing
                Expanded(
                  child: filteredBooks.isEmpty
                      ? const Center(
                          child: Text(
                            'Hakemisto on tyhjä.',
                            style: TextStyle(fontSize: 15, color: Colors.grey),
                          ),
                        )
                      : CustomScrollView(
                          slivers: [
                            if (latestBook != null)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(Icons.auto_stories, size: 18, color: Colors.blue.shade700),
                                          const SizedBox(width: 6),
                                          const Text(
                                            "Jatka lukemista",
                                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 600),
                                        child: SizedBox(
                                          height: 116,
                                          child: _buildBookCard(latestBook, isHighlight: true),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      const Divider(height: 1),
                                    ],
                                  ),
                                ),
                              ),
                            SliverPadding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              sliver: SliverGrid(
                                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 400,
                                  mainAxisExtent: 116,
                                  crossAxisSpacing: 8,
                                  mainAxisSpacing: 8,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final book = otherBooks[index];
                                    return _buildBookCard(book);
                                  },
                                  childCount: otherBooks.length,
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
      ),
    );
  }

  Widget _buildDefaultCoverIcon(IndexedBook book) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.grey[200],
        borderRadius: BorderRadius.circular(4),
      ),
      child: Icon(
        book.isPdf ? Icons.picture_as_pdf : Icons.book,
        size: 26,
        color: book.isPdf ? Colors.redAccent : Colors.teal,
      ),
    );
  }

  Widget _buildBookCard(IndexedBook book, {bool isHighlight = false}) {
    final int importTime = book.fileAddedTimestamp > 0 ? book.fileAddedTimestamp : book.fileModifiedTimestamp;
    String importDateStr = '';
    if (importTime > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(importTime);
      importDateStr = '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    }

    final String? thumbPath = book.getCachedThumbnailPath();

    return Card(
      elevation: isHighlight ? 2.5 : 1.0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: isHighlight ? Colors.blue.shade50.withValues(alpha: 0.4) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: isHighlight ? Colors.blue.shade300 : Colors.grey.shade200,
          width: isHighlight ? 1.5 : 1.0,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Left 85%: open reader on tap and edit metadata on long press
          Expanded(
            flex: 85,
            child: InkWell(
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
              onTap: () => _openBook(book),
              onLongPress: () => _showAddToCollectionMenu(book),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Cover preview (lightweight cacheWidth decoding without FutureBuilder or disk calls)
                  Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: SizedBox(
                      width: 66,
                      height: 94,
                      child: (thumbPath != null && thumbPath.isNotEmpty)
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.file(
                                File(thumbPath),
                                fit: BoxFit.cover,
                                cacheWidth: 180,
                                filterQuality: FilterQuality.medium,
                                key: ValueKey('${thumbPath}_${book.fileModifiedTimestamp}'),
                                errorBuilder: (context, error, stackTrace) =>
                                    _buildDefaultCoverIcon(book),
                              ),
                            )
                          : _buildDefaultCoverIcon(book),
                    ),
                  ),

                  // Book metadata
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 6, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // Title (full width of the text area, unobstructed by icons on the right)
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, height: 1.2),
                          ),
                          const SizedBox(height: 1),

                          // Author
                          if (book.author != 'Tuntematon' && book.author.isNotEmpty)
                            Text(
                              book.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: Colors.blueGrey[800], fontWeight: FontWeight.w500),
                            ),

                          // Publisher / Year
                          if (book.publisher != 'Tuntematon' || book.publishYear > 0)
                            Text(
                              [
                                if (book.publisher != 'Tuntematon') book.publisher,
                                if (book.publishYear > 0) '${book.publishYear}'
                                else if (book.publishDateText != 'Tuntematon' && book.publishDateText.isNotEmpty) book.publishDateText,
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 9, color: Colors.grey[600]),
                            ),

                          // Series
                          if (book.series.isNotEmpty)
                            Text(
                              'Sarja: ${book.series}${book.seriesNumber.isNotEmpty ? ' #${book.seriesNumber}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 9, color: Colors.indigo, fontWeight: FontWeight.w600),
                            ),

                          // Tags
                          if (book.tags.isNotEmpty)
                            Text(
                              book.tags.take(3).join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 8.5, color: Colors.teal.shade800, fontStyle: FontStyle.italic),
                            ),

                          // Bottom row: reading position + progress bar + favorite/finished badge
                          Builder(builder: (context) {
                            final double? ratio = book.progressRatio;
                            final int? pct = ratio != null ? (ratio * 100).round() : null;
                            final String pageText = book.isFinished
                                ? 'Luettu (100%)'
                                : (book.lastReadTimestamp > 0
                                    ? (book.totalPages > 0
                                        ? '${book.isPdf ? "S." : "Luku"} ${book.lastReadPage}/${book.totalPages} ($pct%)'
                                        : '${book.isPdf ? "Kohta: sivu" : "Kohta: luku"} ${book.lastReadPage}')
                                    : (book.totalPages > 0
                                        ? '${book.totalPages} ${book.isPdf ? "sivua" : "lukua"}'
                                        : ''));

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    if (book.isFavorite)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 3),
                                        child: Icon(Icons.star, size: 12, color: Colors.amber.shade700),
                                      ),
                                    if (book.isFinished)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 3),
                                        child: Icon(Icons.check_circle, size: 12, color: Colors.green.shade700),
                                      ),
                                    if (pageText.isNotEmpty)
                                      Expanded(
                                        child: Text(
                                          pageText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 9.0,
                                            color: book.isFinished
                                                ? Colors.green.shade800
                                                : Colors.teal.shade700,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                if (ratio != null && (book.lastReadTimestamp > 0 || book.isFinished)) ...[
                                  const SizedBox(height: 2),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value: ratio,
                                      minHeight: 3,
                                      backgroundColor: Colors.grey.shade200,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        book.isFinished ? Colors.green : Colors.blueAccent,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          }),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // 2. Right 15%: action icons (tapping them does not open the book)
          Expanded(
            flex: 15,
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: isHighlight ? Colors.blue.shade100 : Colors.grey.shade100,
                    width: 1.0,
                  ),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Top: edit icon
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(Icons.edit_outlined, size: 18, color: Colors.blue.shade700),
                    tooltip: 'Muokkaa kirjan metatietoja',
                    onPressed: () => _showEditDialog(book),
                  ),

                  // Bottom: delete icon close to the PDF/EPUB badge below
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade400),
                        tooltip: 'Poista kirja laitteelta',
                        onPressed: () => _confirmAndDeleteBook(book),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: book.isPdf ? Colors.red.shade700 : Colors.teal.shade700,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              book.isPdf ? Icons.picture_as_pdf : Icons.menu_book,
                              size: 9,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              book.isPdf ? 'PDF' : 'EPUB',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 8.0,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (importDateStr.isNotEmpty) ...[
                        const SizedBox(height: 1),
                        Text(
                          importDateStr,
                          style: TextStyle(fontSize: 7.5, color: Colors.blueGrey.shade400),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SkippedBooksPage extends StatelessWidget {
  final List<SkippedBook> skippedBooks;
  const SkippedBooksPage({super.key, required this.skippedBooks});

  void _copyToClipboard(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Kopioitu leikepöydälle')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ei importatut kirjat'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all),
            tooltip: 'Kopioi kaikki',
            onPressed: () {
              final allText = skippedBooks.map((b) => "${b.title} (${b.reason})").join("\n");
              _copyToClipboard(context, allText);
            },
          ),
        ],
      ),
      body: ListView.builder(
        itemCount: skippedBooks.length,
        itemBuilder: (context, index) {
          final book = skippedBooks[index];
          return ListTile(
            title: Text(book.title),
            subtitle: Text(book.reason),
            trailing: IconButton(
              icon: const Icon(Icons.copy),
              tooltip: 'Kopioi',
              onPressed: () => _copyToClipboard(context, book.title),
            ),
          );
        },
      ),
    );
  }
}
