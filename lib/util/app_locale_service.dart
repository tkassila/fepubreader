import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sovelluksen käyttöliittymän ja ohjeen (Help) kielipalvelu.
/// Tukee automaattista järjestelmäkielen tunnistusta (`auto`) sekä kieliä:
/// suomi (`fi`), englanti (`en`), saksa (`de`), ranska (`fr`), ruotsi (`sv`) ja espanja (`es`).
class AppLocaleService {
  static const String _prefKey = 'app_language_code';

  static const List<String> supportedLanguages = [
    'fi',
    'en',
    'de',
    'fr',
    'sv',
    'es',
  ];

  static const Map<String, String> nativeLanguageNames = {
    'fi': 'Suomi',
    'en': 'English',
    'de': 'Deutsch',
    'fr': 'Français',
    'sv': 'Svenska',
    'es': 'Español',
  };

  /// Käyttäjän valitsema kielikoodi: `'auto'` tai yksi [supportedLanguages]-koodeista.
  static final ValueNotifier<String> selectedCodeNotifier =
      ValueNotifier<String>('auto');

  /// Todellinen aktiivinen kielikoodi (`fi`, `en`, `de`, `fr`, `sv` tai `es`).
  static final ValueNotifier<String> effectiveLangNotifier =
      ValueNotifier<String>(resolveSystemLanguage());

  /// MaterialAppin käyttämä reaktiivinen Locale.
  static final ValueNotifier<Locale> localeNotifier =
      ValueNotifier<Locale>(Locale(effectiveLangNotifier.value));

  static String get selectedCode => selectedCodeNotifier.value;
  static String get lang => effectiveLangNotifier.value;

  /// Ratkaisee laitteen/järjestelmän kielen tuettujen kielten joukosta.
  static String resolveSystemLanguage([Locale? systemLocale]) {
    final code = (systemLocale ?? PlatformDispatcher.instance.locale)
        .languageCode
        .toLowerCase();
    if (supportedLanguages.contains(code)) {
      return code;
    }
    return 'en';
  }

