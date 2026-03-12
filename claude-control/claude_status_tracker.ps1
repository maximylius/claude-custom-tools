# ============================================================
# claude_status_tracker.ps1
# Stamps an overlay badge on Claude's taskbar button using
# ITaskbarList3::SetOverlayIcon — no shortcut, no elevation needed.
# Also triggers run_claude_check.ps1 when the scraper reports that
# the usage window has not started yet ("Starts when a message is sent").
#
# BEHAVIOR
#   - If last scraper result was totalMinutes=-1 → call run_claude_check.ps1
#     (this check runs independently of whether Claude app is open)
#   - Exits immediately if Claude desktop app is not running (icon overlay only)
#   - Runs the JS scraper at most once per 15 minutes
#   - Reapplies the cached icon instantly when Claude is reopened
#   - Applies a fresh icon whenever the scraper runs
#
# STATE FILE  (updater-state.txt, 5 lines)
#   Line 1: last applied icon key        e.g. "2h\icon_096.ico"
#   Line 2: last scraper run timestamp   (ISO-8601)
#   Line 3: last overlay apply timestamp (ISO-8601)
#   Line 4: last raw usagePercent        (int, from scraper)
#   Line 5: last raw minutesToReset      (int, from scraper; -1 = "Starts when sent")
# ============================================================

$StateFile          = Join-Path $PSScriptRoot "updater-state.txt"
$IconDir            = Join-Path $PSScriptRoot "claude-icons"
$ScraperIntervalMin = 15
$nodeExe            = "C:\Program Files\nodejs\node.exe"
$jsPath             = Join-Path $PSScriptRoot "get_claude_usage.js"
$checkScript        = Join-Path $PSScriptRoot "run_claude_check.ps1"

# ---------------------------------------------------------------------------
# Read persisted state
# ---------------------------------------------------------------------------
$lastIconKey        = ""
$lastScraperTime    = [datetime]::MinValue
$lastApplyTime      = [datetime]::MinValue
$lastUsagePercent   = 0
$lastMinutesToReset = 0

if (Test-Path $StateFile) {
    try {
        $lines = [System.IO.File]::ReadAllLines($StateFile)
        if ($lines.Count -ge 1) { $lastIconKey        = $lines[0].Trim() }
        if ($lines.Count -ge 2) { $lastScraperTime    = [datetime]::Parse($lines[1].Trim()) }
        if ($lines.Count -ge 3) { $lastApplyTime      = [datetime]::Parse($lines[2].Trim()) }
        if ($lines.Count -ge 4) { $lastUsagePercent   = [int]$lines[3].Trim() }
        if ($lines.Count -ge 5) { $lastMinutesToReset = [int]$lines[4].Trim() }
    } catch { }
}

# ---------------------------------------------------------------------------
# Elapsed minutes since last scraper run — computed here so it can be used
# both for the connection check below and for time-adjusted icon key later.
# ---------------------------------------------------------------------------
$elapsedMin = if ($lastScraperTime -eq [datetime]::MinValue) { 0 } else { [int]((Get-Date) - $lastScraperTime).TotalMinutes }

# ---------------------------------------------------------------------------
# Connection check — runs independently of whether Claude app is open.
# Fires if and only if:
#   (a) scraper explicitly returned -1 ("Starts when a message is sent"), OR
#   (b) lastMinutesToReset - elapsedMin < 0 (reset window has expired by elapsed time)
# run_claude_check.ps1 has its own 5-hour rate limiting so this is safe to call freely.
# ---------------------------------------------------------------------------
$noResetWindow = ($lastMinutesToReset -eq -1)
$resetExpired  = ($lastScraperTime -ne [datetime]::MinValue -and $lastMinutesToReset -ge 0 -and $elapsedMin -gt $lastMinutesToReset)

if (($noResetWindow -or $resetExpired) -and (Test-Path $checkScript)) {
    & powershell.exe -ExecutionPolicy Bypass -NonInteractive -File $checkScript
}

