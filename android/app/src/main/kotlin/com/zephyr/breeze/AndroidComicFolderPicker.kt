package com.zephyr.breeze

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.Executors

internal class AndroidComicFolderPicker(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "breeze.local_comic.folder")
    private val worker = Executors.newSingleThreadExecutor()
    private var pendingPick: MethodChannel.Result? = null
    private var selectedFolder: Uri? = null
    private var preparing = false
    private var closed = false
    // Owned by the worker, including cleanup queued after an in-flight copy.
    private var stagedFolder: File? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(result)
                "prepare" -> prepare(call, result)
                "release" -> {
                    release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun pick(result: MethodChannel.Result) {
        if (pendingPick != null || selectedFolder != null) {
            result.error("BUSY", "A comic folder is already open", null)
            return
        }
        pendingPick = result
        try {
            activity.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                REQUEST_CODE,
            )
        } catch (_: Exception) {
            pendingPick = null
            result.error("PICK_FAILED", "Cannot open the folder picker", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = pendingPick ?: return true
        pendingPick = null
        val folder = data?.data
        if (resultCode != Activity.RESULT_OK || folder == null) {
            result.success(null)
        } else if (!DocumentsContract.isTreeUri(folder)) {
            result.error("PICK_FAILED", "No document tree was returned", null)
        } else {
            selectedFolder = folder
            result.success(folder.toString())
        }
        return true
    }

    private fun prepare(call: MethodCall, result: MethodChannel.Result) {
        val folder = selectedFolder
        val limits = Limits(
            extensions = call.argument<List<String>>("extensions").orEmpty().toSet(),
            maxPages = call.argument<Number>("maxPages")?.toInt() ?: 0,
            maxDepth = call.argument<Number>("maxDepth")?.toInt() ?: 0,
            maxEntries = call.argument<Number>("maxEntries")?.toInt() ?: 0,
            maxImageBytes = call.argument<Number>("maxImageBytes")?.toLong() ?: 0L,
            maxBookBytes = call.argument<Number>("maxBookBytes")?.toLong() ?: 0L,
        )
        if (folder == null || preparing || !limits.isValid) {
            result.error("READ_FAILED", "Cannot read the selected comic folder", null)
            return
        }
        preparing = true
        worker.execute {
            try {
                val cache = Files.createTempDirectory(activity.cacheDir.toPath(), "comic-folder-").toFile()
                stagedFolder = cache
                val title = copyFolder(folder, cache, limits)
                activity.runOnUiThread {
                    if (!closed) result.success(mapOf("path" to cache.path, "title" to title))
                }
            } catch (error: Exception) {
                clearStaging()
                val code = if (error is FolderLimitExceeded) "TOO_LARGE" else "READ_FAILED"
                activity.runOnUiThread {
                    if (!closed) result.error(code, "Cannot import the selected comic folder", null)
                }
            }
        }
    }

    private fun copyFolder(tree: Uri, target: File, limits: Limits): String {
        val resolver = activity.contentResolver
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        val title = resolver.query(rootUri, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?.takeIf { it.isNotBlank() } ?: throw IOException("Missing directory name")

        var entries = 0
        var pages = 0
        var totalBytes = 0L
        val buffer = ByteArray(64 * 1024)
        fun walk(documentId: String, directory: File, depth: Int) {
            if (depth > limits.maxDepth) throw FolderLimitExceeded()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, documentId)
            val cursor = resolver.query(children, DOCUMENT_COLUMNS, null, null, null)
                ?: throw IOException("Cannot list the selected directory")
            cursor.use {
                while (it.moveToNext()) {
                    if (++entries > limits.maxEntries) throw FolderLimitExceeded()
                    val id = it.getString(0) ?: throw IOException("Missing document ID")
                    val name = it.getString(1) ?: throw IOException("Missing document name")
                    if (name.startsWith('.') || name == "__MACOSX") continue
                    if (name.isBlank() || name.any { ch -> ch == '/' || ch == '\\' || ch == '\u0000' }) {
                        throw IOException("Invalid document name")
                    }
                    val child = File(directory, name)
                    if (it.getString(2) == Document.MIME_TYPE_DIR) {
                        if (!child.mkdir()) throw IOException("Cannot stage the selected directory")
                        walk(id, child, depth + 1)
                    } else if (name.substringAfterLast('.', "").lowercase() in limits.extensions) {
                        if (++pages > limits.maxPages) throw FolderLimitExceeded()
                        if (!child.createNewFile()) throw IOException("Duplicate document name")
                        val fileUri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                        val stream = resolver.openInputStream(fileUri)
                            ?: throw IOException("Cannot read document")
                        stream.use { input ->
                            child.outputStream().use { output ->
                                var pageBytes = 0L
                                while (true) {
                                    val count = input.read(buffer)
                                    if (count < 0) break
                                    pageBytes += count
                                    totalBytes += count
                                    if (pageBytes > limits.maxImageBytes || totalBytes > limits.maxBookBytes) {
                                        throw FolderLimitExceeded()
                                    }
                                    output.write(buffer, 0, count)
                                }
                            }
                        }
                    }
                }
            }
        }

        walk(rootId, target, 0)
        return title
    }

    private fun clearStaging() {
        stagedFolder?.deleteRecursively()
        stagedFolder = null
    }

    private fun release() {
        selectedFolder = null
        preparing = false
        worker.execute(::clearStaging)
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        pendingPick = null
        release()
        worker.shutdown()
    }

    private data class Limits(
        val extensions: Set<String>,
        val maxPages: Int,
        val maxDepth: Int,
        val maxEntries: Int,
        val maxImageBytes: Long,
        val maxBookBytes: Long,
    ) {
        val isValid: Boolean
            get() = extensions.isNotEmpty() && maxPages > 0 && maxDepth > 0 && maxEntries > 0 &&
                maxImageBytes > 0 && maxBookBytes >= maxImageBytes
    }

    private class FolderLimitExceeded : IOException()

    private companion object {
        const val REQUEST_CODE = 1099
        val DOCUMENT_COLUMNS = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
        )
    }
}
