package com.koyun.vpn.vpn

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Messenger
import android.util.Log
import io.flutter.plugin.common.EventChannel

/**
 * VPN 内核单独在 :vpn 进程里运行：系统为了省内存杀掉界面、或用户从最近任务里划掉 App 时，
 * VPN 不会跟着断（1.1.9 及以前两者同进程，后台两周内看到 300 多次因此断线）。
 *
 * 这个 Provider 在 :vpn 进程里，界面进程用它查状态、登记状态推送。
 * :vpn 进程不在时系统会先把它拉起来，这时状态就是真实的 "stopped"。
 */
class VpnBridgeProvider : ContentProvider() {
    private val alive = Binder()

    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val ctx = context!!
        @Suppress("DEPRECATION")
        extras?.getParcelable<Messenger>("ui")?.let { VpnState.attachUi(it) }
        return Bundle().apply {
            putString("status", VpnState.status)
            putBoolean("interrupted", KoyunVpnService.interrupted(ctx))
            putBinder("alive", alive)
        }
    }

    override fun query(u: Uri, p: Array<String>?, s: String?, a: Array<String>?, o: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, s: String?, a: Array<String>?): Int = 0
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<String>?): Int = 0
}

/** 界面进程这一侧：把 :vpn 进程的状态转给 Flutter */
object VpnBridge {
    private const val TAG = "KoyunBridge"
    private val main = Handler(Looper.getMainLooper())
    private var linked: IBinder? = null

    var sink: EventChannel.EventSink? = null

    @Volatile
    private var last = "stopped"

    private val receiver = Messenger(Handler(Looper.getMainLooper()) { msg ->
        emit(msg.data.getString("status") ?: return@Handler true, msg.data.getString("error"))
        true
    })

    private fun emit(status: String, error: String?) {
        last = status
        val m = mutableMapOf<String, Any>("status" to status)
        if (error != null) m["error"] = error
        sink?.success(m)
    }

    /** 查询真实状态，同时登记推送。返回 (状态, 上次是否没有正常断开) */
    fun query(ctx: Context): Pair<String, Boolean> {
        val app = ctx.applicationContext
        return try {
            val r = app.contentResolver.call(
                Uri.parse("content://${app.packageName}.vpnbridge"), "status", null,
                Bundle().apply { putParcelable("ui", receiver) },
            ) ?: return "stopped" to false
            watch(app, r.getBinder("alive"))
            last = r.getString("status") ?: "stopped"
            last to r.getBoolean("interrupted")
        } catch (e: Exception) {
            Log.w(TAG, "query failed", e)
            "stopped" to false
        }
    }

    /** :vpn 进程突然没了（内核崩溃 / 被系统杀掉）时收不到“已停止”，靠这个发现，上层会自动重连 */
    private fun watch(ctx: Context, b: IBinder?) {
        if (b == null || b === linked) return
        linked = b
        runCatching {
            b.linkToDeath({
                main.post {
                    if (linked !== b) return@post
                    linked = null
                    if (last != "stopped") emit("stopped", "vpn process died")
                }
            }, 0)
        }
    }
}
