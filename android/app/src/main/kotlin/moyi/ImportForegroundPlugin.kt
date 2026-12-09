package moyi

import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 导入前台服务桥（通道 fqapp/import_foreground）：Dart 侧
 * ImportJobService 在导入开始/进度/结束时调 start/update/
 * stop，本插件只负责把命令转成 ImportForegroundService 的
 * intent。全部方法立即回 success——服务起不来（容器限制等）
 * 也不能反噬导入本身，Dart 侧同样是 fail-soft 调用。
 */
class ImportForegroundPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/import_foreground")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        // status 不走下面的 fail-soft 总吞：它就是给 Dart 查
        // 服务在不在跑的回执通道（2026-11-29 后台导入修复
        // 批）。服务从未起过时 runningSinceMs=0，如实回。
        if (call.method == "status") {
            val since = ImportForegroundService.runningSinceMs
            result.success(
                mapOf(
                    "running" to (since > 0L),
                    "sinceMs" to since
                )
            )
            return
        }
        // start 单独回执投递结果：投递抛异常（多半被容器拒）
        // 回 false，让 Dart 侧能把「没起来」记进日志定性；
        // 仍不回 error，导入本身不受影响。
        if (call.method == "start") {
            var delivered = false
            try {
                val intent = Intent(context, ImportForegroundService::class.java).apply {
                    putExtra(
                        ImportForegroundService.EXTRA_TEXT,
                        call.argument<String>("text") ?: "正在导入数据库…"
                    )
                    call.argument<String>("title")?.let {
                        putExtra(ImportForegroundService.EXTRA_TITLE, it)
                    }
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ContextCompat.startForegroundService(context, intent)
                } else {
                    context.startService(intent)
                }
                delivered = true
            } catch (_: Throwable) {
                delivered = false
            }
            result.success(delivered)
            return
        }
        try {
            when (call.method) {
                "update" -> {
                    val intent = Intent(context, ImportForegroundService::class.java).apply {
                        action = ImportForegroundService.ACTION_UPDATE
                        putExtra(
                            ImportForegroundService.EXTRA_TEXT,
                            call.argument<String>("text") ?: ""
                        )
                        putExtra(
                            ImportForegroundService.EXTRA_FRACTION,
                            call.argument<Double>("fraction") ?: -1.0
                        )
                    }
                    context.startService(intent)
                }
                "stop" -> {
                    val intent = Intent(context, ImportForegroundService::class.java).apply {
                        action = ImportForegroundService.ACTION_STOP
                        putExtra(
                            ImportForegroundService.EXTRA_SUCCESS,
                            call.argument<Boolean>("success") ?: false
                        )
                        putExtra(
                            ImportForegroundService.EXTRA_TEXT,
                            call.argument<String>("text") ?: ""
                        )
                        call.argument<String>("resultOk")?.let {
                            putExtra(ImportForegroundService.EXTRA_RESULT_OK, it)
                        }
                        call.argument<String>("resultFail")?.let {
                            putExtra(ImportForegroundService.EXTRA_RESULT_FAIL, it)
                        }
                    }
                    context.startService(intent)
                }
                else -> {
                    result.notImplemented()
                    return
                }
            }
        } catch (_: Throwable) {
            // fail-soft：前台服务承载失败不回错误给 Dart。
        }
        result.success(null)
    }
}
