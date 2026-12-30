# Arkkitehtuuri ja tekninen dokumentaatio

Tämä dokumentti kuvaa **fepubreader**-sovelluksen keskeisen rakenteen, tietovirrat ja natiivit Android-rajapinnat.

---

## 1. Hakemistorakenne

### Dart / Flutter (`lib/`)
- `lib/main.dart` — Sovelluksen käynnistys, `/Books`-oletuskansion alustus, `BookStorageService.alusta` sekä käynnistyslogiikka (`AloituksenOhjaaja`: jos TTS oli päällä ennen poistumista, avataan kirjahylly odottamaan kirjavalintaa).
- `lib/data/indexed_book_scanner.dart` — `IndexedBook`-malli, `kirja_indeksi.json`:n luku ja atominen tallennus (`.tmp` -> `rename`), kansikuvien generointi ja välimuisti, `extractTitleForImport` (tuonnin metatietonimikkeiden duplikaattitarkistus), `isDeletedByUser`-merkintöjen säilytys ja `permanentlyDeleteMetadata` sekä `synkronoiKirjahakemisto` / `odotaUudelleenSkannaus` / `tarkistaMuutoksetTaustalla`.
- `lib/util/`
  - `calibre_metadata_service.dart` — `/Books/calibre_metadata.json`-luettelon (`schemaVersion: 1`, `booksByFileName`) lataus ja 3-portainen haku (tarkka nimi, kirjainkoosta riippumaton nimi, `.mobi`/`.prc` -> `.epub` runkohaku).
  - `book_storage_service.dart` — Hybriditallennus (`BookStorageMode.direct` ja `BookStorageMode.saf`), atomiset kirjoitukset (`.part` -> `rename`), SAF-välimuisti ja URI-normalisointi (`normalisoiTunniste`).
  - `book_import_service.dart` — Massatuonti tiedostoista ja rekursiivisesti kansioista (`importFromFolder`), duplikaattien esto sekä tiedostonimien että metatietonimikkeiden (`extractTitleForImport`) ja käyttäjän poistamien kirjojen perusteella, sekä taustamuunnos (`MobiToEpubConverter`).
  - `book_tts_service.dart` — Yhtenäinen `BookTtsService` jaettuun `FlutterTts`-kanavaan (`_sharedTts` + `_activeInstance`), puhetilan tallennus/palautus, chunk-jako, uniajastin, offline-äänien valinta ja tiivistetty leijuva TTS-ohjainpalkki (`my_location`-kohdistusikonilla).
  - `book_navigation_helper.dart` — Kumulatiivinen lukuedistyminen, TTS-sanahaku (`etsiTtsSanaOsuma`), suurennetun rivin vaakakeskitys (`laskeSuurennettuTtsKeskitys`), näkyvän PDF-sivun ratkaisu (`ratkaiseNakyvaPdfSivu`) sekä TOC/indeksilinkkien tunnistus.
  - `book_search_service.dart` — Kumulatiivinen AND-metatietosuodatus, duplikaattihaku (`findDuplicatesByTitle`), istuntomuisti (`_sessionCriteria` / `_sessionResultPaths`) ja hakuehtojen tallennus `SharedPreferences`-muistiin.
  - `text_action_helper.dart` — Kopiointi, verkkohaku, tekoälyhaku, Google Kääntäjä (`avaaGoogleKaantaja`), Sanakirja.org ja Wiktionary.
  - `app_locale_service.dart`, `reading_position_service.dart`, `bookmark_service.dart`, `reader_settings_service.dart`, `backup_service.dart`, `jump_history_manager.dart`, `progressive_text_selector.dart` (`SelectionUnit`: `sana`, `lause`, `kappale`, `otsikon kappaleet` sekä `SelectionControlPanel`), `text_encoding_helper.dart`, `pdf_metadata_channel.dart`, `voice_service.dart`, `screen_wake_helper.dart`, `permission_helper.dart`.
