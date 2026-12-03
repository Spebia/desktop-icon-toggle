Option Explicit
' ---------------------------------------------------------------------------
'  Desktop Icon Toggle - silent launcher
'  Starts DesktopIconToggle.ps1 without showing a console window.
' ---------------------------------------------------------------------------

Dim fso, shell, baseDir, scriptPath, psExe, commandLine

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
scriptPath = baseDir & "\DesktopIconToggle.ps1"

If Not fso.FileExists(scriptPath) Then
    MsgBox "DesktopIconToggle.ps1 was not found next to this launcher." & vbCrLf & _
           "Please keep both files in the same folder.", 16, "Desktop Icon Toggle"
    WScript.Quit 1
End If

psExe = shell.ExpandEnvironmentStrings("%SystemRoot%") & _
        "\System32\WindowsPowerShell\v1.0\powershell.exe"

commandLine = """" & psExe & """" & _
              " -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden" & _
              " -File """ & scriptPath & """"

' 0 = hidden window, False = do not wait
shell.Run commandLine, 0, False
