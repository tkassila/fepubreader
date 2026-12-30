import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/indexed_book_scanner.dart';
import '../util/app_locale_service.dart';
import '../util/book_search_service.dart';
import '../util/book_storage_service.dart';
import 'book_item_dialogs.dart';

class _SearchControlItem {
  final int id;
  final TextEditingController controller;
  BookMetaField field;

  _SearchControlItem({
    required this.id,
    required this.field,
    String initialText = '',
  }) : controller = TextEditingController(text: initialText);

  BookSearchCriterion toCriterion() => BookSearchCriterion(
        field: field,
        query: controller.text,
      );

  void dispose() {
    controller.dispose();
  }
}

/// Separate multi-criterion metadata search page for the bookshelf.
/// Returns an [IndexedBook] via `Navigator.pop(context, book)`
/// when the user opens a book with a long press for reading.
class BookSearchPage extends StatefulWidget {
  final List<IndexedBook> kirjat;
  final List<String> kaikkiKokoelmat;
  final ValueChanged<IndexedBook>? onKirjaPaivitetty;
  final ValueChanged<IndexedBook>? onKirjaPoistettu;
  final ValueChanged<String>? onKokoelmaLuotu;

  const BookSearchPage({
    super.key,
    required this.kirjat,
    this.kaikkiKokoelmat = const [],
    this.onKirjaPaivitetty,
    this.onKirjaPoistettu,
    this.onKokoelmaLuotu,
  });

  @override
  State<BookSearchPage> createState() => _BookSearchPageState();
}

class _BookSearchPageState extends State<BookSearchPage> {
  final List<_SearchControlItem> _controls = [];
  int _nextControlId = 1;
  bool _caseSensitive = false;
  bool _duplicatesMode = false;

  late List<IndexedBook> _allBooks;
  bool _searchPerformed = false;
  bool _loadedSavedCriteria = false;
  List<IndexedBook> _results = [];
  String? _expandedBookPath;

  @override
  void initState() {
    super.initState();
    _allBooks = List<IndexedBook>.from(widget.kirjat);
    _initSearchState();
  }

  Future<void> _initSearchState() async {
    // 1. If the session holds a previous search and results (e.g. returned from reading a book),
    // restore both immediately until a new search is performed.
    final session = BookSearchService.loadFromSession(_allBooks);
    if (session != null && session.ehdot.isNotEmpty) {
      setState(() {
        _replaceControls(session.ehdot);
        _caseSensitive = session.caseSensitive;
        _results = session.tulokset;
        _searchPerformed = true;
        _loadedSavedCriteria = false;
      });
      return;
    }

    // Initialize at least one search control immediately so the page is ready to use
    _controls.add(
      _SearchControlItem(
        id: _nextControlId++,
        field: BookMetaField.title,
      ),
    );

    // 2. If there are no session results (e.g. app was restarted),
    // load previous search criteria from disk (without old results).
    final saved = await BookSearchService.lataaHakuehdotLevylta();
    if (!mounted) return;
    if (saved != null && saved.ehdot.isNotEmpty) {
      setState(() {
        _replaceControls(saved.ehdot);
        _caseSensitive = saved.caseSensitive;
        _searchPerformed = false;
        _results = [];
        _loadedSavedCriteria =
            saved.ehdot.any((e) => e.query.trim().isNotEmpty) ||
                saved.ehdot.length > 1;
      });
    }
  }

