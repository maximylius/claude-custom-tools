$nodeExe = "C:\Program Files\nodejs\node.exe"
# Discover claude-code CLI path dynamically across any user account
$claudeJsPattern = Join-Path $env:LOCALAPPDATA "Packages\Claude_*\LocalCache\Roaming\npm\node_modules\@anthropic-ai\claude-code\cli.js"
$claudeJs = (Resolve-Path $claudeJsPattern -ErrorAction SilentlyContinue | Select-Object -First 1)?.Path
if (-not $claudeJs) { Log "FAILED - claude-code CLI not found at $claudeJsPattern"; exit 1 }
$logFile = Join-Path $PSScriptRoot "claude_check.log"

function Log($msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    [System.IO.File]::AppendAllText($logFile, "[$ts] $msg`n")
    # Trim log to newest 10 lines
    if (Test-Path $logFile) {
        $lines = [System.IO.File]::ReadAllLines($logFile)
        if ($lines.Count -gt 10) {
            [System.IO.File]::WriteAllLines($logFile, ($lines | Select-Object -Last 10))
        }
    }
}

# Exit early if last log entry was a success less than 5 hours ago
if (Test-Path $logFile) {
    $lastLine = [System.IO.File]::ReadAllLines($logFile) | Where-Object { $_ -match '^\[' } | Select-Object -Last 1
    if ($lastLine -match '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]' -and $lastLine -match ' OK - ') {
        $lastTs = $Matches[1]
        $lastTime = [datetime]::ParseExact($lastTs, 'yyyy-MM-dd HH:mm:ss', $null)
        if (((Get-Date) - $lastTime).TotalHours -lt 5) {
            exit 0
        }
    }
}

# Random idle wait (1-5s) before hitting the API - uses no CPU
Start-Sleep -Seconds ((Get-Random -Minimum 0 -Maximum 361) + (Get-Random -Minimum 0 -Maximum 122))

# Den Wert in die Variable holen
$jsPath = Join-Path -Path $PSScriptRoot -ChildPath "get_claude_usage.js"

$usage_info = & $nodeExe $jsPath

if ($output -match ";") {
    # Den String am Semikolon trennen und direkt zwei Variablen zuweisen
    $usagePercent, $minutesToReset = $output.Split(';')

    # Zur Kontrolle ausgeben
} else {
    $usagePercent = "??"
    $minutesToReset = "??"
}


try {
    $result = & $nodeExe $claudeJs -p "reply with just the number 1, nothing else" --model haiku --no-session-persistence 2>&1
    if ($LASTEXITCODE -eq 0) {
        Log "OK - Response: $result. $currentUsage%. Reset in $minutesToReset mins."
    } else {
        Log "FAILED - Exit code: $LASTEXITCODE - Output: $result. $usagePercent%. Reset in $minutesToReset mins."
    }
} catch {
    Log "FAILED - Exception: $_. $currentUsage%. Reset in $minutesToReset mins."
}
