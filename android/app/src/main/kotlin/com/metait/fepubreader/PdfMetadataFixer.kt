package com.metait.fepubreader

import android.content.Context
import android.net.Uri
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDDocumentInformation
import org.mozilla.universalchardet.UniversalDetector
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

object PdfMetadataFixer {

    private var initialized = false

    fun init(context: Context) {
        if (!initialized) {
            PDFBoxResourceLoader.init(context)
            initialized = true
        }
    }

    /**
     * Detects and decodes double-encoded mojibake text (e.g. UTF-8 misinterpreted as Windows-1252).
     * Example: "Ã¤" -> "ä", "Ã¶" -> "ö", "Ã¥" -> "å", "â€“" -> "–".
     */
    fun korjaaMojibake(teksti: String): String {
        if (!teksti.contains("Ã") && !teksti.contains("â€") && !teksti.contains("Â")) {
            return teksti
        }
        try {
            val win1252 = Charset.forName("windows-1252")
            val bytes = teksti.toByteArray(win1252)
            val decoder = StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            val decoded = decoder.decode(ByteBuffer.wrap(bytes)).toString()
            if (decoded.isNotEmpty() && !decoded.contains("\uFFFD")) {
                return decoded
            }
        } catch (_: Exception) {}
        return teksti
    }

    /**
     * Detects the character encoding of raw bytes using juniversalchardet and
     * a fallback tuned for Finnish content.
     */
    fun tunnistaJaDekoodaa(rawBytes: ByteArray?, fallbackCharsetName: String? = null): Pair<String, String>? {
        if (rawBytes == null || rawBytes.isEmpty()) return null

        // 1. Check whether the text starts with a UTF-16BE BOM (FE FF)
        if (rawBytes.size >= 2 && rawBytes[0] == 0xFE.toByte() && rawBytes[1] == 0xFF.toByte()) {
            val text = String(rawBytes, 2, rawBytes.size - 2, StandardCharsets.UTF_16BE)
            return Pair(cleanText(korjaaMojibake(text)), "UTF-16BE")
        }

        // 2. Check whether the text starts with a UTF-8 BOM (EF BB BF)
        if (rawBytes.size >= 3 &&
            rawBytes[0] == 0xEF.toByte() &&
            rawBytes[1] == 0xBB.toByte() &&
            rawBytes[2] == 0xBF.toByte()
        ) {
            val text = String(rawBytes, 3, rawBytes.size - 3, StandardCharsets.UTF_8)
            return Pair(cleanText(korjaaMojibake(text)), "UTF-8")
        }

        // 3. Check whether the text is UTF-16 without a BOM (alternating zero bytes)
        if (rawBytes.size >= 4 &&
            ((rawBytes[0] == 0.toByte() && rawBytes[2] == 0.toByte()) ||
             (rawBytes[1] == 0.toByte() && rawBytes[3] == 0.toByte()))
        ) {
            val isBE = rawBytes[0] == 0.toByte()
            val charset = if (isBE) StandardCharsets.UTF_16BE else StandardCharsets.UTF_16LE
            val text = String(rawBytes, charset)
            return Pair(cleanText(korjaaMojibake(text)), charset.name())
        }

        // 4. If a common charset was already detected for the whole document from the combined sample:
        if (fallbackCharsetName != null && fallbackCharsetName.isNotEmpty()) {
            try {
                val charset = Charset.forName(fallbackCharsetName)
                val text = String(rawBytes, charset)
                return Pair(cleanText(korjaaMojibake(text)), fallbackCharsetName)
            } catch (_: Exception) {}
        }

        // 5. Use the juniversalchardet UniversalDetector library
        val detector = UniversalDetector(null)
        detector.handleData(rawBytes, 0, rawBytes.size)
        detector.dataEnd()
        val detectedCharsetName = detector.detectedCharset
        detector.reset()

        if (detectedCharsetName != null) {
            try {
                val charset = Charset.forName(detectedCharsetName)
                val text = String(rawBytes, charset)
                return Pair(cleanText(korjaaMojibake(text)), detectedCharsetName)
            } catch (_: Exception) {}
        }

        // 6. Fallbacks for short texts:
        // First try valid UTF-8
        try {
            val utf8Decoder = StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            val byteBuffer = ByteBuffer.wrap(rawBytes)
            val charBuffer = utf8Decoder.decode(byteBuffer)
            val text = charBuffer.toString()
            return Pair(cleanText(korjaaMojibake(text)), "UTF-8 (fallback)")
        } catch (_: Exception) {}

        // Try Windows-1252 / ISO-8859-1 (very common for Finnish PDF files)
        try {
            val win1252 = Charset.forName("windows-1252")
            val text = String(rawBytes, win1252)
            return Pair(cleanText(korjaaMojibake(text)), "WINDOWS-1252 (fallback)")
        } catch (_: Exception) {}

        return Pair(cleanText(korjaaMojibake(String(rawBytes, StandardCharsets.ISO_8859_1))), "ISO-8859-1")
    }

