package com.zgyteam.st_go

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// 宿主通道：Dart 侧 RemoteKeepAlive 通过 stgo/foreground 起停常驻通知服务；
/// 通知点击带来的目标角色/聊天经同一通道回传（深链，设计稿 §3 P1）。
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingOpen: Map<String, Any?>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureOpenTarget(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (captureOpenTarget(intent)) dispatchOpen()
    }

    /// 从启动/新到达的 Intent 里取目标；取完就清，避免复用旧目标。
    private fun captureOpenTarget(intent: Intent?): Boolean {
        val avatar = intent?.getStringExtra(EXTRA_AVATAR) ?: return false
        val chat = intent?.getStringExtra(EXTRA_CHAT) ?: return false
        if (avatar.isEmpty() || chat.isEmpty()) return false
        pendingOpen = mapOf("avatar" to avatar, "chat" to chat)
        intent.removeExtra(EXTRA_AVATAR)
        intent.removeExtra(EXTRA_CHAT)
        return true
    }

    private fun dispatchOpen() {
        val ch = channel ?: return
        val target = pendingOpen ?: return
        pendingOpen = null
        ch.invokeMethod("open", target)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 只读设备内存档位：Dart 启动时探测一次，用于选择低档缓存预算。
        val deviceCh = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stgo/device",
        )
        deviceCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "memoryInfo" -> {
                    val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    result.success(
                        mapOf(
                            "lowRam" to am.isLowRamDevice,
                            "memoryClassMb" to am.memoryClass,
                        ),
                    )
                }
                else -> result.notImplemented()
            }
        }
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "start", "update" -> {
                    ensureNotificationPermission()
                    val intent = Intent(this, RemoteForegroundService::class.java)
                        .putExtra(RemoteForegroundService.EXTRA_TEXT, call.argument<String>("text") ?: "")
                        .putExtra(RemoteForegroundService.EXTRA_AVATAR, call.argument<String>("avatar") ?: "")
                        .putExtra(RemoteForegroundService.EXTRA_CHAT, call.argument<String>("chat") ?: "")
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
                "pendingOpen" -> {
                    val target = pendingOpen
                    pendingOpen = null
                    result.success(target)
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
        const val EXTRA_AVATAR = "avatar"
        const val EXTRA_CHAT = "chat"
    }
}
