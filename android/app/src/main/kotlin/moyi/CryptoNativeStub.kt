package moyi

import android.content.Context

// 演员库移植垫片：鸿蒙视界 NativePlayerPlugin 的 DRM 解密流
// 走 com.example.shortplay.CryptoNative（红果原生库），魔蚁
// 没有这套原生件。演员库直链不带 keyHex、不走解密流，这里
// 给诚实失败的同签名桩：open 恒失败，播放器按取流失败报错，
// 不伪造数据。HttpBridge 同理：HTTP 状态记录为空。
object CryptoNative {
    fun ensureInit() {}
    fun nativePlayerStreamOpen(url: String, keyHex: String): Long = -1L
    fun nativePlayerStreamSize(handle: Long): Long = -1L
    fun nativePlayerStreamSeek(handle: Long, position: Long): Long = -1L
    fun nativePlayerStreamRead(handle: Long, buffer: ByteArray, length: Int): Int = -1
    fun nativePlayerStreamClose(handle: Long) {}
}

object HttpBridge {
    fun configure(context: Context) {}
    fun lastHttpStatus(url: String): Int = 0
    fun clearHttpStatus(url: String) {}
}
