#requires -Version 7.7
# Compile the Kokoroku Surface with PSC and exercise it on this computer with a
# test tone in place of the generator. No phone and no Kokoroku checkout needed.
param([Parameter(Mandatory)][string] $PscPath,[string] $ImageDirectory)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = Join-Path $PSScriptRoot '../scripts/graphics/Kokoroku.ps1'
$parseErrors = $null
$scope = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source).ProviderPath,[ref]$null,[ref]$parseErrors)
if ($parseErrors.Count) { throw "The app does not parse: $($parseErrors[0])" }
$names = [string[]]@($scope.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TypeDefinitionAst] } | ForEach-Object Name)
$stage = [IO.Directory]::CreateTempSubdirectory('subsystem-kokoroku-')
try {
    $image = Join-Path $stage.FullName 'Pwsh.Surface.dll'
    $null = & (Resolve-Path $PscPath).ProviderPath -Mode Compile -SourceAst $scope -DeclarationsOnly -Deterministic -ClassNames $names -OutputPath $image
    $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($image))
}
finally { $stage.Delete($true) }
if (@($assembly.GetReferencedAssemblies().Name) -cne 'System.Private.CoreLib') { throw 'Unexpected app dependency' }
$linkType = $assembly.GetType('KokorokuLink',$true)
$app = [Activator]::CreateInstance($assembly.GetType('Surface',$true))
$link = $linkType::Current
$pixels = [int[]]::new(512*512)
$buffer = [int16[]]::new(4096)

function Assert-That([bool] $Condition,[string] $Message) { if (!$Condition) { throw $Message } }
function Show-Frame([string] $Name) {
    $more = $app.Frame($pixels,512,512,0.016)
    if ($ImageDirectory) {
        $bytes = [byte[]]::new($pixels.Length*4)
        [Buffer]::BlockCopy($pixels,0,$bytes,0,$bytes.Length)
        [IO.File]::WriteAllBytes((Join-Path $ImageDirectory "$Name.bgra"),$bytes)
    }
    return $more
}
function New-Tone([int] $Count) {
    $tone = [float[]]::new($Count)
    for ($i=0; $i -lt $Count; $i++) { $tone[$i] = [float](0.5*[Math]::Sin(2*[Math]::PI*440*$i/24000)) }
    return ,$tone
}
# Act as the generator and the host in turn, on one thread, so results repeat.
function Receive-Speech([float[]] $Samples,[int[]] $Pieces) {
    $request = $link.Take(0)
    Assert-That ($null -ne $request) 'The request did not reach the generator'
    $all = [Collections.Generic.List[int16]]::new()
    $sent = 0; $turn = 0
    while ($true) {
        if ($sent -lt $Samples.Length) {
            $want = [Math]::Min($Pieces[$turn++ % $Pieces.Length],$Samples.Length-$sent)
            $took = $link.Offer($request.Id,$Samples,$sent,$want,0)
            Assert-That ($took -ge 0) 'A live request was refused'
            $sent += $took
            if ($sent -eq $Samples.Length) { $link.Finish($request.Id) }
        }
        $count = $app.ReadAudioPcm16($buffer,2048)
        if ($count) { $all.AddRange([ArraySegment[int16]]::new($buffer,0,2*$count)) }
        elseif ($sent -eq $Samples.Length) { break }
    }
    return ,$all.ToArray()
}

# Without a generator nothing starts and no figure is drawn.
Assert-That (!(Show-Frame 'disconnected')) 'An idle app asked to animate'
$app.Input(1); $app.Input(3)
Assert-That (!$link.Active) 'Speech started without a generator'
$link.Attach('Test tone')
Assert-That (!(Show-Frame 'ready')) 'A ready app asked to animate'
'PASS nothing starts and nothing is measured without a generator'

# One tone, cut two ways, must give the same sound, at the right pitch and level.
$tone = New-Tone 100000
$app.Pointer(0,0,60,400,0); $app.Pointer(1,0,60,400,0)
$whole = Receive-Speech $tone @(100000)
Assert-That (!$link.Active -and !(Show-Frame 'spoken')) 'Finished speech kept animating'
Assert-That ($link.Say('again')) 'Say was refused'
$pieces = Receive-Speech $tone @(1,7,300,4096,33,9000)
Assert-That ([Linq.Enumerable]::SequenceEqual($whole,$pieces)) 'Piece sizes changed the sound'
$spoken = [int][Math]::Ceiling(100000*147/80)
Assert-That ($whole.Length -eq 2*($spoken+8192)) "Expected $spoken frames and the closing silence, got $($whole.Length/2)"
$noise = 0.0; $signal = 0.0
for ($i=100; $i -lt $spoken-100; $i++) {
    $ideal = 0.5*[Math]::Sin(2*[Math]::PI*440*$i/44100)
    $actual = $whole[2*$i]/32767.0
    if ($whole[2*$i] -ne $whole[2*$i+1]) { throw 'Channels differ' }
    $noise += ($actual-$ideal)*($actual-$ideal); $signal += $ideal*$ideal
}
$ratio = 10*[Math]::Log10($signal/$noise)
Assert-That ($ratio -gt 80) "Resampled tone is only $ratio dB clean"
"PASS any piece size gives identical sound; 24 kHz to 44.1 kHz is $([int]$ratio) dB clean; the last word is followed by silence"

