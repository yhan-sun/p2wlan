package com.example.p2wlan_flutter_client

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketAddress
import java.net.URI
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

class TunnelDiagnosticsHttpClientTest {
    private class PlainHttpServer(
        private val handler: (Socket) -> Unit,
    ) : AutoCloseable {
        private val server = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        val port: Int = server.localPort
        val requestCount = AtomicInteger(0)
        private val sockets: MutableList<Socket> =
            Collections.synchronizedList(mutableListOf())
        private val thread = thread(
            start = true,
            isDaemon = true,
            name = "p2wlan-test-http-server",
        ) {
            while (!server.isClosed) {
                try {
                    val socket = server.accept()
                    sockets.add(socket)
                    requestCount.incrementAndGet()
                    handler(socket)
                } catch (_: Throwable) {
                    if (server.isClosed) break
                }
            }
        }

        override fun close() {
            try {
                server.close()
            } catch (_: Throwable) {
            }
            synchronized(sockets) {
                for (socket in sockets) {
                    try {
                        socket.close()
                    } catch (_: Throwable) {
                    }
                }
                sockets.clear()
            }
            thread.join(1_000)
        }
    }

    private fun readHeaders(socket: Socket): List<String> {
        val input = socket.getInputStream()
        val headers = mutableListOf<String>()
        val line = StringBuilder()
        while (true) {
            val byte = input.read()
            if (byte < 0) break
            if (byte == '\n'.code) {
                val text = line.toString().trimEnd('\r')
                line.setLength(0)
                if (text.isEmpty()) break
                headers += text
            } else {
                line.append(byte.toChar())
            }
        }
        return headers
    }

    private fun respondJson(socket: Socket, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 200 OK\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: ${bytes.size}\r\n" +
            "Connection: close\r\n\r\n"
        socket.getOutputStream().write(head.toByteArray(Charsets.UTF_8))
        socket.getOutputStream().write(bytes)
        socket.getOutputStream().flush()
    }

    private fun parseVirtualIp(body: String): String? {
        val match = Regex("\"virtual_ip\"\\s*:\\s*\"([^\"]*)\"").find(body) ?: return null
        return TunnelHealthPolicy.normalizeIpv4(match.groupValues[1])
    }

    private fun tokenFile(token: String = "test-token"): File {
        val file = Files.createTempFile("p2wlan-vip-test", ".auth").toFile()
        file.writeText(token, Charsets.UTF_8)
        return file
    }

    private fun fetch(
        client: TunnelDiagnosticsHttpClient,
        target: PlainHttpServer,
        auth: File,
        bind: String = "127.0.0.1:${target.port}",
        requestJson: String = "{\"diagnostics_bind\":\"$bind\"}",
        cancellation: TunnelHealthCancellation = TunnelHealthCancellation(),
        ownershipGuard: () -> Boolean = { true },
        totalDeadlineMs: Long = 1_500L,
    ): String? {
        return client.fetchAssignedVirtualIp(
            endpoint = TunnelHealthPolicy.parseDiagnosticsEndpoint("127.0.0.1:${target.port}")!!,
            diagnosticsBind = bind,
            requestJson = requestJson,
            authFile = auth,
            cancellation = cancellation,
            ownershipGuard = ownershipGuard,
            parseVirtualIp = ::parseVirtualIp,
            totalDeadlineMs = totalDeadlineMs,
        )
    }

