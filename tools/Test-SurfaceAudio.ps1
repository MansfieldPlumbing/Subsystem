# Exercise the optional Surface audio bridge in a fresh host without an Android device.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/ConsoleSession.psm1"
$global:surfaceWrites=[Collections.Generic.List[object]]::new()
$global:surfaceReads=0
$global:surfaceDisposed=0
function global:New-AudioOutput {
    param($Channels,$Format,$SampleRate,$CapacityFrames,$Usage)
    if ($Channels -ne 2 -or $Format -ne 'Pcm16' -or $SampleRate -ne 44100) { throw 'Unexpected audio contract' }
    $output=[pscustomobject]@{Rate=44100;Channels=2;Format=1}
    $output | Add-Member ScriptMethod Write {
        param($samples,$offset,$count)
        $global:surfaceWrites.Add(@($offset,$count))
        return [Math]::Min(3,$count)
    }
    $output | Add-Member ScriptMethod Dispose { $global:surfaceDisposed++ }
    $output | Add-Member ScriptMethod FramesWritten { 0 }
    $output | Add-Member ScriptMethod FramesRead { 0 }
    $output | Add-Member ScriptMethod XRunCount { 0 }
    $output
}
function global:Write-AndroidLog { param($Message) }
function global:Move-CanvasOrigin {}
function global:Add-CanvasPixels {}
function global:Remove-CanvasPixels {}
$tabs=New-ConsoleTabs
$session=[Activator]::CreateInstance($tabs.GetType().Assembly.GetType('SurfaceSession',$true))
$session.Labels=[Func[string[]]] { , [string[]]@('Audio test') }
$session.Frame=[Func[int[],int,int,double,bool]] { param($pixels,$w,$h,$seconds) return $true }
$session.Pointer=[Action[int,int,double,double,long]] { param($phase,$id,$x,$y,$time) }
$session.ReadAudioPcm16=[Func[int16[],int,int]] {
    param($pcm,$max)
    $global:surfaceReads++
    return 10
}
$tabs.Surface=$session
Open-SurfaceTab $tabs
$app=$tabs.Active.App
for ($i=0;$i -lt 5;$i++) { & $app.Draw $app.State 0 512 512 }
$actual=($global:surfaceWrites | ForEach-Object { $_ -join ':' }) -join ','
if ($actual -ne '0:10,3:7,6:4,9:1,0:10' -or $global:surfaceReads -ne 2) {
    throw "Partial handling failed: $actual reads=$global:surfaceReads"
}
& $app.StopAudio $app.State
if ($global:surfaceDisposed -ne 1 -or $app.State.AudioFrames -ne 0) { throw 'Disposal failed' }
& $app.StopAudio $app.State
if ($global:surfaceDisposed -ne 1) { throw 'Double disposal' }
'PASS Surface stereo PCM16 partial writes, frame offsets, source reads and idempotent disposal'
