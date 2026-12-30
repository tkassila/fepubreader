import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'dart:io';

import './data/indexed_book_scanner.dart';
import './util/app_locale_service.dart';
import './util/book_storage_service.dart';
import './util/book_tts_service.dart';
import './util/permission_helper.dart';
// Import all previously created components from the project
import './view/list_book_page.dart';
import './view/pdf_page.dart';
import './view/epub_page.dart';

/// Gets and creates the internal storage /Books directory for books (.pdf and .epub).
/// On Android, always uses the standard internal storage path /storage/emulated/0/Books.
Future<String> _getOrCreateBooksFolder() async {
  if (Platform.isAndroid) {
    const String androidBooksPath = '/storage/emulated/0/Books';
    final standardBooks = Directory(androidBooksPath);
    try {
      if (!await standardBooks.exists()) {
        await standardBooks.create(recursive: true);
      }
    } catch (_) {}
    return androidBooksPath;
  }

  // Other platforms (Linux, Windows, Desktop)
  final docDir = await getApplicationDocumentsDirectory();
  final fallbackBooks = Directory(p.join(docDir.path, 'Books'));
  if (!await fallbackBooks.exists()) {
    try {
      await fallbackBooks.create(recursive: true);
    } catch (_) {}
  }
  return fallbackBooks.path;
}

/// Moves or copies books previously stored in old 'Kirjat' folders to the new /Books folder.
Future<void> _migrateOldBooksIfNeeded(String newBooksPath) async {
  try {
    final extDir = await getExternalStorageDirectory();
    final docDir = await getApplicationDocumentsDirectory();
    final List<Directory> oldFolders = [
      if (extDir != null) Directory('${extDir.path}/Kirjat'),
      Directory('${docDir.path}/Kirjat'),
    ];

    final newDir = Directory(newBooksPath);
    for (final oldDir in oldFolders) {
      if (await oldDir.exists()) {
        final files = oldDir.listSync().whereType<File>();
        for (final file in files) {
          final ext = p.extension(file.path).toLowerCase();
          if (ext == '.pdf' || ext == '.epub') {
            final targetPath = p.join(newDir.path, p.basename(file.path));
            if (!File(targetPath).existsSync()) {
              await file.copy(targetPath);
            }
          }
        }
      }
    }
  } catch (_) {}
}

void main() async {
  // Ensure the Flutter binding is initialized before making async calls
  WidgetsFlutterBinding.ensureInitialized();

  // 1. Initialize app locale and create the internal storage /Books folder
  await AppLocaleService.initialize();
  final String bookFolderPath = await _getOrCreateBooksFolder();

  // 2. Initialize hybrid storage service (SAF on Android 11+ / direct file access on older versions)
  await BookStorageService.instance.initialize(bookFolderPath);

  // Request device storage permission only if a SAF folder is not already in use
  if (!BookStorageService.instance.isSafMode) {
    await PermissionHelper.requestStoragePermission();
  }

  // 2b. Import newer reading positions and collections from /Books/read_books.json if updated
  await IndexedBookScanner.importReadBooksJsonIfNewer();

  // 3. Migrate any existing books from old folders to /Books
  if (!BookStorageService.instance.isSafMode) {
    await _migrateOldBooksIfNeeded(bookFolderPath);
  }

  // 4. Check preferences to see if a book was left open last time
  final prefs = await SharedPreferences.getInstance();
  String? lastBookPath = prefs.getString('viimeksi_luettu_polku');
  int lastPage = prefs.getInt('viimeksi_luettu_sivu') ?? 1;
  double lastOffset = prefs.getDouble('viimeksi_luettu_offset') ?? 0.0;
  bool? wasPdf = prefs.getBool('viimeksi_luettu_olipdf');

  // Verify that the file still exists (direct access or SAF)
  bool bookExists = lastBookPath != null &&
      await BookStorageService.instance.fileExists(lastBookPath);

  // If TTS was active during the previous session, stay on the bookshelf waiting for
  // the user's selection instead of auto-opening the book on startup.
  bool wasTtsActive = false;
  if (bookExists) {
    final tts1 = await BookTtsService.loadSavedState(lastBookPath);
    final tts2 = await BookTtsService.loadSavedState(
      lastBookPath,
      suffix: 'view2',
    );
    wasTtsActive = tts1 != null || tts2 != null;
  }

  runApp(ReaderApp(
    kirjakansioPolku: bookFolderPath,
    automaattiAvausPolku: (bookExists && !wasTtsActive) ? lastBookPath : null,
    automaattiAvausSivu: lastPage,
    automaattiAvausScrollRatio: lastOffset,
    automaattiAvausOliPdf: wasPdf ?? true,
  ));
}

