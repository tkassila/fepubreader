import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

// Tuodaan aiemmin luodut palveluluokat ja lukunäkymät
import '../data/indexed_book_scanner.dart';
import '../util/backup_service.dart';
import '../util/book_import_service.dart';
import '../util/book_search_service.dart';
import '../util/book_storage_service.dart';
import '../util/book_tts_service.dart';
import '../util/permission_helper.dart';
import '../util/reading_position_service.dart';
import '../util/pdf_metadata_channel.dart';
import 'package:permission_handler/permission_handler.dart';
import 'pdf_page.dart';
import 'epub_page.dart';
import 'book_search_page.dart';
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
  List<IndexedBook> _kirjat = [];
  List<SkippedBook> _skippedBooks = [];
  bool _ladataanAluksi = true;
  bool _skannaaTaustalla = false;
  bool _tarkistaaResumessa = false;
  StreamSubscription<BookScanEvent>? _scanSubscription;
  BookScanEvent? _activeScanEvent;

  // Lajittelu, lukutila-suodatus ja omat kokoelmat
  BookSortCriteria _selectedSort = BookSortCriteria.lastRead;
  bool _sortAscending = false;
  BookshelfStatusFilter _statusFilter = BookshelfStatusFilter.all;
  String? _selectedCollection;
  List<String> _omatKokoelmat = [];
  static const String _collectionsPrefKey = 'user_book_collections_v1';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BookImportService.instance.progressNotifier.addListener(_onImportProgressChanged);
    _scanSubscription = IndexedBookScanner.scanEvents.listen(_onBookScanEvent);
    _lataaOmatKokoelmat();
    _kaynnistaAutomaattinenLataus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tarkistaMuutoksetPaluussa();
    }
  }

  /// Kun käyttäjä palaa sovellukseen toisesta sovelluksesta (esim. tiedostonhallinta
  /// tai ReceiveCalibreBooks tyhjensi/muutti /Books-kansiota), tarkistetaan muutokset
  /// ja synkronoidaan kirjahylly automaattisesti.
  Future<void> _tarkistaMuutoksetPaluussa() async {
    if (!mounted ||
        _skannaaTaustalla ||
        _tarkistaaResumessa ||
        BookImportService.instance.isImporting) {
      return;
    }
    // Jos päällä on kirjan lukunäkymä tms., ei synkronoida taustalla kesken lukemisen
    if (ModalRoute.of(context)?.isCurrent != true) return;

    _tarkistaaResumessa = true;
    try {
      final bool muuttui = await IndexedBookScanner.tarkistaMuutoksetTaustalla(
        widget.directoryPath,
        _kirjat,
      );
      if (muuttui && mounted && !_skannaaTaustalla && !BookImportService.instance.isImporting) {
        await _kaynnistaAutomaattinenLataus();
      }
    } catch (_) {
    } finally {
      _tarkistaaResumessa = false;
    }
  }

  Future<void> _lataaOmatKokoelmat() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_collectionsPrefKey) ?? [];
      if (mounted) {
        setState(() {
          _omatKokoelmat = List<String>.from(saved);
        });
      }
    } catch (_) {}
  }

  Future<void> _tallennaOmatKokoelmat() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_collectionsPrefKey, _omatKokoelmat);
    } catch (_) {}
  }

  List<String> _haeKaikkiKokoelmat() {
    final Set<String> all = {..._omatKokoelmat};
    for (final k in _kirjat) {
      all.addAll(k.collections);
    }
    final list = all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  }

  Future<void> _luoUusiKokoelmaDialogi() async {
    final ctrl = TextEditingController();
    final nimi = await showDialog<String>(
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
    if (nimi != null && nimi.isNotEmpty && mounted) {
      if (!_omatKokoelmat.contains(nimi)) {
        setState(() {
          _omatKokoelmat.add(nimi);
          _selectedCollection = nimi;
          _statusFilter = BookshelfStatusFilter.all;
        });
        await _tallennaOmatKokoelmat();
      } else {
        setState(() {
          _selectedCollection = nimi;
          _statusFilter = BookshelfStatusFilter.all;
        });
      }
    }
  }

  Future<void> _vieVarmuuskopio() async {
    try {
      final jsonStr = await BookBackupService.luoVarmuuskopioJson(kirjat: _kirjat);
      final now = DateTime.now();
      String pad(int n) => n.toString().padLeft(2, '0');
      final fileName =
          'fepubreader_backup_${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}.json';

      String? tallennettuPolku;
      try {
        final Uri? savedUri = await FilePicker.saveFile(
          dialogTitle: 'Tallenna varmuuskopio (JSON)',
          fileName: fileName,
          mimeType: 'application/json',
          bytes: Uint8List.fromList(utf8.encode(jsonStr)),
        );
        if (savedUri != null) {
          tallennettuPolku = savedUri.toString();
        }
      } catch (_) {}

      if (tallennettuPolku == null || tallennettuPolku.isEmpty) {
        final filesDir = await IndexedBookScanner.haeSovelluksenFilesHakemisto();
        final fallbackFile = File(p.join(filesDir.path, fileName));
        await fallbackFile.writeAsString(jsonStr);
        tallennettuPolku = fallbackFile.path;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Varmuuskopio tallennettu: $tallennettuPolku'),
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

  Future<void> _palautaVarmuuskopio() async {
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

      final tulos = await BookBackupService.palautaVarmuuskopioJson(jsonStr);
      await _lataaOmatKokoelmat();
      final paivitetty = await IndexedBookScanner.lueIndeksi();
      if (mounted) {
        setState(() {
          _kirjat = paivitetty;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Varmuuskopio palautettu: ${tulos.booksUpdated} kirjaa, ${tulos.prefsCount} asetusta/lukukohtaa.',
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
      if (event.latestScannedBook != null || !event.isScanning || _kirjat.isEmpty) {
        _kirjat = List.from(event.books);
      }
      _ladataanAluksi = false;
      _skannaaTaustalla = event.isScanning;
      _activeScanEvent = event.isScanning ? event : null;
    });
  }

  void _onImportProgressChanged() {
    final progress = BookImportService.instance.progressNotifier.value;
    if (progress != null && !progress.isRunning && mounted) {
      _kaynnistaAutomaattinenLataus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanSubscription?.cancel();
    BookImportService.instance.progressNotifier.removeListener(_onImportProgressChanged);
    super.dispose();
  }

  // Kaksivaiheinen automaattinen lataus:
  // 1. Näytetään tallennettu kirja_indeksi.json välittömästi ilman koko ruudun jumitusta.
  // 2. Synkronoidaan /Books-hakemisto taustalla ja päivitetään kirjat eventeinä heti hyllyyn.
  Future<void> _kaynnistaAutomaattinenLataus() async {
    final vanhaIndeksi = await IndexedBookScanner.lueIndeksi();

    if (mounted) {
      setState(() {
        _kirjat = vanhaIndeksi;
        _ladataanAluksi = false;
        _skannaaTaustalla = true;
      });
    }

    if (Platform.isAndroid &&
        !BookStorageService.instance.isSafMode &&
        !await PermissionHelper.onkoTallennustilaOikeus()) {
      await PermissionHelper.pyydaTallennustilaOikeus();
    }

    try {
      final paivitettyLista =
          await IndexedBookScanner.synkronoiKirjahakemisto(widget.directoryPath);

      if (mounted) {
        setState(() {
          _kirjat = paivitettyLista;
          _skannaaTaustalla = false;
          _activeScanEvent = null;
        });
      }
    } catch (e) {
      debugPrint('Virhe kirjahyllyn automaattilatauksessa: $e');
      if (mounted) {
        setState(() {
          _skannaaTaustalla = false;
          _activeScanEvent = null;
        });
      }
    }
  }

  // Valikko uusien kirjojen tuomiseen: valinta paikallisen tallennustilan ja Google Driven välillä
  Future<void> _lisaaUusiaKirjoja() async {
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
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Text(
                'Valitse tallennustila ja tuontitapa:',
                style: TextStyle(fontSize: 13, color: Colors.blueGrey),
              ),
              const SizedBox(height: 12),

              // OSA 1: PAIKALLINEN TALLENNUSTILA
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
                        _tuoPaikallisestaTallennustilasta(isFolder: false);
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
                        _tuoPaikallisestaTallennustilasta(isFolder: true);
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // OSA 2: GOOGLE DRIVE JA JÄRJESTELMÄN TALLENNUSTILA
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
                        _tuoGoogleDrivesta(isFolder: false);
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
                        _tuoGoogleDrivesta(isFolder: true);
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

  // 1A. Tuonti paikallisesta tallennustilasta (sisäisen muistin selain + Valmis-painonappi)
  Future<void> _tuoPaikallisestaTallennustilasta({required bool isFolder}) async {
    // Puhtaassa SAF-tilassa ilman laajaa levyoikeutta käytetään järjestelmän tiedostovalitsinta
    if (Platform.isAndroid &&
        BookStorageService.instance.isSafMode &&
        !await PermissionHelper.onkoTallennustilaOikeus()) {
      if (!mounted) return;
      await _tuoGoogleDrivesta(isFolder: isFolder);
      return;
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
        await _suoritaTiedostojenTuonti(selectedPaths);
      }
    } else {
      final String? selectedFolder = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder: (_) => const LocalFilePickerPage(isFolderPicker: true),
        ),
      );

      if (selectedFolder != null && selectedFolder.isNotEmpty) {
        await _suoritaKansionTuonti(selectedFolder);
      }
    }
  }

  // 1B. Tuonti Google Drivesta / Järjestelmän selaimesta + Valmis-painonappi
  Future<void> _tuoGoogleDrivesta({required bool isFolder}) async {
    if (!isFolder) {
      final List<PlatformFile> files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'epub', 'mobi', 'prc'],
      );

      if (files.isEmpty || !mounted) return;
      final paths = files.map((f) => f.path).whereType<String>().toList();
      if (paths.isEmpty) return;

      // Näytetään valitut tiedostot ja Valmis-vahvistuspainike
      final bool? vahvistettu = await showDialog<bool>(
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

      if (vahvistettu == true) {
        await _suoritaTiedostojenTuonti(paths);
      }
    } else {
      final String? selectedDir = await FilePicker.getDirectoryPath();
      if (selectedDir == null || selectedDir.isEmpty || !mounted) return;

      // Näytetään valittu kansio ja Valmis-vahvistuspainike
      final bool? vahvistettu = await showDialog<bool>(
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

      if (vahvistettu == true) {
        await _suoritaKansionTuonti(selectedDir);
      }
    }
  }

  Future<void> _suoritaTiedostojenTuonti(List<String> paths) async {
    final importResult = await BookImportService.instance.tuoTiedostot(
      tiedostoPolut: paths,
      kohdeHakemisto: widget.directoryPath,
      nykyisetKirjat: _kirjat,
    );

    if (mounted) {
      setState(() {
        _kirjat = importResult.updatedBooks;
        _skippedBooks = List.from(importResult.skipped);
      });

      if (importResult.importedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${importResult.importedCount} kirjaa lisätty /Books-kansioon!')),
        );
      }

      if (importResult.skipped.isNotEmpty) {
        _naytaSkippedBooksSivu();
      }
    }
  }

  Future<void> _suoritaKansionTuonti(String folderPath) async {
    final importResult = await BookImportService.instance.tuoKansiosta(
      lahdeKansio: folderPath,
      kohdeHakemisto: widget.directoryPath,
      nykyisetKirjat: _kirjat,
    );

    if (mounted) {
      setState(() {
        _kirjat = importResult.updatedBooks;
        _skippedBooks = List.from(importResult.skipped);
      });

      if (importResult.importedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${importResult.importedCount} kirjaa lisätty /Books-kansioon!')),
        );
      }

      if (importResult.skipped.isNotEmpty) {
        _naytaSkippedBooksSivu();
      }
    }
  }

  Future<void> _avaaKirja(IndexedBook kirja) async {
    final pos = await ReadingPositionService.haeLukukohta(
      kirja.path,
      oletusSivu: kirja.lastReadPage,
      oletusScrollRatio: kirja.lastReadScrollRatio,
    );
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => kirja.isPdf
            ? PdfLukuruutu(
                tiedostoPolku: kirja.path,
                aloitusSivu: pos.pageNumber,
              )
            : EpubLukuruutu(
                tiedostoPolku: kirja.path,
                aloitusSivu: pos.pageNumber,
                aloitusScrollRatio: pos.scrollOffsetRatio,
              ),
      ),
    );
    final indeksi = await IndexedBookScanner.lueIndeksi();
    if (!mounted) return;
    setState(() {
      _kirjat = indeksi;
    });
  }

  /// Avaa erillisen metatietohakusivun. Jos käyttäjä avaa kirjan hakusivulta
  /// pitkällä painalluksella, avataan kirja suoraan tästä niin, että kirjasta
  /// poistuttaessa palataan normaalisti kirjahyllyyn.
  Future<void> _avaaHakusivu() async {
    final IndexedBook? valittuKirja = await Navigator.push<IndexedBook>(
      context,
      MaterialPageRoute(
        builder: (context) => BookSearchPage(kirjat: _kirjat),
      ),
    );
    if (valittuKirja != null && mounted) {
      await _avaaKirja(valittuKirja);
    }
  }

  void _naytaSkippedBooksSivu() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => SkippedBooksPage(skippedBooks: _skippedBooks),
      ),
    );
  }

  // Asetukset ja ylläpito -dialogi
  void _avaaAsetukset() {
    BookTtsService.haePuhenopeus();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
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
                  const Text(
                    'Asetukset ja ylläpito',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(),
              // Hakemistotiedot ja hybriditallennustila (SAF / Suoraluku)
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
                        Text('${_kirjat.length} kirjaa', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueAccent, fontSize: 13)),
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
                              final ok = await BookStorageService.instance.valitseSafKansio();
                              if (!ctx.mounted) return;
                              Navigator.pop(ctx);
                              if (ok && mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('SAF-kirjakansio aktivoitu: ${BookStorageService.instance.activeLocationLabel}'),
                                    backgroundColor: Colors.teal.shade700,
                                  ),
                                );
                                _kaynnistaAutomaattinenLataus();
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
                                final ok = await BookStorageService.instance.vaihdaSuoralukuun();
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                if (ok && mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Vaihdettu suoralukuun (/Books).'),
                                    ),
                                  );
                                  _kaynnistaAutomaattinenLataus();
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
              // 2) Puhenopeuden säätöliukujana (vaikuttaa heti seuraavaan TTS-puheeseen)
              BookTtsService.rakennaPuhenopeusSaadin(),
              const SizedBox(height: 12),
              // Toiminto 1: Metatietojen ja kansikuvien haku /Books-kirjoista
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
                              _ajaMetatiedotUudelleen(pakotaKaikki: false);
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
                              _ajaMetatiedotUudelleen(pakotaKaikki: true);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(),
              // Toiminto 1b: Varmuuskopiointi ja palautus (JSON)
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
                              _vieVarmuuskopio();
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
                              _palautaVarmuuskopio();
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(),
              // Toiminto 2: Kirjat-hakemiston tyhjennys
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
                          _vahvistaJaTyhjennaKirjat();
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
    );
  }

  // Suorittaa metatietojen ja kansikuvien haun joko vain puuttuville tai kaikille /Books-kirjoille
  Future<void> _ajaMetatiedotUudelleen({required bool pakotaKaikki}) async {
    if (pakotaKaikki) {
      if (!mounted) return;
      final bool? vahvistettu = await showDialog<bool>(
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

      if (vahvistettu != true) return;
    }

    // 1. Varmistetaan tallennustilaoikeus (SAF-lupa tai suoralukuoikeus)
    final bool onOikeus = BookStorageService.instance.isSafMode
        ? await BookStorageService.instance.onkoKirjakansioKaytettavissa()
        : await PermissionHelper.pyydaTallennustilaOikeus();
    if (!onOikeus && mounted) {
      final String? valinta = await showDialog<String>(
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

      if (valinta == 'saf') {
        final safOk = await BookStorageService.instance.valitseSafKansio();
        if (!safOk) return;
      } else if (valinta == 'settings') {
        await openAppSettings();
        return;
      } else {
        return;
      }
    }

    if (!mounted) return;

    setState(() {
      _skannaaTaustalla = true;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          pakotaKaikki
              ? 'Luetaan kaikkien kirjojen metatiedot ja kansikuvat uudelleen hakemistosta ${widget.directoryPath}...'
              : 'Haetaan puuttuvat metatiedot ja kansikuvat hakemistosta ${widget.directoryPath}...',
        ),
        duration: const Duration(seconds: 2),
      ),
    );

    try {
      final tulos = await IndexedBookScanner.odotaUudelleenSkannaus(
        widget.directoryPath,
        pakotaUudelleenSkannaus: pakotaKaikki,
      );

      if (mounted) {
        setState(() {
          _kirjat = tulos;
          _skannaaTaustalla = false;
        });

        if (tulos.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Metatiedot luettu onnistuneesti (${tulos.length} kirjaa löydetty /Books-kansiosta)!'),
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
          _skannaaTaustalla = false;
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

  // Varoitus ja Kyllä / Ei -varmistus /Books-hakemiston tyhjennykselle
  Future<void> _vahvistaJaTyhjennaKirjat() async {
    final bool? vahvistus = await showDialog<bool>(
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
            Text('• Kaikki ${_kirjat.length} kirjaa (.pdf ja .epub)'),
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

    if (vahvistus != true || !mounted) return;

    setState(() {
      _skannaaTaustalla = true;
    });

    int poistetut = 0;
    try {
      poistetut = await IndexedBookScanner.tyhjennaKirjakansio(widget.directoryPath);
      BookSearchService.nollaaIstunto();
    } finally {
      if (mounted) {
        setState(() {
          _kirjat = [];
          _skippedBooks = [];
          _selectedCollection = null;
          _statusFilter = BookshelfStatusFilter.all;
          _activeScanEvent = null;
          _skannaaTaustalla = false;
        });
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('/Books-kansio tyhjennetty ($poistetut tiedostoa poistettu).'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  // Vahvistusdialogi yksittäisen kirjan poistolle (Kyllä / Ei)
  Future<void> _vahvistaJaPoistaKirja(IndexedBook kirja) async {
    final bool? vahvistettu = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        icon: const Icon(Icons.delete_forever, color: Colors.red, size: 40),
        title: const Text('Poistetaanko kirja?', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Haluatko varmasti poistaa kirjan laitteelta?'),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    kirja.title,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (kirja.author != 'Tuntematon' && kirja.author.isNotEmpty)
                    Text(kirja.author, style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text(
                    'Tiedosto: ${kirja.path}',
                    style: TextStyle(fontFamily: 'monospace', fontSize: 10, color: Colors.grey.shade600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Toiminto poistaa sekä kirjatiedoston että sen kansikuvat ja metatiedot.',
              style: TextStyle(fontSize: 11, color: Colors.red.shade700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Ei (Peruuta)'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.delete, size: 16),
            label: const Text('Kyllä, poista'),
            onPressed: () => Navigator.pop(dlgCtx, true),
          ),
        ],
      ),
    );

    if (vahvistettu == true) {
      await IndexedBookScanner.poistaYksittainenKirja(kirja);
      await ReadingPositionService.poistaLukukohta(kirja.path);

      if (mounted) {
        setState(() {
          _kirjat.removeWhere((k) => k.path == kirja.path);
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Kirja "${kirja.title}" poistettu laitteelta.'),
            backgroundColor: Colors.red.shade700,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  Future<void> _liitaLeikepoydaltaKenttaan(TextEditingController controller) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final liitettava = data?.text;
    if (liitettava == null || liitettava.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Leikepöydällä ei ole liitettävää tekstiä.'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    final sel = controller.selection;
    if (sel.isValid && sel.start >= 0 && sel.end >= 0) {
      final alku = controller.text.substring(0, sel.start);
      final loppu = controller.text.substring(sel.end);
      final uusiTeksti = '$alku$liitettava$loppu';
      controller.value = TextEditingValue(
        text: uusiTeksti,
        selection: TextSelection.collapsed(offset: alku.length + liitettava.length),
      );
    } else {
      controller.value = TextEditingValue(
        text: liitettava,
        selection: TextSelection.collapsed(offset: liitettava.length),
      );
    }
  }

  Widget _rakennaMuokkausKentta({
    required TextEditingController controller,
    required String labelText,
    IconData? prefixIcon,
    TextInputType keyboardType = TextInputType.text,
    bool naytaTyhjenna = true,
  }) {
    return TextField(
      controller: controller,
      enableInteractiveSelection: true,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: labelText,
        prefixIcon: prefixIcon != null ? Icon(prefixIcon) : null,
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.content_paste, size: 18),
              tooltip: 'Liitä leikepöydältä',
              visualDensity: VisualDensity.compact,
              onPressed: () => _liitaLeikepoydaltaKenttaan(controller),
            ),
            if (naytaTyhjenna)
              IconButton(
                icon: const Icon(Icons.clear, size: 18),
                tooltip: 'Tyhjennä kenttä',
                visualDensity: VisualDensity.compact,
                onPressed: () => controller.clear(),
              ),
          ],
        ),
      ),
    );
  }

  // Kirjan tietojen muokkausdialogi (esim. kun PDF:stä puuttuu kirjailija, sarja tai tagit)
  Future<void> _naytaMuokkausDialogi(IndexedBook kirja) async {
    final titleCtrl = TextEditingController(text: kirja.title);
    final authorCtrl = TextEditingController(text: kirja.author == 'Tuntematon' ? '' : kirja.author);
    final publisherCtrl = TextEditingController(text: kirja.publisher == 'Tuntematon' ? '' : kirja.publisher);
    final yearCtrl = TextEditingController(text: kirja.publishYear > 0 ? kirja.publishYear.toString() : (kirja.publishDateText == 'Tuntematon' ? '' : kirja.publishDateText));
    final seriesCtrl = TextEditingController(text: kirja.series);
    final seriesNumCtrl = TextEditingController(text: kirja.seriesNumber);
    final tagsCtrl = TextEditingController(text: kirja.tags.join(', '));
    bool onSuosikki = kirja.isFavorite;
    bool onLuettu = kirja.isFinished;
    final Set<String> valitutKokoelmat = Set<String>.from(kirja.collections);
    final List<String> kaikkiKokoelmat = _haeKaikkiKokoelmat();
    bool erikoiskyselyKaynnissa = false;
    String? erikoiskyselyStatus;

    final bool? tallenna = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Muokkaa kirjan tietoja'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (kirja.isPdf) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.blue.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue.shade700,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                          ),
                          icon: erikoiskyselyKaynnissa
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.auto_awesome, size: 20),
                          label: Text(
                            erikoiskyselyKaynnissa ? 'Luetaan metatietoja...' : 'Meta erikoiskysely',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          onPressed: erikoiskyselyKaynnissa
                              ? null
                              : () async {
                                  setDialogState(() {
                                    erikoiskyselyKaynnissa = true;
                                    erikoiskyselyStatus = 'Analysoidaan PDFBox + juniversalchardet...';
                                  });
                                  final res = await PdfMetadataChannel.extractPdfMetadata(
                                    kirja.path,
                                    saveBackToPdf: true,
                                  );
                                  if (res != null && res.success) {
                                    if (res.title.isNotEmpty) {
                                      titleCtrl.text = res.title;
                                    }
                                    if (res.author.isNotEmpty) {
                                      authorCtrl.text = res.author;
                                    }
                                    if (res.publisher.isNotEmpty) {
                                      publisherCtrl.text = res.publisher;
                                    }
                                    if (res.publishDateText.isNotEmpty) {
                                      yearCtrl.text = res.publishDateText;
                                    }
                                    if (res.tags.isNotEmpty) {
                                      tagsCtrl.text = res.tags.join(', ');
                                    }
                                    setDialogState(() {
                                      erikoiskyselyKaynnissa = false;
                                      final tallennusInfo = res.savedToPdf ? ' (Tallennettu PDF-tiedostoon)' : '';
                                      final kieliInfo = res.language.isNotEmpty ? ' • Kieli: ${res.language.toUpperCase()}' : '';
                                      erikoiskyselyStatus = 'Tunnistettu merkistö: ${res.detectedCharset}$kieliInfo$tallennusInfo';
                                    });
                                  } else {
                                    setDialogState(() {
                                      erikoiskyselyKaynnissa = false;
                                      erikoiskyselyStatus = res?.error ?? 'Tietojen luku epäonnistui';
                                    });
                                  }
                                },
                        ),
                        if (erikoiskyselyStatus != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            erikoiskyselyStatus!,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: erikoiskyselyStatus!.contains('epäonnistui')
                                  ? Colors.red.shade700
                                  : Colors.blue.shade900,
                              fontWeight: FontWeight.w500,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                if (kirja.fileAddedTimestamp > 0 || kirja.fileModifiedTimestamp > 0) ...[
                  Builder(builder: (context) {
                    final t = kirja.fileAddedTimestamp > 0 ? kirja.fileAddedTimestamp : kirja.fileModifiedTimestamp;
                    final dt = DateTime.fromMillisecondsSinceEpoch(t);
                    final pvm = '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8.0),
                      child: Text(
                        'Tuotu kirjahyllyyn: $pvm',
                        style: TextStyle(fontSize: 11.5, color: Colors.blueGrey.shade700, fontStyle: FontStyle.italic),
                      ),
                    );
                  }),
                  const Divider(),
                ],
                _rakennaMuokkausKentta(
                  controller: titleCtrl,
                  labelText: 'Kirjan nimi',
                  prefixIcon: Icons.book,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  controller: authorCtrl,
                  labelText: 'Kirjailija',
                  prefixIcon: Icons.person,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  controller: publisherCtrl,
                  labelText: 'Kustantaja',
                  prefixIcon: Icons.business,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  controller: yearCtrl,
                  labelText: 'Julkaisuvuosi / -aika',
                  prefixIcon: Icons.calendar_today,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: _rakennaMuokkausKentta(
                        controller: seriesCtrl,
                        labelText: 'Sarja',
                        prefixIcon: Icons.collections_bookmark,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 1,
                      child: _rakennaMuokkausKentta(
                        controller: seriesNumCtrl,
                        labelText: 'Osa #',
                        naytaTyhjenna: false,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  controller: tagsCtrl,
                  labelText: 'Tagit (erottele pilkulla)',
                  prefixIcon: Icons.label,
                ),
                const SizedBox(height: 10),
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Suosikki', style: TextStyle(fontSize: 12.5)),
                        secondary: Icon(
                          onSuosikki ? Icons.star : Icons.star_border,
                          color: Colors.amber.shade700,
                          size: 20,
                        ),
                        value: onSuosikki,
                        onChanged: (v) => setDialogState(() => onSuosikki = v ?? false),
                      ),
                    ),
                    Expanded(
                      child: CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Luettu', style: TextStyle(fontSize: 12.5)),
                        secondary: Icon(
                          onLuettu ? Icons.check_circle : Icons.check_circle_outline,
                          color: Colors.green.shade700,
                          size: 20,
                        ),
                        value: onLuettu,
                        onChanged: (v) => setDialogState(() => onLuettu = v ?? false),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Kokoelmat / Hyllyt:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                if (kaikkiKokoelmat.isEmpty)
                  Text(
                    'Luo kokoelmia kirjahyllyn "+ Kokoelma" -napilla.',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  )
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: kaikkiKokoelmat.map((kol) {
                      final selected = valitutKokoelmat.contains(kol);
                      return FilterChip(
                        label: Text(kol, style: const TextStyle(fontSize: 11.5)),
                        selected: selected,
                        visualDensity: VisualDensity.compact,
                        onSelected: (sel) {
                          setDialogState(() {
                            if (sel) {
                              valitutKokoelmat.add(kol);
                            } else {
                              valitutKokoelmat.remove(kol);
                            }
                          });
                        },
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Peruuta'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Tallenna'),
            ),
          ],
        ),
      ),
    );

    if (tallenna == true) {
      kirja.title = titleCtrl.text.trim().isNotEmpty ? titleCtrl.text.trim() : kirja.title;
      kirja.author = authorCtrl.text.trim().isNotEmpty ? authorCtrl.text.trim() : 'Tuntematon';
      kirja.publisher = publisherCtrl.text.trim().isNotEmpty ? publisherCtrl.text.trim() : 'Tuntematon';
      final yearStr = yearCtrl.text.trim();
      final parsedYear = int.tryParse(yearStr);
      if (parsedYear != null && parsedYear > 0) {
        kirja.publishYear = parsedYear;
        kirja.publishDateText = yearStr;
      } else if (yearStr.isNotEmpty) {
        kirja.publishYear = 0;
        kirja.publishDateText = yearStr;
      } else {
        kirja.publishYear = 0;
        kirja.publishDateText = 'Tuntematon';
      }
      kirja.series = seriesCtrl.text.trim();
      kirja.seriesNumber = seriesNumCtrl.text.trim();
      kirja.tags = tagsCtrl.text
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      kirja.isFavorite = onSuosikki;
      kirja.isFinished = onLuettu;
      kirja.collections = valitutKokoelmat.toList();
      kirja.hasCustomMetadata = true;
      final int mtime = await BookStorageService.instance.haeMuokkausaika(kirja.path);
      if (mtime > 0) {
        kirja.fileModifiedTimestamp = mtime;
      }

      await IndexedBookScanner.paivitaKirjanTiedot(kirja);
      if (mounted) {
        setState(() {
          final idx = _kirjat.indexWhere((k) => k.path == kirja.path);
          if (idx != -1) {
            _kirjat[idx] = kirja;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Kirjan tiedot päivitetty!')),
        );
      }
    }

    Future.delayed(const Duration(milliseconds: 300), () {
      titleCtrl.dispose();
      authorCtrl.dispose();
      publisherCtrl.dispose();
      yearCtrl.dispose();
      seriesCtrl.dispose();
      seriesNumCtrl.dispose();
      tagsCtrl.dispose();
    });
  }

  // Suodatus (lukutila + kokoelmat) ja lajittelu
  List<IndexedBook> _haeSuodatetutJaLajitellutKirjat() {
    List<IndexedBook> lista = List<IndexedBook>.from(_kirjat);

    if (_selectedCollection != null) {
      lista = lista.where((k) => k.collections.contains(_selectedCollection)).toList();
    } else {
      switch (_statusFilter) {
        case BookshelfStatusFilter.all:
          break;
        case BookshelfStatusFilter.inProgress:
          lista = lista.where((k) => k.isInProgress).toList();
          break;
        case BookshelfStatusFilter.favorites:
          lista = lista.where((k) => k.isFavorite).toList();
          break;
        case BookshelfStatusFilter.finished:
          lista = lista.where((k) => k.isFinished).toList();
          break;
      }
    }

    // Lajittelu kriteerin mukaan
    lista.sort((a, b) {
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
          final aAika = a.fileAddedTimestamp > 0 ? a.fileAddedTimestamp : a.fileModifiedTimestamp;
          final bAika = b.fileAddedTimestamp > 0 ? b.fileAddedTimestamp : b.fileModifiedTimestamp;
          cmp = aAika.compareTo(bAika);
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

      // Toissijainen lajittelu aina nimen mukaan
      if (cmp == 0) {
        cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      }

      return _sortAscending ? cmp : -cmp;
    });

    return lista;
  }

  String _haeSuuntaTeksti() {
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

  Widget _rakennaEdistymisBanneriKortti({
    required Color taustaVari,
    required Color reunaVari,
    required IconData ikoni,
    required Color ikoniVari,
    required String otsikko,
    required Color otsikkoVari,
    required String alaotsikko,
    required bool naytaPalkki,
    required double? edistymisArvo,
    required Color palkkiTaustaVari,
    required Color palkkiVari,
    Widget? oikeaToiminto,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: taustaVari,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: reunaVari),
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
              Icon(ikoni, size: 20, color: ikoniVari),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  otsikko,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12.5,
                    color: otsikkoVari,
                  ),
                ),
              ),
              ?oikeaToiminto,
            ],
          ),
          if (alaotsikko.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              alaotsikko,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: Colors.grey[700], fontStyle: FontStyle.italic),
            ),
          ],
          if (naytaPalkki) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: edistymisArvo,
                minHeight: 5,
                backgroundColor: palkkiTaustaVari,
                valueColor: AlwaysStoppedAnimation<Color>(palkkiVari),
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
          return _rakennaEdistymisBanneriKortti(
            taustaVari: isRunning
                ? Colors.blue.shade50
                : (progress.importedCount > 0 ? Colors.green.shade50 : Colors.grey.shade100),
            reunaVari: isRunning
                ? Colors.blue.shade300
                : (progress.importedCount > 0 ? Colors.green.shade300 : Colors.grey.shade300),
            ikoni: isRunning
                ? Icons.sync
                : (progress.importedCount > 0 ? Icons.check_circle : Icons.info_outline),
            ikoniVari: isRunning
                ? Colors.blue.shade700
                : (progress.importedCount > 0 ? Colors.green.shade700 : Colors.grey.shade700),
            otsikko: progress.statusText,
            otsikkoVari: isRunning
                ? Colors.blue.shade900
                : (progress.importedCount > 0 ? Colors.green.shade900 : Colors.grey.shade800),
            alaotsikko: progress.currentItemName,
            naytaPalkki: isRunning,
            edistymisArvo: progress.total > 0 ? progress.progressRatio : null,
            palkkiTaustaVari: Colors.blue.shade100,
            palkkiVari: Colors.blue.shade600,
            oikeaToiminto: isRunning
                ? TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => BookImportService.instance.peruuta(),
                    child: const Text('Peruuta', style: TextStyle(color: Colors.red, fontSize: 12)),
                  )
                : IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => BookImportService.instance.nollaaTila(),
                  ),
          );
        }

        final scan = _activeScanEvent;
        if (scan == null || !scan.isScanning) {
          return const SizedBox.shrink();
        }

        return _rakennaEdistymisBanneriKortti(
          taustaVari: Colors.amber.shade50,
          reunaVari: Colors.amber.shade300,
          ikoni: Icons.sync,
          ikoniVari: Colors.orange.shade800,
          otsikko: scan.statusText,
          otsikkoVari: Colors.orange.shade900,
          alaotsikko: scan.currentBookName,
          naytaPalkki: true,
          edistymisArvo: scan.total > 0 ? scan.progressRatio : null,
          palkkiTaustaVari: Colors.amber.shade100,
          palkkiVari: Colors.orange.shade700,
          oikeaToiminto: scan.total > 0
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

  @override
  Widget build(BuildContext context) {
    final suodatetutKirjat = _haeSuodatetutJaLajitellutKirjat();

    final onkoOletusLajittelu = _selectedSort == BookSortCriteria.lastRead && !_sortAscending;
    final viimeisin = (onkoOletusLajittelu && suodatetutKirjat.isNotEmpty && suodatetutKirjat.first.lastReadTimestamp > 0)
        ? suodatetutKirjat.first
        : null;
    final muutKirjat = viimeisin != null ? suodatetutKirjat.skip(1).toList() : suodatetutKirjat;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kirjahylly'),
        backgroundColor: Colors.blueAccent,
        bottom: _skannaaTaustalla
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(
                  minHeight: 4,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.orange),
                ),
              )
            : null,
        actions: [
          IconButton(
            icon: const Icon(Icons.search, color: Colors.black),
            tooltip: 'Hae kirjoista metatiedoilla',
            onPressed: _avaaHakusivu,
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
              tooltip: 'Ohitetut tiedostot',
              onPressed: _naytaSkippedBooksSivu,
              style: IconButton.styleFrom(
                backgroundColor: Colors.white10,
                shape: const CircleBorder(),
              ),
            ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.add, color: Colors.black),
            tooltip: 'Tuo kirjoja (.pdf / .epub)',
            onPressed: _lisaaUusiaKirjoja,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.black),
            tooltip: 'Päivitä kirjahylly',
            onPressed: () => _kaynnistaAutomaattinenLataus(),
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.black),
            tooltip: 'Asetukset ja ylläpito',
            onPressed: _avaaAsetukset,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white10,
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _ladataanAluksi
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _buildImportProgressBanner(),

                // Lukutila- ja kokoelmasuodattimet (Kaikki / Kesken / Suosikit / Luetut + Omat kokoelmat)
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
                                filter.label,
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
                        ..._haeKaikkiKokoelmat().map((kol) {
                          final isSelected = _selectedCollection == kol;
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
                                kol,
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
                                  _selectedCollection = isSelected ? null : kol;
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
                          onPressed: _luoUusiKokoelmaDialogi,
                        ),
                      ],
                    ),
                  ),
                ),

                // Lajittelupalkki (Scrollattavat valintasirut ja suuntapainike)
                Container(
                  color: Colors.grey.shade100,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Suuntapainike (Nouseva / Laskeva)
                        ActionChip(
                          avatar: Icon(
                            _sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
                            size: 16,
                            color: Colors.blueAccent,
                          ),
                          label: Text(
                            _haeSuuntaTeksti(),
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
                        // Lajittelukriteerit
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
                                        _sortAscending = false; // Uusin ensin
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

                // Kirjalistaus
                Expanded(
                  child: suodatetutKirjat.isEmpty
                      ? const Center(
                          child: Text(
                            'Hakemisto on tyhjä.',
                            style: TextStyle(fontSize: 15, color: Colors.grey),
                          ),
                        )
                      : CustomScrollView(
                          slivers: [
                            if (viimeisin != null)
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
                                          child: _buildBookCard(viimeisin, isHighlight: true),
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
                                    final kirja = muutKirjat[index];
                                    return _buildBookCard(kirja);
                                  },
                                  childCount: muutKirjat.length,
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _rakennaOletusKansiKuvake(IndexedBook kirja) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.grey[200],
        borderRadius: BorderRadius.circular(4),
      ),
      child: Icon(
        kirja.isPdf ? Icons.picture_as_pdf : Icons.book,
        size: 26,
        color: kirja.isPdf ? Colors.redAccent : Colors.teal,
      ),
    );
  }

  Widget _buildBookCard(IndexedBook kirja, {bool isHighlight = false}) {
    final int tuontiAika = kirja.fileAddedTimestamp > 0 ? kirja.fileAddedTimestamp : kirja.fileModifiedTimestamp;
    String tuontiPvmStr = '';
    if (tuontiAika > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(tuontiAika);
      tuontiPvmStr = '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    }

    final String? thumbPolku = kirja.getCachedThumbnailPath();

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
          // 1. Vasen 85%: lukemisen avaaminen ja pitkä painallus muokkaukseen
          Expanded(
            flex: 85,
            child: InkWell(
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
              onTap: () => _avaaKirja(kirja),
              onLongPress: () => _naytaMuokkausDialogi(kirja),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Kannen esikatselu (kevyt cacheWidth-dekoodaus ilman FutureBuilder- tai levykutsuja)
                  Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: SizedBox(
                      width: 66,
                      height: 94,
                      child: (thumbPolku != null && thumbPolku.isNotEmpty)
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.file(
                                File(thumbPolku),
                                fit: BoxFit.cover,
                                cacheWidth: 180,
                                filterQuality: FilterQuality.medium,
                                key: ValueKey('${thumbPolku}_${kirja.fileModifiedTimestamp}'),
                                errorBuilder: (context, error, stackTrace) =>
                                    _rakennaOletusKansiKuvake(kirja),
                              ),
                            )
                          : _rakennaOletusKansiKuvake(kirja),
                    ),
                  ),

                  // Kirjan metatiedot
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 6, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // Nimi (täysi leveys tekstialueella, ilman oikean laidan ikonien ahdistamista)
                          Text(
                            kirja.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, height: 1.2),
                          ),
                          const SizedBox(height: 1),

                          // Kirjailija
                          if (kirja.author != 'Tuntematon' && kirja.author.isNotEmpty)
                            Text(
                              kirja.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: Colors.blueGrey[800], fontWeight: FontWeight.w500),
                            ),

                          // Kustantaja / Vuosi
                          if (kirja.publisher != 'Tuntematon' || kirja.publishYear > 0)
                            Text(
                              [
                                if (kirja.publisher != 'Tuntematon') kirja.publisher,
                                if (kirja.publishYear > 0) '${kirja.publishYear}'
                                else if (kirja.publishDateText != 'Tuntematon' && kirja.publishDateText.isNotEmpty) kirja.publishDateText,
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 9, color: Colors.grey[600]),
                            ),

                          // Sarja
                          if (kirja.series.isNotEmpty)
                            Text(
                              'Sarja: ${kirja.series}${kirja.seriesNumber.isNotEmpty ? ' #${kirja.seriesNumber}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 9, color: Colors.indigo, fontWeight: FontWeight.w600),
                            ),

                          // Tagit
                          if (kirja.tags.isNotEmpty)
                            Text(
                              kirja.tags.take(3).join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 8.5, color: Colors.teal.shade800, fontStyle: FontStyle.italic),
                            ),

                          // Alarivi: Lukukohta + edistymispalkki + suosikki/luettu-merkki
                          Builder(builder: (context) {
                            final double? ratio = kirja.progressRatio;
                            final int? pct = ratio != null ? (ratio * 100).round() : null;
                            final String sivuTeksti = kirja.isFinished
                                ? 'Luettu (100%)'
                                : (kirja.lastReadTimestamp > 0
                                    ? (kirja.totalPages > 0
                                        ? '${kirja.isPdf ? "S." : "Luku"} ${kirja.lastReadPage}/${kirja.totalPages} ($pct%)'
                                        : '${kirja.isPdf ? "Kohta: sivu" : "Kohta: luku"} ${kirja.lastReadPage}')
                                    : (kirja.totalPages > 0
                                        ? '${kirja.totalPages} ${kirja.isPdf ? "sivua" : "lukua"}'
                                        : ''));

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    if (kirja.isFavorite)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 3),
                                        child: Icon(Icons.star, size: 12, color: Colors.amber.shade700),
                                      ),
                                    if (kirja.isFinished)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 3),
                                        child: Icon(Icons.check_circle, size: 12, color: Colors.green.shade700),
                                      ),
                                    if (sivuTeksti.isNotEmpty)
                                      Expanded(
                                        child: Text(
                                          sivuTeksti,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 9.0,
                                            color: kirja.isFinished
                                                ? Colors.green.shade800
                                                : Colors.teal.shade700,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                if (ratio != null && (kirja.lastReadTimestamp > 0 || kirja.isFinished)) ...[
                                  const SizedBox(height: 2),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value: ratio,
                                      minHeight: 3,
                                      backgroundColor: Colors.grey.shade200,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        kirja.isFinished ? Colors.green : Colors.blueAccent,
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

          // 2. Oikea 15%: ikonit ja niiden painallukset (ei avaa kirjaa)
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
                  // Ylhäällä: Muokkausikoni
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(Icons.edit_outlined, size: 18, color: Colors.blue.shade700),
                    tooltip: 'Muokkaa kirjan metatietoja',
                    onPressed: () => _naytaMuokkausDialogi(kirja),
                  ),

                  // Alhaalla: Poistoikoni aivan lähellä alapuolen PDF/EPUB-tekstejä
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
                        onPressed: () => _vahvistaJaPoistaKirja(kirja),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: kirja.isPdf ? Colors.red.shade700 : Colors.teal.shade700,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              kirja.isPdf ? Icons.picture_as_pdf : Icons.menu_book,
                              size: 9,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              kirja.isPdf ? 'PDF' : 'EPUB',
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
                      if (tuontiPvmStr.isNotEmpty) ...[
                        const SizedBox(height: 1),
                        Text(
                          tuontiPvmStr,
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
              onPressed: () => _copyToClipboard(context, book.title),
            ),
          );
        },
      ),
    );
  }
}