# ---------------------------------------------------------------------------
# Require Claude to be running — overlay needs a live window handle.
# This is a fast check; exit before touching anything else if not open.
# ---------------------------------------------------------------------------
$proc = Get-Process -Name "Claude" -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
        Select-Object -First 1

if (-not $proc) { exit 0 }

$hwnd = $proc.MainWindowHandle

# ---------------------------------------------------------------------------
# Helper: map raw values to an icon key.
# totalMinutes=-1 ("Starts when sent") is treated as 300 min (5h) for display.
# ---------------------------------------------------------------------------
function Get-IconKey([int]$Arc, [int]$Minutes) {
    # Round to nearest 2% step to match generated icon filenames (0,2,4,...,100)
    $a = [int]([Math]::Round($Arc / 2.0) * 2)
    $a = [Math]::Max(0, [Math]::Min(100, $a))
    $m = if ($Minutes -lt 0) { 300 } else { $Minutes }
    $l = if     ($m -gt 269) { "5h"   }   # >= 4.5h
         elseif ($m -gt 209) { "4h"   }   # >= 3.5h
         elseif ($m -gt 149) { "3h"   }   # >= 2.5h
         elseif ($m -gt 104) { "2h"   }   # >= 1.75h
         elseif ($m -gt 80)  { "1.5h" }   # >= 1.35h
         elseif ($m -gt 60)  { "1.2h" }   # > 1h
         elseif ($m -gt 45)  { "60m"  }
         elseif ($m -gt 30)  { "45m"  }
         elseif ($m -gt 20)  { "30m"  }
         elseif ($m -gt 15)  { "20m"  }
         elseif ($m -gt 10)  { "15m"  }
         elseif ($m -gt 5)   { "10m"  }
         else                { "5m"   }
    return "$l\icon_{0:D3}.ico" -f $a
}

# ---------------------------------------------------------------------------
# Decide what to do
#   $scraperDue     — 15+ min since last run  → fetch fresh data
#   $claudeReopened — Claude started after last apply → must reapply
#   $iconChanged    — time-adjusted minutesToReset maps to a different icon
# ---------------------------------------------------------------------------
$scraperDue     = ($elapsedMin -ge $ScraperIntervalMin)
$claudeReopened = ($proc.StartTime -gt $lastApplyTime)

$adjustedMinutes = if ($lastMinutesToReset -lt 0) { $lastMinutesToReset } else { [Math]::Max(0, $lastMinutesToReset - $elapsedMin) }
$adjustedIconKey = Get-IconKey -Arc $lastUsagePercent -Minutes $adjustedMinutes
$iconChanged     = ($adjustedIconKey -ne $lastIconKey)

if (-not $scraperDue -and -not $claudeReopened -and -not $iconChanged) { exit 0 }

# ---------------------------------------------------------------------------
# Run scraper if due — produces fresh raw values; otherwise use adjusted ones
# ---------------------------------------------------------------------------
$usagePercent   = $lastUsagePercent
$minutesToReset = $lastMinutesToReset

if ($scraperDue) {
    $usage_info = & $nodeExe $jsPath

    if ($usage_info -match ";") {
        $parts        = $usage_info.Split(';')
        $usagePercent   = [int]$parts[0]
        $minutesToReset = [int]$parts[1]
    } else {
        $usagePercent   = 0
        $minutesToReset = 0
    }

    # Fresh detection of "Starts when a message is sent" → trigger connection check now
    if ($minutesToReset -eq -1 -and (Test-Path $checkScript)) {
        & powershell.exe -ExecutionPolicy Bypass -NonInteractive -File $checkScript
    }
}

$iconKey = if ($scraperDue) {
    Get-IconKey -Arc $usagePercent -Minutes $minutesToReset
} else {
    $adjustedIconKey
}

