import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/indexed_book_scanner.dart';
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

/// Kirjahyllyn erillinen moniehdollinen metatietohakusivu.
/// Palauttaa [IndexedBook]-olion `Navigator.pop(context, kirja)` -kutsulla,
/// kun käyttäjä avaa kirjan pitkällä painalluksella lukemista varten.
class BookSearchPage extends StatefulWidget {
  final List<IndexedBook> kirjat;
  final List<String> kaikkiKokoelmat;
  final ValueChanged<IndexedBook>? onKirjaPaivitetty;
  final ValueChanged<IndexedBook>? onKirjaPoistettu;

  const BookSearchPage({
    super.key,
    required this.kirjat,
    this.kaikkiKokoelmat = const [],
    this.onKirjaPaivitetty,
    this.onKirjaPoistettu,
  });

  @override
  State<BookSearchPage> createState() => _BookSearchPageState();
}

class _BookSearchPageState extends State<BookSearchPage> {
  final List<_SearchControlItem> _kontrollit = [];
  int _nextControlId = 1;
  bool _caseSensitive = false;

  late List<IndexedBook> _kaikkiKirjat;
  bool _hakuSuoritettu = false;
  bool _ladattuTallennetutEhdot = false;
  List<IndexedBook> _tulokset = [];
  String? _expandedBookPath;

  @override
  void initState() {
    super.initState();
    _kaikkiKirjat = List<IndexedBook>.from(widget.kirjat);
    _alustaHakutila();
  }

  Future<void> _alustaHakutila() async {
    // 1. Jos istunnossa on edellinen haku ja tulokset (esim. palattu lukemasta kirjaa),
    // palautetaan molemmat heti kunnes uusi haku tehdään.
    final istunto = BookSearchService.haeIstunnosta(_kaikkiKirjat);
    if (istunto != null && istunto.ehdot.isNotEmpty) {
      setState(() {
        _korvaaKontrollit(istunto.ehdot);
        _caseSensitive = istunto.caseSensitive;
        _tulokset = istunto.tulokset;
        _hakuSuoritettu = true;
        _ladattuTallennetutEhdot = false;
      });
      return;
    }

    // Alustetaan heti vähintään yksi hakukontrolli, jotta sivu on välittömästi käyttövalmis
    _kontrollit.add(
      _SearchControlItem(
        id: _nextControlId++,
        field: BookMetaField.title,
      ),
    );

    // 2. Jos istuntotuloksia ei ole (esim. sovellus käynnistetty uudelleen),
    // ladataan levyltä aiemmat hakuehdot (ilman vanhoja tuloksia).
    final tallennettu = await BookSearchService.lataaHakuehdotLevylta();
    if (!mounted) return;
    if (tallennettu != null && tallennettu.ehdot.isNotEmpty) {
      setState(() {
        _korvaaKontrollit(tallennettu.ehdot);
        _caseSensitive = tallennettu.caseSensitive;
        _hakuSuoritettu = false;
        _tulokset = [];
        _ladattuTallennetutEhdot =
            tallennettu.ehdot.any((e) => e.query.trim().isNotEmpty) ||
                tallennettu.ehdot.length > 1;
      });
    }
  }

