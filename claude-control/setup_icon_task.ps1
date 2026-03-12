# ============================================================
# setup_icon_task.ps1
# Registers a Windows Scheduled Task that runs
# claude_status_tracker.ps1 every 2 minutes.
#
# USAGE
#   Run once from a user PowerShell session.
#   Re-run at any time to update the registration.
#
# TASK BEHAVIOR
#   - Fires immediately after registration (starts from "now")
#   - Repeats every 2 minutes, indefinitely (P9999D duration)
#   - Skips new instance if previous is still running (IgnoreNew)
#   - Missed triggers are NOT re-run (StartWhenAvailable omitted)
#   - RunLevel: Limited (no elevation required)
# ============================================================

$scriptPath = Join-Path $PSScriptRoot "claude_status_tracker.ps1"

$vbsPath = Join-Path $PSScriptRoot "run_hidden.vbs"

# Launch via wscript.exe so PowerShell starts with no window at all.
# powershell.exe -WindowStyle Hidden still flashes briefly; wscript.exe does not.
$action = New-ScheduledTaskAction `
    -Execute 'wscript.exe' `
    -Argument "`"$vbsPath`""

# Start from now, repeat every 2 minutes
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes 2)

$settings = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask `
    -TaskName 'ClaudeStatusUpdater' `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -RunLevel Limited `
    -Force | Out-Null

# Fix RepetitionDuration via CIM after registration.
# Without this, Duration="" + StopAtDurationEnd=True means the task never fires.
$task = Get-ScheduledTask -TaskName 'ClaudeStatusUpdater'
$task.Triggers[0].Repetition.Duration = "P9999D"
Set-ScheduledTask -InputObject $task | Out-Null

Write-Host "ClaudeStatusUpdater task registered - fires every 2 minutes." -ForegroundColor Green
Write-Host "Script: $scriptPath" -ForegroundColor Gray

# Verify
$info = Get-ScheduledTaskInfo -TaskName 'ClaudeStatusUpdater'
$rep  = (Get-ScheduledTask -TaskName 'ClaudeStatusUpdater').Triggers[0].Repetition
Write-Host ("Next run:  {0}" -f $info.NextRunTime) -ForegroundColor Gray
Write-Host ("Interval:  {0}  Duration: {1}" -f $rep.Interval, $rep.Duration) -ForegroundColor Gray
