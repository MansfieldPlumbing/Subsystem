#requires -Version 7.7
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/WindowsPty.psm1"
Import-Module "$PSScriptRoot/../modules/Console.psm1"
$model=New-ConsoleModel 80 24
$model.StartTerminal()
$program=@'
[Console]::WriteLine("READY $([Console]::WindowWidth) $([Console]::IsInputRedirected)")
$s=[Console]::ReadLine()
[Console]::WriteLine("RESULT $s $([Console]::WindowWidth)")
exit 7
'@
$pty=Start-PwshPty -Name (Get-Process -Id $PID).Path -ArgumentList @('-NoLogo','-NoProfile','-Command',$program)
$timer=[Diagnostics.Stopwatch]::StartNew()
$sent=$false
$seen=''
try {
    while (!$pty.Exited) {
        $text=Receive-PwshPty $pty
        if ($text) {
            $seen+=$text
            $reply=$model.Terminal.Feed($text)
            if ($reply) { Send-PwshPty $pty $reply }
        }
        if (!$sent -and $seen.Contains('READY 80 False')) {
            Resize-PwshPty $pty 96 28
            $model.Resize(96,28)
            Start-Sleep -Milliseconds 200
            Send-PwshPty $pty "hello`r"
            $sent=$true
        }
        if ($timer.Elapsed.TotalSeconds -gt 10) { throw "Timeout read=$($pty.Read.Status) exited=$($pty.Process.HasExited) sent=$sent $seen" }
        Start-Sleep -Milliseconds 10
    }
    if (!$seen.Contains('RESULT hello 96') -or $pty.ExitCode -ne 7) { throw "ConPTY exit $($pty.ExitCode) $seen" }
} finally { Stop-PwshPty $pty }
'PASS Windows ConPTY interactive console, terminal feed, input, resize, drain and exit'
