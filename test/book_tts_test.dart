import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fepubreader/util/book_navigation_helper.dart';
import 'package:fepubreader/util/book_tts_service.dart';

void main() {
  group('BookTtsService tekstin esikäsittely puhetta varten', () {
    test('korvaa taulukot ilmoituksella taulukko ja tauoilla', () {
      const html = '''
        <p>Ennen taulukkoa tekstiä.</p>
        <table border="1">
          <tr><th>Otsikko 1</th><th>Otsikko 2</th></tr>
          <tr><td>Data 1</td><td>Data 2</td></tr>
        </table>
        <p>Taulukon jälkeinen teksti.</p>
      ''';

      final speechText = BookTtsService.prepareHtmlForSpeech(html);

      expect(speechText, contains('taulukko'));
      expect(speechText, isNot(contains('Otsikko 1')));
      expect(speechText, isNot(contains('Data 1')));
      expect(speechText, contains('Ennen taulukkoa'));
      expect(speechText, contains('Taulukon jälkeinen'));
    });

    test('korvaa kuvat ilmoituksella kuva ja tauoilla', () {
      const html = '''
        <p>Tässä on kappale.</p>
        <img src="images/kuva1.jpg" alt="Maisema" />
        <p>Jatkuu kuvan jälkeen.</p>
      ''';

      final speechText = BookTtsService.prepareHtmlForSpeech(html);

      expect(speechText, contains('kuva'));
      expect(speechText, isNot(contains('images/kuva1.jpg')));
      expect(speechText, contains('Tässä on kappale'));
      expect(speechText, contains('Jatkuu kuvan jälkeen'));
    });

    test('korjaa entiteetit ja merkit', () {
      const html = '<p>T&auml;m&auml; on testi &amp; esimerkki.</p>';
      final speechText = BookTtsService.prepareHtmlForSpeech(html);
      expect(speechText, contains('Tämä on testi & esimerkki'));
    });
  });

  group('BookTtsService tekstin pätkintä (chunking)', () {
    test('palauttaa tyhjän listan tyhjälle tekstille', () {
      final chunks = BookTtsService.splitTextIntoChunks('');
      expect(chunks, isEmpty);
    });

    test('palauttaa yhden osan lyhyelle tekstille', () {
      const text = 'Tämä on lyhyt lause.';
      final chunks = BookTtsService.splitTextIntoChunks(text, maxChunkLength: 100);
      expect(chunks.length, equals(1));
      expect(chunks[0].text, equals(text));
      expect(chunks[0].startOffset, equals(0));
      expect(chunks[0].endOffset, equals(text.length));
    });

    test('jakaa pitkän tekstin luonnollisiin lauserajoihin alle maksimipituuden', () {
      final sentence1 = 'Ensimmäinen lause on tässä. ';
      final sentence2 = 'Toinen lause jatkaa tarinaa. ';
      final sentence3 = 'Kolmas lause päättää kappaleen.';
      final longText = '$sentence1$sentence2$sentence3';

      final chunks = BookTtsService.splitTextIntoChunks(longText, maxChunkLength: 40);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.text.length, lessThanOrEqualTo(40));
      }
      expect(chunks.first.text, contains('Ensimmäinen lause'));
      expect(chunks.last.text, contains('Kolmas lause'));
    });
  });

  group('BookTtsService kielen tunnistus (language detection)', () {
    test('tunnistaa suomenkielisen tekstin', () {
      const fi = 'Tämä on suomenkielinen kirja, jossa kerrotaan tarinaa ja se on mielenkiintoinen.';
      expect(BookTtsService.detectTextLanguage(fi), equals('fi-FI'));
    });

    test('tunnistaa englanninkielisen tekstin', () {
      const en = 'This is an English book with a great story and it was very interesting to read.';
      expect(BookTtsService.detectTextLanguage(en), equals('en-US'));
    });

    test('tunnistaa ruotsinkielisen tekstin', () {
      const sv = 'Detta är en svensk bok som handlar om ett stort äventyr och det var spännande.';
      expect(BookTtsService.detectTextLanguage(sv), equals('sv-SE'));
    });

    test('tunnistaa saksankielisen tekstin', () {
      const de = 'Dies ist ein deutsches Buch mit einer wunderbaren Geschichte und das ist schön.';
      expect(BookTtsService.detectTextLanguage(de), equals('de-DE'));
    });

    test('tunnistaa ranskankielisen tekstin', () {
      const fr = 'Ceci est un livre en français avec une histoire magnifique et il est très beau.';
      expect(BookTtsService.detectTextLanguage(fr), equals('fr-FR'));
    });

    test('tunnistaa espanjankielisen tekstin', () {
      const es = 'Este es un libro en español con una historia maravillosa y es muy bueno para leer.';
      expect(BookTtsService.detectTextLanguage(es), equals('es-ES'));
    });

    test('tunnistaa italiankielisen tekstin', () {
      const it = 'Questo è un libro in italiano con una bellissima storia ed è molto interessante.';
      expect(BookTtsService.detectTextLanguage(it), equals('it-IT'));
    });
  });

  group('BookTtsService lauseen alun etsintä (pause -> jatka)', () {
    test('palauttaa pysäytyssanan lauseen alun keskeltä tekstiä', () {
      const text = 'Ensimmäinen lause päättyy tähän. Toinen lause alkaa tästä ja jatkuu pitkään. Kolmas lause.';
      final wordOffset = text.indexOf('jatkuu');
      final sentenceStart = BookTtsService.findSentenceOrWordStart(text, wordOffset);

      expect(text.substring(sentenceStart), startsWith('Toinen lause alkaa'));
    });

    test('palauttaa tekstin ensimmäisen lauseen alun, kun pysäytys on ensimmäisessä lauseessa', () {
      const text = 'Ensimmäinen lause on tässä kesken. Toinen lause.';
      final wordOffset = text.indexOf('kesken');
      final sentenceStart = BookTtsService.findSentenceOrWordStart(text, wordOffset);

      expect(sentenceStart, equals(0));
      expect(text.substring(sentenceStart), startsWith('Ensimmäinen lause'));
    });

    test('palauttaa pysäytyssanan alun, jos lauserajaa ei ole kohtuullisella etäisyydellä', () {
      final longListWithoutPeriods = List.generate(40, (i) => 'sana$i').join(' ');
      final targetWord = 'sana35';
      final wordOffset = longListWithoutPeriods.indexOf(targetWord);

      final result = BookTtsService.findSentenceOrWordStart(
        longListWithoutPeriods,
        wordOffset,
        maxEtsintaMatka: 30,
      );

      expect(result, equals(wordOffset));
      expect(longListWithoutPeriods.substring(result), startsWith('sana35'));
    });

    test('palauttaa suoraan pysäytyssanan alun, kun jatketaan pysäytyssanasta', () {
      const text = 'Ensimmäinen lause päättyy tähän. Toinen lause alkaa tästä ja jatkuu pitkään.';
      final wordOffset = text.indexOf('jatkuu');
      // Test both directly from the start of the word and from the middle of the word
      expect(
        text.substring(BookTtsService.findPausedWordStart(text, wordOffset)),
        startsWith('jatkuu pitkään.'),
      );
      expect(
        text.substring(BookTtsService.findPausedWordStart(text, wordOffset + 3)),
        startsWith('jatkuu pitkään.'),
      );
    });

    test('muotoilee puhenopeuden selkeästi', () {
      expect(BookTtsService.formatSpeechRate(0.5), equals('1.0x (100%)'));
      expect(BookTtsService.formatSpeechRate(0.75), equals('1.5x (150%)'));
      expect(BookTtsService.formatSpeechRate(0.25), equals('0.5x (50%)'));
    });

    test('laskee 3 sanaa taaksepäin ja 3 sanaa eteenpäin oikein', () {
      const text = 'Yksi kaksi kolme . \n neljä viisi kuusi seitsemän kahdeksan';
      final fiveOffset = text.indexOf('viisi');

      final backward = BookTtsService.computeWordJump(text, fiveOffset, -3);
      expect(backward, isNotNull);
      expect(backward!.word, equals('kaksi'));
      expect(text.substring(backward.start), startsWith('kaksi kolme'));

      final forward = BookTtsService.computeWordJump(text, fiveOffset, 3);
      expect(forward, isNotNull);
      expect(forward!.word, equals('kahdeksan'));
      expect(text.substring(forward.start), startsWith('kahdeksan'));
    });
  });

  group('BookTtsService offline-äänen valinta ja tyhjän HTML:n suodatus', () {
    test('poistaa head/style/script-lohkot ja palauttaa tyhjän pelkille tyhjille tageille', () {
      const cssOnlyHtml = '''
        <html>
          <head><title>Chapter 1</title><style>body { color: black; }</style></head>
          <body><div><p>   </p></div></body>
        </html>
      ''';
      expect(BookTtsService.prepareHtmlForSpeech(cssOnlyHtml), isEmpty);

      const englishHtml = '''
        <html>
          <head><style>.p { margin: 0; }</style></head>
          <body><p>Hello world, this is a test.</p></body>
        </html>
      ''';
      final cleaned = BookTtsService.prepareHtmlForSpeech(englishHtml);
      expect(cleaned, contains('Hello world, this is a test.'));
      expect(cleaned, isNot(contains('margin')));
    });

    test('korjaa rikkinäisen HTML:n (sulkemattomat tagit, > attribuutissa, sisäkkäiset taulukot, SVG-kuvat)', () {
      const brokenHtml = '''
        <p>Ensimmäinen <b><i>ristiin menevä</b></i> kappale ilman sulkua
        <p title="a > b">Toinen kappale &mdash; oikealla entiteetillä &rsquo;testi&rsquo;
        <table><tr><td>Ulompi<table><tr><td>Sisempi</td></tr></table></td></tr></table>
        <svg xmlns="http://www.w3.org/2000/svg"><image href="cover.jpg"/></svg>
        <p>Loppu.
      ''';

      final cleaned = BookTtsService.prepareHtmlForSpeech(brokenHtml);
      expect(cleaned, contains('Ensimmäinen ristiin menevä kappale ilman sulkua'));
      expect(cleaned, contains('Toinen kappale — oikealla entiteetillä ’testi’'));
      expect(cleaned, contains('taulukko'));
      expect(cleaned, isNot(contains('Ulompi')));
      expect(cleaned, isNot(contains('Sisempi')));
      expect(cleaned, contains('kuva'));
      expect(cleaned, contains('Loppu.'));
      expect(cleaned, isNot(contains('b">')));
    });

    test('valitsee paikallisen en-GB offline-äänen, kun en-US on verkkoääni tai asentamaton', () {
      final voices = [
        {
          'name': 'en-us-x-net',
          'locale': 'en-US',
          'network_required': '1',
          'features': 'networkTts',
        },
        {
          'name': 'en-us-x-missing',
          'locale': 'en-US',
          'network_required': '0',
          'features': 'notInstalled',
        },
        {
          'name': 'en-gb-x-local',
          'locale': 'en-GB',
          'network_required': '0',
          'features': 'embeddedTts',
        },
        {
          'name': 'fi-fi-x-local',
          'locale': 'fi-FI',
          'network_required': '0',
          'features': 'embeddedTts',
        },
      ];

      final selected = BookTtsService.selectBestLocalVoice(voices, 'en-US');
      expect(selected, isNotNull);
      expect(selected!['name'], equals('en-gb-x-local'));
      expect(selected['locale'], equals('en-GB'));
    });

    test('suosii täsmällistä en-US offline-ääntä kun sellainen on asennettuna', () {
      final voices = [
        {
          'name': 'en-gb-x-local',
          'locale': 'en-GB',
          'network_required': '0',
          'features': 'embeddedTts',
        },
        {
          'name': 'en-us-x-local',
          'locale': 'en-US',
          'network_required': '0',
          'features': 'embeddedTts',
        },
      ];

      final selected = BookTtsService.selectBestLocalVoice(voices, 'en-US');
      expect(selected, isNotNull);
      expect(selected!['name'], equals('en-us-x-local'));
    });

    test('onkoPaikallinenAaniAsennettu tunnistaa puuttuvan tai pelkän verkkoäänen', () {
      final voices = [
        {
          'name': 'de-de-x-net',
          'locale': 'de-DE',
          'network_required': '1',
          'features': 'networkTts',
        },
        {
          'name': 'fr-fr-x-missing',
          'locale': 'fr-FR',
          'network_required': '0',
          'features': 'notInstalled',
        },
        {
          'name': 'en-gb-x-local',
          'locale': 'en-GB',
          'network_required': '0',
          'features': 'embeddedTts',
        },
      ];

      expect(BookTtsService.isLocalVoiceInstalled(voices, 'en-US'), isTrue);
      expect(BookTtsService.isLocalVoiceInstalled(voices, 'de-DE'), isFalse);
      expect(BookTtsService.isLocalVoiceInstalled(voices, 'fr-FR'), isFalse);
      expect(BookTtsService.isLocalVoiceInstalled(voices, 'sv-SE'), isFalse);
    });

    test('laskeSanaSuhteesta palauttaa oikean sanan alusta, keskeltä ja lopusta', () {
      const text = 'Ensimmäinen toinen kolmas neljäs viides kuudes seitsemäs kahdeksas';

      final start = BookTtsService.findWordFromRatio(text, 0.0);
      expect(start, isNotNull);
      expect(start!.word, equals('Ensimmäinen'));

      final middle = BookTtsService.findWordFromRatio(text, 0.5);
      expect(middle, isNotNull);
      expect(middle!.start, greaterThan(10));
      expect(middle.start, lessThan(text.length - 10));

      final end = BookTtsService.findWordFromRatio(text, 1.0);
      expect(end, isNotNull);
      expect(end!.word, equals('kahdeksas'));

      expect(BookTtsService.findWordFromRatio('   ', 0.5), isNull);
    });

    test('tallennaTila tallentaa TTS-lukupaikan luotettavasti vaikka dispose kutsutaan heti perään', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      const bookPath = '/storage/emulated/0/Books/tts_exit_test.epub';
      const text = 'Ensimmäinen lause täällä. Toinen lause jatkuu tästä kohdasta eteenpäin.';
      final wordOffset = text.indexOf('Toinen');

      final tts = BookTtsService();
      tts.applyRestoredState(
        bookPath: bookPath,
        pageNumber: 7,
        teksti: text,
        offset: wordOffset,
        word: 'Toinen',
        wasPaused: true,
        lang: 'fi-FI',
      );

      // Simulate leaving the book: saveState() immediately followed by dispose()
      final saveFuture = tts.saveState();
      tts.dispose();
      await saveFuture;

      final restored = await BookTtsService.loadSavedState(bookPath);
      expect(restored, isNotNull);
      expect(restored!['active'], isTrue);
      expect(restored['paused'], isTrue);
      expect(restored['page'], equals(7));
      expect(restored['offset'], equals(wordOffset));
      expect(restored['word'], equals('Toinen'));
      expect((restored['progress'] as double), greaterThan(0.2));
    });

    test('tallennaTila erottelee playing-tilan (paused: false) ja asetaPalautettuTila ratkaisee sanan offsetista', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      const bookPath = '/storage/emulated/0/Books/tts_playing_resume_test.epub';
      const text = 'Alpha beta gamma delta epsilon zeta.';
      final wordOffset = text.indexOf('delta');

      final tts = BookTtsService();
      // Simulate active playing state without a precomputed word -> resolves "delta"
      final restored = tts.applyRestoredState(
        bookPath: bookPath,
        pageNumber: 3,
        teksti: text,
        offset: wordOffset,
        word: '',
        wasPaused: false,
        lang: 'en-US',
      );

      expect(restored, isNotNull);
      expect(restored!.word, equals('delta'));
      expect(restored.start, equals(wordOffset));
      expect(tts.state, equals(BookTtsState.playing));
      expect(tts.currentWord, equals('delta'));
      expect(tts.progressNotifier.value, greaterThan(0.4));

      final saveFuture = tts.saveState();
      tts.dispose();
      await saveFuture;

      final saved = await BookTtsService.loadSavedState(bookPath);
      expect(saved, isNotNull);
      expect(saved!['active'], isTrue);
      expect(saved['paused'], isFalse);
      expect(saved['page'], equals(3));
      expect(saved['offset'], equals(wordOffset));
      expect(saved['word'], equals('delta'));
      expect(saved['lang'], equals('en-US'));
    });

    test('kahden näkymän BookTtsService-instanssit jakavat FlutterTts-kanavan ja reitittävät speak.onProgress-sanakorostukset oikein', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      const channel = MethodChannel('flutter_tts');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        switch (call.method) {
          case 'getVoices':
            return [
              {
                'name': 'en-us-x-missing',
                'locale': 'en-US',
                'network_required': '0',
                'features': 'notInstalled',
              },
              {
                'name': 'en-us-x-voice1-local',
                'locale': 'en-US',
                'network_required': '0',
                'features': 'embeddedTts',
              },
            ];
          case 'awaitSpeakCompletion':
          case 'setSpeechRate':
          case 'setPitch':
          case 'setVolume':
          case 'setLanguage':
          case 'setVoice':
          case 'speak':
          case 'stop':
            return 1;
          default:
            return null;
        }
      });

      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });

      final List<String> view1Words = [];
      final List<String> view2Words = [];

      // Create two instances consecutively, just like EpubLukuruutu and PdfLukuruutu do
      final tts1 = BookTtsService(
        storageKeySuffix: '',
        onWordSpoken: (word, _, _) => view1Words.add(word),
      );
      final tts2 = BookTtsService(
        storageKeySuffix: 'view2',
        onWordSpoken: (word, _, _) => view2Words.add(word),
      );

      addTearDown(() {
        tts1.dispose();
        tts2.dispose();
      });

      const text1 = 'Hello world from view one.';
      await tts1.startOrResumeSpeech(
        teksti: text1,
        bookPath: '/storage/emulated/0/Books/test_en.epub',
        pageNumber: 1,
      );

      // Simulate speak.onStart and speak.onProgress word highlighting sent by Android
      Future<void> emitPlatformCall(String method, dynamic args) async {
        final ByteData encoded = const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, args),
        );
        await messenger.handlePlatformMessage('flutter_tts', encoded, (_) {});
      }

      await emitPlatformCall('speak.onStart', null);
      await emitPlatformCall('speak.onProgress', {
        'text': text1,
        'start': '6',
        'end': '11',
        'word': 'world',
      });
      await emitPlatformCall('speak.onProgress', {
        'text': text1,
        'start': '17',
        'end': '21',
        'word': 'view',
      });

      expect(tts1.currentWord, equals('view'));
      expect(view1Words, containsAllInOrder(['Hello', 'world', 'view']));
      expect(view2Words, isEmpty);

      // Start 2nd pane TTS -> 1st pane pauses and progress routes to 2nd pane
      const text2 = 'Second pane speaking now.';
      await tts2.startOrResumeSpeech(
        teksti: text2,
        bookPath: '/storage/emulated/0/Books/test_en.epub',
        pageNumber: 2,
      );
      // Simulate delayed speak.onCancel from Android after previous pane's stop() call:
      // it must NOT stop the newly started 2nd pane!
      await emitPlatformCall('speak.onCancel', null);
      expect(tts2.isPlaying, isTrue);

      await emitPlatformCall('speak.onStart', null);
      await emitPlatformCall('speak.onProgress', {
        'text': text2,
        'start': '12',
        'end': '20',
        'word': 'speaking',
      });

      expect(tts1.isPaused, isTrue);
      expect(tts1.currentPageNumber, equals(1));
      expect(tts1.currentWord, equals('view'));
      expect(tts2.isPlaying, isTrue);
      expect(tts2.currentPageNumber, equals(2));
      expect(tts2.currentWord, equals('speaking'));
      expect(view2Words, containsAllInOrder(['Second', 'speaking']));

      // Switch back to 1st pane speech (alternating): 2nd pane pauses
      // preserving its own page and word, and a delayed onCancel does not stop 1st pane
      await tts1.resume();
      await emitPlatformCall('speak.onCancel', null);
      expect(tts1.isPlaying, isTrue);
      expect(tts2.isPaused, isTrue);
      expect(tts2.currentPageNumber, equals(2));
      expect(tts2.currentWord, equals('speaking'));

      // Calling stop() on the paused 2nd pane does not interrupt the active 1st pane
      await tts2.stop();
      expect(tts2.state, equals(BookTtsState.idle));
      expect(tts1.isPlaying, isTrue);
    });

    test('valitseParasPaikallinenAani ohittaa asentamattoman en-US-äänen ja valitsee asennetun äänen tai suosikkiäänen', () {
      final voices = [
        {
          'name': 'en-us-x-notinstalled',
          'locale': 'en-US',
          'network_required': '0',
          'features': 'notInstalled',
        },
        {
          'name': 'en-us-x-voice1-local',
          'locale': 'en-US',
          'network_required': '0',
          'features': 'embeddedTts',
        },
        {
          'name': 'en-us-x-voice2-local',
          'locale': 'en-US',
          'network_required': '0',
          'features': 'embeddedTts',
        },
      ];

      expect(BookTtsService.isLocalVoiceInstalled(voices, 'en-US'), isTrue);
      final best = BookTtsService.selectBestLocalVoice(voices, 'en-US');
      expect(best?['name'], equals('en-us-x-voice1-local'));

      final preferred = BookTtsService.selectBestLocalVoice(
        voices,
        'en-US',
        preferredVoiceName: 'en-us-x-voice2-local',
      );
      expect(preferred?['name'], equals('en-us-x-voice2-local'));
    });

    test('stop() nollaa tilan heti, tallentaa lastStoppedPageNumber ja hylkää myöhäiset progress-tapahtumat', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      BookTtsService.clearVoiceCache();

      const channel = MethodChannel('flutter_tts');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getVoices':
            return [
              {'name': 'en-us-local', 'locale': 'en-US', 'network_required': '0'},
            ];
          case 'isLanguageAvailable':
          case 'isLanguageInstalled':
            return 1;
          case 'setLanguage':
          case 'setVoice':
          case 'setSpeechRate':
          case 'setPitch':
          case 'setVolume':
          case 'awaitSpeakCompletion':
          case 'stop':
          case 'speak':
            return 1;
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });

      final spoken = <String>[];
      final tts = BookTtsService(
        onWordSpoken: (w, _, _) => spoken.add(w),
      );
      addTearDown(tts.dispose);

      await tts.startOrResumeSpeech(
        teksti: 'Copyright notice all rights reserved.',
        bookPath: '/Books/test_stop.pdf',
        pageNumber: 4,
      );
      expect(tts.isPlaying, isTrue);
      expect(tts.currentPageNumber, equals(4));

      await tts.stop();
      expect(tts.state, equals(BookTtsState.idle));
      expect(tts.currentFullText, isEmpty);
      expect(tts.currentPageNumber, equals(0));
      expect(tts.lastStoppedPageNumber, equals(4));

      final countAfterStop = spoken.length;
      final ByteData encoded = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('speak.onProgress', {
          'text': 'Copyright notice all rights reserved.',
          'start': '10',
          'end': '16',
          'word': 'notice',
        }),
      );
      await messenger.handlePlatformMessage('flutter_tts', encoded, (_) {});

      // A late progress event must not restore the old word or state
      expect(tts.state, equals(BookTtsState.idle));
      expect(tts.currentWord, isEmpty);
      expect(spoken.length, equals(countAfterStop));
    });

    test('ratkaiseNakyvaPdfSivu valitsee seuraavan sivun (Introduction), kun käyttäjä pysäytti edellisellä (Copyright) ja vieritti seuraavan yläosan näkyviin', () {
      // 5 pages, each 1000 px tall with a 20 px gap:
      // Page 4 (Copyright): top=3060, bottom=4060
      // Page 5 (Introduction): top=4080, bottom=5080
      final pageBounds = [
        (top: 0.0, bottom: 1000.0),
        (top: 1020.0, bottom: 2020.0),
        (top: 2040.0, bottom: 3040.0),
        (top: 3060.0, bottom: 4060.0),
        (top: 4080.0, bottom: 5080.0),
      ];

      // 1. User stopped TTS on page 4 (Copyright) and scrolled down so that
      // the bottom of Copyright is visible at the top (70%) and the top of Introduction (28%) at the bottom:
      final pageAfterScroll = BookNavigationHelper.resolveVisiblePdfPage(
        viewportTop: 3360.0,
        viewportBottom: 4360.0, // viewport 1000 px: page 4 -> 700px, page 5 -> 280px (28%)
        pageBounds: pageBounds,
        fallbackSivu: 4,
        edellinenTtsSivu: 4,
      );
      expect(pageAfterScroll, equals(5));

      // 2. User stayed at the top of page 4 (only 8% of page 5 peeks at the bottom): stays on page 4
      final pageStayedAtTop = BookNavigationHelper.resolveVisiblePdfPage(
        viewportTop: 3060.0,
        viewportBottom: 4160.0, // page 4 -> 1000px, page 5 -> 80px (7.2%)
        pageBounds: pageBounds,
        fallbackSivu: 4,
        edellinenTtsSivu: 4,
      );
      expect(pageStayedAtTop, equals(4));

      // 3. Without previous TTS, when the top of page 4 scrolled off and 40% of page 5 is visible -> page 5
      final pageWithoutPrevTts = BookNavigationHelper.resolveVisiblePdfPage(
        viewportTop: 3480.0,
        viewportBottom: 4480.0, // page 4 -> 580px, page 5 -> 400px (40%)
        pageBounds: pageBounds,
        fallbackSivu: 4,
      );
      expect(pageWithoutPrevTts, equals(5));

      // 4. User scrolled back up to page 4 -> page 4
      final pageBackUp = BookNavigationHelper.resolveVisiblePdfPage(
        viewportTop: 3100.0,
        viewportBottom: 4100.0, // page 4 -> 960px, page 5 -> 20px
        pageBounds: pageBounds,
        fallbackSivu: 5,
        edellinenTtsSivu: 5,
      );
      expect(pageBackUp, equals(4));
    });

    test('valmistelePdfTekstiPuheeksi ei katkaise PDF-tekstiä HTML-tagien (<script>, <style>, List<T>) kohdalta', () {
      const pdfPage = '''Introduction
In Java we write List<String> and <bean id="app"> in Spring.
<script> or <style> examples in technical PDFs must not swallow the rest of the page!
Next paragraph continues normally.''';

      final prepared = BookTtsService.preparePdfTextForSpeech(pdfPage);
      expect(prepared, startsWith('Introduction'));
      expect(prepared, contains('List<String>'));
      expect(prepared, contains('Next paragraph continues normally.'));

      // "Introduction" offset starts at 0 and includes the rest of the page from there
      final offset = BookTtsService.findSelectedTextOffset(prepared, 'Introduction');
      expect(offset, equals(0));
      expect(prepared.substring(offset), contains('Next paragraph continues normally.'));
    });

    test('laskeSuurennettuTtsKeskitys ei vedä edellistä sivua näkyviin kun sana on uuden sivun ylälaidassa', () {
      // Page 5: top=4080, bottom=5080 (height 1000), viewportHeight=700 -> halfViewH=350
      // Word "Introduction" is near the top of page 5: wordCenterY=4120
      final res = BookNavigationHelper.computeZoomedTtsCentering(
        wordCenterX: 200,
        wordCenterY: 4120,
        currentCenterX: 200,
        currentCenterY: 4430,
        viewportWidth: 400,
        pageLeft: 0,
        pageRight: 400,
        viewportHeight: 700,
        pageTop: 4080,
        pageBottom: 5080,
      );

      // targetY clamps to at least 4080 + 350 = 4430 -> bottom of page 4 (Copyright) is not pulled back into view!
      expect(res.targetY, equals(4430.0));
      expect(res.shouldMove, isFalse);
    });

    testWidgets('avaaAanivalitsin listaa kielen äänet ja tallentaa käyttäjän valinnan', (tester) async {
      final mockVoices = [
        {'name': 'fi-fi-x-fia-local', 'locale': 'fi-FI', 'network_required': '0'},
        {'name': 'fi-fi-x-fib-network', 'locale': 'fi-FI', 'network_required': '1'},
      ];
      String? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await BookTtsService.openVoiceSelector(
                    ctx,
                    kieliKoodi: 'fi-FI',
                    kieliNimi: 'Suomi',
                    voicesOverride: mockVoices,
                  );
                },
                child: const Text('Avaa äänet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Avaa äänet'));
      await tester.pumpAndSettle();

      expect(find.text('Valitse ääni (Suomi)'), findsOneWidget);
      expect(find.text('Automaattinen (suosii offline-ääntä)'), findsOneWidget);
      expect(find.text('Ääni 1 (fi-FI)'), findsOneWidget);
      expect(find.text('Ääni 2 (fi-FI)'), findsOneWidget);

      await tester.tap(find.text('Ääni 2 (fi-FI)'));
      await tester.pumpAndSettle();

      expect(dialogResult, equals('fi-fi-x-fib-network'));
      expect(await BookTtsService.getPreferredVoice('fi-FI'), equals('fi-fi-x-fib-network'));
    });

    test('asetaPidetaankoNayttoPaalla tallentaa ja palauttaa näytönpitoasetuksen', () async {
      await BookTtsService.setKeepScreenOn(false);
      expect(BookTtsService.keepScreenOnNotifier.value, isFalse);

      await BookTtsService.setKeepScreenOn(true);
      expect(BookTtsService.keepScreenOnNotifier.value, isTrue);
    });
  });
}