class ReaderApp extends StatelessWidget {
  final String kirjakansioPolku;
  final String? automaattiAvausPolku;
  final int automaattiAvausSivu;
  final double automaattiAvausScrollRatio;
  final bool automaattiAvausOliPdf;

  const ReaderApp({
    super.key,
    required this.kirjakansioPolku,
    this.automaattiAvausPolku,
    required this.automaattiAvausSivu,
    this.automaattiAvausScrollRatio = 0.0,
    required this.automaattiAvausOliPdf,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: AppLocaleService.localeNotifier,
      builder: (context, locale, _) => MaterialApp(
        title: AppLocaleService.t('appTitle'),
        locale: locale,
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          primarySwatch: Colors.blue,
          useMaterial3: true, // Use the modern Material 3 UI
        ),
        // Configure the home page
        home: StartupRouter(
          kirjakansioPolku: kirjakansioPolku,
          automaattiAvausPolku: automaattiAvausPolku,
          automaattiAvausSivu: automaattiAvausSivu,
          automaattiAvausScrollRatio: automaattiAvausScrollRatio,
          automaattiAvausOliPdf: automaattiAvausOliPdf,
        ),
      ),
    );
  }
}

// This widget routes the user either directly to a book or to the bookshelf on startup
class StartupRouter extends StatefulWidget {
  final String kirjakansioPolku;
  final String? automaattiAvausPolku;
  final int automaattiAvausSivu;
  final double automaattiAvausScrollRatio;
  final bool automaattiAvausOliPdf;

  const StartupRouter({
    super.key,
    required this.kirjakansioPolku,
    this.automaattiAvausPolku,
    required this.automaattiAvausSivu,
    this.automaattiAvausScrollRatio = 0.0,
    required this.automaattiAvausOliPdf,
  });

  @override
  State<StartupRouter> createState() => _StartupRouterState();
}

class _StartupRouterState extends State<StartupRouter> {

  final bool _bDebug = false;

  @override
  void initState() {
    super.initState();
    // Run the check as soon as the first frame has been rendered
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkAutoOpen();
    });
  }

  void _checkAutoOpen() async {
    if (widget.automaattiAvausPolku != null) {
      // 1. Auto-open the last unfinished document
      if (_bDebug) {
        debugPrint("Auto-open activated for file: ${widget.automaattiAvausPolku}");
      }

      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => widget.automaattiAvausOliPdf
              ? PdfReaderPage(
                  tiedostoPolku: widget.automaattiAvausPolku!,
                  aloitusSivu: widget.automaattiAvausSivu,
                )
              : EpubReaderPage(
                  tiedostoPolku: widget.automaattiAvausPolku!,
                  aloitusSivu: widget.automaattiAvausSivu,
                  aloitusScrollRatio: widget.automaattiAvausScrollRatio,
                ),
        ),
      );
    }

    // 2. When the book is closed (or if none was unfinished), go to the indexed bookshelf
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => ListBookPage(directoryPath: widget.kirjakansioPolku),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // Show a brief loading screen during transition
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.book, size: 80, color: Colors.blueAccent),
            SizedBox(height: 16),
            CircularProgressIndicator(),
            SizedBox(height: 8),
            Text('Valmistellaan kirjahyllyä...', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}

