import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crypto/crypto.dart';
import 'book_storage_service.dart';

/// Korostusvärivaihtoehdot pysyville yliviivauksille ja muistiinpanoille.
const List<({String hex, String label, Color color})> kHighlightColors = [
  (hex: '', label: 'Ei korostusta', color: Color(0xFFCBD5E1)),
  (hex: '#FDE047', label: 'Keltainen', color: Color(0xFFFDE047)),
  (hex: '#86EFAC', label: 'Vihreä', color: Color(0xFF86EFAC)),
  (hex: '#93C5FD', label: 'Sininen', color: Color(0xFF93C5FD)),
  (hex: '#FDA4AF', label: 'Pinkki', color: Color(0xFFFDA4AF)),
];

/// Yksittäisen dokumentin kirjanmerkki, yliviivaus ja/tai muistiinpano
class BookBookmark {
  final String id;
  final String bookPath;
  String title;
  final int pageNumber; // PDF: sivunumero (1-alkuinen), EPUB: luvun indeksi + 1
  final double scrollOffsetRatio; // 0.0 - 1.0 pystysuuntainen sijainti
  final String selectedText; // Maalattu tekstikohta (jos annettu valinnasta)
  String note; // Käyttäjän oma muistiinpano
  String colorHex; // Yliviivauksen värikoodi (esim. "#FDE047") tai tyhjä
  final int createdAt; // Millisekunteina

  BookBookmark({
    required this.id,
    required this.bookPath,
    required this.title,
    required this.pageNumber,
    this.scrollOffsetRatio = 0.0,
    this.selectedText = '',
    this.note = '',
    this.colorHex = '',
    required this.createdAt,
  });

  bool get isHighlight => colorHex.isNotEmpty && selectedText.trim().isNotEmpty;

  Color? get highlightColor {
    if (colorHex.isEmpty) return null;
    final clean = colorHex.replaceFirst('#', '');
    final parsed = int.tryParse(clean, radix: 16);
    if (parsed == null) return null;
    return Color(clean.length == 6 ? (0xFF000000 | parsed) : parsed);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'bookPath': bookPath,
    'title': title,
    'pageNumber': pageNumber,
    'scrollOffsetRatio': scrollOffsetRatio,
    'selectedText': selectedText,
    'note': note,
    'colorHex': colorHex,
    'createdAt': createdAt,
  };

  factory BookBookmark.fromJson(Map<String, dynamic> json) => BookBookmark(
    id: json['id'] ?? '',
    bookPath: json['bookPath'] ?? '',
    title: json['title'] ?? '',
    pageNumber: json['pageNumber'] ?? 1,
    scrollOffsetRatio: (json['scrollOffsetRatio'] as num?)?.toDouble() ?? 0.0,
    selectedText: json['selectedText'] ?? '',
    note: json['note'] ?? '',
    colorHex: json['colorHex'] ?? '',
    createdAt: json['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
  );
}

/// Dialogista palautettavat kirjanmerkin/yliviivauksen/muistiinpanon tiedot
class BookmarkDraft {
  final String title;
  final String note;
  final String colorHex;

  const BookmarkDraft({
    required this.title,
    this.note = '',
    this.colorHex = '',
  });
}

/// Dokumenttikohtaisten kirjanmerkkien hallintapalvelu
class BookmarkService {
  static String _haeAvain(String bookPath) {
    final canonical = BookStorageService.normalisoiTunniste(bookPath);
    final hash = md5.convert(utf8.encode(canonical)).toString();
    return 'bookmarks_$hash';
  }

  /// Hakee kaikki tietyn kirjan kirjanmerkit
  static Future<List<BookBookmark>> haeKirjanmerkit(String bookPath) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = prefs.getString(_haeAvain(bookPath));
    if (jsonStr == null || jsonStr.isEmpty) return [];

    try {
      final List<dynamic> list = jsonDecode(jsonStr);
      final merkit = list.map((item) => BookBookmark.fromJson(item)).toList();
      // Järjestetään sivun ja luontiajan mukaan
      merkit.sort((a, b) {
        final cmpPage = a.pageNumber.compareTo(b.pageNumber);
        if (cmpPage != 0) return cmpPage;
        return a.scrollOffsetRatio.compareTo(b.scrollOffsetRatio);
      });
      return merkit;
    } catch (_) {
      return [];
    }
  }

