# Exercise what a packaged app can ask of its tab, with stand-ins for Android.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/ConsoleSession.psm1"
$global:log=[Collections.Generic.List[string]]::new()
$global:wants=[Collections.Generic.Queue[string]]::new()
function global:Move-CanvasOrigin {}
function global:Add-CanvasPixels($Canvas,$Buffer,$Pixels,$Side,$Scale,$Height) { $global:shown="$Side x $Height at $Scale" }
function global:Switch-ConsoleTab($Action) { $global:log.Add("tab $Action") }
function global:Show-WorkspaceTabs { $global:log.Add('tabs') }
function global:Write-AndroidLog {}
function global:Remove-CanvasPixels {}
function global:Request-WindowDraw { $global:log.Add('draw') }
function global:Show-WorkspaceKeyboard { $global:log.Add('keyboard') }
function global:Hide-WorkspaceKeyboard { $global:log.Add('hide') }
function global:Get-AndroidClipboard { "pasted`ntext" }
function global:Set-AndroidClipboard { param($Text) $global:log.Add("clipboard=$Text") }
function global:Get-AndroidDeviceSummary { 'Phone: Test' }
function global:Get-AndroidConditionSummary { throw 'no sensor' }
function global:Open-AndroidTextDocument { param($OnComplete) $global:picked=$OnComplete }
function global:New-AndroidDocument { param($Name,$OnComplete) $global:named=$Name; $global:picked=$OnComplete }
function Assert-Log([string] $Expected) {
    $actual=$global:log -join '|'
    if ($actual -cne $Expected) { throw "Expected $Expected, got $actual" }
    $global:log.Clear()
}
$tabs=New-ConsoleTabs
$type=$tabs.GetType().Assembly.GetType('SurfaceSession',$true)
$session=[Activator]::CreateInstance($type)
$session.Labels=[Func[string[]]] { , [string[]]@('Request test') }
$session.Frame=[Func[int[],int,int,double,bool]] { param($pixels,$w,$h,$seconds) return $false }
$session.Pointer=[Action[int,int,double,double,long]] { param($phase,$id,$x,$y,$time) }
$session.Key=[Func[int,int,int,bool]] { param($code,$action,$meta) return $code -eq 66 }
$session.Request=[Func[string]] { if ($global:wants.Count) { $global:wants.Dequeue() } else { '' } }
$session.Answer=[Action[string,string]] { param($kind,$text) $global:log.Add("$kind=$text") }
$tabs.Surface=$session
Open-SurfaceTab $tabs
$app=$tabs.Active.App
Assert-Log 'ready='
foreach ($want in 'keyboard','hide','paste',"copy`nline 1`nline 2",'conditions','launch missiles') { $global:wants.Enqueue($want) }
& $app.Draw $app.State 0 512 512
Assert-Log "keyboard|hide|insert=pasted`ntext|clipboard=line 1`nline 2|copied=|failed=no sensor|failed=This host does not know 'launch missiles'."
$global:wants.Enqueue('device'); & $app.Draw $app.State 0 512 512
if ($global:log[0] -notmatch '^device=App build: [0-9a-f-]{36}\nPhone: Test$') { throw "Device facts: $($global:log[0])" }
$global:log.Clear()
$global:wants.Enqueue('open'); & $app.Draw $app.State 0 512 512
& $global:picked 'document' 'from a file'
Assert-Log 'document=from a file|draw'
$global:wants.Enqueue("create`nMy words - Heart.wav"); & $app.Draw $app.State 0 512 512
if ($global:named -cne 'My words - Heart.wav') { throw "Named $global:named" }
& $global:picked 'file' '42'
Assert-Log 'file=42|draw'
# One text is kept between starts, next to the files Android backs up, not among them.
$home_=$env:HOME; $folder=[IO.Directory]::CreateTempSubdirectory('surface-text-')
try {
    $env:HOME="$folder/files/home"
    foreach ($want in 'kept',"keep`ntwo`nlines \u{e9}",'kept',"keep`n",'kept') { $global:wants.Enqueue($want) }
    & $app.Draw $app.State 0 512 512; Assert-Log "kept=|kept=two`nlines \u{e9}|kept="
    if (@([IO.Directory]::GetFiles($folder,'*','AllDirectories')) -join ',' -cne "$folder/no_backup/Requesttest.txt") { throw 'The text is in the wrong place' }
}
finally { $env:HOME=$home_; $folder.Delete($true) }
foreach ($i in 1..20) { $global:wants.Enqueue('hide') }
& $app.Draw $app.State 0 512 512
if ($global:log.Count -gt 8) { throw 'One draw served requests without end' }
$global:wants.Clear(); $global:log.Clear()
# Only an app that asks gets the whole tab. It goes back to a square otherwise.
if ($global:shown -cne '512 x 512 at 1') { throw "A plain app was drawn $global:shown" }
foreach ($want in 'full','settings','workspace') { $global:wants.Enqueue($want) }
& $app.Draw $app.State 0 1440 3040; Assert-Log 'draw|tab 4|tabs'
& $app.Draw $app.State 0 1440 3040; if ($global:shown -cne '512 x 1080 at 2.8125') { throw "Full screen was drawn $global:shown" }
& $app.Draw $app.State 0 1440 1900; if ($global:shown -cne '512 x 675 at 2.8125') { throw "Above a keyboard it was drawn $global:shown" }
& $app.Draw $app.State 0 3040 400; if ($global:shown -cne '2048 x 512 at 0.78125' -or $app.State.Left -ne 720) { throw "A long strip was drawn $global:shown at $($app.State.Left)" }
# Behind another tab the sound goes on until the app says it has finished.
$global:reads=0; $global:left=40; $global:closed=0
function global:New-AudioOutput { $o=[pscustomobject]@{Rate=44100;Channels=2;Format=1}; $o | Add-Member ScriptMethod Write { param($b,$at,$n) $n } ; $o | Add-Member ScriptMethod Dispose { $global:closed++ }; foreach ($n in 'FramesWritten','FramesRead','XRunCount') { $o | Add-Member ScriptMethod $n { 0 } }; $o }
$session.ReadAudioPcm16=[Func[int16[],int,int]] { param($pcm,$max) $global:reads++; 100 }
$session.Frame=[Func[int[],int,int,double,bool]] { param($pixels,$w,$h,$seconds) return $global:reads -lt $global:left }
& $app.Draw $app.State 0 1440 3040
$turns=0; while (Update-BackgroundSurface $app.State) { if (++$turns -gt 100) { throw 'Background sound never ended' } }
if ($global:reads -lt 40 -or $global:reads -gt 56 -or $global:closed -ne 1) { throw "Background sound: $global:reads reads, $global:closed closed" }
$session.ReadAudioPcm16=$null; $global:log.Clear()
# Keys the app leaves alone arrive as text, once, and never for shortcuts.
$key={ param($code,$action,$unicode,$meta) & $app.Input $app.State ([pscustomobject]@{Type='key';KeyCode=$code;Action=$action;Unicode=$unicode;MetaState=$meta}) }
$results=@((& $key 29 0 97 0),(& $key 29 1 97 0),(& $key 66 0 10 0),(& $key 29 0 97 0x1000),(& $key 0 0 0x1F600 0))
if (($results -join ',') -cne 'True,False,True,False,True') { throw "Keys used: $($results -join ',')" }
Assert-Log "insert=a|insert=`u{1F600}"
# An app without the pair of members is left alone.
$session.Request=$null; $session.Answer=$null
& $app.Draw $app.State 0 512 512
if (& $key 29 0 97 0) { throw 'A key was taken for an app that does not take text' }
Assert-Log ''
'PASS keyboard, clipboard, document, device and typed text reach the app; failures and unknown requests are answered'

# Text files in the usual encodings.
$ast=[Management.Automation.Language.Parser]::ParseFile((Resolve-Path "$PSScriptRoot/../modules/AndroidCanvas.psm1").ProviderPath,[ref]$null,[ref]$null)
. ([scriptblock]::Create($ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'ConvertFrom-TextBytes' },$true).Extent.Text))
$text="Caf`u{E9} `u{201C}yes`u{201D}`r`n"
foreach ($encoding in [Text.UTF8Encoding]::new($false),[Text.UTF8Encoding]::new($true),[Text.Encoding]::Unicode,[Text.Encoding]::BigEndianUnicode) {
    if ((ConvertFrom-TextBytes ([byte[]]($encoding.GetPreamble()+$encoding.GetBytes($text)))) -cne $text) { throw "Wrong text from $($encoding.WebName)" }
}
if ((ConvertFrom-TextBytes ([byte[]]@(67,97,102,0xe9))) -cne "Caf`u{E9}" -or (ConvertFrom-TextBytes ([byte[]]@())) -cne '') { throw 'Wrong text from Latin-1 or an empty file' }
'PASS text files in UTF-8, UTF-16 and Latin-1 are read correctly'
