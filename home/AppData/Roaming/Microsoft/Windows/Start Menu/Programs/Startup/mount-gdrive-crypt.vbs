' Managed by chezmoi. Starts the Google Drive mount at logon.
' Actual work is in Documents\scripts\mount-gdrive-crypt.ps1.
Option Explicit
Dim shell, fso, script, cmd
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
script = shell.ExpandEnvironmentStrings("%USERPROFILE%\Documents\scripts\mount-gdrive-crypt.ps1")
If Not fso.FileExists(script) Then WScript.Quit
' Give the network stack a few seconds to come up after logon.
WScript.Sleep 5000
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & script & """"
shell.Run cmd, 0, False
