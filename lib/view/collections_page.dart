import 'package:flutter/material.dart';
import '../data/indexed_book_scanner.dart';

/// Page for managing user book collections (create, rename, delete,
/// and open a collection to add or multi-select remove books from it).
class CollectionsPage extends StatefulWidget {
  final List<IndexedBook> books;
  final List<String> userCollections;
  final ValueChanged<List<String>> onCollectionsChanged;
  final VoidCallback onBooksUpdated;

  const CollectionsPage({
    super.key,
    required this.books,
    required this.userCollections,
    required this.onCollectionsChanged,
    required this.onBooksUpdated,
  });

  @override
  State<CollectionsPage> createState() => _CollectionsPageState();
}

class _CollectionsPageState extends State<CollectionsPage> {
  late List<String> _collections;

  @override
  void initState() {
    super.initState();
    _collections = _computeAllCollections();
  }

  List<String> _computeAllCollections() {
    final Set<String> all = {...widget.userCollections};
    for (final book in widget.books) {
      all.addAll(book.collections);
    }
    return all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  int _countBooksInCollection(String name) {
    return widget.books.where((b) => b.collections.contains(name)).length;
  }

  void _syncCollectionsList() {
    widget.onCollectionsChanged(List<String>.from(_collections));
  }

  Future<void> _createCollection() async {
    final ctrl = TextEditingController();
    final String? name = await showDialog<String>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: const Text('Uusi kokoelma'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Kokoelman nimi',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (val) => Navigator.pop(dlgCtx, val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx),
            child: const Text('Peruuta'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dlgCtx, ctrl.text.trim()),
            child: const Text('Luo'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    if (_collections.contains(name)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Kokoelma "$name" on jo olemassa.')),
      );
      return;
    }
    setState(() {
      _collections.add(name);
      _collections.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    });
    await IndexedBookScanner.touchCollectionTimestamp(name);
    _syncCollectionsList();
  }

  Future<void> _renameCollection(String oldName) async {
    final ctrl = TextEditingController(text: oldName);
    final String? newName = await showDialog<String>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: const Text('Nimeä kokoelma uudelleen'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Uusi nimi',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (val) => Navigator.pop(dlgCtx, val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx),
            child: const Text('Peruuta'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dlgCtx, ctrl.text.trim()),
            child: const Text('Tallenna'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (newName == null || newName.isEmpty || newName == oldName || !mounted) return;
    if (_collections.contains(newName)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Kokoelma "$newName" on jo olemassa.')),
      );
      return;
    }

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final book in widget.books) {
      if (book.collections.contains(oldName)) {
        final updated = book.collections
            .map((c) => c == oldName ? newName : c)
            .toSet()
            .toList();
        book.collections = updated;
        final newTs = Map<String, int>.from(book.collectionAddedTimestamps);
        final prevAdded = newTs.remove(oldName) ?? nowMs;
        newTs[newName] = prevAdded;
        book.collectionAddedTimestamps = newTs;
        await IndexedBookScanner.updateBookMetadata(book);
      }
    }
    await IndexedBookScanner.renameCollectionTimestamp(oldName, newName);
    if (!mounted) return;
    setState(() {
      final idx = _collections.indexOf(oldName);
      if (idx != -1) _collections[idx] = newName;
      _collections.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    });
    _syncCollectionsList();
    widget.onBooksUpdated();
  }

  Future<void> _deleteCollection(String name) async {
    final count = _countBooksInCollection(name);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: Text('Poista kokoelma "$name"?'),
        content: Text(
          count > 0
              ? 'Kokoelmamerkintä poistetaan $count kirjasta. Itse kirjatiedostoja EI poisteta.'
              : 'Haluatko poistaa tyhjän kokoelman "$name"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Peruuta'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dlgCtx, true),
            child: const Text('Poista kokoelma'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    for (final book in widget.books) {
      if (book.collections.contains(name)) {
        book.collections = book.collections.where((c) => c != name).toList();
        final newTs = Map<String, int>.from(book.collectionAddedTimestamps)
          ..remove(name);
        book.collectionAddedTimestamps = newTs;
        await IndexedBookScanner.updateBookMetadata(book);
      }
    }
    await IndexedBookScanner.removeCollectionTimestamp(name);
    if (!mounted) return;
    setState(() {
      _collections.remove(name);
    });
    _syncCollectionsList();
    widget.onBooksUpdated();
  }

  Future<void> _openCollectionBooks(String name) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => CollectionBooksPage(
          collectionName: name,
          allBooks: widget.books,
          onBooksUpdated: widget.onBooksUpdated,
        ),
      ),
    );
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Kokoelmat',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        backgroundColor: Colors.blueAccent,
        actions: [
          IconButton(
            icon: const Icon(Icons.create_new_folder, color: Colors.white),
            tooltip: 'Luo uusi kokoelma',
            onPressed: _createCollection,
          ),
        ],
      ),
      body: _collections.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.collections_bookmark_outlined, size: 52, color: Colors.blueGrey),
                    const SizedBox(height: 12),
                    const Text(
                      'Ei vielä kokoelmia.\nLuo kokoelma oikean yläkulman ikonista.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, color: Colors.blueGrey),
                    ),
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.create_new_folder),
                      label: const Text('Uusi kokoelma'),
                      onPressed: _createCollection,
                    ),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              itemCount: _collections.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (context, index) {
                final name = _collections[index];
                final count = _countBooksInCollection(name);
                return Card(
                  child: ListTile(
                    leading: Icon(Icons.folder_special, color: Colors.teal.shade700),
                    title: Text(
                      name,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text('$count ${count == 1 ? 'kirja' : 'kirjaa'}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit, size: 20, color: Colors.blueGrey),
                          tooltip: 'Nimeä uudelleen',
                          onPressed: () => _renameCollection(name),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 20, color: Colors.redAccent),
                          tooltip: 'Poista kokoelma',
                          onPressed: () => _deleteCollection(name),
                        ),
                      ],
                    ),
                    onTap: () => _openCollectionBooks(name),
                  ),
                );
              },
            ),
    );
  }
}

