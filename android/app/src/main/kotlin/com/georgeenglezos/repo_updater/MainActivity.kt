package com.georgeenglezos.repo_updater

import android.app.DownloadManager
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    /** Text another app shared, until the screens take it. */
    private var shared: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A restored activity gets its first intent again.
        if (savedInstanceState == null) keepShared(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        keepShared(intent)
    }

    private fun keepShared(intent: Intent) {
        val fromRecents = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (intent.action == Intent.ACTION_SEND && !fromRecents) {
            // Empty when it held no text, so the screens can still say so.
            shared = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() ?: ""
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "repo_updater/install")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "takeShared" ->
                            return@setMethodCallHandler result.success(
                                shared.also { shared = null },
                            )
                        "canInstall" ->
                            return@setMethodCallHandler result.success(
                                packageManager.canRequestPackageInstalls(),
                            )
                        "allowInstalls" -> startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                        "install" -> startActivity(installIntent(call.arguments as String))
                        "openDownloads" ->
                            startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS))
                        else -> return@setMethodCallHandler result.notImplemented()
                    }
                    result.success(null)
                } catch (e: Exception) {
                    result.error("failed", e.message, null)
                }
            }
    }

    private fun installIntent(path: String): Intent {
        val uri = FileProvider.getUriForFile(this, "$packageName.files", File(path))
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
}
