<#
Stops every process whose executable lives under the given application
directory, so the installer can replace files there.

The app leaves three kinds of processes behind: notemark_desktop.exe,
notemark_pi_worker.exe (Node runtime) and codebase-memory-mcp.exe (code
index engine, including its --cbm-daemon-internal daemon). Filtering by
image name is not safe because the engine image name is shared with a
standalone copy installed elsewhere on the machine, so only executable
paths under AppDir are targeted here.

Called by notemark.iss from PrepareToInstall; usable standalone:
    powershell -NoProfile -ExecutionPolicy Bypass -File stop-installed-processes.ps1 -AppDir "C:\Path\Cubird" [-Check]

Exit code: number of processes still alive under the directory
(0 means the directory is free). With -Check nothing is stopped.
#>
param(
    [Parameter(Mandatory = $true)][string]$AppDir,
    [switch]$Check
)

$ErrorActionPreference = 'SilentlyContinue'

$cleaned = $AppDir.Trim().Trim('"').TrimEnd('\', '/').Replace('/', '\')
if (-not $cleaned) { exit 0 }
try {
    $cleaned = [System.IO.Path]::GetFullPath($cleaned).TrimEnd('\', '/')
} catch {
}
$root = $cleaned + '\'

function Test-UnderRoot {
    param([string]$Candidate)
    if (-not $Candidate) { return $false }
    $normalized = $Candidate.Trim().Trim('"').Replace('/', '\')
    try {
        $normalized = [System.IO.Path]::GetFullPath($normalized)
    } catch {
    }
    return $normalized.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-LeadingExecutable {
    param([string]$CommandLine)
    if (-not $CommandLine) { return '' }
    $trimmed = $CommandLine.TrimStart()
    if ($trimmed.StartsWith('"')) {
        $end = $trimmed.IndexOf('"', 1)
        if ($end -gt 1) { return $trimmed.Substring(1, $end - 1) }
        return ''
    }
    $exeMatch = [regex]::Match($trimmed, '^(.+?\.exe)(?=\s|$)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($exeMatch.Success) { return $exeMatch.Groups[1].Value }
    $space = $trimmed.IndexOf(' ')
    if ($space -gt 0) { return $trimmed.Substring(0, $space) }
    return $trimmed
}

function Get-TargetProcess {
    $byId = @{}

    foreach ($proc in @(Get-CimInstance -ClassName Win32_Process)) {
        $pidValue = [int]$proc.ProcessId
        if ($pidValue -le 0) { continue }
        $exePath = $proc.ExecutablePath
        if (-not $exePath) {
            $exePath = Get-LeadingExecutable $proc.CommandLine
        }
        if (Test-UnderRoot $exePath) {
            $byId[$pidValue] = [PSCustomObject]@{
                ProcessId = $pidValue
                Name      = [string]$proc.Name
            }
        }
    }

    # Fallback in case WMI/CIM omits ExecutablePath or is transiently unavailable.
    foreach ($proc in @(Get-Process)) {
        $pidValue = [int]$proc.Id
        if ($pidValue -le 0 -or $byId.ContainsKey($pidValue)) { continue }
        $exePath = ''
        try { $exePath = $proc.Path } catch {}
        if (-not $exePath) {
            try { $exePath = $proc.MainModule.FileName } catch {}
        }
        if (Test-UnderRoot $exePath) {
            $byId[$pidValue] = [PSCustomObject]@{
                ProcessId = $pidValue
                Name      = [string]$proc.ProcessName
            }
        }
    }

    return @($byId.Values)
}

function Wait-KeyFilesUnlocked {
    $candidates = @(
        (Join-Path $cleaned 'notemark_desktop.exe'),
        (Join-Path $cleaned 'notemark_codebase\codebase-memory-mcp.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ }

    if ($candidates.Count -eq 0) { return }
    for ($i = 0; $i -lt 6; $i++) {
        $locked = $false
        foreach ($file in $candidates) {
            try {
                $stream = [System.IO.File]::Open(
                    $file,
                    [System.IO.FileMode]::Open,
                    [System.IO.FileAccess]::ReadWrite,
                    [System.IO.FileShare]::None
                )
                $stream.Close()
                $stream.Dispose()
            } catch {
                $locked = $true
                break
            }
        }
        if (-not $locked) { return }
        Start-Sleep -Milliseconds 250
    }
}

$targets = @(Get-TargetProcess)
if ($Check) { exit $targets.Count }
if ($targets.Count -eq 0) { exit 0 }

# Ask the GUI window to close first so it can flush notes, settings, and MCP
# connections on its own shutdown path. Console workers and daemons ignore
# WM_CLOSE, so only wait on notemark_desktop.exe here.
$guiTargets = @($targets | Where-Object { $_.Name -match '^notemark_desktop(\.exe)?$' })
if ($guiTargets.Count -gt 0) {
    foreach ($target in $guiTargets) {
        & taskkill.exe /PID $target.ProcessId 2>&1 | Out-Null
    }
    for ($i = 0; $i -lt 6; $i++) {
        Start-Sleep -Milliseconds 500
        if (@(Get-TargetProcess).Count -eq 0) {
            Wait-KeyFilesUnlocked
            exit 0
        }
    }
}

# Force-kill all remaining process trees under AppDir, including the Node
# worker and codebase-memory-mcp.exe (--cbm-daemon-internal).
for ($round = 0; $round -lt 12; $round++) {
    $left = @(Get-TargetProcess)
    if ($left.Count -eq 0) {
        Wait-KeyFilesUnlocked
        exit 0
    }
    foreach ($target in $left) {
        & taskkill.exe /F /T /PID $target.ProcessId 2>&1 | Out-Null
        Stop-Process -Id $target.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 300
}

exit @(Get-TargetProcess).Count