/// Lists all books belonging to a single collection.
/// Supports multi-select checkboxes to remove multiple books from this collection
/// (removing only the collection membership tag — never deleting book files).
class CollectionBooksPage extends StatefulWidget {
  final String collectionName;
  final List<IndexedBook> allBooks;
  final VoidCallback onBooksUpdated;

  const CollectionBooksPage({
    super.key,
    required this.collectionName,
    required this.allBooks,
    required this.onBooksUpdated,
  });

  @override
  State<CollectionBooksPage> createState() => _CollectionBooksPageState();
}

class _CollectionBooksPageState extends State<CollectionBooksPage> {
  final Set<String> _selectedPaths = {};

  List<IndexedBook> _booksInCollection() {
    final list = widget.allBooks
        .where((b) => b.collections.contains(widget.collectionName))
        .toList();
    list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  Future<void> _removeSelectedFromCollection() async {
    if (_selectedPaths.isEmpty) return;
    final toRemove = widget.allBooks
        .where((b) => _selectedPaths.contains(b.path) && b.collections.contains(widget.collectionName))
        .toList();
    if (toRemove.isEmpty) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: const Text('Poista kirjat kokoelmasta?'),
        content: Text(
          'Poistetaanko ${toRemove.length} kirjan merkintä kokoelmasta "${widget.collectionName}"?\n\n'
          'Itse kirjatiedostoja EI poisteta laitteelta.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Peruuta'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade800,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dlgCtx, true),
            child: const Text('Poista kokoelmasta'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final book in toRemove) {
      book.collections =
          book.collections.where((c) => c != widget.collectionName).toList();
      final newTs = Map<String, int>.from(book.collectionAddedTimestamps)
        ..remove(widget.collectionName);
      book.collectionAddedTimestamps = newTs;
      await IndexedBookScanner.updateBookMetadata(book);
    }
    await IndexedBookScanner.touchCollectionTimestamp(
      widget.collectionName,
      timestampMs: nowMs,
    );
    if (!mounted) return;
    setState(() {
      _selectedPaths.clear();
    });
    widget.onBooksUpdated();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${toRemove.length} ${toRemove.length == 1 ? 'kirja poistettu' : 'kirjaa poistettu'} kokoelmasta "${widget.collectionName}".',
        ),
      ),
    );
  }

  Future<void> _addBooksToCollection() async {
    final available = widget.allBooks
        .where((b) => !b.collections.contains(widget.collectionName))
        .toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

    if (available.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kaikki kirjat ovat jo tässä kokoelmassa.')),
      );
      return;
    }

    final Set<String> picked = {};
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, setDlgState) => AlertDialog(
          title: Text('Lisää kirjoja kokoelmaan "${widget.collectionName}"'),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: ListView.builder(
              itemCount: available.length,
              itemBuilder: (ctx, idx) {
                final book = available[idx];
                final isChecked = picked.contains(book.path);
                return CheckboxListTile(
                  dense: true,
                  value: isChecked,
                  title: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(book.author, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onChanged: (v) {
                    setDlgState(() {
                      if (v == true) {
                        picked.add(book.path);
                      } else {
                        picked.remove(book.path);
                      }
                    });
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Peruuta'),
            ),
            ElevatedButton(
              onPressed: picked.isEmpty ? null : () => Navigator.pop(dlgCtx, true),
              child: Text('Lisää (${picked.length})'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || picked.isEmpty || !mounted) return;

    int addedCount = 0;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final book in widget.allBooks) {
      if (picked.contains(book.path) && !book.collections.contains(widget.collectionName)) {
        book.collections = [...book.collections, widget.collectionName];
        book.collectionAddedTimestamps = {
          ...book.collectionAddedTimestamps,
          widget.collectionName: nowMs,
        };
        await IndexedBookScanner.updateBookMetadata(book);
        addedCount++;
      }
    }
    if (addedCount > 0) {
      await IndexedBookScanner.touchCollectionTimestamp(
        widget.collectionName,
        timestampMs: nowMs,
      );
    }
    if (!mounted) return;
    setState(() {});
    widget.onBooksUpdated();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$addedCount ${addedCount == 1 ? 'kirja liitetty' : 'kirjaa liitetty'} kokoelmaan "${widget.collectionName}".'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final books = _booksInCollection();
    final allSelected = books.isNotEmpty && _selectedPaths.length == books.length;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.collectionName,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        backgroundColor: Colors.teal.shade700,
        actions: [
          if (books.isNotEmpty)
            IconButton(
              icon: Icon(
                allSelected ? Icons.deselect : Icons.select_all,
                color: Colors.white,
              ),
              tooltip: allSelected ? 'Poista valinnat' : 'Valitse kaikki',
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _selectedPaths.clear();
                  } else {
                    _selectedPaths.addAll(books.map((b) => b.path));
                  }
                });
              },
            ),
          IconButton(
            icon: const Icon(Icons.playlist_add, color: Colors.white),
            tooltip: 'Lisää kirjoja kokoelmaan',
            onPressed: _addBooksToCollection,
          ),
        ],
      ),
      body: books.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.menu_book_outlined, size: 48, color: Colors.blueGrey),
                    const SizedBox(height: 10),
                    const Text(
                      'Tässä kokoelmassa ei ole vielä kirjoja.',
                      style: TextStyle(fontSize: 15, color: Colors.blueGrey),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.playlist_add),
                      label: const Text('Lisää kirjoja'),
                      onPressed: _addBooksToCollection,
                    ),
                  ],
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              itemCount: books.length,
              itemBuilder: (context, index) {
                final book = books[index];
                final isSelected = _selectedPaths.contains(book.path);
                return Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: CheckboxListTile(
                    value: isSelected,
                    title: Text(
                      book.title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${book.author} • ${book.isPdf ? 'PDF' : 'EPUB'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selectedPaths.add(book.path);
                        } else {
                          _selectedPaths.remove(book.path);
                        }
                      });
                    },
                  ),
                );
              },
            ),
      bottomNavigationBar: _selectedPaths.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange.shade800,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  icon: const Icon(Icons.playlist_remove),
                  label: Text(
                    'Poista valitut kokoelmasta (${_selectedPaths.length})',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  onPressed: _removeSelectedFromCollection,
                ),
              ),
            ),
    );
  }
}
