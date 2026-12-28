package com.example.p2wlan_flutter_client

import android.os.ParcelFileDescriptor
import android.util.Log

/** JNI entry points implemented by client/android-native. */
internal object P2wlanNative {
    private const val TAG = "P2wlanNative"

    @Volatile
    private var loaded = false

    @Volatile
    private var loadError: String? = null

    @Synchronized
    private fun ensureLoaded(): Boolean {
        if (loaded) return true
        if (loadError != null) return false
        return try {
            System.loadLibrary("p2wlan_android")
            loaded = true
            true
        } catch (error: Throwable) {
            val message = formatError(
                "无法加载 Android 原生库 libp2wlan_android.so；请确认安装包包含当前设备 ABI",
                error,
            )
            loadError = message
            Log.e(TAG, message, error)
            false
        }
    }

    fun prepareRoom(requestJson: String): String {
        check(ensureLoaded()) { "Android 原生库不可用，请更新安装包" }
        return nativePrepareRoom(requestJson)
            ?: throw IllegalStateException("房间注册未返回结果")
    }

    fun start(
        service: P2wlanVpnService,
        serviceIncarnation: Long,
        tunFd: Int,
        requestJson: String,
    ): String? {
        if (!ensureLoaded()) {
            closeOwnedFd(tunFd)
            return loadError
        }
        return try {
            val error = nativeStart(service, serviceIncarnation, tunFd, requestJson)
            loadError = error
            if (error != null) Log.e(TAG, error)
            error
        } catch (error: Throwable) {
            closeOwnedFd(tunFd)
            val message = formatError("Android 原生 daemon 启动失败", error)
            loadError = message
            Log.e(TAG, message, error)
            message
        }
    }

    /** Adopt a recreated Service object onto the still-running Rust bridge. */
    fun adoptService(
        service: P2wlanVpnService,
        serviceIncarnation: Long,
        expectedBridgeIncarnation: Long,
    ): String? {
        if (!ensureLoaded()) return loadError
        return try {
            val result = nativeAdoptService(
                service,
                serviceIncarnation,
                expectedBridgeIncarnation,
            )
            if (result != null && result != MobileLifecycleOutcome.APPLIED.wireValue) {
                Log.w(TAG, "Android native service adoption result=$result")
            }
            result
        } catch (error: Throwable) {
            val message = formatError("Android 原生 daemon 服务重新附着失败", error)
            loadError = message
            Log.w(TAG, message, error)
            message
        }
    }

    /** Forward one reducer-authorized physical-network edge to Rust. */
    fun notifyPhysicalNetworkChanged(
        serviceIncarnation: Long,
        expectedBridgeIncarnation: Long,
        kotlinNetworkGeneration: Long,
        networkIdentityHash: String,
    ): String? {
        if (!ensureLoaded()) return loadError
        return try {
            nativeNotifyPhysicalNetworkChanged(
                serviceIncarnation,
                expectedBridgeIncarnation,
                kotlinNetworkGeneration,
                networkIdentityHash,
            )
        } catch (error: Throwable) {
            val message = formatError("Android 物理网络变化通知 Rust 失败", error)
            loadError = message
            Log.w(TAG, message, error)
            message
        }
    }

    /**
     * Stop only the runtime incarnation the caller owns. A zero expected
     * incarnation retains the legacy unscoped call for diagnostics/tests; the
     * VpnService always supplies its bridge incarnation.
     */
    fun stop(expectedIncarnation: Long? = null): Boolean {
        if (!ensureLoaded()) return false
        return try {
            nativeStop(expectedIncarnation ?: 0L)
        } catch (error: Throwable) {
            val message = formatError("Android 原生 daemon 停止失败", error)
            loadError = message
            Log.w(TAG, message, error)
            false
        }
    }