/*
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter/services.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    final mediaQueryData = MediaQuery.of(context);
    double deviceWidth = MediaQuery.of(context).size.width;
    final paddingRight = MediaQuery.of(context).padding.right;
    final paddingLeft = MediaQuery.of(context).padding.left;
    final double availableWidth = deviceWidth - paddingRight - paddingLeft;
    //Inside Build function since we need context.
    // This is device height
    final deviceHeight = MediaQuery.of(context).size.height -100;
    final availableHeight = deviceHeight - AppBar().preferredSize.height -
    MediaQuery.of(context).padding.top
    - MediaQuery.of(context).padding.bottom;


    return ScreenUtilInit(
        designSize: Size(availableHeight * .4, availableWidth * .5),
        minTextAdapt: true,
        enableScaleWH: () => true,
        enableScaleText: () => true,
        splitScreenMode: true,
        builder: (_, __) {
          return MaterialApp(
            title: 'fEpubReader',
            theme: ThemeData(
              // This is the theme of your application.
              //
              // TRY THIS: Try running your application with "flutter run". You'll see
              // the application has a purple toolbar. Then, without quitting the app,
              // try changing the seedColor in the colorScheme below to Colors.green
              // and then invoke "hot reload" (save your changes or press the "hot
              // reload" button in a Flutter-supported IDE, or press "r" if you used
              // the command line to start the app).
              //
              // Notice that the counter didn't reset back to zero; the application
              // state is not lost during the reload. To reset the state, use hot
              // restart instead.
              //
              // This works for code too, not just values: Most code changes can be
              // tested with just a hot reload.
              colorScheme: .fromSeed(seedColor: Colors.deepPurple),
            ),
            home: const MyHomePage(title: 'fEpubReader'),
          );
        }
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key, required this.title});

  // This widget is the home page of your application. It is stateful, meaning
  // that it has a State object (defined below) that contains fields that affect
  // how it looks.

  // This class is the configuration for the state. It holds the values (in this
  // case the title) provided by the parent (in this case the App widget) and
  // used by the build method of the State. Fields in a Widget subclass are
  // always marked "final".

  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  int _counter = 0;
  bool _isChecked2Columns = false;
  bool _isDocOpen = false;
  bool _bTurnIntoRigth = true;
  ButtonStyle buttonStyle = ElevatedButton.styleFrom(textStyle:
  TextStyle(fontSize: ScreenUtil().setSp(15),
      fontWeight: FontWeight.bold),
      backgroundColor: Colors.amberAccent);

  void _incrementCounter() {
    setState(() {
      // This call to setState tells the Flutter framework that something has
      // changed in this State, which causes it to rerun the build method below
      // so that the display can reflect the updated values. If we changed
      // _counter without calling setState(), then the build method would not be
      // called again, and so nothing would appear to happen.
      _counter++;
    });
  }

  @override
  Widget build(BuildContext context) {
    // This method is rerun every time setState is called, for instance as done
    // by the _incrementCounter method above.
    //
    // The Flutter framework has been optimized to make rerunning build methods
    // fast, so that you can just rebuild anything that needs updating rather
    // than having to individually change instances of widgets.
    return Scaffold(
      appBar: AppBar(
        // TRY THIS: Try changing the color here to a specific color (to
        // Colors.amber, perhaps?) and trigger a hot reload to see the AppBar
        // change color while the other colors stay the same.
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        // Here we take the value from the MyHomePage object that was created by
        // the App.build method, and use it to set our appbar title.
        title: Text(widget.title),
        actions: [
        ElevatedButton(style: buttonStyle,
            onPressed: (){}, child:
          const Text("Open")),
        Checkbox(
          semanticLabel: 'show 2 doc views',
        checkColor: Colors.white,
        value: _isChecked2Columns,
        onChanged: !_isDocOpen ? null : (bool? value) {
          setState(() {
            _isChecked2Columns = value!;
          });
        },
        ),
        Text('Show 2 views'),
        SizedBox(width: 10,),
        InkWell(child: Icon(Icons.rotate_90_degrees_cw),
          onTap: (){
            setState(() {
              if (_bTurnIntoRigth) {
                // Lock screen to landscape orientation
                SystemChrome.setPreferredOrientations([
                  DeviceOrientation.landscapeRight,
                  DeviceOrientation.landscapeLeft,
                ]);
                _bTurnIntoRigth = false;
              } else {
                // Restore normal portrait orientation for the user
                SystemChrome.setPreferredOrientations([
                DeviceOrientation.portraitUp,
                ]);
                _bTurnIntoRigth = true;
                }
            });
          },
        ),
          SizedBox(width: 10,),
      ],
      ),
      body: Center(
        // Center is a layout widget. It takes a single child and positions it
        // in the middle of the parent.
        child: Column(
          // Column is also a layout widget. It takes a list of children and
          // arranges them vertically. By default, it sizes itself to fit its
          // children horizontally, and tries to be as tall as its parent.
          //
          // Column has various properties to control how it sizes itself and
          // how it positions its children. Here we use mainAxisAlignment to
          // center the children vertically; the main axis here is the vertical
          // axis because Columns are vertical (the cross axis would be
          // horizontal).
          //
          // TRY THIS: Invoke "debug painting" (choose the "Toggle Debug Paint"
          // action in the IDE, or press "p" in the console), to see the
          // wireframe for each widget.
          mainAxisAlignment: .center,
          children: [
            const Text('You have pushed the button this many times:'),
            Text(
              '$_counter',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _incrementCounter,
        tooltip: 'Increment',
        child: const Icon(Icons.add),
      ),
    );
  }
}
*/