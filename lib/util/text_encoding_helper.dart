import 'dart:convert';

/// Helper class for fixing metadata character encoding errors (Mojibake, UTF-16BE, PDF octals, HTML entities).
class TextEncodingHelper {
  /// Fixes text encoding issues thoroughly:
  /// - Strips UTF-16BE BOM markers (\uFEFF, þÿ) and decodes UTF-16BE bytes
  /// - Removes null characters (\x00)
  /// - Decodes HTML entities (&auml;, &#228;, &amp;, etc.)
  /// - Fixes UTF-8 Mojibake sequences (Ã¤ -> ä, Ã¶ -> ö, Ã¥ -> å, etc.)
  static String fixEncodingErrors(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';

    String text = raw.trim();

    // 1. Strip leading and trailing quotes
    if ((text.startsWith('"') && text.endsWith('"')) || (text.startsWith("'") && text.endsWith("'"))) {
      if (text.length >= 2) {
        text = text.substring(1, text.length - 1).trim();
      }
    }

    // 2. If the text starts with a UTF-16BE BOM (þÿ or \uFEFF)
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    } else if (text.startsWith('þÿ') ||
        (text.length >= 2 && text.codeUnitAt(0) == 0xFE && text.codeUnitAt(1) == 0xFF)) {
      try {
        final codeUnits = <int>[];
        for (int i = 2; i + 1 < text.length; i += 2) {
          final hi = text.codeUnitAt(i) & 0xFF;
          final lo = text.codeUnitAt(i + 1) & 0xFF;
          codeUnits.add((hi << 8) | lo);
        }
        text = String.fromCharCodes(codeUnits);
      } catch (_) {
        text = text.replaceFirst('þÿ', '');
      }
    }

    // 3. Remove harmful null characters
    if (text.contains('\x00')) {
      text = text.replaceAll('\x00', '');
    }

    // 4. Decode HTML entities (common in EPUB metadata)
    text = decodeHtmlEntities(text);

    // 5. Fix UTF-8 Mojibake (when UTF-8 was mistakenly decoded as Latin1 / Windows-1252)
    text = fixMojibake(text);

    // Collapse excessive whitespace and line breaks
    text = text.replaceAll(RegExp(r'\s+'), ' ');