- `lib/view/`
  - `list_book_page.dart` — Kirjahylly, responsiivinen 1-/2-rivinen AppBar (kapealla näytöllä kokoelmavalinta omalla rivillä), suodattimet, `WidgetsBindingObserver` (`resumed`-synkronointi), `/Books/read_books.json`-synkronointi, tooltipit ja asetukset.
  - `collections_page.dart` — Kokoelmien hallintasivu (luonti/muokkaus/poisto, monivalintapoisto kokoelmasta ilman kirjatiedoston poistoa).
  - `book_search_page.dart` — Erillinen moniehdollinen metatietohakusivu (*"Hae"*), duplikaattihaku, Poistetut kirjat -näkymä (`/Books/user_deleted_books.json`) ja `/Books/read_books.json`-vientipainike.
  - `book_item_dialogs.dart` — Jaetut dialogit kirjan metatietojen muokkaukseen ja kirjan poiston vahvistukseen (`ListBookPage` + `BookSearchPage`).
  - `epub_page.dart` — EPUB-lukuruutu (1 tai 2 näkymää, koko näyttö, TTS-ankkurikeskitys, `_selectionPanelDismissed`-tila alavalikon sulkemiseen maalausta poistamatta, sisällysluettelo pienoiskuvilla).
  - `pdf_page.dart` — PDF-lukuruutu (`pdfrx`, 1 tai 2 näkymää, koko näyttö, koordinaattipohjainen sanakorostus, zoomauksen säilytys `_userTtsZoom1`/`_userTtsZoom2` ja riviseurannan pito zoomauseleiden jälkeen, `_selectionPanelDismissed`, sisällysluettelo pienoiskuvilla).
  - `toc_page_thumbnail_strip.dart` — 6 sivun 2-rivinen pienoissivunäkymä ja synkronoitu vaakaslideri.
  - `local_file_picker_page.dart` — Paikallinen tiedosto- ja kansiovalitsin.

### Android-natiivikoodi (`android/app/src/main/`)
- `java/com/metait/fepubreader/MainActivity.java` — Rekisteröi seuraavat `MethodChannel`-kanavat:
  - `com.metait.fepubreader/screen` (`setKeepScreenOn`)
  - `com.metait.fepubreader/pdf_metadata` (`extractPdfMetadata` -> `PdfMetadataFixer`)
  - `com.metait.fepubreader/tts_settings` (`openInstallTtsData`, `openTtsSettings`)
  - `com.metait.fepubreader/tts_media` (`updateMediaState`, `MediaSession` + `PARTIAL_WAKE_LOCK`)
  - `com.metait.fepubreader/text_actions` (`openTranslator` -> Google Kääntäjän `ACTION_PROCESS_TEXT` / `ACTION_SEND`)
  - `com.metait.fepubreader/book_storage` (`SafStorageHandler.kt`)
- `kotlin/com/metait/fepubreader/SafStorageHandler.kt` — Android SAF (`ACTION_OPEN_DOCUMENT_TREE`) -tiedostolistaus, luku, atominen kirjoitus, poisto ja tyhjennys.
- `kotlin/com/metait/fepubreader/PdfMetadataFixer.kt` — PDFBox + `juniversalchardet` -pohjainen PDF-metatietojen erikoiskysely ja korjaus.

---

## 2. Metatietojen ja indeksin tietovirta

1. **Kirjastosynkronointi (`synkronoiKirjahakemisto` / `odotaUudelleenSkannaus`):**
   - Tarkistaa ensin `/Books/calibre_metadata.json`-tiedoston olemassaolon ja muokkausajan (`_onkoCalibreMetatietoMuuttunut`).
   - Kun kirja löytyy `calibre_metadata.json`:sta eikä käyttäjä ole muokannut sitä käsin (`!hasCustomMetadata`), metatiedot päivitetään JSONista (`metadataSource: 'calibre'`, `metadataSha256`-vertailu) ilman raskasta EPUB/PDF-parsintaa.
   - Jos `calibre_metadata.json` puuttuu tai kirja on esim. käsin tuotu tiedosto, jota ei ole JSONissa, skanneri lukee kirjan sisäiset metatiedot (`metadataSource: 'embedded'`).
   - Tulokset tallennetaan atomisesti sovelluksen omaan `files/kirja_indeksi.json`-tiedostoon.
