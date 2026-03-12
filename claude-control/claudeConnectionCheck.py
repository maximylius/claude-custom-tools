import anthropic
import datetime
import os
import glob
from pathlib import Path

# Set the ANTHROPIC_API_KEY environment variable — never hardcode keys here
API_KEY = os.environ.get("ANTHROPIC_API_KEY", "")

# Discover Claude Desktop data folder dynamically (works on any Windows account)
def _find_claude_app():
    pattern = str(Path(os.environ.get("LOCALAPPDATA", "")) / "Packages" / "Claude_*" / "LocalCache" / "Roaming" / "Claude")
    matches = glob.glob(pattern)
    return matches[0] if matches else ""

CLAUDE_APP_PATH  = _find_claude_app()
CLAUDE_CODE_PATH = str(Path.home() / ".claude" / "projects")

def get_last_activity():
    """Check last activity across Claude app and Claude Code"""
    last_times = []

    # 1. Claude desktop app - check sent_at and Cache folders
    if os.path.exists(CLAUDE_APP_PATH):
        for f in glob.glob(CLAUDE_APP_PATH + r"\**\*", recursive=True):
            try:
                last_times.append(os.path.getmtime(f))
            except:
                pass

    # 2. Claude Code (VS Code extension) - check projects folder
    if os.path.exists(CLAUDE_CODE_PATH):
        for f in glob.glob(CLAUDE_CODE_PATH + r"\**\*", recursive=True):
            try:
                last_times.append(os.path.getmtime(f))
            except:
                pass

    if not last_times:
        return None

    return datetime.datetime.fromtimestamp(max(last_times))

def recently_active(hours):
    last = get_last_activity()
    if last is None:
        return False
    diff = (datetime.datetime.now() - last).total_seconds() / 3600
    return diff < hours

# Only send if no activity in past hours
if not recently_active(hours=4.4):

    client = anthropic.Anthropic(api_key=API_KEY)

    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")

    message = client.messages.create(
        model="claude-haiku-4-5-20251001",
        max_tokens=1,
        system="Always reply with just: 1",
        messages=[
            {
                "role": "user",
                "content": "0"
            }
        ]
    )

# ON WINDOWS RUN THIS IN POWERSHELL AS ADMINISTRATOR (ensure your python path and script path are correct)
# $python = "python"
# $script = "C:\Users\econometrics\Documents\ClaudeScript\claudeConnectionCheck.py"

# $times = @("05:50", "11:00", "16:05", "21:15")

# foreach ($time in $times) {
#     $trigger = New-ScheduledTaskTrigger -Daily -At $time
#     $action = New-ScheduledTaskAction -Execute $python -Argument $script
#     $taskName = "ClaudeConnection_$($time.Replace(':', ''))"
#     Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -RunLevel Highest -Force
# }
# $trigger = New-ScheduledTaskTrigger -AtStartup
# $action = New-ScheduledTaskAction -Execute $python -Argument $script
# Register-ScheduledTask -TaskName "ClaudeConnection_Startup" -Action $action -Trigger $trigger -RunLevel Highest -Force