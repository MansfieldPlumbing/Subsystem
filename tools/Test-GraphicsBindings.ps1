#requires -Version 7.7
param([Parameter(Mandatory)][string] $PscPath,[Parameter(Mandatory)][string] $PowerPadPath)
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/GraphicsBindings.psm1" -Force
$api = & $PscPath -Mode Api
$type = Get-PscGraphicsType $api "$PSScriptRoot/../scripts/graphics/DrawingSurface.ps1" DrawingSurface
$cube = [Activator]::CreateInstance((Get-PscGraphicsType $api "$PSScriptRoot/../scripts/graphics/Cube.ps1" PixelApp))
$size = 128
$pixels = [int[]]::new($size*$size)
$null = $cube.Frame($pixels,$size,$size,0.0)
$cube.Pointer(0,1,65,23,0)
$cube.Pointer(2,1,85,23,60)
$null = $cube.Frame($pixels,$size,$size,0.06)
if (!$cube.Held) { throw 'Rear turn missed' }

# Load the actual exported commands in a private module instance. Substitute
# only JNI dispatch, leaving argument binding, paint selection and state intact.
$modulePath=(Resolve-Path "$PSScriptRoot/../modules/AndroidCanvas.psm1").ProviderPath
$tree=[Management.Automation.Language.Parser]::ParseFile($modulePath,[ref]$null,[ref]$null)
$names='Save-CanvasState','Set-CanvasClip','Restore-CanvasState','Add-CanvasRect','Add-CanvasRoundRect','Add-CanvasPixels','Remove-CanvasPixels'
$commands=$tree.EndBlock.Statements.Where({$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -in $names})
$android=New-Module -ScriptBlock ([scriptblock]::Create($commands.Extent.Text -join [Environment]::NewLine))
$state = @{Pixels=[int[]]::new($pixels.Length);Size=$size;Restore=0;Rects=0}
& $android {
    param($state)
    $script:record=$state
    $script:Paint=[IntPtr]71
    $script:K=@{Save=1;ClipRect=2;SetColor=3;DrawRect=4;DrawRoundRect=5;RestoreToCount=6}
    $script:Jni=@{CallIntMethodA=1;CallBooleanMethodA=2;CallVoidMethodA=3}
    function script:Invoke-JavaCall($fn,$target,$method,$values) {
        $s=$script:record
        if ($method -eq 3) {
            if ($target -ne 71) { throw 'Wrong paint' }
            $s.Color=$values[0]
            return
        }
        if ($target -ne 42) { throw 'Wrong canvas' }
        switch ($method) {
            1 { return 7 }
            2 { $s.Clip=$values; if ($s.FailClip) { throw 'clip failure' }; return $true }
            4 {
                if ($s.FailPaint) { throw 'paint failure' }
                $s.Rects++
                if ($values[4] -ne 71 -or $values[3]-$values[1] -ne 2) { throw 'Invalid span' }
                [Array]::Fill[int]($s.Pixels,$s.Color,[int](($values[1]*$s.Size+$values[0])/2),[int](($values[2]-$values[0])/2))
            }
            5 { $s.Round=$values }
            6 { if ($values[0] -ne 7) { throw 'Wrong save token' }; $s.Restore++ }
            default { throw 'Unexpected JNI method' }
        }
    }
} $state
$bindings=Get-GraphicsBindings -Canvas 42 -Density 2 -AndroidCanvas $android
$surface=New-DrawingSurface $type $bindings
try { $surface.BlitOpaque([int[]]@(0),1,1); throw 'Admitted alpha' }
catch { if ($_.Exception.GetBaseException().Message -ne 'Expected an opaque frame') { throw } }
$surface.Fill(1,2,8,6,0x804080fc,9)
if (($state.Round -join ',') -ne '2,4,18,16,6,6,71' -or $state.Color -ne 0x804080fc) { throw 'Round rect conversion' }
$surface.BlitOpaque($pixels,$size,$size)
if (($state.Clip -join ',') -ne '0,0,256,256' -or $state.Restore -ne 1 -or
    ![Linq.Enumerable]::SequenceEqual[int]($pixels,$state.Pixels)) { throw 'Android pixel mismatch' }
