import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROBE = ROOT / "scripts" / "windows" / "windows-acceptance-probe.ps1"
SMOKE = ROOT / "scripts" / "windows" / "test-windows-acceptance-probe.ps1"
WORKFLOW = ROOT / ".github" / "workflows" / "windows-lifecycle.yml"


def _strip_powershell_strings_and_comments(text: str) -> str:
    """Keep code structure while ignoring literals/comments for bracket checks."""
    out = []
    i = 0
    length = len(text)
    while i < length:
        if text.startswith("@'", i) or text.startswith('@"', i):
            end = text.find("\n'@", i) if text[i + 1] == "'" else text.find('\n"@', i)
            if end < 0:
                raise ValueError("unterminated here-string")
            i = end + 3
            continue
        char = text[i]
        if char == "#":
            newline = text.find("\n", i)
            i = length if newline < 0 else newline + 1
            continue
        if char == "'":
            out.append(" ")
            i += 1
            while i < length:
                if text[i] == "'":
                    if i + 1 < length and text[i + 1] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            else:
                raise ValueError("unterminated single-quoted string")
            continue
        if char == '"':
            out.append(" ")
            i += 1
            while i < length:
                if text[i] == "`" and i + 1 < length:
                    i += 2
                    continue
                if text[i] == '"':
                    i += 1
                    break
                i += 1
            else:
                raise ValueError("unterminated double-quoted string")
            continue
        out.append(char)
        i += 1
    return "".join(out)


class WindowsAcceptanceProbeContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.probe = PROBE.read_text(encoding="utf-8")

    def test_probe_is_ascii_powershell_with_explicit_read_only_params(self):
        self.assertTrue(PROBE.is_file())
        self.assertEqual(self.probe, self.probe.encode("ascii", "ignore").decode("ascii"))
        self.assertTrue(self.probe.startswith("[CmdletBinding()]\nparam("))
        for parameter in (
            "$OutputDirectory",
            "$DaemonBaseUrl",
            "$StartupTracePath",
            "$ClientProcessName",
            "$DaemonProcessName",
        ):
            self.assertIn(parameter, self.probe)
        self.assertIn("This read-only acceptance probe requires Windows.", self.probe)

    def test_probe_has_no_elevation_service_process_wake_input_or_mutation_actions(self):
        forbidden_patterns = [
            r"\b(?:Start|Stop|Restart|Set|New|Remove|Suspend|Resume)-Service\b",
            r"\b(?:Start|Stop|Wait|Debug)-Process\b",
            r"\b(?:Set|New|Remove)-ItemProperty\b",
            r"\b(?:Set|Enable|Disable)-NetAdapter\b",
            r"\bSet-NetAdapterPowerManagement\b",
            r"\bpowercfg(?:\.exe)?\b",
            r"\bSend-MagicPacket\b",
            r"\b(?:Restart|Stop)-Computer\b",
            r"\bshutdown(?:\.exe)?\b",
            r"\bInvoke-Expression\b",
            r"\bRunAsAdministrator\b",
            r"-Verb\s+RunAs\b",
            r"\bservice\s+(?:install|uninstall|start|stop)\b",
            r"\b(?:SendInput|mouse_event|keybd_event|PostMessage|SendMessage|SetCursorPos|StartDragging)\b",
            r"['\"]POST['\"]|-\s*Method\s+(?!Get\b)",
            r"['\"]/shutdown['\"]|['\"]/routes/repair['\"]|['\"]/wake['\"]",
            r"\$env:(?:USERPROFILE|USERNAME|APPDATA|LOCALAPPDATA|COMPUTERNAME|USERDOMAIN)\b",
            r"\bGet-Content\b|\bGet-ChildItem\b",
            r"Invoke-WebRequest[^\r\n]*-Method\s+(?!Get\b)",
        ]
        for pattern in forbidden_patterns:
            self.assertIsNone(
                re.search(pattern, self.probe, re.IGNORECASE),
                f"forbidden probe action matched: {pattern}",
            )
        self.assertIn("scripts/windows/enable-wol.ps1", self.probe)

    def test_probe_never_executes_external_cli_or_process_and_not_collected_is_not_pass(self):
        self.assertNotIn("$CliPath", self.probe)
        self.assertNotIn("Get-CliServiceObservation", self.probe)
        self.assertNotIn("service status --json", self.probe)
        self.assertIsNone(re.search(r"p2wlan\.exe", self.probe, re.IGNORECASE))
        stripped = _strip_powershell_strings_and_comments(self.probe)
        for pattern in (
            r"\bGet-Command\b",
            r"\bResolve-Path\b",
            r"(?m)^\s*&\s",
            r"\bStart-Process\b",
            r"\bSystem\.Diagnostics\.Process\b",
            r"\bInvoke-Expression\b",
        ):
            self.assertIsNone(
                re.search(pattern, stripped, re.IGNORECASE),
                f"probe must not execute external CLI/processes: {pattern}",
            )
        self.assertIn("external_cli_not_executed_scm_read_only", self.probe)
        self.assertIn("external_cli_status = $externalCliObservation", self.probe)
        self.assertRegex(
            self.probe,
            re.compile(r"\$externalCliObservation\s*=\s*\[ordered\]@\{(?s:.*?)status = 'not_collected'(?s:.*?)\}", re.S),
        )
        self.assertIsNone(re.search(r"\$externalCliObservation\.status\s*=\s*'observed'", self.probe))
        self.assertIn("cli_used = $false", self.probe)
        # SCM exception path remains unavailable with a fixed reason; no fallback/pass.
        service_fn = self.probe.split("function Get-ServiceObservation", 1)[1].split("function ", 1)[0]
        self.assertIn("reason = 'service_query_unavailable'", service_fn)
        catch_tail = service_fn.split("} catch {", 1)[1]
        self.assertNotIn("status = 'observed'", catch_tail)
        self.assertNotIn("cli_used = $true", self.probe)
        self.assertIn("external_process_executed = $false", self.probe)
        self.assertIn("$daemonProcesses.count -gt 0", self.probe)

    def test_probe_only_queries_loopback_public_diagnostics_endpoints(self):
        self.assertIn("'/health'", self.probe)
        self.assertIn("'/status.version'", self.probe)
        self.assertIsNone(re.search(r"['\"]/status['\"]", self.probe))
        self.assertIsNone(re.search(r"['\"]/wake['\"]", self.probe))
        self.assertIn("Test-LoopbackBaseUrl", self.probe)
        self.assertIn("authenticated_status_queried = $false", self.probe)
        self.assertIn("control_network_queried = $false", self.probe)
        self.assertIn("default_reads_home = $false", self.probe)
        self.assertIn("startup_trace_only_when_explicit = $true", self.probe)
        self.assertIn("ConvertTo-SafePath", self.probe)
        self.assertIn("ConvertTo-SafeToken", self.probe)
        self.assertIn("explicit_startup_trace_not_provided", self.probe)

    def test_probe_never_fabricates_manual_observations_or_automatic_pass(self):
        self.assertIn("overall = 'manual_required'", self.probe)
        self.assertIn("never_claims_pass = $true", self.probe)
        self.assertIn("manual_results_never_auto_filled = $true", self.probe)
        self.assertIsNone(re.search(r"\$overall\s*=\s*['\"]pass['\"]", self.probe))
        self.assertIsNone(re.search(r"\bManualObservations(?:Path|File)\b", self.probe))
        manual_keys = [
            "issue_308_normal_user_uac_panel",
            "issue_308_elevated_launch_panel",
            "issue_308_old_or_stopped_daemon_panel",
            "issue_279_native_150_drag_main",
            "issue_279_native_150_drag_settings_login_onboarding",
            "issue_279_maximize_restore_cross_monitor_touch",
            "issue_165_normal_uac_identity_and_startup",
            "issue_165_identity_mismatch_negative",
            "issue_165_control_tls_phase_distinction",
            "issue_283_service_restart_before_login",
            "issue_283_wake_s3_s4_s5_and_manual_targets",
        ]
        for key in manual_keys:
            self.assertRegex(
                self.probe,
                re.compile(rf"{re.escape(key)}\s*=\s*\$null\b"),
                f"manual observation must start null: {key}",
            )
        self.assertIn("observed = $null", self.probe)
        self.assertIn("status = 'manual_required'", self.probe)
        self.assertIn("closure_rule", self.probe)
        for issue in ("'308'", "'279'", "'165'", "'283'"):
            self.assertIn(issue + " = [ordered]@{", self.probe)

    def test_probe_has_explicit_requested_dimension_observations(self):
        expected_tokens = [
            "GetTokenInformation(token, 20",
            "GetTokenInformation(token, 18",
            "GetProcessTokenState",
            "EnableLUA",
            "ConsentPromptBehaviorAdmin",
            "PromptOnSecureDesktop",
            "FilterAdministratorToken",
            "GetDpiForWindow",
            "GetWindowsForPid",
            "GetMonitors",
            "expected_top_drag_band_physical_px",
            "PID_MARKER_FAILED",
            "STARTUP_TIMEOUT",
            "CONTROL_AUTH_FAILED",
            "UAC_CANCELLED",
            "uac_stage",
            "process_identity_after_uac",
            "post_identity_health_control_wait",
            "public_health_does_not_prove_control_tls",
            "p2wlan-daemon.exe",
            "read_only = $true",
            "elevation_requested = $false",
            "service_control = $false",
            "process_control = $false",
            "wake_triggered = $false",
            "input_injected = $false",
            "system_settings_written = $false",
            "external_process_executed = $false",
            "external_cli_status",
            "exit_code = $serviceObservation.exit_code",
        ]
        for token in expected_tokens:
            self.assertIn(token, self.probe, f"missing probe contract token: {token}")

    def test_probe_braces_and_parentheses_are_balanced(self):
        stripped = _strip_powershell_strings_and_comments(self.probe)
        stack = []
        pairs = {"}": "{", ")": "("}
        for char in stripped:
            if char in "{(":
                stack.append(char)
            elif char in "})":
                self.assertTrue(stack, f"unexpected closing {char}")
                self.assertEqual(stack.pop(), pairs[char])
        self.assertEqual(stack, [], "unbalanced PowerShell delimiters")

    def test_windows_smoke_test_and_workflow_entry_exist(self):
        self.assertTrue(SMOKE.is_file())
        smoke = SMOKE.read_text(encoding="utf-8")
        for token in (
            "windows-acceptance-probe.ps1",
            "STARTUP_TIMEOUT",
            "PID=4242",
            "secret-value",
            "manual_required",
            "observations.json",
            "summary.md",
        ):
            self.assertIn(token, smoke)
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn(r".\scripts\windows\test-windows-acceptance-probe.ps1", workflow)


if __name__ == "__main__":
    unittest.main()
