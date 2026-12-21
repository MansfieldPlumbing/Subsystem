#requires -Version 7.7
$ErrorActionPreference='Stop'
$record=@{Channels=0;Format=0;Rate=48000;Capacity=0;Written=0L;Stops=0;Closes=0;Deleted=0;Pauses=0;Starts=0;ForceFormat=$false}
# Keep Android's liblog initialization outside the Windows recorder. Select
# the actual declarations, as the Canvas binding tests do for JNI.
$file=(Resolve-Path "$PSScriptRoot/../modules/AndroidCanvas.psm1").ProviderPath
$tree=[Management.Automation.Language.Parser]::ParseFile($file,[ref]$null,[ref]$null)
$names='AndroidAudioOutput','New-AudioOutput','Open-AudioOutput','Write-AudioOutput','Close-AudioOutput'
$declarations=$tree.EndBlock.Statements.Where({
    ($_ -is [Management.Automation.Language.TypeDefinitionAst] -or $_ -is [Management.Automation.Language.FunctionDefinitionAst]) -and $_.Name -in $names
})
$module=New-Module -ScriptBlock ([scriptblock]::Create($declarations.Extent.Text -join [Environment]::NewLine))
Import-Module $module
& $module {
    param($record)
    $script:I=[IntPtr];$script:Interop=[Runtime.InteropServices.Marshal];$script:Audio=$null
    $script:audioTest=$record
    function script:Get-NativeExport($Library,$Name,$ReturnType,$ParameterTypes) {
        if ($Library -ne 'libaaudio.so') { throw 'Unexpected native receiver' }
        switch ($Name) {
            'AAudio_createStreamBuilder' { return [Func[IntPtr,int]]{param($p) [Runtime.InteropServices.Marshal]::WriteIntPtr($p,101);0} }
            'AAudioStreamBuilder_setFormat' { return [Action[IntPtr,int]]{param($p,$n) $script:audioTest.Format=$n} }
            'AAudioStreamBuilder_setChannelCount' { return [Action[IntPtr,int]]{param($p,$n) $script:audioTest.Channels=$n} }
            'AAudioStreamBuilder_setSampleRate' { return [Action[IntPtr,int]]{param($p,$n) $script:audioTest.Rate=$n} }
            'AAudioStreamBuilder_setBufferCapacityInFrames' { return [Action[IntPtr,int]]{param($p,$n) $script:audioTest.Capacity=$n} }
            {$_ -in 'AAudioStreamBuilder_setPerformanceMode','AAudioStreamBuilder_setUsage'} { return [Action[IntPtr,int]]{} }
            'AAudioStreamBuilder_openStream' { return [Func[IntPtr,IntPtr,int]]{param($b,$p) [Runtime.InteropServices.Marshal]::WriteIntPtr($p,202);0} }
            'AAudioStreamBuilder_delete' { return [Func[IntPtr,int]]{ $script:audioTest.Deleted++;0 } }
            'AAudioStream_requestStart' { return [Func[IntPtr,int]]{ $script:audioTest.Starts++;0 } }
            'AAudioStream_requestPause' { return [Func[IntPtr,int]]{ $script:audioTest.Pauses++;0 } }
            'AAudioStream_requestStop' { return [Func[IntPtr,int]]{ $script:audioTest.Stops++;0 } }
            'AAudioStream_close' { return [Func[IntPtr,int]]{ $script:audioTest.Closes++;0 } }
            'AAudioStream_getSampleRate' { return [Func[IntPtr,int]]{ $script:audioTest.Rate } }
            'AAudioStream_getChannelCount' { return [Func[IntPtr,int]]{ $script:audioTest.Channels } }
            'AAudioStream_getFormat' { return [Func[IntPtr,int]]{ if ($script:audioTest.ForceFormat) {2} else {$script:audioTest.Format} } }
            'AAudioStream_getBufferCapacityInFrames' { return [Func[IntPtr,int]]{ $script:audioTest.Capacity } }
            'AAudioStream_waitForStateChange' {
                return [Func[IntPtr,int,IntPtr,long,int]]{
                    param($stream,$inputState,$next,$timeout)
                    if ($stream -ne 202 -or $inputState -ne 1 -or $timeout -ne 0) { throw 'Incorrect state refresh' }
                    [Runtime.InteropServices.Marshal]::WriteInt32($next,4);0
                }
            }
            'AAudioStream_getDeviceId' { return [Func[IntPtr,int]]{7} }
            'AAudioStream_getXRunCount' { return [Func[IntPtr,int]]{1} }
            'AAudioStream_getFramesWritten' { return [Func[IntPtr,long]]{ $script:audioTest.Written } }
            'AAudioStream_getFramesRead' { return [Func[IntPtr,long]]{ $script:audioTest.Written-1 } }
            'AAudioStream_write' {
                return [Func[IntPtr,IntPtr,int,long,int]]{
                    param($stream,$data,$frames,$timeout)
                    $s=$script:audioTest
                    if ($stream -ne 202 -or $timeout -ne 0) { throw 'Wrong stream or blocking write' }
                    $s.RequestedFrames=$frames
                    if ($s.Format -eq 1) {
                        $s.Samples=[int16[]]::new($frames*$s.Channels)
                        [Runtime.InteropServices.Marshal]::Copy($data,$s.Samples,0,$s.Samples.Length)
                    } else {
                        $s.Samples=[float[]]::new($frames*$s.Channels)
                        [Runtime.InteropServices.Marshal]::Copy($data,$s.Samples,0,$s.Samples.Length)
                    }
                    $admitted=[Math]::Min(2,$frames)
                    $s.Written+=$admitted
                    return $admitted
                }
            }
            default { throw "Missing test native export $Name" }
        }
    }
} $record