foreach ($op in 'Clip','Paint') {
    $state["Fail$op"]=$true
    try { $surface.BlitOpaque($pixels,$size,$size); throw "Missed $op failure" }
    catch { if ($_.Exception.GetBaseException().Message -ne "$op failure") { throw } }
    $state["Fail$op"]=$false
}
if ($state.Restore -ne 3) { throw 'Unbalanced Android clip' }
"PASS AndroidCanvas JNI recording, $($state.Rects) spans, matching pixels, density, alpha and failure cleanup"

# Use the same PSC-compiled DrawingSurface and the real Android upload command.
# The recorder verifies JNI receivers, exact row order and lifetime separately
# from the physical-device rendering receipt.
$state.BitmapCreates=0
$state.Releases=0
$state.Copies=0
$state.Draws=0
& $android {
    $script:JniEnv=[IntPtr]1
    $script:Jni.CallStaticObjectMethodA=4
    $script:Jni.GetStaticObjectField=[Func[IntPtr,IntPtr,IntPtr,IntPtr]]{[IntPtr]2}
    $script:Jni.NewGlobalRef=[Func[IntPtr,IntPtr,IntPtr]]{param($env,$ref) $ref}
    $script:Jni.DeleteGlobalRef=[Action[IntPtr,IntPtr]]{
        param($env,$ref)
        if ($ref -in 3,4) { $script:record.Releases++ }
    }
    function script:Get-JavaClass { [IntPtr]1 }
    function script:Get-JavaField { [IntPtr]2 }
    function script:Get-JavaMethod($Type,$Name) { $Name }
    function script:Assert-NoJavaException {}
    function script:Remove-JavaLocalRef {}
    function script:Get-JniFunction($Name) {
        if ($Name -eq 'NewIntArray') {
            return [Func[IntPtr,int,IntPtr]]{param($env,$length) $script:record.Length=$length; [IntPtr]3}
        }
        return [Action[IntPtr,IntPtr,int,int,IntPtr]]{
            param($env,$ref,$offset,$length,$ptr)
            $s=$script:record
            if ($ref -ne 3 -or $offset -ne 0 -or $length -ne $s.Length) { throw 'Incorrect JNI array transfer' }
            $s.Transfer=[int[]]::new($length)
            [Runtime.InteropServices.Marshal]::Copy($ptr,$s.Transfer,0,$length)
            $s.Copies++
        }
    }
    function script:Invoke-JavaCall($fn,$target,$method,$values) {
        $s=$script:record
        switch ($method) {
            1 { return 7 }
            2 { $s.Clip=$values; return $true }
            6 { if ($values[0] -ne 7) { throw 'Wrong save token' }; $s.Restore++ }
            'createBitmap' { $s.BitmapCreates++; $s.Extent=@($values[0],$values[1]); return [IntPtr]4 }
            'setDensity' { if ($target -ne 4 -or $values[0] -ne 0) { throw 'Density must be explicit' } }
            'setPixels' { if ($target -ne 4) { throw 'Wrong bitmap receiver' }; $s.Update=$values }
            'scale' { if ($target -ne 42) { throw 'Wrong scale receiver' }; $s.Scale=$values }
            'drawBitmap' {
                if ($target -ne 42 -or $values[0] -ne 4) { throw 'Wrong presentation receiver' }
                if ($s.FailDraw) { throw 'draw failure' }
                $s.Draws++
            }
            default { throw "Unexpected upload operation $method" }
        }
    }
}
$buffer=@{}
$surface=New-DrawingSurface $type (Get-GraphicsBindings -Canvas 42 -Density 2 -AndroidCanvas $android -PixelBuffer $buffer)
if (!$surface.Upload) { throw 'Missing Android bitmap upload' }
$before=$state.Restore
$frames=0
foreach ($extent in @(@(256,240),@(256,256),@(17,9))) {
    $width,$height=$extent
    $pattern=[int[]]::new($width*$height)
    for ($y=0;$y -lt $height;$y++) {
        for ($x=0;$x -lt $width;$x++) {
            $pattern[$y*$width+$x]=[int](0xff000000 -bor (($x -band 255) -shl 16) -bor (($y -band 255) -shl 8) -bor (($x*3+$y*7) -band 255))
        }
    }
    foreach ($repeat in 1..2) {
        $surface.BlitOpaque($pattern,$width,$height)
        $frames++
        if (($state.Extent -join ',') -ne "$width,$height" -or
            ($state.Update -join ',') -ne "3,0,$width,0,0,$width,$height" -or
            ($state.Clip -join ',') -ne "0,0,$($width*2),$($height*2)" -or
            ($state.Scale -join ',') -ne '2,2' -or
            ![Linq.Enumerable]::SequenceEqual[int]($pattern,$state.Transfer)) { throw 'Rectangular upload contract mismatch' }
    }
}
if ($state.BitmapCreates -ne 3 -or $state.Copies -ne $frames -or $state.Draws -ne $frames -or
    $state.Releases -ne 4 -or $state.Restore -ne $before+$frames) { throw 'Unexpected retained bitmap lifetime' }