# ---------------------------------------------------------------------------
# Validate icon file exists
# ---------------------------------------------------------------------------
$iconPath = Join-Path $IconDir $iconKey
if (-not (Test-Path $iconPath)) {
    Write-Warning "Icon not found: $iconPath  (run Generate-ClaudeIcons.ps1 first)"
    exit 1
}

# ---------------------------------------------------------------------------
# ITaskbarList3 COM interop
# ---------------------------------------------------------------------------
if (-not ([System.Management.Automation.PSTypeName]'TaskbarOverlay').Type) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;

public class TaskbarOverlay {

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr LoadImage(IntPtr hInst, string name, uint type,
                                   int cx, int cy, uint fuLoad);
    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr hIcon);

    [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ITaskbarList3 {
        // ITaskbarList
        void HrInit();
        void AddTab(IntPtr hwnd);
        void DeleteTab(IntPtr hwnd);
        void ActivateTab(IntPtr hwnd);
        void SetActiveAlt(IntPtr hwnd);
        // ITaskbarList2
        void MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool fFullscreen);
        // ITaskbarList3
        void SetProgressValue(IntPtr hwnd, ulong ullCompleted, ulong ullTotal);
        void SetProgressState(IntPtr hwnd, int tbpFlags);
        void RegisterTab(IntPtr hwndTab, IntPtr hwndMDI);
        void UnregisterTab(IntPtr hwndTab);
        void SetTabOrder(IntPtr hwndTab, IntPtr hwndInsertBefore);
        void SetTabActive(IntPtr hwndTab, IntPtr hwndMDI, uint dwReserved);
        void ThumbBarAddButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarUpdateButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarSetImageList(IntPtr hwnd, IntPtr himl);
        void SetOverlayIcon(IntPtr hwnd, IntPtr hIcon,
                            [MarshalAs(UnmanagedType.LPWStr)] string pszDescription);
        void SetThumbnailTooltip(IntPtr hwnd,
                                 [MarshalAs(UnmanagedType.LPWStr)] string pszTip);
        void SetThumbnailClip(IntPtr hwnd, IntPtr prcClip);
    }

    [ComImport, Guid("56fdf344-fd6d-11d0-958a-006097c9a090"),
     ClassInterface(ClassInterfaceType.None)]
    class TaskbarList {}

    const uint IMAGE_ICON      = 1;
    const uint LR_LOADFROMFILE = 0x10;
    const uint LR_DEFAULTSIZE  = 0x40;

    public static string Apply(IntPtr hwnd, string icoPath, string description) {
        try {
            var taskbar = (ITaskbarList3)new TaskbarList();
            taskbar.HrInit();
            IntPtr hIcon = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, 0, 0,
                                     LR_LOADFROMFILE | LR_DEFAULTSIZE);
            if (hIcon == IntPtr.Zero)
                return "LoadImage failed: " + icoPath;
            taskbar.SetOverlayIcon(hwnd, hIcon, description);
            DestroyIcon(hIcon);
            return "ok";
        } catch (Exception ex) {
            return "error: " + ex.Message;
        }
    }
}
"@
}

# ---------------------------------------------------------------------------
# Apply overlay
# ---------------------------------------------------------------------------
$result = [TaskbarOverlay]::Apply($hwnd, $iconPath, $iconKey)
if ($result -ne "ok") {
    Write-Warning "SetOverlayIcon: $result"
    exit 1
}

# ---------------------------------------------------------------------------
# Persist state
#   Scraper timestamp and raw values advance only when the scraper ran.
#   Apply timestamp always advances (records when overlay was last stamped).
# ---------------------------------------------------------------------------
$now            = (Get-Date).ToString("o")
$newScraperTime = if ($scraperDue) { $now } else { $lastScraperTime.ToString("o") }
$newUsagePct    = if ($scraperDue) { $usagePercent   } else { $lastUsagePercent   }
$newMinutes     = if ($scraperDue) { $minutesToReset } else { $lastMinutesToReset }
[System.IO.File]::WriteAllLines($StateFile, @($iconKey, $newScraperTime, $now, $newUsagePct, $newMinutes))