$output=New-AudioOutput -Channels 2 -Format Pcm16 -SampleRate 44100 -CapacityFrames 4096 -Usage 14
if ($output.Rate -ne 44100 -or $output.Channels -ne 2 -or $output.Format -ne 1 -or $output.CapacityFrames -ne 4096) { throw 'Negotiated stream contract' }
$samples=[int16[]]@(100,-100,200,-200,300,-300,400,-400)
if ($output.Write($samples,0,4) -ne 2 -or $record.RequestedFrames -ne 4 -or ($record.Samples -join ',') -ne ($samples -join ',')) { throw 'First partial write' }
if ($output.Write($samples,2,2) -ne 2 -or ($record.Samples -join ',') -ne '300,-300,400,-400') { throw 'Incorrect stereo frame offset' }
foreach ($bad in @(@([int16[]]@(1,2,3),0,1),@([float[]]@(1,2),0,1),@($samples,3,2))) {
    try { $null=$output.Write($bad[0],$bad[1],$bad[2]); throw 'Invalid audio admitted' }
    catch { if ($_.Exception.GetBaseException().Message -eq 'Invalid audio admitted') { throw } }
}
if ($output.Pause() -or $output.Resume() -or $output.State() -ne 4 -or $output.FramesWritten() -ne 4 -or $output.FramesRead() -ne 3 -or $output.XRunCount() -ne 1 -or $output.DeviceId() -ne 7) { throw 'Stream controls or counters' }
$output.Dispose();$output.Dispose()
try { $null=$output.Pause(); throw 'Disposed stream used' }
catch { if ($_.Exception.GetBaseException().Message -ne 'Audio output has been disposed.') { throw } }
if ($record.Stops -ne 1 -or $record.Closes -ne 1 -or $record.Deleted -ne 1) { throw 'Native lifetime imbalance' }
$record.ForceFormat=$true
try { $null=New-AudioOutput -Channels 2 -Format Pcm16; throw 'Incompatible stream admitted' }
catch { if ($_.Exception.GetBaseException().Message -ne 'AAudio negotiated an incompatible channel count or sample format.') { throw } }
$record.ForceFormat=$false
if ($record.Closes -ne 2 -or $record.Deleted -ne 2) { throw 'Failed negotiation leaked native stream' }
$null=Open-AudioOutput
if ((Write-AudioOutput -Samples ([float[]]@(0.125,-0.25,0.375))) -ne 2 -or ($record.Samples -join ',') -ne '0.125,-0.25,0.375') { throw 'Legacy mono float output' }
Close-AudioOutput;Close-AudioOutput
if ($record.Closes -ne 3 -or (Write-AudioOutput -Samples ([float[]]@(0))) -ne 0) { throw 'Legacy sound lifetime' }
'PASS AAudio native binding recorder: PCM16 stereo frame offsets, partial writes, validation, negotiation, controls, idempotent release and legacy mono float'