# A pause in the input keeps the request open and loses nothing.
[void]$link.Say('gap'); $request = $link.Take(0)
Assert-That ($link.Offer($request.Id,$tone,0,2400,0) -eq 2400) 'Offer was refused'
$first = $app.ReadAudioPcm16($buffer,2048)+$app.ReadAudioPcm16($buffer,2048)+$app.ReadAudioPcm16($buffer,2048)
Assert-That ($app.ReadAudioPcm16($buffer,2048) -eq 0 -and $link.Active -and (Show-Frame 'speaking')) 'A gap ended the speech'
Assert-That ($link.Offer($request.Id,$tone,2400,2400,0) -eq 2400 -and $app.ReadAudioPcm16($buffer,2048) -gt 0) 'Speech did not resume'
"PASS a gap after $first frames keeps the request open"

# Stop, on touch. The generator learns of it at its next call.
$app.Pointer(0,0,60,400,0)
Assert-That (!$link.Active -and $app.ReadAudioPcm16($buffer,2048) -eq 0) 'Sound continued after Stop'
Assert-That (Show-Frame 'stopping') 'The app stopped watching for the generator'
Assert-That ($link.Offer($request.Id,$tone,4800,2400,0) -eq -1 -and !$link.IsWanted($request.Id)) 'Stopped speech was accepted'
Assert-That (!(Show-Frame 'stopped') -and $link.StopSeenAt -ge $link.StoppedAt) 'The stop was not measured'
$app.Pointer(1,0,60,400,0)
Assert-That (!$link.Active) 'Releasing Stop started speech'

# Interrupting with new speech drops everything from the old request.
[void]$link.Say('old'); $old = $link.Take(0)
[void]$link.Offer($old.Id,$tone,0,24000,0)
[void]$link.Say('new'); $new = $link.Take(0)
Assert-That ($new.Text -ceq 'new' -and $link.Offer($old.Id,$tone,0,100,0) -eq -1) 'The old request survived'
$quiet = [float[]]::new(4800); [void]$link.Offer($new.Id,$quiet,0,4800,0)
$count = $app.ReadAudioPcm16($buffer,2048)
Assert-That ($count -gt 0 -and !(@($buffer[0..(2*$count-1)]) -ne 0)) 'Old sound leaked into new speech'
$app.Pointer(3,-1,0,0,0)
Assert-That (!$link.Active) 'Closing the view left speech running'
'PASS stop and interruption take effect at the next call and leak no sound'

# The waveform: silence, a loud stretch and silence again must be drawn where
# they were played, and must not run ahead of the speaker.
function Get-WaveHeight {
    [void](Show-Frame 'wave')
    $heights = [int[]]::new(464)
    for ($x=0; $x -lt 464; $x++) { for ($y=175; $y -lt 286; $y++) { if ($pixels[$y*512+24+$x] -ne -15789805) { $heights[$x]++ } } }
    return ,$heights
}
[void]$link.Say('wave'); $request = $link.Take(0)
$shape = [float[]]::new(24000); [Array]::Copy($tone,0,$shape,9600,4800)
[void]$link.Offer($request.Id,$shape,0,$shape.Length,0); $link.Finish($request.Id)
[void]$app.ReadAudioPcm16($buffer,2048); $link.FirstPlayedAt = [Diagnostics.Stopwatch]::GetTimestamp()
for ($i=0; $i -lt 5; $i++) { [void]$app.ReadAudioPcm16($buffer,2048) }
# 12288 frames were handed over at once: 6687 samples, of which 3344 can still
# be in the host's buffers.
[void](Show-Frame 'wave'); $heard = $app.Heard
Assert-That ($app.Player.Position -eq 6687 -and $heard -ge 3343 -and $heard -lt 6687) "The waveform is at $heard of $($app.Player.Position)"
while ($app.ReadAudioPcm16($buffer,2048)) { }
$link.Active = $true; [void](Show-Frame 'wave'); Start-Sleep -Milliseconds 200; $heights = Get-WaveHeight; $link.Active = $false
$loud = @(for ($x=0; $x -lt 464; $x++) { if ($heights[$x] -gt 50) { $x } })
# 250 columns end at the right edge. The tone covers columns 100 to 149.
Assert-That ($loud.Count -eq 50 -and $loud[0] -eq 314 -and $loud[-1] -eq 363) "The loud stretch was drawn at $($loud[0]) to $($loud[-1])"
Assert-That (($heights | Select-Object -Last 90 | Measure-Object -Maximum).Maximum -le 2) 'Silence was drawn as sound'
'PASS the waveform shows the played samples in place and stays behind what was handed over'

# Positions far past 32 bits: 60 hours into one request.
[void]$link.Say('long'); $request = $link.Take(0)
$far = [long]60*3600*24000
$link.Written = $far; $link.Released = $far-15
[void]$app.ReadAudioPcm16($buffer,2048)
$app.Player.Position = $far; $app.Player.Phase = 0
Assert-That ($link.Offer($request.Id,$tone,0,24000,0) -eq 24000) 'Long request refused samples'
$count = $app.ReadAudioPcm16($buffer,2048)
Assert-That ($count -eq 2048 -and [Linq.Enumerable]::SequenceEqual([int16[]]$buffer[200..4095],[int16[]]$whole[200..4095])) 'Sound changed 60 hours in'
$link.Stop()
'PASS one request continues correctly 60 hours in'