  void _korvaaKontrollit(List<BookSearchCriterion> ehdot) {
    for (final item in _kontrollit) {
      item.dispose();
    }
    _kontrollit.clear();
    for (final ehto in ehdot) {
      _kontrollit.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: ehto.field,
          initialText: ehto.query,
        ),
      );
    }
    if (_kontrollit.isEmpty) {
      _kontrollit.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: BookMetaField.title,
        ),
      );
    }
  }

  @override
  void dispose() {
    for (final item in _kontrollit) {
      item.dispose();
    }
    super.dispose();
  }

  List<BookSearchCriterion> _nykyisetEhdot() {
    return _kontrollit.map((item) => item.toCriterion()).toList();
  }

  void _tallennaEhdotLevylle() {
    BookSearchService.tallennaHakuehdotLevylle(
      ehdot: _nykyisetEhdot(),
      caseSensitive: _caseSensitive,
    );
  }

  /// Suorittaa kumulatiivisen haun kaikista kirjahyllyn kirjoista, tallentaa ehdot
  /// levylle sekä tallentaa ehdot + tulokset istunnon muistiin.
  void _suoritaHaku({bool piilotaNappaimisto = true}) {
    if (piilotaNappaimisto) {
      FocusScope.of(context).unfocus();
    }
    final ehdot = _nykyisetEhdot();
    final suodatetut = BookSearchService.suodataKirjat(
      _kaikkiKirjat,
      ehdot,
      caseSensitive: _caseSensitive,
    );

    BookSearchService.tallennaIstuntoon(
      ehdot: ehdot,
      caseSensitive: _caseSensitive,
      tulokset: suodatetut,
    );
    BookSearchService.tallennaHakuehdotLevylle(
      ehdot: ehdot,
      caseSensitive: _caseSensitive,
    );

    setState(() {
      _tulokset = suodatetut;
      _hakuSuoritettu = true;
      _ladattuTallennetutEhdot = false;
      if (_expandedBookPath != null &&
          !suodatetut.any((k) => k.path == _expandedBookPath)) {
        _expandedBookPath = null;
      }
    });
  }

  /// Suorittaa dynaamisen haun välittömästi ehtojen muuttuessa (tekstin muokkaus,
  /// metatietokentän vaihto, ehtojen lisäys/poisto tai Aa-kytkin) ja tallentaa ehdot levylle.
  void _paivitaEhtojenMuuttuessa() {
    _suoritaHaku(piilotaNappaimisto: false);
  }

  void _lisaaHakukontrolli() {
    setState(() {
      final uusiKentta = BookSearchService.oletusKenttaIndeksille(_kontrollit.length);
      _kontrollit.add(
        _SearchControlItem(
          id: _nextControlId++,
          field: uusiKentta,
        ),
      );
    });
    _paivitaEhtojenMuuttuessa();
  }

  void _poistaHakukontrolli(int index) {
    // Ensimmäistä hakukontrollia ei voi poistaa
    if (index <= 0 || index >= _kontrollit.length) return;
    setState(() {
      final poistettu = _kontrollit.removeAt(index);
      poistettu.dispose();
    });
    _paivitaEhtojenMuuttuessa();
  }

  void _tyhjennaHakuehdot() {
    FocusScope.of(context).unfocus();
    setState(() {
      _korvaaKontrollit([const BookSearchCriterion(field: BookMetaField.title)]);
      _caseSensitive = false;
      _hakuSuoritettu = false;
      _ladattuTallennetutEhdot = false;
      _tulokset = [];
      _expandedBookPath = null;
    });
    BookSearchService.nollaaIstunto();
    _tallennaEhdotLevylle();
  }

  void _avaaKirjaLukemiseen(IndexedBook kirja) {
    HapticFeedback.mediumImpact();
    // Varmistetaan että nykyinen haku ja tulokset säilyvät istunnossa,
    // ja palataan kirjahyllyn kautta suoraan kirjan lukuun.
    BookSearchService.tallennaIstuntoon(
      ehdot: _nykyisetEhdot(),
      caseSensitive: _caseSensitive,
      tulokset: _tulokset,
    );
    _tallennaEhdotLevylle();
    Navigator.pop(context, kirja);
  }

  List<String> _haeKokoelmatMuokkaukseen() {
    final Set<String> all = {...widget.kaikkiKokoelmat};
    for (final k in _kaikkiKirjat) {
      all.addAll(k.collections);
    }
    final list = all.where((s) => s.trim().isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  }

  Future<void> _muokkaaKirjanTietoja(IndexedBook kirja) async {
    final bool tallennettu = await BookItemDialogs.naytaMuokkausDialogi(
      context,
      kirja,
      kaikkiKokoelmat: _haeKokoelmatMuokkaukseen(),
    );
    if (!tallennettu || !mounted) return;
    final idx = _kaikkiKirjat.indexWhere((k) => k.path == kirja.path);
    if (idx != -1) {
      _kaikkiKirjat[idx] = kirja;
    }
    widget.onKirjaPaivitetty?.call(kirja);
    _suoritaHaku(piilotaNappaimisto: false);
  }

  Future<void> _vahvistaJaPoistaKirja(IndexedBook kirja) async {
    final bool poistettu = await BookItemDialogs.vahvistaJaPoistaKirja(
      context,
      kirja,
    );
    if (!poistettu || !mounted) return;
    setState(() {
      _kaikkiKirjat.removeWhere((k) => k.path == kirja.path);
      _tulokset.removeWhere((k) => k.path == kirja.path);
      if (_expandedBookPath == kirja.path) {
        _expandedBookPath = null;
      }
    });
    BookSearchService.tallennaIstuntoon(
      ehdot: _nykyisetEhdot(),
      caseSensitive: _caseSensitive,
      tulokset: _tulokset,
    );
    widget.onKirjaPoistettu?.call(kirja);
  }

  String _muotoileAikaleima(int timestampMs) {
    if (timestampMs <= 0) return 'Ei vielä luettu';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${pad(dt.day)}.${pad(dt.month)}.${dt.year} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  Widget _rakennaHakukontrolli(int index, _SearchControlItem item) {
    final bool voiPoistaa = index > 0;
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
                if (voiPoistaa)
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent, size: 22),
                    tooltip: 'Poista hakuehto',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => _poistaHakukontrolli(index),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // 1. Ylinnä kontrollissa: tekstikenttä haulle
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
                          _paivitaEhtojenMuuttuessa();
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
                _paivitaEhtojenMuuttuessa();
              },
              onSubmitted: (_) => _suoritaHaku(),
            ),
            const SizedBox(height: 8),
            // 2. Tekstikentän alapuolella: combo (Dropdown) metatiedon valinnalle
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
              onChanged: (uusiKentta) {
                if (uusiKentta == null) return;
                setState(() {
                  item.field = uusiKentta;
                });
                _paivitaEhtojenMuuttuessa();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _rakennaPieniKansikuva(IndexedBook kirja) {
    final String? cachedThumb = kirja.getCachedThumbnailPath();
    if (cachedThumb != null && File(cachedThumb).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Image.file(
          File(cachedThumb),
          width: 40,
          height: 54,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _rakennaOletusKuvake(kirja),
        ),
      );
    }
    return _rakennaOletusKuvake(kirja);
  }

  Widget _rakennaOletusKuvake(IndexedBook kirja) {
    return Container(
      width: 40,
      height: 54,
      decoration: BoxDecoration(
        color: kirja.isPdf ? Colors.red.shade50 : Colors.green.shade50,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: kirja.isPdf ? Colors.red.shade200 : Colors.green.shade200,
        ),
      ),
      child: Center(
        child: Icon(
          kirja.isPdf ? Icons.picture_as_pdf : Icons.menu_book,
          size: 22,
          color: kirja.isPdf ? Colors.red.shade700 : Colors.green.shade700,
        ),
      ),
    );
  }

  Widget _rakennaMetatietoRivi(String otsikko, String arvo) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              '$otsikko:',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Colors.blueGrey.shade700,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              arvo.isNotEmpty ? arvo : '—',
              style: const TextStyle(fontSize: 12.5, color: Colors.black87),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rakennaMetatietoPaneeli(IndexedBook kirja) {
    final String sarjaTeksti = kirja.series.isNotEmpty
        ? (kirja.seriesNumber.isNotEmpty
            ? '${kirja.series} (#${kirja.seriesNumber})'
            : kirja.series)
        : '—';
    final String julkaisuTeksti = [
      if (kirja.publishYear > 0) kirja.publishYear.toString(),
      if (kirja.publishDateText.isNotEmpty &&
          kirja.publishDateText != 'Tuntematon' &&
          kirja.publishDateText != kirja.publishYear.toString())
        kirja.publishDateText,
    ].join(' • ');
    final String tiedostoNimi = BookStorageService.puraTiedostonimi(kirja.path);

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
          _rakennaMetatietoRivi('Nimike', kirja.title),
          _rakennaMetatietoRivi('Kirjailija', kirja.author),
          _rakennaMetatietoRivi('Kustantaja', kirja.publisher),
          _rakennaMetatietoRivi('Sarja', sarjaTeksti),
          _rakennaMetatietoRivi(
            'Julkaisu',
            julkaisuTeksti.isNotEmpty ? julkaisuTeksti : 'Tuntematon',
          ),
          _rakennaMetatietoRivi(
            'Tagit / Aiheet',
            kirja.tags.isNotEmpty ? kirja.tags.join(', ') : '—',
          ),
          if (kirja.description.isNotEmpty)
            _rakennaMetatietoRivi('Kuvaus', kirja.description),
          if (kirja.languages.isNotEmpty)
            _rakennaMetatietoRivi('Kieli', kirja.languages.join(', ')),
          if (kirja.isbn.isNotEmpty)
            _rakennaMetatietoRivi('ISBN', kirja.isbn),
          if (kirja.rating != null)
            _rakennaMetatietoRivi('Arvosana', '${kirja.rating} / 5'),
          _rakennaMetatietoRivi(
            'Metatietolähde',
            kirja.metadataSource == 'calibre'
                ? 'calibre_metadata.json'
                : (kirja.metadataSource == 'custom' ? 'Oma muokkaus' : 'Kirjatiedosto'),
          ),
          _rakennaMetatietoRivi('Tiedostomuoto', kirja.isPdf ? 'PDF' : 'EPUB'),
          _rakennaMetatietoRivi(
            'Lukukohta',
            'Sivu ${kirja.lastReadPage} (${_muotoileAikaleima(kirja.lastReadTimestamp)})',
          ),
          _rakennaMetatietoRivi('Tiedosto', tiedostoNimi),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.touch_app, size: 14, color: Colors.blue.shade700),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'Pitkä painallus rivillä avaa kirjan lukemista varten',
                  style: TextStyle(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: Colors.blue.shade800,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _rakennaTulosRivi(IndexedBook kirja) {
    final bool onAvattu = _expandedBookPath == kirja.path;
    return Card(
      key: ValueKey('search_result_${kirja.path}'),
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      elevation: onAvattu ? 2.5 : 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: onAvattu ? Colors.blueAccent : Colors.grey.shade300,
          width: onAvattu ? 1.4 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: onAvattu
                ? const BorderRadius.vertical(top: Radius.circular(10))
                : BorderRadius.circular(10),
            onTap: () {
              // Lyhyt painallus avaa/sulkee kirjan metatiedot valitun rivin alle
              setState(() {
                _expandedBookPath = onAvattu ? null : kirja.path;
              });
            },
            onLongPress: () => _avaaKirjaLukemiseen(kirja),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  _rakennaPieniKansikuva(kirja),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          kirja.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          kirja.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        if (kirja.series.isNotEmpty || kirja.publishYear > 0) ...[
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (kirja.series.isNotEmpty)
                                kirja.seriesNumber.isNotEmpty
                                    ? '${kirja.series} #${kirja.seriesNumber}'
                                    : kirja.series,
                              if (kirja.publishYear > 0) '${kirja.publishYear}',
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
                            onPressed: () => _muokkaaKirjanTietoja(kirja),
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
                            onPressed: () => _vahvistaJaPoistaKirja(kirja),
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
                              color: kirja.isPdf ? Colors.red.shade50 : Colors.green.shade50,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: kirja.isPdf ? Colors.red.shade200 : Colors.green.shade200,
                              ),
                            ),
                            child: Text(
                              kirja.isPdf ? 'PDF' : 'EPUB',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: kirja.isPdf ? Colors.red.shade800 : Colors.green.shade800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            onAvattu ? Icons.expand_less : Icons.expand_more,
                            color: onAvattu ? Colors.blueAccent : Colors.grey.shade600,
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
          if (onAvattu) _rakennaMetatietoPaneeli(kirja),
        ],
      ),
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
            _tallennaEhdotLevylle();
            Navigator.pop(context);
          },
        ),
        title: const Text(
          'Hae kirjoista',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blueAccent,
        actions: [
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
              _paivitaEhtojenMuuttuessa();
            },
          ),
          IconButton(
            icon: const Icon(Icons.clear_all, color: Colors.white),
            tooltip: 'Tyhjennä kaikki hakuehdot',
            onPressed: _tyhjennaHakuehdot,
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          // Yläosa: allekkaiset hakukontrollit + Lisää hakuehto + Hae-nappi
          SliverToBoxAdapter(
            child: Container(
              color: Colors.grey.shade50,
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int i = 0; i < _kontrollit.length; i++)
                    _rakennaHakukontrolli(i, _kontrollit[i]),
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
                          onPressed: _lisaaHakukontrolli,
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
                          onPressed: () => _suoritaHaku(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Infopalkki hakutulosten määrästä ja ohjeesta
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
                    _hakuSuoritettu ? Icons.library_books : Icons.info_outline,
                    size: 16,
                    color: Colors.blue.shade800,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _hakuSuoritettu
                          ? (_tulokset.isEmpty
                              ? 'Hakutulokset: 0 / ${widget.kirjat.length} kirjaa'
                              : 'Hakutulokset: ${_tulokset.length} / ${widget.kirjat.length} kirjaa • Napauta: metatiedot • Pitkä painallus: lue')
                          : (_ladattuTallennetutEhdot
                              ? 'Aiemmat hakuehdot ladattu — paina Hae hakeaksesi ${widget.kirjat.length} kirjasta.'
                              : 'Syötä hakuehdot tai paina Hae (${widget.kirjat.length} kirjaa kirjahyllyssä).'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _hakuSuoritettu && _tulokset.isEmpty
                            ? Colors.deepOrange.shade800
                            : Colors.blue.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Tuloslista tai tyhjän tilan ilmoitus
          if (!_hakuSuoritettu)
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
          else if (_tulokset.isEmpty)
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
                  (context, index) => _rakennaTulosRivi(_tulokset[index]),
                  childCount: _tulokset.length,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
