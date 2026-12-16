package com.example.readlyynes

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

class ScannerBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val worker = Executors.newSingleThreadExecutor()
    private val transfer = File(activity.cacheDir, "scan-transfer").apply { mkdirs() }
    private val camera = File(transfer, "capture.jpg")
    private val draft = File(activity.noBackupFilesDir, "scan").apply { mkdirs() }
    private val books = File(activity.noBackupFilesDir, "books")
    private val processor = PageProcessor(draft)
    private val engines = RecognitionEngines(activity)
    private var pending: MethodChannel.Result? = null
    private var saving: File? = null
    private var recovered: List<Uri>? = null

    private fun uri(file: File) = FileProvider.getUriForFile(activity, activity.packageName + ".scan", file)

    private fun run(result: MethodChannel.Result, action: () -> Any?) {
        worker.execute {
            try {
                val value = action()
                activity.runOnUiThread { result.success(value) }
            } catch (e: Throwable) {
                val code = if (e.message?.contains("ENOSPC") == true) "space" else "scan"
                activity.runOnUiThread { result.error(code, null, null) }
            }
        }
    }

    private fun launch(intent: Intent, code: Int, result: MethodChannel.Result) {
        if (pending != null) return result.error("busy", null, null)
        pending = result
        try {
            activity.startActivityForResult(intent, code)
        } catch (_: Exception) {
            pending = null
            result.error("picker", null, null)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "camera" -> {
                camera.delete()
                val target = uri(camera)
                launch(Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, target)
                    clipData = ClipData.newRawUri("foto", target)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }, 8301, result)
            }
            "gallery" -> launch(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/jpeg","image/png"))
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.arguments == true)
            }, 8302, result)
            "recover" -> {
                val items = recovered
                recovered = null
                if (items == null) result.success(null) else importImages(items, result)
            }
            "process" -> run(result) { processor.process(call) }
            "recognize" -> run(result) { engines.recognize(call) }
            "release" -> run(result) { engines.close(); null }
            "clean" -> run(result) {
                engines.close()
                draft.listFiles()?.forEach { it.delete() }
                camera.delete()
                null
            }
            "temp" -> run(result) { File.createTempFile("import-", ".part", books).absolutePath }
            "digest" -> run(result) {
                val file = File(call.arguments as String)
                require(file.canonicalFile.parentFile == books.canonicalFile)
                val digest = MessageDigest.getInstance("SHA-256")
                file.inputStream().use { input ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        digest.update(buffer, 0, n)
                    }
                }
                digest.digest().joinToString("") { "%02x".format(it) }
            }
            "save", "share" -> {
                val file = File(call.argument<String>("path")!!)
                val name = call.argument<String>("name")!!
                if (file.canonicalFile.parentFile != books.canonicalFile || File(name).name != name)
                    return result.error("format", null, null)
                if (call.method == "save") {
                    saving = file
                    launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        type = "application/pdf"
                        addCategory(Intent.CATEGORY_OPENABLE)
                        putExtra(Intent.EXTRA_TITLE, name)
                    }, 8303, result)
                } else run(result) {
                    val shared = File(transfer, name)
                    file.copyTo(shared, overwrite = true)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "application/pdf"
                        putExtra(Intent.EXTRA_STREAM, uri(shared))
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    activity.startActivity(Intent.createChooser(send, "Bagikan PDF"))
                    true
                }
            }
            else -> result.notImplemented()
        }
    }

    fun onResult(code: Int, status: Int, data: Intent?) {
        if (code !in 8301..8303) return
        val result = pending
        pending = null
        if (status != Activity.RESULT_OK) {
            camera.delete()
            result?.success(null)
            return
        }
        if (code == 8303) {
            val file = saving ?: return
            saving = null
            if (result != null) run(result) {
                activity.contentResolver.openOutputStream(data!!.data!!, "w")!!.use { output ->
                    file.inputStream().use { it.copyTo(output) }
                }
                true
            }
            return
        }
        val clips = data?.clipData
        val items = when {
            code == 8301 -> listOf(uri(camera))
            clips != null -> List(clips.itemCount) { clips.getItemAt(it).uri }
            else -> listOfNotNull(data?.data)
        }
        if (result == null) recovered = items else importImages(items, result)
    }

    private fun importImages(items: List<Uri>, result: MethodChannel.Result) = run(result) {
        val created = mutableListOf<File>()
        try {
            items.map { item ->
                require(item.scheme == "content")
                val source = File.createTempFile("source", ".img", draft)
                created.add(source)
                activity.contentResolver.openInputStream(item)!!.use { input ->
                    source.outputStream().use { output ->
                        val bytes = ByteArray(65536)
                        var total = 0L
                        while (true) {
                            val n = input.read(bytes)
                            if (n < 0) break
                            total += n
                            require(total <= 64L*1024*1024)
                            output.write(bytes, 0, n)
                        }
                    }
                }
                processor.inspect(source)
            }
        } catch (e: Throwable) {
            created.forEach { it.delete() }
            throw e
        } finally {
            camera.delete()
        }
    }

    fun close() {
        worker.execute { engines.close() }
        worker.shutdown()
    }
}
