import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Language service for the application UI and Help guide.
/// Supports automatic system language detection (`auto`) and languages:
/// Finnish (`fi`), English (`en`), German (`de`), French (`fr`), Swedish (`sv`), and Spanish (`es`).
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

  /// User-selected language code: `'auto'` or one of [supportedLanguages].
  static final ValueNotifier<String> selectedCodeNotifier =
      ValueNotifier<String>('auto');

  /// Actual active language code (`fi`, `en`, `de`, `fr`, `sv`, or `es`).
  static final ValueNotifier<String> effectiveLangNotifier =
      ValueNotifier<String>(resolveSystemLanguage());

  /// Reactive Locale used by MaterialApp.
  static final ValueNotifier<Locale> localeNotifier =
      ValueNotifier<Locale>(Locale(effectiveLangNotifier.value));

  static String get selectedCode => selectedCodeNotifier.value;
  static String get lang => effectiveLangNotifier.value;

  /// Resolves the device/system language from the supported languages.
  static String resolveSystemLanguage([Locale? systemLocale]) {
    final code = (systemLocale ?? PlatformDispatcher.instance.locale)
        .languageCode
        .toLowerCase();
    if (supportedLanguages.contains(code)) {
      return code;
    }
    return 'en';
  }

  /// Initializes the language selection from `SharedPreferences` at app startup.
  static Future<void> initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey) ?? 'auto';
      _applyCode(saved);
    } catch (_) {
      _applyCode('auto');
    }
  }

  /// Sets the user-selected language (`'auto'` or a supported language code)
  /// and immediately updates the entire UI and help guide.
  static Future<void> setLanguage(String code) async {
    _applyCode(code);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, selectedCodeNotifier.value);
    } catch (_) {}
  }

  static void _applyCode(String rawCode) {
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

  /// Returns the localized text for the given key and language code.
  static String t(String key, [String? overrideLang]) {
    final l = overrideLang ?? effectiveLangNotifier.value;
    final table = _translations[l] ?? _translations['en']!;
    return table[key] ?? _translations['fi']![key] ?? key;
  }

  /// Returns the display name for a language selector option.
  static String menuLanguageName(String code, [String? overrideLang]) {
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
      'searchPageTitle': 'Hae',
      'exportReadBooksTooltip': 'Päivitä luettujen kirjojen tiedot (/Books/read_books.json)',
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
      'helpSec1Title': '1. Kirjahylly, kokoelmat ja tuonti',
      'helpSec1Body':
          '• Napauta kirjaa lukeaksesi, pidä pohjassa tai paina kynää muokataksesi tietoja tai liittääksesi kokoelmaan.\n'
          '• Kapealla pystynäytöllä yläpalkissa on 2 riviä kokoelmavalintaa ja kokoelmien hallintasivua varten (monivalintapoisto kokoelmasta poistaa vain merkinnän).\n'
          '• Tuo kirjoja (+) yksittäin tai kansiosta alikansioineen: .pdf, .epub, .mobi ja .prc. Tuonti estää sekä tiedostonimi- että nimikeduplikaatit.\n'
          '• /Books/calibre_metadata.json toimii ensisijaisena metatietolähteenä; käsin tuodut kirjat lukevat omat sisäiset metatietonsa. Ikoneissa on pitkällä painalluksella tooltip-otsakkeet.',
      'helpSec2Title': '2. Haku, duplikaatit ja synkronointi (🔍)',
      'helpSec2Body':
          '• Suurennuslasista avautuu "Hae"-sivu (moniehdollinen AND-metatietohaku).\n'
          '• "Hae duplikaatteja" listaa samannimiset kirjat; poistetut kirjat säilyvät Poistetut kirjat -listalla ja /Books/user_deleted_books.json-tiedostossa (pysyvä poisto poistaa myös sieltä).\n'
          '• Päivitysikoni kirjoittaa lukutiedot /Books/read_books.json-tiedostoon (myös poistuttaessa), ja uudemmat lukukohdat tuodaan käynnistyksessä.\n'
          '• Lyhyt painallus tulosrivillä näyttää metatiedot, pitkä painallus avaa kirjan; rivillä ovat myös muokkaus- ja poistoikonit.',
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
          '• Alavalikon X sulkee vain mustan paneelin maalausta poistamatta; uudelleen maalaus tai valinnan muutos avaa sen takaisin. Valkoinen ylävalikko pysyy näkyvissä.',
      'helpSec5Title': '5. Ääneenluku (TTS) ja käynnistys',
      'helpSec5Body':
          '• Tiivistetyssä TTS-palkissa on kohdistusikoni, jolla näkymä vieritetään puhuttuun sanaan estämättä muuta selailua.\n'
          '• Tauolla vieritys, zoomaus ja selailu ovat vapaita; "Jatka puhetta" palaa tauotuskohdalle säilyttäen zoomaustason. Stop poistaa maalauksen.\n'
          '• Suurennetun rivin seuranta säilyy myös zoomausta muutettaessa kesken TTS:n.\n'
          '• Pidä TTS-ikonia pohjassa tai paina keltaista ikonia avataksesi nopeuden, äänet ja uniajastimen. Jos TTS oli päällä poistuttaessa, käynnistys avautuu kirjahyllyyn.',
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
      'searchPageTitle': 'Search',
      'exportReadBooksTooltip': 'Update read books data (/Books/read_books.json)',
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
      'helpSec1Title': '1. Bookshelf, Collections & Import',
      'helpSec1Body':
          '• Tap a book to read; long-press or tap the pencil icon to edit metadata or add it to a collection.\n'
          '• On narrow portrait screens, the AppBar uses 2 rows for the collection selector and Collections page (multi-select removal only removes membership).\n'
          '• Import (+) files or folders recursively: .pdf, .epub, .mobi, and .prc. Import checks both filename and metadata-title duplicates.\n'
          '• /Books/calibre_metadata.json is the primary metadata source; manually imported books read embedded metadata. Long-press icons for tooltips.',
      'helpSec2Title': '2. Search, Duplicates & Sync (🔍)',
      'helpSec2Body':
          '• Tap the magnifying glass to open "Search" (multi-criteria AND metadata search).\n'
          '• "Find duplicates" lists same-title books; deleted entries persist in Deleted Books and /Books/user_deleted_books.json (permanent delete removes from both).\n'
          '• The sync icon writes reading progress to /Books/read_books.json (also on exit), and newer positions are imported at startup.\n'
          '• Short-tap a row to expand metadata; long-press to open the book; inline edit and delete icons are on every row.',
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
          '• Tapping X hides only the black panel without clearing your highlight; re-selecting or adjusting re-opens it. The white menu stays visible.',
      'helpSec5Title': '5. Text-to-Speech (TTS) & Startup',
      'helpSec5Body':
          '• The compact TTS bar includes a locate-word icon to jump to the spoken word without blocking free browsing.\n'
          '• While paused, scrolling and zooming are free; Resume returns to the paused word preserving your zoom level. Stop clears the highlight.\n'
          '• Zooming during active TTS keeps horizontal line tracking active.\n'
          '• Long-press the TTS icon or tap the yellow Settings icon for speed, voices, and sleep timer. If TTS was active on exit, startup opens the bookshelf.',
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
      'searchPageTitle': 'Suche',
      'exportReadBooksTooltip': 'Lesedaten aktualisieren (/Books/read_books.json)',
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
      'helpSec1Title': '1. Bücherregal, Sammlungen & Import',
      'helpSec1Body':
          '• Tippen Sie zum Lesen auf ein Buch; langes Drücken oder der Stift öffnet Metadaten und Sammlungszuordnung.\n'
          '• Auf schmalen Hochformatbildschirmen zeigt die AppBar 2 Zeilen für Sammlungen (Mehrfachlöschen entfernt nur die Zugehörigkeit).\n'
          '• Import (+): Dateien oder ganze Ordner (.pdf, .epub, .mobi, .prc) mit Dateinamen- und Titel-Duplikatprüfung.\n'
          '• /Books/calibre_metadata.json ist die primäre Metadatenquelle; manuelle Importe lesen eingebettete Daten. Symbole zeigen Tooltips bei langem Druck.',
      'helpSec2Title': '2. Suche, Duplikate & Sync (🔍)',
      'helpSec2Body':
          '• Die Lupe öffnet „Suche“ (mehrstufige UND-Metadatensuche).\n'
          '• „Duplikate suchen“ listet gleichnamige Bücher; gelöschte Einträge bleiben unter Gelöschte Bücher und in /Books/user_deleted_books.json erhalten.\n'
          '• Das Sync-Symbol exportiert Lesestände nach /Books/read_books.json (auch beim Beenden); neuere Stände werden beim Start importiert.\n'
          '• Kurzes Tippen zeigt Details; langes Drücken öffnet das Buch; Bearbeiten- und Löschen-Symbole sind in jeder Zeile.',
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
          '• X blendet nur das schwarze Panel aus, ohne die Markierung zu löschen; erneutes Markieren oder Anpassen öffnet es wieder.',
      'helpSec5Title': '5. Sprachausgabe (TTS) & Start',
      'helpSec5Body':
          '• Die kompakte TTS-Leiste enthält ein Positionssymbol zum Springen zum gesprochenen Wort, ohne das Blättern zu sperren.\n'
          '• Im Pause-Modus sind Scrollen und Zoomen frei; Fortsetzen behält Ihre Zoomstufe bei. Stopp entfernt die Hervorhebung.\n'
          '• Beim Zoomen während TTS bleibt die horizontale Zeilenverfolgung aktiv.\n'
          '• Langes Drücken auf das TTS-Symbol oder das gelbe Zahnrad öffnet Geschwindigkeit, Stimmen und Sleep-Timer.',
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
      'exportReadBooksTooltip': 'Mettre à jour les lectures (/Books/read_books.json)',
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
      'helpSec1Title': '1. Bibliothèque, collections et import',
      'helpSec1Body':
          '• Touchez un livre pour lire ; un appui long ou le crayon permet d’éditer ses métadonnées et de l’ajouter à une collection.\n'
          '• Sur écran étroit, la barre supérieure passe sur 2 lignes pour les collections (la suppression multiple retire uniquement l’appartenance).\n'
          '• Importer (+) : fichiers ou dossiers (.pdf, .epub, .mobi, .prc) avec contrôle des doublons de nom et de titre.\n'
          '• /Books/calibre_metadata.json est la source principale ; un appui long sur les icônes affiche une infobulle.',
      'helpSec2Title': '2. Recherche, doublons et sync (🔍)',
      'helpSec2Body':
          '• La loupe ouvre « Rechercher » (recherche multicritère ET sur les métadonnées).\n'
          '• La recherche de doublons liste les titres identiques ; les suppressions sont conservées dans Livres supprimés et /Books/user_deleted_books.json.\n'
          '• L’icône de sync exporte la progression vers /Books/read_books.json (aussi à la fermeture) et importe les positions plus récentes au démarrage.\n'
          '• Appui court : détails ; appui long : ouvrir le livre ; icônes modifier et supprimer sur chaque ligne.',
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
          '• Le bouton X masque uniquement le panneau noir sans effacer la sélection ; resélectionner ou ajuster le rouvre.',
      'helpSec5Title': '5. Synthèse vocale (TTS) et démarrage',
      'helpSec5Body':
          '• La barre TTS compacte inclut une icône de localisation pour revenir au mot lu sans bloquer la navigation.\n'
          '• En pause, le défilement et le zoom restent libres ; Reprendre conserve votre niveau de zoom. Stop efface la surbrillance.\n'
          '• Le zoom pendant le TTS maintient le suivi horizontal de la ligne.\n'
          '• Un appui long sur l’icône TTS ou l’icône jaune ouvre vitesse, voix et minuterie.',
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
      'searchPageTitle': 'Sök',
      'exportReadBooksTooltip': 'Uppdatera läsdata (/Books/read_books.json)',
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
      'helpSec1Title': '1. Bokhylla, samlingar och import',
      'helpSec1Body':
          '• Tryck på en bok för att läsa; håll inne eller tryck på pennan för att redigera metadata och lägga till i samling.\n'
          '• På smala stående skärmar använder verktygsfältet 2 rader för samlingar (flerborttagning tar bara bort tillhörigheten).\n'
          '• Importera (+) filer eller mappar (.pdf, .epub, .mobi, .prc) med dubblettkontroll på både filnamn och titel.\n'
          '• /Books/calibre_metadata.json är primär källa; håll inne ikoner för hjälptexter.',
      'helpSec2Title': '2. Sök, dubbletter och synk (🔍)',
      'helpSec2Body':
          '• Förstoringsglaset öppnar "Sök" (OCH-sökning med flera villkor).\n'
          '• Dubblettsökningen listar böcker med samma titel; borttagna sparas i Borttagna böcker och /Books/user_deleted_books.json.\n'
          '• Synkikonen skriver läsdata till /Books/read_books.json (även vid avslut); nyare positioner importeras vid start.\n'
          '• Kort tryck visar metadata; långt tryck öppnar boken; redigera- och ta bort-ikoner finns på varje rad.',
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
          '• X döljer bara den svarta panelen utan att rensa markeringen; ny markering eller justering öppnar den igen.',
      'helpSec5Title': '5. Uppläsning (TTS) och start',
      'helpSec5Body':
          '• Den kompakta TTS-panelen har en ikon för att hoppa till det upplästa ordet utan att låsa bläddring.\n'
          '• I pausläge är skrollning och zoomning fria; Fortsätt behåller din zoomnivå. Stopp rensar markeringen.\n'
          '• Zoomning under aktiv TTS behåller horisontell radföljning.\n'
          '• Håll inne TTS-ikonen eller tryck på den gula ikonen för hastighet, röster och sovtimer.',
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
      'searchPageTitle': 'Buscar',
      'exportReadBooksTooltip': 'Actualizar datos de lectura (/Books/read_books.json)',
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
      'helpSec1Title': '1. Biblioteca, colecciones e importación',
      'helpSec1Body':
          '• Toca un libro para leer; mantén pulsado o toca el lápiz para editar metadatos y añadirlo a una colección.\n'
          '• En pantallas estrechas verticales, la barra usa 2 filas para las colecciones (la eliminación múltiple solo quita la pertenencia).\n'
          '• Importar (+): archivos o carpetas (.pdf, .epub, .mobi, .prc) con control de duplicados por nombre y título.\n'
          '• /Books/calibre_metadata.json es la fuente principal; mantén pulsados los iconos para ver descripciones.',
      'helpSec2Title': '2. Búsqueda, duplicados y sync (🔍)',
      'helpSec2Body':
          '• La lupa abre «Buscar» (búsqueda multicriterio Y sobre metadatos).\n'
          '• «Buscar duplicados» lista libros con el mismo título; los eliminados se conservan en Libros eliminados y /Books/user_deleted_books.json.\n'
          '• El icono de sync exporta el progreso a /Books/read_books.json (también al salir); las posiciones más recientes se importan al iniciar.\n'
          '• Toque corto: detalles; toque largo: abrir libro; iconos de editar y eliminar en cada fila.',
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
          '• La X oculta solo el panel negro sin borrar el resaltado; volver a seleccionar o ajustar lo reabre.',
      'helpSec5Title': '5. Lectura en voz alta (TTS) e inicio',
      'helpSec5Body':
          '• La barra TTS compacta incluye un icono para ir a la palabra leída sin bloquear la navegación.\n'
          '• En pausa, el desplazamiento y el zoom son libres; Reanudar conserva tu nivel de zoom. Stop borra el resaltado.\n'
          '• Al hacer zoom durante TTS se mantiene el seguimiento horizontal de la línea.\n'
          '• Mantén pulsado el icono TTS o toca el icono amarillo para velocidad, voces y temporizador.',
      'helpSec6Title': '6. Copia de seguridad e idioma',
      'helpSec6Body':
          '• En Ajustes (⚙️) puedes cambiar el idioma (Automático, Finés, Inglés, Alemán, Francés, Sueco, Español) y exportar/restaurar copias JSON.',
    },
  };
}
