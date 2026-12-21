#requires -Version 7.7
$ErrorActionPreference='Stop'
$name='subsystem-'+[Guid]::NewGuid().ToString('N')
$start=[Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
$start.CreateNoWindow=$true
$start.UseShellExecute=$false
foreach ($arg in '-NoProfile','-NonInteractive','-CustomPipeName',$name,'-Command','Start-Sleep 30') { $start.ArgumentList.Add($arg) }
$server=[Diagnostics.Process]::Start($start)
try {
    $connection=[Management.Automation.Runspaces.NamedPipeConnectionInfo]::new($name,7000)
    $remote=[runspacefactory]::CreateRunspace($connection)
    $remote.Open()
    $ps=[powershell]::Create($remote)
    $result=$ps.AddScript('$global:n=41; $PID').Invoke()
    if ($result[0] -ne $server.Id) { throw 'Wrong server' }
    $ps.Commands.Clear()
    $result=$ps.AddScript('$global:n+1').Invoke()
    if ($result[0] -ne 42) { throw 'State lost' }
    $ps.Commands.Clear()
    $work=$ps.AddScript('Start-Sleep 15').BeginInvoke()
    $ps.Stop()
    if (!$work.IsCompleted -or $ps.InvocationStateInfo.State -ne 'Stopped') { throw 'Failed to stop' }
    $ps.Commands.Clear()
    if ($ps.AddScript('$global:n').Invoke()[0] -ne 41) { throw 'Failed reuse' }
    'PASS local PSRP named pipe, retained state, cancellation, reuse'
} finally {
    if ($ps) { $ps.Dispose() }
    if ($remote) { $remote.Dispose() }
    if (!$server.HasExited) { $server.Kill() }
    $server.Dispose()
}