$state.FailDraw=$true
try { $surface.BlitOpaque($pattern,$width,$height); throw 'Missed draw failure' }
catch { if ($_.Exception.GetBaseException().Message -ne 'draw failure') { throw } }
if ($state.Restore -ne $before+$frames+1) { throw 'Upload failure leaked Canvas clip/transform' }
& $android { param($buffer) Remove-CanvasPixels $buffer; Remove-CanvasPixels $buffer } $buffer
if ($state.Releases -ne 6) { throw 'Unexpected bitmap release count' }
"PASS Android rectangular upload: $frames frames, three bitmap allocations, stride and ARGB, density, resize, failure restoration, disposal"

$pad=[Reflection.Assembly]::LoadFrom((Resolve-Path $PowerPadPath).ProviderPath)
$window=$pad.GetType('PowerPadWindow',$true)
$graphics=$pad.GetType('PowerPadGraphics',$true)
$kind=[Runtime.InteropServices.Marshal]::StringToHGlobalUni('STATIC')
try { $hwnd=$window::CreateWindowExW(0,$kind,0,0x80000000L,0,0,256,256,0,0,0,0) }
finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($kind) }
if (!$hwnd) { throw 'No test window' }
try {
    $target=$graphics::new($hwnd,256,256,192)
    try {
        $bindings=Get-GraphicsBindings -PowerPad $target
        $surface=New-DrawingSurface $type $bindings
        $target.Begin('#000000')
        try {
            $surface.Fill(1,2,8,6,0x804080fc,9)
            if (!$surface.Upload) { throw 'Missing Direct2D upload' }
            $surface.BlitOpaque($pixels,$size,$size)
            $surface.Upload=$null
            $surface.BlitOpaque($pixels,$size,$size)
        }
        finally { $target.End() }
        if ($target.TargetLost -or !$target.brushes.ContainsKey('rgba(64,128,252,0.5019607843137255)')) { throw 'Direct2D presentation failed' }
        foreach ($color in [Collections.Generic.HashSet[int]]::new($pixels)) {
            if (!$target.brushes.ContainsKey('#'+($color -band 0xffffff).ToString('X6'))) { throw 'Missing cube brush' }
        }
        "PASS PowerPadGraphics Direct2D, 192 DPI, $($target.brushes.Count) brushes, no target loss"
    }
    finally { $target.Dispose() }
}
finally { $null=$window::DestroyWindow($hwnd) }