  /// Tallentaa kirjanmerkkilistan
  static Future<void> tallennaKirjanmerkit(String bookPath, List<BookBookmark> merkit) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = jsonEncode(merkit.map((m) => m.toJson()).toList());
    await prefs.setString(_haeAvain(bookPath), jsonStr);
  }

  /// Lisää uuden kirjanmerkin / yliviivauksen / muistiinpanon ja palauttaa sen
  static Future<BookBookmark> lisaaKirjanmerkki({
    required String bookPath,
    required String title,
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    String selectedText = '',
    String note = '',
    String colorHex = '',
  }) async {
    final merkit = await haeKirjanmerkit(bookPath);
    final uusi = BookBookmark(
      id: '${DateTime.now().millisecondsSinceEpoch}_${merkit.length}',
      bookPath: bookPath,
      title: title.trim().isEmpty ? 'Sivu $pageNumber' : title.trim(),
      pageNumber: pageNumber,
      scrollOffsetRatio: scrollOffsetRatio.clamp(0.0, 1.0),
      selectedText: selectedText.trim(),
      note: note.trim(),
      colorHex: colorHex.trim(),
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    merkit.add(uusi);
    await tallennaKirjanmerkit(bookPath, merkit);
    return uusi;
  }

  /// Poistaa kirjanmerkin
  static Future<void> poistaKirjanmerkki(String bookPath, String id) async {
    final merkit = await haeKirjanmerkit(bookPath);
    merkit.removeWhere((m) => m.id == id);
    await tallennaKirjanmerkit(bookPath, merkit);
  }

  /// Päivittää kirjanmerkin nimen, muistiinpanon ja korostusvärin
  static Future<void> paivitaKirjanmerkki(
    String bookPath,
    String id, {
    required String uusiNimi,
    String? uusiMuistiinpano,
    String? uusiVariHex,
  }) async {
    final merkit = await haeKirjanmerkit(bookPath);
    for (var m in merkit) {
      if (m.id == id) {
        m.title = uusiNimi.trim().isEmpty ? 'Sivu ${m.pageNumber}' : uusiNimi.trim();
        if (uusiMuistiinpano != null) m.note = uusiMuistiinpano.trim();
        if (uusiVariHex != null) m.colorHex = uusiVariHex.trim();
        break;
      }
    }
    await tallennaKirjanmerkit(bookPath, merkit);
  }

  /// Päivittää kirjanmerkin nimen (taaksepäin yhteensopiva apumetodi)
  static Future<void> paivitaNimi(String bookPath, String id, String uusiNimi) async {
    await paivitaKirjanmerkki(bookPath, id, uusiNimi: uusiNimi);
  }

  /// Muodostaa kirjan kaikista kirjanmerkeistä, yliviivauksista ja muistiinpanoista
  /// siistin Markdown-dokumentin vientiä varten.
  static String muodostaMarkdownVienti({
    required String kirjanOtsikko,
    required List<BookBookmark> merkit,
  }) {
    final buf = StringBuffer();
    buf.writeln('# $kirjanOtsikko — Muistiinpanot ja kirjanmerkit');
    buf.writeln();
    for (final m in merkit) {
      final tyyppi = m.isHighlight ? 'Yliviivaus' : 'Kirjanmerkki';
      buf.writeln('## Sivu ${m.pageNumber}: ${m.title} ($tyyppi)');
      if (m.selectedText.isNotEmpty) {
        buf.writeln('> ${m.selectedText.replaceAll('\n', '\n> ')}');
        buf.writeln();
      }
      if (m.note.isNotEmpty) {
        buf.writeln(m.note);
        buf.writeln();
      }
    }
    return buf.toString().trimRight();
  }

  /// Avaa nimeämis-, värikorostus- ja muistiinpanodialogin
  static Future<BookmarkDraft?> kysyKirjanmerkinTiedot(
    BuildContext context, {
    String? oletusNimi,
    String? valittuTeksti,
    int? sivuNumero,
    String oletusMuistiinpano = '',
    String? oletusVariHex,
  }) async {
    String alkuNimi = '';
    if (oletusNimi != null && oletusNimi.trim().isNotEmpty) {
      alkuNimi = oletusNimi.trim();
    } else if (valittuTeksti != null && valittuTeksti.trim().isNotEmpty) {
      final siivottu = valittuTeksti.trim().replaceAll(RegExp(r'\s+'), ' ');
      alkuNimi = siivottu.length > 60 ? '${siivottu.substring(0, 57)}...' : siivottu;
    } else if (sivuNumero != null) {
      alkuNimi = 'Sivu $sivuNumero';
    }

    final controller = TextEditingController(text: alkuNimi);
    final noteController = TextEditingController(text: oletusMuistiinpano);
    String valittuVari = oletusVariHex ??
        ((valittuTeksti != null && valittuTeksti.trim().isNotEmpty) ? '#FDE047' : '');

    return showDialog<BookmarkDraft>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.bookmark_add, color: Colors.amber, size: 24),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Kirjanmerkki & muistiinpano',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (valittuTeksti != null && valittuTeksti.trim().isNotEmpty) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: (valittuVari.isNotEmpty
                              ? Color(0xFF000000 | int.parse(valittuVari.replaceFirst('#', ''), radix: 16))
                              : Colors.amber.shade50)
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Valittu tekstikohta:',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.brown),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          valittuTeksti.trim(),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
                        ),
                      ],
                    ),
                  ),
                  const Text(
                    'Yliviivauksen korostusväri:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: kHighlightColors.map((item) {
                      final selected = valittuVari == item.hex;
                      return GestureDetector(
                        onTap: () => setDialogState(() => valittuVari = item.hex),
                        child: Tooltip(
                          message: item.label,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: item.hex.isEmpty ? Colors.white : item.color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected ? Colors.black : Colors.grey.shade400,
                                width: selected ? 2.5 : 1.2,
                              ),
                            ),
                            child: item.hex.isEmpty
                                ? const Icon(Icons.block, size: 15, color: Colors.grey)
                                : (selected
                                    ? const Icon(Icons.check, size: 16, color: Colors.black87)
                                    : null),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text(
                  'Otsikko:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'Kirjanmerkin nimi...',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    isDense: true,
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () => controller.clear(),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Oma muistiinpano (valinnainen):',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: noteController,
                  maxLines: 3,
                  minLines: 2,
                  decoration: InputDecoration(
                    hintText: 'Kirjoita kommentti tai muistiinpano...',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Peruuta'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.check, size: 18),
              label: const Text('Tallenna'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber.shade700,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final nimi = controller.text.trim();
                Navigator.pop(
                  ctx,
                  BookmarkDraft(
                    title: nimi.isEmpty
                        ? (sivuNumero != null ? 'Sivu $sivuNumero' : 'Kirjanmerkki')
                        : nimi,
                    note: noteController.text.trim(),
                    colorHex: valittuVari,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Taaksepäin yhteensopiva apumetodi pelkän nimen kysymiseen
  static Future<String?> kysyKirjanmerkinNimi(
    BuildContext context, {
    String? oletusNimi,
    String? valittuTeksti,
    int? sivuNumero,
  }) async {
    final draft = await kysyKirjanmerkinTiedot(
      context,
      oletusNimi: oletusNimi,
      valittuTeksti: valittuTeksti,
      sivuNumero: sivuNumero,
    );
    return draft?.title;
  }

  /// Avaa kirjanmerkkien, yliviivausten ja muistiinpanojen hallintaikkunan
  static Future<void> avaaKirjanmerkitSheet(
    BuildContext context, {
    required String bookPath,
    String bookTitle = '',
    required int nykyinenSivu,
    double nykyinenScrollRatio = 0.0,
    required Function(BookBookmark) onSiirryKohtaan,
    required Future<void> Function() onLisaaUusi,
    VoidCallback? onMuuttunut,
  }) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => _KirjanmerkitModalSheet(
        bookPath: bookPath,
        bookTitle: bookTitle,
        nykyinenSivu: nykyinenSivu,
        nykyinenScrollRatio: nykyinenScrollRatio,
        onSiirryKohtaan: onSiirryKohtaan,
        onLisaaUusi: onLisaaUusi,
        onMuuttunut: onMuuttunut,
      ),
    );
  }
}

class _KirjanmerkitModalSheet extends StatefulWidget {
  final String bookPath;
  final String bookTitle;
  final int nykyinenSivu;
  final double nykyinenScrollRatio;
  final Function(BookBookmark) onSiirryKohtaan;
  final Future<void> Function() onLisaaUusi;
  final VoidCallback? onMuuttunut;

  const _KirjanmerkitModalSheet({
    required this.bookPath,
    this.bookTitle = '',
    required this.nykyinenSivu,
    required this.nykyinenScrollRatio,
    required this.onSiirryKohtaan,
    required this.onLisaaUusi,
    this.onMuuttunut,
  });

  @override
  State<_KirjanmerkitModalSheet> createState() => _KirjanmerkitModalSheetState();
}

class _KirjanmerkitModalSheetState extends State<_KirjanmerkitModalSheet> {
  List<BookBookmark> _merkit = [];
  bool _ladataan = true;

  @override
  void initState() {
    super.initState();
    _lataa();
  }

  Future<void> _lataa() async {
    final data = await BookmarkService.haeKirjanmerkit(widget.bookPath);
    if (mounted) {
      setState(() {
        _merkit = data;
        _ladataan = false;
      });
    }
  }

  String _muotoileAika(int ms) {
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final pvm = '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    final klo = '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    return '$pvm klo $klo';
  }

  Future<void> _muokkaaNimea(BookBookmark merkki) async {
    final uusi = await BookmarkService.kysyKirjanmerkinTiedot(
      context,
      oletusNimi: merkki.title,
      valittuTeksti: merkki.selectedText.isNotEmpty ? merkki.selectedText : null,
      sivuNumero: merkki.pageNumber,
      oletusMuistiinpano: merkki.note,
      oletusVariHex: merkki.colorHex,
    );
    if (uusi != null) {
      await BookmarkService.paivitaKirjanmerkki(
        widget.bookPath,
        merkki.id,
        uusiNimi: uusi.title,
        uusiMuistiinpano: uusi.note,
        uusiVariHex: uusi.colorHex,
      );
      widget.onMuuttunut?.call();
      _lataa();
    }
  }

  Future<void> _vieMarkdown() async {
    if (_merkit.isEmpty) return;
    final otsikko = widget.bookTitle.trim().isNotEmpty
        ? widget.bookTitle.trim()
        : BookStorageService.puraTiedostonimi(widget.bookPath);
    final md = BookmarkService.muodostaMarkdownVienti(
      kirjanOtsikko: otsikko,
      merkit: _merkit,
    );
    await Clipboard.setData(ClipboardData(text: md));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Muistiinpanot (${_merkit.length} kpl) kopioitu Markdown-muodossa leikepöydälle!'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _poista(BookBookmark merkki) async {
    final vahvista = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Poistetaanko kirjanmerkki?'),
        content: Text('Haluatko poistaa kirjanmerkin "${merkki.title}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Peruuta')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Poista'),
          ),
        ],
      ),
    );

    if (vahvista == true) {
      await BookmarkService.poistaKirjanmerkki(widget.bookPath, merkki.id);
      widget.onMuuttunut?.call();
      _lataa();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Kahva
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 10),
              width: 40,
              height: 5,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),

          // Otsikko, Markdown-vienti & Lisää-painike
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
            child: Row(
              children: [
                const Icon(Icons.collections_bookmark, color: Colors.amber, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Merkit & muistiinpanot (${_merkit.length})',
                    style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_merkit.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.ios_share, size: 20, color: Colors.blueAccent),
                    tooltip: 'Vie Markdown-muistiinpanot leikepöydälle',
                    onPressed: _vieMarkdown,
                  ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.add, size: 17),
                  label: const Text('Lisää'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber.shade700,
                    foregroundColor: Colors.white,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () async {
                    Navigator.pop(context);
                    await widget.onLisaaUusi();
                  },
                ),
              ],
            ),
          ),
          const Divider(),

          // Lista kirjanmerkeistä
          Expanded(
            child: _ladataan
                ? const Center(child: CircularProgressIndicator())
                : _merkit.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.bookmark_border, size: 60, color: Colors.grey[400]),
                              const SizedBox(height: 12),
                              const Text(
                                'Ei vielä kirjanmerkkejä tässä kirjassa.',
                                style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Voit lisätä kirjanmerkin painamalla yläpuolen nappia tai maalaamalla minkä tahansa tekstikohdan.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _merkit.length,
                        separatorBuilder: (context, index) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final m = _merkit[index];
                          final isCurrentPage = m.pageNumber == widget.nykyinenSivu;
                          final hlColor = m.highlightColor;

                          return ListTile(
                            leading: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              decoration: BoxDecoration(
                                color: hlColor != null
                                    ? hlColor.withValues(alpha: 0.45)
                                    : (isCurrentPage ? Colors.amber.shade100 : Colors.grey.shade100),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: hlColor ??
                                      (isCurrentPage ? Colors.amber.shade400 : Colors.grey.shade300),
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    m.isHighlight ? Icons.border_color : Icons.bookmark,
                                    size: 16,
                                    color: isCurrentPage ? Colors.amber.shade800 : Colors.blueGrey,
                                  ),
                                  Text(
                                    'S. ${m.pageNumber}',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.bold,
                                      color: isCurrentPage ? Colors.amber.shade900 : Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            title: Text(
                              m.title,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: isCurrentPage ? Colors.amber.shade900 : Colors.black87,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (m.selectedText.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    '"${m.selectedText}"',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11.5, fontStyle: FontStyle.italic, color: Colors.grey[700]),
                                  ),
                                ],
                                if (m.note.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Colors.blueGrey.shade50,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      m.note,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11.5, color: Colors.blueGrey.shade900),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 2),
                                Text(
                                  _muotoileAika(m.createdAt),
                                  style: TextStyle(fontSize: 10.5, color: Colors.grey[500]),
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  tooltip: 'Muokkaa nimeä',
                                  onPressed: () => _muokkaaNimea(m),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                                  tooltip: 'Poista kirjanmerkki',
                                  onPressed: () => _poista(m),
                                ),
                              ],
                            ),
                            onTap: () {
                              Navigator.pop(context);
                              widget.onSiirryKohtaan(m);
                            },
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
