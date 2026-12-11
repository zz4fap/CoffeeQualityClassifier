package com.example.coffe_class

import android.app.Activity
import android.content.Intent
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

internal class LogExporter(private val activity: Activity) {
    private data class Export(val source: File, val result: MethodChannel.Result)

    private var pending: Export? = null

    fun save(path: String?, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("export_busy", "Já existe uma exportação em andamento", null)
            return
        }
        val source = path?.let(::File)
        if (source == null || !source.isFile) {
            result.error("file_unavailable", "Histórico JSON indisponível", null)
            return
        }
        pending = Export(source, result)
        try {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/json"
                putExtra(Intent.EXTRA_TITLE, "CoffeeClass-historico.json")
            }
            activity.startActivityForResult(intent, REQUEST_CODE)
        } catch (error: Exception) {
            pending = null
            result.error("picker_failed", error.message, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_CODE) return
        val export = pending ?: return
        if (resultCode != Activity.RESULT_OK) {
            pending = null
            export.result.success(false)
            return
        }
        val uri = data?.data
        if (uri == null) {
            pending = null
            export.result.error("missing_destination", "Destino indisponível", null)
            return
        }

        Thread({
            val resolver = activity.contentResolver
            try {
                export.source.inputStream().use { input ->
                    val output = resolver.openOutputStream(uri, "wt")
                        ?: throw IOException("Não foi possível abrir o arquivo de destino")
                    output.use { input.copyTo(it) }
                }
                activity.runOnUiThread {
                    if (pending === export) {
                        pending = null
                        export.result.success(true)
                    }
                }
            } catch (error: Exception) {
                // ACTION_CREATE_DOCUMENT created this document for this export.
                runCatching { DocumentsContract.deleteDocument(resolver, uri) }
                activity.runOnUiThread {
                    if (pending === export) {
                        pending = null
                        export.result.error("write_failed", error.message, null)
                    }
                }
            }
        }, "coffee-log-export").start()
    }

    fun dispose() {
        val export = pending
        pending = null
        export?.result?.error("activity_closed", "A tela foi fechada", null)
    }

    private companion object {
        const val REQUEST_CODE = 46514
    }
}