  void _replaceControls(List<BookSearchCriterion> criteria) {
    for (final item in _controls) {
      item.dispose();
    }
    _controls.clear();
    for (final criterion in criteria) {
      _controls.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: criterion.field,
          initialText: criterion.query,
        ),
      );
    }
    if (_controls.isEmpty) {
      _controls.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: BookMetaField.title,
        ),
      );
    }
  }

  @override
  void dispose() {
    for (final item in _controls) {
      item.dispose();
    }
    super.dispose();
  }

  List<BookSearchCriterion> _currentCriteria() {
    return _controls.map((item) => item.toCriterion()).toList();
  }

  void _saveCriteriaToDisk() {
    BookSearchService.saveCriteriaToDisk(
      ehdot: _currentCriteria(),
      caseSensitive: _caseSensitive,
    );
  }

  /// Performs a cumulative search across all books in the bookshelf, saves the criteria
  /// to disk, and stores criteria + results in session memory.
  void _performSearch({bool hideKeyboard = true}) {
    if (hideKeyboard) {
      FocusScope.of(context).unfocus();
    }
    final criteria = _currentCriteria();
    final List<IndexedBook> baseBooks = _duplicatesMode
        ? BookSearchService.findDuplicatesByTitle(
            _allBooks,
            caseSensitive: _caseSensitive,
          )
        : _allBooks;
    final filtered = BookSearchService.filterBooks(
      baseBooks,
      criteria,
      caseSensitive: _caseSensitive,
    );

    BookSearchService.saveToSession(
      ehdot: criteria,
      caseSensitive: _caseSensitive,
      tulokset: filtered,
    );
    BookSearchService.saveCriteriaToDisk(
      ehdot: criteria,
      caseSensitive: _caseSensitive,
    );

    setState(() {
      _results = filtered;
      _searchPerformed = true;
      _loadedSavedCriteria = false;
      if (_expandedBookPath != null &&
          !filtered.any((b) => b.path == _expandedBookPath)) {
        _expandedBookPath = null;
      }
    });
  }

  /// Performs a dynamic search immediately when criteria change (text edit,
  /// metadata field change, adding/removing criteria, or Aa toggle) and saves criteria to disk.
  void _updateOnCriteriaChange() {
    _performSearch(hideKeyboard: false);
  }

  void _addSearchControl() {
    setState(() {
      final newField = BookSearchService.oletusKenttaIndeksille(_controls.length);
      _controls.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: newField,
        ),
      );
    });
    _updateOnCriteriaChange();
  }

  void _removeSearchControl(int index) {
    // The first search control cannot be removed
    if (index <= 0 || index >= _controls.length) return;
    setState(() {
      final removed = _controls.removeAt(index);
      removed.dispose();
    });
    _updateOnCriteriaChange();
  }

  void _clearSearchCriteria() {
    FocusScope.of(context).unfocus();
    setState(() {
      _replaceControls([const BookSearchCriterion(field: BookMetaField.title)]);
      _caseSensitive = false;
      _duplicatesMode = false;
      _searchPerformed = false;
      _loadedSavedCriteria = false;
      _results = [];
      _expandedBookPath = null;
    });
    BookSearchService.clearSession();
    _saveCriteriaToDisk();
  }

  void _openBookForReading(IndexedBook book) {
    HapticFeedback.mediumImpact();
    // Ensure the current search and results remain in session,
    // and return through the bookshelf directly to reading the book.
    BookSearchService.saveToSession(
      ehdot: _currentCriteria(),
      caseSensitive: _caseSensitive,
      tulokset: _results,
    );
    _saveCriteriaToDisk();
    Navigator.pop(context, book);
  }

  final List<String> _extraCollections = [];

  List<String> _getCollectionsForEdit() {
    final Set<String> all = {...widget.kaikkiKokoelmat, ..._extraCollections};
    for (final b in _allBooks) {
      all.addAll(b.collections);
    }
    final list = all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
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
      if (!_extraCollections.contains(name)) {
        setState(() {
          _extraCollections.add(name);
        });
      }
      widget.onKokoelmaLuotu?.call(name);
    }
  }

  Future<void> _showAddToCollectionMenu(IndexedBook book) async {
    await BookItemDialogs.showAddToCollectionMenu(
      context: context,
      book: book,
      collections: _getCollectionsForEdit(),
      onEdit: () => _editBookMetadata(book),
      onCreateNewCollection: _showNewCollectionDialog,
      onBookUpdated: () {
        if (mounted) {
          setState(() {});
        }
        widget.onKirjaPaivitetty?.call(book);
      },
    );
  }

  Future<void> _editBookMetadata(IndexedBook book) async {
    final bool saved = await BookItemDialogs.naytaMuokkausDialogi(
      context,
      book,
      kaikkiKokoelmat: _getCollectionsForEdit(),
    );
    if (!saved || !mounted) return;
    final idx = _allBooks.indexWhere((b) => b.path == book.path);
    if (idx != -1) {
      _allBooks[idx] = book;
    }
    widget.onKirjaPaivitetty?.call(book);
    _performSearch(hideKeyboard: false);
  }

  Future<void> _confirmAndDeleteBook(IndexedBook book) async {
    if (_duplicatesMode) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (dlgCtx) => AlertDialog(
          title: const Text('Poista duplikaattikirja?'),
          content: Text(
            'Haluatko poistaa kirjan "${book.title}" (${book.isPdf ? 'PDF' : 'EPUB'})?\n\n'
            'Kirjan metatiedot säilytetään tilassa "Käyttäjän poistama", eikä sitä ladata enää uutena kirjana ennen kuin metatiedot poistetaan "Poistetut kirjat" -näkymästä.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Peruuta'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Poista'),
              onPressed: () => Navigator.pop(dlgCtx, true),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await IndexedBookScanner.markBookDeletedByUser(book);
      if (!mounted) return;
      setState(() {
        _allBooks.removeWhere((b) => b.path == book.path);
        if (_expandedBookPath == book.path) {
          _expandedBookPath = null;
        }
      });
      _performSearch(hideKeyboard: false);
      widget.onKirjaPoistettu?.call(book);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Duplikaatti "${book.title}" poistettu (metatiedot säilytetty tilassa "Käyttäjän poistama").',
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    final bool deleted = await BookItemDialogs.vahvistaJaPoistaKirja(
      context,
      book,
    );
    if (!deleted || !mounted) return;
    setState(() {
      _allBooks.removeWhere((b) => b.path == book.path);
      _results.removeWhere((b) => b.path == book.path);
      if (_expandedBookPath == book.path) {
        _expandedBookPath = null;
      }
    });
    BookSearchService.saveToSession(
      ehdot: _currentCriteria(),
      caseSensitive: _caseSensitive,
      tulokset: _results,
    );
    widget.onKirjaPoistettu?.call(book);
  }

  void _openDeletedBooksPage() {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => const DeletedBooksPage(),
      ),
    );
  }

  Future<void> _openManuallyImportedBooksPage() async {
    final selected = await Navigator.push<IndexedBook>(
      context,
      MaterialPageRoute(
        builder: (context) => ManuallyImportedBooksPage(
          books: _allBooks,
          kaikkiKokoelmat: _getCollectionsForEdit(),
          onBookUpdated: (updated) {
            final idx = _allBooks.indexWhere((b) => b.path == updated.path);
            if (idx != -1) {
              _allBooks[idx] = updated;
            }
            widget.onKirjaPaivitetty?.call(updated);
            if (mounted && _searchPerformed) {
              _performSearch(hideKeyboard: false);
            }
          },
          onBookDeleted: (deleted) {
            if (mounted) {
              setState(() {
                _allBooks.removeWhere((b) => b.path == deleted.path);
                _results.removeWhere((b) => b.path == deleted.path);
                if (_expandedBookPath == deleted.path) {
                  _expandedBookPath = null;
                }
              });
              BookSearchService.saveToSession(
                ehdot: _currentCriteria(),
                caseSensitive: _caseSensitive,
                tulokset: _results,
              );
            }
            widget.onKirjaPoistettu?.call(deleted);
          },
        ),
      ),
    );
    if (selected != null && mounted) {
      Navigator.pop(context, selected);
    }
  }

  Future<void> _exportReadBooksJson() async {
    final written = await IndexedBookScanner.exportReadBooksJson();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (written != null && written.isNotEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Tallennettu: ${IndexedBookScanner.readBooksFileName}'),
          backgroundColor: Colors.green.shade700,
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: const Text('Tiedoston read_books.json kirjoitus epäonnistui.'),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _buildSearchControl(int index, _SearchControlItem item) {
    final bool canRemove = index > 0;
    return Card(
      key: ValueKey('search_control_${item.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 1.5,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: index == 0 ? Colors.blue.shade200 : Colors.teal.shade200,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: index == 0 ? Colors.blue.shade50 : Colors.teal.shade50,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    index == 0 ? 'Hakuehto 1' : 'Hakuehto ${index + 1} (rajaa tulosta)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: index == 0 ? Colors.blue.shade900 : Colors.teal.shade900,
                    ),
                  ),
                ),
                const Spacer(),
                if (canRemove)
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent, size: 22),
                    tooltip: 'Poista hakuehto',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => _removeSearchControl(index),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // 1. Top of control: text field for search query
            TextField(
              controller: item.controller,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Hae kentästä ${item.field.label.toLowerCase()}...',
                prefixIcon: const Icon(Icons.search, size: 19),
                suffixIcon: item.controller.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        tooltip: 'Tyhjennä kenttä',
                        onPressed: () {
                          setState(() {
                            item.controller.clear();
                          });
                          _updateOnCriteriaChange();
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
              onChanged: (_) {
                setState(() {});
                _updateOnCriteriaChange();
              },
              onSubmitted: (_) => _performSearch(),
            ),
            const SizedBox(height: 8),
            // 2. Below the text field: dropdown for selecting the metadata field
            DropdownButtonFormField<BookMetaField>(
              initialValue: item.field,
              isExpanded: true,
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Metatietokenttä',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: BookMetaField.values
                  .map(
                    (f) => DropdownMenuItem<BookMetaField>(
                      value: f,
                      child: Text(
                        f.label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (newField) {
                if (newField == null) return;
                setState(() {
                  item.field = newField;
                });
                _updateOnCriteriaChange();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultRow(IndexedBook book) {
    final bool isExpanded = _expandedBookPath == book.path;
    return _BookSearchStyleCard(
      key: ValueKey('search_result_${book.path}'),
      book: book,
      isExpanded: isExpanded,
      onToggleExpand: () {
        // Short tap expands/collapses the book metadata below the selected row
        setState(() {
          _expandedBookPath = isExpanded ? null : book.path;
        });
      },
      onOpenBook: () => _openBookForReading(book),
      onLongPress: () => _showAddToCollectionMenu(book),
      onEdit: () => _editBookMetadata(book),
      onDelete: () => _confirmAndDeleteBook(book),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          tooltip: 'Palaa kirjahyllyyn',
          onPressed: () {
            _saveCriteriaToDisk();
            Navigator.pop(context);
          },
        ),
        title: ValueListenableBuilder<String>(
          valueListenable: AppLocaleService.effectiveLangNotifier,
          builder: (context, activeLang, _) => Text(
            AppLocaleService.t('searchPageTitle', activeLang),
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ),
        backgroundColor: Colors.blueAccent,
        actions: [
          IconButton(
            icon: const Icon(Icons.sync, color: Colors.white),
            tooltip: AppLocaleService.t('exportReadBooksTooltip'),
            onPressed: _exportReadBooksJson,
          ),
          IconButton(
            icon: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: _caseSensitive ? Colors.amberAccent : Colors.white24,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'Aa',
                style: TextStyle(
                  color: _caseSensitive ? Colors.black87 : Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
            tooltip: _caseSensitive
                ? 'Kirjainkoolla on väliä (Case-sensitive)'
                : 'Kirjainkoosta riippumaton haku (incase)',
            onPressed: () {
              setState(() {
                _caseSensitive = !_caseSensitive;
              });
              _updateOnCriteriaChange();
            },
          ),
          IconButton(
            icon: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: _duplicatesMode ? Colors.amberAccent : Colors.white24,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                Icons.copy_all,
                size: 20,
                color: _duplicatesMode ? Colors.black87 : Colors.white,
              ),
            ),
            tooltip: 'Hae duplikaateja',
            onPressed: () {
              setState(() {
                _duplicatesMode = !_duplicatesMode;
              });
              _performSearch();
            },
          ),
          IconButton(
            icon: const Icon(Icons.drive_folder_upload, color: Colors.white),
            tooltip: 'Itse tuodut kirjat',
            onPressed: _openManuallyImportedBooksPage,
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep, color: Colors.white),
            tooltip: 'Poistetut kirjat',
            onPressed: _openDeletedBooksPage,
          ),
          IconButton(
            icon: const Icon(Icons.clear_all, color: Colors.white),
            tooltip: 'Tyhjennä kaikki hakuehdot',
            onPressed: _clearSearchCriteria,
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          // Top section: stacked search controls + Add criterion + Search button
          SliverToBoxAdapter(
            child: Container(
              color: Colors.grey.shade50,
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int i = 0; i < _controls.length; i++)
                    _buildSearchControl(i, _controls[i]),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                          label: const Text('Lisää hakuehto'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.blue.shade800,
                            side: BorderSide(color: Colors.blue.shade300),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                          onPressed: _addSearchControl,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.search, size: 20),
                          label: const Text(
                            'Hae',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blueAccent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                          onPressed: () => _performSearch(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Info bar showing result count and hint
          SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                border: Border(
                  top: BorderSide(color: Colors.blue.shade100),
                  bottom: BorderSide(color: Colors.blue.shade100),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _searchPerformed ? Icons.library_books : Icons.info_outline,
                    size: 16,
                    color: Colors.blue.shade800,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _duplicatesMode
                          ? (_results.isEmpty
                              ? 'Duplikaatit: 0 kirjaa (ei samannimisiä kirjoja hakuehdoilla)'
                              : 'Duplikaatit: ${_results.length} kirjaa • Voit rajata hakuehdoilla tai poistaa duplikaatin')
                          : (_searchPerformed
                              ? (_results.isEmpty
                                  ? 'Hakutulokset: 0 / ${widget.kirjat.length} kirjaa'
                                  : 'Hakutulokset: ${_results.length} / ${widget.kirjat.length} kirjaa • Napauta: metatiedot • Pitkä painallus: lue')
                              : (_loadedSavedCriteria
                                  ? 'Aiemmat hakuehdot ladattu — paina Hae hakeaksesi ${widget.kirjat.length} kirjasta.'
                                  : 'Syötä hakuehdot tai paina Hae (${widget.kirjat.length} kirjaa kirjahyllyssä).')),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _searchPerformed && _results.isEmpty
                            ? Colors.deepOrange.shade800
                            : Colors.blue.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Results list or empty state message
          if (!_searchPerformed)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.manage_search, size: 48, color: Colors.blueGrey),
                      SizedBox(height: 10),
                      Text(
                        'Paina "Hae" suorittaaksesi haun kirjojen metatiedoista.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, color: Colors.blueGrey),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (_results.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.search_off, size: 42, color: Colors.grey.shade500),
                    const SizedBox(height: 8),
                    const Text(
                      '0 kirjaa — hakuehdoilla ei löytynyt yhtään kirjaa.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.blueGrey,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(top: 6, bottom: 24),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _buildResultRow(_results[index]),
                  childCount: _results.length,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Page for browsing and managing user-deleted book metadata records.
/// Deleting a record here permanently removes the block so the book can be loaded again.
class DeletedBooksPage extends StatefulWidget {
  const DeletedBooksPage({super.key});

  @override
  State<DeletedBooksPage> createState() => _DeletedBooksPageState();
}

class _DeletedBooksPageState extends State<DeletedBooksPage> {
  List<IndexedBook> _deletedBooks = [];
  bool _isLoading = true;
  String? _expandedPath;

  @override
  void initState() {
    super.initState();
    _loadDeletedBooks();
  }

  Future<void> _loadDeletedBooks() async {
    final list = await IndexedBookScanner.getDeletedBooks();
    if (!mounted) return;
    setState(() {
      _deletedBooks = list;
      _isLoading = false;
    });
  }

  String _formatDate(int? ms) {
    if (ms == null || ms <= 0) return 'Tuntematon';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(dt.day)}.${pad(dt.month)}.${dt.year} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  Future<void> _confirmPermanentDelete(IndexedBook book) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: const Text('Poista poistetun kirjan metatiedot?'),
        content: Text(
          'Haluatko poistaa kirjan "${book.title}" metatiedot pysyvästi?\n\n'
          'Tämän jälkeen kirja voidaan ladata tai tuoda uudelleen uutena kirjana.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Peruuta'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.delete_forever, size: 18),
            label: const Text('Poista metatiedot'),
            onPressed: () => Navigator.pop(dlgCtx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await IndexedBookScanner.permanentlyDeleteMetadata(book.path);
    if (!mounted) return;
    setState(() {
      _deletedBooks.removeWhere((b) => b.path == book.path);
      if (_expandedPath == book.path) _expandedPath = null;
    });
  }

  Future<void> _exportDeletedBooksJson() async {
    final writtenPath = await IndexedBookScanner.exportUserDeletedBooksJson();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (writtenPath != null && writtenPath.isNotEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Tallennettu: ${IndexedBookScanner.userDeletedBooksFileName} (${_deletedBooks.length} kirjaa)',
          ),
          backgroundColor: Colors.green.shade700,
          duration: const Duration(seconds: 3),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: const Text('Tiedoston user_deleted_books.json kirjoitus epäonnistui.'),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Poistetut kirjat (${_deletedBooks.length})',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        backgroundColor: Colors.blueGrey.shade700,
        actions: [
          IconButton(
            icon: const Icon(Icons.save_alt, color: Colors.white),
            tooltip: 'Kirjoita user_deleted_books.json /Books-hakemistoon',
            onPressed: _exportDeletedBooksJson,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _deletedBooks.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24.0),
                    child: Text(
                      'Ei käyttäjän poistamia kirjoja.',
                      style: TextStyle(fontSize: 15, color: Colors.blueGrey),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  itemCount: _deletedBooks.length,
                  itemBuilder: (context, index) {
                    final book = _deletedBooks[index];
                    final isExpanded = _expandedPath == book.path;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _expandedPath = isExpanded ? null : book.path;
                          });
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    book.isPdf ? Icons.picture_as_pdf : Icons.menu_book,
                                    color: book.isPdf ? Colors.red.shade400 : Colors.blueGrey,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          book.title,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 14.5,
                                          ),
                                        ),
                                        Text(
                                          '${book.author} • ${book.isPdf ? 'PDF' : 'EPUB'}'
                                          '${book.publishYear > 0 ? ' • ${book.publishYear}' : ''}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade700,
                                          ),
                                        ),
                                        Text(
                                          'Tila: Käyttäjän poistama (${_formatDate(book.deletedAtMs)})',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: Colors.orange.shade900,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                                    tooltip: 'Poista metatiedot (sallii uudelleenlatauksen)',
                                    onPressed: () => _confirmPermanentDelete(book),
                                  ),
                                ],
                              ),
                              if (isExpanded) ...[
                                const Divider(height: 16),
                                Text(
                                  'Tiedosto: ${BookStorageService.extractFileName(book.path)}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                                if (book.publisher.isNotEmpty && book.publisher != 'Tuntematon')
                                  Text('Kustantaja: ${book.publisher}', style: const TextStyle(fontSize: 12)),
                                if (book.series.isNotEmpty)
                                  Text(
                                    'Sarja: ${book.series}${book.seriesNumber.isNotEmpty ? ' #${book.seriesNumber}' : ''}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                if (book.isbn.isNotEmpty)
                                  Text('ISBN: ${book.isbn}', style: const TextStyle(fontSize: 12)),
                                if (book.tags.isNotEmpty)
                                  Text('Tagit: ${book.tags.join(', ')}', style: const TextStyle(fontSize: 12)),
                                if (book.description.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(book.description, style: const TextStyle(fontSize: 12)),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

/// Page listing books that are not backed by `/Books/calibre_metadata.json`
/// (manually imported or placed directly in `/Books`).
class ManuallyImportedBooksPage extends StatefulWidget {
  final List<IndexedBook> books;
  final List<String> kaikkiKokoelmat;
  final ValueChanged<IndexedBook>? onBookUpdated;
  final ValueChanged<IndexedBook>? onBookDeleted;

  const ManuallyImportedBooksPage({
    super.key,
    required this.books,
    this.kaikkiKokoelmat = const [],
    this.onBookUpdated,
    this.onBookDeleted,
  });

  @override
  State<ManuallyImportedBooksPage> createState() =>
      _ManuallyImportedBooksPageState();
}

class _ManuallyImportedBooksPageState extends State<ManuallyImportedBooksPage> {
  late final List<IndexedBook> _importedBooks;
  String? _expandedPath;

  @override
  void initState() {
    super.initState();
    _importedBooks = widget.books
        .where((b) =>
            !b.isDeletedByUser &&
            b.metadataSource != 'calibre' &&
            b.bookUid.trim().isEmpty)
        .toList()
      ..sort((a, b) {
        final tsCompare = b.fileAddedTimestamp.compareTo(a.fileAddedTimestamp);
        if (tsCompare != 0) return tsCompare;
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
  }

  List<String> _getCollectionsForEdit() {
    final Set<String> all = {...widget.kaikkiKokoelmat};
    for (final b in _importedBooks) {
      all.addAll(b.collections);
    }
    return all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  Future<void> _editBookMetadata(IndexedBook book) async {
    final bool saved = await BookItemDialogs.naytaMuokkausDialogi(
      context,
      book,
      kaikkiKokoelmat: _getCollectionsForEdit(),
    );
    if (!saved || !mounted) return;
    setState(() {});
    widget.onBookUpdated?.call(book);
  }

  Future<void> _confirmAndDeleteBook(IndexedBook book) async {
    final bool deleted = await BookItemDialogs.vahvistaJaPoistaKirja(
      context,
      book,
    );
    if (!deleted || !mounted) return;
    setState(() {
      _importedBooks.removeWhere((b) => b.path == book.path);
      if (_expandedPath == book.path) _expandedPath = null;
    });
    widget.onBookDeleted?.call(book);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          tooltip: 'Palaa hakuun',
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          'Itse tuodut kirjat (${_importedBooks.length})',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        backgroundColor: Colors.blueGrey.shade700,
      ),
      body: _importedBooks.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24.0),
                child: Text(
                  'Ei itse tuotuja tai Calibren ulkopuolisia kirjoja.',
                  style: TextStyle(fontSize: 15, color: Colors.blueGrey),
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: _importedBooks.length,
              itemBuilder: (context, index) {
                final book = _importedBooks[index];
                final isExpanded = _expandedPath == book.path;
                return _BookSearchStyleCard(
                  key: ValueKey('imported_result_${book.path}'),
                  book: book,
                  isExpanded: isExpanded,
                  onToggleExpand: () {
                    setState(() {
                      _expandedPath = isExpanded ? null : book.path;
                    });
                  },
                  onOpenBook: () => Navigator.pop(context, book),
                  onLongPress: () => Navigator.pop(context, book),
                  onEdit: () => _editBookMetadata(book),
                  onDelete: () => _confirmAndDeleteBook(book),
                );
              },
            ),
    );
  }
}

/// Shared book row + expandable metadata panel used by both [BookSearchPage]
/// and [ManuallyImportedBooksPage].
class _BookSearchStyleCard extends StatelessWidget {
  final IndexedBook book;
  final bool isExpanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onOpenBook;
  final VoidCallback onLongPress;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _BookSearchStyleCard({
    super.key,
    required this.book,
    required this.isExpanded,
    required this.onToggleExpand,
    required this.onOpenBook,
    required this.onLongPress,
    required this.onEdit,
    required this.onDelete,
  });

  String _formatTimestamp(int timestampMs) {
    if (timestampMs <= 0) return 'Ei vielä luettu';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(dt.day)}.${pad(dt.month)}.${dt.year} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  Widget _buildSmallCover() {
    final String? cachedThumb = book.getCachedThumbnailPath();
    if (cachedThumb != null && File(cachedThumb).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Image.file(
          File(cachedThumb),
          width: 40,
          height: 54,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _buildDefaultIcon(),
        ),
      );
    }
    return _buildDefaultIcon();
  }

  Widget _buildDefaultIcon() {
    return Container(
      width: 40,
      height: 54,
      decoration: BoxDecoration(
        color: book.isPdf ? Colors.red.shade50 : Colors.green.shade50,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: book.isPdf ? Colors.red.shade200 : Colors.green.shade200,
        ),
      ),
      child: Center(
        child: Icon(
          book.isPdf ? Icons.picture_as_pdf : Icons.menu_book,
          size: 22,
          color: book.isPdf ? Colors.red.shade700 : Colors.green.shade700,
        ),
      ),
    );
  }

  Widget _buildMetadataRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              '$label:',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Colors.blueGrey.shade700,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value.isNotEmpty ? value : '—',
              style: const TextStyle(fontSize: 12.5, color: Colors.black87),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetadataPanel() {
    final String seriesText = book.series.isNotEmpty
        ? (book.seriesNumber.isNotEmpty
            ? '${book.series} (#${book.seriesNumber})'
            : book.series)
        : '—';
    final String publishText = [
      if (book.publishYear > 0) book.publishYear.toString(),
      if (book.publishDateText.isNotEmpty &&
          book.publishDateText != 'Tuntematon' &&
          book.publishDateText != book.publishYear.toString())
        book.publishDateText,
    ].join(' • ');
    final String fileName = BookStorageService.extractFileName(book.path);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Colors.blue.shade50.withValues(alpha: 0.55),
        border: Border(
          top: BorderSide(color: Colors.blue.shade100),
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ElevatedButton.icon(
              icon: const Icon(Icons.menu_book, size: 18),
              label: const Text('Avaa kirja lukuun'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blueAccent,
                foregroundColor: Colors.white,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onOpenBook,
            ),
          ),
          _buildMetadataRow('Nimike', book.title),
          _buildMetadataRow('Kirjailija', book.author),
          _buildMetadataRow('Kustantaja', book.publisher),
          _buildMetadataRow('Sarja', seriesText),
          _buildMetadataRow(
            'Julkaisu',
            publishText.isNotEmpty ? publishText : 'Tuntematon',
          ),
          _buildMetadataRow(
            'Tagit / Aiheet',
            book.tags.isNotEmpty ? book.tags.join(', ') : '—',
          ),
          if (book.description.isNotEmpty)
            _buildMetadataRow('Kuvaus', book.description),
          if (book.languages.isNotEmpty)
            _buildMetadataRow('Kieli', book.languages.join(', ')),
          if (book.isbn.isNotEmpty)
            _buildMetadataRow('ISBN', book.isbn),
          if (book.rating != null)
            _buildMetadataRow('Arvosana', '${book.rating} / 5'),
          _buildMetadataRow(
            'Metatietolähde',
            book.metadataSource == 'calibre'
                ? 'calibre_metadata.json'
                : (book.metadataSource == 'custom' ? 'Oma muokkaus' : 'Kirjatiedosto'),
          ),
          _buildMetadataRow('Tiedostomuoto', book.isPdf ? 'PDF' : 'EPUB'),
          _buildMetadataRow(
            'Lukukohta',
            'Sivu ${book.lastReadPage} (${_formatTimestamp(book.lastReadTimestamp)})',
          ),
          _buildMetadataRow('Tiedosto', fileName),
          if (book.importedOriginalName.isNotEmpty)
            _buildMetadataRow('Tuotu nimellä', book.importedOriginalName),
          if (book.importedFromDir.isNotEmpty)
            _buildMetadataRow('Tuotu hakemistosta', book.importedFromDir),
          if (book.importedSourceUrl.isNotEmpty)
            _buildMetadataRow('Tuontipolku / URL', book.importedSourceUrl),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      elevation: isExpanded ? 2.5 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: isExpanded ? Colors.blueAccent : Colors.grey.shade300,
          width: isExpanded ? 1.4 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: isExpanded
                ? const BorderRadius.vertical(top: Radius.circular(10))
                : BorderRadius.circular(10),
            onTap: onToggleExpand,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  _buildSmallCover(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          book.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        if (book.series.isNotEmpty || book.publishYear > 0) ...[
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (book.series.isNotEmpty)
                                book.seriesNumber.isNotEmpty
                                    ? '${book.series} #${book.seriesNumber}'
                                    : book.series,
                              if (book.publishYear > 0) '${book.publishYear}',
                            ].join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.blueGrey.shade600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            icon: Icon(Icons.edit_outlined, size: 18, color: Colors.blue.shade700),
                            tooltip: 'Muokkaa kirjan metatietoja',
                            onPressed: onEdit,
                          ),
                          const SizedBox(width: 2),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade400),
                            tooltip: 'Poista kirja laitteelta',
                            onPressed: onDelete,
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: book.isPdf ? Colors.red.shade50 : Colors.green.shade50,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: book.isPdf ? Colors.red.shade200 : Colors.green.shade200,
                              ),
                            ),
                            child: Text(
                              book.isPdf ? 'PDF' : 'EPUB',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: book.isPdf ? Colors.red.shade800 : Colors.green.shade800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            isExpanded ? Icons.expand_less : Icons.expand_more,
                            color: isExpanded ? Colors.blueAccent : Colors.grey.shade600,
                            size: 20,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) _buildMetadataPanel(),
        ],
      ),
    );
  }
}
