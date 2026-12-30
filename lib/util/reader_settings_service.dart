import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Color theme for the reader view (Light / Sepia / Dark).
enum ReaderThemeMode {
  light('light', 'Vaalea', Color(0xFFFFFFFF), Color(0xFF1A1A1A)),
  sepia('sepia', 'Sepia', Color(0xFFF4ECD8), Color(0xFF3B2F1E)),
  dark('dark', 'Yötila', Color(0xFF16181A), Color(0xFFE4E6EB));

  final String key;
  final String label;
  final Color backgroundColor;
  final Color textColor;

  const ReaderThemeMode(
    this.key,
    this.label,
    this.backgroundColor,
    this.textColor,
  );

  static ReaderThemeMode fromKey(String? key) {
    for (final mode in ReaderThemeMode.values) {
      if (mode.key == key) return mode;
    }
    return ReaderThemeMode.light;
  }
}

/// Font family selection for EPUB text.
enum ReaderFontFamily {
  system('system', 'Oletus', null),
  serif('serif', 'Serif', 'serif'),
  sansSerif('sans', 'Sans-serif', 'sans-serif'),
  monospace('mono', 'Tasalevyinen', 'monospace');

  final String key;
  final String label;
  final String? fontFamily;

  const ReaderFontFamily(this.key, this.label, this.fontFamily);

  static ReaderFontFamily fromKey(String? key) {
    for (final f in ReaderFontFamily.values) {
      if (f.key == key) return f;
    }
    return ReaderFontFamily.system;
  }
}

/// Saved reader view appearance settings (shared between EPUB and PDF readers).
class ReaderAppearanceSettings {
  final ReaderThemeMode themeMode;
  final double lineHeight;
  final ReaderFontFamily fontFamily;

  const ReaderAppearanceSettings({
    this.themeMode = ReaderThemeMode.light,
    this.lineHeight = 1.5,
    this.fontFamily = ReaderFontFamily.system,
  });

  ReaderAppearanceSettings copyWith({
    ReaderThemeMode? themeMode,
    double? lineHeight,
    ReaderFontFamily? fontFamily,
  }) {
    return ReaderAppearanceSettings(
      themeMode: themeMode ?? this.themeMode,
      lineHeight: (lineHeight ?? this.lineHeight).clamp(1.15, 2.2),
      fontFamily: fontFamily ?? this.fontFamily,
    );
  }
}

/// Service for managing reader theme (Light / Sepia / Dark), line height, and font.
class ReaderSettingsService {
  static const String _themePrefKey = 'reader_theme_mode';
  static const String _lineHeightPrefKey = 'reader_line_height';
  static const String _fontFamilyPrefKey = 'reader_font_family';

  static final ValueNotifier<ReaderAppearanceSettings> notifier =
      ValueNotifier<ReaderAppearanceSettings>(const ReaderAppearanceSettings());
  static bool _loaded = false;

  /// Color inversion matrix for PDF dark mode (softly inverts black and white for comfortable reading).
  static const List<double> pdfDarkColorMatrix = <double>[
    -0.92, 0, 0, 0, 238,
    0, -0.92, 0, 0, 238,
    0, 0, -0.92, 0, 238,
    0, 0, 0, 1, 0,
  ];

  /// Loads reader appearance settings from SharedPreferences (once).
  static Future<ReaderAppearanceSettings> loadSettings() async {
    if (_loaded) return notifier.value;
    try {
      final prefs = await SharedPreferences.getInstance();
      final theme = ReaderThemeMode.fromKey(prefs.getString(_themePrefKey));
      final lineHeight = (prefs.getDouble(_lineHeightPrefKey) ?? 1.5).clamp(1.15, 2.2);
      final font = ReaderFontFamily.fromKey(prefs.getString(_fontFamilyPrefKey));
      notifier.value = ReaderAppearanceSettings(
        themeMode: theme,
        lineHeight: lineHeight,
        fontFamily: font,
      );
    } catch (_) {}
    _loaded = true;
    return notifier.value;
  }

  /// Updates and persists reader appearance settings to disk.
  static Future<void> updateSettings(ReaderAppearanceSettings uusi) async {
    notifier.value = uusi;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_themePrefKey, uusi.themeMode.key);
      await prefs.setDouble(_lineHeightPrefKey, uusi.lineHeight);
      await prefs.setString(_fontFamilyPrefKey, uusi.fontFamily.key);
    } catch (_) {}
  }

  /// Wraps a PDF view with a color filter matching the selected theme.
  static Widget applyPdfTheme({
    required ReaderThemeMode mode,
    required Widget child,
  }) {
    switch (mode) {
      case ReaderThemeMode.light:
        return child;
      case ReaderThemeMode.sepia:
        return ColorFiltered(
          colorFilter: const ColorFilter.mode(
            Color(0x28D4A359),
            BlendMode.multiply,
          ),
          child: child,
        );
      case ReaderThemeMode.dark:
        return ColorFiltered(
          colorFilter: const ColorFilter.matrix(pdfDarkColorMatrix),
          child: child,
        );
    }
  }

  /// Opens the readability and theme settings sheet (Light / Sepia / Dark, line height, font).
  static Future<void> openThemeSettings(
    BuildContext context, {
    required bool onEpub,
  }) async {
    await loadSettings();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: ValueListenableBuilder<ReaderAppearanceSettings>(
          valueListenable: notifier,
          builder: (context, settings, _) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.contrast, color: Colors.blueAccent),
                      const SizedBox(width: 8),
                      const Text(
                        'Lukutila ja luettavuus',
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
                  const SizedBox(height: 8),
                  const Text(
                    'Väriteema',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: ReaderThemeMode.values.map((mode) {
                      final selected = settings.themeMode == mode;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => updateSettings(settings.copyWith(themeMode: mode)),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: mode.backgroundColor,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: selected ? Colors.blueAccent : Colors.grey.shade400,
                                  width: selected ? 2.2 : 1,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    mode == ReaderThemeMode.dark
                                        ? Icons.dark_mode
                                        : (mode == ReaderThemeMode.sepia
                                            ? Icons.auto_stories
                                            : Icons.light_mode),
                                    color: mode.textColor,
                                    size: 20,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    mode.label,
                                    style: TextStyle(
                                      color: mode.textColor,
                                      fontSize: 12,
                                      fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  if (onEpub) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Text(
                          'Riviväli',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        Text(
                          settings.lineHeight.toStringAsFixed(2),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.blueAccent,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: settings.lineHeight.clamp(1.2, 2.0),
                      min: 1.2,
                      max: 2.0,
                      divisions: 8,
                      label: settings.lineHeight.toStringAsFixed(1),
                      onChanged: (val) => updateSettings(settings.copyWith(lineHeight: val)),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Fontti',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: ReaderFontFamily.values.map((f) {
                        final selected = settings.fontFamily == f;
                        return ChoiceChip(
                          label: Text(
                            f.label,
                            style: TextStyle(
                              fontFamily: f.fontFamily,
                              fontSize: 12.5,
                              color: selected ? Colors.white : Colors.black87,
                            ),
                          ),
                          selected: selected,
                          selectedColor: Colors.blueAccent,
                          onSelected: (_) => updateSettings(settings.copyWith(fontFamily: f)),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
