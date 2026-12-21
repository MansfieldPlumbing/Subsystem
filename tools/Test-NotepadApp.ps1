#requires -Version 7.7
param([Parameter(Mandatory)][string]$AppPath)
$ErrorActionPreference='Stop'
$dir=[IO.Directory]::CreateTempSubdirectory('notepad-tests-')
$old=$env:PWSH_USER_SCRIPTS
$env:PWSH_USER_SCRIPTS=$dir.FullName
function Show-SoftKeyboard {}
function Add-CanvasRect($canvas,$left,$top,$right,$bottom,$color) {
    if ($color -eq 0xff264f78) { $script:selectionWidth=$right-$left }
}
function Add-CanvasRoundRect {}
function Add-CanvasText($c,$text,$x,$y,$size,$color) { $colors.Add($color) }
function Measure-CanvasText($text,$size) {
    if ($text -ceq 'M') { return $size*0.9 }
    return $text.Length*$size*0.6
}
$colors=[Collections.Generic.List[int]]::new()
try {
    $app=& $AppPath
    $s=$app.State
    if ((& $app.Caption $s) -cne 'Untitled') { throw 'Initial PowerPad caption' }
    function Draw-Note { & $app.Draw $s 1 1080 2100 }
    function Type-Note($text) {
        foreach ($ch in $text.ToCharArray()) {
            $key=if ($ch -eq "`n") {66} else {0}
            $null=& $app.Input $s @{Type='key';KeyCode=$key;Unicode=[int]$ch} 0 0
            if ($s.Message) {throw $s.Message}
        }
    }
    Draw-Note
    Type-Note ('$name = "Hello"'+"`n"+'# PowerPad')
    Draw-Note
    if ($s.Doc.LineCount() -ne 2 -or $colors -notcontains 0xff9cdcfe -or $colors -notcontains 0xff6a9955) {throw 'Lexer or line index'}
    if ((& $app.Caption $s) -cne '$name = "Hello"') { throw 'Typed PowerPad caption' }
    & $s.Action $s 'Select all'
    & $s.Action $s Replace 'replaced'
    & $s.Action $s Undo
    & $s.Action $s Save 'example.ps1'
    if ((& $app.Caption $s) -cne 'example.ps1') { throw 'Saved PowerPad caption' }
    & $s.Action $s New
    & $s.Action $s Open 'example.ps1'
    if ($s.Doc.GetText(0,5) -cne '$name' -or $s.Doc.Modified()) {throw 'File round trip'}
    foreach ($i in 0,1,2) {
        $null=& $app.Input $s @{Action=0;Pointers=1} (($i*1.47+0.2)*$s.Unit) 10
        Draw-Note
        if (!$s.Options.Count) { throw 'Missing menu' }
    }
    'PASS Notepad typing, PowerPad lexer, undo, save, new, reopen and File/Edit/View'
    & $s.Action $s 'Save as script…'
    & $s.Action $s Save 'Hello'
    $path=Join-Path $dir.FullName Apps/Hello.ps1
    if (!$s.IsScript -or [IO.File]::ReadAllText($path) -cne $s.Original) { throw 'Apps save' }
    & $s.Action $s New
    & $s.Action $s 'Open script…'
    if ($s.Files.Count -ne 1 -or $s.Files[0] -cne 'Hello.ps1') { throw 'Apps list' }
    & $s.Action $s Open $s.Files[0]
    if (!$s.IsScript -or $s.Doc.GetText(0,5) -cne '$name') { throw 'Apps open' }
    & $s.Action $s 'Save as script…'
    & $s.Action $s Save 'Hello'
    if ($s.Message -notlike 'Name in use*') { throw 'Overwrote existing script' }
    'PASS Notepad Apps publish, discover, reopen and refuse overwrite'
    & $s.Action $s New
    Draw-Note
    Type-Note 'aXpha ALPHA'
    $s.Anchor=1;$s.Pos=2
    & $s.Action $s Replace 'l'
    $s.Anchor=0;$s.Pos=0
    & $s.Action $s 'Find…'
    Type-Note 'alpha'
    $null=& $app.Input $s @{Type='key';KeyCode=66;Unicode=0} 0 0
    if ($s.Anchor -ne 0 -or $s.Pos -ne 5 -or $s.Doc.GetText($s.Anchor,5) -cne 'alpha') { throw 'Find across original and added pieces' }
    Draw-Note
    $expectedWidth=Measure-CanvasText 'alpha' -Size ([float]($s.Unit*0.335*$s.Zoom/100))
    if ([Math]::Abs($script:selectionWidth-$expectedWidth) -gt 0.01) { throw 'Selection extent disagrees with text advances' }
    & $s.Action $s Find 'alpha'
    if ($s.Anchor -ne 6 -or $s.Pos -ne 11) { throw 'Case-insensitive next match' }
    & $s.Action $s Find 'alpha'
    if ($s.Anchor -ne 0 -or $s.Pos -ne 5) { throw 'Wrap search' }
    & $s.Action $s Find 'absent'
    if ($s.Anchor -ne 0 -or $s.Pos -ne 5 -or $s.Message -ne 'No match') { throw 'Missing match changed selection' }
    "PASS Notepad original PowerPadDocument.FindLiteral, piece-spanning match, case, next, wrap and missing match"
}
finally { $env:PWSH_USER_SCRIPTS=$old;$dir.Delete($true) }