# The speed figure comes from another thread's real arrival times.
$worker = [PowerShell]::Create()
[void]$worker.AddScript({
    param($Link,$Tone)
    $request = $Link.Take(10000)
    $sent = 0
    while ($sent -lt $Tone.Length) {
        Start-Sleep -Milliseconds 100
        $sent += $Link.Offer($request.Id,$Tone,$sent,[Math]::Min(24000,$Tone.Length-$sent),1000)
    }
    $Link.Finish($request.Id)
}).AddArgument($link).AddArgument((New-Tone 240000))
try {
    $app.Input(3)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $run = $worker.BeginInvoke()
    while (Show-Frame 'testing') { if ($clock.ElapsedMilliseconds -gt 20000) { throw 'The speed test did not finish' } }
    $seconds = $clock.Elapsed.TotalSeconds
    [void]$worker.EndInvoke($run)
    if ($worker.HadErrors) { throw $worker.Streams.Error[0] }
}
finally { $worker.Dispose() }
[void](Show-Frame 'tested')
$shown = 10000/$linkType::Milliseconds($link.RequestedAt,$link.LastArrivalAt)
Assert-That ($link.Written -eq 240000 -and [Math]::Abs($shown-10/$seconds)/$shown -lt 0.1) "Showed $shown times real time, measured $(10/$seconds)"
'PASS the speed figure matches an independent clock within 10 percent'

# The connection script, with stand-ins for the four live session functions it
# calls. Each step makes 200 ms of a marker sound, one value per request.
. "$PSScriptRoot/../scripts/apps/KokorokuLive.ps1"
$live = @{Waiting=[Collections.Generic.Queue[object]]::new();Sound=[Collections.Generic.List[byte[]]]::new();Taken=0;Said=0;LevelMs=0.0;PackMs=0.0;DspWaitMs=0.0;Voice='';Spoken=[Collections.Generic.List[string]]::new();Starts=0;Stops=0;Clears=0;Crew=@();Wake=$null;Feed=$null}
$live.Feed = [pscustomobject]@{Flushed=$true;Next=0} | Add-Member -PassThru ScriptMethod Ready { $false }
function Start-KokoroLive($Live) { $Live.Starts++ }
function Add-KokoroLiveText($Live,[string[]] $Text,[string] $Voice) { $Live.Voice=$Voice; $Live.Said++; 
    $refused = if ($Text[0].Contains('Zanzibar')) { "Cannot say '$($Text[0])' at line 3" }
    foreach ($i in 1..$(if ($Text[0] -ceq 'long') { 500 } else { 5 })) { $Live.Waiting.Enqueue(@{Text=$Text[0];Error=$refused}) }
}
# Like the real one, a step takes a failed piece away and reports it once.
function Step-KokoroLive($Live) {
    if (!$Live.Waiting.Count) { return $false }
    if ($Live.Waiting.Peek().Error) { throw $Live.Waiting.Dequeue().Error }
    $Live.Spoken.Add($Live.Waiting.Dequeue().Text)
    $marks = [int16[]]::new(4800); [Array]::Fill($marks,[int16](1000*$Live.Said))
    $bytes = [byte[]]::new(9600); [Buffer]::BlockCopy($marks,0,$bytes,0,9600); $Live.Sound.Add($bytes)
    return $true
}
function Clear-KokoroLive($Live) { $Live.Clears++; $Live.Waiting.Clear() }
function Wait-KokoroLive($Live,[switch] $Stop) { $Live.Stops++ }
$script:Turn = 0
$act = {
    # Runs between requests: speak, then interrupt a long request part way.
    $script:Turn++
    if ($script:Turn -eq 1) { [void]$link.Test('short') }
    elseif ($script:Turn -eq 2) { Assert-That ($link.Written -eq 24000 -and !$link.Active) 'The session lost sound'; [void]$link.Say('long') }
    elseif ($script:Turn -ge 4) { return $true }
    return $false
}
$listener = [PowerShell]::Create()
[void]$listener.AddScript({ param($Link)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (!($Link.Active -and $Link.Request.Text -ceq 'long' -and $Link.Room() -eq 0)) { if ($clock.ElapsedMilliseconds -gt 20000) { throw 'The buffer never filled' }; Start-Sleep -Milliseconds 5 }
    [void]$Link.Test('answer')
}).AddArgument($link)
$interrupting = $listener.BeginInvoke()
Connect-KokorokuLive -Link $link -Live $live -Name 'Stand-in' -Until $act
[void]$listener.EndInvoke($interrupting); if ($listener.HadErrors) { throw $listener.Streams.Error[0] }; $listener.Dispose()
Assert-That ($live.Starts -eq 1 -and $live.Stops -eq 1 -and $live.Clears -eq 1 -and $live.Said -eq 3) "Starts $($live.Starts), stops $($live.Stops), clears $($live.Clears), requests $($live.Said)"
Assert-That ($link.Written -eq 24000 -and $link.Generator -eq '') 'The answer was not complete, or the session stayed attached'
'PASS the connection script speaks, is interrupted part way, answers, and shuts down once'

