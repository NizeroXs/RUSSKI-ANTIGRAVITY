Option Explicit
Dim shell, fso, root, scriptPath, modeFlag, command
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
root = fso.GetParentFolderName(WScript.ScriptFullName)
scriptPath = fso.BuildPath(root, "Install.ps1")
modeFlag = ""
If fso.FolderExists(fso.BuildPath(root, "localization")) Or fso.FolderExists(fso.BuildPath(fso.GetParentFolderName(root), "localization")) Then
    modeFlag = " -WithRussian"
End If
command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File """ & scriptPath & """" & modeFlag
shell.Run command, 0, False
