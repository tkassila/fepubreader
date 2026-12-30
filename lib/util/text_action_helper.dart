import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'voice_service.dart';

class AiLanguage {
  final String code;
  final String flag;
  final String name;
  final String country;

  const AiLanguage({
    required this.code,
    required this.flag,
    required this.name,
    required this.country,
  });
}

const List<AiLanguage> kTuetutKielet = [
  AiLanguage(code: 'fi', flag: '🇫🇮', name: 'Suomi', country: 'Suomi'),
  AiLanguage(code: 'en', flag: '🇬🇧', name: 'Englanti', country: 'Iso-Britannia / USA'),
  AiLanguage(code: 'sv', flag: '🇸🇪', name: 'Ruotsi', country: 'Ruotsi'),
  AiLanguage(code: 'de', flag: '🇩🇪', name: 'Saksa', country: 'Saksa / Itävalta'),
  AiLanguage(code: 'fr', flag: '🇫🇷', name: 'Ranska', country: 'Ranska'),
  AiLanguage(code: 'es', flag: '🇪🇸', name: 'Espanja', country: 'Espanja / Latinalainen Amerikka'),
  AiLanguage(code: 'it', flag: '🇮🇹', name: 'Italia', country: 'Italia'),
  AiLanguage(code: 'no', flag: '🇳🇴', name: 'Norja', country: 'Norja'),
  AiLanguage(code: 'da', flag: '🇩🇰', name: 'Tanska', country: 'Tanska'),
  AiLanguage(code: 'et', flag: '🇪🇪', name: 'Viro', country: 'Viro'),
  AiLanguage(code: 'is', flag: '🇮🇸', name: 'Islanti', country: 'Islanti'),
  AiLanguage(code: 'nl', flag: '🇳🇱', name: 'Hollanti', country: 'Alankomaat'),
  AiLanguage(code: 'pl', flag: '🇵🇱', name: 'Puola', country: 'Puola'),
  AiLanguage(code: 'uk', flag: '🇺🇦', name: 'Ukraina', country: 'Ukraina'),
  AiLanguage(code: 'el', flag: '🇬🇷', name: 'Kreikka', country: 'Kreikka'),
  AiLanguage(code: 'pt', flag: '🇵🇹', name: 'Portugali', country: 'Portugali / Brasilia'),
  AiLanguage(code: 'ja', flag: '🇯🇵', name: 'Japani', country: 'Japani'),
  AiLanguage(code: 'zh', flag: '🇨🇳', name: 'Kiina', country: 'Kiina'),
  AiLanguage(code: 'ko', flag: '🇰🇷', name: 'Korea', country: 'Etelä-Korea'),
  AiLanguage(code: 'ru', flag: '🇷🇺', name: 'Venäjä', country: 'Venäjä'),
  AiLanguage(code: 'ar', flag: '🇸🇦', name: 'Arabia', country: 'Saudi-Arabia / Lähi-itä'),
  AiLanguage(code: 'la', flag: '🏛️', name: 'Latina', country: 'Antiikin Rooma / Vatikaani'),
];

class TextActionHelper {
  static const MethodChannel _textActionsChannel =
      MethodChannel('com.metait.fepubreader/text_actions');