# Long text is cut at sentence ends into pieces the front end accepts. Nothing
# is lost, and a piece it refuses is passed over and counted.
$sentences = foreach ($i in 1..400) { "Sentence number $i, with a comma, runs on for a while and then stops." }
$long = ($sentences -join ' ')+"`n`nA last paragraph`nover two lines, 1234567890 1234567890 1234567890 1234567890 1234567890 1234567890."
$at = 0; $pieces = @(while ($at -lt $long.Length) { $piece = Get-KokorokuPiece $long $at; $at = $piece.Next; $piece.Text })
Assert-That (($pieces -join ' ') -ceq ($long -replace '\s+',' ')) 'Cutting changed the text'
Assert-That (!($pieces -cnotmatch '[.,\d]$') -and ($pieces | Measure-Object Length -Maximum).Maximum -le 200) 'A piece is too long or ends in the wrong place'
Assert-That ((Get-KokorokuPiece ('x'*1000) 0).Next -eq 200 -and (Get-KokorokuPiece (('We met Dr. Hale. '*11)+'and Mr. Brown then left the room') 0).Text.EndsWith('Hale.') -and (Get-KokorokuPiece 'One. Two.' 0).Text -ceq 'One. Two.') 'Unbroken or short text was cut wrongly'
$live.Spoken.Clear(); $script:Turn = 0
$mixed = ($sentences[0..19] -join ' ')+"`n`nZanzibar is refused.`n`n***`n`nThe end."
Connect-KokorokuLive -Link $link -Live $live -Name 'Stand-in' -About 'Files 1234' -Voices ([ordered]@{af_heart='Heart';test_b='Second'}) -Until {
    $script:Turn++
    if ($script:Turn -eq 1) { $app.Text = $mixed; $app.Screen = 2; $app.Pointer(0,0,100,90,0); $app.Pointer(1,0,100,90,0); $app.Input(3) }
    return $script:Turn -ge 3
}
Assert-That ($live.Voice -ceq 'test_b' -and $link.VoiceNames.Count -eq 2) 'The chosen voice did not reach the generator'
Assert-That ((($live.Spoken | Select-Object -Unique) -join ' ') -ceq (($sentences[0..19] -join ' ')+' The end.')) 'Speech lost or repeated text'
Assert-That ($link.Skipped -eq 5 -and $link.Failure -eq '') "Skipped $($link.Skipped), failure '$($link.Failure)'"
'PASS text of any length is spoken in pieces, a refused piece is passed over, and the chosen voice is used'

# Copied results: asked for by a tap, answered by the host, without the text.
$app.Answer('ready',''); Assert-That ($app.Request() -ceq 'full' -and $app.Request() -ceq 'kept' -and $app.Request() -ceq 'device' -and $app.Request() -ceq "run`nStart-KokorokuLive" -and $app.Request() -ceq '') 'The app did not ask about the device'
$app.Answer('device','Phone: Test 1'); [void](Show-Frame 'results')
function Use-Button([int] $X,[int] $Y) { $app.Pointer(0,0,$X,$Y,0); $app.Pointer(1,0,$X,$Y,0) }
Use-Button 100 460; Assert-That ($app.Request() -ceq 'conditions') 'Copy did not ask for conditions'
$app.Answer('conditions','thermal throttling none')
$report = $app.Request()
if ($ImageDirectory) { [IO.File]::WriteAllText((Join-Path $ImageDirectory 'report.txt'),$report) }
Assert-That ($report.StartsWith("copy`nKokoroku results`n")) 'Nothing was copied'
foreach ($part in 'Phone: Test 1','Now: thermal throttling none','Files 1234','test_b','Speed test','x real time','LevelMs','skipped 5') { Assert-That ($report.Contains($part)) "The results lack '$part'" }
foreach ($word in 'Zanzibar','Sentence','comma','refused') { Assert-That ($report -notmatch $word) "The results contain the spoken word '$word'" }
$app.Answer('copied',''); [void](Show-Frame 'copied'); Assert-That ($app.Notice.StartsWith('Results copied')) 'Copying was not confirmed'
'PASS copied results carry the figures, the device and the voice, and none of the text'

