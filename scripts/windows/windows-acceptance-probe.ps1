[CmdletBinding()]
param(
    [string]$OutputDirectory = '',
    [string]$DaemonBaseUrl = 'http://127.0.0.1:39277',
    [string]$CliPath = '',
    [string]$StartupTracePath = '',
    [string]$ClientProcessName = 'p2wlan_flutter_client.exe',
    [string]$DaemonProcessName = 'p2wlan-daemon.exe'
)

# Read-only Windows retest probe for issues 308, 279, 165, and 283.
# It never requests elevation, never starts or stops a service or process,
# never injects input, never triggers Wake-on-LAN, never changes system
# settings, and never uploads data. Only loopback public daemon endpoints
# (/health and /status.version) are queried without credentials.
$ErrorActionPreference = 'Stop'

if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
    throw 'This read-only acceptance probe requires Windows.'
}

$script:NativeType = $null
$nativeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class P2WlanReadOnlyProbeNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFO
    {
        public uint cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hWnd);
    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")]
    private static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetClassNameW")]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);
    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr ProcessHandle, uint DesiredAccess, out IntPtr TokenHandle);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr TokenHandle, int TokenInformationClass, IntPtr TokenInformation, int TokenInformationLength, out int ReturnLength);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    private static string ReadTokenState(IntPtr token)
    {
        int returned = 0;
        IntPtr elevation = Marshal.AllocHGlobal(4);
        IntPtr elevationType = Marshal.AllocHGlobal(4);
        try
        {
            Marshal.WriteInt32(elevation, -1);
            Marshal.WriteInt32(elevationType, -1);
            int elevationSize = Marshal.SizeOf(typeof(int));
            bool okElevation = GetTokenInformation(token, 20, elevation, elevationSize, out returned);
            bool okType = GetTokenInformation(token, 18, elevationType, elevationSize, out returned);
            if (!okElevation || !okType)
            {
                return "error=token_query_failed";
            }
            int elevated = Marshal.ReadInt32(elevation);
            int type = Marshal.ReadInt32(elevationType);
            return "elevated=" + elevated + ";type=" + type;
        }
        finally
        {
            Marshal.FreeHGlobal(elevation);
            Marshal.FreeHGlobal(elevationType);
        }
    }

    public static string GetTokenState()
    {
        IntPtr token = IntPtr.Zero;
        const uint TOKEN_QUERY = 0x0008;
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, out token))
        {
            return "error=open_token_failed";
        }
        try
        {
            return ReadTokenState(token);
        }
        finally
        {
            CloseHandle(token);
        }
    }

    public static string GetProcessTokenState(int pid)
    {
        const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        const uint TOKEN_QUERY = 0x0008;
        IntPtr process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
        if (process == IntPtr.Zero)
        {
            return "error=open_process_failed";
        }
        try
        {
            IntPtr token = IntPtr.Zero;
            if (!OpenProcessToken(process, TOKEN_QUERY, out token))
            {
                return "error=open_token_failed";
            }
            try
            {
                return ReadTokenState(token);
            }
            finally
            {
                CloseHandle(token);
            }
        }
        finally
        {
            CloseHandle(process);
        }
    }

    public static string[] GetWindowsForPid(int pid)
    {
        List<string> result = new List<string>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
        {
            uint windowPid = 0;
            GetWindowThreadProcessId(hWnd, out windowPid);
            if ((int)windowPid != pid)
            {
                return true;
            }
            if (result.Count >= 16)
            {
                return false;
            }
            RECT windowRect;
            RECT clientRect;
            if (!GetWindowRect(hWnd, out windowRect))
            {
                return true;
            }
            if (windowRect.Right - windowRect.Left <= 0 || windowRect.Bottom - windowRect.Top <= 0)
            {
                return true;
            }
            if (!GetClientRect(hWnd, out clientRect))
            {
                clientRect.Left = 0;
                clientRect.Top = 0;
                clientRect.Right = 0;
                clientRect.Bottom = 0;
            }
            StringBuilder className = new StringBuilder(128);
            GetClassName(hWnd, className, className.Capacity);
            string safeClass = className.ToString().Replace("|", "_").Replace("\r", " ").Replace("\n", " ");
            int dpi = 0;
            try
            {
                dpi = (int)GetDpiForWindow(hWnd);
            }
            catch
            {
                dpi = 0;
            }
            result.Add(string.Join("|", new string[] {
                hWnd.ToInt64().ToString(),
                safeClass,
                windowRect.Left.ToString(),
                windowRect.Top.ToString(),
                windowRect.Right.ToString(),
                windowRect.Bottom.ToString(),
                (clientRect.Right - clientRect.Left).ToString(),
                (clientRect.Bottom - clientRect.Top).ToString(),
                dpi.ToString(),
                IsWindowVisible(hWnd) ? "1" : "0",
                IsZoomed(hWnd) ? "1" : "0",
                IsIconic(hWnd) ? "1" : "0"
            }));
            return true;
        }), IntPtr.Zero);
        return result.ToArray();
    }

    public static string[] GetMonitors()
    {
        List<string> result = new List<string>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr hMonitor, IntPtr hdc, ref RECT lprcMonitor, IntPtr dwData)
        {
            if (result.Count >= 16)
            {
                return false;
            }
            MONITORINFO info = new MONITORINFO();
            info.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFO));
            if (!GetMonitorInfo(hMonitor, ref info))
            {
                return true;
            }
            uint dpiX = 0;
            uint dpiY = 0;
            try
            {
                GetDpiForMonitor(hMonitor, 0, out dpiX, out dpiY);
            }
            catch
            {
                dpiX = 0;
                dpiY = 0;
            }
            result.Add(string.Join("|", new string[] {
                info.rcMonitor.Left.ToString(),
                info.rcMonitor.Top.ToString(),
                info.rcMonitor.Right.ToString(),
                info.rcMonitor.Bottom.ToString(),
                dpiX.ToString(),
                dpiY.ToString(),
                ((info.dwFlags & 1) != 0) ? "1" : "0"
            }));
            return true;
        }), IntPtr.Zero);
        return result.ToArray();
    }
}
'@

try {
    Add-Type -TypeDefinition $nativeSource -Language CSharp -ErrorAction Stop
    $script:NativeType = [P2WlanReadOnlyProbeNative]
} catch {
    try {
        $script:NativeType = [P2WlanReadOnlyProbeNative]
    } catch {
        $script:NativeType = $null
    }
}