  /// Opens Google Translate with the selected text ready to translate.
  /// On Android, sends the text directly to the Google Translate app
  /// (`ACTION_PROCESS_TEXT` / `ACTION_SEND`), because the web link `?text=` parameter
  /// is dropped when opened via Android App Links. On other platforms or when the app
  /// is not installed, opens the Google Translate website.
  static Future<void> openGoogleTranslate(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    if (Platform.isAndroid) {
      try {
        final bool? opened = await _textActionsChannel.invokeMethod<bool>(
          'openTranslator',
          {'text': clean},
        );
        if (opened == true) return;
      } catch (_) {}
    }

    final uri = Uri.parse(
      'https://translate.google.com/?sl=auto&tl=fi&text=${Uri.encodeComponent(clean)}&op=translate',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Copies the selected text to the clipboard and shows a notification
  static Future<void> copyToClipboard(BuildContext context, String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: clean));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Valittu teksti kopioitu leikepöydälle'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  /// Opens a web search with the selected text in the browser (Google)
  static Future<void> openWebSearch(BuildContext context, String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    final uri = Uri.parse('https://www.google.com/search?q=${Uri.encodeComponent(clean)}');
    try {
      final success = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!success && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Verkkohakua ei voitu avata selaimessa')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Virhe haussa: $e')),
        );
      }
    }
  }

  /// Opens the AI search sheet (in-app Gemini + Perplexity / Google AI links)
  static void openAiSearch(BuildContext context, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AiSearchSheet(valittuTeksti: clean),
    );
  }

  /// Opens quick translation (Google Translate) or dictionary (Wiktionary) for the selected word/sentence
  static Future<void> openTranslateOrDictionary(BuildContext context, String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    final bool yksittainenSana = !clean.contains(RegExp(r'\s+'));

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.translate, color: Colors.indigo),
                  const SizedBox(width: 8),
                  const Text(
                    'Käännös ja sanakirja',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    tooltip: 'Sulje',
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              Text(
                '"$clean"',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontStyle: FontStyle.italic, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 12),
              ListTile(
                dense: true,
                leading: const Icon(Icons.g_translate, color: Colors.blue),
                title: const Text('Käännä suomeksi (Google Kääntäjä)'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await openGoogleTranslate(clean);
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.menu_book, color: Colors.teal),
                title: Text(
                  yksittainenSana
                      ? 'Sanakirja (Sanakirja.org)'
                      : 'Sanakirjahaku (Sanakirja.org)',
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final uri = Uri.parse(
                    'https://www.sanakirja.org/search.php?q=${Uri.encodeComponent(clean)}',
                  );
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.public, color: Colors.deepPurple),
                title: const Text('Wiktionary (määritelmä ja käännökset)'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final uri = Uri.parse(
                    'https://en.wiktionary.org/wiki/${Uri.encodeComponent(clean.toLowerCase())}',
                  );
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Shows a quick menu for the selected text (Copy, Web search, AI search, Translate, Read from here, Bookmark)
  static void showSelectionQuickMenu(
    BuildContext context,
    String text, {
    VoidCallback? onLisaaKirjanmerkki,
    VoidCallback? onAsetaMetaotsikoksi,
    VoidCallback? onLueTasta,
  }) {
    final clean = text.trim();
    if (clean.isEmpty) return;

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                Text(
                  clean,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontStyle: FontStyle.italic),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('Kopioi'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        copyToClipboard(context, clean);
                      },
                    ),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.search, size: 16),
                      label: const Text('Verkkohaku'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        openWebSearch(context, clean);
                      },
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.purple.shade600,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.auto_awesome, size: 16),
                      label: const Text('Tekoäly'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        openAiSearch(context, clean);
                      },
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.indigo.shade600,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.translate, size: 16),
                      label: const Text('Käännä'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        openTranslateOrDictionary(context, clean);
                      },
                    ),
                    if (onLueTasta != null)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.deepOrange.shade600,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.record_voice_over, size: 16),
                        label: const Text('Lue tästä'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          onLueTasta();
                        },
                      ),
                    if (onLisaaKirjanmerkki != null)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber.shade700,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.bookmark_add, size: 16),
                        label: const Text('Kirjanmerkki'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          onLisaaKirjanmerkki();
                        },
                      ),
                    if (onAsetaMetaotsikoksi != null)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal.shade700,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.title, size: 16),
                        label: const Text('Metaotsikkoon'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          onAsetaMetaotsikoksi();
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class AiSearchSheet extends StatefulWidget {
  final String valittuTeksti;

  const AiSearchSheet({super.key, required this.valittuTeksti});

  @override
  State<AiSearchSheet> createState() => _AiSearchSheetState();
}

class _AiSearchSheetState extends State<AiSearchSheet> {
  final TextEditingController _questionCtrl = TextEditingController();
  final TextEditingController _apiKeyCtrl = TextEditingController();
  String _answer = '';
  bool _isLoading = false;
  String? _error;
  String? _savedApiKey;
  bool _showApiKeyField = false;
  int? _totalTokens;
  int? _promptTokens;
  int? _candidatesTokens;

  // Selected language (flag + language name + country)
  AiLanguage _selectedLanguage = kTuetutKielet.first; // Finnish by default

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _questionCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getString('gemini_api_key');
    final langCode = prefs.getString('ai_language_code');

    if (mounted) {
      setState(() {
        _savedApiKey = key;
        if (key != null && key.isNotEmpty) {
          _apiKeyCtrl.text = key;
        } else {
          _showApiKeyField = true;
        }

        if (langCode != null) {
          _selectedLanguage = kTuetutKielet.firstWhere(
            (l) => l.code == langCode,
            orElse: () => kTuetutKielet.first,
          );
        }
      });
    }
  }

  Future<void> _changeLanguage(AiLanguage language) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ai_language_code', language.code);
    if (mounted) {
      setState(() {
        _selectedLanguage = language;
      });
    }
  }

  Future<void> _saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gemini_api_key', key.trim());
    if (mounted) {
      setState(() {
        _savedApiKey = key.trim();
        _showApiKeyField = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Gemini API -avain tallennettu!')),
      );
    }
  }

  /// Opens the language selection dialog showing flag, language name, and country
  Future<void> _openLanguageSelectionDialog() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        String suodatin = '';
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final naytettavatKielet = kTuetutKielet.where((k) {
              if (suodatin.isEmpty) return true;
              final q = suodatin.toLowerCase();
              return k.name.toLowerCase().contains(q) ||
                  k.country.toLowerCase().contains(q) ||
                  k.code.toLowerCase().contains(q);
            }).toList();

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetContext).size.height * 0.75,
              ),
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.grey[300],
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.language, color: Colors.blueAccent),
                            SizedBox(width: 8),
                            Text(
                              'Valitse tekoälyn kieli',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: 'Sulje',
                          onPressed: () => Navigator.pop(sheetContext),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: 'Hae kielen tai maan nimellä...',
                        prefixIcon: const Icon(Icons.search),
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (val) {
                        setSheetState(() {
                          suodatin = val.trim();
                        });
                      },
                    ),
                  ),
                  const Divider(),
                  Expanded(
                    child: ListView.builder(
                      itemCount: naytettavatKielet.length,
                      itemBuilder: (context, index) {
                        final kieli = naytettavatKielet[index];
                        final isSelected = kieli.code == _selectedLanguage.code;
                        return ListTile(
                          leading: Text(
                            kieli.flag,
                            style: const TextStyle(fontSize: 28),
                          ),
                          title: Row(
                            children: [
                              Text(
                                kieli.name,
                                style: TextStyle(
                                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                                  fontSize: 15,
                                  color: isSelected ? Colors.blueAccent : Colors.black87,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.grey.shade200,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  kieli.code.toUpperCase(),
                                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Text(
                            'Maa: ${kieli.country}',
                            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                          ),
                          trailing: isSelected
                              ? const Icon(Icons.check_circle, color: Colors.blueAccent)
                              : null,
                          onTap: () {
                            _changeLanguage(kieli);
                            Navigator.pop(sheetContext);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Runs an AI query against the Google Gemini API in the selected language
  Future<void> _runGeminiQuery(String instruction) async {
    if (_savedApiKey == null || _savedApiKey!.isEmpty) {
      setState(() {
        _showApiKeyField = true;
        _error =
            'Aseta ilmainen Gemini API -avain käyttääksesi sisäänrakennettua tekoälyä, tai avaa suoraan verkkotekoäly alta.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
      _answer = '';
    });

    try {
      final prompt =
          '$instruction (Kohdekieli: ${_selectedLanguage.name}, ${_selectedLanguage.country})\n\nTeksti kirjalähteestä:\n"""\n${widget.valittuTeksti}\n"""';
      final url = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key=$_savedApiKey',
      );

      final response = await http.post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'contents': [
            {
              'parts': [
                {'text': prompt}
              ]
            }
          ]
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final usage = data['usageMetadata'] as Map<String, dynamic>?;
        if (usage != null) {
          _totalTokens = usage['totalTokenCount'] as int?;
          _promptTokens = usage['promptTokenCount'] as int?;
          _candidatesTokens = usage['candidatesTokenCount'] as int?;
        } else {
          _totalTokens = null;
          _promptTokens = null;
          _candidatesTokens = null;
        }

        final candidates = data['candidates'] as List<dynamic>?;
        if (candidates != null && candidates.isNotEmpty) {
          final content = candidates[0]['content'];
          final parts = content?['parts'] as List<dynamic>?;
          if (parts != null && parts.isNotEmpty) {
            final text = parts[0]['text'] as String?;
            setState(() {
              _answer = text ?? 'Ei vastausta tekoälyltä.';
              _isLoading = false;
            });
            return;
          }
        }
        setState(() {
          _error = 'Tekoäly ei palauttanut vastausta.';
          _isLoading = false;
        });
      } else {
        final virheData = jsonDecode(response.body);
        final msg = virheData['error']?['message'] ?? 'Status: ${response.statusCode}';
        setState(() {
          _error = 'API-virhe: $msg';
          _isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        _error = 'Yhteysvirhe: $e';
        _isLoading = false;
      });
    }
  }

  /// Returns the AI search engine label for the selected language (Finnish, Swedish, German, English, etc.)
  String _getAiSearchEngineLabel(String langCode) {
    switch (langCode.toLowerCase()) {
      case 'fi':
        return 'Tekoälyhakukone';
      case 'sv':
        return 'AI-sökmotor';
      case 'de':
        return 'KI-Suchmaschine';
      case 'en':
        return 'AI Search Engine';
      case 'fr':
        return 'Moteur de recherche IA';
      case 'es':
        return 'Motor de búsqueda IA';
      case 'it':
        return 'Motore di ricerca IA';
      case 'no':
        return 'AI-søkemotor';
      case 'da':
        return 'AI-søgemaskine';
      case 'et':
        return 'TI-otsingumootor';
      case 'nl':
        return 'AI-zoekmachine';
      case 'pl':
        return 'Wyszukiwarka AI';
      case 'ru':
        return 'ИИ-поисковик';
      default:
        return 'Tekoälyhakukone';
    }
  }

  /// Returns the web search heading label for the selected language
  String _getWebSearchHeadingLabel(String langCode) {
    switch (langCode.toLowerCase()) {
      case 'fi':
        return 'Verkkohaku tekoälyllä:';
      case 'sv':
        return 'Webbsökning med AI:';
      case 'de':
        return 'Websuche mit KI:';
      case 'en':
        return 'AI Web Search:';
      case 'fr':
        return 'Recherche web avec IA :';
      case 'es':
        return 'Búsqueda web con IA:';
      case 'it':
        return 'Ricerca web con IA:';
      case 'no':
        return 'Nettsøk med AI:';
      case 'da':
        return 'Websøgning med AI:';
      case 'et':
        return 'Veebiotsing tehisintellektiga:';
      default:
        return 'Verkkohaku tekoälyllä:';
    }
  }

  /// Opens the query in an external web AI service in the browser using the selected language
  Future<void> _openExternalAi(String service) async {
    Uri uri;
    final q = Uri.encodeComponent('${widget.valittuTeksti} in ${_selectedLanguage.name}');
    switch (service) {
      case 'perplexity':
        uri = Uri.parse('https://www.perplexity.ai/search?q=$q');
        break;
      case 'gemini':
        uri = Uri.parse('https://gemini.google.com/app');
        break;
      default:
        uri = Uri.parse(
          'https://www.google.com/search?q=${Uri.encodeComponent("Tekoäly selitys (${_selectedLanguage.name}): ${widget.valittuTeksti}")}',
        );
        break;
    }

    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  /// Voice input: listens for user speech and converts it to text or sends it directly as an AI query
  Future<void> _openVoiceSearch({bool runSearchImmediately = false}) async {
    final text = await VoiceService.listenForSpeech(
      context,
      langCode: _selectedLanguage.code,
    );
    if (!mounted || text == null || text.trim().isEmpty) return;
    final clean = text.trim();
    setState(() {
      _questionCtrl.text = clean;
    });

    if (runSearchImmediately) {
      _runGeminiQuery(
        'Vastaa selkeästi kielellä ${_selectedLanguage.name} (${_selectedLanguage.country}) seuraavaan kysymykseen:\n$clean',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      margin: EdgeInsets.only(bottom: bottomInset),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top drag handle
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

          // Title row
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.auto_awesome, color: Colors.purple, size: 22),
                    SizedBox(width: 8),
                    Text(
                      'Tekoälyhaku & Selitys',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                IconButton(
                  icon: Icon(
                    _showApiKeyField ? Icons.key_off : Icons.key,
                    color: _savedApiKey != null ? Colors.green : Colors.grey,
                  ),
                  tooltip: 'Gemini API -avain',
                  onPressed: () {
                    setState(() {
                      _showApiKeyField = !_showApiKeyField;
                    });
                  },
                ),
              ],
            ),
          ),
          const Divider(),

          // Content area
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Selected text quote
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Valittu tekstialue:',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.valittuTeksti,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontStyle: FontStyle.italic, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Quick actions header and language picker button (Flag + Language)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Pikatoiminnot tekoälylle:',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      InkWell(
                        onTap: _openLanguageSelectionDialog,
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.blue.shade50,
                            border: Border.all(color: Colors.blue.shade300),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_selectedLanguage.flag, style: const TextStyle(fontSize: 16)),
                              const SizedBox(width: 5),
                              Text(
                                _selectedLanguage.name,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.blueAccent,
                                ),
                              ),
                              const Icon(Icons.arrow_drop_down, size: 18, color: Colors.blueAccent),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Quick actions: language flag chip and action chips
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Flag button to switch language before actions
                        ActionChip(
                          avatar: Text(_selectedLanguage.flag, style: const TextStyle(fontSize: 16)),
                          label: Text(
                            '${_selectedLanguage.name} ▾',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                          backgroundColor: Colors.blue.shade50,
                          onPressed: _openLanguageSelectionDialog,
                        ),
                        const SizedBox(width: 6),

                        // Voice input for AI (speech -> AI query)
                        ActionChip(
                          avatar: const Icon(Icons.mic, size: 16, color: Colors.deepOrange),
                          label: Text('Ääniohjaus (${_selectedLanguage.name})'),
                          backgroundColor: Colors.deepOrange.shade50,
                          onPressed: () => _openVoiceSearch(runSearchImmediately: true),
                        ),
                        const SizedBox(width: 6),

                        // Translate to selected language
                        ActionChip(
                          avatar: const Icon(Icons.translate, size: 16, color: Colors.green),
                          label: Text('Käännä (${_selectedLanguage.flag} ${_selectedLanguage.name})'),
                          onPressed: () => _runGeminiQuery(
                            'Käännä seuraava teksti sujuvasti ja luontevasti kielelle ${_selectedLanguage.name} (${_selectedLanguage.country}):',
                          ),
                        ),
                        const SizedBox(width: 6),

                        // Explain concept
                        ActionChip(
                          avatar: const Icon(Icons.help_outline, size: 16, color: Colors.blue),
                          label: Text('Selitä (${_selectedLanguage.name})'),
                          onPressed: () => _runGeminiQuery(
                            'Selitä selkeästi ja tiiviisti kielellä ${_selectedLanguage.name} (${_selectedLanguage.country}) seuraava teksti tai käsite:',
                          ),
                        ),
                        const SizedBox(width: 6),

                        // Summarize
                        ActionChip(
                          avatar: const Icon(Icons.short_text, size: 16, color: Colors.orange),
                          label: Text('Tiivistä (${_selectedLanguage.name})'),
                          onPressed: () => _runGeminiQuery(
                            'Tee lyhyt ja ytimekäs tiivistelmä kielellä ${_selectedLanguage.name} seuraavasta tekstistä:',
                          ),
                        ),
                        const SizedBox(width: 6),

                        // Background & Facts
                        ActionChip(
                          avatar: const Icon(Icons.lightbulb_outline, size: 16, color: Colors.purple),
                          label: Text('Taustat & Faktat (${_selectedLanguage.name})'),
                          onPressed: () => _runGeminiQuery(
                            'Kerro kiinnostavia taustatietoja ja faktoja kielellä ${_selectedLanguage.name} tästä aiheesta:',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Quick web AI search (works without an API key)
                  Row(
                    children: [
                      Text(
                        _getWebSearchHeadingLabel(_selectedLanguage.code),
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: 'Perplexity AI (${_selectedLanguage.name})',
                        child: InkWell(
                          onTap: () => _openExternalAi('perplexity'),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.teal.shade50,
                              border: Border.all(color: Colors.teal.shade300),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.manage_search, size: 14, color: Colors.teal),
                                const SizedBox(width: 4),
                                Text(
                                  _getAiSearchEngineLabel(_selectedLanguage.code),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.teal,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: 'Google Gemini Web (${_selectedLanguage.name})',
                        child: InkWell(
                          onTap: () => _openExternalAi('gemini'),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              border: Border.all(color: Colors.blue.shade300),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.auto_awesome, size: 14, color: Colors.blue),
                                SizedBox(width: 4),
                                Text(
                                  'Gemini Web',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.blue,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // API key field
                  if (_showApiKeyField) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade50,
                        border: Border.all(color: Colors.amber.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Aseta Gemini API -avain (Google AI Studio, ilmainen):',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _apiKeyCtrl,
                                  obscureText: true,
                                  decoration: const InputDecoration(
                                    hintText: 'Liitä AI Studio API -avain...',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                onPressed: () => _saveApiKey(_apiKeyCtrl.text),
                                child: const Text('Tallenna'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Custom free-form question about the text via typing or voice
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _questionCtrl,
                          decoration: InputDecoration(
                            hintText: 'Kysy tai puhu (${_selectedLanguage.name})...',
                            isDense: true,
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.mic, color: Colors.deepOrange),
                              tooltip: 'Äänisyöte (muunna tekstiksi)',
                              onPressed: () => _openVoiceSearch(runSearchImmediately: false),
                            ),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onSubmitted: (val) {
                            if (val.trim().isNotEmpty) {
                              _runGeminiQuery(
                                'Vastaa selkeästi kielellä ${_selectedLanguage.name} (${_selectedLanguage.country}) seuraavaan kysymykseen:\n${val.trim()}',
                              );
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        icon: const Icon(Icons.send, size: 18),
                        onPressed: () {
                          if (_questionCtrl.text.trim().isNotEmpty) {
                            _runGeminiQuery(
                              'Vastaa selkeästi kielellä ${_selectedLanguage.name} (${_selectedLanguage.country}) seuraavaan kysymykseen:\n${_questionCtrl.text.trim()}',
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // AI response area
                  if (_isLoading) ...[
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24.0),
                        child: Column(
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 12),
                            Text(
                              'Tekoäly analysoi tekstiä (${_selectedLanguage.flag} ${_selectedLanguage.name})...',
                              style: const TextStyle(color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ] else if (_error != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        border: Border.all(color: Colors.red.shade200),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(_error!, style: TextStyle(color: Colors.red.shade800, fontSize: 13)),
                    ),
                  ] else if (_answer.isNotEmpty) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.purple.shade50.withValues(alpha: 0.5),
                        border: Border.all(color: Colors.purple.shade200),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.auto_awesome, color: Colors.purple, size: 16),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Vastaus (${_selectedLanguage.flag} ${_selectedLanguage.name}):',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: Colors.purple,
                                    ),
                                  ),
                                ],
                              ),
                              IconButton(
                                icon: const Icon(Icons.copy, size: 18),
                                tooltip: 'Kopioi vastaus',
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: _answer));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Vastaus kopioitu leikepöydälle')),
                                  );
                                },
                              ),
                            ],
                          ),
                          const Divider(),
                          SelectableText(
                            _answer,
                            style: const TextStyle(fontSize: 14, height: 1.4),
                          ),
                          if (_totalTokens != null) ...[
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Icon(Icons.token_outlined, size: 13, color: Colors.purple.shade400),
                                const SizedBox(width: 4),
                                Text(
                                  'Kulutus: $_totalTokens tokenia (syöte: $_promptTokens, vastaus: $_candidatesTokens)',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey.shade600,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
