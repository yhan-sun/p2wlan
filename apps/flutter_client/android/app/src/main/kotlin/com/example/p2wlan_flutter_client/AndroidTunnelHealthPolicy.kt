package com.example.p2wlan_flutter_client

import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException

internal data class TunnelDiagnosticsEndpoint(
    val host: String,
    val port: Int,
) {
    val statusUrl: String
        get() {
            val formattedHost = if (host.contains(':')) "[$host]" else host
            return "http://$formattedHost:$port/status"
        }
}

internal enum class TunnelHealthObservation {
    HEALTHY,
    UNHEALTHY,
    UNKNOWN,
}

internal data class TunnelHealthReport(
    val observation: TunnelHealthObservation,
    val targetVirtualIp: String? = null,
)

internal data class TunnelHealthAction(
    val nextStreak: Int,
    val rebuild: Boolean,
)

/**
 * Pure Android tunnel-health decisions shared by VpnService and JVM tests.
 *
 * The daemon's diagnostics endpoint is the only authoritative source for the
 * assigned VIP; the local UDP bind probe independently detects a lost TUN
 * address. Unknown observations never count as healthy and never trigger a
 * rebuild on their own.
 */
internal object TunnelHealthPolicy {
    const val MAX_CONSECUTIVE_UNHEALTHY = 3
    const val REBUILD_COOLDOWN_MS = 60_000L
    const val HEALTH_CHECK_INTERVAL_MS = 5_000L
    const val FIRST_HEALTH_CHECK_DELAY_MS = 1_000L
    const val DIAGNOSTICS_TIMEOUT_MS = 1_500
    const val MAX_DIAGNOSTICS_BODY_BYTES = 256 * 1024
    const val REBUILD_STOP_WAIT_MS = 3_000L

    fun parseDiagnosticsEndpoint(bind: String?): TunnelDiagnosticsEndpoint? {
        val value = bind?.trim().orEmpty()
        if (value.isEmpty()) return null
        val host: String
        val portText: String
        if (value.startsWith("[")) {
            val closing = value.indexOf(']')
            if (closing <= 1 || closing + 2 > value.length || value[closing + 1] != ':') {
                return null
            }
            host = value.substring(1, closing)
            portText = value.substring(closing + 2)
            if (host != "::1") return null
        } else {
            val separator = value.lastIndexOf(':')
            if (separator <= 0) return null
            host = value.substring(0, separator)
            portText = value.substring(separator + 1)
            if (host != "localhost" && !isLoopbackIpv4(host)) return null
        }
        val port = portText.toIntOrNull() ?: return null
        if (port !in 1..65535) return null
        return TunnelDiagnosticsEndpoint(host = host, port = port)
    }

    fun normalizeIpv4(value: String?): String? {
        val parts = value?.trim()?.split('.') ?: return null
        if (parts.size != 4) return null
        for (part in parts) {
            if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' }) return null
            if (part.length > 1 && part.startsWith('0')) return null
            val number = part.toIntOrNull() ?: return null
            if (number !in 0..255) return null
        }
        return parts.joinToString(".")
    }

    fun isLoopbackIpv4(host: String): Boolean {
        val normalized = normalizeIpv4(host) ?: return false
        return normalized.substringBefore('.') == "127"
    }

    fun evaluate(
        tunnelAddress: String?,
        assignedVirtualIp: String?,
        localAddressBindable: Boolean?,
    ): TunnelHealthReport {
        val tunnel = normalizeIpv4(tunnelAddress)
        val assigned = normalizeIpv4(assignedVirtualIp)
        if (localAddressBindable == false) {
            val target = if (assigned != null && tunnel != null && assigned != tunnel) assigned else null
            return TunnelHealthReport(TunnelHealthObservation.UNHEALTHY, target)
        }
        if (tunnel == null || assigned == null) {
            return TunnelHealthReport(TunnelHealthObservation.UNKNOWN)
        }
        if (assigned != tunnel) {
            return TunnelHealthReport(TunnelHealthObservation.UNHEALTHY, assigned)
        }
        return if (localAddressBindable == true) {
            TunnelHealthReport(TunnelHealthObservation.HEALTHY)
        } else {
            TunnelHealthReport(TunnelHealthObservation.UNKNOWN)
        }
    }

    fun nextAction(
        currentStreak: Int,
        observation: TunnelHealthObservation,
        cooldownActive: Boolean,
    ): TunnelHealthAction {
        if (observation != TunnelHealthObservation.UNHEALTHY) {
            return TunnelHealthAction(nextStreak = 0, rebuild = false)
        }
        if (cooldownActive) {
            return TunnelHealthAction(nextStreak = 0, rebuild = false)
        }
        val streak = currentStreak.coerceAtLeast(0) + 1
        return if (streak >= MAX_CONSECUTIVE_UNHEALTHY) {
            TunnelHealthAction(nextStreak = 0, rebuild = true)
        } else {
            TunnelHealthAction(nextStreak = streak, rebuild = false)
        }
    }
}

internal object TunnelAddressProbe {
    /**
     * Returns true when the local IPv4 address can currently be bound, false
     * when the kernel rejects it (lost TUN address), and null when the probe
     * cannot determine the state. Never fail open as healthy.
     */
    fun isBindable(ip: String?): Boolean? {
        val normalized = TunnelHealthPolicy.normalizeIpv4(ip) ?: return null
        val bytes = normalized.split('.').map { it.toInt().toByte() }.toByteArray()
        return try {
            val address = InetAddress.getByAddress(bytes)
            DatagramSocket(null).use { socket ->
                socket.bind(InetSocketAddress(address, 0))
            }
            true
        } catch (_: SocketException) {
            false
        } catch (_: Throwable) {
            null
        }
    }
}
