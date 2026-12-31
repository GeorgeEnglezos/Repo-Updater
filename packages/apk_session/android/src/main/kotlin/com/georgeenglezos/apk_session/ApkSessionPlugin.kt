package com.georgeenglezos.apk_session

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageInstaller.SessionParams
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.concurrent.thread

/** What Android said about a session, by its id, for whoever committed it. */
private val waiting = ConcurrentHashMap<Int, (Intent) -> Unit>()

/** Android sends every change of a session's status here. */
class ApkSessionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // None after the app was closed meanwhile: the install still ends as
        // the user answers, and the next check finds the new version.
        waiting[intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)]?.invoke(intent)
    }
}

/**
 * Installs APKs through PackageInstaller sessions, which report how they
 * ended. A plugin, so the engine of the background check has it too.
 */
class ApkSessionPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private var channel: MethodChannel? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "repo_updater/apk")
            .also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "silent" -> result.success(
                try {
                    silent(call.argument("package"), call.argument("file"))
                } catch (e: Exception) {
                    false
                },
            )
            "install" -> install(call.argument("file")!!, call.argument("ask")!!, result)
            else -> result.notImplemented()
        }
    }

    /**
     * Whether an update of this app may go in with nobody there: on Android
     * 14 and later, for an app this one installed last. Android 12 and 13
     * take such an update without a confirmation too, but cannot tell whether
     * the app is in use, and updating it closes it, so there it waits for the
     * user. Android decides for good when the session is committed, where the
     * app's target version and a retry within 30 seconds count too.
     */
    private fun silent(named: String?, file: String?): Boolean {
        val pm = context.packageManager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            !pm.canRequestPackageInstalls()
        ) {
            return false
        }
        val name = named ?: file?.let { pm.getPackageArchiveInfo(it, 0)?.packageName }
            ?: return false
        // Android ends this app to update it, before the update is noted down:
        // on its own that would run again at every start. So it is asked for.
        if (name == context.packageName) return false
        return try {
            pm.getInstallSourceInfo(name).installingPackageName == context.packageName
        } catch (e: PackageManager.NameNotFoundException) {
            // Not installed, or not by this app, which sees only its own.
            false
        }
    }

    /**
     * Answers the app's package once it is installed, or null when Android
     * wants a confirmation that [ask] forbids, or that no screen can show.
     * Anything else is an error named after Android's status, or "busy" when
     * nobody asked for the install and the app is in use: updating it would
     * close it.
     */
    private fun install(path: String, ask: Boolean, result: MethodChannel.Result) {
        val installer = context.packageManager.packageInstaller
        // Off the main thread: the whole APK is copied.
        thread {
            var id = -1
            try {
                val file = File(path)
                val params = SessionParams(SessionParams.MODE_FULL_INSTALL)
                params.setSize(file.length())
                val name = context.packageManager.getPackageArchiveInfo(path, 0)?.packageName
                name?.let(params::setAppPackageName)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    params.setRequireUserAction(SessionParams.USER_ACTION_NOT_REQUIRED)
                }
                id = installer.createSession(params)
                installer.openSession(id).use { session ->
                    session.openWrite("base.apk", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out) }
                        session.fsync(out)
                    }
                }
                val commit = {
                    waiting[id] = { status -> main.post { onStatus(id, ask, status, result) } }
                    installer.openSession(id).use { it.commit(statusSender(id)) }
                }
                if (ask || name == null || !whenIdle(installer, name, id, commit, result)) commit()
            } catch (e: Exception) {
                waiting.remove(id)
                abandon(id)
                main.post { result.error("failed", e.message, null) }
            }
        }
    }

    /**
     * Android 14 and later: runs [commit] only if the app is not in use, and
     * answers "busy" if it is. Checked after the copy, so little time passes
     * before the install. False where Android cannot tell: older versions,
     * and an app this one did not install, which Android asks about anyway.
     */
    private fun whenIdle(
        installer: PackageInstaller,
        name: String,
        id: Int,
        commit: () -> Unit,
        result: MethodChannel.Result,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
        return try {
            installer.checkInstallConstraints(
                listOf(name),
                PackageInstaller.InstallConstraints.GENTLE_UPDATE,
                context.mainExecutor,
            ) { idle ->
                try {
                    if (idle.areAllConstraintsSatisfied()) {
                        commit()
                    } else {
                        abandon(id)
                        result.error("busy", null, null)
                    }
                } catch (e: Exception) {
                    waiting.remove(id)
                    abandon(id)
                    result.error("failed", e.message, null)
                }
            }
            true
        } catch (e: SecurityException) {
            false
        }
    }

    private fun statusSender(id: Int) = PendingIntent.getBroadcast(
        context,
        id,
        Intent(context, ApkSessionReceiver::class.java),
        // Mutable: Android adds the status to it.
        PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0,
    ).intentSender

    private fun onStatus(id: Int, ask: Boolean, status: Intent, result: MethodChannel.Result) {
        val code = status.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (code == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val confirm = status.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            val screen = activity
            // In the app's own task, so the question stays on top of it until
            // it is answered, and that answer comes back here.
            val asked = ask && screen != null && confirm != null &&
                runCatching { screen.startActivity(confirm) }.isSuccess
            if (!asked) {
                waiting.remove(id)
                abandon(id)
                result.success(null)
            }
            return
        }
        waiting.remove(id)
        if (code == PackageInstaller.STATUS_SUCCESS) {
            result.success(status.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME) ?: "")
        } else {
            result.error(
                statusNames[code] ?: "failed",
                status.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE),
                null,
            )
        }
    }

    private fun abandon(id: Int) {
        try {
            context.packageManager.packageInstaller.abandonSession(id)
        } catch (e: Exception) {
            // Never made, or already gone.
        }
    }

    private val statusNames = mapOf(
        PackageInstaller.STATUS_FAILURE_BLOCKED to "blocked",
        PackageInstaller.STATUS_FAILURE_ABORTED to "aborted",
        PackageInstaller.STATUS_FAILURE_INVALID to "invalid",
        PackageInstaller.STATUS_FAILURE_CONFLICT to "conflict",
        PackageInstaller.STATUS_FAILURE_STORAGE to "storage",
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE to "incompatible",
    )
}
