package com.certisend.certisend

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val SAF_EXPORT_CHANNEL = "com.certisend.certisend/saf_export"
        private const val SAF_FOLDER_REQUEST_CODE = 0x5A71
    }

    private var pendingSafResult: MethodChannel.Result? = null
    private var pendingExportItems: List<Map<String, String>> = emptyList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SAF_EXPORT_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "exportFilesToFolder") {
                    if (pendingSafResult != null) {
                        result.error("already_active", "Folder export is already in progress.", null)
                        return@setMethodCallHandler
                    }
                    val rawItems = call.argument<List<Map<String, Any?>>>("items") ?: emptyList()
                    pendingExportItems = rawItems.mapNotNull { item ->
                        val sourcePath = item["sourcePath"] as? String
                        val fileName = item["fileName"] as? String
                        val mimeType = (item["mimeType"] as? String) ?: "application/pdf"
                        if (sourcePath.isNullOrEmpty() || fileName.isNullOrEmpty()) {
                            null
                        } else {
                            mapOf(
                                "sourcePath" to sourcePath,
                                "fileName" to fileName,
                                "mimeType" to mimeType
                            )
                        }
                    }
                    if (pendingExportItems.isEmpty()) {
                        result.success(mapOf("exportedCount" to 0, "folderName" to ""))
                        return@setMethodCallHandler
                    }

                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        )
                    }
                    if (intent.resolveActivity(packageManager) == null) {
                        result.error(
                            "explorer_not_found",
                            "No folder picker is available on this device.",
                            null
                        )
                        return@setMethodCallHandler
                    }

                    pendingSafResult = result
                    @Suppress("DEPRECATION")
                    startActivityForResult(intent, SAF_FOLDER_REQUEST_CODE)
                } else {
                    result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == SAF_FOLDER_REQUEST_CODE) {
            val result = pendingSafResult
            val items = pendingExportItems
            pendingSafResult = null
            pendingExportItems = emptyList()

            if (result == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                result.success(null)
                return
            }

            val treeUri = data.data!!
            Thread {
                try {
                    val exportedCount = writeItemsToTreeUri(treeUri, items)
                    val folderName = extractFolderLabel(treeUri)
                    runOnUiThread {
                        result.success(
                            mapOf(
                                "exportedCount" to exportedCount,
                                "folderName" to folderName
                            )
                        )
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        result.error(
                            "saf_export_failed",
                            e.message ?: "Could not save files to the selected folder.",
                            null
                        )
                    }
                }
            }.start()
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun writeItemsToTreeUri(
        treeUri: Uri,
        items: List<Map<String, String>>
    ): Int {
        val treeDocumentId = DocumentsContract.getTreeDocumentId(treeUri)
        val parentDocumentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocumentId)
        var exportedCount = 0

        for (item in items) {
            val sourcePath = item["sourcePath"] ?: continue
            val fileName = item["fileName"] ?: continue
            val mimeType = item["mimeType"] ?: "application/pdf"
            val sourceFile = File(sourcePath)
            if (!sourceFile.exists()) continue

            val createdUri = DocumentsContract.createDocument(
                contentResolver,
                parentDocumentUri,
                mimeType,
                fileName
            ) ?: continue

            contentResolver.openOutputStream(createdUri)?.use { output ->
                FileInputStream(sourceFile).use { input ->
                    input.copyTo(output)
                }
                output.flush()
            } ?: continue

            exportedCount++
        }
        return exportedCount
    }

    private fun extractFolderLabel(treeUri: Uri): String {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            val label = docId.substringAfter(':', docId).trim()
            if (label.isEmpty()) "selected folder" else label
        } catch (_: Exception) {
            "selected folder"
        }
    }
}