    private fun cleanText(text: String): String {
        return text.replace("\u0000", "")
            .replace(Regex("""\s+"""), " ")
            .trim()
    }

    /**
     * Finds the most likely charset from a combined byte sample using juniversalchardet.
     */
    private fun detectCommonCharset(sampleBytes: ByteArray): String? {
        if (sampleBytes.isEmpty()) return null
        val detector = UniversalDetector(null)
        detector.handleData(sampleBytes, 0, sampleBytes.size)
        detector.dataEnd()
        val detected = detector.detectedCharset
        detector.reset()
        return detected
    }

    /**
     * Lightweight reader for XMP metadata (Dublin Core and Adobe XML) without heavy extra libraries.
     */
    private fun readXmpMetadata(document: PDDocument): Map<String, String> {
        val results = mutableMapOf<String, String>()
        try {
            val catalog = document.documentCatalog ?: return results
            val metadata = catalog.metadata ?: return results
            val inputStream = metadata.createInputStream() ?: return results
            val xmlText = inputStream.bufferedReader(StandardCharsets.UTF_8).use { it.readText() }
            if (xmlText.isEmpty()) return results

            // dc:title
            val titleMatch = Regex("""<dc:title>[\s\S]*?<rdf:li[^>]*>(.*?)</rdf:li>[\s\S]*?</dc:title>""", RegexOption.IGNORE_CASE)
                .find(xmlText)
            if (titleMatch != null) {
                results["title"] = cleanText(korjaaMojibake(unescapeXmlEntities(titleMatch.groupValues[1])))
            }

            // dc:creator (author)
            val creatorMatch = Regex("""<dc:creator>[\s\S]*?<rdf:li[^>]*>(.*?)</rdf:li>[\s\S]*?</dc:creator>""", RegexOption.IGNORE_CASE)
                .find(xmlText)
            if (creatorMatch != null) {
                results["author"] = cleanText(korjaaMojibake(unescapeXmlEntities(creatorMatch.groupValues[1])))
            }

            // dc:publisher
            val pubMatch = Regex("""<dc:publisher>[\s\S]*?<rdf:li[^>]*>(.*?)</rdf:li>[\s\S]*?</dc:publisher>""", RegexOption.IGNORE_CASE)
                .find(xmlText)
            if (pubMatch != null) {
                results["publisher"] = cleanText(korjaaMojibake(unescapeXmlEntities(pubMatch.groupValues[1])))
            }

            // dc:date
            val dateMatch = Regex("""<dc:date>[\s\S]*?<rdf:li[^>]*>(.*?)</rdf:li>[\s\S]*?</dc:date>""", RegexOption.IGNORE_CASE)
                .find(xmlText) ?: Regex("""<xmp:CreateDate>(.*?)</xmp:CreateDate>""", RegexOption.IGNORE_CASE).find(xmlText)
            if (dateMatch != null) {
                results["date"] = dateMatch.groupValues[1].trim()
            }

            // dc:subject (tags / keywords)
            val subjectMatches = Regex("""<dc:subject>[\s\S]*?<rdf:Bag>([\s\S]*?)</rdf:Bag>[\s\S]*?</dc:subject>""", RegexOption.IGNORE_CASE)
                .find(xmlText)
            if (subjectMatches != null) {
                val lis = Regex("""<rdf:li[^>]*>(.*?)</rdf:li>""", RegexOption.IGNORE_CASE)
                    .findAll(subjectMatches.groupValues[1])
                    .map { unescapeXmlEntities(it.groupValues[1]).trim() }
                    .filter { it.isNotEmpty() }
                    .joinToString(", ")
                if (lis.isNotEmpty()) {
                    results["keywords"] = lis
                }
            }

            // dc:language or xml:lang language metadata
            val langMatch = Regex("""<dc:language>[\s\S]*?<rdf:li[^>]*>(.*?)</rdf:li>[\s\S]*?</dc:language>""", RegexOption.IGNORE_CASE)
                .find(xmlText) ?: Regex("""xml:lang=["'](.*?)["']""", RegexOption.IGNORE_CASE).find(xmlText)
            if (langMatch != null) {
                val rawLang = langMatch.groupValues[1].trim().lowercase()
                if (rawLang.isNotEmpty() && rawLang != "x-default") {
                    results["language"] = rawLang
                }
            }
        } catch (_: Exception) {}
        return results
    }

