package com.example.readlyynes

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
    private val scanner by lazy { ScannerBridge(this) }
    private val worker = Executors.newSingleThreadExecutor()
    private val token = AtomicInteger()
    private var picker: MethodChannel.Result? = null
    private var legacy: Uri? = null
    private val root get() = File(noBackupFilesDir, "books").apply { mkdirs() }
    private val word = "application/msword"
    private val docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "baca/scanner").setMethodCallHandler(scanner)
        MethodChannel(engine.dartExecutor.binaryMessenger, "baca/storage").setMethodCallHandler { call, result ->
            when (call.method) {
                "root" -> result.success(root.absolutePath)
                "cancel" -> {
                    token.incrementAndGet()
                    legacy = null
                    result.success(null)
                }
                "pick" -> {
                    if (picker != null) {
                        result.error("busy", null, null)
                    } else {
                        legacy = null
                        picker = result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/pdf", docx, word, "application/octet-stream"))
                            }, 8201)
                        } catch (_: Exception) {
                            picker = null
                            result.error("picker", null, null)
                        }
                    }
                }
                "external" -> {
                    val uri = legacy
                    legacy = null
                    if (uri == null || call.arguments != true) result.success(false)
                    else try {
                        val view = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, word)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        if (view.resolveActivity(packageManager) == null) result.success(false)
                        else {
                            startActivity(Intent.createChooser(view, "Buka dengan aplikasi lain"))
                            result.success(true)
                        }
                    } catch (_: Exception) { result.success(false) }
                }
                "docx" -> async(result) { version ->
                    val file = File(call.arguments as String).canonicalFile
                    require(file.parentFile == root.canonicalFile)
                    Docx.read(file) { bytes ->
                        check(version == token.get())
                        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                        if (opts.outMimeType !in listOf("image/png","image/jpeg") ||
                            opts.outWidth !in 1..8192 || opts.outHeight !in 1..8192) 0L
                        else opts.outWidth.toLong() * opts.outHeight
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun async(result: MethodChannel.Result, action: (Int) -> Any?) {
        val version = token.get()
        worker.execute {
            try {
                val value = action(version)
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                val code = when {
                    version != token.get() -> "cancel"
                    e.message?.contains("ENOSPC") == true -> "space"
                    e.message in listOf("format","locked","large") -> e.message!!
                    else -> "invalid"
                }
                runOnUiThread { result.error(code, null, null) }
            }
        }
    }

    override fun onActivityResult(code: Int, status: Int, data: Intent?) {
        super.onActivityResult(code, status, data)
        scanner.onResult(code, status, data)
        if (code != 8201) return
        val result = picker ?: return
        picker = null
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null) { result.success(null); return }
        async(result) { version ->
            require(uri.scheme == "content")
            val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: throw IOException("format")
            val type = name.substringAfterLast('.', "").lowercase()
            if (type !in setOf("pdf","docx","doc")) throw IOException("format")
            val temp = File.createTempFile("import-", ".part", root)
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                val header = ByteArray(8)
                contentResolver.openInputStream(uri)!!.buffered().use { input ->
                    java.io.DataInputStream(input).readFully(header)
                    val ole = header.contentEquals(byteArrayOf(-48,-49,17,-32,-95,-79,26,-31))
                    if (ole && type == "doc") {
                        legacy = uri
                        temp.delete()
                        return@async mapOf("name" to name,"type" to type)
                    }
                    if (ole && type == "docx") throw IOException("locked")
                    if (type == "doc" ||
                        (type == "pdf" && !String(header, Charsets.US_ASCII).startsWith("%PDF-")) ||
                        (type == "docx" && !header.copyOf(4).contentEquals(byteArrayOf(80,75,3,4))))
                        throw IOException("format")
                    temp.outputStream().buffered().use { out ->
                        digest.update(header)
                        out.write(header)
                        val buf = ByteArray(65536)
                        var total = 8L
                        while (true) {
                            check(token.get() == version)
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > (if (type == "docx") 48L else 512L) * 1024 * 1024) throw IOException("large")
                            out.write(buf,0,n)
                            digest.update(buf,0,n)
                        }
                    }
                }
                mapOf("name" to name, "type" to type, "path" to temp.absolutePath,
                    "hash" to digest.digest().joinToString("") { "%02x".format(it) })
            } catch (e: Exception) {
                temp.delete()
                throw e
            }
        }
    }

    override fun onDestroy() {
        scanner.close()
        token.incrementAndGet()
        worker.shutdownNow()
        super.onDestroy()
    }
}
