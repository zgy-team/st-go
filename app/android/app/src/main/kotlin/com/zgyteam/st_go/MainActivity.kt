package com.zgyteam.st_go

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// 宿主通道：Dart 侧 RemoteKeepAlive 通过 stgo/foreground 起停常驻通知服务。
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                val text = call.argument<String>("text") ?: ""
                when (call.method) {
                    "start", "update" -> {
                        ensureNotificationPermission()
                        val intent = Intent(this, RemoteForegroundService::class.java)
                            .putExtra(RemoteForegroundService.EXTRA_TEXT, text)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        stopService(Intent(this, RemoteForegroundService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// 13+ 的通知权限只影响通知是否可见，拒绝不影响前台服务本身（设计稿 §9）。
    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATION)
        }
    }

    companion object {
        private const val CHANNEL = "stgo/foreground"
        private const val REQUEST_NOTIFICATION = 4101
    }
}
