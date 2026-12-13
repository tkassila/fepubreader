import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/indexed_book_scanner.dart';
import '../util/book_storage_service.dart';
import '../util/pdf_metadata_channel.dart';
import '../util/reading_position_service.dart';

/// Jaetut dialogit kirjan metatietojen muokkaukseen ja kirjan poistoon.
/// Käytetään yhtenäisesti sekä kirjahyllyssä ([ListBookPage]) että
/// hakutulossivulla ([BookSearchPage]).
class BookItemDialogs {
  static Future<void> _liitaLeikepoydaltaKenttaan(
    BuildContext context,
    TextEditingController controller,
  ) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final liitettava = data?.text;
    if (liitettava == null || liitettava.isEmpty) {
      if (context.mounted) {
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

  static Widget _rakennaMuokkausKentta({
    required BuildContext context,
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
              onPressed: () => _liitaLeikepoydaltaKenttaan(context, controller),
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

  /// Näyttää kirjan metatietojen muokkausdialogin ja tallentaa muutokset indeksiin.
  /// Palauttaa `true`, jos käyttäjä tallensi muutokset.
  static Future<bool> naytaMuokkausDialogi(
    BuildContext context,
    IndexedBook kirja, {
    List<String> kaikkiKokoelmat = const [],
  }) async {
    final titleCtrl = TextEditingController(text: kirja.title);
    final authorCtrl = TextEditingController(text: kirja.author == 'Tuntematon' ? '' : kirja.author);
    final publisherCtrl = TextEditingController(text: kirja.publisher == 'Tuntematon' ? '' : kirja.publisher);
    final yearCtrl = TextEditingController(
      text: kirja.publishYear > 0
          ? kirja.publishYear.toString()
          : (kirja.publishDateText == 'Tuntematon' ? '' : kirja.publishDateText),
    );
    final seriesCtrl = TextEditingController(text: kirja.series);
    final seriesNumCtrl = TextEditingController(text: kirja.seriesNumber);
    final tagsCtrl = TextEditingController(text: kirja.tags.join(', '));
    bool onSuosikki = kirja.isFavorite;
    bool onLuettu = kirja.isFinished;
    final Set<String> valitutKokoelmat = Set<String>.from(kirja.collections);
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
                    final t = kirja.fileAddedTimestamp > 0
                        ? kirja.fileAddedTimestamp
                        : kirja.fileModifiedTimestamp;
                    final dt = DateTime.fromMillisecondsSinceEpoch(t);
                    final pvm =
                        '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8.0),
                      child: Text(
                        'Tuotu kirjahyllyyn: $pvm',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.blueGrey.shade700,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    );
                  }),
                  const Divider(),
                ],
                _rakennaMuokkausKentta(
                  context: ctx,
                  controller: titleCtrl,
                  labelText: 'Kirjan nimi',
                  prefixIcon: Icons.book,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  context: ctx,
                  controller: authorCtrl,
                  labelText: 'Kirjailija',
                  prefixIcon: Icons.person,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  context: ctx,
                  controller: publisherCtrl,
                  labelText: 'Kustantaja',
                  prefixIcon: Icons.business,
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  context: ctx,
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
                        context: ctx,
                        controller: seriesCtrl,
                        labelText: 'Sarja',
                        prefixIcon: Icons.collections_bookmark,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 1,
                      child: _rakennaMuokkausKentta(
                        context: ctx,
                        controller: seriesNumCtrl,
                        labelText: 'Osa #',
                        naytaTyhjenna: false,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _rakennaMuokkausKentta(
                  context: ctx,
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

    bool tallennettu = false;
    if (tallenna == true) {
      kirja.title = titleCtrl.text.trim().isNotEmpty ? titleCtrl.text.trim() : kirja.title;
      kirja.author = authorCtrl.text.trim().isNotEmpty ? authorCtrl.text.trim() : 'Tuntematon';
      kirja.publisher =
          publisherCtrl.text.trim().isNotEmpty ? publisherCtrl.text.trim() : 'Tuntematon';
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
      kirja.metadataSource = 'custom';
      final int mtime = await BookStorageService.instance.haeMuokkausaika(kirja.path);
      if (mtime > 0) {
        kirja.fileModifiedTimestamp = mtime;
      }

      await IndexedBookScanner.paivitaKirjanTiedot(kirja);
      tallennettu = true;
      if (context.mounted) {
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
    return tallennettu;
  }

  /// Näyttää yksittäisen kirjan poiston vahvistusdialogin (Kyllä / Ei) ja poistaa
  /// kirjan levyltä, kansikuvan, indeksin metatiedot sekä tallennetun lukukohdan.
  /// Palauttaa `true`, jos kirja poistettiin.
  static Future<bool> vahvistaJaPoistaKirja(
    BuildContext context,
    IndexedBook kirja,
  ) async {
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
                    Text(
                      kirja.author,
                      style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    'Tiedosto: ${kirja.path}',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: Colors.grey.shade600,
                    ),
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

    if (vahvistettu != true) return false;

    await IndexedBookScanner.poistaYksittainenKirja(kirja);
    await ReadingPositionService.poistaLukukohta(kirja.path);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Kirja "${kirja.title}" poistettu laitteelta.'),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 3),
        ),
      );
    }
    return true;
  }
}
