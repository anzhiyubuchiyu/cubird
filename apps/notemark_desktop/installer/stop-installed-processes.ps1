<#
Stops every process whose executable lives under the given application
directory, so the installer can replace files there.

The app leaves three kinds of processes behind: notemark_desktop.exe,
notemark_pi_worker.exe (Node runtime) and codebase-memory-mcp.exe (code
index engine). Filtering by image name is not safe because the engine
image name is shared with a standalone copy installed elsewhere on the
machine, so only the executable path is used here.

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

$root = $AppDir.TrimEnd('\', '/').Replace('/', '\')
if (-not $root.EndsWith('\')) { $root = $root + '\' }

function Get-TargetProcess {
    Get-CimInstance -ClassName Win32_Process |
        Where-Object {
            $_.ExecutablePath -and
            $_.ExecutablePath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)
        }
}

$targets = @(Get-TargetProcess)
if ($Check) { exit $targets.Count }
if ($targets.Count -eq 0) { exit 0 }

# Ask the windows to close first: the app flushes notes and settings on
# its own shutdown path, and closing also gives the child processes a
# chance to exit on their own.
foreach ($target in $targets) {
    & taskkill.exe /PID $target.ProcessId 2>&1 | Out-Null
}
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Milliseconds 500
    if (@(Get-TargetProcess).Count -eq 0) { exit 0 }
}

# Then force-kill the remaining process trees. The engine daemon and the
# Node worker often ignore window messages, which is why the installer's
# own "close applications" step cannot get rid of them.
for ($round = 0; $round -lt 10; $round++) {
    $left = @(Get-TargetProcess)
    if ($left.Count -eq 0) { exit 0 }
    foreach ($target in $left) {
        & taskkill.exe /F /T /PID $target.ProcessId 2>&1 | Out-Null
    }
    Start-Sleep -Milliseconds 400
}

exit @(Get-TargetProcess).Count
