package com.colabsuper.colab_super

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** External browser handoff only. An Android isolated WebView needs a separately verified
 * profile store; do not pretend the default WebView provides account isolation. */
class MainActivity : FlutterActivity() {
    private var browser: MethodChannel? = null
    private var notices: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private val notificationManager get() = getSystemService(NotificationManager::class.java)
    private val channelId = "colab_super_tasks"
    private fun permitted(): Boolean = (Build.VERSION.SDK_INT < 24 || notificationManager.areNotificationsEnabled()) &&
        (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        notices = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "colab_super/notices")
        notices?.setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> {
                    if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        if (permissionResult != null) result.success(false)
                        else { permissionResult = result; requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 8308) }
                    } else result.success(permitted())
                }
                "show" -> {
                    val kind = call.argument<String>("kind")
                    val id = call.argument<Int>("id")
                    val message = when (kind) {
                        "completed" -> "انتهت المهمة"; "failed" -> "تعذّرت المهمة"; "interrupted" -> "انقطع الاتصال بالمهمة"
                        else -> null
                    }
                    if (id == null || message == null || !permitted()) result.success(false)
                    else try {
                        if (Build.VERSION.SDK_INT >= 26) notificationManager.createNotificationChannel(NotificationChannel(channelId, "Colab Super tasks", NotificationManager.IMPORTANCE_DEFAULT))
                        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channelId) else Notification.Builder(this)
                        notificationManager.notify(id, builder.setSmallIcon(android.R.drawable.stat_notify_sync_noanim).setContentTitle("Colab Super").setContentText(message).setAutoCancel(true).build())
                        result.success(true)
                    } catch (_: Exception) { result.success(false) }
                }
                else -> result.notImplemented()
            }
        }
        browser = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "colab_super/browser")
        browser?.setMethodCallHandler { call, result ->
            when (call.method) {
                "available", "clear" -> result.success(false)
                "safari" -> {
                    val address = when (call.arguments as? String) {
                        "colab" -> "https://colab.research.google.com/"
                        "colab-notebook" -> "https://colab.research.google.com/github/diabyelmagico28-lab/Colab-super/blob/7f4396a6d948f7a9c3bb5c50816e18d7ee511a80/notebooks/ColabSuper_Launcher.ipynb"
                        "kaggle-notebook" -> "https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/7f4396a6d948f7a9c3bb5c50816e18d7ee511a80/notebooks/KaggleSuper_Launcher.ipynb"
                        "owned-notebook" -> "https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/7f4396a6d948f7a9c3bb5c50816e18d7ee511a80/notebooks/SelfHosted_QuickConnect.ipynb"
                        "kaggle" -> "https://www.kaggle.com/code"
                        "kaggle-api-settings" -> "https://www.kaggle.com/settings/api"
                        "chat" -> "https://www.google.com/"
                        else -> null
                    }
                    if (address == null) result.error("invalid", null, null)
                    else try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(address)))
                        result.success(true)
                    } catch (_: Exception) { result.error("unavailable", null, null) }
                }
                else -> result.notImplemented()
            }
        }
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 8308) { permissionResult?.success(permitted()); permissionResult = null }
    }
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        browser?.setMethodCallHandler(null)
        browser = null
        notices?.setMethodCallHandler(null)
        notices = null
        permissionResult?.success(false)
        permissionResult = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
