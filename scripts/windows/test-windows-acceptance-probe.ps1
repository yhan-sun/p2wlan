$ErrorActionPreference = 'Stop'

$probe = Join-Path $PSScriptRoot 'windows-acceptance-probe.ps1'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('p2wlan-probe-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
try {
    $trace = Join-Path $root 'startup.log'
    $lines = @(
        '2026-01-01T00:00:00Z ignored token=secret-value',
        '2026-01-01T00:00:01Z [windows-startup] 08 uac ACCEPTED',
        '2026-01-01T00:00:02Z [windows-startup] 09 child_pid PID=4242',
        '2026-01-01T00:00:03Z [windows-startup] 10 child_identity state=running pid=4242 operation=none win32_error=0 exit_code=unknown',
        '2026-01-01T00:00:04Z [windows-startup] 10 daemon_alive OK',
        '2026-01-01T00:00:05Z [windows-startup] FAIL stage=11 code=STARTUP_TIMEOUT',
        '2026-01-01T00:00:06Z arbitrary raw line password=secret-value'
    )
    [System.IO.File]::WriteAllLines($trace, $lines, (New-Object System.Text.UTF8Encoding($false)))

    $out = Join-Path $root 'out'
    & $probe -OutputDirectory $out -DaemonBaseUrl 'http://127.0.0.1:1' -StartupTracePath $trace

    $jsonPath = Join-Path $out 'observations.json'
    $summaryPath = Join-Path $out 'summary.md'
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) { throw 'observations.json was not written' }
    if (-not (Test-Path -LiteralPath $summaryPath -PathType Leaf)) { throw 'summary.md was not written' }
    $raw = [System.IO.File]::ReadAllText($jsonPath)
    if ($raw.Contains('secret-value')) { throw 'non-whitelisted trace content leaked into observations' }
    $doc = $raw | ConvertFrom-Json -ErrorAction Stop

    if ($doc.schema_version -ne 1) { throw 'unexpected schema_version' }
    if ($doc.overall -ne 'manual_required') { throw 'overall must stay manual_required' }
    if (-not $doc.never_claims_pass) { throw 'never_claims_pass must be true' }
    if (-not $doc.safety.read_only) { throw 'safety.read_only must be true' }
    foreach ($field in @('elevation_requested', 'service_control', 'process_control', 'wake_triggered', 'input_injected', 'system_settings_written', 'external_process_executed', 'default_reads_home')) {
        if ([bool]$doc.safety.$field) { throw ('safety flag must be false: ' + $field) }
    }
    if (-not $doc.safety.manual_results_never_auto_filled) { throw 'manual_results_never_auto_filled must be true' }

    if ($doc.external_cli_status.status -ne 'not_collected') { throw 'external CLI must stay not_collected' }
    if ($doc.external_cli_status.reason -ne 'external_cli_not_executed_scm_read_only') { throw 'external CLI reason must record deliberate non-execution' }
    if ([bool]$doc.external_cli_status.cli_used) { throw 'external CLI must not be executed' }
    if ($doc.external_cli_status.status -eq 'pass') { throw 'not-collected external CLI must never be pass' }
    if ($null -ne $doc.external_cli_status.installed) { throw 'not-collected external CLI must not report service state' }
    if ($null -ne $doc.external_cli_status.state) { throw 'not-collected external CLI must not report service state' }
    if ($doc.service.status -eq 'pass') { throw 'service state must never be pass' }
    if ($doc.service.status -notin @('observed', 'unavailable')) { throw 'unexpected service state status' }
    if ($doc.service.status -eq 'unavailable' -and $doc.service.reason -ne 'service_query_unavailable') { throw 'service unavailable must use fixed sanitized reason' }
    $criteria283 = $null
    foreach ($property in $doc.criteria.issues.PSObject.Properties) {
        if ($property.Name -eq '283') { $criteria283 = $property.Value }
    }
    if ($null -eq $criteria283) { throw '283 criteria missing' }
    if ($criteria283.automated.external_cli_status.status -ne 'not_collected') { throw '283 criteria must record not_collected external CLI' }

    if ($doc.startup_trace.status -ne 'observed') { throw 'startup trace fixture was not parsed' }
    if ($doc.startup_trace.uac_stage -ne 'ACCEPTED') { throw 'UAC stage was not extracted' }
    if ([int]$doc.startup_trace.child_pid -ne 4242) { throw 'child PID was not extracted' }
    if (-not $doc.startup_trace.daemon_alive_observed) { throw 'daemon_alive marker was not extracted' }
    if (-not $doc.startup_trace.child_identity_observed) { throw 'child_identity marker was not extracted' }
    if ($doc.startup_trace.latest_failure_code -ne 'STARTUP_TIMEOUT') { throw 'failure code was not extracted' }
    if ($doc.startup_trace.latest_failure_phase -ne 'post_identity_health_control_wait') { throw 'failure phase was not classified' }
    if (-not $doc.startup_trace.phase_distinction.post_identity_wait_observed) { throw 'post-identity wait distinction missing' }
    if ($doc.startup_trace.phase_distinction.process_identity_marker_failed) { throw 'startup timeout must not be classified as PID marker failure' }
    if ($null -ne $doc.startup_trace.child_pid_matches_daemon) { throw 'no daemon fixture exists; match must stay unavailable' }

    $manualCount = 0
    foreach ($property in $doc.criteria.manual_observations.PSObject.Properties) {
        $manualCount += 1
        if ($null -ne $property.Value) { throw ('manual observation must stay null: ' + $property.Name) }
    }
    if ($manualCount -ne 11) { throw 'manual observation template count changed' }
    foreach ($issue in @('308', '279', '165', '283')) {
        $criteria = $doc.criteria.issues.$issue
        if ($null -eq $criteria) { throw ('issue criteria missing: ' + $issue) }
        if ([string]::IsNullOrWhiteSpace([string]$criteria.closure_rule)) { throw ('closure rule missing: ' + $issue) }
        foreach ($manual in @($criteria.manual_required)) {
            if ($null -ne $manual.observed) { throw ('manual item observed must be null: ' + $manual.id) }
            if ($manual.status -ne 'manual_required') { throw ('manual item status invalid: ' + $manual.id) }
        }
    }
    if ($raw.Contains([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile))) {
        throw 'raw user profile path leaked into observations'
    }

    Write-Host 'Windows acceptance probe smoke test passed.'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
