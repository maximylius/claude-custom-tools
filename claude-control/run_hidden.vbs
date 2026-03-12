Dim fso, dir, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -ExecutionPolicy Bypass -NonInteractive -File """ & dir & "\claude_status_tracker.ps1"""
CreateObject("WScript.Shell").Run cmd, 0, False