    return text.trim();
  }

  /// Fixes UTF-8 Mojibake encoding errors
  static String fixMojibake(String text) {
    if (!text.contains('Ã') && !text.contains('Â') && !text.contains('â€')) {
      return text;
    }

    // First try a full Latin1 -> UTF-8 re-decode safely without throwing
    try {
      if (text.codeUnits.every((c) => c <= 255)) {
        final decoded = utf8.decode(text.codeUnits, allowMalformed: false);
        if (decoded.isNotEmpty) {
          return decoded;
        }
      }
    } catch (_) {
      // If the text mixes valid characters and mojibake,
      // replace the most common occurrences below
    }

    // Replace common Finnish and Nordic Mojibake pairs
    return text
        .replaceAll('Ã¤', 'ä')
        .replaceAll('Ã¶', 'ö')
        .replaceAll('Ã¥', 'å')
        .replaceAll('Ã„', 'Ä')
        .replaceAll('Ã–', 'Ö')
        .replaceAll('Ã…', 'Å')
        .replaceAll('Ã©', 'é')
        .replaceAll('Ã¨', 'è')
        .replaceAll('Ã¼', 'ü')
        .replaceAll('Ãœ', 'Ü')
        .replaceAll('ÃŸ', 'ß')
        .replaceAll('â€“', '–')
        .replaceAll('â€”', '—')
        .replaceAll('â€™', '’')
        .replaceAll('â€œ', '“')
        .replaceAll('â€\u{9d}', '”')
        .replaceAll('â€¢', '•')
        .replaceAll('â€¦', '…')
        .replaceAll('Â ', ' ')
        .replaceAll('Â', '');
  }

  /// Decodes HTML / XML entities in text
  static String decodeHtmlEntities(String text) {
    if (!text.contains('&')) return text;

    String result = text
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&auml;', 'ä')
        .replaceAll('&Auml;', 'Ä')
        .replaceAll('&ouml;', 'ö')
        .replaceAll('&Ouml;', 'Ö')
        .replaceAll('&aring;', 'å')
        .replaceAll('&Aring;', 'Å')
        .replaceAll('&eacute;', 'é')
        .replaceAll('&Eacute;', 'É')
        .replaceAll('&uuml;', 'ü')
        .replaceAll('&Uuml;', 'Ü')
        .replaceAll('&ndash;', '–')
        .replaceAll('&mdash;', '—')
        .replaceAll('&hellip;', '…');

    // Decimal entities: &#228; -> ä
    result = result.replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
      final code = int.tryParse(match.group(1)!);
      if (code != null && code > 0 && code < 65536) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    });

    // Hexadecimal entities: &#xE4; -> ä
    result = result.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (match) {
      final code = int.tryParse(match.group(1)!, radix: 16);
      if (code != null && code > 0 && code < 65536) {
        return String.fromCharCode(code);
      }
      return match.group(0)!;
    });

    return result;
  }

  /// PDFDocEncoding special character mapping (ISO 32000-1 Annex D, Table D.2)
  static const Map<int, String> _pdfDocEncodingMap = {
    0x18: '\u02D8', // breve
    0x19: '\u02C7', // caron
    0x1A: '\u02C6', // circumflex
    0x1B: '\u02D9', // dotaccent
    0x1C: '\u02DD', // hungarumlaut
    0x1D: '\u02DB', // ogonek
    0x1E: '\u02DA', // ring
    0x1F: '\u02DC', // tilde
    0x80: '€',
    0x82: '‚',
    0x83: 'ƒ',
    0x84: '„',
    0x85: '…',
    0x86: '†',
    0x87: '‡',
    0x88: 'ˆ',
    0x89: '‰',
    0x8A: 'Š',
    0x8B: '‹',
    0x8C: 'Œ',
    0x8E: 'Ž',
    0x91: '‘',
    0x92: '’',
    0x93: '“',
    0x94: '”',
    0x95: '•',
    0x96: '–', // en-dash
    0x97: '—', // em-dash
    0x98: '˜',
    0x99: '™',
    0x9A: 'š',
    0x9B: '›',
    0x9C: 'œ',
    0x9E: 'ž',
    0x9F: 'Ÿ',
    0xA0: '€',
  };

  /// Decodes PDF-specific strings (octal escapes, hex strings, UTF-16BE BOM, and special characters)
  static String decodePdfString(String raw) {
    if (raw.trim().isEmpty) return '';

    String cleaned = raw.trim();

    // 1. Remove PDF line continuations (\ immediately before a line break)
    cleaned = cleaned.replaceAll(RegExp(r'\\\r?\n'), '');

    // 2. Check if this is a PDF hex string: <FEFF004B0069...> or <4B6172707061>
    if (cleaned.startsWith('<') && cleaned.endsWith('>')) {
      var hex = cleaned.substring(1, cleaned.length - 1).replaceAll(RegExp(r'\s+'), '');
      if (hex.length % 2 != 0) {
        // PDF spec: odd-length hex string is padded with a trailing '0'
        hex += '0';
      }
      if (hex.isNotEmpty) {
        try {
          final bytes = <int>[];
          for (int i = 0; i < hex.length; i += 2) {
            bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
          }

          // UTF-16BE with BOM (<FEFF...>)
          if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
            final codeUnits = <int>[];
            for (int i = 2; i + 1 < bytes.length; i += 2) {
              codeUnits.add((bytes[i] << 8) | bytes[i + 1]);
            }
            return fixEncodingErrors(String.fromCharCodes(codeUnits));
          }

          // UTF-16BE without BOM (alternating zero bytes, e.g. <004B0061...>)
          if (bytes.length >= 4 &&
              ((bytes[0] == 0 && bytes[2] == 0) || (bytes[1] == 0 && bytes[3] == 0))) {
            final isBE = bytes[0] == 0;
            final codeUnits = <int>[];
            for (int i = 0; i + 1 < bytes.length; i += 2) {
              codeUnits.add(isBE ? ((bytes[i] << 8) | bytes[i + 1]) : ((bytes[i + 1] << 8) | bytes[i]));
            }
            return fixEncodingErrors(String.fromCharCodes(codeUnits));
          }

          // Try UTF-8
          try {
            return fixEncodingErrors(utf8.decode(bytes));
          } catch (_) {
            return fixEncodingErrors(latin1.decode(bytes));
          }
        } catch (_) {}
      }
    }

    // 3. Decode PDF octal escapes: \344 -> ä (228), \376\377 -> BOM, etc.
    cleaned = cleaned.replaceAllMapped(RegExp(r'\\([0-7]{1,3})'), (m) {
      final octalStr = m.group(1)!;
      final charCode = int.parse(octalStr, radix: 8) & 0xFF;
      return String.fromCharCode(charCode);
    });

    // 4. Decode PDF control and escape sequences
    cleaned = cleaned
        .replaceAll(r'\)', ')')
        .replaceAll(r'\(', '(')
        .replaceAll(r'\\', r'\')
        .replaceAll(r'\n', ' ')
        .replaceAll(r'\r', ' ')
        .replaceAll(r'\t', ' ')
        .replaceAll(r'\b', '')
        .replaceAll(r'\f', '');

    // 5. Check for UTF-16BE BOM (\uFEFF or \xFE\xFF / þÿ)
    if (cleaned.length >= 2 &&
        (cleaned.startsWith('\uFEFF') ||
         (cleaned.codeUnitAt(0) == 0xFE && cleaned.codeUnitAt(1) == 0xFF))) {
      final start = cleaned.startsWith('\uFEFF') ? 1 : 2;
      final codeUnits = <int>[];
      for (int i = start; i + 1 < cleaned.length; i += 2) {
        final hi = cleaned.codeUnitAt(i) & 0xFF;
        final lo = cleaned.codeUnitAt(i + 1) & 0xFF;
        codeUnits.add((hi << 8) | lo);
      }
      return fixEncodingErrors(String.fromCharCodes(codeUnits));
    }

    // 6. Check for UTF-16BE without BOM (alternating zero bytes)
    if (cleaned.length >= 4 &&
        ((cleaned.codeUnitAt(0) == 0 && cleaned.codeUnitAt(2) == 0) ||
         (cleaned.codeUnitAt(1) == 0 && cleaned.codeUnitAt(3) == 0))) {
      final isBE = cleaned.codeUnitAt(0) == 0;
      final codeUnits = <int>[];
      for (int i = 0; i + 1 < cleaned.length; i += 2) {
        final c1 = cleaned.codeUnitAt(i) & 0xFF;
        final c2 = cleaned.codeUnitAt(i + 1) & 0xFF;
        codeUnits.add(isBE ? ((c1 << 8) | c2) : ((c2 << 8) | c1));
      }
      return fixEncodingErrors(String.fromCharCodes(codeUnits));
    }

    // 7. If the text is raw UTF-8 stored as byte values (codes 0..255)
    if (cleaned.codeUnits.any((c) => c > 127 && c <= 255)) {
      try {
        final bytes = cleaned.codeUnits.map((c) => c & 0xFF).toList();
        final decoded = utf8.decode(bytes, allowMalformed: false);
        if (decoded.isNotEmpty) {
          return fixEncodingErrors(decoded);
        }
      } catch (_) {}
    }

    // 8. Apply PDFDocEncoding special characters (0x80-0x9F, including dashes – and —)
    final sb = StringBuffer();
    for (int i = 0; i < cleaned.length; i++) {
      final cu = cleaned.codeUnitAt(i);
      final mapped = _pdfDocEncodingMap[cu];
      if (mapped != null) {
        sb.write(mapped);
      } else {
        sb.writeCharCode(cu);
      }
    }
    cleaned = sb.toString();

    return fixEncodingErrors(cleaned);
  }
}
