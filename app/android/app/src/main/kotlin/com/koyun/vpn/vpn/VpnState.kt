package com.koyun.vpn.vpn

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.Messenger

/** VPN 状态。只存在于 :vpn 进程，变化时推送给快捷开关和界面进程（界面进程用 [VpnBridge] 读取） */
object VpnState {
    @Volatile
    var status: String = "stopped"
        private set

    private val main = Handler(Looper.getMainLooper())
    val listeners = mutableListOf<(String) -> Unit>()

    /** 界面进程登记的接收者；界面进程被系统杀掉后发送会失败，这时丢弃 */
    private var ui: Messenger? = null

    fun attachUi(m: Messenger) {
        main.post { ui = m }
    }

    fun set(newStatus: String, error: String? = null) {
        status = newStatus
        main.post {
            listeners.toList().forEach { it(newStatus) }
            val msg = Message.obtain()
            msg.data = Bundle().apply {
                putString("status", newStatus)
                if (error != null) putString("error", error)
            }
            runCatching { ui?.send(msg) }.onFailure { ui = null }
        }
    }
}
