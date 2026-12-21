# Physical diagnostic: compile DrawingSurface.ps1 through PSC as
# DrawingSurface.dll next to this app. Use the installed GraphicsBindings.
$image=[Reflection.Assembly]::LoadFrom((Join-Path $PSScriptRoot 'DrawingSurface.dll'))
$surfaceType=$image.GetType('DrawingSurface',$true)
$canvasModule=Get-Module AndroidCanvas
$graphics=Import-Module (Join-Path $env:PWSH_APP_SCRIPTS 'GraphicsBindings.psm1') -PassThru
$frames=[Collections.Generic.List[object]]::new()
foreach ($extent in @(@(256,240),@(256,256),@(17,9))) {
    $width,$height=$extent
    $pixels=[int[]]::new($width*$height)
    for ($y=0;$y -lt $height;$y++) {
        for ($x=0;$x -lt $width;$x++) {
            $pixels[$y*$width+$x]=[int](0xff000000 -bor (($x -band 255) -shl 16) -bor (($y -band 255) -shl 8) -bor (($x*3+$y*7) -band 255))
        }
    }
    $frames.Add(@{Width=$width;Height=$height;Pixels=$pixels})
}
@{
    State=@{Frames=$frames;SurfaceType=$surfaceType;CanvasModule=$canvasModule;Graphics=$graphics;Animating=$false}
    Input={param($state,$event,$x,$y) return $event.Action -eq 1}
    Draw={
        param($state,$canvas,$width,$height)
        $buffer=@{}
        $y=20.0
        $hardware=Test-CanvasHardware $canvas
        try {
            foreach ($frame in $state.Frames) {
                $density=[single]([Math]::Min(2.0,($width-40)/$frame.Width))
                $saved=Save-CanvasState $canvas
                try {
                    Move-CanvasOrigin $canvas 20 $y
                    $binding=& $state.Graphics.ExportedCommands['Get-GraphicsBindings'] -Canvas $canvas -Density $density -AndroidCanvas $state.CanvasModule -PixelBuffer $buffer
                    $surface=& $state.Graphics.ExportedCommands['New-DrawingSurface'] $state.SurfaceType $binding
                    if (!$surface.Upload) { throw 'Missing Android Upload receiver' }
                    $start=[Diagnostics.Stopwatch]::GetTimestamp()
                    $surface.BlitOpaque($frame.Pixels,$frame.Width,$frame.Height)
                    $first=[Diagnostics.Stopwatch]::GetElapsedTime($start).TotalMilliseconds
                    $bitmap=$buffer.Bitmap
                    $colors=$buffer.Colors
                    $alloc=[GC]::GetAllocatedBytesForCurrentThread()
                    $start=[Diagnostics.Stopwatch]::GetTimestamp()
                    foreach ($repeat in 1..8) {
                        $surface.BlitOpaque($frame.Pixels,$frame.Width,$frame.Height)
                        if ($buffer.Bitmap -ne $bitmap -or $buffer.Colors -ne $colors) { throw 'Bitmap replaced without resize' }
                    }
                    $elapsed=[Diagnostics.Stopwatch]::GetElapsedTime($start).TotalMilliseconds
                    $alloc=[GC]::GetAllocatedBytesForCurrentThread()-$alloc
                    Write-AndroidLog ("SOL UPLOAD {0}x{1} scale={2:F2} hardware={3} firstMs={4:F3} repeatMeanMs={5:F3} repeatManagedBytes={6} receiver=Add-CanvasPixels" -f $frame.Width,$frame.Height,$density,$hardware,$first,($elapsed/8),$alloc)
                }
                finally { Restore-CanvasState $canvas $saved }
                $y+=$frame.Height*$density+20
            }
            Add-CanvasRect $canvas 20 $y 120 ($y+8) 0xffffffff
        }
        finally {
            Remove-CanvasPixels $buffer
            Remove-CanvasPixels $buffer
            Write-AndroidLog 'SOL UPLOAD released retained JNI refs'
        }
    }
}
