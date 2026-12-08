import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

      final puheTeksti = BookTtsService.valmisteleTekstiPuheeksi(html);

      expect(puheTeksti, contains('taulukko'));
      expect(puheTeksti, isNot(contains('Otsikko 1')));
      expect(puheTeksti, isNot(contains('Data 1')));
      expect(puheTeksti, contains('Ennen taulukkoa'));
      expect(puheTeksti, contains('Taulukon jälkeinen'));
    });

    test('korvaa kuvat ilmoituksella kuva ja tauoilla', () {
      const html = '''
        <p>Tässä on kappale.</p>
        <img src="images/kuva1.jpg" alt="Maisema" />
        <p>Jatkuu kuvan jälkeen.</p>
      ''';

      final puheTeksti = BookTtsService.valmisteleTekstiPuheeksi(html);

      expect(puheTeksti, contains('kuva'));
      expect(puheTeksti, isNot(contains('images/kuva1.jpg')));
      expect(puheTeksti, contains('Tässä on kappale'));
      expect(puheTeksti, contains('Jatkuu kuvan jälkeen'));
    });

    test('korjaa entiteetit ja merkit', () {
      const html = '<p>T&auml;m&auml; on testi &amp; esimerkki.</p>';
      final puheTeksti = BookTtsService.valmisteleTekstiPuheeksi(html);
      expect(puheTeksti, contains('Tämä on testi & esimerkki'));
    });
  });

  group('BookTtsService tekstin pätkintä (chunking)', () {
    test('palauttaa tyhjän listan tyhjälle tekstille', () {
      final chunks = BookTtsService.jaaTekstiOsiin('');
      expect(chunks, isEmpty);
    });

    test('palauttaa yhden osan lyhyelle tekstille', () {
      const teksti = 'Tämä on lyhyt lause.';
      final chunks = BookTtsService.jaaTekstiOsiin(teksti, maxChunkLength: 100);
      expect(chunks.length, equals(1));
      expect(chunks[0].text, equals(teksti));
      expect(chunks[0].startOffset, equals(0));
      expect(chunks[0].endOffset, equals(teksti.length));
    });

    test('jakaa pitkän tekstin luonnollisiin lauserajoihin alle maksimipituuden', () {
      final lause1 = 'Ensimmäinen lause on tässä. ';
      final lause2 = 'Toinen lause jatkaa tarinaa. ';
      final lause3 = 'Kolmas lause päättää kappaleen.';
      final pitkaTeksti = '$lause1$lause2$lause3';

      final chunks = BookTtsService.jaaTekstiOsiin(pitkaTeksti, maxChunkLength: 40);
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
      expect(BookTtsService.tunnistaTekstinKieli(fi), equals('fi-FI'));
    });

    test('tunnistaa englanninkielisen tekstin', () {
      const en = 'This is an English book with a great story and it was very interesting to read.';
      expect(BookTtsService.tunnistaTekstinKieli(en), equals('en-US'));
    });

    test('tunnistaa ruotsinkielisen tekstin', () {
      const sv = 'Detta är en svensk bok som handlar om ett stort äventyr och det var spännande.';
      expect(BookTtsService.tunnistaTekstinKieli(sv), equals('sv-SE'));
    });

    test('tunnistaa saksankielisen tekstin', () {
      const de = 'Dies ist ein deutsches Buch mit einer wunderbaren Geschichte und das ist schön.';
      expect(BookTtsService.tunnistaTekstinKieli(de), equals('de-DE'));
    });

    test('tunnistaa ranskankielisen tekstin', () {
      const fr = 'Ceci est un livre en français avec une histoire magnifique et il est très beau.';
      expect(BookTtsService.tunnistaTekstinKieli(fr), equals('fr-FR'));
    });

    test('tunnistaa espanjankielisen tekstin', () {
      const es = 'Este es un libro en español con una historia maravillosa y es muy bueno para leer.';
      expect(BookTtsService.tunnistaTekstinKieli(es), equals('es-ES'));
    });

    test('tunnistaa italiankielisen tekstin', () {
      const it = 'Questo è un libro in italiano con una bellissima storia ed è molto interessante.';
      expect(BookTtsService.tunnistaTekstinKieli(it), equals('it-IT'));
    });
  });

  group('BookTtsService lauseen alun etsintä (pause -> jatka)', () {
    test('palauttaa pysäytyssanan lauseen alun keskeltä tekstiä', () {
      const teksti = 'Ensimmäinen lause päättyy tähän. Toinen lause alkaa tästä ja jatkuu pitkään. Kolmas lause.';
      final sananOffset = teksti.indexOf('jatkuu');
      final lauseenAlku = BookTtsService.etsiLauseenTaiSananAlku(teksti, sananOffset);

      expect(teksti.substring(lauseenAlku), startsWith('Toinen lause alkaa'));
    });

    test('palauttaa tekstin ensimmäisen lauseen alun, kun pysäytys on ensimmäisessä lauseessa', () {
      const teksti = 'Ensimmäinen lause on tässä kesken. Toinen lause.';
      final sananOffset = teksti.indexOf('kesken');
      final lauseenAlku = BookTtsService.etsiLauseenTaiSananAlku(teksti, sananOffset);

      expect(lauseenAlku, equals(0));
      expect(teksti.substring(lauseenAlku), startsWith('Ensimmäinen lause'));
    });

    test('palauttaa pysäytyssanan alun, jos lauserajaa ei ole kohtuullisella etäisyydellä', () {
      final pitkaListaIlmanPisteita = List.generate(40, (i) => 'sana$i').join(' ');
      final kohdeSana = 'sana35';
      final sananOffset = pitkaListaIlmanPisteita.indexOf(kohdeSana);

      final tulos = BookTtsService.etsiLauseenTaiSananAlku(
        pitkaListaIlmanPisteita,
        sananOffset,
        maxEtsintaMatka: 30,
      );

      expect(tulos, equals(sananOffset));
      expect(pitkaListaIlmanPisteita.substring(tulos), startsWith('sana35'));
    });

    test('palauttaa suoraan pysäytyssanan alun, kun jatketaan pysäytyssanasta', () {
      const teksti = 'Ensimmäinen lause päättyy tähän. Toinen lause alkaa tästä ja jatkuu pitkään.';
      final sananOffset = teksti.indexOf('jatkuu');
      // Testataan sekä suoraan sanan alusta että sanan keskeltä
      expect(
        teksti.substring(BookTtsService.etsiPysaytyssananAlku(teksti, sananOffset)),
        startsWith('jatkuu pitkään.'),
      );
      expect(
        teksti.substring(BookTtsService.etsiPysaytyssananAlku(teksti, sananOffset + 3)),
        startsWith('jatkuu pitkään.'),
      );
    });

    test('muotoilee puhenopeuden selkeästi', () {
      expect(BookTtsService.muotoilePuhenopeus(0.5), equals('1.0x (100%)'));
      expect(BookTtsService.muotoilePuhenopeus(0.75), equals('1.5x (150%)'));
      expect(BookTtsService.muotoilePuhenopeus(0.25), equals('0.5x (50%)'));
    });

    test('laskee 3 sanaa taaksepäin ja 3 sanaa eteenpäin oikein', () {
      const teksti = 'Yksi kaksi kolme . \n neljä viisi kuusi seitsemän kahdeksan';
      final viisiOffset = teksti.indexOf('viisi');

      final taaksepain = BookTtsService.laskeSanaSiirtyma(teksti, viisiOffset, -3);
      expect(taaksepain, isNotNull);
      expect(taaksepain!.word, equals('kaksi'));
      expect(teksti.substring(taaksepain.start), startsWith('kaksi kolme'));

      final eteenpain = BookTtsService.laskeSanaSiirtyma(teksti, viisiOffset, 3);
      expect(eteenpain, isNotNull);
      expect(eteenpain!.word, equals('kahdeksan'));
      expect(teksti.substring(eteenpain.start), startsWith('kahdeksan'));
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
      expect(BookTtsService.valmisteleTekstiPuheeksi(cssOnlyHtml), isEmpty);

      const englishHtml = '''
        <html>
          <head><style>.p { margin: 0; }</style></head>
          <body><p>Hello world, this is a test.</p></body>
        </html>
      ''';
      final cleaned = BookTtsService.valmisteleTekstiPuheeksi(englishHtml);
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

      final cleaned = BookTtsService.valmisteleTekstiPuheeksi(brokenHtml);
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

      final valittu = BookTtsService.valitseParasPaikallinenAani(voices, 'en-US');
      expect(valittu, isNotNull);
      expect(valittu!['name'], equals('en-gb-x-local'));
      expect(valittu['locale'], equals('en-GB'));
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

      final valittu = BookTtsService.valitseParasPaikallinenAani(voices, 'en-US');
      expect(valittu, isNotNull);
      expect(valittu!['name'], equals('en-us-x-local'));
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

      expect(BookTtsService.onkoPaikallinenAaniAsennettu(voices, 'en-US'), isTrue);
      expect(BookTtsService.onkoPaikallinenAaniAsennettu(voices, 'de-DE'), isFalse);
      expect(BookTtsService.onkoPaikallinenAaniAsennettu(voices, 'fr-FR'), isFalse);
      expect(BookTtsService.onkoPaikallinenAaniAsennettu(voices, 'sv-SE'), isFalse);
    });

    test('laskeSanaSuhteesta palauttaa oikean sanan alusta, keskeltä ja lopusta', () {
      const teksti = 'Ensimmäinen toinen kolmas neljäs viides kuudes seitsemäs kahdeksas';

      final alku = BookTtsService.laskeSanaSuhteesta(teksti, 0.0);
      expect(alku, isNotNull);
      expect(alku!.word, equals('Ensimmäinen'));

      final keski = BookTtsService.laskeSanaSuhteesta(teksti, 0.5);
      expect(keski, isNotNull);
      expect(keski!.start, greaterThan(10));
      expect(keski.start, lessThan(teksti.length - 10));

      final loppu = BookTtsService.laskeSanaSuhteesta(teksti, 1.0);
      expect(loppu, isNotNull);
      expect(loppu!.word, equals('kahdeksas'));

      expect(BookTtsService.laskeSanaSuhteesta('   ', 0.5), isNull);
    });

    test('tallennaTila tallentaa TTS-lukupaikan luotettavasti vaikka dispose kutsutaan heti perään', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      const bookPath = '/storage/emulated/0/Books/tts_exit_test.epub';
      const teksti = 'Ensimmäinen lause täällä. Toinen lause jatkuu tästä kohdasta eteenpäin.';
      final wordOffset = teksti.indexOf('Toinen');

      final tts = BookTtsService();
      tts.asetaPalautettuTila(
        bookPath: bookPath,
        pageNumber: 7,
        teksti: teksti,
        offset: wordOffset,
        word: 'Toinen',
        wasPaused: true,
        lang: 'fi-FI',
      );

      // Simuloidaan kirjasta poistumista: tallennaTila() ja heti perään dispose()
      final saveFuture = tts.tallennaTila();
      tts.dispose();
      await saveFuture;

      final palautettu = await BookTtsService.haeTallennettuTila(bookPath);
      expect(palautettu, isNotNull);
      expect(palautettu!['active'], isTrue);
      expect(palautettu['paused'], isTrue);
      expect(palautettu['page'], equals(7));
      expect(palautettu['offset'], equals(wordOffset));
      expect(palautettu['word'], equals('Toinen'));
      expect((palautettu['progress'] as double), greaterThan(0.2));
    });

    test('tallennaTila erottelee playing-tilan (paused: false) ja asetaPalautettuTila ratkaisee sanan offsetista', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      const bookPath = '/storage/emulated/0/Books/tts_playing_resume_test.epub';
      const teksti = 'Alpha beta gamma delta epsilon zeta.';
      final wordOffset = teksti.indexOf('delta');

      final tts = BookTtsService();
      // Simuloidaan aktiivista playing-tilaa ilman valmista sanaa -> ratkaisee sanan "delta"
      final restored = tts.asetaPalautettuTila(
        bookPath: bookPath,
        pageNumber: 3,
        teksti: teksti,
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

      final saveFuture = tts.tallennaTila();
      tts.dispose();
      await saveFuture;

      final palautettu = await BookTtsService.haeTallennettuTila(bookPath);
      expect(palautettu, isNotNull);
      expect(palautettu!['active'], isTrue);
      expect(palautettu['paused'], isFalse);
      expect(palautettu['page'], equals(3));
      expect(palautettu['offset'], equals(wordOffset));
      expect(palautettu['word'], equals('delta'));
      expect(palautettu['lang'], equals('en-US'));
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

      // Luodaan kaksi instanssia peräkkäin täsmälleen kuten EpubLukuruutu ja PdfLukuruutu tekevät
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
      await tts1.aloitaTaiJatkaPuhetta(
        teksti: text1,
        bookPath: '/storage/emulated/0/Books/test_en.epub',
        pageNumber: 1,
      );

      // Simuloidaan Androidin lähettämä speak.onStart ja speak.onProgress -sanakorostus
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

      // Käynnistetään 2. näkymän TTS -> 1. näkymä menee tauolle ja progress reitittyy 2. näkymälle
      const text2 = 'Second pane speaking now.';
      await tts2.aloitaTaiJatkaPuhetta(
        teksti: text2,
        bookPath: '/storage/emulated/0/Books/test_en.epub',
        pageNumber: 2,
      );
      // Simuloidaan Androidin viiveellä saapuva speak.onCancel edellisen näkymän stop()-kutsusta:
      // se EI saa pysäyttää uutta käynnistyvää 2. näkymää!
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

      // Palataan takaisin 1. näkymän puheeseen (vuorotellen): 2. näkymä menee tauolle
      // säilyttäen oman sivunsa ja sanansa, eikä viivästynyt onCancel pysäytä 1. näkymää
      await tts1.resume();
      await emitPlatformCall('speak.onCancel', null);
      expect(tts1.isPlaying, isTrue);
      expect(tts2.isPaused, isTrue);
      expect(tts2.currentPageNumber, equals(2));
      expect(tts2.currentWord, equals('speaking'));

      // Tauolla olevan 2. näkymän stop() ei katkaise aktiivisen 1. näkymän puhetta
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

      expect(BookTtsService.onkoPaikallinenAaniAsennettu(voices, 'en-US'), isTrue);
      final paras = BookTtsService.valitseParasPaikallinenAani(voices, 'en-US');
      expect(paras?['name'], equals('en-us-x-voice1-local'));

      final suosikki = BookTtsService.valitseParasPaikallinenAani(
        voices,
        'en-US',
        preferredVoiceName: 'en-us-x-voice2-local',
      );
      expect(suosikki?['name'], equals('en-us-x-voice2-local'));
    });
  });
}
