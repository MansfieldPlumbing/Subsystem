# Notepad.canvas.ps1. Adapted from Scott Mansfield's Notepad.ps1 menu,
# status and viewport semantics. PowerPad supplies the compiled text engine.
$image=[Reflection.Assembly]::Load([Convert]::FromBase64String('@IMAGE@'))
$type=$image.GetType('PowerPadDocument',$true)
$lexer=$image.GetType('PowerPadPowerShellLexer',$true)
$tabType=$image.GetType('PowerPadTab',$true)
$syntaxType=$image.GetType('PowerPadSyntaxColors',$true)
$folder=[IO.Directory]::CreateDirectory([IO.Path]::Combine($env:PWSH_USER_SCRIPTS,'Notes'))
$apps=[IO.Directory]::CreateDirectory([IO.Path]::Combine($env:PWSH_USER_SCRIPTS,'Apps'))
if ($folder.LinkTarget -or $apps.LinkTarget) { throw 'Linked app folder' }
$s=@{
    Apps=$apps;IsScript=$false;OpenScript=$false;SaveScript=$false
    Type=$type; Lexer=$lexer; SyntaxType=$syntaxType; Doc=$type::new(''); Folder=$folder; Tab=$tabType::new()
    Tokens=[Activator]::CreateInstance($lexer.GetMethod('Scan').GetParameters()[2].ParameterType)
    Palette=[int[]]@(0x6a9955,0x569cd6,0xce9178,0xb5cea8,0x9cdcfe,0xc586c0,0x4ec9b0)
    Menus=@('File','Edit','View'); Items=@{
        File=@('New','Open…','Save','Save as…','Open script…','Save as script…')
        Edit=@('Undo','Redo','Cut','Copy','Paste','Select all','Find…')
        View=@('Zoom in','Zoom out','Reset zoom','Line numbers','Status bar','PowerShell colors')
    }
    Menu='';Name='';Zoom=100;Numbers=$true;Status=$true;Syntax=$true;First=0;Left=0;Pos=0;Anchor=0
    Reveal=$true;Message='';Animating=$false;Cache=@{};Page=0;Draft='';FindQuery=''
}
# Notepad's settings contract. The shell reads it from this script without running it, and calls it with the
# saved values when they change.
function Settings {
    <#
    .SYNOPSIS
    Notepad
    .DESCRIPTION
    Plain text and scripts in a tab.
    .PARAMETER Zoom
    Text size, in percent.
    .PARAMETER LineNumbers
    Number each line in the margin.
    .PARAMETER StatusBar
    Show the line, column and zoom under the text.
    .PARAMETER PowerShellColors
    Color PowerShell scripts by token.
    #>
    param(
        [ComponentModel.Category('View')][ValidateRange(60, 220)][int] $Zoom = 100,
        [ComponentModel.Category('View')][bool] $LineNumbers = $true,
        [ComponentModel.Category('View')][bool] $StatusBar = $true,
        [ComponentModel.Category('View')][bool] $PowerShellColors = $true
    )
    $s.Zoom=$Zoom;$s.Numbers=$LineNumbers;$s.Status=$StatusBar;$s.Syntax=$PowerShellColors;$s.Reveal=$true
}
$s.Doc.Title='Untitled'
$s.Tab.Document=$s.Doc
$s.Load={
    param($s,$name,[bool]$scriptFile=$false)
    $text=''
    if ($name) {
        $parent=if ($scriptFile) { $s.Apps } else { $s.Folder }
        $file=[IO.FileInfo]::new([IO.Path]::Combine($parent.FullName,$name))
        if (!$file.Exists -or $file.LinkTarget -or $file.Length -gt 1048576) { throw 'File unavailable or larger than 1 MB' }
        $text=[IO.File]::ReadAllText($file.FullName,[Text.UTF8Encoding]::new($false,$true)).Replace("`r`n","`n").Replace("`r","`n")
    }
    $t=$s.Type
    $s.Doc=$t::new($text)
    $s.Doc.Title=if ($name) { $name } else { 'Untitled' }
    if ($name) { $s.Doc.Path=$file.FullName }
    $s.Tab.Document=$s.Doc
    $s.Name=$name
    $s.IsScript=$scriptFile
    $s.SaveScript=$s.OpenScript=$false
    $s.Original=$text
    $s.Pos=$s.Anchor=$s.First=$s.Left=0
    $s.Cache=@{}
    $s.Reveal=$true
    $s.Draft=''
    $s.FindQuery=''
}
$s.Action={
    param($s,$cmd,$value)
    $d=$s.Doc
    $s.Menu=''
    $s.Message=''
    $lo=[Math]::Min([int]$s.Pos,[int]$s.Anchor)
    $len=[Math]::Abs($s.Pos-$s.Anchor)
    switch ($cmd) {
        'New' { & $s.Load $s '';return }
        { $_ -in 'Open…','Open script…' } {
            $s.OpenScript=$cmd -eq 'Open script…'
            $parent=if ($s.OpenScript) { $s.Apps } else { $s.Folder }
            $s.Files=@($parent.EnumerateFiles() | Where-Object {
                !$_.LinkTarget -and !$_.Name.StartsWith('.') -and
                $(if ($s.OpenScript) { $_.Extension -ceq '.ps1' -and !$_.Name.EndsWith('.canvas.ps1') } else { $_.Extension -in '.txt','.ps1' })
            } | Sort-Object LastWriteTimeUtc -Descending | ForEach-Object Name)
            if (!$s.Files.Count) { $s.Message=if ($s.OpenScript) {'No scripts in Apps'} else {'No notes yet'};return }
            $s.Page=0;$s.Menu='Open';return
        }
        'Open' { & $s.Load $s $value $s.OpenScript;return }
        { $_ -in 'Save as…','Save as script…' } {
            $s.SaveScript=$cmd -eq 'Save as script…'
            $s.Menu='Name';$s.Entry='';Show-SoftKeyboard;return
        }
        'Save' {
            if (!$s.Name -and !$value) { & $s.Action $s 'Save as…';return }
            $name=if ($value) { $value } else { $s.Name }
            if ($name -notmatch '^[\p{L}\p{N}_ -][\p{L}\p{N}_ .-]{0,70}$') { $s.Message='Choose a simple file name';return }
            $publish=if ($value) { $s.SaveScript } else { $s.IsScript }
            if ($publish) {
                $name=($name -replace '\.ps1$','')+'.ps1'
                if ($name -match '\.canvas\.ps1$') { $s.Message='Choose a regular script name';return }
            } elseif ($name -notmatch '\.(ps1|txt)$') { $name+='.txt' }
            $parent=if ($publish) { $s.Apps } else { $s.Folder }
            $file=[IO.FileInfo]::new([IO.Path]::Combine($parent.FullName,$name))
            if ($file.LinkTarget -or ($file.Exists -and ($value -or [IO.File]::ReadAllText($file.FullName).Replace("`r`n","`n").Replace("`r","`n") -cne $s.Original))) {
                $s.Message='Name in use or changed. Save as a new name.';return
            }
            $text=$d.GetText(0,$d.Length)
            $temp=$file.FullName+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
            [IO.File]::WriteAllText($temp,$text)
            [IO.File]::Move($temp,$file.FullName,(!$value))
            if ($s.Draft) { [IO.File]::Delete($s.Draft);$s.Draft='' }
            $s.IsScript=$publish;$s.SaveScript=$false
            $s.Original=$text;$s.Name=$name;$d.MarkSaved()
            $d.Title=$name;$d.Path=$file.FullName
            $s.Message=if ($publish) {'Saved in Apps. Open from New tab.'} else {'Saved'}
            return
        }
        'Select all' { $s.Anchor=0;$s.Pos=$d.Length;$s.Reveal=$true;return }
        'Find…' { $s.Menu='Find';$s.Entry=$s.FindQuery;Show-SoftKeyboard;return }
        'Find' {
            # The original PowerPadDocument operation searches across piece boundaries.
            # Notepad keeps the query entry and selection presentation in its own view.
            $from=if ($value -ceq $s.FindQuery) { [Math]::Max($s.Anchor,$s.Pos) } else { $lo }
            $s.FindQuery=[string]$value
            if (!$s.FindQuery) { return }
            $matches=$d.FindLiteral($s.FindQuery,[StringComparison]::OrdinalIgnoreCase)
            if (!$matches.Count) { $s.Message='No match';return }
            $match=$matches[0]
            foreach ($candidate in $matches) {
                if ($candidate.Start -ge $from) { $match=$candidate;break }
            }
            $s.Anchor=$match.Start;$s.Pos=$match.End;$s.Reveal=$true
            return
        }
        'Copy' { if ($len) { Set-AndroidClipboard -Text ($d.GetText($lo,$len)) };return }
        'Cut' { if (!$len) {return};Set-AndroidClipboard -Text ($d.GetText($lo,$len));$value='' }
        'Paste' { $value=Get-AndroidClipboard;if (!$value) {return} }
        'Zoom in' { $s.Zoom=[Math]::Min(220,$s.Zoom+10);$s.Reveal=$true;return }
        'Zoom out' { $s.Zoom=[Math]::Max(60,$s.Zoom-10);$s.Reveal=$true;return }
        'Reset zoom' { $s.Zoom=100;$s.Reveal=$true;return }
        'Line numbers' { $s.Numbers=!$s.Numbers;return }
        'Status bar' { $s.Status=!$s.Status;return }
        'PowerShell colors' { $s.Syntax=!$s.Syntax;return }
        'Undo' { $next=$d.Undo() }
        'Redo' { $next=$d.Redo() }
        'Replace' {}
        default {return}
    }
    if ($cmd -notin 'Undo','Redo') {
        $value=([string]$value).Replace("`r`n","`n").Replace("`r","`n").Replace("`t",'    ')
        if (!$len -and !$value.Length) {return}
        $d.BeginGroup()
        $d.Replace($lo,$len,$value)
        $next=$lo+$value.Length
    }
    if ($next -lt 0) {return}
    $s.Pos=$s.Anchor=$next
    $s.Reveal=$true;$s.Cache=@{}
    # Closing a Canvas tab is immediate. Preserve unsaved work as a separate note.
    if (!$s.Draft) { $s.Draft=[IO.Path]::Combine($s.Folder.FullName,('Draft-'+[guid]::NewGuid().ToString('N').Substring(0,12)+'.txt')) }
    [IO.File]::WriteAllText($s.Draft+'.tmp',$d.GetText(0,$d.Length))
    [IO.File]::Move($s.Draft+'.tmp',$s.Draft,$true)
}
$s.Draw={
    param($s,$canvas,$w,$h)
    $u=[Math]::Min($w/8.6,$h/7.5)
    if ($u -lt 1) {return}
    $s.Unit=$u
    $font=[float]($u*0.335*$s.Zoom/100)
    $cw=Measure-CanvasText 'M' -Size $font
    $lh=$font*1.45
    $s.Cw=$cw;$s.Lh=$lh
    $d=$s.Doc
    $count=$d.LineCount()
    $line=$d.LineOf($s.Pos)
    $col=$s.Pos-$d.LineStart($line)
    $gutter=if ($s.Numbers) { $cw*([string]$count).Length+0.44*$u } else {0}
    $x0=$gutter+0.28*$u;$s.X=$x0
    $s.Y=1.2*$u
    $rows=[Math]::Max(1,[int][Math]::Floor(($h-$s.Y-0.68*$u*[int]$s.Status)/$lh))
    $cols=[Math]::Max(1,[int][Math]::Floor(($w-$x0-0.18*$u)/$cw))
    $s.Rows=$rows
    if ($s.Reveal) {
        $s.First=[Math]::Clamp([int]$s.First,($line-$rows+1),$line)
        $s.Left=[Math]::Clamp([int]$s.Left,($col-$cols+1),$col)
        $s.Reveal=$false
    }
    $s.First=[Math]::Clamp([int]$s.First,0,[Math]::Max(0,$count-$rows))
    $white=0xfff1f1f1;$muted=0xffa6a6a6;$accent=0xff60cdff
    $background=0xff202020;$selection=0xff264f78
    if ($global:Profiles) {
        $profile=$global:Profiles.Default
        $scheme=$global:Profiles.Schemes[(Get-ProfileChoice $global:Profiles $profile Schemes)]
        $s.Palette=[int[]]$global:Profiles.Syntax[(Get-ProfileChoice $global:Profiles $profile Syntax)]
        $white=-16777216 -bor $scheme[0]
        $background=-16777216 -bor $scheme[1]
        $accent=-16777216 -bor $scheme[2]
        $selection=-16777216 -bor $scheme[3]
    }
    Add-CanvasRect $canvas 0 0 $w $h $background
    Add-CanvasRect $canvas 0 0 $w $u 0xff292929
    for ($i=0;$i -lt 3;$i++) {
        $x=$i*1.47*$u
        if ($s.Menu -eq $s.Menus[$i]) { Add-CanvasRoundRect $canvas ($x+4) 5 ($x+1.47*$u-4) ($u-5) (0.1*$u) 0xff424242 }
        Add-CanvasText $canvas $s.Menus[$i] ($x+0.24*$u) (0.61*$u) (0.345*$u) $white
    }
    $title=$s.Tab.Caption()
    if ($d.Modified()) { $title='• '+$title }
    if ($title.Length -gt 19) { $title=$title.Substring(0,18)+'…' }
    Add-CanvasText $canvas $title (4.8*$u) (0.59*$u) (0.275*$u) $muted
    $sel=[Math]::Min($s.Anchor,$s.Pos);$endSel=[Math]::Max($s.Anchor,$s.Pos)
    $lex=$s.Lexer
    $mode=0
    for ($i=0;$i -lt [Math]::Min($count,$s.First+$rows);$i++) {
        if (!$s.Syntax -and $i -lt $s.First) {continue}
        $start=$d.LineStart($i)
        $n=$d.LineEnd($i,$count)-$start
        if ($s.Syntax) {
            if (!$s.Cache.ContainsKey($i)) {
                $s.Tokens.Clear()
                $mode=$lex::Scan($d.GetText($start,$n),$mode,$s.Tokens)
                $s.Cache[$i]=@{Mode=$mode;Tokens=$s.Tokens.ToArray()}
            }
            $mode=$s.Cache[$i].Mode
        }
        if ($i -lt $s.First) {continue}
        $y=$s.Y+($i-$s.First)*$lh
        $baseline=$y+$font
        if ($s.Numbers) { Add-CanvasText $canvas ([string]($i+1)) (0.16*$u) $baseline ($font*0.85) $muted }
        $a=$start+$s.Left
        $length=[Math]::Min($cols,$n-$s.Left)
        $from=[Math]::Max($sel,$a);$until=[Math]::Min($endSel,$a+$length)
        if ($until -gt $from) {
            $left=$x0+(Measure-CanvasText ($d.GetText($a,$from-$a)) -Size $font)
            $right=$x0+(Measure-CanvasText ($d.GetText($a,$until-$a)) -Size $font)
            Add-CanvasRect $canvas $left $y $right ($y+$lh) $selection
        }
        if ($length -gt 0) {
            $at=$a
            if ($s.Syntax) {
                foreach ($span in $s.Cache[$i].Tokens) {
                    $b=[Math]::Max($a,$start+$span.Start)
                    $e=[Math]::Min($a+$length,$start+$span.Start+$span.Length)
                    $syntaxType=$s.SyntaxType
                    $color=-16777216 -bor $s.Palette[$syntaxType::Index($span.Kind)-8]
                    if (!$color -or $e -le $b) {continue}
                    if ($b -gt $at) {
                        $prefix=Measure-CanvasText ($d.GetText($a,$at-$a)) -Size $font
                        Add-CanvasText $canvas ($d.GetText($at,$b-$at)) ($x0+$prefix) $baseline $font $white
                    }
                    $prefix=Measure-CanvasText ($d.GetText($a,$b-$a)) -Size $font
                    Add-CanvasText $canvas ($d.GetText($b,$e-$b)) ($x0+$prefix) $baseline $font $color
                    $at=$e
                }
            }
            if ($at -lt $a+$length) {
                $prefix=Measure-CanvasText ($d.GetText($a,$at-$a)) -Size $font
                Add-CanvasText $canvas ($d.GetText($at,$a+$length-$at)) ($x0+$prefix) $baseline $font $white
            }
        }
        if ($i -eq $line -and $col -ge $s.Left -and $col-$s.Left -le $length) {
            $cx=$x0+(Measure-CanvasText ($d.GetText($a,$col-$s.Left)) -Size $font)
            Add-CanvasRect $canvas $cx $y ($cx+3) ($y+$lh) $accent
        }
    }
    if ($s.Status -or $s.Message) {
        Add-CanvasRect $canvas 0 ($h-0.66*$u) $w $h 0xff292929
        $status=if ($s.Message) {$s.Message} else {"Ln $($line+1), Col $($col+1)    $($d.Length) chars    $($s.Zoom)%    UTF-8"}
        Add-CanvasText $canvas $status (0.2*$u) ($h-0.23*$u) (0.266*$u) $muted
    }
    if (!$s.Menu) {return}
    $s.Mx=[Math]::Max(0,[array]::IndexOf($s.Menus,$s.Menu))*1.47*$u
    $items=$s.Items[$s.Menu]
    if ($s.Menu -eq 'Name') {
        $where=if ($s.SaveScript) {'Apps'} else {'Notes'}
        $items=@("$where / $($s.Entry)│",'Save','Cancel')
    }
    if ($s.Menu -eq 'Find') { $items=@("Find: $($s.Entry)│",'Find','Cancel') }
    if ($s.Menu -eq 'Open') {
        $items=@($s.Files | Select-Object -Skip $s.Page -First 5)
        if ($s.Files.Count -gt 5) { $items+='More…' }
    }
    $s.Options=$items
    $s.MenuRow=[Math]::Min($u,($h-$u)/($items.Count+0.08))
    Add-CanvasRoundRect $canvas $s.Mx $u ($s.Mx+5.6*$u) ($u+(0.08+$items.Count)*$s.MenuRow) (0.12*$u) 0xff383838
    for ($i=0;$i -lt $items.Count;$i++) {
        $label=$items[$i]
        if ($label.Length -gt 26) { $label=$label.Substring(0,25)+'…' }
        Add-CanvasText $canvas $label ($s.Mx+0.24*$u) ($u+(0.64+$i)*$s.MenuRow) (0.31*$s.MenuRow) $white
    }
}
$s.Input={
    param($s,$e,$x,$y)
    try {
        $d=$s.Doc
        $u=$s.Unit
        if ($e.Type -eq 'key') {
            $code=[int]$e.KeyCode
            if ($s.Menu -in 'Name','Find') {
                if ($code -eq 67 -and $s.Entry) { $s.Entry=$s.Entry.Substring(0,$s.Entry.Length-1) }
                elseif ($code -in 66,160 -and $s.Entry) {
                    $action=if ($s.Menu -eq 'Find') {'Find'} else {'Save'}
                    & $s.Action $s $action $s.Entry
                }
                elseif ($code -eq 111) { $s.Menu='' }
                elseif ($e.Unicode -ge 32) { $s.Entry+=[char]::ConvertFromUtf32($e.Unicode) }
                return $true
            }
            if ($e.MetaState -band 4096) {
                $op=@{29='Select all';31='Copy';52='Cut';50='Paste';54='Undo';53='Redo';47='Save';43='Open…';42='New';34='Find…'}[$code]
                if ($op) { & $s.Action $s $op;return $true }
            }
            $s.Menu=''
            $pos=$s.Pos
            if ($code -in 19,20,21,22,122,123) {
                $line=$d.LineOf($pos)
                $col=$pos-$d.LineStart($line)
                if ($code -in 19,20) {
                    $line=[Math]::Clamp(($line+2*$code-39),0,($d.LineCount()-1))
                    $pos=[Math]::Min($d.LineEnd($line,$d.LineCount()),$d.LineStart($line)+$col)
                }
                elseif ($code -eq 122) { $pos=$d.LineStart($line) }
                elseif ($code -eq 123) { $pos=$d.LineEnd($line,$d.LineCount()) }
                else { $pos=[Math]::Clamp(($pos+2*$code-43),0,$d.Length) }
                $s.Pos=$pos;if (!($e.MetaState -band 1)) {$s.Anchor=$pos}
                $s.Reveal=$true;return $true
            }
            if ($code -in 67,112) {
                if ($s.Anchor -eq $pos) {
                    $s.Anchor=if ($code -eq 67) {[Math]::Max(0,$pos-1)} else {[Math]::Min($d.Length,$pos+1)}
                    if ($s.Anchor -gt 0 -and $s.Anchor -lt $d.Length -and [char]::IsLowSurrogate($d.At($s.Anchor))) {
                        if ($code -eq 67) { $s.Anchor-- } else { $s.Anchor++ }
                    }
                }
                & $s.Action $s Replace ''
            }
            elseif ($code -in 66,160) { & $s.Action $s Replace "`n" }
            elseif ($code -eq 61) { & $s.Action $s Replace '    ' }
            elseif ($e.Unicode -ge 32) { & $s.Action $s Replace ([char]::ConvertFromUtf32($e.Unicode)) }
            return $true
        }
        if (!$u) {return $false}
        if ($e.Pointers -gt 1) {
            $dist=[Math]::Sqrt([Math]::Pow($e.X2-$e.X,2)+[Math]::Pow($e.Y2-$e.Y,2))
            if ($e.Action -eq 5) { $s.Distance=$dist;$s.Initial=$s.Zoom }
            if ($e.Action -eq 2 -and $s.Distance) { $s.Zoom=[Math]::Clamp([int]($s.Initial*$dist/$s.Distance),60,220) }
            $s.Press=$false;return $true
        }
        if ($e.Action -eq 0) {
            $s.Press=$false
            if ($y -lt $u) {
                $name=$s.Menus[[int][Math]::Floor($x/(1.47*$u))]
                $s.Menu=if ($name -eq $s.Menu) {''} else {$name}
                return $true
            }
            if ($s.Menu) {
                $i=[int][Math]::Floor(($y-$u)/$s.MenuRow)
                if ($x -lt $s.Mx -or $x -ge $s.Mx+5.6*$u -or $i -lt 0 -or $i -ge $s.Options.Count) { $s.Menu='';return $true }
                $item=$s.Options[$i]
                if ($s.Menu -eq 'Open') {
                    if ($item -eq 'More…') { $s.Page+=5;if ($s.Page -ge $s.Files.Count) {$s.Page=0} }
                    else { & $s.Action $s Open $item }
                }
                elseif ($s.Menu -in 'Name','Find') {
                    if ($i -eq 1 -and $s.Entry) {
                        $action=if ($s.Menu -eq 'Find') {'Find'} else {'Save'}
                        & $s.Action $s $action $s.Entry
                    }
                    elseif ($i -eq 2) { $s.Menu='' }
                    else { Show-SoftKeyboard }
                }
                else { & $s.Action $s $item }
                return $true
            }
            $s.Press=$true;$s.StartX=$x;$s.StartY=$y;$s.Scroll=$s.First;$s.Pan=$s.Left;$s.Drag=$false
        }
        if (!$s.Press) {return $false}
        if ($e.Action -eq 3) { $s.Press=$false;return $false }
        if ([Math]::Abs($y-$s.StartY)+[Math]::Abs($x-$s.StartX) -gt 0.15*$u) {
            $s.Drag=$true
            $s.First=$s.Scroll+[int](($s.StartY-$y)/$s.Lh)
            $s.Left=[Math]::Max(0,($s.Pan+[int](($s.StartX-$x)/$s.Cw)))
        }
        if ($e.Action -eq 1) {
            $s.Press=$false
            if (!$s.Drag) {
                $line=[Math]::Clamp(($s.First+[int][Math]::Floor(($y-$s.Y)/$s.Lh)),0,($d.LineCount()-1))
                $s.Pos=$s.Anchor=[Math]::Min($d.LineEnd($line,$d.LineCount()),$d.LineStart($line)+[Math]::Max(0,[int](($x-$s.X)/$s.Cw)))
                $s.Reveal=$true
                Show-SoftKeyboard
            }
        }
        return $true
    }
    catch { $s.Message=$_.Exception.GetBaseException().Message;return $true }
}
@{State=$s;Draw=$s.Draw;Input=$s.Input;Caption={param($state) $state.Tab.Caption()};Settings=${function:Settings}.GetNewClosure()}
