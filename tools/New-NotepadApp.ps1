#requires -Version 7.7
param([Parameter(Mandatory)][string]$PowerPadPath,[Parameter(Mandatory)][string]$PscPath,[Parameter(Mandatory)][string]$OutputPath,[string]$ImagePath)
$ErrorActionPreference='Stop'
$source=(Resolve-Path -LiteralPath $PowerPadPath).ProviderPath
$tree=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
# The original markdown-table divider predicate is the document closure's
# sole Regex dependency. Acquire its same colon/hyphen contract as CoreLib
# operations, leaving the rest of the donor declaration and source intact.
$row=$tree.EndBlock.Statements.Where({$_ -is [Management.Automation.Language.TypeDefinitionAst] -and $_.Name -eq 'PowerPadTableRow'})[0]
$divider=$row.Members.Where({$_.Name -eq 'IsDivider'})[0]
if ($divider.Extent.Text.Contains("[Text.RegularExpressions.Regex]::IsMatch(`$value,'^:?-{3,}:?`$')")) {
    $portable=@'
[bool] IsDivider(){
        for($column=0;$column+1 -lt $this.Pipes.Length;$column++){
            $from=$this.Pipes[$column]+1
            $value=$this.Source.Substring($from,$this.Pipes[$column+1]-$from).Trim()
            $start=0;$end=$value.Length
            if($end -gt 0 -and $value[0] -eq ':'){$start++}
            if($end -gt $start -and $value[$end-1] -eq ':'){$end--}
            if($end-$start -lt 3){return $false}
            for($i=$start;$i -lt $end;$i++){if($value[$i] -ne '-'){return $false}}
        }
        return $true
    }
'@
    $text=$tree.Extent.Text
    $candidate=$text.Substring(0,$divider.Extent.StartOffset)+$portable+$text.Substring($divider.Extent.EndOffset)
    $errors=$null
    $tree=[Management.Automation.Language.Parser]::ParseInput($candidate,[ref]$null,[ref]$errors)
    if ($errors) { throw $errors[0] }
}
$types=@{}
foreach ($node in $tree.EndBlock.Statements) {
    if ($node -is [Management.Automation.Language.TypeDefinitionAst]) { $types[$node.Name]=$node }
}
$names=[Collections.Generic.List[string]]::new()
$names.Add('PowerPadDocument')
$names.Add('PowerPadTab')
$names.Add('PowerPadSyntaxColors')
for ($i=0;$i -lt $names.Count;$i++) {
    foreach ($ref in [regex]::Matches($types[$names[$i]].Extent.Text,'\bPowerPad\w+')) {
        if ($types.ContainsKey($ref.Value) -and !$names.Contains($ref.Value)) { $names.Add($ref.Value) }
    }
}
$work=[IO.Directory]::CreateTempSubdirectory('notepad-')
try {
    $dll=Join-Path $work.FullName 'PowerPad.Document.dll'
    & $PscPath -Mode Compile -SourceAst $tree -ClassNames $names.ToArray() -DeclarationsOnly -Deterministic -OutputPath $dll | Out-Null
    $bytes=[IO.File]::ReadAllBytes($dll)
    $image=[Reflection.Assembly]::Load($bytes)
    $references=@($image.GetReferencedAssemblies().Name)
    if ($references.Count -ne 1 -or $references[0] -cne 'System.Private.CoreLib') { throw "PowerPad text assembly dependencies: $($references -join ', ')" }
    $type=$image.GetType('PowerPadDocument',$true)
    $doc=$type::new("first`nlast")
    $doc.BeginGroup()
    $doc.Replace(0,5,'test')
    if ($doc.LineStart(1) -ne 5 -or $doc.GetText(0,4) -ne 'test' -or $doc.Undo() -lt 0 -or $doc.GetText(0,5) -ne 'first') { throw 'Incompatible document' }
    $tabType=$image.GetType('PowerPadTab',$true)
    $tab=$tabType::new();$tab.Document=$doc;$doc.Title='Untitled'
    if ($tab.Caption() -cne 'first') { throw 'PowerPad caption contract differs' }
    $rowType=$image.GetType('PowerPadTableRow',$true)
    foreach($cell in '','--','---',':---','---:',':---:',':--:','----','-a-','::---','---::',' --- ',':--- :','- - -') {
        $parsed=$rowType::Parse('|'+$cell+'|')
        if ($parsed.IsDivider() -ne [regex]::IsMatch($cell.Trim(),'^:?-{3,}:?$')) { throw "Divider acquisition differs for '$cell'" }
    }
    $template=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '../scripts/probes/graphics/Notepad.template.ps1'))
    $license=[IO.File]::ReadAllText((Join-Path (Split-Path $source) 'LICENSE'))
    $header=($license -split "\r?\n" | ForEach-Object { ("# $_").TrimEnd() }) -join "`n"
    if ($ImagePath) {
        [IO.File]::WriteAllBytes($ImagePath,$bytes)
        $load = '[Reflection.Assembly]::Load(''PowerPad.Document'')'
    } else {
        $load = '[Reflection.Assembly]::Load([Convert]::FromBase64String('''+[Convert]::ToBase64String($bytes)+'''))'
    }
    $scriptText=$header+"`n"+$template.Replace('[Reflection.Assembly]::Load([Convert]::FromBase64String(''@IMAGE@''))',$load)
    [void][scriptblock]::Create($scriptText)
    [IO.File]::WriteAllText($OutputPath,$scriptText)
    "Built $OutputPath with $($names.Count) PowerPad declarations, $($bytes.Length) IL bytes"
}
finally { [IO.File]::Delete($dll);$work.Delete() }