# Text: typed, pasted, opened, and edited with keys.
$app.Input(4); [void](Show-Frame 'text')
Use-Button 400 400; Assert-That ($app.Text -ceq '') 'Clear left text'
Use-Button 100 100; Assert-That ($app.Request() -ceq 'keyboard') 'Tapping the text did not ask for the keyboard'
[void](Show-Frame 'empty')
$app.Answer('compose','hel'); [void](Show-Frame 'composing'); Assert-That ($app.Text -ceq '') 'A suggestion was kept too early'
$app.Answer('compose',''); $app.Answer('insert','Hello '); $app.Answer('erase',''); $app.Answer('insert','!')
Assert-That ($app.Text -ceq 'Hello!') "Typing gave '$($app.Text)'"
Use-Button 60 400; Assert-That ($app.Request() -ceq 'paste') 'Paste did not ask the host'
$app.Answer('insert',"`r`n`tcaf`u{E9} `u{1F600}`0")
Assert-That ($app.Text -ceq "Hello!`n caf`u{E9} `u{1F600}") 'Pasted text was changed wrongly'
[void](Show-Frame 'pasted')
[void]$app.Key(67,0,0); Assert-That ($app.Text -ceq "Hello!`n caf`u{E9} ") 'Backspace split a symbol'
[void](Show-Frame 'pasted2')
[void]$app.Key(19,0,0); [void]$app.Key(122,0,0); [void]$app.Key(112,0,0); Assert-That ($app.Text.StartsWith('ello!')) 'Up, Home or Delete went wrong'
Assert-That (!$app.Key(29,0,0)) 'A letter key was swallowed'
Use-Button 250 400; Assert-That ($app.Request() -ceq 'open') 'Open did not ask the host'
$clock = [Diagnostics.Stopwatch]::StartNew(); $app.Answer('document',('Many words of text. '*52000)); [void](Show-Frame 'document'); $first = $clock.ElapsedMilliseconds
$clock.Restart(); [void](Show-Frame 'document'); $next = $clock.ElapsedMilliseconds
Assert-That ($app.Text.Length -eq 1040000 -and $app.Lines.Count -gt 20000) "The file did not arrive whole: $($app.Lines.Count) lines"
$app.Pointer(0,0,100,300,0); $app.Pointer(2,0,100,70,0); $app.Pointer(1,0,100,70,0)
Assert-That ($app.FirstLine -eq 10 -and $app.Request() -ceq '') 'Dragging did not scroll'
$app.Answer('insert',('x'*20000)); Assert-That ($app.Text.Length -eq 1040000 -and $app.Notice.Length) 'Text past the limit was taken'
$app.Text = 'w'*500; $app.Caret = 500; $app.Changed = $true; [void](Show-Frame 'unbroken')
Assert-That ($app.Lines.Count -gt 1 -and $app.LineEnd($app.Text,0) -eq $app.Lines[1]) 'A long word lost a letter on screen'
Use-Button 400 460; Assert-That ($app.Screen -eq 0 -and $app.Request() -ceq 'hide') 'Done did not close the keyboard'
"PASS typing, pasting and opening text work; a 1 MB file takes $first ms to lay out once and $next ms a frame after"

# The whole screen of a phone, then the same with the keyboard open. The caret
# stays in view, the sound goes on, and both ways out are in the title row.
function Show-Screen([string] $Name,[int] $Width,[int] $Height) {
    $screen = [int[]]::new($Width*$Height); [void]$app.Frame($screen,$Width,$Height,0.016)
    if ($ImageDirectory) { $bytes = [byte[]]::new($screen.Length*4); [Buffer]::BlockCopy($screen,0,$bytes,0,$bytes.Length); [IO.File]::WriteAllBytes((Join-Path $ImageDirectory "$Name-${Width}x$Height.bgra"),$bytes) }
    return ,$screen
}
$link.Attach('Test tone'); $app.Text = (($sentences[0..40]) -join ' '); [void]$link.Say('Speaking while the screens change'); $request = $link.Take(0)
$app.Input(4); [void](Show-Screen 'editor' 512 1080); $rows = $app.TextRows(); $app.FirstLine = 0
[void](Show-Screen 'keyboard' 512 640); $line = $app.LineOf($app.Caret)
Assert-That ($rows -eq 36 -and $app.TextRows() -eq 17 -and $line -lt $app.FirstLine+17) 'The caret is hidden behind the keyboard'
Assert-That ($app.Key(4,0,0) -and $app.Screen -eq 1 -and $app.Key(4,1,0) -and $app.Screen -eq 0 -and !$app.Key(4,0,0)) 'Back did not leave the text, then the app'
[void]$app.Request(); [void](Show-Screen 'main' 512 1080)
Use-Button 340 25; Assert-That ($app.Request() -ceq 'settings') 'Settings did not open'
Use-Button 440 25; Assert-That ($app.Request() -ceq 'workspace') 'Workspace did not open'
Assert-That ($link.IsWanted($request.Id)) 'Looking at the workspace stopped the speech'
Use-Button 100 800; Assert-That ($app.Screen -eq 1) 'Tapping the text did not open it'
$app.Leave(0); [void]$app.Request(); Use-Button 60 968; Assert-That (!$link.Active) 'Stop is not where it is drawn'
$wide = Show-Screen 'wide' 1138 512; Assert-That ($wide[400*1138+1000] -ne $wide[0]) 'The buttons do not reach across a wide screen'
[void](Show-Frame 'small')
'PASS the app fills tall, wide and keyboard-shortened screens, and Settings, Workspace and Back lead out'

