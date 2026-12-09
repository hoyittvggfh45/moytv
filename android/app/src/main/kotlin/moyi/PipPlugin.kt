package moyi

import android.app.Activity
import android.app.AppOpsManager
import android.app.PictureInPictureParams
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.Settings
import android.util.Rational
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

// 系统画中画（PiP）桥，通道 fqapp/pip。与 #24 的应用自绘悬浮窗
// （FloatingVideoService）是两套机制：这里走系统 PiP，窗口由系统
// 管理（按 Home 自动进窗、点小窗展开回全屏都是系统行为）。
//
// 做法参照 Yumilo 逆向的专职 PiP 助手类：宽高比按视频真实尺寸算并
// 夹进系统允许区间、权限用 AppOps 的 picture_in_picture 操作位查、
// 被拒时引导去系统设置。宽高比的计算与夹取在 Dart 侧完成（可单测），
// 原生只做防御性兜底：参数非法或比例越界一律退 16:9。
//
// MainActivity 负责转发两个 Activity 回调到本插件：
// onPictureInPictureModeChanged（模式变化回 Dart 收控件）与
// onUserLeaveHint（API 26–30 没有 setAutoEnterEnabled，按 Home 时
// 在这里按 Dart 同步的开关与播放态手动进窗；API 31+ 系统按参数
// 里的 autoEnter 自动进窗，不在这里重复触发）。
class PipPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var channel: MethodChannel? = null
    private var activity: Activity? = null
    private var appContext: Context? = null

    // 最近一次 Dart 同步的进窗参数（updateParams / enterPip 都会刷新）。
    private var aspectNum = 16
    private var aspectDen = 9
    private var autoEnter = false
    private var playbackActive = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/pip")
        channel?.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(isSupported())
            "permissionState" -> result.success(permissionState())
            "updateParams" -> {
                readParams(call)
                applyParams()
                result.success(null)
            }
            "enterPip" -> {
                readParams(call)
                result.success(enterPip())
            }
            "openPermissionSettings" -> result.success(openPermissionSettings())
            else -> result.notImplemented()
        }
    }

    /// MainActivity 转发：PiP 模式变化回 Dart（进窗收控件、出窗恢复）。
    fun onPipModeChanged(inPip: Boolean) {
        channel?.invokeMethod("onPipModeChanged", inPip)
    }

    /// MainActivity 转发：用户按 Home 离开。API 31+ 系统按参数自动
    /// 进窗；API 26–30 在这里按开关 + 播放态手动进窗。
    fun onUserLeaveHint() {
        if (Build.VERSION.SDK_INT >= 31) return
        if (!autoEnter || !playbackActive) return
        enterPip()
    }

    private fun isSupported(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        val pm = appContext?.packageManager ?: return false
        return pm.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    }

    /// 画中画权限状态：allowed / denied / unsupported / unknown。
    /// AppOps 的 MODE_DEFAULT 表示系统默认（多为允许，系统会在首次
    /// 进窗时处理），与参照实现一致按 allowed 计。
    private fun permissionState(): String {
        if (!isSupported()) return "unsupported"
        val context = appContext ?: return "unknown"
        val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as? AppOpsManager
            ?: return "unknown"
        val mode = try {
            if (Build.VERSION.SDK_INT >= 29) {
                appOps.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                    Process.myUid(),
                    context.packageName,
                )
            } else {
                appOps.checkOpNoThrow(
                    AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                    Process.myUid(),
                    context.packageName,
                )
            }
        } catch (e: Exception) {
            return "unknown"
        }
        return when (mode) {
            AppOpsManager.MODE_ALLOWED, AppOpsManager.MODE_DEFAULT -> "allowed"
            AppOpsManager.MODE_IGNORED, AppOpsManager.MODE_ERRORED -> "denied"
            else -> "unknown"
        }
    }

    private fun readParams(call: MethodCall) {
        val args = call.arguments as? Map<*, *> ?: return
        val num = (args["aspectNum"] as? Number)?.toInt() ?: aspectNum
        val den = (args["aspectDen"] as? Number)?.toInt() ?: aspectDen
        // 防御性兜底：比例必须落在系统允许区间（约 0.418–2.391），
        // 否则 setAspectRatio 会抛异常；越界/非法一律退 16:9。
        if (num > 0 && den > 0) {
            val ratio = num.toDouble() / den.toDouble()
            if (ratio in 0.42..2.38) {
                aspectNum = num
                aspectDen = den
            } else {
                aspectNum = 16
                aspectDen = 9
            }
        } else {
            aspectNum = 16
            aspectDen = 9
        }
        autoEnter = args["autoEnter"] as? Boolean ?: autoEnter
        playbackActive = args["playbackActive"] as? Boolean ?: playbackActive
    }

    private fun buildParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(aspectNum, aspectDen))
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setAutoEnterEnabled(autoEnter)
            // 关掉无缝缩放：Flutter 画面在小窗里按新尺寸重排即可，
            // 与参照实现一致，避免纹理拉伸过渡帧。
            builder.setSeamlessResizeEnabled(false)
        }
        return builder.build()
    }

    /// 把当前参数（含自动进窗开关）同步给系统，Home 自动进窗靠它。
    private fun applyParams() {
        val act = activity ?: return
        if (!isSupported()) return
        try {
            act.setPictureInPictureParams(buildParams())
        } catch (e: Exception) {
            // 参数被系统拒绝不致命：手动进窗时还会再试一次。
        }
    }

    /// 尝试进窗，返回状态串给 Dart 映射中文提示：
    /// entered / unsupported / denied / failed。
    private fun enterPip(): String {
        val act = activity ?: return "failed"
        if (!isSupported()) return "unsupported"
        if (permissionState() == "denied") return "denied"
        if (act.isFinishing || act.isDestroyed) return "failed"
        return try {
            @Suppress("DEPRECATION")
            if (act.enterPictureInPictureMode(buildParams())) "entered" else "failed"
        } catch (e: Exception) {
            "failed"
        }
    }

    /// 打开画中画权限设置页：优先直达 PiP 权限页（部分系统支持），
    /// 打不开退到应用详情页（用户在里面找「画中画」一项）。
    private fun openPermissionSettings(): Boolean {
        val context = appContext ?: return false
        val packageUri = Uri.parse("package:${context.packageName}")
        val candidates = listOf(
            Intent("android.settings.PICTURE_IN_PICTURE_SETTINGS", packageUri),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri),
        )
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                return true
            } catch (e: ActivityNotFoundException) {
                // 换下一个候选。
            } catch (e: Exception) {
                // 换下一个候选。
            }
        }
        return false
    }
}
