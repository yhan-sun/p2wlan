package com.example.p2wlan_flutter_client

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Cancellation handle shared by one tunnel-health request and its watchdog.
 * Cancellation closes both the active HTTP stream and connection so a blocked
 * read is released, and it is bounded to the request's own resources.
 */
internal class TunnelHealthCancellation {
    private val cancelled = AtomicBoolean(false)
    private val resourcesClosed = AtomicBoolean(false)
    private val lock = Any()
    private var connection: HttpURLConnection? = null
    private var stream: InputStream? = null

    fun isCancelled(): Boolean = cancelled.get()

    fun markCancelled(): Boolean = cancelled.compareAndSet(false, true)

    fun cancel() {
        cancelled.set(true)
        closeResources()
    }

    fun closeResources() {
        if (!resourcesClosed.compareAndSet(false, true)) return
        val activeConnection: HttpURLConnection?
        val activeStream: InputStream?
        synchronized(lock) {
            activeConnection = connection
            activeStream = stream
            connection = null
            stream = null
        }
        try {
            activeStream?.close()
        } catch (_: Throwable) {
        }
        try {
            activeConnection?.disconnect()
        } catch (_: Throwable) {
        }
    }

    fun attachConnection(connection: HttpURLConnection) {
        val closeNow = synchronized(lock) {
            if (cancelled.get()) {
                true
            } else {
                this.connection = connection
                false
            }
        }
        if (closeNow) {
            try {
                connection.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    fun attachStream(stream: InputStream) {
        val closeNow = synchronized(lock) {
            if (cancelled.get()) {
                true
            } else {
                this.stream = stream
                false
            }
        }
        if (closeNow) {
            try {
                stream.close()
            } catch (_: Throwable) {
            }
        }
    }

    fun clear() {
        synchronized(lock) {
            connection = null
            stream = null
        }
    }
}

/**
 * One bounded, authenticated loopback `/status` request used to observe the
 * daemon-assigned virtual IP.
 *
 * The caller already holds the current service/request generation; this
 * object re-validates that ownership and the exact request bind before the
 * bearer token is read, attached to the request, or returned with a response.
 * It never uses a system proxy, never follows a redirect, and enforces one
 * monotonic total deadline across connect/headers/body rather than relying on
 * a per-read socket timeout that slow-drip responses can defeat.
 */
internal class TunnelDiagnosticsHttpClient : AutoCloseable {
    private val closed = AtomicBoolean(false)
    private val clockNanos: () -> Long = System::nanoTime
    private val watchdog: ScheduledExecutorService = ScheduledThreadPoolExecutor(
        1,
        ThreadFactory { runnable ->
            Thread(runnable, "p2wlan-vpn-health-deadline").apply { isDaemon = true }
        },
    ).apply {
        setRemoveOnCancelPolicy(true)
        setExecuteExistingDelayedTasksAfterShutdownPolicy(false)
    }
    private val cleanupExecutor: ThreadPoolExecutor = ThreadPoolExecutor(
        1,
        1,
        0L,
        TimeUnit.MILLISECONDS,
        ArrayBlockingQueue<Runnable>(4),
        ThreadFactory { runnable ->
            Thread(runnable, "p2wlan-vpn-health-cancel").apply { isDaemon = true }
        },
        ThreadPoolExecutor.AbortPolicy(),
    )

    /**
     * Mark cancellation immediately, but perform potentially blocking stream
     * close/connection disconnect on the bounded cleanup worker instead of the
     * caller (which may be the service main thread).
     */
    fun cancelAsync(cancellation: TunnelHealthCancellation) {
        if (!cancellation.markCancelled()) return
        try {
            cleanupExecutor.execute { cancellation.closeResources() }
        } catch (_: RejectedExecutionException) {
            // Cleanup capacity is bounded. The cancelled request's total
            // deadline and worker-side finally still release its socket.
        } catch (_: Throwable) {
        }
    }

    fun fetchAssignedVirtualIp(
        endpoint: TunnelDiagnosticsEndpoint,
        diagnosticsBind: String?,
        requestJson: String,
        authFile: File,
        cancellation: TunnelHealthCancellation,
        ownershipGuard: () -> Boolean,
        parseVirtualIp: (String) -> String?,
        totalDeadlineMs: Long = TunnelHealthPolicy.DIAGNOSTICS_TIMEOUT_MS.toLong(),
    ): String? {
        if (closed.get() || cancellation.isCancelled()) return null
        if (!TunnelHealthPolicy.isTrustedDiagnosticsEndpoint(endpoint)) return null
        if (!TunnelHealthPolicy.endpointMatchesBind(endpoint, diagnosticsBind)) return null
        if (requestJson.isEmpty() || !ownershipGuard()) return null
        val url = try {
            URL(endpoint.statusUrl)
        } catch (_: Throwable) {
            return null
        }
        val urlHost = url.host.removePrefix("[").removeSuffix("]")
        if (url.protocol != "http" ||
            urlHost != endpoint.host ||
            url.port != endpoint.port ||
            url.path != "/status" ||
            url.query != null ||
            url.ref != null ||
            url.userInfo != null
        ) {
            return null
        }
        val timeoutMs = totalDeadlineMs.coerceIn(1L, Int.MAX_VALUE.toLong())
        val startedNanos = clockNanos()
        val timeoutNanos = TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        val deadlineExceeded = { clockNanos() - startedNanos >= timeoutNanos }
        val token = readToken(authFile) ?: return null
        if (deadlineExceeded()) return null

        val connection = try {
            // Explicitly bypass the platform proxy. The target must be a
            // numeric loopback endpoint whose port/bind belongs to the
            // currently owned request.
            url.openConnection(Proxy.NO_PROXY) as HttpURLConnection
        } catch (_: Throwable) {
            return null
        }
        cancellation.attachConnection(connection)
        var watchdogFuture: ScheduledFuture<*>? = null
        try {
            if (cancellation.isCancelled() || deadlineExceeded() || !ownershipGuard()) return null
            val remainingNanos = timeoutNanos - (clockNanos() - startedNanos)
            if (remainingNanos <= 0L) return null
            val remainingTimeoutMs = ((remainingNanos + 999_999L) / 1_000_000L)
                .coerceIn(1L, Int.MAX_VALUE.toLong())
            connection.requestMethod = "GET"
            connection.connectTimeout = remainingTimeoutMs.toInt()
            connection.readTimeout = remainingTimeoutMs.toInt()
            connection.useCaches = false
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Accept", "application/json")
            if (connection.usingProxy()) return null
            watchdogFuture = try {
                watchdog.schedule(
                    { cancelAsync(cancellation) },
                    remainingTimeoutMs,
                    TimeUnit.MILLISECONDS,
                )
            } catch (_: Throwable) {
                return null
            }
            // Re-check ownership and the trusted target immediately before the
            // bearer token is attached. requestJson is kept in the guard
            // contract so a stale request cannot borrow the fixed auth file.
            if (!ownershipGuard() || cancellation.isCancelled() || deadlineExceeded()) return null
            val stillTrusted = TunnelHealthPolicy.endpointMatchesBind(endpoint, diagnosticsBind) &&
                requestJson.isNotEmpty()
            if (!stillTrusted) return null
            connection.setRequestProperty("Authorization", "Bearer $token")
            if (!ownershipGuard() || cancellation.isCancelled() || deadlineExceeded()) return null
            val responseCode = connection.responseCode
            if (responseCode != HttpURLConnection.HTTP_OK) return null
            val input = connection.inputStream
            cancellation.attachStream(input)
            if (!ownershipGuard() || cancellation.isCancelled() || deadlineExceeded()) return null
            val body = readBoundedBody(
                input,
                cancellation,
                ownershipGuard,
                deadlineExceeded,
            ) ?: return null
            if (!ownershipGuard() || cancellation.isCancelled() || deadlineExceeded()) return null
            val assigned = parseVirtualIp(body)
            return if (!ownershipGuard() || cancellation.isCancelled()) null else assigned
        } catch (_: Throwable) {
            return null
        } finally {
            watchdogFuture?.cancel(false)
            cancellation.clear()
            try {
                connection.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    private fun readToken(authFile: File): String? {
        return try {
            if (!authFile.isFile || authFile.length() <= 0L || authFile.length() > 4096L) {
                return null
            }
            val token = authFile.readText(Charsets.UTF_8).trim()
            token.takeIf { it.isNotEmpty() }
        } catch (_: Throwable) {
            null
        }
    }

    private fun readBoundedBody(
        stream: InputStream,
        cancellation: TunnelHealthCancellation,
        ownershipGuard: () -> Boolean,
        deadlineExceeded: () -> Boolean,
    ): String? {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(2048)
        var total = 0
        while (true) {
            if (cancellation.isCancelled() || deadlineExceeded() || !ownershipGuard()) {
                return null
            }
            val count = stream.read(buffer)
            if (count < 0) break
            if (count == 0) continue
            total += count
            if (total > TunnelHealthPolicy.MAX_DIAGNOSTICS_BODY_BYTES) return null
            output.write(buffer, 0, count)
            if (cancellation.isCancelled() || deadlineExceeded() || !ownershipGuard()) {
                return null
            }
        }
        return String(output.toByteArray(), Charsets.UTF_8)
    }

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            try {
                watchdog.shutdownNow()
            } catch (_: Throwable) {
            }
            try {
                // Let already-submitted bounded cleanup tasks run; callers
                // must not block waiting for a socket close to finish.
                cleanupExecutor.shutdown()
            } catch (_: Throwable) {
            }
        }
    }
}