    @Test
    fun authenticatedLoopbackRequestBypassesSystemProxyAndDoesNotLeakToken() {
        val originalSelector = ProxySelector.getDefault()
        val targetHeaders = AtomicReference<List<String>>(emptyList())
        val proxy = PlainHttpServer { socket ->
            readHeaders(socket)
            respondJson(socket, "{\"virtual_ip\":\"10.20.0.99\"}")
        }
        val target = PlainHttpServer { socket ->
            targetHeaders.set(readHeaders(socket))
            respondJson(socket, "{\"virtual_ip\":\"10.20.0.7\"}")
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        try {
            ProxySelector.setDefault(object : ProxySelector() {
                override fun select(uri: URI?): List<Proxy> =
                    listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", proxy.port)))

                override fun connectFailed(uri: URI?, sa: SocketAddress?, ioe: IOException?) {
                }
            })
            val result = fetch(client, target, auth)
            assertEquals("10.20.0.7", result)
            assertEquals(1, target.requestCount.get())
            assertEquals(0, proxy.requestCount.get())
            val authorization = targetHeaders.get().firstOrNull {
                it.startsWith("Authorization:", ignoreCase = true)
            }
            assertEquals("Authorization: Bearer test-token", authorization)
            assertTrue(
                targetHeaders.get().none {
                    it.contains("Proxy-Connection", ignoreCase = true)
                },
            )
        } finally {
            client.close()
            ProxySelector.setDefault(originalSelector)
            proxy.close()
            target.close()
            auth.delete()
        }
    }

    @Test
    fun redirectResponseIsNotFollowedAndTokenIsNotForwarded() {
        val redirectTargetHeaders = AtomicReference<List<String>>(emptyList())
        val redirectTarget = PlainHttpServer { socket ->
            redirectTargetHeaders.set(readHeaders(socket))
            respondJson(socket, "{\"virtual_ip\":\"10.20.0.99\"}")
        }
        val originHeaders = AtomicReference<List<String>>(emptyList())
        val origin = PlainHttpServer { socket ->
            originHeaders.set(readHeaders(socket))
            val location = "http://127.0.0.1:${redirectTarget.port}/status"
            val response = "HTTP/1.1 302 Found\r\n" +
                "Location: $location\r\n" +
                "Content-Length: 0\r\n" +
                "Connection: close\r\n\r\n"
            socket.getOutputStream().write(response.toByteArray(Charsets.UTF_8))
            socket.getOutputStream().flush()
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        try {
            val result = fetch(client, origin, auth)
            assertNull(result)
            assertEquals(1, origin.requestCount.get())
            assertEquals(0, redirectTarget.requestCount.get())
            assertTrue(
                originHeaders.get().any {
                    it.startsWith("Authorization: Bearer test-token")
                },
            )
            assertTrue(redirectTargetHeaders.get().isEmpty())
        } finally {
            client.close()
            origin.close()
            redirectTarget.close()
            auth.delete()
        }
    }

    @Test(timeout = 5_000)
    fun slowDripResponseStopsAtTotalMonotonicDeadline() {
        val slow = PlainHttpServer { socket ->
            readHeaders(socket)
            val out = socket.getOutputStream()
            out.write(
                ("HTTP/1.1 200 OK\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Connection: close\r\n\r\n").toByteArray(Charsets.UTF_8),
            )
            out.flush()
            val body = "{\"virtual_ip\":\"10.20.0.7\"}".toByteArray(Charsets.UTF_8)
            var index = 0
            val end = System.nanoTime() + 1_500_000_000L
            while (System.nanoTime() < end) {
                try {
                    out.write(body, index, 1)
                    out.flush()
                } catch (_: Throwable) {
                    break
                }
                index = (index + 1) % body.size
                try {
                    Thread.sleep(40L)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        try {
            val started = System.nanoTime()
            val result = fetch(client, slow, auth, totalDeadlineMs = 250L)
            val elapsedMs = (System.nanoTime() - started) / 1_000_000L
            assertNull(result)
            assertTrue("slow response exceeded monotonic deadline: ${elapsedMs}ms", elapsedMs < 1_000L)
        } finally {
            client.close()
            slow.close()
            auth.delete()
        }
    }

    @Test(timeout = 5_000)
    fun cancellationReleasesSlowReaderAndWorker() {
        val requestReceived = CountDownLatch(1)
        val slow = PlainHttpServer { socket ->
            readHeaders(socket)
            val out = socket.getOutputStream()
            out.write(
                ("HTTP/1.1 200 OK\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Connection: close\r\n\r\n").toByteArray(Charsets.UTF_8),
            )
            out.flush()
            requestReceived.countDown()
            val body = "{\"virtual_ip\":\"10.20.0.7\"}".toByteArray(Charsets.UTF_8)
            var index = 0
            val end = System.nanoTime() + 3_000_000_000L
            while (System.nanoTime() < end) {
                try {
                    out.write(body, index, 1)
                    out.flush()
                } catch (_: Throwable) {
                    break
                }
                index = (index + 1) % body.size
                try {
                    Thread.sleep(40L)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        try {
            val cancellation = TunnelHealthCancellation()
            val result = AtomicReference<String?>(null)
            val worker = thread(start = true) {
                result.set(
                    fetch(
                        client,
                        slow,
                        auth,
                        cancellation = cancellation,
                        totalDeadlineMs = 3_000L,
                    ),
                )
            }
            assertTrue(requestReceived.await(1_000, TimeUnit.MILLISECONDS))
            val cancelStart = System.nanoTime()
            client.cancelAsync(cancellation)
            worker.join(1_000)
            val cancelElapsedMs = (System.nanoTime() - cancelStart) / 1_000_000L
            assertFalse("worker remained blocked after cancellation", worker.isAlive)
            assertTrue("cancellation cleanup exceeded bound: ${cancelElapsedMs}ms", cancelElapsedMs < 900L)
            assertNull(result.get())
        } finally {
            client.close()
            slow.close()
            auth.delete()
        }
    }

    @Test(timeout = 5_000)
    fun cancelAsyncDoesNotBlockCallerWhileStreamCloseIsBlocked() {
        val closeStarted = CountDownLatch(1)
        val releaseClose = CountDownLatch(1)
        val client = TunnelDiagnosticsHttpClient()
        val cancellation = TunnelHealthCancellation()
        try {
            cancellation.attachStream(object : InputStream() {
                override fun read(): Int = -1

                override fun close() {
                    closeStarted.countDown()
                    releaseClose.await(2, TimeUnit.SECONDS)
                }
            })
            val started = System.nanoTime()
            client.cancelAsync(cancellation)
            val elapsedMs = (System.nanoTime() - started) / 1_000_000L
            assertTrue(cancellation.isCancelled())
            assertTrue("cancelAsync blocked caller for ${elapsedMs}ms", elapsedMs < 300L)
            assertTrue(closeStarted.await(500, TimeUnit.MILLISECONDS))
        } finally {
            releaseClose.countDown()
            client.close()
        }
    }

    @Test
    fun mismatchedTargetPortOrLostOwnershipNeverSendsToken() {
        val headers = AtomicReference<List<String>>(emptyList())
        val target = PlainHttpServer { socket ->
            headers.set(readHeaders(socket))
            respondJson(socket, "{\"virtual_ip\":\"10.20.0.7\"}")
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        try {
            val wrongPort = if (target.port == 65535) target.port - 1 else target.port + 1
            val mismatch = fetch(
                client,
                target,
                auth,
                bind = "127.0.0.1:$wrongPort",
            )
            assertNull(mismatch)
            assertEquals(0, target.requestCount.get())

            val unauthorized = fetch(
                client,
                target,
                auth,
                ownershipGuard = { false },
            )
            assertNull(unauthorized)
            assertEquals(0, target.requestCount.get())
            assertTrue(headers.get().isEmpty())
        } finally {
            client.close()
            target.close()
            auth.delete()
        }
    }

    @Test(timeout = 5_000)
    fun lateResponseAfterOwnershipLossDoesNotReturnStaleVirtualIp() {
        val requestReceived = CountDownLatch(1)
        val releaseResponse = CountDownLatch(1)
        val target = PlainHttpServer { socket ->
            readHeaders(socket)
            requestReceived.countDown()
            releaseResponse.await(2, TimeUnit.SECONDS)
            respondJson(socket, "{\"virtual_ip\":\"10.20.0.7\"}")
        }
        val auth = tokenFile()
        val client = TunnelDiagnosticsHttpClient()
        val ownership = AtomicBoolean(true)
        try {
            val result = AtomicReference<String?>(null)
            val worker = thread(start = true) {
                result.set(
                    fetch(
                        client,
                        target,
                        auth,
                        ownershipGuard = { ownership.get() },
                    ),
                )
            }
            assertTrue(requestReceived.await(1_000, TimeUnit.MILLISECONDS))
            ownership.set(false)
            releaseResponse.countDown()
            worker.join(1_000)
            assertFalse(worker.isAlive)
            assertNull(result.get())
        } finally {
            client.close()
            target.close()
            auth.delete()
        }
    }
}
