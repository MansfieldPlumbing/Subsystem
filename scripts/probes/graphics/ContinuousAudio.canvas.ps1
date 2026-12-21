# Diagnostic only. The fixture leaves the device volume and routing unchanged.
# AAudio's own counters report frames accepted and consumed by the output.
@{
    State=@{Phase='Open';Animating=$true;Audio=$null;Offset=0;Partial=0;Zero=0;Calls=0;MaxWriteMs=0.0;Paused=$false;ResumeSeen=$false;Gap=$false;Last='Opening stereo output'}
    Input={param($state,$event,$x,$y) return $false}
    Close={param($state) if ($state.Audio) {$state.Audio.Dispose();$state.Audio=$null};$state.Animating=$false}
    Draw={
        param($s,$canvas,$width,$height)
        try {
            if ($s.Phase -eq 'Open') {
                $s.Audio=New-AudioOutput -Channels 2 -Format Pcm16 -SampleRate 44100 -CapacityFrames 4096 -Usage 14
                $s.Total=2*$s.Audio.Rate
                $s.Samples=[int16[]]::new(2*$s.Total)
                for ($i=0;$i -lt $s.Total;$i++) {
                    $t=$i/[double]$s.Audio.Rate
                    $s.Samples[2*$i]=[int16](4000*[Math]::Sin(2*[Math]::PI*440*$t))
                    $s.Samples[2*$i+1]=[int16](4000*[Math]::Sin(2*[Math]::PI*660*$t))
                }
                $s.Phase='Feed'
                Write-AndroidLog ("SOL AUDIO negotiated rate={0} channels={1} format={2} capacity={3} device={4}" -f $s.Audio.Rate,$s.Audio.Channels,$s.Audio.Format,$s.Audio.CapacityFrames,$s.Audio.DeviceId())
            }
            if ($s.Phase -eq 'Feed') {
                $remaining=$s.Total-$s.Offset
                if ($remaining -gt 0) {
                    $start=[Diagnostics.Stopwatch]::GetTimestamp()
                    $n=$s.Audio.Write($s.Samples,$s.Offset,$remaining)
                    $s.MaxWriteMs=[Math]::Max($s.MaxWriteMs,[Diagnostics.Stopwatch]::GetElapsedTime($start).TotalMilliseconds)
                    if ($n -lt 0 -or $n -gt $remaining) { throw "AAudio write returned $n" }
                    $s.Calls++
                    if ($n -lt $remaining) { $s.Partial++ }
                    if ($n -eq 0) { $s.Zero++ }
                    $s.Offset+=$n
                }
                if ($s.Paused -and !$s.ResumeSeen -and $s.Audio.FramesRead() -gt $s.PauseRead) {
                    $s.ResumeSeen=$true
                    Write-AndroidLog ("SOL AUDIO resumed state={0} framesRead={1}" -f $s.Audio.State(),$s.Audio.FramesRead())
                }
                if (!$s.Paused -and $s.Offset -ge $s.Audio.Rate/2) {
                    $s.Paused=$true
                    if ($s.Audio.Pause() -ne 0) { throw 'AAudio pause failed' }
                    $s.Phase='Pausing';$s.Since=[Diagnostics.Stopwatch]::GetTimestamp()
                }
                elseif (!$s.Gap -and $s.Offset -ge $s.Audio.Rate) {
                    $s.Gap=$true;$s.BeforeGap=$s.Audio.XRunCount()
                    $s.Phase='Underflow';$s.Since=[Diagnostics.Stopwatch]::GetTimestamp()
                }
                elseif ($s.Offset -eq $s.Total) { $s.Phase='Drain';$s.Since=[Diagnostics.Stopwatch]::GetTimestamp() }
            }
            elseif ($s.Phase -eq 'Pausing') {
                if ($s.Audio.State() -eq 6) {
                    $s.PauseRead=$s.Audio.FramesRead();$s.Phase='Paused';$s.Since=[Diagnostics.Stopwatch]::GetTimestamp()
                }
                elseif ([Diagnostics.Stopwatch]::GetElapsedTime($s.Since).TotalSeconds -gt 2) { throw 'AAudio pause state timeout' }
            }
            elseif ($s.Phase -eq 'Paused' -and [Diagnostics.Stopwatch]::GetElapsedTime($s.Since).TotalMilliseconds -ge 200) {
                Write-AndroidLog ("SOL AUDIO paused framesReadBefore={0} framesReadAfter={1}" -f $s.PauseRead,$s.Audio.FramesRead())
                if ($s.Audio.Resume() -ne 0) { throw 'AAudio resume failed' }
                # An output may remain STARTING until enough data is queued.
                # Resume feeding immediately; qualify actual advancing reads.
                $s.Phase='Feed'
            }
            elseif ($s.Phase -eq 'Underflow' -and [Diagnostics.Stopwatch]::GetElapsedTime($s.Since).TotalMilliseconds -ge 250) {
                Write-AndroidLog ("SOL AUDIO intentional feed gap xrunsBefore={0} xrunsAfter={1}" -f $s.BeforeGap,$s.Audio.XRunCount())
                $s.Phase='Feed'
            }
            elseif ($s.Phase -eq 'Drain') {
                $written=$s.Audio.FramesWritten();$read=$s.Audio.FramesRead()
                if ($read -ge $written -or [Diagnostics.Stopwatch]::GetElapsedTime($s.Since).TotalSeconds -gt 2) {
                    if (!$s.ResumeSeen) { throw 'AAudio output did not advance after resume' }
                    $s.Last="Accepted $($s.Offset) frames; output read $read"
                    Write-AndroidLog ("SOL AUDIO complete accepted={0} nativeWritten={1} nativeRead={2} calls={3} partial={4} zero={5} maxWriteMs={6:F3} xruns={7}" -f $s.Offset,$written,$read,$s.Calls,$s.Partial,$s.Zero,$s.MaxWriteMs,$s.Audio.XRunCount())
                    $s.Audio.Dispose();$s.Audio=$null;$s.Phase='Done';$s.Animating=$false
                    Write-AndroidLog 'SOL AUDIO disposed'
                }
            }
            if ($s.Audio) { $s.Last="$($s.Phase): $($s.Offset) / $($s.Total) frames" }
            Add-CanvasText $canvas $s.Last 20 70 28 0xffffffff
        }
        catch {
            if ($s.Audio) { $s.Audio.Dispose();$s.Audio=$null }
            $s.Animating=$false
            throw
        }
    }
}