2. **Lukutilanne (`EpubLukuruutu` / `PdfLukuruutu`):**
   - Lukukohdat ja TTS-kohdat luetaan ja tallennetaan `SharedPreferences`-muistiin + `kirja_indeksi.json`-tiedostoon (`calibre_metadata.json`-tiedostoa ei käytetä lukemisen aikana tai kirjasta poistuttaessa).
3. **Kirjaston tyhjennys (`tyhjennaKirjakansio`):**
   - Kasvattaa `_scanEpoch`-sukupolvilaskuria (keskeyttää mahdollisen taustaskannauksen), poistaa kaikki tiedostot `/Books`-kansiosta (mukaan lukien `calibre_metadata.json` sekä suoraluvussa että SAF:ssa), poistaa `kirja_indeksi.json`:n (sekä mahdollisen vanhan `documents`-migraatiokopion) ja kansikuvat sekä lähettää välittömästi tyhjän `BookScanEvent`-tapahtuman.
4. **Poistetut kirjat ja lukutietojen vaihto (`/Books/*.json`):**
   - Käyttäjän poistamat kirjat (`isDeletedByUser == true`) säilytetään kaikissa `_saveIndex`-haaroissa (mukaan lukien tyhjä `/Books` ja `toScan.isEmpty`) sekä peilataan `/Books/user_deleted_books.json`-tiedostoon. Ainoastaan `permanentlyDeleteMetadata` poistaa metatiedon indeksistä ja `user_deleted_books.json`:sta.
   - `/Books/read_books.json` kirjoitetaan päivitysikonista ja sovelluksesta poistuttaessa; käynnistyksessä tiedostosta päivitetään paikalliset lukukohdat, jos aikaleima on uudempi ja sivu suurempi tai paikallinen lukukohta puuttuu.

---

## 3. Jaettu TTS-kanava (`BookTtsService`)

- `flutter_tts` käyttää yhtä staattista `MethodChannel('flutter_tts')`-kanavaa koko prosessissa. Siksi `BookTtsService` käyttää yhtä jaettua `_sharedFlutterTts`-instanssia ja reitittää kaikki alustatapahtumat (`onStart`, `onProgress`, `onComplete`, `onCancel`, `onError`) aktiiviselle instanssille (`_activeInstance`).
- 2-näkymän tilassa näkymillä 1 (`storageKeySuffix: ''`) ja 2 (`storageKeySuffix: 'view2'`) on omat `BookTtsService`-oliot, omat puhekohdat ja omat sanakorostukset, ja ne jakavat fyysisen puhemoottorin vuorotellen.

---

## 4. Testikattavuus (`test/`)

- `test/book_storage_service_test.dart` — URI-normalisointi, suoraluku, atomiset kirjoitukset ja `.part`/`.tmp`-suodatus.
- `test/calibre_metadata_test.dart` — `calibre_metadata.json`-parsinta, käsin tuodut kirjat + JSON-päivitykset, orvot tiedostot/metatiedot ja tyhjennys.
- `test/book_search_test.dart` — Moniehdollinen haku, istunto- ja levytallennus, dynaaminen 0-tulos sekä tulosrivin muokkaus ja poisto vahvistuksella.
- `test/book_tts_test.dart` — Tekstin esikäsittely (HTML & PDF), chunk-jako, `stop()`-nollaus, 2-näkymän vuorottelu, offline-äänien valinta ja PDF-sivun ratkaisu.
- `test/reader_features_test.dart` — Hyppyhistoria, lukuasetukset, kirjanmerkit, kumulatiivinen lukuedistyminen, TTS-vaakakeskitys, 6 sivun pienoiskuvanäkymä, `ProgressiveTextSelector` / `SelectionControlPanel` ja JSON-varmuuskopiointi.
- `test/book_navigation_helper_test.dart` — EPUB/PDF-sisällysluettelo- ja indeksinavigointi 1- ja 2-näkymän tilassa.
