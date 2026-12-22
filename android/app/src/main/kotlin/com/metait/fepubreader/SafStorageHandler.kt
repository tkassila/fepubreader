package com.metait.fepubreader

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * Reusable Android SAF (Storage Access Framework) handler.
 *
 * Supports fast directory listing (ContentResolver.query + DocumentsContract),
 * atomic file writes (.part -> rename) without (1) duplicates,
 * reading as bytes or directly into a local cache copy, and deletion.
 *
 * Can be used as-is in both reading and /Books-writing Flutter apps.
 */
class SafStorageHandler(
    private val activity: Activity,
    messenger: BinaryMessenger
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.metait.fepubreader/book_storage"
        const val REQUEST_CODE_OPEN_TREE = 47291
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val executor = Executors.newCachedThreadPool()
    private var pendingTreeResult: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        executor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAndroidSdkInt" -> {
                result.success(Build.VERSION.SDK_INT)
            }

            "pickDirectory" -> {
                val initialRelativePath = call.argument<String>("initialRelativePath") ?: "Books"
                startPickDirectory(initialRelativePath, result)
            }

            "hasPersistedUriPermission" -> {
                val treeUriStr = call.argument<String>("treeUri")
                if (treeUriStr.isNullOrEmpty()) {
                    result.success(false)
                    return
                }
                result.success(hasPersistedPermission(treeUriStr))
            }

            "releaseUriPermission" -> {
                val treeUriStr = call.argument<String>("treeUri")
                if (!treeUriStr.isNullOrEmpty()) {
                    try {
                        val uri = Uri.parse(treeUriStr)
                        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        activity.contentResolver.releasePersistableUriPermission(uri, flags)
                    } catch (_: Exception) {}
                }
                result.success(true)
            }

            "listFiles" -> {
                val treeUriStr = call.argument<String>("treeUri")
                val extensions = call.argument<List<String>>("extensions")
                    ?.map { it.lowercase() }
                    ?: emptyList()
                if (treeUriStr.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "treeUri is missing", null)
                    return
                }
                executor.execute {
                    try {
                        val files = listFilesRecursively(Uri.parse(treeUriStr), extensions)
                        activity.runOnUiThread { result.success(files) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_LIST_ERROR", e.message, null) }
                    }
                }
            }

            "exists" -> {
                val treeUriStr = call.argument<String>("treeUri")
                val fileName = call.argument<String>("fileName")
                if (treeUriStr.isNullOrEmpty() || fileName.isNullOrEmpty()) {
                    result.success(null)
                    return
                }
                executor.execute {
                    try {
                        val existingUri = findChildDocumentUri(Uri.parse(treeUriStr), fileName)
                        activity.runOnUiThread { result.success(existingUri?.toString()) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_EXISTS_ERROR", e.message, null) }
                    }
                }
            }

            "getDocumentInfo" -> {
                val documentUriStr = call.argument<String>("documentUri")
                if (documentUriStr.isNullOrEmpty()) {
                    result.success(mapOf("exists" to false))
                    return
                }
                executor.execute {
                    try {
                        val info = queryDocumentInfo(Uri.parse(documentUriStr))
                        activity.runOnUiThread { result.success(info) }
                    } catch (_: Exception) {
                        activity.runOnUiThread { result.success(mapOf("exists" to false)) }
                    }
                }
            }

            "readBytes" -> {
                val documentUriStr = call.argument<String>("documentUri")
                if (documentUriStr.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "documentUri is missing", null)
                    return
                }
                executor.execute {
                    try {
                        val bytes = readAllBytes(Uri.parse(documentUriStr))
                        activity.runOnUiThread { result.success(bytes) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_READ_ERROR", e.message, null) }
                    }
                }
            }

            "copyToLocalFile" -> {
                val documentUriStr = call.argument<String>("documentUri")
                val destPath = call.argument<String>("destPath")
                if (documentUriStr.isNullOrEmpty() || destPath.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "documentUri or destPath is missing", null)
                    return
                }
                executor.execute {
                    try {
                        copyUriToLocalFile(Uri.parse(documentUriStr), File(destPath))
                        activity.runOnUiThread { result.success(destPath) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_COPY_ERROR", e.message, null) }
                    }
                }
            }

            "writeFileFromLocal" -> {
                val treeUriStr = call.argument<String>("treeUri")
                val localSourcePath = call.argument<String>("localSourcePath")
                val fileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                val overwrite = call.argument<Boolean>("overwrite") ?: false
                if (treeUriStr.isNullOrEmpty() || localSourcePath.isNullOrEmpty() || fileName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "Required parameters are missing", null)
                    return
                }
                executor.execute {
                    try {
                        val sourceFile = File(localSourcePath)
                        if (!sourceFile.exists()) {
                            activity.runOnUiThread {
                                result.error("SOURCE_NOT_FOUND", "Source file not found: $localSourcePath", null)
                            }
                            return@execute
                        }
                        val writtenUri = writeToSafDirectory(
                            treeUri = Uri.parse(treeUriStr),
                            fileName = fileName,
                            mimeType = mimeType,
                            overwrite = overwrite
                        ) { out ->
                            FileInputStream(sourceFile).use { input ->
                                input.copyTo(out, bufferSize = 64 * 1024)
                            }
                        }
                        activity.runOnUiThread { result.success(writtenUri?.toString()) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_WRITE_ERROR", e.message, null) }
                    }
                }
            }

            "writeBytes" -> {
                val treeUriStr = call.argument<String>("treeUri")
                val bytes = call.argument<ByteArray>("bytes")
                val fileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                val overwrite = call.argument<Boolean>("overwrite") ?: false
                if (treeUriStr.isNullOrEmpty() || bytes == null || fileName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "Required parameters are missing", null)
                    return
                }
                executor.execute {
                    try {
                        val writtenUri = writeToSafDirectory(
                            treeUri = Uri.parse(treeUriStr),
                            fileName = fileName,
                            mimeType = mimeType,
                            overwrite = overwrite
                        ) { out ->
                            out.write(bytes)
                        }
                        activity.runOnUiThread { result.success(writtenUri?.toString()) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_WRITE_ERROR", e.message, null) }
                    }
                }
            }

            "deleteDocument" -> {
                val documentUriStr = call.argument<String>("documentUri")
                if (documentUriStr.isNullOrEmpty()) {
                    result.success(false)
                    return
                }
                executor.execute {
                    try {
                        val deleted = DocumentsContract.deleteDocument(
                            activity.contentResolver,
                            Uri.parse(documentUriStr)
                        )
                        activity.runOnUiThread { result.success(deleted) }
                    } catch (_: Exception) {
                        activity.runOnUiThread { result.success(false) }
                    }
                }
            }

            "clearDirectory" -> {
                val treeUriStr = call.argument<String>("treeUri")
                val extensions = call.argument<List<String>>("extensions")
                    ?.map { it.lowercase() }
                    ?: emptyList()
                if (treeUriStr.isNullOrEmpty()) {
                    result.success(0)
                    return
                }
                executor.execute {
                    try {
                        val files = listFilesRecursively(Uri.parse(treeUriStr), extensions)
                        var deletedCount = 0
                        for (item in files) {
                            val uriStr = item["uri"] as? String ?: continue
                            try {
                                if (DocumentsContract.deleteDocument(activity.contentResolver, Uri.parse(uriStr))) {
                                    deletedCount++
                                }
                            } catch (_: Exception) {}
                        }
                        activity.runOnUiThread { result.success(deletedCount) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("SAF_CLEAR_ERROR", e.message, null) }
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun startPickDirectory(initialRelativePath: String, result: MethodChannel.Result) {
        if (pendingTreeResult != null) {
            result.error("PICKER_ACTIVE", "Directory picker is already open", null)
            return
        }
        pendingTreeResult = result

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && initialRelativePath.isNotEmpty()) {
                try {
                    val cleanRel = initialRelativePath.trim('/')
                    val initialUri = DocumentsContract.buildDocumentUri(
                        "com.android.externalstorage.documents",
                        "primary:$cleanRel"
                    )
                    putExtra(DocumentsContract.EXTRA_INITIAL_URI, initialUri)
                } catch (_: Exception) {}
            }
        }

        try {
            activity.startActivityForResult(intent, REQUEST_CODE_OPEN_TREE)
        } catch (e: Exception) {
            pendingTreeResult = null
            result.error("PICKER_ERROR", e.message, null)
        }
    }

    /**
     * Called from MainActivity.onActivityResult.
     * Returns true if the result belonged to SafStorageHandler.
     */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_OPEN_TREE) return false
        val pending = pendingTreeResult
        pendingTreeResult = null

        if (pending == null) return true

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            pending.success(null)
            return true
        }

        val treeUri = data.data!!
        try {
            val takeFlags = (data.flags and
                (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION))
                .let { if (it == 0) Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION else it }
            activity.contentResolver.takePersistableUriPermission(treeUri, takeFlags)
            pending.success(treeUri.toString())
        } catch (e: Exception) {
            // On some devices only read permission succeeds; retry with read-only permission
            try {
                activity.contentResolver.takePersistableUriPermission(
                    treeUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
                pending.success(treeUri.toString())
            } catch (e2: Exception) {
                pending.error("PERMISSION_ERROR", e2.message ?: e.message, null)
            }
        }
        return true
    }

    private fun hasPersistedPermission(treeUriStr: String): Boolean {
        return try {
            val target = Uri.parse(treeUriStr)
            activity.contentResolver.persistedUriPermissions.any { perm ->
                perm.uri == target && perm.isReadPermission
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun listFilesRecursively(
        treeUri: Uri,
        extensions: List<String>
    ): List<Map<String, Any>> {
        val results = mutableListOf<Map<String, Any>>()
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        val resolver = activity.contentResolver

        fun traverse(parentDocId: String, prefixPath: String) {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                DocumentsContract.Document.COLUMN_SIZE
            )

            resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val modIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)

                while (cursor.moveToNext()) {
                    val docId = if (idIdx >= 0) cursor.getString(idIdx) else continue
                    val name = if (nameIdx >= 0) cursor.getString(nameIdx) ?: "" else ""
                    val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
                    val lastMod = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                    val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else 0L

                    if (name.isEmpty() || name.startsWith(".")) continue
                    val relPath = if (prefixPath.isEmpty()) name else "$prefixPath/$name"

                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        traverse(docId, relPath)
                    } else {
                        val lower = name.lowercase()
                        // Skip incomplete temporary write files (.part / .tmp)
                        if (lower.endsWith(".part") || lower.endsWith(".tmp")) continue
                        if (extensions.isNotEmpty() && extensions.none { lower.endsWith(it) }) continue

                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                        results.add(
                            mapOf(
                                "uri" to docUri.toString(),
                                "name" to name,
                                "relativePath" to relPath,
                                "mimeType" to mime,
                                "lastModified" to lastMod,
                                "size" to size
                            )
                        )
                    }
                }
            }
        }

        traverse(rootDocId, "")
        return results
    }

    private fun findChildDocumentUri(treeUri: Uri, targetName: String): Uri? {
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, rootDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME
        )

        activity.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            while (cursor.moveToNext()) {
                val name = if (nameIdx >= 0) cursor.getString(nameIdx) ?: "" else ""
                if (name.equals(targetName, ignoreCase = true)) {
                    val docId = if (idIdx >= 0) cursor.getString(idIdx) else null
                    if (docId != null) {
                        return DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    }
                }
            }
        }
        return null
    }

    private fun queryDocumentInfo(documentUri: Uri): Map<String, Any?> {
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        activity.contentResolver.query(documentUri, projection, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val modIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                return mapOf(
                    "exists" to true,
                    "name" to (if (nameIdx >= 0) cursor.getString(nameIdx) ?: "" else ""),
                    "lastModified" to (if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L),
                    "size" to (if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else 0L),
                    "mimeType" to (if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else "")
                )
            }
        }
        return mapOf("exists" to false)
    }

    private fun readAllBytes(documentUri: Uri): ByteArray {
        val resolver: ContentResolver = activity.contentResolver
        resolver.openInputStream(documentUri)?.use { input ->
            val buffer = ByteArrayOutputStream()
            input.copyTo(buffer, bufferSize = 64 * 1024)
            return buffer.toByteArray()
        } ?: throw IllegalStateException("Could not open file for reading: $documentUri")
    }

    private fun copyUriToLocalFile(documentUri: Uri, destFile: File) {
        destFile.parentFile?.mkdirs()
        val tempFile = File(destFile.parentFile, "${destFile.name}.part")
        try {
            activity.contentResolver.openInputStream(documentUri)?.use { input ->
                FileOutputStream(tempFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                    output.flush()
                }
            } ?: throw IllegalStateException("Could not read SAF file: $documentUri")

            if (destFile.exists()) {
                destFile.delete()
            }
            if (!tempFile.renameTo(destFile)) {
                tempFile.copyTo(destFile, overwrite = true)
                tempFile.delete()
            }
        } catch (e: Exception) {
            if (tempFile.exists()) tempFile.delete()
            throw e
        }
    }

    /**
     * Writes a file safely into a SAF directory:
     * - If the file already exists and overwrite=false -> returns null (does not create a (1) duplicate).
     * - If the file already exists and overwrite=true -> overwrites the existing URI.
     * - A new file is written with a .part suffix first and renamed once writing completes.
     */
    private fun writeToSafDirectory(
        treeUri: Uri,
        fileName: String,
        mimeType: String,
        overwrite: Boolean,
        writer: (java.io.OutputStream) -> Unit
    ): Uri? {
        val resolver = activity.contentResolver
        val existingUri = findChildDocumentUri(treeUri, fileName)
        if (existingUri != null) {
            if (!overwrite) {
                return null
            }
            resolver.openOutputStream(existingUri, "wt")?.use { out ->
                writer(out)
                out.flush()
            } ?: throw IllegalStateException("Could not open existing SAF file for writing")
            return existingUri
        }

        val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )

        val tempName = "$fileName.part"
        var createdUri: Uri? = null
        try {
            // Write with a .part suffix first so other apps do not read an incomplete file
            createdUri = DocumentsContract.createDocument(
                resolver,
                parentDocUri,
                "application/octet-stream",
                tempName
            )
            if (createdUri != null) {
                resolver.openOutputStream(createdUri, "wt")?.use { out ->
                    writer(out)
                    out.flush()
                } ?: throw IllegalStateException("Could not open SAF output stream")

                // Rename the completed file to its final name
                try {
                    val renamed = DocumentsContract.renameDocument(resolver, createdUri, fileName)
                    if (renamed != null) {
                        return renamed
                    }
                } catch (_: Exception) {
                    // If the provider does not support renameDocument, delete .part and write directly
                    try {
                        DocumentsContract.deleteDocument(resolver, createdUri)
                    } catch (_: Exception) {}
                    createdUri = null
                }
            }
        } catch (e: Exception) {
            if (createdUri != null) {
                try {
                    DocumentsContract.deleteDocument(resolver, createdUri)
                } catch (_: Exception) {}
            }
            throw e
        }

        // Fallback: create directly with the final name
        val directUri = DocumentsContract.createDocument(resolver, parentDocUri, mimeType, fileName)
            ?: throw IllegalStateException("Failed to create SAF file: $fileName")
        try {
            resolver.openOutputStream(directUri, "wt")?.use { out ->
                writer(out)
                out.flush()
            } ?: throw IllegalStateException("Could not open SAF output stream")
            return directUri
        } catch (e: Exception) {
            try {
                DocumentsContract.deleteDocument(resolver, directUri)
            } catch (_: Exception) {}
            throw e
        }
    }
}