  /// Alustaa kielivalinnan `SharedPreferences`-muistista sovelluksen käynnistyessä.
  static Future<void> alusta() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey) ?? 'auto';
      _sovellaKoodi(saved);
    } catch (_) {
      _sovellaKoodi('auto');
    }
  }

  /// Asettaa käyttäjän valitseman kielen (`'auto'` tai tuettu kielikoodi)
  /// ja päivittää koko käyttöliittymän sekä ohjeen välittömästi.
  static Future<void> asetaKieli(String code) async {
    _sovellaKoodi(code);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, selectedCodeNotifier.value);
    } catch (_) {}
  }

  static void _sovellaKoodi(String rawCode) {
    final normalized = rawCode.trim().toLowerCase();
    final String selected =
        (normalized == 'auto' || supportedLanguages.contains(normalized))
            ? normalized
            : 'auto';
    final String effective =
        selected == 'auto' ? resolveSystemLanguage() : selected;

    selectedCodeNotifier.value = selected;
    effectiveLangNotifier.value = effective;
    localeNotifier.value = Locale(effective);
  }

  /// Palauttaa kielikoodille lokalisoidun tekstin annetulla avaimella.
  static String t(String key, [String? overrideLang]) {
    final l = overrideLang ?? effectiveLangNotifier.value;
    final table = _translations[l] ?? _translations['en']!;
    return table[key] ?? _translations['fi']![key] ?? key;
  }

  /// Palauttaa näytettävän nimen kielivalitsimen vaihtoehdolle.
  static String valikonKielinimi(String code, [String? overrideLang]) {
    if (code == 'auto') {
      final sys = resolveSystemLanguage();
      final sysName = nativeLanguageNames[sys] ?? sys;
      return '${t('langAuto', overrideLang)} ($sysName)';
    }
    return nativeLanguageNames[code] ?? code;
  }

  static const Map<String, Map<String, String>> _translations = {
    'fi': {
      'appTitle': 'Älykäs Lukusovellus',
      'bookshelfTitle': 'Kirjahylly',
      'langLabel': 'Sovelluksen kieli (GUI & Ohje)',
      'langAuto': 'Automaattinen',
      'settingsTitle': 'Asetukset ja ylläpito',
      'helpTitle': 'fepubreader – Käyttöohje',
      'helpTooltip': 'Käyttöohje (Help)',
      'searchTooltip': 'Hae kirjoja',
      'importTooltip': 'Tuo kirjoja (.pdf / .epub)',
      'refreshTooltip': 'Päivitä kirjahylly',
      'settingsTooltip': 'Asetukset ja ylläpito',
      'skippedTooltip': 'Ohitetut tiedostot',
      'close': 'Sulje',
      'cancel': 'Peruuta',
      'booksCountSuffix': 'kirjaa',
      'filterAll': 'Kaikki',
      'filterInProgress': 'Kesken',
      'filterFavorites': 'Suosikit',
      'filterFinished': 'Luetut',
      'addCollection': '+ Kokoelma',
      'searchPageTitle': 'Hae kirjoja',
      'searchButton': 'Hae',
      'addCriterion': 'Lisää hakuehto',
      'noBooksFound': '0 kirjaa',
      'unitWord': 'sana',
      'unitSentence': 'lause',
      'unitParagraph': 'kappale',
      'unitHeadingSection': 'otsikon kappaleet',
      'closeSelection': 'Sulje valinta',
      'shrink': 'Vähennä',
      'expand': '+ Laajenna',
      'copy': 'Kopioi',
      'webSearch': 'Verkkohaku',
      'aiSearch': 'Tekoäly',
      'translate': 'Käännä',
      'readFromHere': 'Lue tästä',
      'bookmark': 'Kirjanmerkki',
      'setMetaTitle': 'Metaotsikkoon',
      'changeUnitTooltip': 'Vaihda valintayksikköä',
      'helpSec1Title': '1. Kirjahylly ja tuonti',
      'helpSec1Body':
          '• Napauta kirjaa lukeaksesi, pidä pohjassa tai paina kynää muokataksesi tietoja.\n'
          '• Tuo kirjoja (+): .pdf, .epub, .mobi ja .prc (muunnetaan automaattisesti EPUBiksi).\n'
          '• /Books/calibre_metadata.json toimii ensisijaisena metatietolähteenä; käsin tuodut kirjat lukevat omat sisäiset metatietonsa.',
      'helpSec2Title': '2. Metatietohaku (🔍)',
      'helpSec2Body':
          '• Suurennuslasista avautuu moniehdollinen AND-metatietohaku.\n'
          '• Lyhyt painallus tulosrivillä näyttää metatiedot, pitkä painallus avaa kirjan.\n'
          '• Rivin oikeassa reunassa ovat muokkaus- ja poistoikonit vahvistuksella.',
      'helpSec3Title': '3. Lukeminen, 2 näkymää ja koko näyttö',
      'helpSec3Body':
          '• "2 s" jakaa ruudun kahteen itsenäiseen näkymään (N1 / N2).\n'
          '• "±"-ikoni kytkee koko näytön tilan (piilottaa AppBarin ja TTS-palkin).\n'
          '• Sisällysluettelossa on 6 sivun 2-rivinen pienoiskuvanäkymä ja sivusliderin vieressä 10 lähtökohdan historia.',
      'helpSec4Title': '4. Tekstin valinta ja valintayksiköt',
      'helpSec4Body':
          '• Maalaus avaa ylös valkoisen toimintovalikon ja alas mustan valintapaneelin.\n'
          '• Keskimmäisestä valitsimesta ("1 sana ▼") voit vaihtaa yksiköksi: sana, lause, kappale tai otsikon kappaleet.\n'
          '• < ja > vähentävät/lisäävät yksikön määrää; << ja >> siirtävät valintaa vasemmalle tai oikealle.\n'
          '• Valkoinen ylävalikko pysyy näkyvissä alavalikon säätimiä käytettäessä ja kohdistuu päivitettyyn tekstiin.',
      'helpSec5Title': '5. Ääneenluku (TTS) ja käynnistys',
      'helpSec5Body':
          '• Tauolla (Pause) vieritys, zoomaus ja selailu ovat vapaita; maalattu sana pysyy tauotuskohdassa ja "Jatka puhetta" palaa takaisin siihen.\n'
          '• Stop poistaa TTS-maalauksen ja palauttaa normaalin selailun.\n'
          '• Pidä TTS-ikonia pohjassa tai paina keltaista ikonia avataksesi nopeuden, äänet ja uniajastimen.\n'
          '• Jos TTS oli päällä sovelluksesta poistuttaessa, seuraava käynnistys avautuu kirjahyllyyn; kirjan avaaminen palauttaa TTS-kohdan automaattisesti.',
      'helpSec6Title': '6. Varmuuskopiointi ja kieli',
      'helpSec6Body':
          '• Asetuksista (⚙️) voit vaihtaa käyttöliittymän ja ohjeen kielen (Automaattinen, Suomi, English, Deutsch, Français, Svenska, Español) sekä tehdä JSON-varmuuskopion.',
    },
    'en': {
      'appTitle': 'Smart Book Reader',
      'bookshelfTitle': 'Bookshelf',
      'langLabel': 'App Language (GUI & Help)',
      'langAuto': 'Automatic',
      'settingsTitle': 'Settings & Maintenance',
      'helpTitle': 'fepubreader – User Guide',
      'helpTooltip': 'User Guide (Help)',
      'searchTooltip': 'Search books',
      'importTooltip': 'Import books (.pdf / .epub)',
      'refreshTooltip': 'Refresh bookshelf',
      'settingsTooltip': 'Settings & Maintenance',
      'skippedTooltip': 'Skipped files',
      'close': 'Close',
      'cancel': 'Cancel',
      'booksCountSuffix': 'books',
      'filterAll': 'All',
      'filterInProgress': 'In Progress',
      'filterFavorites': 'Favorites',
      'filterFinished': 'Finished',
      'addCollection': '+ Collection',
      'searchPageTitle': 'Search Books',
      'searchButton': 'Search',
      'addCriterion': 'Add criterion',
      'noBooksFound': '0 books',
      'unitWord': 'word',
      'unitSentence': 'sentence',
      'unitParagraph': 'paragraph',
      'unitHeadingSection': 'heading section',
      'closeSelection': 'Close selection',
      'shrink': 'Shrink',
      'expand': '+ Expand',
      'copy': 'Copy',
      'webSearch': 'Web Search',
      'aiSearch': 'AI',
      'translate': 'Translate',
      'readFromHere': 'Read here',
      'bookmark': 'Bookmark',
      'setMetaTitle': 'Set Title',
      'changeUnitTooltip': 'Change selection unit',
      'helpSec1Title': '1. Bookshelf & Import',
      'helpSec1Body':
          '• Tap a book to read; long-press or tap the pencil icon to edit metadata.\n'
          '• Import (+): .pdf, .epub, .mobi, and .prc (automatically converted to EPUB).\n'
          '• /Books/calibre_metadata.json is used as the primary metadata source; manually imported books read their embedded metadata.',
      'helpSec2Title': '2. Metadata Search (🔍)',
      'helpSec2Body':
          '• Tap the magnifying glass for multi-criteria AND metadata search.\n'
          '• Short-tap a result row to expand metadata; long-press to open the book.\n'
          '• Inline edit and delete icons (with confirmation) are available on every result row.',
      'helpSec3Title': '3. Reading, 2-View & Fullscreen',
      'helpSec3Body':
          '• "2 s" splits the screen into two independent panes (N1 / N2).\n'
          '• "±" toggles Fullscreen mode (hides the AppBar and floating TTS bar).\n'
          '• The TOC includes a 6-page 2-row thumbnail strip, and the jump history icon stores the last 10 origins.',
      'helpSec4Title': '4. Text Selection & Units',
      'helpSec4Body':
          '• Highlighting text opens the white action menu above and the black control panel below.\n'
          '• Tap the center unit pill ("1 word ▼") to switch between word, sentence, paragraph, and heading section.\n'
          '• < and > decrease/increase the unit count; << and >> shift the selection left or right.\n'
          '• The white top menu stays visible while adjusting the bottom controls and acts on the updated selection.',
      'helpSec5Title': '5. Text-to-Speech (TTS) & Startup',
      'helpSec5Body':
          '• While paused, scrolling, zooming, and browsing are free; the highlighted word stays anchored and Resume jumps back to it.\n'
          '• Stop clears the TTS highlight and restores normal browsing.\n'
          '• Long-press the TTS icon or tap the yellow Settings icon on the TTS bar for speed, voices, and sleep timer.\n'
          '• If TTS was active on exit, the next launch opens the bookshelf waiting for your book choice; opening a book restores its TTS position automatically.',
      'helpSec6Title': '6. Backup & Language',
      'helpSec6Body':
          '• In Settings (⚙️), you can change the GUI and Help language (Automatic, Finnish, English, German, French, Swedish, Spanish) and export/restore JSON backups.',
    },
    'de': {
      'appTitle': 'Intelligenter E-Book-Reader',
      'bookshelfTitle': 'Bücherregal',
      'langLabel': 'App-Sprache (GUI & Hilfe)',
      'langAuto': 'Automatisch',
      'settingsTitle': 'Einstellungen & Wartung',
      'helpTitle': 'fepubreader – Benutzerhandbuch',
      'helpTooltip': 'Hilfe',
      'searchTooltip': 'Bücher suchen',
      'importTooltip': 'Bücher importieren (.pdf / .epub)',
      'refreshTooltip': 'Bücherregal aktualisieren',
      'settingsTooltip': 'Einstellungen & Wartung',
      'skippedTooltip': 'Übersprungene Dateien',
      'close': 'Schließen',
      'cancel': 'Abbrechen',
      'booksCountSuffix': 'Bücher',
      'filterAll': 'Alle',
      'filterInProgress': 'Begonnen',
      'filterFavorites': 'Favoriten',
      'filterFinished': 'Gelesen',
      'addCollection': '+ Sammlung',
      'searchPageTitle': 'Bücher suchen',
      'searchButton': 'Suchen',
      'addCriterion': 'Kriterium hinzufügen',
      'noBooksFound': '0 Bücher',
      'unitWord': 'Wort',
      'unitSentence': 'Satz',
      'unitParagraph': 'Absatz',
      'unitHeadingSection': 'Abschnitt',
      'closeSelection': 'Auswahl schließen',
      'shrink': 'Verkleinern',
      'expand': '+ Erweitern',
      'copy': 'Kopieren',
      'webSearch': 'Websuche',
      'aiSearch': 'KI',
      'translate': 'Übersetzen',
      'readFromHere': 'Ab hier lesen',
      'bookmark': 'Lesezeichen',
      'setMetaTitle': 'Als Titel',
      'changeUnitTooltip': 'Auswahleinheit ändern',
      'helpSec1Title': '1. Bücherregal & Import',
      'helpSec1Body':
          '• Tippen Sie auf ein Buch zum Lesen; langes Drücken oder das Stiftsymbol öffnet die Metadaten.\n'
          '• Import (+): .pdf, .epub, .mobi und .prc (automatische Konvertierung in EPUB).\n'
          '• /Books/calibre_metadata.json dient als primäre Metadatenquelle; manuell importierte Bücher nutzen eingebettete Metadaten.',
      'helpSec2Title': '2. Metadatensuche (🔍)',
      'helpSec2Body':
          '• Die Lupe öffnet die mehrstufige UND-Metadatensuche.\n'
          '• Kurzes Tippen zeigt alle Metadaten; langes Drücken öffnet das Buch.\n'
          '• Bearbeiten- und Löschen-Symbole (mit Bestätigung) stehen in jeder Ergebniszeile bereit.',
      'helpSec3Title': '3. Lesen, 2-Ansicht & Vollbild',
      'helpSec3Body':
          '• „2 s“ teilt den Bildschirm in zwei unabhängige Bereiche (N1 / N2).\n'
          '• „±“ schaltet den Vollbildmodus um (blendet AppBar und TTS-Leiste aus).\n'
          '• Das Inhaltsverzeichnis bietet eine 6-Seiten-Miniaturansicht und einen Verlauf der letzten 10 Sprungpunkte.',
      'helpSec4Title': '4. Textauswahl & Einheiten',
      'helpSec4Body':
          '• Markierter Text öffnet oben das weiße Aktionsmenü und unten das schwarze Auswahlfeld.\n'
          '• Über die mittlere Schaltfläche lassen sich Wort, Satz, Absatz oder Abschnitt wählen.\n'
          '• < und > verringern/erhöhen die Anzahl; << und >> verschieben die Auswahl nach links oder rechts.\n'
          '• Das weiße Menü bleibt dabei sichtbar und nutzt stets die aktualisierte Auswahl.',
      'helpSec5Title': '5. Sprachausgabe (TTS) & Start',
      'helpSec5Body':
          '• Im Pause-Modus sind Scrollen, Zoomen und Blättern frei; beim Fortsetzen springt die Ansicht zum pausierten Wort zurück.\n'
          '• Stopp beendet TTS und entfernt die Hervorhebung.\n'
          '• Langes Drücken auf das TTS-Symbol oder das gelbe Zahnrad öffnet Geschwindigkeit, Stimmen und Sleep-Timer.\n'
          '• War TTS beim Beenden aktiv, startet die App im Bücherregal und wartet auf Ihre Buchauswahl.',
      'helpSec6Title': '6. Sicherung & Sprache',
      'helpSec6Body':
          '• In den Einstellungen (⚙️) können Sie die Sprache (Automatisch, Finnisch, Englisch, Deutsch, Französisch, Schwedisch, Spanisch) ändern und JSON-Backups erstellen.',
    },
    'fr': {
      'appTitle': 'Lecteur de livres intelligent',
      'bookshelfTitle': 'Bibliothèque',
      'langLabel': 'Langue de l’application (GUI & Aide)',
      'langAuto': 'Automatique',
      'settingsTitle': 'Paramètres et maintenance',
      'helpTitle': 'fepubreader – Guide d’utilisation',
      'helpTooltip': 'Aide',
      'searchTooltip': 'Rechercher des livres',
      'importTooltip': 'Importer des livres (.pdf / .epub)',
      'refreshTooltip': 'Actualiser la bibliothèque',
      'settingsTooltip': 'Paramètres et maintenance',
      'skippedTooltip': 'Fichiers ignorés',
      'close': 'Fermer',
      'cancel': 'Annuler',
      'booksCountSuffix': 'livres',
      'filterAll': 'Tous',
      'filterInProgress': 'En cours',
      'filterFavorites': 'Favoris',
      'filterFinished': 'Terminés',
      'addCollection': '+ Collection',
      'searchPageTitle': 'Rechercher',
      'searchButton': 'Rechercher',
      'addCriterion': 'Ajouter un critère',
      'noBooksFound': '0 livre',
      'unitWord': 'mot',
      'unitSentence': 'phrase',
      'unitParagraph': 'paragraphe',
      'unitHeadingSection': 'section',
      'closeSelection': 'Fermer la sélection',
      'shrink': 'Réduire',
      'expand': '+ Étendre',
      'copy': 'Copier',
      'webSearch': 'Web',
      'aiSearch': 'IA',
      'translate': 'Traduire',
      'readFromHere': 'Lire ici',
      'bookmark': 'Signet',
      'setMetaTitle': 'Définir titre',
      'changeUnitTooltip': 'Changer l’unité de sélection',
      'helpSec1Title': '1. Bibliothèque et importation',
      'helpSec1Body':
          '• Touchez un livre pour le lire ; un appui long ou l’icône crayon modifie les métadonnées.\n'
          '• Importer (+) : .pdf, .epub, .mobi et .prc (convertis automatiquement en EPUB).\n'
          '• /Books/calibre_metadata.json sert de source principale ; les livres importés manuellement utilisent leurs métadonnées intégrées.',
      'helpSec2Title': '2. Recherche de métadonnées (🔍)',
      'helpSec2Body':
          '• La loupe ouvre la recherche multicritère ET sur les métadonnées.\n'
          '• Un appui court affiche les détails ; un appui long ouvre le livre.\n'
          '• Des icônes de modification et de suppression (avec confirmation) sont disponibles sur chaque ligne.',
      'helpSec3Title': '3. Lecture, 2 vues et plein écran',
      'helpSec3Body':
          '• « 2 s » divise l’écran en deux volets indépendants (N1 / N2).\n'
          '• « ± » active le mode plein écran (masque la barre supérieure et la barre TTS).\n'
          '• La table des matières propose un aperçu miniature sur 6 pages et un historique des 10 derniers sauts.',
      'helpSec4Title': '4. Sélection de texte et unités',
      'helpSec4Body':
          '• La sélection ouvre le menu blanc en haut et le panneau noir en bas.\n'
          '• Le bouton central permet de choisir : mot, phrase, paragraphe ou section.\n'
          '• < et > ajustent le nombre d’unités ; << et >> déplacent la sélection à gauche ou à droite.\n'
          '• Le menu blanc reste affiché et applique ses actions à la sélection mise à jour.',
      'helpSec5Title': '5. Synthèse vocale (TTS) et démarrage',
      'helpSec5Body':
          '• En pause, le défilement et le zoom restent libres ; Reprendre revient automatiquement au mot en pause.\n'
          '• Stop efface la surbrillance TTS et rétablit la navigation normale.\n'
          '• Un appui long sur l’icône TTS ou l’icône jaune ouvre la vitesse, les voix et la minuterie.\n'
          '• Si le TTS était actif à la fermeture, l’application s’ouvre sur la bibliothèque en attendant votre choix.',
      'helpSec6Title': '6. Sauvegarde et langue',
      'helpSec6Body':
          '• Dans les Paramètres (⚙️), changez la langue (Automatique, Finnois, Anglais, Allemand, Français, Suédois, Espagnol) et exportez/restaurez vos sauvegardes JSON.',
    },
    'sv': {
      'appTitle': 'Smart Bokläsare',
      'bookshelfTitle': 'Bokhylla',
      'langLabel': 'Appspråk (GUI & Hjälp)',
      'langAuto': 'Automatisk',
      'settingsTitle': 'Inställningar och underhåll',
      'helpTitle': 'fepubreader – Användarguide',
      'helpTooltip': 'Hjälp',
      'searchTooltip': 'Sök böcker',
      'importTooltip': 'Importera böcker (.pdf / .epub)',
      'refreshTooltip': 'Uppdatera bokhylla',
      'settingsTooltip': 'Inställningar och underhåll',
      'skippedTooltip': 'Överhoppade filer',
      'close': 'Stäng',
      'cancel': 'Avbryt',
      'booksCountSuffix': 'böcker',
      'filterAll': 'Alla',
      'filterInProgress': 'Pågående',
      'filterFavorites': 'Favoriter',
      'filterFinished': 'Lästa',
      'addCollection': '+ Samling',
      'searchPageTitle': 'Sök böcker',
      'searchButton': 'Sök',
      'addCriterion': 'Lägg till villkor',
      'noBooksFound': '0 böcker',
      'unitWord': 'ord',
      'unitSentence': 'mening',
      'unitParagraph': 'stycke',
      'unitHeadingSection': 'avsnitt',
      'closeSelection': 'Stäng markering',
      'shrink': 'Minska',
      'expand': '+ Utöka',
      'copy': 'Kopiera',
      'webSearch': 'Webbsök',
      'aiSearch': 'AI',
      'translate': 'Översätt',
      'readFromHere': 'Läs härifrån',
      'bookmark': 'Bokmärke',
      'setMetaTitle': 'Sätt titel',
      'changeUnitTooltip': 'Byt markeringsenhet',
      'helpSec1Title': '1. Bokhylla och import',
      'helpSec1Body':
          '• Tryck på en bok för att läsa; håll inne eller tryck på pennikonen för att redigera metadata.\n'
          '• Importera (+): .pdf, .epub, .mobi och .prc (konverteras automatiskt till EPUB).\n'
          '• /Books/calibre_metadata.json används som primär metadatakälla; manuellt importerade böcker läser sin inbäddade metadata.',
      'helpSec2Title': '2. Metadatasökning (🔍)',
      'helpSec2Body':
          '• Förstoringsglaset öppnar OCH-sökning med flera villkor.\n'
          '• Kort tryck visar metadata; långt tryck öppnar boken.\n'
          '• Redigera- och ta bort-ikoner (med bekräftelse) finns på varje resultatrad.',
      'helpSec3Title': '3. Läsning, 2-vy och helskärm',
      'helpSec3Body':
          '• "2 s" delar skärmen i två oberoende vyer (N1 / N2).\n'
          '• "±" växlar helskärmsläge (döljer verktygsfält och TTS-panel).\n'
          '• Innehållsförteckningen har en 6-sidors miniatyrvy och en historik för de 10 senaste hoppen.',
      'helpSec4Title': '4. Textmarkering och enheter',
      'helpSec4Body':
          '• Markering öppnar den vita menyn upptill och den svarta kontrollpanelen nedtill.\n'
          '• Mittknappen låter dig välja enhet: ord, mening, stycke eller avsnitt.\n'
          '• < och > minskar/ökar antalet; << och >> flyttar markeringen åt vänster eller höger.\n'
          '• Den vita menyn förblir synlig och använder den uppdaterade markeringen.',
      'helpSec5Title': '5. Uppläsning (TTS) och start',
      'helpSec5Body':
          '• I pausläge är skrollning och zoomning fria; Fortsätt hoppar tillbaka till det pausade ordet.\n'
          '• Stopp rensar TTS-markeringen och återställer normal bläddring.\n'
          '• Håll inne TTS-ikonen eller tryck på den gula ikonen för hastighet, röster och sovtimer.\n'
          '• Om TTS var aktivt vid avslut öppnas bokhyllan vid nästa start och väntar på ditt bokval.',
      'helpSec6Title': '6. Säkerhetskopiering och språk',
      'helpSec6Body':
          '• Under Inställningar (⚙️) kan du byta språk (Automatisk, Finska, Engelska, Tyska, Franska, Svenska, Spanska) och skapa JSON-säkerhetskopior.',
    },
    'es': {
      'appTitle': 'Lector de libros inteligente',
      'bookshelfTitle': 'Biblioteca',
      'langLabel': 'Idioma de la app (GUI y Ayuda)',
      'langAuto': 'Automático',
      'settingsTitle': 'Ajustes y mantenimiento',
      'helpTitle': 'fepubreader – Guía de uso',
      'helpTooltip': 'Ayuda',
      'searchTooltip': 'Buscar libros',
      'importTooltip': 'Importar libros (.pdf / .epub)',
      'refreshTooltip': 'Actualizar biblioteca',
      'settingsTooltip': 'Ajustes y mantenimiento',
      'skippedTooltip': 'Archivos omitidos',
      'close': 'Cerrar',
      'cancel': 'Cancelar',
      'booksCountSuffix': 'libros',
      'filterAll': 'Todos',
      'filterInProgress': 'En curso',
      'filterFavorites': 'Favoritos',
      'filterFinished': 'Leídos',
      'addCollection': '+ Colección',
      'searchPageTitle': 'Buscar libros',
      'searchButton': 'Buscar',
      'addCriterion': 'Añadir criterio',
      'noBooksFound': '0 libros',
      'unitWord': 'palabra',
      'unitSentence': 'oración',
      'unitParagraph': 'párrafo',
      'unitHeadingSection': 'sección',
      'closeSelection': 'Cerrar selección',
      'shrink': 'Reducir',
      'expand': '+ Ampliar',
      'copy': 'Copiar',
      'webSearch': 'Buscar web',
      'aiSearch': 'IA',
      'translate': 'Traducir',
      'readFromHere': 'Leer aquí',
      'bookmark': 'Marcador',
      'setMetaTitle': 'Usar título',
      'changeUnitTooltip': 'Cambiar unidad de selección',
      'helpSec1Title': '1. Biblioteca e importación',
      'helpSec1Body':
          '• Toca un libro para leer; mantén pulsado o toca el lápiz para editar metadatos.\n'
          '• Importar (+): .pdf, .epub, .mobi y .prc (convertidos automáticamente a EPUB).\n'
          '• /Books/calibre_metadata.json es la fuente principal; los libros importados manualmente leen sus metadatos internos.',
      'helpSec2Title': '2. Búsqueda de metadatos (🔍)',
      'helpSec2Body':
          '• La lupa abre la búsqueda multicriterio Y sobre metadatos.\n'
          '• Un toque corto muestra los detalles; un toque largo abre el libro.\n'
          '• Cada fila incluye iconos de edición y eliminación (con confirmación).',
      'helpSec3Title': '3. Lectura, 2 vistas y pantalla completa',
      'helpSec3Body':
          '• «2 s» divide la pantalla en dos paneles independientes (N1 / N2).\n'
          '• «±» activa la pantalla completa (oculta la barra superior y la barra TTS).\n'
          '• El índice incluye miniaturas de 6 páginas y un historial con los últimos 10 saltos.',
      'helpSec4Title': '4. Selección de texto y unidades',
      'helpSec4Body':
          '• Al seleccionar texto aparece el menú blanco arriba y el panel negro abajo.\n'
          '• El botón central permite elegir: palabra, oración, párrafo o sección.\n'
          '• < y > reducen/aumentan la cantidad; << y >> desplazan la selección a izquierda o derecha.\n'
          '• El menú blanco permanece visible y actúa sobre la selección actualizada.',
      'helpSec5Title': '5. Lectura en voz alta (TTS) e inicio',
      'helpSec5Body':
          '• En pausa, el desplazamiento y el zoom son libres; Reanudar vuelve a la palabra pausada.\n'
          '• Stop borra el resaltado TTS y restaura la navegación normal.\n'
          '• Mantén pulsado el icono TTS o toca el icono amarillo para velocidad, voces y temporizador.\n'
          '• Si TTS estaba activo al salir, la app abre la biblioteca esperando tu elección.',
      'helpSec6Title': '6. Copia de seguridad e idioma',
      'helpSec6Body':
          '• En Ajustes (⚙️) puedes cambiar el idioma (Automático, Finés, Inglés, Alemán, Francés, Sueco, Español) y exportar/restaurar copias JSON.',
    },
  };
}
