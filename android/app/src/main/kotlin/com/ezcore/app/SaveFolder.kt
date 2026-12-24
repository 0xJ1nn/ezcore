package com.ezcore.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors

/// The folder the user chose for their saves, on the `ezcore/savefolder`
/// channel. Android gives out such a folder as a document tree, not as a path,
/// so every file is looked up by name through its provider.
class SaveFolder(private val activity: Activity, messenger: BinaryMessenger) {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var picking: MethodChannel.Result? = null

    init {
        MethodChannel(messenger, "ezcore/savefolder").setMethodCallHandler { call, result ->
            if (call.method == "pick") {
                pick(result)
                return@setMethodCallHandler
            }
            val grant = call.argument<String>("grant")
            val path = call.argument<String>("path")
            val bytes = call.argument<ByteArray>("bytes")
            io.execute {
                try {
                    val tree = Uri.parse(grant!!)
                    val steps = path!!.split('/')
                    val answer: Any? = when (call.method) {
                        "list" -> find(tree, steps)?.let { children(tree, it).keys.toList() }
                            ?: emptyList<String>()
                        "read" -> find(tree, steps)?.let { read(tree, it) }
                        "write" -> write(tree, steps, bytes!!)
                        "delete" -> delete(tree, steps)
                        else -> throw IOException("Unknown method ${call.method}")
                    }
                    main.post { result.success(answer) }
                } catch (e: Exception) {
                    main.post { result.error("folder", e.message, null) }
                }
            }
        }
    }

    fun close() = io.shutdown()

    // --- files ---

    /// The names in a folder with their document ids. Throws when the provider
    /// does not answer: a folder that is away must not look empty.
    private fun children(tree: Uri, folder: String): Map<String, String> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, folder)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_DOCUMENT_ID)
        val cursor = activity.contentResolver.query(uri, columns, null, null, null)
            ?: throw IOException("The folder did not answer")
        return cursor.use {
            buildMap { while (it.moveToNext()) put(it.getString(0), it.getString(1)) }
        }
    }

    /// The document id at the end of [steps], or null when it is not there.
    private fun find(tree: Uri, steps: List<String>): String? {
        var id = DocumentsContract.getTreeDocumentId(tree)
        for (step in steps) id = children(tree, id)[step] ?: return null
        return id
    }

    private fun document(tree: Uri, id: String): Uri =
        DocumentsContract.buildDocumentUriUsingTree(tree, id)

    private fun read(tree: Uri, id: String): ByteArray {
        val input = activity.contentResolver.openInputStream(document(tree, id))
            ?: throw IOException("The file cannot be opened")
        return input.use { it.readBytes() }
    }

    private fun write(tree: Uri, steps: List<String>, bytes: ByteArray): Any? {
        var folder = DocumentsContract.getTreeDocumentId(tree)
        for (step in steps.dropLast(1)) {
            folder = children(tree, folder)[step]
                ?: create(tree, folder, DocumentsContract.Document.MIME_TYPE_DIR, step)
        }
        val id = children(tree, folder)[steps.last()]
            ?: create(tree, folder, "application/octet-stream", steps.last())
        // "wt": what was longer before must not leave its end behind.
        val output = activity.contentResolver.openOutputStream(document(tree, id), "wt")
            ?: throw IOException("The file cannot be written")
        output.use { it.write(bytes) }
        return null
    }

    private fun create(tree: Uri, folder: String, type: String, name: String): String {
        val made = DocumentsContract.createDocument(
            activity.contentResolver, document(tree, folder), type, name)
            ?: throw IOException("$name cannot be created")
        // A provider may have given it another name, under which no device
        // would look for it.
        return children(tree, folder)[name] ?: run {
            DocumentsContract.deleteDocument(activity.contentResolver, made)
            throw IOException("$name cannot be created")
        }
    }

    private fun delete(tree: Uri, steps: List<String>): Any? {
        find(tree, steps)?.let {
            DocumentsContract.deleteDocument(activity.contentResolver, document(tree, it))
        }
        return null
    }

    // --- the user's choice ---

    private fun pick(result: MethodChannel.Result) {
        picking?.success(null)
        picking = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            ACCESS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (e: Exception) {
            picking = null
            result.error("folder", e.message, null)
        }
    }

    /// True when the result was this picker's.
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = picking ?: return true
        picking = null
        val tree = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
        if (tree == null) {
            result.success(null)
            return true
        }
        try {
            // Without this the folder would be out of reach after a restart.
            activity.contentResolver.takePersistableUriPermission(tree, ACCESS)
        } catch (e: SecurityException) {
            result.error("folder", e.message, null)
            return true
        }
        io.execute {
            val name = try {
                nameOf(tree)
            } catch (_: Exception) {
                null
            }
            main.post {
                result.success(mapOf("grant" to tree.toString(), "name" to (name ?: "Your folder")))
            }
        }
        return true
    }

    private fun nameOf(tree: Uri): String? {
        val uri = document(tree, DocumentsContract.getTreeDocumentId(tree))
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        return activity.contentResolver.query(uri, columns, null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }

    private companion object {
        const val REQUEST = 0x5341 // 'SA'
        const val ACCESS = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    }
}