    private fun unescapeXmlEntities(text: String): String {
        return text.replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&apos;", "'")
            .replace(Regex("""&#(\d+);""")) {
                val code = it.groupValues[1].toIntOrNull()
                if (code != null) code.toChar().toString() else it.value
            }
    }

    /**
     * Infers the language code (e.g. fi, sv, en) from Nordic diacritics or common words.
     */
    private fun inferLanguageFromText(text: String): String? {
        val lower = text.lowercase()
        val hasScandic = lower.contains('ä') || lower.contains('ö')
        val hasAring = lower.contains('å')

        if (hasAring && (lower.contains(" och ") || lower.contains(" för ") || lower.contains(" av "))) {
            return "sv"
        }
        if (hasScandic && (lower.contains(" ja ") || lower.contains(" on ") || lower.contains(" ei ") || lower.contains(" kuin "))) {
            return "fi"
        }
        if (lower.contains(" the ") || lower.contains(" and ") || lower.contains(" of ") || lower.contains(" with ")) {
            return "en"
        }
        if (hasScandic) {
            return "fi"
        }
        return null
    }

    /**
     * Runs an advanced PDFBox and juniversalchardet metadata extraction query:
     * 1. Collects raw bytes from COSDictionary (COSName.TITLE, COSName.AUTHOR, CREATOR, KEYWORDS, SUBJECT).
     * 2. Combines bytes into a single sample so juniversalchardet can detect the charset even for short fields.
     * 3. Reads and merges XMP metadata (UTF-8 Dublin Core).
     * 4. Detects the book language (/Lang field or XMP dc:language).
     * 5. Decodes any mojibake errors.
     * 6. If saving is requested, writes the fixed metadata back in standard UTF-16BE format.
     */
    fun suoritaMetaErikoiskysely(
        context: Context,
        tiedostoPolku: String,
        tallennaTakaisinPdfTiedostoon: Boolean = false
    ): Map<String, Any?> {
        init(context)

        val isSafUri = tiedostoPolku.startsWith("content://")
        val safUri: Uri? = if (isSafUri) Uri.parse(tiedostoPolku) else null
        val file: File? = if (!isSafUri) File(tiedostoPolku) else null

        if (!isSafUri && (file == null || !file.exists() || !file.canRead())) {
            return mapOf(
                "success" to false,
                "error" to "File not found or not readable: $tiedostoPolku"
            )
        }

        var document: PDDocument? = null
        try {
            document = if (isSafUri && safUri != null) {
                context.contentResolver.openInputStream(safUri)?.use { input ->
                    PDDocument.load(input)
                } ?: return mapOf(
                    "success" to false,
                    "error" to "Could not open SAF file for reading: $tiedostoPolku"
                )
            } else {
                PDDocument.load(file!!)
            }
            val info: PDDocumentInformation = document.documentInformation ?: PDDocumentInformation()
            val cosDict: COSDictionary = info.cosObject

            // 1. Collect raw bytes from COSDictionary
            val titleItem = cosDict.getItem(COSName.TITLE) as? COSString
            val authorItem = cosDict.getItem(COSName.AUTHOR) as? COSString
            val creatorItem = (cosDict.getItem(COSName.CREATOR) ?: cosDict.getItem(COSName.PRODUCER)) as? COSString
            val kwItem = cosDict.getItem(COSName.KEYWORDS) as? COSString
            val subjectItem = cosDict.getItem(COSName.SUBJECT) as? COSString

            // 2. Combined byte sample for statistical charset detection (skips BOM bytes)
            val combinedStream = ByteArrayOutputStream()
            listOf(titleItem, authorItem, creatorItem, kwItem, subjectItem).forEach { item ->
                if (item != null) {
                    val bytes = item.bytes
                    // Only include if there is no UTF-16BE BOM (FE FF)
                    if (bytes.size >= 2 && !(bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte())) {
                        combinedStream.write(bytes)
                        combinedStream.write(' '.code)
                    }
                }
            }
            val combinedSample = combinedStream.toByteArray()
            val commonDetectedCharset = detectCommonCharset(combinedSample)

            var detectedTitle: String? = null
            var detectedAuthor: String? = null
            var detectedPublisher: String? = null
            var detectedKeywords: String? = null
            var usedCharset: String? = commonDetectedCharset

            // Decode title
            if (titleItem != null) {
                val pair = tunnistaJaDekoodaa(titleItem.bytes, commonDetectedCharset)
                if (pair != null) {
                    detectedTitle = pair.first
                    if (usedCharset == null) usedCharset = pair.second
                }
            }

            // Decode author
            if (authorItem != null) {
                val pair = tunnistaJaDekoodaa(authorItem.bytes, commonDetectedCharset)
                if (pair != null) {
                    detectedAuthor = pair.first
                    if (usedCharset == null) usedCharset = pair.second
                }
            }

            // Decode publisher / creator
            if (creatorItem != null) {
                val pair = tunnistaJaDekoodaa(creatorItem.bytes, commonDetectedCharset)
                if (pair != null) {
                    detectedPublisher = pair.first
                    if (usedCharset == null) usedCharset = pair.second
                }
            }

            // Decode keywords
            if (kwItem != null) {
                val pair = tunnistaJaDekoodaa(kwItem.bytes, commonDetectedCharset)
                if (pair != null) {
                    detectedKeywords = pair.first
                }
            }

            // 3. Read XMP metadata and fill in missing fields
            val xmpData = readXmpMetadata(document)
            if (detectedTitle.isNullOrEmpty() && !xmpData["title"].isNullOrEmpty()) {
                detectedTitle = xmpData["title"]
                if (usedCharset == null) usedCharset = "UTF-8 (XMP)"
            }
            if (detectedAuthor.isNullOrEmpty() && !xmpData["author"].isNullOrEmpty()) {
                detectedAuthor = xmpData["author"]
            }
            if (detectedPublisher.isNullOrEmpty() && !xmpData["publisher"].isNullOrEmpty()) {
                detectedPublisher = xmpData["publisher"]
            }
            if (detectedKeywords.isNullOrEmpty() && !xmpData["keywords"].isNullOrEmpty()) {
                detectedKeywords = xmpData["keywords"]
            }

            // 4. Determine language (/Lang field, XMP, or text content)
            var detectedLanguage: String? = null
            try {
                val catalog = document.documentCatalog
                if (catalog != null) {
                    val langStr = catalog.language
                    if (!langStr.isNullOrEmpty()) {
                        detectedLanguage = langStr.trim().lowercase()
                    }
                }
            } catch (_: Exception) {}

            if (detectedLanguage.isNullOrEmpty()) {
                detectedLanguage = xmpData["language"]
            }
            if (detectedLanguage.isNullOrEmpty()) {
                val combinedText = listOfNotNull(detectedTitle, detectedAuthor, detectedKeywords).joinToString(" ")
                detectedLanguage = inferLanguageFromText(combinedText)
            }

            // Normalize language code (e.g. fi-fi -> fi)
            if (!detectedLanguage.isNullOrEmpty()) {
                val parts = detectedLanguage.split(Regex("""[-_]"""))
                if (parts.isNotEmpty() && parts[0].length == 2) {
                    detectedLanguage = parts[0]
                }
            }

            // 5. Publish year / date
            var publishYear = 0
            var publishDateText: String? = null
            try {
                val cal = info.creationDate
                if (cal != null) {
                    publishYear = cal.get(java.util.Calendar.YEAR)
                    publishDateText = publishYear.toString()
                }
            } catch (_: Exception) {}

            if (publishYear == 0 && !xmpData["date"].isNullOrEmpty()) {
                val dateStr = xmpData["date"]!!
                val yearMatch = Regex("""\b(19\d\d|20\d\d)\b""").find(dateStr)
                if (yearMatch != null) {
                    publishYear = yearMatch.value.toInt()
                    publishDateText = publishYear.toString()
                } else {
                    publishDateText = dateStr
                }
            }

            // 6. Save back to the PDF file in UTF-16BE standard format
            var savedToPdf = false
            if (tallennaTakaisinPdfTiedostoon) {
                try {
                    var changed = false
                    if (!detectedTitle.isNullOrEmpty()) {
                        info.title = detectedTitle
                        changed = true
                    }
                    if (!detectedAuthor.isNullOrEmpty()) {
                        info.author = detectedAuthor
                        changed = true
                    }
                    if (!detectedPublisher.isNullOrEmpty()) {
                        info.creator = detectedPublisher
                        changed = true
                    }
                    if (!detectedKeywords.isNullOrEmpty()) {
                        info.keywords = detectedKeywords
                        changed = true
                    }

                    if (changed) {
                        document.documentInformation = info
                        if (isSafUri && safUri != null) {
                            val tempOut = File.createTempFile("pdfbox_meta_", ".pdf", context.cacheDir)
                            try {
                                document.save(tempOut)
                                context.contentResolver.openOutputStream(safUri, "wt")?.use { out ->
                                    FileInputStream(tempOut).use { input ->
                                        input.copyTo(out, bufferSize = 64 * 1024)
                                        out.flush()
                                    }
                                    savedToPdf = true
                                }
                            } finally {
                                if (tempOut.exists()) tempOut.delete()
                            }
                        } else if (file != null) {
                            document.save(file)
                            savedToPdf = true
                        }
                    }
                } catch (_: Exception) {}
            }

            val tagsList = detectedKeywords?.split(Regex("""[,;]"""))
                ?.map { it.trim() }
                ?.filter { it.isNotEmpty() }
                ?: emptyList()

            return mapOf(
                "success" to true,
                "title" to (detectedTitle ?: ""),
                "author" to (detectedAuthor ?: ""),
                "publisher" to (detectedPublisher ?: ""),
                "publishDateText" to (publishDateText ?: ""),
                "publishYear" to publishYear,
                "tags" to tagsList,
                "detectedCharset" to (usedCharset ?: "Unknown"),
                "language" to (detectedLanguage ?: ""),
                "savedToPdf" to savedToPdf
            )
        } catch (e: Exception) {
            return mapOf(
                "success" to false,
                "error" to (e.message ?: "Unknown error during PDFBox processing")
            )
        } finally {
            try {
                document?.close()
            } catch (_: Exception) {}
        }
    }
}