function ConvertTo-SafePath {
    param([object]$Value)
    if ($null -eq $Value) { return $null }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    try {
        $profile = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::UserProfile)
        if (-not [string]::IsNullOrWhiteSpace($profile)) {
            $text = [regex]::Replace($text, [regex]::Escape($profile), '<USERPROFILE>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        }
    } catch { }
    $text = [regex]::Replace($text, '(?i)([a-z]:\\Users\\)[^\\]+', '$1<USER>')
    $text = [regex]::Replace($text, '(?i)([a-z]:\\Documents and Settings\\)[^\\]+', '$1<USER>')
    $text = [regex]::Replace($text, '^(\\\\)([^\\]+)', '\\<SERVER>')
    $text = [regex]::Replace($text, '(?i)(token|secret|password|authorization|bearer)\s*[=:]\s*[^\s]+', '<REDACTED>')
    $text = [regex]::Replace($text, '[\x00-\x1F\x7F]', ' ')
    $text = $text.Trim()
    if ($text.Length -gt 260) { $text = $text.Substring(0, 260) }
    if ($text.Length -eq 0) { return $null }
    return $text
}

function ConvertTo-SafeToken {
    param([object]$Value, [int]$MaxLength = 128)
    if ($null -eq $Value) { return $null }
    $text = [string]$Value
    $text = [regex]::Replace($text, '[\x00-\x1F\x7F]', ' ')
    $text = [regex]::Replace($text, '[^A-Za-z0-9._+\- ]', '_')
    $text = $text.Trim()
    if ($text.Length -gt $MaxLength) { $text = $text.Substring(0, $MaxLength) }
    if ($text.Length -eq 0) { return $null }
    return $text
}

function Test-PsObjectProperty {
    param([object]$Object, [string]$Name)
    if ($null -eq $Object) { return $false }
    foreach ($property in @($Object.PSObject.Properties)) {
        if ($property.Name -eq $Name) { return $true }
    }
    return $false
}

function Get-FixedErrorReason {
    param([object]$Exception, [string]$Fallback)
    if ($null -ne $Exception) {
        if ($Exception -is [System.TimeoutException]) { return 'timeout' }
        if ($Exception -is [System.Net.WebException]) {
            if ($Exception.Status -eq [System.Net.WebExceptionStatus]::Timeout) { return 'timeout' }
            if ($Exception.Status -eq [System.Net.WebExceptionStatus]::ConnectFailure) { return 'connection_failed' }
            return 'http_request_failed'
        }
        if ($Exception -is [System.UnauthorizedAccessException]) { return 'access_denied' }
        if ($Exception -is [System.IO.FileNotFoundException]) { return 'file_missing' }
    }
    return $Fallback
}

function Get-TokenObservation {
    $result = [ordered]@{
        status = 'unavailable'
        reason = 'native_helper_unavailable'
        current_process_elevated = $null
        token_elevation_type = 'unavailable'
        token_elevation_type_code = $null
    }
    if ($null -eq $script:NativeType) { return $result }
    try {
        $raw = [string][P2WlanReadOnlyProbeNative]::GetTokenState()
        if ($raw -match '^elevated=(-?\d+);type=(-?\d+)$') {
            $elevatedCode = [int]$Matches[1]
            $typeCode = [int]$Matches[2]
            if ($elevatedCode -eq 0 -or $elevatedCode -eq 1) {
                $result.current_process_elevated = ($elevatedCode -eq 1)
                $result.token_elevation_type_code = $typeCode
                if ($typeCode -eq 1) { $result.token_elevation_type = 'default' }
                elseif ($typeCode -eq 2) { $result.token_elevation_type = 'full' }
                elseif ($typeCode -eq 3) { $result.token_elevation_type = 'limited' }
                else { $result.token_elevation_type = 'unknown' }
                $result.status = 'observed'
                $result.reason = $null
            } else {
                $result.reason = 'token_elevation_query_failed'
            }
        } else {
            $result.reason = 'token_elevation_query_failed'
        }
    } catch {
        $result.reason = 'token_elevation_query_failed'
    }
    return $result
}

function Get-ProcessTokenObservation {
    param([int]$ProcessId)
    $result = [ordered]@{
        status = 'unavailable'
        reason = 'native_helper_unavailable'
        elevated = $null
        token_elevation_type = 'unavailable'
        token_elevation_type_code = $null
    }
    if ($null -eq $script:NativeType) { return $result }
    try {
        $raw = [string][P2WlanReadOnlyProbeNative]::GetProcessTokenState($ProcessId)
        if ($raw -match '^elevated=(-?\d+);type=(-?\d+)$') {
            $elevatedCode = [int]$Matches[1]
            $typeCode = [int]$Matches[2]
            if ($elevatedCode -eq 0 -or $elevatedCode -eq 1) {
                $result.elevated = ($elevatedCode -eq 1)
                $result.token_elevation_type_code = $typeCode
                if ($typeCode -eq 1) { $result.token_elevation_type = 'default' }
                elseif ($typeCode -eq 2) { $result.token_elevation_type = 'full' }
                elseif ($typeCode -eq 3) { $result.token_elevation_type = 'limited' }
                else { $result.token_elevation_type = 'unknown' }
                $result.status = 'observed'
                $result.reason = $null
            } else {
                $result.reason = 'process_token_query_failed'
            }
        } else {
            $result.reason = 'process_token_query_failed'
        }
    } catch {
        $result.reason = 'process_token_query_failed'
    }
    return $result
}

function Get-ProcessObservation {
    param([string]$ProcessName, [string]$ExpectedName)
    $items = New-Object -TypeName 'System.Collections.Generic.List[object]'
    try {
        $escapedName = $ProcessName.Replace("'", "''")
        $rows = @(Get-CimInstance Win32_Process -Filter ("Name = '" + $escapedName + "'") -ErrorAction Stop)
        $truncated = $false
        foreach ($row in $rows) {
            if ($items.Count -ge 8) { $truncated = $true; break }
            $parentName = $null
            try {
                $parentRows = @(Get-CimInstance Win32_Process -Filter ("ProcessId = " + [int]$row.ParentProcessId) -ErrorAction Stop)
                if ($parentRows.Count -gt 0) {
                    $parentName = ConvertTo-SafeToken ($parentRows[0].Name) 64
                }
            } catch { }
            $imageName = ConvertTo-SafeToken ($row.Name) 64
            $pathStatus = 'unavailable'
            $safePath = $null
            if (-not [string]::IsNullOrWhiteSpace([string]$row.ExecutablePath)) {
                $safePath = ConvertTo-SafePath ($row.ExecutablePath)
                if ($null -ne $safePath) { $pathStatus = 'observed' }
            }
            $matchesExpected = $false
            if ($null -ne $imageName) {
                $matchesExpected = [string]::Equals($imageName, $ExpectedName, [System.StringComparison]::OrdinalIgnoreCase)
            }
            $items.Add([ordered]@{
                pid = [int]$row.ProcessId
                parent_pid = [int]$row.ParentProcessId
                parent_name = $parentName
                image_name = $imageName
                image_name_matches_expected = $matchesExpected
                image_path = $safePath
                image_path_status = $pathStatus
                token_elevation = (Get-ProcessTokenObservation ([int]$row.ProcessId))
            })
        }
        return [ordered]@{
            status = 'observed'
            reason = $null
            count = $items.Count
            truncated = $truncated
            processes = @($items.ToArray())
        }
    } catch {
        return [ordered]@{
            status = 'unavailable'
            reason = 'process_query_unavailable'
            count = $null
            truncated = $false
            processes = @()
        }
    }
}

function Get-ServiceObservation {
    $result = [ordered]@{
        status = 'unavailable'
        reason = 'service_query_unavailable'
        installed = $null
        state = $null
        start_mode = $null
        process_id = $null
        multiple_records = $false
    }
    try {
        $rows = @(Get-CimInstance Win32_Service -Filter "Name = 'P2WLAN'" -ErrorAction Stop)
        if ($rows.Count -eq 0) {
            $result.status = 'observed'
            $result.reason = $null
            $result.installed = $false
            $result.state = 'not_installed'
        } else {
            $row = $rows[0]
            $result.status = 'observed'
            $result.reason = $null
            $result.installed = $true
            $result.multiple_records = ($rows.Count -gt 1)
            $result.state = ConvertTo-SafeToken ($row.State) 32
            $result.start_mode = ConvertTo-SafeToken ($row.StartMode) 32
            if ($null -ne $row.ProcessId -and [int]$row.ProcessId -gt 0) {
                $result.process_id = [int]$row.ProcessId
            }
        }
    } catch {
        $result.reason = 'service_query_unavailable'
    }
    return $result
}

function Get-CliServiceObservation {
    param([string]$RequestedCliPath)
    $result = [ordered]@{
        status = 'not_collected'
        reason = 'cli_not_provided_or_not_on_path'
        cli_used = $false
        exit_code = $null
        installed = $null
        state = $null
    }
    $resolvedCli = $null
    if (-not [string]::IsNullOrWhiteSpace($RequestedCliPath)) {
        try {
            if (Test-Path -LiteralPath $RequestedCliPath -PathType Leaf) {
                $resolvedCli = (Resolve-Path -LiteralPath $RequestedCliPath -ErrorAction Stop).Path
            } else {
                $result.status = 'unavailable'
                $result.reason = 'cli_path_missing'
                return $result
            }
        } catch {
            $result.status = 'unavailable'
            $result.reason = 'cli_path_unavailable'
            return $result
        }
    } else {
        try {
            $command = Get-Command p2wlan.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $command) {
                $resolvedCli = [string]$command.Source
            }
        } catch { }
    }
    if ($null -eq $resolvedCli) { return $result }
    $result.cli_used = $true
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $resolvedCli service status --json 2>$null)
        $exitCode = $LASTEXITCODE
    } catch {
        $result.status = 'unavailable'
        $result.reason = 'cli_service_status_failed'
        return $result
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    $result.exit_code = [int]$exitCode
    if ($exitCode -ne 0) {
        $result.status = 'unavailable'
        $result.reason = 'cli_service_status_nonzero'
        return $result
    }
    try {
        $document = ($output -join "`n") | ConvertFrom-Json -ErrorAction Stop
        $result.status = 'observed'
        $result.reason = $null
        if (Test-PsObjectProperty $document 'installed') {
            $result.installed = [bool]$document.installed
        }
        if (Test-PsObjectProperty $document 'state') {
            $result.state = ConvertTo-SafeToken ($document.state) 32
        }
    } catch {
        $result.status = 'unavailable'
        $result.reason = 'cli_service_status_invalid_json'
    }
    return $result
}