# Saving. A real file handle, as Android gives one. The file must hold exactly
# the samples that arrived, also when stopped, and an unwritable one must fail.
$folder = [IO.Directory]::CreateTempSubdirectory('kokoroku-save-')
function Open-Save([string] $Name,[IO.FileAccess] $Access='ReadWrite') {
    # The app owns and closes the handle, so it gets one this script lets go of.
    $handle = [IO.File]::OpenHandle((Join-Path $folder.FullName $Name),'OpenOrCreate',$Access,'ReadWrite')
    $number = [int]$handle.DangerousGetHandle(); $handle.SetHandleAsInvalid()
    $app.Answer('file',"$number")
}
function Read-Save([string] $Name) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $folder.FullName $Name)); $text = [Text.Encoding]::ASCII
    Assert-That ($text.GetString($bytes,0,4) -ceq 'RIFF' -and $text.GetString($bytes,8,8) -ceq 'WAVEfmt ' -and [BitConverter]::ToInt32($bytes,24) -eq 24000 -and [BitConverter]::ToInt32($bytes,28) -eq 48000) 'Not a 24 kHz mono WAV file'
    Assert-That ([BitConverter]::ToInt32($bytes,4) -eq $bytes.Length-8 -and [BitConverter]::ToInt32($bytes,40) -eq $bytes.Length-44) 'The WAV sizes are wrong'
    return ,[byte[]]$bytes[44..($bytes.Length-1)]
}
try {
    $app.Text = "Don't stop: the `u{201C}rain/harbor`u{201D} had stopped by the time we reached it."
    Use-Button 400 460; $want = $app.Request()
    Assert-That ($want -ceq "create`nDont stop the rain harbor had stopped - Second.wav") "Asked for $want"
    Assert-That (!$link.Active) 'Saving started before a place was picked'
    $app.Text = 'Changed meanwhile'; Open-Save 'all.wav'; $request = $link.Take(0)
    Assert-That ($request.Filed -and $request.Silent -and $request.Text.StartsWith("Don't stop")) 'The wrong text was saved'
    $sound = [byte[]]::new(300000); [Random]::new(7).NextBytes($sound); for ($i=0; $i -lt $sound.Length; $i+=2) { if ([BitConverter]::ToInt16($sound,$i) -eq -32768) { $sound[$i] = 1 } }
    $sent = 0; foreach ($count in 1,7,33000,60000,56992) { Assert-That ($link.OfferPcm16($request.Id,$sound,$sent,$count,0) -eq $count) 'A piece was refused'; $sent += $count }
    $link.Finish($request.Id); [void](Show-Screen 'saved' 512 1080)
    Assert-That (!$link.Active -and $null -eq $link.File -and [Linq.Enumerable]::SequenceEqual([byte[]](Read-Save 'all.wav'),$sound)) 'The file differs from the speech'
    $app.Input(7); [void]$app.Request(); Open-Save 'part.wav'; $request = $link.Take(0); [void]$link.OfferPcm16($request.Id,$sound,0,5000,0); $link.Stop()
    Assert-That ((Read-Save 'part.wav').Length -eq 10000) 'A stopped save lost its samples'
    $app.Input(7); [void]$app.Request(); $app.Text = ''; $app.Saving = ''; Open-Save 'none.wav'; Assert-That (!$link.Active) 'Nothing was saved as something'
    $app.Text = 'Again'; $app.Input(7); [void]$app.Request()
    if ($IsLinux) {
        Assert-That (!$link.Save('Again',[IO.FileStream]::new('/dev/full','Open','ReadWrite')) -and !$link.Active -and $link.Failure.StartsWith('Could not write the file')) 'A full disk went unnoticed at the start'
    }
    $lost = [IO.FileStream]::new((Join-Path $folder.FullName 'lost.wav'),'Create'); Assert-That ($link.Save('Again',$lost)) 'Saving did not start'
    $lost.SafeFileHandle.Dispose()
    $request = $link.Take(0); $took = $link.OfferPcm16($request.Id,$sound,0,40000,0)
    Assert-That ($took -eq -1 -and !$link.Active -and $link.Failure.StartsWith('Could not write the file')) "A file lost part way went unnoticed: $took '$($link.Failure)'"
    # The size limit, without writing 4 GB: the counter is set near it.
    [void]$link.Save('Long',[IO.FileStream]::new((Join-Path $folder.FullName 'long.wav'),'Create')); $request = $link.Take(0); $link.Headed = $link.Released = $link.Written = 2147483600
    Assert-That ($link.OfferPcm16($request.Id,$sound,0,1000,0) -eq -1 -and $link.Failure -match '24 hours') 'The WAV limit was passed'
    # Cost at speed: 400 s of speech.
    [void]$link.Save('Fast',[IO.FileStream]::new((Join-Path $folder.FullName 'fast.wav'),'Create')); $request = $link.Take(0); $block = [float[]]::new(24000)
    $clock = [Diagnostics.Stopwatch]::StartNew(); foreach ($i in 1..400) { [void]$link.Offer($request.Id,$block,0,24000,0) }; $link.Finish($request.Id); $filed = $clock.Elapsed.TotalMilliseconds
    [void]$link.Test('Fast'); $request = $link.Take(0); $clock.Restart(); foreach ($i in 1..400) { [void]$link.Offer($request.Id,$block,0,24000,0) }; $link.Finish($request.Id)
    $extra = $filed-$clock.Elapsed.TotalMilliseconds
}
finally { $folder.Delete($true); [void](Show-Screen 'last' 512 512) }
"PASS saved WAV files hold exactly the speech, whole or stopped; a full disk and the size limit are reported; writing costs $([Math]::Round($extra/400,2)) ms per second of speech"

