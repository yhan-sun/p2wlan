package com.example.p2wlan_flutter_client

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidTunnelHealthPolicyTest {
    @Test
    fun diagnosticsEndpointUsesRequestBindAndOnlyAcceptsLoopback() {
        val ipv4 = TunnelHealthPolicy.parseDiagnosticsEndpoint("127.0.0.1:39277")
        assertEquals("127.0.0.1", ipv4?.host)
        assertEquals(39277, ipv4?.port)
        assertEquals("http://127.0.0.1:39277/status", ipv4?.statusUrl)

        val localhost = TunnelHealthPolicy.parseDiagnosticsEndpoint("localhost:45000")
        assertEquals("127.0.0.1", localhost?.host)
        assertEquals("http://127.0.0.1:45000/status", localhost?.statusUrl)

        val ipv6 = TunnelHealthPolicy.parseDiagnosticsEndpoint("[::1]:39277")
        assertEquals("::1", ipv6?.host)
        assertEquals("http://[::1]:39277/status", ipv6?.statusUrl)

        for (invalid in listOf(
            null,
            "",
            "   ",
            "127.0.0.1",
            "127.0.0.1:0",
            "127.0.0.1:65536",
            "127.0.0.1:abc",
            "192.168.1.10:39277",
            "example.com:39277",
            "localhost.:45000",
            "127.000.0.1:39277",
            "127.0.0.01:39277",
            "http://127.0.0.1:39277",
            "127.0.0.1:39277/status",
            "127.0.0.1:39277?x=1",
            "user@127.0.0.1:39277",
            "[::1:39277",
            "[::ffff:127.0.0.1]:39277",
            "[2001:db8::1]:39277",
        )) {
            assertNull("expected reject: $invalid", TunnelHealthPolicy.parseDiagnosticsEndpoint(invalid))
        }
    }

    @Test
    fun endpointMustMatchTrustedRequestBindBeforeTokenTarget() {
        val endpoint = TunnelHealthPolicy.parseDiagnosticsEndpoint("localhost:45000")
        assertTrue(endpoint != null && TunnelHealthPolicy.isTrustedDiagnosticsEndpoint(endpoint))
        assertTrue(TunnelHealthPolicy.endpointMatchesBind(endpoint!!, "127.0.0.1:45000"))
        assertFalse(TunnelHealthPolicy.endpointMatchesBind(endpoint, "127.0.0.1:45001"))
        assertFalse(TunnelHealthPolicy.endpointMatchesBind(endpoint, "192.0.2.10:45000"))
        assertFalse(
            TunnelHealthPolicy.isTrustedDiagnosticsEndpoint(
                TunnelDiagnosticsEndpoint("192.0.2.10", 45000),
            ),
        )
    }

    @Test
    fun lateReportAndUserStopAndRotationCannotCommitOrRebuild() {
        val bind = "127.0.0.1:45000"
        val endpoint = TunnelHealthPolicy.parseDiagnosticsEndpoint(bind)!!
        val token = TunnelHealthCheckToken(
            serviceIncarnation = 7L,
            monitorGeneration = 11L,
            requestRevision = 3L,
            requestJson = "{\"diagnostics_bind\":\"$bind\"}",
            diagnosticsBind = bind,
            endpoint = endpoint,
        )
        val owner = TunnelHealthOwnerSnapshot(
            serviceIncarnation = 7L,
            monitorGeneration = 11L,
            requestRevision = 3L,
            requestJson = token.requestJson,
            explicitStop = false,
            serviceRunning = true,
            serviceOwned = true,
            lifecycleAccepted = true,
        )
        assertTrue(TunnelHealthPolicy.canCommitHealthReport(owner, token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(serviceIncarnation = 8L), token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(monitorGeneration = 12L), token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(requestRevision = 4L), token))
        assertFalse(
            TunnelHealthPolicy.canCommitHealthReport(
                owner.copy(requestJson = "{\"diagnostics_bind\":\"127.0.0.1:45001\"}"),
                token,
            ),
        )
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(explicitStop = true), token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(serviceRunning = false), token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(serviceOwned = false), token))
        assertFalse(TunnelHealthPolicy.canCommitHealthReport(owner.copy(lifecycleAccepted = false), token))

        val rebuildOwner = owner.copy(serviceRunning = false, monitorGeneration = 12L)
        assertTrue(
            TunnelHealthPolicy.canRebuildTunnel(
                rebuildOwner,
                token,
                expectedRequestRevision = 3L,
                expectedRequestJson = token.requestJson,
                waitGenerationCurrent = true,
            ),
        )
        val updatedRequest = "{\"diagnostics_bind\":\"$bind\",\"virtual_ip\":\"10.20.0.7\"}"
        val updatedOwner = owner.copy(
            serviceRunning = false,
            monitorGeneration = 12L,
            requestRevision = 4L,
            requestJson = updatedRequest,
        )
        assertTrue(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner,
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner,
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = false,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner.copy(explicitStop = true),
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner.copy(serviceIncarnation = 8L),
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner.copy(lifecycleAccepted = false),
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner.copy(requestRevision = 5L),
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
        assertFalse(
            TunnelHealthPolicy.canRebuildTunnel(
                updatedOwner.copy(requestJson = "{\"diagnostics_bind\":\"$bind\",\"virtual_ip\":\"10.20.0.8\"}"),
                token,
                expectedRequestRevision = 4L,
                expectedRequestJson = updatedRequest,
                waitGenerationCurrent = true,
            ),
        )
    }

    @Test
    fun virtualIpNormalizationRejectsMalformedAndNonCanonicalValues() {
        assertEquals("10.20.0.7", TunnelHealthPolicy.normalizeIpv4(" 10.20.0.7 "))
        assertNull(TunnelHealthPolicy.normalizeIpv4(null))
        assertNull(TunnelHealthPolicy.normalizeIpv4(""))
        assertNull(TunnelHealthPolicy.normalizeIpv4("10.20.0"))
        assertNull(TunnelHealthPolicy.normalizeIpv4("10.20.0.256"))
        assertNull(TunnelHealthPolicy.normalizeIpv4("10.20.0.1.2"))
        assertNull(TunnelHealthPolicy.normalizeIpv4("10.020.0.1"))
        assertNull(TunnelHealthPolicy.normalizeIpv4("10.20.0.01"))
    }

    @Test
    fun assignedVipMismatchIsReportedAsUnhealthyWithTargetAddress() {
        val report = TunnelHealthPolicy.evaluate(
            tunnelAddress = "10.20.0.1",
            assignedVirtualIp = "10.20.0.7",
            localAddressBindable = true,
        )
        assertEquals(TunnelHealthObservation.UNHEALTHY, report.observation)
        assertEquals("10.20.0.7", report.targetVirtualIp)
    }

    @Test
    fun lostLocalAddressIsUnhealthyEvenWithoutTrustedAssignedVip() {
        val report = TunnelHealthPolicy.evaluate(
            tunnelAddress = "10.20.0.1",
            assignedVirtualIp = null,
            localAddressBindable = false,
        )
        assertEquals(TunnelHealthObservation.UNHEALTHY, report.observation)
        assertNull(report.targetVirtualIp)
    }

    @Test
    fun missingObservationsStayUnknownInsteadOfReportingHealthy() {
        assertFalse(
            TunnelHealthPolicy.evaluate(
                tunnelAddress = "10.20.0.1",
                assignedVirtualIp = "10.20.0.1",
                localAddressBindable = true,
            ).observation == TunnelHealthObservation.UNKNOWN,
        )
        assertEquals(
            TunnelHealthObservation.UNKNOWN,
            TunnelHealthPolicy.evaluate(
                tunnelAddress = "10.20.0.1",
                assignedVirtualIp = null,
                localAddressBindable = true,
            ).observation,
        )
        assertEquals(
            TunnelHealthObservation.UNKNOWN,
            TunnelHealthPolicy.evaluate(
                tunnelAddress = "10.20.0.1",
                assignedVirtualIp = "10.20.0.1",
                localAddressBindable = null,
            ).observation,
        )
        assertEquals(
            TunnelHealthObservation.UNKNOWN,
            TunnelHealthPolicy.evaluate(
                tunnelAddress = null,
                assignedVirtualIp = "10.20.0.1",
                localAddressBindable = true,
            ).observation,
        )
    }

    @Test
    fun matchedBindableVipIsHealthy() {
        val report = TunnelHealthPolicy.evaluate(
            tunnelAddress = "10.20.0.1",
            assignedVirtualIp = "10.20.0.1",
            localAddressBindable = true,
        )
        assertEquals(TunnelHealthObservation.HEALTHY, report.observation)
    }

    @Test
    fun repeatedUnhealthyObservationsTriggerOneBoundedRebuild() {
        var streak = 0
        var rebuilds = 0
        repeat(2) {
            val action = TunnelHealthPolicy.nextAction(
                currentStreak = streak,
                observation = TunnelHealthObservation.UNHEALTHY,
                cooldownActive = false,
            )
            streak = action.nextStreak
            if (action.rebuild) rebuilds++
            assertFalse(action.rebuild)
        }
        val third = TunnelHealthPolicy.nextAction(
            currentStreak = streak,
            observation = TunnelHealthObservation.UNHEALTHY,
            cooldownActive = false,
        )
        assertTrue(third.rebuild)
        assertEquals(0, third.nextStreak)
        rebuilds++

        val cooldown = TunnelHealthPolicy.nextAction(
            currentStreak = 2,
            observation = TunnelHealthObservation.UNHEALTHY,
            cooldownActive = true,
        )
        assertFalse(cooldown.rebuild)
        assertEquals(0, cooldown.nextStreak)
        assertEquals(1, rebuilds)
    }

    @Test
    fun unknownAndHealthyObservationsResetFailureStreak() {
        for (observation in listOf(TunnelHealthObservation.HEALTHY, TunnelHealthObservation.UNKNOWN)) {
            val action = TunnelHealthPolicy.nextAction(
                currentStreak = 2,
                observation = observation,
                cooldownActive = false,
            )
            assertFalse(action.rebuild)
            assertEquals(0, action.nextStreak)
        }
    }

    @Test
    fun localAddressProbeUsesCanonicalIpv4AndNeverTreatsUnknownAsHealthy() {
        assertEquals(true, TunnelAddressProbe.isBindable("127.0.0.1"))
        assertEquals(false, TunnelAddressProbe.isBindable("192.0.2.1"))
        assertNull(TunnelAddressProbe.isBindable("not-an-ip"))
        assertNull(TunnelAddressProbe.isBindable("10.20.0.01"))
    }

    @Test
    fun rebuildWaitTimeoutAbortsSafelyAndNeverStopsForeignNative() {
        val bind = "127.0.0.1:45000"
        val requestJson = "{\"diagnostics_bind\":\"$bind\"}"
        val token = TunnelHealthCheckToken(
            serviceIncarnation = 7L,
            monitorGeneration = 11L,
            requestRevision = 3L,
            requestJson = requestJson,
            diagnosticsBind = bind,
            endpoint = TunnelHealthPolicy.parseDiagnosticsEndpoint(bind),
        )
        val owner = TunnelHealthOwnerSnapshot(
            serviceIncarnation = 7L,
            monitorGeneration = 12L,
            requestRevision = 3L,
            requestJson = requestJson,
            explicitStop = false,
            serviceRunning = false,
            serviceOwned = true,
            lifecycleAccepted = true,
        )
        val waiting = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = true,
            nativeRunning = true,
            currentNativeIncarnation = 19L,
            expectedBridgeIncarnation = 19L,
            deadlineElapsed = false,
        )
        assertEquals(TunnelRebuildWaitAction.WAIT, waiting.action)
        assertFalse(waiting.stopExpectedBridge)

        val timeoutOwned = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = true,
            nativeRunning = true,
            currentNativeIncarnation = 19L,
            expectedBridgeIncarnation = 19L,
            deadlineElapsed = true,
        )
        assertEquals(TunnelRebuildWaitAction.ABORT_TIMEOUT, timeoutOwned.action)
        assertTrue(timeoutOwned.stopExpectedBridge)

        for (currentIncarnation in listOf(null, 20L)) {
            val foreign = TunnelHealthPolicy.decideRebuildWait(
                owner = owner,
                token = token,
                expectedRequestRevision = 3L,
                expectedRequestJson = requestJson,
                waitGenerationCurrent = true,
                nativeRunning = true,
                currentNativeIncarnation = currentIncarnation,
                expectedBridgeIncarnation = 19L,
                deadlineElapsed = true,
            )
            assertEquals(TunnelRebuildWaitAction.ABORT_TIMEOUT, foreign.action)
            assertFalse(foreign.stopExpectedBridge)
        }
        val noOwnedIncarnation = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = true,
            nativeRunning = true,
            currentNativeIncarnation = 19L,
            expectedBridgeIncarnation = 0L,
            deadlineElapsed = true,
        )
        assertEquals(TunnelRebuildWaitAction.ABORT_TIMEOUT, noOwnedIncarnation.action)
        assertFalse(noOwnedIncarnation.stopExpectedBridge)

        val normalExit = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = true,
            nativeRunning = false,
            currentNativeIncarnation = null,
            expectedBridgeIncarnation = 19L,
            deadlineElapsed = false,
        )
        assertEquals(TunnelRebuildWaitAction.RESTART, normalExit.action)
        val normalExitAfterDeadline = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = true,
            nativeRunning = false,
            currentNativeIncarnation = null,
            expectedBridgeIncarnation = 19L,
            deadlineElapsed = true,
        )
        assertEquals(TunnelRebuildWaitAction.RESTART, normalExitAfterDeadline.action)

        val takeoverCases = listOf(
            owner.copy(serviceIncarnation = 8L),
            owner.copy(requestRevision = 4L),
            owner.copy(requestJson = "{\"diagnostics_bind\":\"127.0.0.1:45001\"}"),
            owner.copy(explicitStop = true),
            owner.copy(lifecycleAccepted = false),
            owner.copy(serviceOwned = false),
        )
        for (staleOwner in takeoverCases) {
            val stale = TunnelHealthPolicy.decideRebuildWait(
                owner = staleOwner,
                token = token,
                expectedRequestRevision = 3L,
                expectedRequestJson = requestJson,
                waitGenerationCurrent = true,
                nativeRunning = true,
                currentNativeIncarnation = 19L,
                expectedBridgeIncarnation = 19L,
                deadlineElapsed = true,
            )
            assertEquals(TunnelRebuildWaitAction.STALE, stale.action)
            assertFalse(stale.stopExpectedBridge)
        }
        val staleGeneration = TunnelHealthPolicy.decideRebuildWait(
            owner = owner,
            token = token,
            expectedRequestRevision = 3L,
            expectedRequestJson = requestJson,
            waitGenerationCurrent = false,
            nativeRunning = true,
            currentNativeIncarnation = 19L,
            expectedBridgeIncarnation = 19L,
            deadlineElapsed = true,
        )
        assertEquals(TunnelRebuildWaitAction.STALE, staleGeneration.action)
        assertFalse(staleGeneration.stopExpectedBridge)
    }

    @Test
    fun rebuildRestartRequiresStoppedNativeAndCurrentRequest() {
        val bind = "127.0.0.1:45000"
        val requestJson = "{\"diagnostics_bind\":\"$bind\"}"
        val owner = TunnelHealthOwnerSnapshot(
            serviceIncarnation = 7L,
            monitorGeneration = 12L,
            requestRevision = 3L,
            requestJson = requestJson,
            explicitStop = false,
            serviceRunning = false,
            serviceOwned = true,
            lifecycleAccepted = true,
        )
        assertTrue(TunnelHealthPolicy.canRestartOwner(owner, 3L, requestJson))
        assertTrue(TunnelHealthPolicy.canStartAutomaticRestart(owner, 3L, requestJson, false))
        assertFalse(TunnelHealthPolicy.canStartAutomaticRestart(owner, 3L, requestJson, true))
        assertTrue(TunnelHealthPolicy.canRestartOwner(owner, 3L, requestJson))
        assertFalse(TunnelHealthPolicy.canRestartOwner(owner.copy(serviceRunning = true), 3L, requestJson))
        assertFalse(TunnelHealthPolicy.canRestartOwner(owner.copy(explicitStop = true), 3L, requestJson))
        assertFalse(TunnelHealthPolicy.canRestartOwner(owner.copy(serviceOwned = false), 3L, requestJson))
        assertFalse(TunnelHealthPolicy.canRestartOwner(owner.copy(lifecycleAccepted = false), 3L, requestJson))
        assertFalse(TunnelHealthPolicy.canRestartOwner(owner, 4L, requestJson))
        assertFalse(
            TunnelHealthPolicy.canRestartOwner(
                owner,
                3L,
                "{\"diagnostics_bind\":\"127.0.0.1:45001\"}",
            ),
        )
    }
}