function Test-LoopbackBaseUrl {
    param([string]$Value)
    $uri = $null
    if (-not [System.Uri]::TryCreate($Value, [System.UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') { return $false }
    $hostName = ($uri.Host -replace '^\[|\]$', '').ToLowerInvariant()
    if ($hostName -eq 'localhost' -or $hostName -eq '127.0.0.1' -or $hostName -eq '::1') { return $true }
    return $uri.IsLoopback
}

function Get-PublicHttpObservation {
    param([string]$BaseUrl, [string]$PathName, [string]$Kind)
    $result = [ordered]@{
        status = 'unavailable'
        reason = $null
        http_status = $null
        body_matches_ok = $null
        name = $null
        version = $null
        name_matches_p2wlan_daemon = $null
        build_identity_present = $null
    }
    try {
        $uri = $BaseUrl.TrimEnd('/') + $PathName
        $response = Invoke-WebRequest -Uri $uri -Method Get -UseBasicParsing -TimeoutSec 2 -MaximumRedirection 0 -ErrorAction Stop
        $result.http_status = [int]$response.StatusCode
        $content = [string]$response.Content
        if ($Kind -eq 'health') {
            $result.body_matches_ok = ($content.Trim() -eq 'ok')
            if ($result.http_status -eq 200 -and $result.body_matches_ok) {
                $result.status = 'observed'
            } else {
                $result.status = 'unexpected'
                $result.reason = 'unexpected_health_response'
            }
        } else {
            try {
                $parsed = $content | ConvertFrom-Json -ErrorAction Stop
                $name = $null
                $version = $null
                if (Test-PsObjectProperty $parsed 'name') {
                    $name = ConvertTo-SafeToken ($parsed.name) 64
                }
                if (Test-PsObjectProperty $parsed 'version') {
                    $version = ConvertTo-SafeToken ($parsed.version) 64
                }
                $result.name = $name
                $result.version = $version
                $result.name_matches_p2wlan_daemon = ($name -eq 'p2wlan-daemon')
                $result.build_identity_present = (Test-PsObjectProperty $parsed 'build')
                if ($result.http_status -eq 200 -and $result.name_matches_p2wlan_daemon -and $null -ne $version) {
                    $result.status = 'observed'
                } else {
                    $result.status = 'unexpected'
                    $result.reason = 'unexpected_version_payload'
                }
            } catch {
                $result.status = 'unexpected'
                $result.reason = 'version_payload_invalid'
            }
        }
    } catch {
        $result.status = 'unavailable'
        $result.reason = Get-FixedErrorReason $_.Exception 'http_request_failed'
        if ($_.Exception -is [System.Net.WebException] -and $null -ne $_.Exception.Response) {
            try { $result.http_status = [int]$_.Exception.Response.StatusCode } catch { }
        }
    }
    return $result
}

function Get-MonitorObservations {
    $result = [ordered]@{
        status = 'unavailable'
        reason = 'native_helper_unavailable'
        monitors = @()
    }
    if ($null -eq $script:NativeType) { return $result }
    try {
        $rawMonitors = @([P2WlanReadOnlyProbeNative]::GetMonitors())
        $items = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($raw in $rawMonitors) {
            $parts = ([string]$raw) -split '\|'
            if ($parts.Count -ne 7) { continue }
            $dpiX = [int]$parts[4]
            $dpiY = [int]$parts[5]
            $scalePercent = $null
            if ($dpiX -gt 0) { $scalePercent = [int][Math]::Round($dpiX * 100.0 / 96.0) }
            $items.Add([ordered]@{
                left = [int]$parts[0]
                top = [int]$parts[1]
                right = [int]$parts[2]
                bottom = [int]$parts[3]
                dpi_x = $dpiX
                dpi_y = $dpiY
                scale_percent = $scalePercent
                primary = ($parts[6] -eq '1')
            })
        }
        $result.status = 'observed'
        $result.reason = $null
        $result.monitors = @($items.ToArray())
    } catch {
        $result.status = 'unavailable'
        $result.reason = 'monitor_query_failed'
    }
    return $result
}

function Get-WindowObservations {
    param([object]$ClientProcesses)
    $result = [ordered]@{
        status = 'unavailable'
        reason = 'client_process_not_running'
        client_pid = $null
        windows = @()
        monitors = (Get-MonitorObservations).monitors
    }
    if ($ClientProcesses.status -ne 'observed' -or $ClientProcesses.count -lt 1) {
        return $result
    }
    $pids = New-Object -TypeName 'System.Collections.Generic.List[int]'
    foreach ($process in $ClientProcesses.processes) {
        if ($pids.Count -ge 4) { break }
        $pids.Add([int]$process.pid)
    }
    if ($null -eq $script:NativeType) {
        $result.reason = 'native_helper_unavailable'
        return $result
    }
    $items = New-Object -TypeName 'System.Collections.Generic.List[object]'
    try {
        foreach ($pidValue in $pids) {
            $rawWindows = @([P2WlanReadOnlyProbeNative]::GetWindowsForPid([int]$pidValue))
            foreach ($raw in $rawWindows) {
                $parts = ([string]$raw) -split '\|'
                if ($parts.Count -ne 12) { continue }
                $dpi = [int]$parts[8]
                $scalePercent = $null
                $dragBand = $null
                if ($dpi -gt 0) {
                    $scalePercent = [int][Math]::Round($dpi * 100.0 / 96.0)
                    $dragBand = [int][Math]::Round(48.0 * $dpi / 96.0)
                }
                $items.Add([ordered]@{
                    client_pid = [int]$pidValue
                    class_name = ConvertTo-SafeToken ($parts[1]) 128
                    left = [int]$parts[2]
                    top = [int]$parts[3]
                    right = [int]$parts[4]
                    bottom = [int]$parts[5]
                    width = [int]$parts[4] - [int]$parts[2]
                    height = [int]$parts[5] - [int]$parts[3]
                    client_width = [int]$parts[6]
                    client_height = [int]$parts[7]
                    dpi = $dpi
                    scale_percent = $scalePercent
                    expected_top_drag_band_physical_px = $dragBand
                    visible = ($parts[9] -eq '1')
                    maximized = ($parts[10] -eq '1')
                    minimized = ($parts[11] -eq '1')
                })
            }
        }
        $result.client_pid = [int]$pids[0]
        if ($items.Count -gt 0) {
            $result.status = 'observed'
            $result.reason = $null
            $result.windows = @($items.ToArray())
        } else {
            $result.status = 'unavailable'
            $result.reason = 'client_top_level_window_not_found'
        }
    } catch {
        $result.status = 'unavailable'
        $result.reason = 'window_query_failed'
    }
    return $result
}

function Get-StartupFailurePhase {
    param([string]$Code)
    if ($Code -in @('UAC_CANCELLED', 'UAC_LAUNCH_FAILED', 'ADMINISTRATOR_AUTHORIZATION_CANCELLED', 'ADMINISTRATOR_LAUNCH_FAILED')) {
        return 'uac'
    }
    if ($Code -eq 'PID_MARKER_FAILED') { return 'process_identity_after_uac' }
    if ($Code -in @('DAEMON_NOT_ELEVATED', 'TOKEN_ACCESS_FAILED')) { return 'elevation_token' }
    if ($Code -eq 'STARTUP_TIMEOUT') { return 'post_identity_health_control_wait' }
    if ($Code -eq 'CONTROL_AUTH_FAILED') { return 'control_auth_phase' }
    if ($Code -eq 'CLIENT_DAEMON_BUILD_MISMATCH') { return 'build_identity' }
    if ($Code -in @('DAEMON_BINARY_LOAD_FAILED', 'DAEMON_EXITED_DURING_STARTUP')) { return 'daemon_process_start' }
    if ($Code -in @('WINTUN_DLL_MISSING', 'WINTUN_LOAD_FAILED', 'WINTUN_ADAPTER_CREATE_FAILED', 'WINTUN_ADAPTER_OPEN_FAILED', 'IP_CONFIG_FAILED', 'MTU_CONFIG_FAILED', 'WINTUN_SESSION_FAILED', 'ROUTE_CONFLICT', 'ROUTE_INSTALL_FAILED', 'DIAGNOSTICS_BIND_FAILED', 'ACL_FAILURE')) {
        return 'daemon_network_startup_after_pid'
    }
    if ($Code -eq 'STARTUP_CONFIG_INVALID') { return 'startup_config' }
    if ($Code -eq 'STALE_DAEMON_CLEANUP_FAILED') { return 'stale_daemon_cleanup' }
    return 'unknown_startup_phase'
}

function Get-StartupTraceObservation {
    param([string]$PathValue)
    $result = [ordered]@{
        status = 'not_collected'
        reason = 'explicit_startup_trace_not_provided'
        read_bytes = 0
        tail_truncated = $false
        events = @()
        failure_codes = @()
        event_truncated = $false
        failure_truncated = $false
        uac_stage = 'not_observed'
        child_pid = $null
        child_pid_matches_daemon = $null
        child_identity_observed = $false
        daemon_alive_observed = $false
        latest_failure_code = $null
        latest_failure_phase = 'not_observed'
        failure_phases = @()
        phase_distinction = [ordered]@{
            uac_stage = 'not_observed'
            process_identity_marker_failed = $false
            post_identity_wait_observed = $false
            control_auth_failure_observed = $false
            public_health_does_not_prove_control_tls = $true
            tls_phase_label = 'not_inferred_from_public_endpoints'
        }
    }
    if ([string]::IsNullOrWhiteSpace($PathValue)) { return $result }
    try {
        if (-not (Test-Path -LiteralPath $PathValue -PathType Leaf)) {
            $result.status = 'unavailable'
            $result.reason = 'startup_trace_file_missing'
            return $result
        }
        $item = Get-Item -LiteralPath $PathValue -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $result.status = 'unavailable'
            $result.reason = 'startup_trace_reparse_point_rejected'
            return $result
        }
        $maxBytes = 65536
        $length = [long]$item.Length
        $offset = [Math]::Max([long]0, $length - $maxBytes)
        $truncated = ($length -gt $maxBytes)
        $buffer = New-Object byte[] $maxBytes
        $read = 0
        $stream = [System.IO.File]::Open($PathValue, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin)
            while ($read -lt $buffer.Length) {
                $count = $stream.Read($buffer, $read, $buffer.Length - $read)
                if ($count -le 0) { break }
                $read += $count
            }
        } finally {
            $stream.Close()
        }
        $result.read_bytes = $read
        $result.tail_truncated = $truncated
        $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
        if ($truncated) {
            $firstNewline = $text.IndexOf("`n")
            if ($firstNewline -ge 0) { $text = $text.Substring($firstNewline + 1) } else { $text = '' }
        }
        $events = New-Object -TypeName 'System.Collections.Generic.List[object]'
        $failures = New-Object -TypeName 'System.Collections.Generic.List[object]'
        $phases = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $lines = $text -split "\r?\n"
        foreach ($line in $lines) {
            if ($line.Length -gt 2048) { continue }
            $marker = '[windows-startup]'
            $startIndex = $line.IndexOf($marker, [System.StringComparison]::Ordinal)
            if ($startIndex -lt 0) { continue }
            $suffix = $line.Substring($startIndex + $marker.Length).Trim()
            if ($suffix -match '^(\d{2}) ([a-z][a-z0-9_]{1,32}) (START|OK|ACCEPTED|SKIPPED)$') {
                $stage = [string]$Matches[1]
                $name = [string]$Matches[2]
                $state = [string]$Matches[3]
                if ($events.Count -lt 64) {
                    $events.Add([ordered]@{ stage = $stage; name = $name; state = $state })
                } else { $result.event_truncated = $true }
                if ($stage -eq '08' -and $name -eq 'uac') { $result.uac_stage = $state }
                elseif ($stage -eq '10' -and $name -eq 'daemon_alive' -and $state -eq 'OK') { $result.daemon_alive_observed = $true }
                continue
            }
            if ($suffix -match '^(\d{2}) child_pid PID=(\d{1,10})$') {
                $stage = [string]$Matches[1]
                $childPid = [int]$Matches[2]
                $result.child_pid = $childPid
                if ($events.Count -lt 64) {
                    $events.Add([ordered]@{ stage = $stage; name = 'child_pid'; pid = $childPid })
                } else { $result.event_truncated = $true }
                continue
            }
            if ($suffix -match '^(\d{2}) daemon_alive OK$') {
                $stage = [string]$Matches[1]
                $result.daemon_alive_observed = $true
                if ($events.Count -lt 64) {
                    $events.Add([ordered]@{ stage = $stage; name = 'daemon_alive'; state = 'OK' })
                } else { $result.event_truncated = $true }
                continue
            }
            if ($suffix -match '^(\d{2}) child_identity (state=[a-z_]{1,24} pid=\d{1,10} operation=[a-z_]{1,24}( win32_error=\d{1,10})?( exit_code=[a-z0-9_]{1,24})?)$') {
                $stage = [string]$Matches[1]
                $detail = [string]$Matches[2]
                $result.child_identity_observed = $true
                if ($events.Count -lt 64) {
                    $events.Add([ordered]@{ stage = $stage; name = 'child_identity'; detail = $detail })
                } else { $result.event_truncated = $true }
                continue
            }
            if ($suffix -match '^FAIL stage=(\d{2}) code=([A-Z0-9_]{1,64})$') {
                $stage = [string]$Matches[1]
                $code = [string]$Matches[2]
                $phase = Get-StartupFailurePhase $code
                if ($failures.Count -lt 16) {
                    $failures.Add([ordered]@{ stage = $stage; code = $code; phase = $phase })
                    $phases.Add($phase)
                } else { $result.failure_truncated = $true }
                $result.latest_failure_code = $code
                $result.latest_failure_phase = $phase
                continue
            }
        }
        $result.events = @($events.ToArray())
        $result.failure_codes = @($failures.ToArray())
        $result.failure_phases = @($phases.ToArray())
        $result.phase_distinction.uac_stage = $result.uac_stage
        $result.phase_distinction.process_identity_marker_failed = ($result.latest_failure_code -eq 'PID_MARKER_FAILED')
        $result.phase_distinction.post_identity_wait_observed = ($result.latest_failure_code -eq 'STARTUP_TIMEOUT' -and $result.daemon_alive_observed)
        $result.phase_distinction.control_auth_failure_observed = ($result.latest_failure_code -eq 'CONTROL_AUTH_FAILED')
        if ($result.latest_failure_code -eq 'PID_MARKER_FAILED') {
            $result.phase_distinction.tls_phase_label = 'process_identity_failure_not_tls'
        } elseif ($result.latest_failure_phase -eq 'uac') {
            $result.phase_distinction.tls_phase_label = 'uac_phase_not_tls'
        } elseif ($result.latest_failure_code -eq 'STARTUP_TIMEOUT') {
            $result.phase_distinction.tls_phase_label = 'post_identity_wait_could_be_control_tls_or_registration_manual_required'
        } elseif ($result.latest_failure_code -eq 'CONTROL_AUTH_FAILED') {
            $result.phase_distinction.tls_phase_label = 'control_phase_not_pid_marker_manual_tls_check_required'
        } elseif ($null -eq $result.latest_failure_code -and $result.daemon_alive_observed) {
            $result.phase_distinction.tls_phase_label = 'process_identity_stage_passed_in_trace'
        } else {
            $result.phase_distinction.tls_phase_label = 'insufficient_trace_for_tls_phase'
        }
        $result.status = 'observed'
        $result.reason = $null
    } catch {
        $result.status = 'unavailable'
        $result.reason = Get-FixedErrorReason $_.Exception 'startup_trace_read_failed'
    }
    return $result
}

function New-AutomatedEvidence {
    param([string]$Id, [string]$Status, [string]$Reason, [object]$Value)
    return [ordered]@{
        id = $Id
        status = $Status
        reason = $Reason
        value = $Value
    }
}

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path (Get-Location).Path ('p2wlan-windows-retest-' + (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ'))
}
if (Test-Path -LiteralPath $OutputDirectory) {
    throw 'OutputDirectory already exists; choose a new path.'
}
New-Item -ItemType Directory -Path $OutputDirectory -ErrorAction Stop | Out-Null

$osObservation = [ordered]@{
    status = 'unavailable'
    reason = 'os_query_unavailable'
    caption = $null
    version = $null
    build = $null
    architecture = $null
}
try {
    $osRows = @(Get-CimInstance Win32_OperatingSystem -ErrorAction Stop)
    if ($osRows.Count -gt 0) {
        $os = $osRows[0]
        $osObservation.status = 'observed'
        $osObservation.reason = $null
        $osObservation.caption = ConvertTo-SafeToken ($os.Caption) 80
        $osObservation.version = ConvertTo-SafeToken ($os.Version) 32
        $osObservation.build = ConvertTo-SafeToken ($os.BuildNumber) 32
        $osObservation.architecture = ConvertTo-SafeToken ($os.OSArchitecture) 32
    }
} catch { }
if ($osObservation.status -ne 'observed') {
    try {
        $envOs = [System.Environment]::OSVersion.Version
        $osObservation.version = ConvertTo-SafeToken ($envOs.ToString()) 32
        $osObservation.build = ConvertTo-SafeToken ([string]$envOs.Build) 32
        $osObservation.status = 'observed'
        $osObservation.reason = 'cim_os_query_unavailable_environment_fallback'
    } catch { }
}

$tokenObservation = Get-TokenObservation
$adminRole = $null
$adminRoleStatus = 'unavailable'
try {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object -TypeName System.Security.Principal.WindowsPrincipal -ArgumentList $identity
    $adminRole = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    $adminRoleStatus = 'observed'
} catch {
    $adminRole = $null
    $adminRoleStatus = 'unavailable'
}

$uacPolicy = [ordered]@{
    status = 'unavailable'
    reason = 'uac_policy_read_unavailable'
    complete = $false
    values = [ordered]@{
        EnableLUA = $null
        ConsentPromptBehaviorAdmin = $null
        PromptOnSecureDesktop = $null
        FilterAdministratorToken = $null
    }
}
try {
    $uacKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $uacItem = Get-ItemProperty -LiteralPath $uacKey -ErrorAction Stop
    $propertyNames = @($uacItem.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($name in @('EnableLUA', 'ConsentPromptBehaviorAdmin', 'PromptOnSecureDesktop', 'FilterAdministratorToken')) {
        if ($propertyNames -contains $name) {
            $value = $uacItem.$name
            if ($value -is [int] -or $value -is [long] -or $value -is [uint32]) {
                $uacPolicy.values[$name] = [int]$value
            }
        }
    }
    $uacPolicy.status = 'observed'
    $uacPolicy.reason = $null
    $uacPolicy.complete = (
        $null -ne $uacPolicy.values.EnableLUA -and
        $null -ne $uacPolicy.values.ConsentPromptBehaviorAdmin -and
        $null -ne $uacPolicy.values.PromptOnSecureDesktop -and
        $null -ne $uacPolicy.values.FilterAdministratorToken
    )
} catch { }

$clientProcesses = Get-ProcessObservation -ProcessName $ClientProcessName -ExpectedName $ClientProcessName
$daemonProcesses = Get-ProcessObservation -ProcessName $DaemonProcessName -ExpectedName $DaemonProcessName
$serviceObservation = Get-ServiceObservation
$cliServiceObservation = Get-CliServiceObservation -RequestedCliPath $CliPath
$windowObservation = Get-WindowObservations -ClientProcesses $clientProcesses

$emptyHealth = [ordered]@{
    status = 'unavailable'
    reason = 'non_loopback_url_rejected'
    http_status = $null
    body_matches_ok = $null
    name = $null
    version = $null
    name_matches_p2wlan_daemon = $null
    build_identity_present = $null
}
$emptyVersion = [ordered]@{
    status = 'unavailable'
    reason = 'non_loopback_url_rejected'
    http_status = $null
    body_matches_ok = $null
    name = $null
    version = $null
    name_matches_p2wlan_daemon = $null
    build_identity_present = $null
}
$daemonHttp = [ordered]@{
    status = 'unavailable'
    reason = 'non_loopback_url_rejected'
    loopback_only = $true
    url_policy = 'loopback_public_endpoints_only'
    authenticated_status_queried = $false
    control_network_queried = $false
    health = $emptyHealth
    status_version = $emptyVersion
}
if (Test-LoopbackBaseUrl $DaemonBaseUrl) {
    $daemonHttp.reason = $null
    $daemonHttp.health = Get-PublicHttpObservation -BaseUrl $DaemonBaseUrl -PathName '/health' -Kind 'health'
    $daemonHttp.status_version = Get-PublicHttpObservation -BaseUrl $DaemonBaseUrl -PathName '/status.version' -Kind 'version'
    if ($daemonHttp.health.status -eq 'observed' -or $daemonHttp.status_version.status -eq 'observed') {
        $daemonHttp.status = 'observed'
    } else {
        $daemonHttp.status = 'unavailable'
        $daemonHttp.reason = 'public_daemon_endpoint_unavailable'
    }
}

$startupTrace = Get-StartupTraceObservation -PathValue $StartupTracePath
if ($startupTrace.status -eq 'observed' -and $null -ne $startupTrace.child_pid) {
    $matchingProcesses = @()
    foreach ($process in $daemonProcesses.processes) {
        if ([int]$process.pid -eq [int]$startupTrace.child_pid) { $matchingProcesses += $process }
    }
    $startupTrace.child_pid_matches_daemon = ($matchingProcesses.Count -eq 1 -and $matchingProcesses[0].image_name_matches_expected)
}

$daemonProcessIdentityObserved = (
    $daemonProcesses.status -eq 'observed' -and
    $daemonProcesses.count -eq 1 -and
    $daemonProcesses.processes[0].image_name_matches_expected -eq $true
)
$hasObservedFailure = ($startupTrace.status -eq 'observed' -and ($startupTrace.failure_phases -contains 'process_identity_after_uac'))

$criteria = [ordered]@{
    schema_version = 1
    scope = 'p2wlan_windows_read_only_retest_result_criteria'
    overall_rule = 'This probe never returns pass or closes an issue. It records sanitized observations and leaves every manual observation null. A reviewer may close an issue only after real Windows observations satisfy all manual_required items and the automated observations do not reproduce a fixed failure.'
    manual_observations = [ordered]@{
        issue_308_normal_user_uac_panel = $null
        issue_308_elevated_launch_panel = $null
        issue_308_old_or_stopped_daemon_panel = $null
        issue_279_native_150_drag_main = $null
        issue_279_native_150_drag_settings_login_onboarding = $null
        issue_279_maximize_restore_cross_monitor_touch = $null
        issue_165_normal_uac_identity_and_startup = $null
        issue_165_identity_mismatch_negative = $null
        issue_165_control_tls_phase_distinction = $null
        issue_283_service_restart_before_login = $null
        issue_283_wake_s3_s4_s5_and_manual_targets = $null
    }
    issues = [ordered]@{
        '308' = [ordered]@{
            automated = [ordered]@{
                windows_environment = (New-AutomatedEvidence 'windows_environment' $osObservation.status $osObservation.reason $osObservation)
                current_process_uac_token = (New-AutomatedEvidence 'current_process_uac_token' $tokenObservation.status $tokenObservation.reason ([ordered]@{
                    elevated = $tokenObservation.current_process_elevated
                    elevation_type = $tokenObservation.token_elevation_type
                    admin_role_member = $adminRole
                    admin_role_status = $adminRoleStatus
                }))
                uac_registry_policy = (New-AutomatedEvidence 'uac_registry_policy' $uacPolicy.status $uacPolicy.reason ([ordered]@{
                    complete = $uacPolicy.complete
                    values = $uacPolicy.values
                }))
                client_process = (New-AutomatedEvidence 'client_process' $clientProcesses.status $clientProcesses.reason ([ordered]@{ count = $clientProcesses.count; processes = $clientProcesses.processes }))
                daemon_process = (New-AutomatedEvidence 'daemon_process' $daemonProcesses.status $daemonProcesses.reason ([ordered]@{ count = $daemonProcesses.count; processes = $daemonProcesses.processes }))
                daemon_public_health = (New-AutomatedEvidence 'daemon_public_health' $daemonHttp.health.status $daemonHttp.health.reason ([ordered]@{ http_status = $daemonHttp.health.http_status; body_matches_ok = $daemonHttp.health.body_matches_ok }))
                daemon_public_version = (New-AutomatedEvidence 'daemon_public_version' $daemonHttp.status_version.status $daemonHttp.status_version.reason ([ordered]@{ http_status = $daemonHttp.status_version.http_status; name_matches_p2wlan_daemon = $daemonHttp.status_version.name_matches_p2wlan_daemon; version = $daemonHttp.status_version.version }))
            }
            manual_required = @(
                [ordered]@{
                    id = 'issue_308_normal_user_uac_panel'
                    expected = 'Start client from a normal (non-elevated) user session, accept the real UAC prompt, let TUN/routes connect, then open Settings > Troubleshooting > Platform permissions: Create TUN=true, Modify routes=true, Administrator passed/elevated; record real observed values.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_308_elevated_launch_panel'
                    expected = 'Start client from an already elevated context so UAC is skipped; the panel must still use fresh current-daemon proof and show satisfied/true (not hard-coded true or stale preflight). Record real observed values.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_308_old_or_stopped_daemon_panel'
                    expected = 'With an older/unverified or stopped daemon, the panel must show runtime verification required/unknown (or wintun missing), never a false satisfied claim; record real observed values.'
                    observed = $null
                    status = 'manual_required'
                }
            )
            closure_rule = 'Automated facts (UAC policy, token elevation, process/service presence, public /health and /status.version) do not prove the UI panel. Close #308 only when all three real Windows panel observations are recorded by a reviewer and match the expected values; public /health alone is never permission proof.'
        }
        '279' = [ordered]@{
            automated = [ordered]@{
                windows_environment = (New-AutomatedEvidence 'windows_environment' $osObservation.status $osObservation.reason $osObservation)
                client_window_geometry_dpi = (New-AutomatedEvidence 'client_window_geometry_dpi' $windowObservation.status $windowObservation.reason ([ordered]@{
                    client_pid = $windowObservation.client_pid
                    windows = $windowObservation.windows
                    monitors = $windowObservation.monitors
                }))
            }
            manual_required = @(
                [ordered]@{
                    id = 'issue_279_native_150_drag_main'
                    expected = 'On a real Windows desktop at the observed display scale (original report 150%), in a non-maximized main window, press and drag at the visible top title bar area (within the first 48 logical pixels; record the observed DPI/scale) and verify the window moves with the pointer with no downward offset. Repeat on the sidebar top drag band. Record real observed result, display count, and scale.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_279_native_150_drag_settings_login_onboarding'
                    expected = 'Manually test drag on Settings detail, Login, and Onboarding screens; verify the top drag surface follows the visible header and maximized title bar buttons remain clickable and are not draggable. Record real observed result.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_279_maximize_restore_cross_monitor_touch'
                    expected = 'Manually verify maximize/restore (buttons and double-click), edge resize, a second monitor with a different DPI or negative coordinates, and touch/pen drag if hardware exists. Record real observed result.'
                    observed = $null
                    status = 'manual_required'
                }
            )
            closure_rule = 'The probe reports observed physical window geometry, per-window DPI, scale percent, and calculated 48-logical-pixel drag band in physical pixels; it never injects mouse/touch input or claims drag pass. Close #279 only after all real Windows drag/DPI/window observations are recorded and match the expected behavior.'
        }
        '165' = [ordered]@{
            automated = [ordered]@{
                current_process_uac_token = (New-AutomatedEvidence 'current_process_uac_token' $tokenObservation.status $tokenObservation.reason ([ordered]@{
                    elevated = $tokenObservation.current_process_elevated
                    elevation_type = $tokenObservation.token_elevation_type
                    admin_role_member = $adminRole
                }))
                daemon_process_identity = (New-AutomatedEvidence 'daemon_process_identity' $daemonProcesses.status $daemonProcesses.reason ([ordered]@{
                    count = $daemonProcesses.count
                    single_expected_image = $daemonProcessIdentityObserved
                    processes = $daemonProcesses.processes
                }))
                startup_trace = (New-AutomatedEvidence 'startup_trace' $startupTrace.status $startupTrace.reason ([ordered]@{
                    uac_stage = $startupTrace.uac_stage
                    child_pid = $startupTrace.child_pid
                    child_pid_matches_daemon = $startupTrace.child_pid_matches_daemon
                    child_identity_observed = $startupTrace.child_identity_observed
                    daemon_alive_observed = $startupTrace.daemon_alive_observed
                    latest_failure_code = $startupTrace.latest_failure_code
                    latest_failure_phase = $startupTrace.latest_failure_phase
                    phase_distinction = $startupTrace.phase_distinction
                    events = $startupTrace.events
                    failure_codes = $startupTrace.failure_codes
                }))
                daemon_public_health = (New-AutomatedEvidence 'daemon_public_health' $daemonHttp.health.status $daemonHttp.health.reason ([ordered]@{ http_status = $daemonHttp.health.http_status; body_matches_ok = $daemonHttp.health.body_matches_ok }))
                daemon_public_version = (New-AutomatedEvidence 'daemon_public_version' $daemonHttp.status_version.status $daemonHttp.status_version.reason ([ordered]@{ http_status = $daemonHttp.status_version.http_status; name_matches_p2wlan_daemon = $daemonHttp.status_version.name_matches_p2wlan_daemon; version = $daemonHttp.status_version.version }))
            }
            manual_required = @(
                [ordered]@{
                    id = 'issue_165_normal_uac_identity_and_startup'
                    expected = 'Start from a normal user session, accept UAC, and record the real startup stages: 08 uac ACCEPTED, 09 child_pid, 10 child_identity/daemon_alive OK, and the daemon PID/image (p2wlan-daemon.exe) matching the client-launched child. Record actual values and any FAIL code.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_165_identity_mismatch_negative'
                    expected = 'In an isolated authorized test setup, make the launched child image/PID differ from p2wlan-daemon.exe and verify the client rejects it as PID/image identity mismatch (not as a Control/TLS error). Do not stop, replace, or tamper with a live working service from this probe. Record real observed result or mark not_executed.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_165_control_tls_phase_distinction'
                    expected = 'Record the Control URL scheme and certificate trust mode (for self-signed: do not add trust or disable verification). If startup fails, record whether the trace shows UAC failure (08/code UAC_*), process identity failure (code PID_MARKER_FAILED), or post-identity wait/Control phase (daemon_alive OK followed by STARTUP_TIMEOUT/CONTROL_AUTH_FAILED); record the sanitized symptom. A post-identity timeout must not be reported as PID_MARKER_FAILED. Self-signed Control HTTPS remains unsupported per current documented policy.'
                    observed = $null
                    status = 'manual_required'
                }
            )
            closure_rule = 'The probe sanitizes only whitelisted [windows-startup] stage lines from an explicitly supplied client trace and never reads client logs by default. It maps UAC, process identity, and post-identity Control/health-wait phases separately; public /health does not prove Control TLS success. Close #165 only after the normal UAC startup, isolated identity-mismatch negative, and TLS-phase distinction observations are recorded with actual stage/code evidence.'
        }
        '283' = [ordered]@{
            automated = [ordered]@{
                windows_environment = (New-AutomatedEvidence 'windows_environment' $osObservation.status $osObservation.reason $osObservation)
                service_state = (New-AutomatedEvidence 'service_state' $serviceObservation.status $serviceObservation.reason ([ordered]@{
                    installed = $serviceObservation.installed
                    state = $serviceObservation.state
                    start_mode = $serviceObservation.start_mode
                    process_id = $serviceObservation.process_id
                    multiple_records = $serviceObservation.multiple_records
                }))
                cli_service_status = (New-AutomatedEvidence 'cli_service_status' $cliServiceObservation.status $cliServiceObservation.reason ([ordered]@{
                    cli_used = $cliServiceObservation.cli_used
                    installed = $cliServiceObservation.installed
                    state = $cliServiceObservation.state
                    exit_code = $cliServiceObservation.exit_code
                }))
                daemon_process = (New-AutomatedEvidence 'daemon_process' $daemonProcesses.status $daemonProcesses.reason ([ordered]@{ count = $daemonProcesses.count; processes = $daemonProcesses.processes }))
                daemon_public_health = (New-AutomatedEvidence 'daemon_public_health' $daemonHttp.health.status $daemonHttp.health.reason ([ordered]@{ http_status = $daemonHttp.health.http_status; body_matches_ok = $daemonHttp.health.body_matches_ok }))
                daemon_public_version = (New-AutomatedEvidence 'daemon_public_version' $daemonHttp.status_version.status $daemonHttp.status_version.reason ([ordered]@{ http_status = $daemonHttp.status_version.http_status; name_matches_p2wlan_daemon = $daemonHttp.status_version.name_matches_p2wlan_daemon; version = $daemonHttp.status_version.version }))
                read_only_wol_entry = (New-AutomatedEvidence 'read_only_wol_entry' 'not_collected' 'use_existing_enable_wol_script_without_apply' ([ordered]@{
                    script = 'scripts/windows/enable-wol.ps1'
                    apply_requested = $false
                    wake_triggered = $false
                }))
            }
            manual_required = @(
                [ordered]@{
                    id = 'issue_283_service_restart_before_login'
                    expected = 'On an authorized Windows host where the P2WLAN service is installed, manually reboot and observe the SCM service state, Wintun, and Control online state before interactive login. Record the actual service state/result; do not start/stop/reinstall the service from this probe.'
                    observed = $null
                    status = 'manual_required'
                }
                [ordered]@{
                    id = 'issue_283_wake_s3_s4_s5_and_manual_targets'
                    expected = 'With an authorized target host, proxy, and network topology, manually test S3/S4/S5 wake from another authorized device; record NIC/powercap wake capability, Control job result, proxy/online evidence, and redact MAC/IP/tokens. The probe never triggers wake. Also record wrong VLAN, offline proxy, manual target, and Flutter send/online state observations.'
                    observed = $null
                    status = 'manual_required'
                }
            )
            closure_rule = 'Automated checks are read-only service/process/public-health observations plus optional read-only p2wlan.exe service status --json; they do not prove reboot-before-login or wake delivery. Existing destructive CI scripts (windows_lifecycle_acceptance.ps1 and test-wake-service.ps1) remain disposable-host-only and must not be run on a user machine. Use existing enable-wol.ps1 without -Apply only for read-only capability inspection. Close #283 only after the real service/reboot/wake observations are recorded.'
        }
    }
}

if ($null -ne $script:NativeType) {
    $nativeStatus = 'observed'
    $nativeReason = $null
} else {
    $nativeStatus = 'unavailable'
    $nativeReason = 'native_helper_unavailable'
}

$document = [ordered]@{
    schema_version = 1
    scope = 'p2wlan_read_only_windows_acceptance_probe'
    generated_at_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    overall = 'manual_required'
    never_claims_pass = $true
    safety = [ordered]@{
        read_only = $true
        elevation_requested = $false
        service_control = $false
        process_control = $false
        wake_triggered = $false
        input_injected = $false
        system_settings_written = $false
        network_access = 'loopback_public_diagnostics_get_only'
        endpoints_queried = @('/health', '/status.version')
        default_reads_home = $false
        startup_trace_only_when_explicit = $true
        manual_results_never_auto_filled = $true
    }
    environment = [ordered]@{
        windows = [ordered]@{
            platform = 'Win32NT'
            os = $osObservation
            current_process_uac = [ordered]@{
                token_elevation = $tokenObservation
                admin_role_member = $adminRole
                admin_role_status = $adminRoleStatus
            }
            uac_registry_policy = $uacPolicy
        }
        native_helper = [ordered]@{
            status = $nativeStatus
            reason = $nativeReason
        }
    }
    processes = [ordered]@{
        client = $clientProcesses
        daemon = $daemonProcesses
        daemon_single_expected_image = $daemonProcessIdentityObserved
    }
    service = $serviceObservation
    cli_service_status = $cliServiceObservation
    daemon_http = $daemonHttp
    windows_and_dpi = $windowObservation
    startup_trace = $startupTrace
    criteria = $criteria
    notes = @(
        'Observations are sanitized and bounded; raw logs, command lines, tokens, usernames, hostnames, MAC addresses, and IP addresses are not collected.',
        'Manual observations stay null in this file and must be recorded by a human reviewer from real Windows runs.',
        'The probe does not request elevation, start or stop services or processes, inject input, trigger wake, alter settings, or upload anything.',
        'Public /health and /status.version are not authenticated permission-proof endpoints; the UI panel and Control TLS phase remain manual observations.'
    )
    observed_startup_failure_codes = @($startupTrace.failure_codes | ForEach-Object { $_.code })
    automatic_pid_marker_failure_observed = $hasObservedFailure
}

$jsonPath = Join-Path $OutputDirectory 'observations.json'
$summaryPath = Join-Path $OutputDirectory 'summary.md'
$document | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $jsonPath -Encoding utf8

$summaryLines = New-Object -TypeName 'System.Collections.Generic.List[string]'
$summaryLines.Add('# P2WLAN Windows read-only acceptance probe')
$summaryLines.Add('')
$summaryLines.Add('Overall: manual_required (this probe never claims issue closure or a pass).')
$summaryLines.Add('')
$summaryLines.Add('Safety: read-only; no elevation; no service/process control; no input injection; no wake trigger; no settings writes; loopback public daemon endpoints only; no upload.')
$summaryLines.Add('')
$summaryLines.Add('Observed facts:')
$summaryLines.Add('- OS: ' + [string]$osObservation.caption + ' ' + [string]$osObservation.version + ' build ' + [string]$osObservation.build + ' (' + [string]$osObservation.architecture + ')')
$summaryLines.Add('- Token elevation: ' + [string]$tokenObservation.current_process_elevated + ' type=' + [string]$tokenObservation.token_elevation_type + ' adminRole=' + [string]$adminRole)
$summaryLines.Add('- UAC policy complete: ' + [string]$uacPolicy.complete + ' EnableLUA=' + [string]$uacPolicy.values.EnableLUA + ' ConsentPromptBehaviorAdmin=' + [string]$uacPolicy.values.ConsentPromptBehaviorAdmin + ' PromptOnSecureDesktop=' + [string]$uacPolicy.values.PromptOnSecureDesktop + ' FilterAdministratorToken=' + [string]$uacPolicy.values.FilterAdministratorToken)
$summaryLines.Add('- Process counts: client=' + [string]$clientProcesses.count + ' daemon=' + [string]$daemonProcesses.count + ' daemonSingleExpectedImage=' + [string]$daemonProcessIdentityObserved)
$summaryLines.Add('- Service: installed=' + [string]$serviceObservation.installed + ' state=' + [string]$serviceObservation.state + ' startMode=' + [string]$serviceObservation.start_mode)
$summaryLines.Add('- Public daemon endpoints: health=' + [string]$daemonHttp.health.status + ' version=' + [string]$daemonHttp.status_version.status + ' versionName=' + [string]$daemonHttp.status_version.version)
$summaryLines.Add('- Client window/DPI: ' + [string]$windowObservation.status + ' reason=' + [string]$windowObservation.reason)
$summaryLines.Add('- Startup trace: ' + [string]$startupTrace.status + ' reason=' + [string]$startupTrace.reason + ' uacStage=' + [string]$startupTrace.uac_stage + ' latestFailure=' + [string]$startupTrace.latest_failure_code + ' phase=' + [string]$startupTrace.latest_failure_phase)
$summaryLines.Add('')
$summaryLines.Add('Manual observations are all null; fill them only from real Windows runs:')
foreach ($entry in $criteria.manual_observations.GetEnumerator()) {
    $displayValue = 'null'
    if ($null -ne $entry.Value) { $displayValue = [string]$entry.Value }
    $summaryLines.Add('- ' + $entry.Key + ' = ' + $displayValue)
}
$summaryLines.Add('')
$summaryLines.Add('Per-issue criteria and automated evidence: see observations.json.')
$summaryLines.Add('')
$summaryLines.Add('Issue closure rule: no issue is closed by this probe; a reviewer must verify real manual observations and absence of reproduced failure evidence.')
[System.IO.File]::WriteAllLines($summaryPath, $summaryLines.ToArray(), ([System.Text.UTF8Encoding]::new($false)))

Write-Host 'Read-only Windows acceptance probe wrote observations.json and summary.md; overall=manual_required.'