# The text outlives the app: kept when it leaves the front, asked for at a start.
while ($app.Request()) { }
$app.Input(4); $app.Text = 'Kept words'; $app.Caret = 4; $app.Answer('compose',' my'); $app.Answer('pause','')
Assert-That ($app.Request() -ceq "keep`nKept my words" -and $app.Request() -ceq '') 'The text was not kept'
$app.Answer('compose',''); $app.Answer('pause',''); Assert-That ($app.Request() -ceq "keep`nKept words") 'A change was not kept'
$app.Answer('pause',''); Assert-That ($app.Request() -ceq '') 'The same text was kept twice'
$again = [Activator]::CreateInstance($app.GetType()); $sample = $again.Text; $again.Answer('kept',''); $again.Answer('pause','')
Assert-That ($again.Text -ceq $sample -and $again.Request() -ceq '') 'The sample text was kept as the person''s'
$again.Answer('kept','Kept words'); [void]$again.Frame($pixels,512,512,0.016); Assert-That ($again.Text -ceq 'Kept words' -and $again.Screen -eq 0) 'The kept text did not come back'
$app.Leave(0); while ($app.Request()) { }
"PASS typed text is kept when the app leaves the front and comes back at the next start"

# Voices are whatever the generator supplies.
$link.SetVoices([string[]]@(1..9 | ForEach-Object { "v$_" }),[string[]]@(1..9 | ForEach-Object { "Voice $_" }))
$app.Input(5); $app.Pointer(0,0,100,300,0); $app.Pointer(2,0,100,40,0); $app.Pointer(1,0,100,40,0); [void](Show-Frame 'voices')
Use-Button 100 290; Assert-That ($app.Screen -eq 0 -and $link.VoiceIds[$link.Chosen] -ceq 'v9') 'The last voice could not be chosen'
$link.SetVoices([string[]]@('new','v9'),[string[]]@('New','Voice 9')); Assert-That ($link.Chosen -eq 1) 'The chosen voice was lost'
'PASS any number of voices can be listed, and the choice survives a new list'

$app.Text = 'A short text.'
$link.Attach('Test tone')
$link.Fail(0,'ignored'); Assert-That ($link.Failure -eq '') 'A stale failure was shown'
[void]$link.Say('x'); $request = $link.Take(0); $link.Fail($request.Id,'The DSP refused the program')
[void](Show-Frame 'failed')
Assert-That (!$link.Active) 'A failed request stayed open'
'PASS failures end the request and are shown'

# What Android's speech service asks for, from its own thread, with no screen.
$surface = $app.GetType()
$link.SetVoices([string[]]@('af_heart','bf_emma'),[string[]]@('Heart','Emma'))
$link.Stop(); while ($link.Take(0)) { }
# Speaks samples for another app. $Take is Android's buffer in bytes.
function Invoke-Service([float[]] $Samples,[int] $Rate=100,[int] $Pitch=100,[int] $Take=8192,[string] $Voice='') {
    $id = $surface::SpeechBegin('Private words',$Voice,$Rate,$Pitch)
    $script:asked = $link.Take(0)
    Assert-That ($id -gt 0 -and $asked.Id -eq $id -and $asked.Service) 'The request did not reach the generator'
    $all = [IO.MemoryStream]::new(); $bytes = [byte[]]::new($Take); $sent = 0
    while ($true) {
        if ($sent -lt $Samples.Length) {
            $sent += $link.Offer($id,$Samples,$sent,[Math]::Min(7001,$Samples.Length-$sent),0)
            if ($sent -eq $Samples.Length) { $link.Finish($id) }
        }
        $count = $surface::SpeechRead($id,$bytes)
        if ($count -lt 0) { break }
        $all.Write($bytes,0,$count)
    }
    Assert-That ($count -eq -1 -and !$link.Active) "The speech ended with $count"
    $heard = [int16[]]::new($all.Length/2); [Buffer]::BlockCopy($all.ToArray(),0,$heard,0,$all.Length)
    return ,$heard
}
# The strongest tone between 100 and 1200 Hz, away from both ends.
function Get-Tone([int16[]] $Heard) {
    $best = 0; $top = 0.0; $from = 2400; $count = [Math]::Min(4800,$Heard.Length-4800)
    foreach ($hz in 100..1200) {
        if ($hz % 5) { continue }
        $a = $b = 0.0; $turn = 2*[Math]::PI*$hz/24000
        for ($i=0; $i -lt $count; $i+=4) { $a += $Heard[$from+$i]*[Math]::Cos($turn*$i); $b += $Heard[$from+$i]*[Math]::Sin($turn*$i) }
        if ($a*$a+$b*$b -gt $top) { $top = $a*$a+$b*$b; $best = $hz }
    }
    return $best
}
$tone = New-Tone 60000
$plain = Invoke-Service $tone
$expected = [int16[]]@($tone | ForEach-Object { [Math]::Round([double]$_*32767) })
Assert-That ([Linq.Enumerable]::SequenceEqual($plain,$expected)) 'Speech for another app is not the generator''s, sample for sample'
Assert-That ($app.ReadAudioPcm16($buffer,2048) -eq 0) 'The app also played it'
foreach ($case in @(200,100,440),@(50,100,440),@(100,150,660),@(100,50,220),@(130,80,350),@(150,150,660)) {
    $heard = Invoke-Service $tone $case[0] $case[1] 3000
    $wanted = 60000*100/$case[0]; $pitch = Get-Tone $heard
    Assert-That ([Math]::Abs($heard.Length-$wanted) -le 2) "Speed $($case[0]) and pitch $($case[1]) gave $($heard.Length) samples, not $wanted"
    Assert-That ([Math]::Abs($pitch-$case[2]) -le 5) "Speed $($case[0]) and pitch $($case[1]) sounded at $pitch Hz, not $($case[2])"
    # A steady tone stays one: no holes or clicks where the pieces join.
    $loud = [double[]]@(for ($at=1200; $at+480 -lt $heard.Length-1200; $at+=480) { $sum = 0.0; for ($i=0; $i -lt 480; $i++) { $sum += [double]$heard[$at+$i]*$heard[$at+$i] }; [Math]::Sqrt($sum/480) })
    $spread = $loud | Measure-Object -Minimum -Maximum
    Assert-That ($spread.Minimum -gt 0.9*$spread.Maximum) "Speed $($case[0]) and pitch $($case[1]) made the tone waver: $($spread.Minimum) to $($spread.Maximum)"
}
'PASS another app gets the generator''s samples exactly, and speed and pitch each change only what they name'