    fun isRunning(): Boolean {
        if (!ensureLoaded()) return false
        return try {
            nativeIsRunning()
        } catch (error: Throwable) {
            val message = formatError("无法读取 Android 原生 daemon 状态", error)
            loadError = message
            Log.w(TAG, message, error)
            false
        }
    }

    fun isReady(): Boolean {
        if (!ensureLoaded()) return false
        return try {
            nativeIsReady()
        } catch (error: Throwable) {
            val message = formatError("无法读取 Android 原生 daemon 就绪状态", error)
            loadError = message
            Log.w(TAG, message, error)
            false
        }
    }

    /**
     * False when the kernel no longer recognizes the local overlay VIP while
     * the detached TUN fd is still alive (EADDRNOTAVAIL). The VPN service must
     * then re-establish its interface instead of leaving a silent half-dead
     * tunnel.
     */
    fun isTunnelAddressHealthy(): Boolean {
        if (!ensureLoaded()) return true
        return try {
            nativeIsTunnelAddressHealthy()
        } catch (error: Throwable) {
            Log.w(TAG, "无法读取 Android VPN 隧道地址状态", error)
            true
        }
    }

    /**
     * The overlay VIP actually registered with the control plane by the Rust
     * daemon. Android's VpnService must configure its TUN with this exact
     * address; otherwise application packets leave the TUN with a different
     * source IP and are dropped as overlay spoofing.
     */
    fun assignedVirtualIp(): String? {
        if (!ensureLoaded()) return null
        return try {
            nativeAssignedVirtualIp()?.trim()?.ifEmpty { null }
        } catch (error: Throwable) {
            Log.w(TAG, "无法读取 Android daemon 分配的虚拟 IP", error)
            null
        }
    }

    fun lastError(): String? {
        if (!ensureLoaded()) return loadError
        return try {
            nativeLastError()?.trim()?.ifEmpty { null } ?: loadError
        } catch (error: Throwable) {
            loadError ?: formatError("无法读取 Android 原生 daemon 错误", error)
        }
    }

    /** Current Rust runtime incarnation, or null when no native runtime owns a slot. */
    fun incarnation(): Long? {
        if (!ensureLoaded()) return null
        return try {
            nativeIncarnation().takeIf { it > 0L }
        } catch (error: Throwable) {
            val message = formatError("无法读取 Android 原生 daemon incarnation", error)
            loadError = message
            Log.w(TAG, message, error)
            null
        }
    }

    private fun formatError(prefix: String, error: Throwable): String {
        val detail = error.message?.trim().orEmpty()
        return if (detail.isEmpty()) {
            "$prefix（${error::class.java.simpleName}）"
        } else {
            "$prefix：$detail"
        }
    }

    private fun closeOwnedFd(fd: Int) {
        if (fd < 0) return
        try {
            ParcelFileDescriptor.adoptFd(fd).close()
        } catch (error: Throwable) {
            Log.w(TAG, "关闭 Android VPN fd 失败", error)
        }
    }

    private external fun nativePrepareRoom(requestJson: String): String?

    private external fun nativeStart(
        service: P2wlanVpnService,
        serviceIncarnation: Long,
        tunFd: Int,
        requestJson: String,
    ): String?

    private external fun nativeAdoptService(
        service: P2wlanVpnService,
        serviceIncarnation: Long,
        expectedBridgeIncarnation: Long,
    ): String?

    private external fun nativeNotifyPhysicalNetworkChanged(
        serviceIncarnation: Long,
        expectedBridgeIncarnation: Long,
        kotlinNetworkGeneration: Long,
        networkIdentityHash: String,
    ): String?

    private external fun nativeStop(expectedIncarnation: Long): Boolean

    private external fun nativeIsRunning(): Boolean

    private external fun nativeIsReady(): Boolean

    private external fun nativeIsTunnelAddressHealthy(): Boolean

    private external fun nativeAssignedVirtualIp(): String?

    private external fun nativeLastError(): String?

    private external fun nativeIncarnation(): Long
}
