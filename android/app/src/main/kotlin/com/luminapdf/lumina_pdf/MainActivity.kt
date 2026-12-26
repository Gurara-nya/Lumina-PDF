package com.luminapdf.lumina_pdf

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.concurrent.Executors

/** Import provider streams off the platform thread; publish completed files in intent order. */
class MainActivity : FlutterActivity() {
    private data class PendingImport(
        val path: String,
        val migratedFrom: String? = null,
        val writableUri: String? = null,
        val page: Int? = null,
        val quote: String? = null,
        val paperbaseMarks: String? = null,
        val reloadIfOpen: Boolean = false,
    )

    private val imports = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val pending = ArrayDeque<PendingImport>()
    private var channel: MethodChannel? = null
    private var listening = false
    private var sending = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val outbound = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumina/open_file")
        channel = outbound
        outbound.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialFile" -> {
                    // Dart registers its handler before this handshake. A single delivery
                    // path also covers a slow first provider that completes after startup.
                    listening = true
                    result.success(null)
                    main.post(::deliverNext)
                }
                "writeBackUri" -> {
                    val localPath = call.argument<String>("path") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    imports.execute {
                        val ok = writeBackToProvider(localPath, uriStr)
                        main.post { result.success(ok) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        enqueue(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        enqueue(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        listening = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        imports.shutdown()
        super.onDestroy()
    }

    private fun enqueue(intent: Intent?) {
        val uris: List<Uri> = when (intent?.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
            )
            Intent.ACTION_SEND_MULTIPLE -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java) ?: emptyList()
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: emptyList()
            }
            else -> emptyList()
        }
        if (uris.isEmpty()) return
        val hasWriteGrant =
            ((intent?.flags ?: 0) and Intent.FLAG_GRANT_WRITE_URI_PERMISSION) != 0
        val requestedPage = intent?.getIntExtra("page_number", 0)?.takeIf { it > 0 }
        val requestedQuote = intent?.getStringExtra("quote")?.trim()?.takeIf { it.isNotEmpty() }
        val paperbaseMarks =
            intent?.getStringExtra("paperbase_marks")?.trim()?.takeIf { it.isNotEmpty() }

        for ((idx, uri) in uris.withIndex()) {
            imports.execute {
                try {
                    val pageForThis = if (idx == 0) requestedPage else null
                    val quoteForThis = if (idx == 0) requestedQuote else null
                    val marksForThis = if (idx == 0) paperbaseMarks else null
                    val imported = if (uri.scheme == "file") {
                        uri.path?.let {
                            PendingImport(
                                path = it,
                                page = pageForThis,
                                quote = quoteForThis,
                                paperbaseMarks = marksForThis,
                            )
                        }
                    } else {
                        importContent(
                            uri = uri,
                            hasWriteGrant = hasWriteGrant,
                            page = pageForThis,
                            quote = quoteForThis,
                            paperbaseMarks = marksForThis,
                        )
                    }
                    if (imported != null) main.post {
                        if (!isDestroyed) {
                            pending.addLast(imported)
                            deliverNext()
                        }
                    }
                } catch (_: Exception) {
                    main.post {
                        if (!isDestroyed) {
                            Toast.makeText(this, "无法读取分享的 PDF", Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            }
        }
    }

    private fun deliverNext() {
        val outbound = channel ?: return
        if (!listening || sending || pending.isEmpty()) return
        val item = pending.removeFirst()
        sending = true
        val hasExtras = item.migratedFrom != null ||
            item.writableUri != null ||
            item.page != null ||
            item.quote != null ||
            item.paperbaseMarks != null ||
            item.reloadIfOpen
        val payload: Any = if (hasExtras) {
            buildMap<String, Any> {
                put("path", item.path)
                item.migratedFrom?.let { put("migratedFrom", it) }
                item.writableUri?.let { put("writableUri", it) }
                item.page?.let { put("page", it) }
                item.quote?.let { put("quote", it) }
                item.paperbaseMarks?.let { put("paperbaseMarks", it) }
                if (item.reloadIfOpen) put("reloadIfOpen", true)
            }
        } else {
            item.path
        }
        outbound.invokeMethod("openFile", payload, object : MethodChannel.Result {
            private fun finished() {
                sending = false
                deliverNext()
            }
            override fun success(result: Any?) = finished()
            override fun error(code: String, message: String?, details: Any?) = finished()
            override fun notImplemented() = finished()
        })
    }

    private fun importContent(
        uri: Uri,
        hasWriteGrant: Boolean,
        page: Int?,
        quote: String?,
        paperbaseMarks: String?,
    ): PendingImport {
        val importsDir = File(filesDir, "opened").apply { mkdirs() }
        val tmp = File.createTempFile("import-", ".part", importsDir)
        try {
            val name = displayName(uri)?.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
                ?.trim()?.take(72)?.takeIf { it.isNotEmpty() } ?: "document.pdf"
            val keyDigest = MessageDigest.getInstance("SHA-256")
            keyDigest.update(uri.toString().toByteArray(Charsets.UTF_8))
            keyDigest.update(0.toByte())
            val contentDigest = MessageDigest.getInstance("SHA-256")
            val stream = contentResolver.openInputStream(uri) ?: error("Provider returned no stream")
            DigestInputStream(stream, keyDigest).use { keyedIn ->
                DigestInputStream(keyedIn, contentDigest).use { input ->
                    tmp.outputStream().buffered().use { output -> input.copyTo(output, 64 * 1024) }
                }
            }
            val key = keyDigest.digest().joinToString("") { "%02x".format(it) }
            val incomingContentHash = contentDigest.digest().joinToString("") { "%02x".format(it) }
            val destination = File(importsDir, key).apply { mkdirs() }
            val safeName = if (name.endsWith(".pdf", ignoreCase = true)) name else "$name.pdf"
            val file = File(destination, safeName)
            val legacy = File(File(File(cacheDir, "opened"), key), safeName)
            var migratedFrom: String? = null
            if (!file.isFile && legacy.isFile) {
                val migTmp = File.createTempFile("migrate-", ".part", destination)
                try {
                    legacy.inputStream().buffered().use { input ->
                        migTmp.outputStream().buffered().use { output -> input.copyTo(output, 64 * 1024) }
                    }
                    if (!file.isFile && !migTmp.renameTo(file)) {
                        error("Cannot publish migrated import")
                    }
                    migratedFrom = legacy.absolutePath
                } finally {
                    migTmp.delete()
                }
            }

            var reloaded = false
            if (!file.isFile) {
                if (!tmp.renameTo(file)) error("Cannot publish import")
            } else if (hasWriteGrant && sha256Of(file) != incomingContentHash) {
                // Provider is the authoritative mutable file (e.g. PaperBase library PDF)
                // and changed externally since last open: sync local working copy to match.
                tmp.copyTo(file, overwrite = true)
                reloaded = true
            }
            return PendingImport(
                path = file.absolutePath,
                migratedFrom = migratedFrom,
                writableUri = if (hasWriteGrant && uri.scheme == "content") uri.toString() else null,
                page = page,
                quote = quote,
                paperbaseMarks = paperbaseMarks,
                reloadIfOpen = reloaded,
            )
        } finally {
            tmp.delete()
        }
    }

    private fun writeBackToProvider(localPath: String, uriStr: String): Boolean {
        val src = File(localPath)
        if (!src.isFile || uriStr.isBlank()) return false
        val uri = Uri.parse(uriStr)
        // Prefer ParcelFileDescriptor("rw") + truncate(0) + sync(), which works
        // reliably across all Android API 24-36 FileProvider implementations.
        try {
            contentResolver.openFileDescriptor(uri, "rw")?.use { pfd ->
                FileOutputStream(pfd.fileDescriptor).use { out ->
                    out.channel.truncate(0)
                    out.channel.position(0)
                    src.inputStream().buffered().use { input ->
                        input.copyTo(out, 64 * 1024)
                    }
                    out.flush()
                    pfd.fileDescriptor.sync()
                }
                return true
            }
        } catch (_: Exception) {
            // Fall through to stream mode.
        }
        return try {
            contentResolver.openOutputStream(uri, "wt")?.use { out ->
                src.inputStream().buffered().use { input ->
                    input.copyTo(out, 64 * 1024)
                }
                out.flush()
                true
            } ?: false
        } catch (_: Exception) {
            false
        }
    }

    private fun sha256Of(file: File): String = try {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        md.digest().joinToString("") { "%02x".format(it) }
    } catch (_: Exception) {
        ""
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } catch (_: Exception) {
        null
    }
}