[void](Invoke-Service $tone 100 100 8192 'bf_emma'); Assert-That ($asked.Voice -ceq 'bf_emma') 'The other app''s voice was not used'
[void](Invoke-Service $tone 100 100 8192 'nobody'); Assert-That ($asked.Voice -ceq $surface::SpeechVoice()) 'An unknown voice did not fall back to the chosen one'
Assert-That (($surface::SpeechVoices() -join ',') -ceq 'af_heart,bf_emma' -and $surface::SpeechLocale('bf_emma') -ceq 'en-GB' -and $surface::SpeechLocale('af_heart') -ceq 'en-US') 'The voices were listed wrong'
$bytes = [byte[]]::new(8192)
$id = $surface::SpeechBegin('Private words','',100,100); $request = $link.Take(0)
[void]$link.Offer($id,$tone,0,5000,0); Assert-That ($surface::SpeechRead($id,$bytes) -eq 8192) 'The first samples did not come'
[void](Show-Frame 'service'); Assert-That ($app.ReadAudioPcm16($buffer,2048) -eq 0) 'The app played what another app asked for'
[void]$link.Say('The app is next.'); Assert-That ($surface::SpeechRead($id,$bytes) -eq -2 -and !$link.IsWanted($id)) 'Two requests spoke at once'
$surface::SpeechEnd($id); Assert-That $link.Active 'Ending an old request stopped the new one'
$id = $surface::SpeechBegin('Private words','',100,100); [void]$link.Take(0); $surface::SpeechEnd($id)
Assert-That (!$link.IsWanted($id) -and $surface::SpeechRead($id,$bytes) -eq -2) 'Another app could not stop'
$id = $surface::SpeechBegin('Private words','',100,100); [void]$link.Take(0); $link.Fail($id,'No sound for Private words')
Assert-That ($link.Failure -cnotmatch 'Private' -and $surface::SpeechRead($id,$bytes) -eq -2) 'Another app''s words were shown'
[void]$link.Say('x'); Assert-That (($link.Results -join "`n") -cmatch 'another app' -and ($link.Results -join "`n") -cnotmatch 'Private') 'Another app''s words were kept'
$link.Stop(); $link.Detach(); Assert-That ($surface::SpeechBegin('Private words','',100,100) -eq 0) 'Speech began without a generator'
'PASS one request at a time, the newest first; another app''s words are never shown or kept'

# One opens the generator. The choice is there at the next start, before it is open.
Assert-That ($link.Claim() -and !$link.Claim()) 'Two could open the generator'
$app.Answer('ready',''); Assert-That ((@(while ($want = $app.Request()) { $want }) -join ',') -cnotmatch 'run') 'The app opened a second generator'
$link.Release(); Assert-That ($app.Request() -ceq "run`nStart-KokorokuLive") 'The app did not open the generator'
$folder = [IO.Directory]::CreateTempSubdirectory('subsystem-voices-'); $kept = Join-Path $folder.FullName 'voices.txt'
try {
    $link.Recall($kept); $link.Choose(1)
    $next = [Activator]::CreateInstance($linkType); $next.Recall($kept)
    Assert-That (($next.VoiceIds -join ',') -ceq 'af_heart,bf_emma' -and ($next.VoiceNames -join ',') -ceq 'Heart,Emma' -and $next.Chosen -eq 1) 'The choice was lost'
    foreach ($bad in '','one line',"x`ny",'a',"a`n`tb") {
        [IO.File]::WriteAllText($kept,$bad); $next = [Activator]::CreateInstance($linkType); $next.Recall($kept)
        Assert-That (($next.VoiceIds -join ',') -ceq 'af_heart') 'A broken file was believed'
    }
}
finally { $folder.Delete($true) }
'PASS only one generator is opened, and the chosen voice is kept between starts'
