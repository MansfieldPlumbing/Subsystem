#requires -Version 7.7
<#
.SYNOPSIS
Strict Static-TypeScript to PSC-compilable PowerShell compiler bridge.
Generates deterministic [class] and [enum] declarations outside PSC.ps1 so
strictly typed TypeScript UI views and algorithms compile to CoreLib-only IL.
#>
param(
    [string] $Path,
    [string] $Source,
    [string] $OutPath,
    [string[]] $ReferencedPaths,
    [switch] $PassThru
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Source)) {
    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw 'Specify -Path or -Source.'
    }
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    $Source = [IO.File]::ReadAllText($resolved)
}

function Fail-StaticTs([int]$Line, [int]$Col, [string]$Message) {
    throw [InvalidOperationException]::new("StaticTS($Line`:$Col): $Message")
}

function New-TypeDescriptor {
    param(
        [string] $Name,
        [int] $Rank = 0,
        [string] $PsType,
        [string] $Kind = 'Primitive', # Primitive | Enum | Class | Array | Void
        [object] $ElementType = $null
    )
    [pscustomobject]@{
        Name        = $Name
        Rank        = $Rank
        PsType      = $PsType
        Kind        = $Kind
        ElementType = $ElementType
    }
}

$script:BuiltinTypes = @{
    'void'    = (New-TypeDescriptor -Name 'void' -PsType 'void' -Kind 'Void')
    'boolean' = (New-TypeDescriptor -Name 'boolean' -PsType 'bool' -Kind 'Primitive')
    'bool'    = (New-TypeDescriptor -Name 'boolean' -PsType 'bool' -Kind 'Primitive')
    'i32'     = (New-TypeDescriptor -Name 'i32' -PsType 'int' -Kind 'Primitive')
    'int'     = (New-TypeDescriptor -Name 'i32' -PsType 'int' -Kind 'Primitive')
    'i64'     = (New-TypeDescriptor -Name 'i64' -PsType 'long' -Kind 'Primitive')
    'long'    = (New-TypeDescriptor -Name 'i64' -PsType 'long' -Kind 'Primitive')
    'f32'     = (New-TypeDescriptor -Name 'f32' -PsType 'float' -Kind 'Primitive')
    'float'   = (New-TypeDescriptor -Name 'f32' -PsType 'float' -Kind 'Primitive')
    'f64'     = (New-TypeDescriptor -Name 'f64' -PsType 'double' -Kind 'Primitive')
    'double'  = (New-TypeDescriptor -Name 'f64' -PsType 'double' -Kind 'Primitive')
    'number'  = (New-TypeDescriptor -Name 'f64' -PsType 'double' -Kind 'Primitive')
    'string'  = (New-TypeDescriptor -Name 'string' -PsType 'string' -Kind 'Primitive')
    'IntPtr'  = (New-TypeDescriptor -Name 'IntPtr' -PsType 'IntPtr' -Kind 'Primitive')
}

$script:TypedArrayAliases = @{
    'Int32Array'   = 'i32'
    'Int64Array'   = 'i64'
    'Float32Array' = 'f32'
    'Float64Array' = 'f64'
    'StringArray'  = 'string'
}

$script:ForbiddenTypes = [System.Collections.Generic.HashSet[string]]::new([string[]]@('any', 'unknown', 'never', 'object', 'Function', 'Symbol', 'bigint'), [StringComparer]::Ordinal)

function Map-PsTypeToStaticType([string]$PsTypeName, [hashtable]$KnownCatalog) {
    $t = $PsTypeName.Trim()
    if ($t.StartsWith('[') -and $t.EndsWith(']')) {
        $t = $t.Substring(1, $t.Length - 2).Trim()
    }
    if ($t.EndsWith('[]')) {
        $elem = Map-PsTypeToStaticType $t.Substring(0, $t.Length - 2) $KnownCatalog
        return (New-TypeDescriptor -Name "$($elem.Name)[]" -Rank 1 -PsType "$($elem.PsType)[]" -Kind 'Array' -ElementType $elem)
    }
    switch ($t) {
        'void' { return $script:BuiltinTypes['void'] }
        'System.Void' { return $script:BuiltinTypes['void'] }
        'bool' { return $script:BuiltinTypes['boolean'] }
        'System.Boolean' { return $script:BuiltinTypes['boolean'] }
        'int' { return $script:BuiltinTypes['i32'] }
        'int32' { return $script:BuiltinTypes['i32'] }
        'System.Int32' { return $script:BuiltinTypes['i32'] }
        'long' { return $script:BuiltinTypes['i64'] }
        'int64' { return $script:BuiltinTypes['i64'] }
        'System.Int64' { return $script:BuiltinTypes['i64'] }
        'float' { return $script:BuiltinTypes['f32'] }
        'single' { return $script:BuiltinTypes['f32'] }
        'System.Single' { return $script:BuiltinTypes['f32'] }
        'double' { return $script:BuiltinTypes['f64'] }
        'System.Double' { return $script:BuiltinTypes['f64'] }
        'string' { return $script:BuiltinTypes['string'] }
        'System.String' { return $script:BuiltinTypes['string'] }
        'IntPtr' { return $script:BuiltinTypes['IntPtr'] }
        'System.IntPtr' { return $script:BuiltinTypes['IntPtr'] }
    }
    if ($KnownCatalog.ContainsKey($t)) {
        return $KnownCatalog[$t].Type
    }
    return $null
}

function Import-PsExternalCatalog([string[]]$Paths) {
    $catalog = @{}
    if (-not $Paths) { return $catalog }
    $typeAsts = @()
    foreach ($p in $Paths) {
        $full = (Resolve-Path -LiteralPath $p).ProviderPath
        $errs = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($full, [ref]$null, [ref]$errs)
        if ($errs -and $errs.Count -gt 0) {
            throw "Reference file parse error in ${full}: $($errs[0].Message)"
        }
        $found = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeDefinitionAst] }, $true)
        foreach ($td in $found) {
            $typeAsts += $td
        }
    }
    # Pass 1: Register external class and enum stubs
    foreach ($td in $typeAsts) {
        $kind = if ($td.IsEnum) { 'Enum' } else { 'Class' }
        $desc = New-TypeDescriptor -Name $td.Name -PsType $td.Name -Kind $kind
        $catalog[$td.Name] = [pscustomobject]@{
            Name         = $td.Name
            Kind         = $kind
            Type         = $desc
            Fields       = @{}
            Methods      = @{}
            Constructors = @()
            EnumMembers  = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            IsExternal   = $true
        }
    }
    # Pass 2: Resolve fields, methods, constructors
    foreach ($td in $typeAsts) {
        $entry = $catalog[$td.Name]
        foreach ($m in $td.Members) {
            if ($td.IsEnum) {
                if ($m -is [Management.Automation.Language.PropertyMemberAst]) {
                    [void]$entry.EnumMembers.Add($m.Name)
                }
                continue
            }
            if ($m -is [Management.Automation.Language.PropertyMemberAst]) {
                $ft = if ($m.PropertyType) { Map-PsTypeToStaticType $m.PropertyType.TypeName.FullName $catalog } else { $null }
                if ($null -ne $ft) {
                    $entry.Fields[$m.Name] = [pscustomobject]@{
                        Name     = $m.Name
                        Type     = $ft
                        IsStatic = $m.IsStatic
                    }
                }
            }
            elseif ($m -is [Management.Automation.Language.FunctionMemberAst]) {
                $params = @()
                $okParams = $true
                foreach ($pm in $m.Parameters) {
                    $ptName = ''
                    $tc = $pm.Attributes | Where-Object { $_ -is [Management.Automation.Language.TypeConstraintAst] } | Select-Object -First 1
                    if ($tc) { $ptName = $tc.TypeName.FullName }
                    if (-not $ptName -and $pm.StaticType) { $ptName = $pm.StaticType.FullName }
                    $pt = if ($ptName) { Map-PsTypeToStaticType $ptName $catalog } else { $null }
                    if ($null -eq $pt) { $okParams = $false; break }
                    $params += [pscustomobject]@{ Name = $pm.Name.VariablePath.UserPath; Type = $pt }
                }
                if (-not $okParams) { continue }
                if ($m.IsConstructor) {
                    $entry.Constructors += [pscustomobject]@{ Parameters = $params }
                }
                else {
                    $rt = if ($m.ReturnType) { Map-PsTypeToStaticType $m.ReturnType.TypeName.FullName $catalog } else { $script:BuiltinTypes['void'] }
                    if ($null -eq $rt) { continue }
                    if (-not $entry.Methods.ContainsKey($m.Name)) {
                        $entry.Methods[$m.Name] = @()
                    }
                    $entry.Methods[$m.Name] += [pscustomobject]@{
                        Name       = $m.Name
                        ReturnType = $rt
                        Parameters = $params
                        IsStatic   = $m.IsStatic
                    }
                }
            }
        }
    }
    return $catalog
}

# --- Lexer ---
function Invoke-StaticTsLex([string]$Text) {
    $tokens = [System.Collections.Generic.List[object]]::new()
    $len = $Text.Length
    $i = 0
    $line = 1
    $col = 1

    $keywords = [System.Collections.Generic.HashSet[string]]::new([string[]]@(
        'export', 'import', 'from', 'class', 'enum', 'constructor', 'static',
        'let', 'const', 'var', 'function', 'if', 'else', 'for', 'while',
        'switch', 'case', 'default', 'break', 'continue', 'return',
        'new', 'this', 'true', 'false', 'null', 'as', 'async', 'await'
    ), [StringComparer]::Ordinal)

    $threeChar = [System.Collections.Generic.HashSet[string]]::new([string[]]@('===', '!=='), [StringComparer]::Ordinal)
    $twoChar = [System.Collections.Generic.HashSet[string]]::new([string[]]@(
        '==', '!=', '<=', '>=', '&&', '||', '++', '--', '+=', '-=', '*=', '/=', '|=', '&=', '<<', '>>', '=>'
    ), [StringComparer]::Ordinal)

    while ($i -lt $len) {
        $ch = $Text[$i]
        if ($ch -eq "`r") {
            $i++
            if ($i -lt $len -and $Text[$i] -eq "`n") { $i++ }
            $line++; $col = 1
            continue
        }
        if ($ch -eq "`n") {
            $i++; $line++; $col = 1
            continue
        }
        if ([char]::IsWhiteSpace($ch)) {
            $i++; $col++
            continue
        }
        if ($ch -eq '/' -and ($i + 1) -lt $len) {
            if ($Text[$i + 1] -eq '/') {
                $i += 2; $col += 2
                while ($i -lt $len -and $Text[$i] -ne "`n" -and $Text[$i] -ne "`r") { $i++; $col++ }
                continue
            }
            if ($Text[$i + 1] -eq '*') {
                $startLine = $line; $startCol = $col
                $i += 2; $col += 2
                $closed = $false
                while (($i + 1) -lt $len) {
                    if ($Text[$i] -eq '*' -and $Text[$i + 1] -eq '/') {
                        $i += 2; $col += 2; $closed = $true; break
                    }
                    if ($Text[$i] -eq "`n") { $line++; $col = 1 } else { $col++ }
                    $i++
                }
                if (-not $closed) { Fail-StaticTs $startLine $startCol 'Unterminated block comment.' }
                continue
            }
        }

        $tokLine = $line; $tokCol = $col
        if ($ch -eq '"' -or $ch -eq "'") {
            $quote = $ch
            $i++; $col++
            $sb = [Text.StringBuilder]::new()
            $terminated = $false
            while ($i -lt $len) {
                $c = $Text[$i]
                if ($c -eq $quote) {
                    $i++; $col++; $terminated = $true; break
                }
                if ($c -eq '\') {
                    $i++; $col++
                    if ($i -ge $len) { Fail-StaticTs $tokLine $tokCol 'Unterminated string escape.' }
                    $esc = $Text[$i]; $i++; $col++
                    switch ($esc) {
                        'n' { [void]$sb.Append("`n") }
                        'r' { [void]$sb.Append("`r") }
                        't' { [void]$sb.Append("`t") }
                        '\' { [void]$sb.Append('\') }
                        "'" { [void]$sb.Append("'") }
                        '"' { [void]$sb.Append('"') }
                        default { [void]$sb.Append($esc) }
                    }
                    continue
                }
                if ($c -eq "`n" -or $c -eq "`r") { Fail-StaticTs $tokLine $tokCol 'Unterminated string literal.' }
                [void]$sb.Append($c)
                $i++; $col++
            }
            if (-not $terminated) { Fail-StaticTs $tokLine $tokCol 'Unterminated string literal.' }
            $tokens.Add([pscustomobject]@{ Kind = 'String'; Value = $sb.ToString(); Line = $tokLine; Col = $tokCol })
            continue
        }

        if ($ch -eq '`') {
            Fail-StaticTs $tokLine $tokCol 'Template literals are not supported in StaticTS; use typed string concatenation.'
        }

        if ([char]::IsDigit($ch)) {
            $start = $i
            if ($ch -eq '0' -and ($i + 1) -lt $len -and ($Text[$i + 1] -eq 'x' -or $Text[$i + 1] -eq 'X')) {
                $i += 2; $col += 2
                $hexStart = $i
                while ($i -lt $len -and $Text[$i] -match '[0-9a-fA-F]') { $i++; $col++ }
                if ($i -eq $hexStart) { Fail-StaticTs $tokLine $tokCol 'Invalid hexadecimal literal.' }
                $tokens.Add([pscustomobject]@{ Kind = 'Hex'; Value = $Text.Substring($start, $i - $start); Line = $tokLine; Col = $tokCol })
                continue
            }
            $isFloat = $false
            while ($i -lt $len -and [char]::IsDigit($Text[$i])) { $i++; $col++ }
            if ($i -lt $len -and $Text[$i] -eq '.' -and ($i + 1) -lt $len -and [char]::IsDigit($Text[$i + 1])) {
                $isFloat = $true
                $i++; $col++
                while ($i -lt $len -and [char]::IsDigit($Text[$i])) { $i++; $col++ }
            }
            if ($i -lt $len -and ($Text[$i] -eq 'e' -or $Text[$i] -eq 'E')) {
                $isFloat = $true
                $i++; $col++
                if ($i -lt $len -and ($Text[$i] -eq '+' -or $Text[$i] -eq '-')) { $i++; $col++ }
                $expStart = $i
                while ($i -lt $len -and [char]::IsDigit($Text[$i])) { $i++; $col++ }
                if ($i -eq $expStart) { Fail-StaticTs $tokLine $tokCol 'Invalid numeric exponent.' }
            }
            $raw = $Text.Substring($start, $i - $start)
            $tokens.Add([pscustomobject]@{ Kind = $(if ($isFloat) { 'Float' } else { 'Int' }); Value = $raw; Line = $tokLine; Col = $tokCol })
            continue
        }

        if ([char]::IsLetter($ch) -or $ch -eq '_' -or $ch -eq '$') {
            $start = $i
            while ($i -lt $len -and ([char]::IsLetterOrDigit($Text[$i]) -or $Text[$i] -eq '_' -or $Text[$i] -eq '$')) {
                $i++; $col++
            }
            $ident = $Text.Substring($start, $i - $start)
            $kind = if ($keywords.Contains($ident)) { 'Keyword' } else { 'Ident' }
            $tokens.Add([pscustomobject]@{ Kind = $kind; Value = $ident; Line = $tokLine; Col = $tokCol })
            continue
        }

        if (($i + 2) -lt $len) {
            $s3 = $Text.Substring($i, 3)
            if ($threeChar.Contains($s3)) {
                $tokens.Add([pscustomobject]@{ Kind = 'Op'; Value = $s3; Line = $tokLine; Col = $tokCol })
                $i += 3; $col += 3
                continue
            }
        }
        if (($i + 1) -lt $len) {
            $s2 = $Text.Substring($i, 2)
            if ($twoChar.Contains($s2)) {
                $tokens.Add([pscustomobject]@{ Kind = 'Op'; Value = $s2; Line = $tokLine; Col = $tokCol })
                $i += 2; $col += 2
                continue
            }
        }
        if ('{}()[];:,.+-*/%&|^~!<>?='.IndexOf($ch) -ge 0) {
            $tokens.Add([pscustomobject]@{ Kind = 'Punct'; Value = [string]$ch; Line = $tokLine; Col = $tokCol })
            $i++; $col++
            continue
        }
        Fail-StaticTs $tokLine $tokCol "Unexpected character '$ch'."
    }
    $tokens.Add([pscustomobject]@{ Kind = 'EOF'; Value = ''; Line = $line; Col = $col })
    return $tokens
}

# --- Parser ---
function New-ParserState($Tokens) {
    [pscustomobject]@{ Tokens = $Tokens; Pos = 0 }
}

function Peek-Tok($P, [int]$Offset = 0) {
    $idx = $P.Pos + $Offset
    if ($idx -ge $P.Tokens.Count) { return $P.Tokens[$P.Tokens.Count - 1] }
    return $P.Tokens[$idx]
}

function Next-Tok($P) {
    $t = Peek-Tok $P 0
    if ($P.Pos -lt ($P.Tokens.Count - 1)) { $P.Pos++ }
    return $t
}

function Match-Tok($P, [string]$Value) {
    $t = Peek-Tok $P
    if ($t.Kind -ne 'String' -and $t.Value -ceq $Value) {
        $null = Next-Tok $P
        return $true
    }
    return $false
}

function Expect-Tok($P, [string]$Value) {
    $t = Peek-Tok $P
    if ($t.Kind -eq 'String' -or $t.Value -cne $Value) {
        Fail-StaticTs $t.Line $t.Col "Expected '$Value' but found '$($t.Value)'."
    }
    return (Next-Tok $P)
}

function Test-TokIn($Tok, [string[]]$Values) {
    return $Tok.Kind -ne 'String' -and $Tok.Value -in $Values
}

function Test-TokEq($Tok, [string]$Value) {
    return $Tok.Kind -ne 'String' -and $Tok.Value -ceq $Value
}

function Parse-TypeRef($P) {
    $t = Peek-Tok $P
    if ($t.Kind -ne 'Ident') {
        Fail-StaticTs $t.Line $t.Col "Expected type name but found '$($t.Value)'."
    }
    $null = Next-Tok $P
    if ($script:ForbiddenTypes.Contains($t.Value)) {
        Fail-StaticTs $t.Line $t.Col "Forbidden dynamic type '$($t.Value)' in StaticTS."
    }
    $rank = 0
    while ((Peek-Tok $P).Value -ceq '[') {
        $null = Next-Tok $P
        $null = Expect-Tok $P ']'
        $rank++
    }
    [pscustomobject]@{ Name = $t.Value; Rank = $rank; Line = $t.Line; Col = $t.Col }
}

function Parse-ParamList($P) {
    $null = Expect-Tok $P '('
    $list = @()
    while ((Peek-Tok $P).Value -cne ')') {
        $pt = Peek-Tok $P
        if ($pt.Kind -ne 'Ident') {
            Fail-StaticTs $pt.Line $pt.Col "Expected parameter name, found '$($pt.Value)'."
        }
        $pName = (Next-Tok $P).Value
        if ((Peek-Tok $P).Value -cne ':') {
            Fail-StaticTs $pt.Line $pt.Col "Parameter '$pName' must have an explicit type annotation."
        }
        $null = Next-Tok $P
        $pType = Parse-TypeRef $P
        $list += [pscustomobject]@{ Name = $pName; TypeRef = $pType; Line = $pt.Line; Col = $pt.Col }
        if (-not (Match-Tok $P ',')) { break }
    }
    $null = Expect-Tok $P ')'
    return $list
}

function Parse-Program($P) {
    $imports = @()
    $decls = @()
    while ((Peek-Tok $P).Kind -ne 'EOF') {
        $t = Peek-Tok $P
        if ($t.Value -ceq 'import') {
            $null = Next-Tok $P
            $null = Expect-Tok $P '{'
            $names = @()
            while ((Peek-Tok $P).Value -cne '}') {
                $id = Next-Tok $P
                if ($id.Kind -ne 'Ident') { Fail-StaticTs $id.Line $id.Col "Expected imported type name." }
                $names += [pscustomobject]@{ Name = $id.Value; Line = $id.Line; Col = $id.Col }
                if (-not (Match-Tok $P ',')) { break }
            }
            $null = Expect-Tok $P '}'
            $null = Expect-Tok $P 'from'
            $fromTok = Next-Tok $P
            if ($fromTok.Kind -ne 'String') { Fail-StaticTs $fromTok.Line $fromTok.Col 'Expected module specifier string.' }
            $null = Match-Tok $P ';'
            $imports += [pscustomobject]@{ Kind = 'Import'; Names = $names; From = $fromTok.Value; Line = $t.Line; Col = $t.Col }
            continue
        }

        $exported = Match-Tok $P 'export'
        $head = Peek-Tok $P
        if ($head.Value -ceq 'var' -or $head.Value -ceq 'function' -or $head.Value -ceq 'async') {
            Fail-StaticTs $head.Line $head.Col "'$($head.Value)' is rejected in StaticTS; declare typed classes or enums."
        }
        if ($head.Value -ceq 'enum') {
            $decls += Parse-EnumDecl $P $exported
        }
        elseif ($head.Value -ceq 'class') {
            $decls += Parse-ClassDecl $P $exported
        }
        else {
            Fail-StaticTs $head.Line $head.Col "Expected top-level 'enum' or 'class' declaration, found '$($head.Value)'."
        }
    }
    [pscustomobject]@{ Imports = $imports; Declarations = $decls }
}

function Parse-EnumDecl($P, [bool]$Exported) {
    $kw = Expect-Tok $P 'enum'
    $nameTok = Next-Tok $P
    if ($nameTok.Kind -ne 'Ident') { Fail-StaticTs $nameTok.Line $nameTok.Col 'Expected enum name.' }
    $null = Expect-Tok $P '{'
    $members = @()
    $nextVal = 0
    while ((Peek-Tok $P).Value -cne '}') {
        $mTok = Next-Tok $P
        if ($mTok.Kind -ne 'Ident') { Fail-StaticTs $mTok.Line $mTok.Col 'Expected enum member name.' }
        if (Match-Tok $P '=') {
            $neg = Match-Tok $P '-'
            $vTok = Next-Tok $P
            if ($vTok.Kind -notin @('Int', 'Hex')) { Fail-StaticTs $vTok.Line $vTok.Col 'Enum values must be integer literals.' }
            $num = if ($vTok.Kind -eq 'Hex') { [Convert]::ToInt32($vTok.Value.Substring(2), 16) } else { [int]$vTok.Value }
            if ($neg) { $num = -$num }
            $nextVal = $num
        }
        $members += [pscustomobject]@{ Name = $mTok.Value; Value = $nextVal; Line = $mTok.Line; Col = $mTok.Col }
        $nextVal++
        if (-not (Match-Tok $P ',')) { break }
    }
    $null = Expect-Tok $P '}'
    [pscustomobject]@{ Kind = 'Enum'; Name = $nameTok.Value; Exported = $Exported; Members = $members; Line = $kw.Line; Col = $kw.Col }
}

function Parse-ClassDecl($P, [bool]$Exported) {
    $kw = Expect-Tok $P 'class'
    $nameTok = Next-Tok $P
    if ($nameTok.Kind -ne 'Ident') { Fail-StaticTs $nameTok.Line $nameTok.Col 'Expected class name.' }
    $null = Expect-Tok $P '{'
    $fields = @()
    $constructors = @()
    $methods = @()
    while ((Peek-Tok $P).Value -cne '}') {
        $mTok = Peek-Tok $P
        if ($mTok.Value -ceq 'async') { Fail-StaticTs $mTok.Line $mTok.Col 'async methods are forbidden in StaticTS.' }
        if ($mTok.Value -ceq 'constructor') {
            $null = Next-Tok $P
            $params = Parse-ParamList $P
            $body = Parse-Block $P
            $constructors += [pscustomobject]@{ Parameters = $params; Body = $body; Line = $mTok.Line; Col = $mTok.Col }
            continue
        }
        $isStatic = Match-Tok $P 'static'
        $memberTok = Next-Tok $P
        if ($memberTok.Kind -ne 'Ident') { Fail-StaticTs $memberTok.Line $memberTok.Col "Expected class member name, found '$($memberTok.Value)'." }
        if ((Peek-Tok $P).Value -ceq '(') {
            $params = Parse-ParamList $P
            if ((Peek-Tok $P).Value -cne ':') {
                Fail-StaticTs $memberTok.Line $memberTok.Col "Method '$($memberTok.Value)' must declare an explicit return type."
            }
            $null = Next-Tok $P
            $retType = Parse-TypeRef $P
            $body = Parse-Block $P
            $methods += [pscustomobject]@{
                Name       = $memberTok.Value
                IsStatic   = $isStatic
                Parameters = $params
                ReturnTypeRef = $retType
                Body       = $body
                Line       = $memberTok.Line
                Col        = $memberTok.Col
            }
        }
        else {
            if ($isStatic) {
                Fail-StaticTs $memberTok.Line $memberTok.Col "Static fields are not supported in PSC classes; declare constant/static methods instead."
            }
            if ((Peek-Tok $P).Value -cne ':') {
                Fail-StaticTs $memberTok.Line $memberTok.Col "Field '$($memberTok.Value)' must declare an explicit type."
            }
            $null = Next-Tok $P
            $fType = Parse-TypeRef $P
            $init = $null
            if (Match-Tok $P '=') {
                $init = Parse-Expr $P
            }
            $null = Expect-Tok $P ';'
            $fields += [pscustomobject]@{
                Name     = $memberTok.Value
                TypeRef  = $fType
                Init     = $init
                Line     = $memberTok.Line
                Col      = $memberTok.Col
            }
        }
    }
    $null = Expect-Tok $P '}'
    [pscustomobject]@{
        Kind         = 'Class'
        Name         = $nameTok.Value
        Exported     = $Exported
        Fields       = $fields
        Constructors = $constructors
        Methods      = $methods
        Line         = $kw.Line
        Col          = $kw.Col
    }
}

function Parse-Block($P) {
    $open = Expect-Tok $P '{'
    $stmts = @()
    while ((Peek-Tok $P).Value -cne '}') {
        if ((Peek-Tok $P).Kind -eq 'EOF') { Fail-StaticTs $open.Line $open.Col 'Unterminated block.' }
        $stmts += Parse-Statement $P
    }
    $null = Expect-Tok $P '}'
    [pscustomobject]@{ Kind = 'Block'; Statements = $stmts; Line = $open.Line; Col = $open.Col }
}

function Parse-VarDecl($P, [bool]$RequireSemicolon = $true) {
    $kw = Next-Tok $P
    if ($kw.Value -ceq 'var') { Fail-StaticTs $kw.Line $kw.Col "'var' is forbidden in StaticTS; use 'let' or 'const'." }
    $id = Next-Tok $P
    if ($id.Kind -ne 'Ident') { Fail-StaticTs $id.Line $id.Col 'Expected variable name.' }
    $tRef = $null
    if (Match-Tok $P ':') {
        $tRef = Parse-TypeRef $P
    }
    $init = $null
    if (Match-Tok $P '=') {
        $init = Parse-Expr $P
    }
    if ($null -eq $tRef -and $null -eq $init) {
        Fail-StaticTs $id.Line $id.Col "Variable '$($id.Value)' requires either a type annotation or typed initializer."
    }
    if ($kw.Value -ceq 'const' -and $null -eq $init) {
        Fail-StaticTs $id.Line $id.Col "const '$($id.Value)' requires an initializer."
    }
    if ($RequireSemicolon) { $null = Expect-Tok $P ';' }
    [pscustomobject]@{
        Kind     = 'VarDecl'
        IsConst  = ($kw.Value -ceq 'const')
        Name     = $id.Value
        TypeRef  = $tRef
        Init     = $init
        Line     = $kw.Line
        Col      = $kw.Col
    }
}

function Parse-Statement($P) {
    $t = Peek-Tok $P
    switch ($t.Value) {
        '{' { return Parse-Block $P }
        'var' { return Parse-VarDecl $P $true }
        'let' { return Parse-VarDecl $P $true }
        'const' { return Parse-VarDecl $P $true }
        'function' { Fail-StaticTs $t.Line $t.Col 'Nested function declarations and closures are forbidden in StaticTS.' }
        'if' {
            $null = Next-Tok $P
            $null = Expect-Tok $P '('
            $cond = Parse-Expr $P
            $null = Expect-Tok $P ')'
            $thenStmt = Parse-Statement $P
            $elseStmt = $null
            if (Match-Tok $P 'else') { $elseStmt = Parse-Statement $P }
            return [pscustomobject]@{ Kind = 'If'; Cond = $cond; Then = $thenStmt; Else = $elseStmt; Line = $t.Line; Col = $t.Col }
        }
        'while' {
            $null = Next-Tok $P
            $null = Expect-Tok $P '('
            $cond = Parse-Expr $P
            $null = Expect-Tok $P ')'
            $body = Parse-Statement $P
            return [pscustomobject]@{ Kind = 'While'; Cond = $cond; Body = $body; Line = $t.Line; Col = $t.Col }
        }
        'for' {
            $null = Next-Tok $P
            $null = Expect-Tok $P '('
            $init = $null
            if ((Peek-Tok $P).Value -cne ';') {
                $nxt = Peek-Tok $P
                if ($nxt.Value -in @('let', 'const', 'var')) { $init = Parse-VarDecl $P $false }
                else { $init = Parse-Expr $P }
            }
            $null = Expect-Tok $P ';'
            $cond = $null
            if ((Peek-Tok $P).Value -cne ';') { $cond = Parse-Expr $P }
            $null = Expect-Tok $P ';'
            $step = $null
            if ((Peek-Tok $P).Value -cne ')') { $step = Parse-Expr $P }
            $null = Expect-Tok $P ')'
            $body = Parse-Statement $P
            return [pscustomobject]@{ Kind = 'For'; Init = $init; Cond = $cond; Step = $step; Body = $body; Line = $t.Line; Col = $t.Col }
        }
        'switch' {
            $null = Next-Tok $P
            $null = Expect-Tok $P '('
            $target = Parse-Expr $P
            $null = Expect-Tok $P ')'
            $null = Expect-Tok $P '{'
            $cases = @()
            $defaultStmts = $null
            while ((Peek-Tok $P).Value -cne '}') {
                $cTok = Next-Tok $P
                if ($cTok.Value -ceq 'case') {
                    $label = Parse-Expr $P
                    $null = Expect-Tok $P ':'
                    $cStmts = @()
                    while ((Peek-Tok $P).Value -notin @('case', 'default', '}')) {
                        $cStmts += Parse-Statement $P
                    }
                    $cases += [pscustomobject]@{ Label = $label; Statements = $cStmts; Line = $cTok.Line; Col = $cTok.Col }
                }
                elseif ($cTok.Value -ceq 'default') {
                    $null = Expect-Tok $P ':'
                    $dStmts = @()
                    while ((Peek-Tok $P).Value -notin @('case', 'default', '}')) {
                        $dStmts += Parse-Statement $P
                    }
                    $defaultStmts = $dStmts
                }
                else {
                    Fail-StaticTs $cTok.Line $cTok.Col "Expected 'case' or 'default' in switch."
                }
            }
            $null = Expect-Tok $P '}'
            return [pscustomobject]@{ Kind = 'Switch'; Target = $target; Cases = $cases; Default = $defaultStmts; Line = $t.Line; Col = $t.Col }
        }
        'return' {
            $null = Next-Tok $P
            $val = $null
            if ((Peek-Tok $P).Value -cne ';') { $val = Parse-Expr $P }
            $null = Expect-Tok $P ';'
            return [pscustomobject]@{ Kind = 'Return'; Value = $val; Line = $t.Line; Col = $t.Col }
        }
        'break' {
            $null = Next-Tok $P; $null = Expect-Tok $P ';'
            return [pscustomobject]@{ Kind = 'Break'; Line = $t.Line; Col = $t.Col }
        }
        'continue' {
            $null = Next-Tok $P; $null = Expect-Tok $P ';'
            return [pscustomobject]@{ Kind = 'Continue'; Line = $t.Line; Col = $t.Col }
        }
        ';' {
            $null = Next-Tok $P
            return [pscustomobject]@{ Kind = 'Empty'; Line = $t.Line; Col = $t.Col }
        }
        default {
            $e = Parse-Expr $P
            $null = Expect-Tok $P ';'
            return [pscustomobject]@{ Kind = 'ExprStmt'; Expr = $e; Line = $t.Line; Col = $t.Col }
        }
    }
}

function Parse-Expr($P) { Parse-Assign $P }

function Parse-Assign($P) {
    $lhs = Parse-Ternary $P
    $t = Peek-Tok $P
    if (Test-TokIn $t @('=', '+=', '-=', '*=', '/=', '|=', '&=')) {
        $op = (Next-Tok $P).Value
        $rhs = Parse-Assign $P
        return [pscustomobject]@{ Kind = 'Assign'; Op = $op; Left = $lhs; Right = $rhs; Line = $t.Line; Col = $t.Col }
    }
    return $lhs
}

function Parse-Ternary($P) {
    $cond = Parse-LogOr $P
    if (Test-TokEq (Peek-Tok $P) '?') {
        $q = Next-Tok $P
        $thenE = Parse-Expr $P
        $null = Expect-Tok $P ':'
        $elseE = Parse-Ternary $P
        return [pscustomobject]@{ Kind = 'Ternary'; Cond = $cond; Then = $thenE; Else = $elseE; Line = $q.Line; Col = $q.Col }
    }
    return $cond
}

function Parse-LogOr($P) {
    $lhs = Parse-LogAnd $P
    while (Test-TokEq (Peek-Tok $P) '||') {
        $op = Next-Tok $P
        $rhs = Parse-LogAnd $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = '||'; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-LogAnd($P) {
    $lhs = Parse-BitOr $P
    while (Test-TokEq (Peek-Tok $P) '&&') {
        $op = Next-Tok $P
        $rhs = Parse-BitOr $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = '&&'; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-BitOr($P) {
    $lhs = Parse-BitXor $P
    while (Test-TokEq (Peek-Tok $P) '|') {
        $op = Next-Tok $P
        $rhs = Parse-BitXor $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = '|'; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-BitXor($P) {
    $lhs = Parse-BitAnd $P
    while (Test-TokEq (Peek-Tok $P) '^') {
        $op = Next-Tok $P
        $rhs = Parse-BitAnd $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = '^'; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-BitAnd($P) {
    $lhs = Parse-Eq $P
    while (Test-TokEq (Peek-Tok $P) '&') {
        $op = Next-Tok $P
        $rhs = Parse-Eq $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = '&'; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Eq($P) {
    $lhs = Parse-Rel $P
    while (Test-TokIn (Peek-Tok $P) @('===', '!==', '==', '!=')) {
        $op = Next-Tok $P
        $rhs = Parse-Rel $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = $op.Value; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Rel($P) {
    $lhs = Parse-Shift $P
    while (Test-TokIn (Peek-Tok $P) @('<', '<=', '>', '>=')) {
        $op = Next-Tok $P
        $rhs = Parse-Shift $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = $op.Value; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Shift($P) {
    $lhs = Parse-Add $P
    while (Test-TokIn (Peek-Tok $P) @('<<', '>>')) {
        $op = Next-Tok $P
        $rhs = Parse-Add $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = $op.Value; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Add($P) {
    $lhs = Parse-Mul $P
    while (Test-TokIn (Peek-Tok $P) @('+', '-')) {
        $op = Next-Tok $P
        $rhs = Parse-Mul $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = $op.Value; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Mul($P) {
    $lhs = Parse-As $P
    while (Test-TokIn (Peek-Tok $P) @('*', '/', '%')) {
        $op = Next-Tok $P
        $rhs = Parse-As $P
        $lhs = [pscustomobject]@{ Kind = 'Binary'; Op = $op.Value; Left = $lhs; Right = $rhs; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-As($P) {
    $lhs = Parse-Unary $P
    while (Test-TokEq (Peek-Tok $P) 'as') {
        $op = Next-Tok $P
        $tRef = Parse-TypeRef $P
        $lhs = [pscustomobject]@{ Kind = 'Cast'; Expr = $lhs; TypeRef = $tRef; Line = $op.Line; Col = $op.Col }
    }
    return $lhs
}

function Parse-Unary($P) {
    $t = Peek-Tok $P
    if (Test-TokIn $t @('!', '-', '+', '~', '++', '--')) {
        $null = Next-Tok $P
        $operand = Parse-Unary $P
        return [pscustomobject]@{ Kind = 'Unary'; Op = $t.Value; Expr = $operand; Prefix = $true; Line = $t.Line; Col = $t.Col }
    }
    return Parse-Postfix $P
}

function Parse-ArgList($P) {
    $null = Expect-Tok $P '('
    $args = @()
    while (-not (Test-TokEq (Peek-Tok $P) ')')) {
        $args += Parse-Expr $P
        if (-not (Match-Tok $P ',')) { break }
    }
    $null = Expect-Tok $P ')'
    return $args
}

function Parse-Postfix($P) {
    $expr = Parse-Primary $P
    while ($true) {
        $t = Peek-Tok $P
        if (Test-TokEq $t '.') {
            $null = Next-Tok $P
            $member = Next-Tok $P
            if ($member.Kind -ne 'Ident') { Fail-StaticTs $member.Line $member.Col 'Expected member identifier after ".".' }
            $expr = [pscustomobject]@{ Kind = 'Member'; Target = $expr; Name = $member.Value; Line = $t.Line; Col = $t.Col }
        }
        elseif (Test-TokEq $t '[') {
            $null = Next-Tok $P
            $idx = Parse-Expr $P
            $null = Expect-Tok $P ']'
            $expr = [pscustomobject]@{ Kind = 'Index'; Target = $expr; Index = $idx; Line = $t.Line; Col = $t.Col }
        }
        elseif (Test-TokEq $t '(') {
            $args = Parse-ArgList $P
            $expr = [pscustomobject]@{ Kind = 'Call'; Callee = $expr; Args = $args; Line = $t.Line; Col = $t.Col }
        }
        elseif (Test-TokIn $t @('++', '--')) {
            $null = Next-Tok $P
            $expr = [pscustomobject]@{ Kind = 'Unary'; Op = $t.Value; Expr = $expr; Prefix = $false; Line = $t.Line; Col = $t.Col }
        }
        else { break }
    }
    return $expr
}

function Parse-Primary($P) {
    $t = Peek-Tok $P
    if ($t.Kind -eq 'String') {
        $null = Next-Tok $P
        return [pscustomobject]@{ Kind = 'Literal'; LitKind = 'String'; Value = $t.Value; Line = $t.Line; Col = $t.Col }
    }
    if (Test-TokEq $t '=>') {
        Fail-StaticTs $t.Line $t.Col 'Arrow functions/closures are forbidden in StaticTS.'
    }
    if (Test-TokEq $t '{') {
        Fail-StaticTs $t.Line $t.Col 'Untyped object literals are forbidden in StaticTS; construct a declared class.'
    }
    if (Test-TokEq $t '[') {
        Fail-StaticTs $t.Line $t.Col 'Untyped array literals are forbidden in StaticTS; use new Float32Array(n), new Int32Array(n), or new T[n].'
    }
    if (Test-TokEq $t '(') {
        $depth = 0
        $look = 0
        while ($true) {
            $lt = Peek-Tok $P $look
            if ($lt.Kind -eq 'EOF') { break }
            if (Test-TokEq $lt '(') { $depth++ }
            elseif (Test-TokEq $lt ')') {
                $depth--
                if ($depth -eq 0) {
                    if (Test-TokEq (Peek-Tok $P ($look + 1)) '=>') {
                        Fail-StaticTs $t.Line $t.Col 'Arrow functions/closures are forbidden in StaticTS.'
                    }
                    break
                }
            }
            $look++
        }
        $null = Next-Tok $P
        $e = Parse-Expr $P
        $null = Expect-Tok $P ')'
        return [pscustomobject]@{ Kind = 'Paren'; Expr = $e; Line = $t.Line; Col = $t.Col }
    }
    if (Test-TokEq $t 'new') {
        $null = Next-Tok $P
        $typeTok = Next-Tok $P
        if ($typeTok.Kind -ne 'Ident') { Fail-StaticTs $typeTok.Line $typeTok.Col 'Expected class or array type after "new".' }
        if (Test-TokEq (Peek-Tok $P) '[') {
            $null = Next-Tok $P
            $sizeExpr = Parse-Expr $P
            $null = Expect-Tok $P ']'
            return [pscustomobject]@{ Kind = 'NewArray'; ElementName = $typeTok.Value; Size = $sizeExpr; Line = $t.Line; Col = $t.Col }
        }
        $args = Parse-ArgList $P
        if ($script:TypedArrayAliases.ContainsKey($typeTok.Value)) {
            if ($args.Count -ne 1) { Fail-StaticTs $t.Line $t.Col "$($typeTok.Value)(size) requires exactly 1 size argument." }
            return [pscustomobject]@{ Kind = 'NewArray'; ElementName = $script:TypedArrayAliases[$typeTok.Value]; Size = $args[0]; Line = $t.Line; Col = $t.Col }
        }
        return [pscustomobject]@{ Kind = 'New'; ClassName = $typeTok.Value; Args = $args; Line = $t.Line; Col = $t.Col }
    }
    if ($t.Kind -in @('Int', 'Hex', 'Float', 'String')) {
        $null = Next-Tok $P
        return [pscustomobject]@{ Kind = 'Literal'; LitKind = $t.Kind; Value = $t.Value; Line = $t.Line; Col = $t.Col }
    }
    if (Test-TokIn $t @('true', 'false')) {
        $null = Next-Tok $P
        return [pscustomobject]@{ Kind = 'Literal'; LitKind = 'Bool'; Value = ($t.Value -ceq 'true'); Line = $t.Line; Col = $t.Col }
    }
    if (Test-TokEq $t 'null') {
        $null = Next-Tok $P
        return [pscustomobject]@{ Kind = 'Literal'; LitKind = 'Null'; Value = $null; Line = $t.Line; Col = $t.Col }
    }
    if (Test-TokEq $t 'this') {
        $null = Next-Tok $P
        return [pscustomobject]@{ Kind = 'This'; Line = $t.Line; Col = $t.Col }
    }
    if ($t.Kind -eq 'Ident') {
        $null = Next-Tok $P
        if ($t.Value -in @('eval', 'Function')) {
            Fail-StaticTs $t.Line $t.Col "'$($t.Value)' is forbidden in StaticTS."
        }
        if ((Peek-Tok $P).Value -ceq '=>') {
            Fail-StaticTs $t.Line $t.Col 'Arrow functions/closures are forbidden in StaticTS.'
        }
        return [pscustomobject]@{ Kind = 'Ident'; Name = $t.Value; Line = $t.Line; Col = $t.Col }
    }
    Fail-StaticTs $t.Line $t.Col "Unexpected token '$($t.Value)' in expression."
}

# --- Typechecker ---
function Resolve-StaticType($TypeRef, $Catalog) {
    if ($null -eq $TypeRef) { return $null }
    if ($script:ForbiddenTypes.Contains($TypeRef.Name)) {
        Fail-StaticTs $TypeRef.Line $TypeRef.Col "Forbidden type '$($TypeRef.Name)' in StaticTS."
    }
    $base = $null
    if ($script:TypedArrayAliases.ContainsKey($TypeRef.Name)) {
        $elem = $script:BuiltinTypes[$script:TypedArrayAliases[$TypeRef.Name]]
        $base = New-TypeDescriptor -Name "$($elem.Name)[]" -Rank ($elem.Rank + 1) -PsType "$($elem.PsType)[]" -Kind 'Array' -ElementType $elem
    }
    elseif ($script:BuiltinTypes.ContainsKey($TypeRef.Name)) {
        $base = $script:BuiltinTypes[$TypeRef.Name]
    }
    elseif ($Catalog.ContainsKey($TypeRef.Name)) {
        $base = $Catalog[$TypeRef.Name].Type
    }
    else {
        Fail-StaticTs $TypeRef.Line $TypeRef.Col "Unknown type '$($TypeRef.Name)'."
    }
    if ($TypeRef.Rank -gt 0 -and $base.Kind -eq 'Void') {
        Fail-StaticTs $TypeRef.Line $TypeRef.Col 'Cannot form array of void.'
    }
    $cur = $base
    for ($r = 0; $r -lt $TypeRef.Rank; $r++) {
        $cur = New-TypeDescriptor -Name "$($cur.Name)[]" -Rank ($cur.Rank + 1) -PsType "$($cur.PsType)[]" -Kind 'Array' -ElementType $cur
    }
    return $cur
}

function Test-SameStaticType($A, $B) {
    if ($null -eq $A -or $null -eq $B) { return $false }
    return $A.Name -ceq $B.Name -and $A.Rank -eq $B.Rank
}

function Test-IsIntegerType($T) {
    $null -ne $T -and $T.Rank -eq 0 -and $T.Name -in @('i32', 'i64')
}

function Test-IsFloatType($T) {
    $null -ne $T -and $T.Rank -eq 0 -and $T.Name -in @('f32', 'f64')
}

function Test-IsNumericType($T) {
    (Test-IsIntegerType $T) -or (Test-IsFloatType $T)
}

function Test-CanAssign($TargetType, $SourceType, $SourceExpr = $null) {
    if ($null -eq $TargetType -or $null -eq $SourceType) { return $false }
    if ($TargetType.Kind -eq 'Void' -or $SourceType.Kind -eq 'Void') { return $false }
    if (Test-SameStaticType $TargetType $SourceType) { return $true }
    if ($SourceExpr -and $SourceExpr.Kind -eq 'Literal' -and $SourceExpr.LitKind -eq 'Null') {
        return ($TargetType.Kind -in @('Class', 'Array')) -or ($TargetType.Name -ceq 'string')
    }
    if ($TargetType.Name -ceq 'f64' -and $SourceType.Name -in @('i32', 'i64', 'f32')) { return $true }
    if ($TargetType.Name -ceq 'f32' -and $SourceType.Name -ceq 'i32') { return $true }
    if ($TargetType.Name -ceq 'f32' -and $SourceExpr -and $SourceExpr.Kind -eq 'Literal' -and $SourceExpr.LitKind -in @('Int', 'Float')) { return $true }
    if ($TargetType.Name -ceq 'i64' -and $SourceType.Name -ceq 'i32') { return $true }
    return $false
}

function Merge-NumericType($A, $B) {
    if ((Test-SameStaticType $A $B) -and (Test-IsNumericType $A)) { return $A }
    if ($A.Name -ceq 'f64' -or $B.Name -ceq 'f64') { return $script:BuiltinTypes['f64'] }
    if ($A.Name -ceq 'f32' -or $B.Name -ceq 'f32') { return $script:BuiltinTypes['f32'] }
    if ($A.Name -ceq 'i64' -or $B.Name -ceq 'i64') { return $script:BuiltinTypes['i64'] }
    return $script:BuiltinTypes['i32']
}

function Push-Scope($Scopes) {
    $Scopes.Add(@{}) | Out-Null
}

function Pop-Scope($Scopes) {
    $Scopes.RemoveAt($Scopes.Count - 1)
}

function Find-Local($Scopes, [string]$Name) {
    for ($i = $Scopes.Count - 1; $i -ge 0; $i--) {
        if ($Scopes[$i].ContainsKey($Name)) { return $Scopes[$i][$Name] }
    }
    return $null
}

function Assert-AssignableTarget($Expr) {
    if ($Expr.Kind -eq 'Ident') { return 'Local' }
    if ($Expr.Kind -eq 'Member' -and $Expr.MemberKind -eq 'Field') { return 'Field' }
    if ($Expr.Kind -eq 'Member' -and $Expr.Target.Kind -eq 'This') { return 'Field' }
    if ($Expr.Kind -eq 'Member' -and $Expr.Target.StaticType -and $Expr.Target.StaticType.Kind -eq 'Class') { return 'Field' }
    if ($Expr.Kind -eq 'Index') { return 'Index' }
    Fail-StaticTs $Expr.Line $Expr.Col 'Invalid assignment target.'
}

function Check-OverloadMatch($Overloads, $ArgExprs, [int]$Line, [int]$Col, [string]$Label) {
    foreach ($ov in $Overloads) {
        if ($ov.Parameters.Count -ne $ArgExprs.Count) { continue }
        $ok = $true
        for ($i = 0; $i -lt $ArgExprs.Count; $i++) {
            if (-not (Test-CanAssign $ov.Parameters[$i].Type $ArgExprs[$i].StaticType $ArgExprs[$i])) {
                $ok = $false; break
            }
        }
        if ($ok) { return $ov }
    }
    $got = ($ArgExprs | ForEach-Object { $_.StaticType.Name }) -join ', '
    Fail-StaticTs $Line $Col "No matching overload for $Label($got)."
}

function Check-Expr($Expr, $Ctx) {
    $cat = $Ctx.Catalog
    switch ($Expr.Kind) {
        'Paren' {
            $t = Check-Expr $Expr.Expr $Ctx
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $t -Force
            return $t
        }
        'Literal' {
            $t = switch ($Expr.LitKind) {
                'Int' { $script:BuiltinTypes['i32'] }
                'Hex' { $script:BuiltinTypes['i32'] }
                'Float' { $script:BuiltinTypes['f64'] }
                'String' { $script:BuiltinTypes['string'] }
                'Bool' { $script:BuiltinTypes['boolean'] }
                'Null' { [pscustomobject]@{ Name = 'null'; Rank = 0; PsType = 'null'; Kind = 'Null'; ElementType = $null } }
            }
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $t -Force
            return $t
        }
        'This' {
            if ($null -eq $Ctx.CurrentClass -or $Ctx.IsStaticMethod) {
                Fail-StaticTs $Expr.Line $Expr.Col "'this' is only valid inside instance methods and constructors."
            }
            $t = $Ctx.CurrentClass.Type
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $t -Force
            return $t
        }
        'Ident' {
            $local = Find-Local $Ctx.Scopes $Expr.Name
            if ($null -ne $local) {
                $Expr | Add-Member -NotePropertyName IdentKind -NotePropertyValue 'Local' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $local.Type -Force
                return $local.Type
            }
            if ($Expr.Name -ceq 'Math' -or $Expr.Name -ceq 'IntPtr') {
                $t = [pscustomobject]@{ Name = $Expr.Name; Rank = 0; PsType = $Expr.Name; Kind = 'StaticNamespace'; ElementType = $null }
                $Expr | Add-Member -NotePropertyName IdentKind -NotePropertyValue 'Namespace' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $t -Force
                return $t
            }
            if ($cat.ContainsKey($Expr.Name)) {
                $entry = $cat[$Expr.Name]
                $Expr | Add-Member -NotePropertyName IdentKind -NotePropertyValue 'TypeRef' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $entry.Type -Force
                return $entry.Type
            }
            Fail-StaticTs $Expr.Line $Expr.Col "Undeclared identifier '$($Expr.Name)'."
        }
        'New' {
            if (-not $cat.ContainsKey($Expr.ClassName) -or $cat[$Expr.ClassName].Kind -ne 'Class') {
                Fail-StaticTs $Expr.Line $Expr.Col "Unknown class '$($Expr.ClassName)' in new expression."
            }
            $cls = $cat[$Expr.ClassName]
            foreach ($a in $Expr.Args) { $null = Check-Expr $a $Ctx }
            if ($cls.Constructors.Count -eq 0) {
                if ($Expr.Args.Count -ne 0) {
                    Fail-StaticTs $Expr.Line $Expr.Col "Class '$($Expr.ClassName)' has no constructor taking $($Expr.Args.Count) arguments."
                }
            }
            else {
                $null = Check-OverloadMatch $cls.Constructors $Expr.Args $Expr.Line $Expr.Col "new $($Expr.ClassName)"
            }
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $cls.Type -Force
            return $cls.Type
        }
        'NewArray' {
            $sizeT = Check-Expr $Expr.Size $Ctx
            if (-not (Test-IsIntegerType $sizeT)) {
                Fail-StaticTs $Expr.Line $Expr.Col 'Array size must be an integer.'
            }
            $elemType = Resolve-StaticType ([pscustomobject]@{ Name = $Expr.ElementName; Rank = 0; Line = $Expr.Line; Col = $Expr.Col }) $cat
            $arrType = New-TypeDescriptor -Name "$($elemType.Name)[]" -Rank ($elemType.Rank + 1) -PsType "$($elemType.PsType)[]" -Kind 'Array' -ElementType $elemType
            $Expr | Add-Member -NotePropertyName ElementStaticType -NotePropertyValue $elemType -Force
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $arrType -Force
            return $arrType
        }
        'Member' {
            $targetT = Check-Expr $Expr.Target $Ctx
            if ($Expr.Target.Kind -eq 'Ident' -and $Expr.Target.IdentKind -eq 'TypeRef') {
                $cls = $cat[$targetT.Name]
                if ($cls.Kind -eq 'Enum') {
                    if (-not $cls.EnumMembers.Contains($Expr.Name)) {
                        Fail-StaticTs $Expr.Line $Expr.Col "Enum '$($cls.Name)' has no member '$($Expr.Name)'."
                    }
                    $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'EnumMember' -Force
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $cls.Type -Force
                    return $cls.Type
                }
                if ($cls.Methods.ContainsKey($Expr.Name)) {
                    $staticOps = @($cls.Methods[$Expr.Name] | Where-Object { $_.IsStatic })
                    if ($staticOps.Count -gt 0) {
                        $mt = [pscustomobject]@{ Name = "$($cls.Name).$($Expr.Name)"; Rank = 0; PsType = ''; Kind = 'MethodGroup'; Overloads = $staticOps }
                        $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'StaticMethodGroup' -Force
                        $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $mt -Force
                        return $mt
                    }
                }
                Fail-StaticTs $Expr.Line $Expr.Col "Class '$($cls.Name)' has no static member '$($Expr.Name)'."
            }
            if ($targetT.Kind -eq 'StaticNamespace') {
                if ($targetT.Name -ceq 'IntPtr' -and $Expr.Name -ceq 'Zero') {
                    $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'IntPtrZero' -Force
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $script:BuiltinTypes['IntPtr'] -Force
                    return $script:BuiltinTypes['IntPtr']
                }
                if ($targetT.Name -ceq 'Math') {
                    $f64 = $script:BuiltinTypes['f64']
                    $ops = switch ($Expr.Name) {
                        { $_ -in @('abs', 'Abs', 'floor', 'Floor', 'ceil', 'Ceiling', 'round', 'Round', 'sqrt', 'Sqrt', 'sin', 'Sin', 'cos', 'Cos', 'trunc', 'Truncate') } {
                            @([pscustomobject]@{ Name = $Expr.Name; ReturnType = $f64; Parameters = @([pscustomobject]@{ Name = 'x'; Type = $f64 }); IsStatic = $true })
                        }
                        { $_ -in @('min', 'Min', 'max', 'Max') } {
                            @([pscustomobject]@{ Name = $Expr.Name; ReturnType = $f64; Parameters = @([pscustomobject]@{ Name = 'a'; Type = $f64 }, [pscustomobject]@{ Name = 'b'; Type = $f64 }); IsStatic = $true })
                        }
                        'clamp' {
                            @([pscustomobject]@{ Name = 'Clamp'; ReturnType = $f64; Parameters = @([pscustomobject]@{ Name = 'v'; Type = $f64 }, [pscustomobject]@{ Name = 'lo'; Type = $f64 }, [pscustomobject]@{ Name = 'hi'; Type = $f64 }); IsStatic = $true })
                        }
                        default { $null }
                    }
                    if ($ops) {
                        $mt = [pscustomobject]@{ Name = "Math.$($Expr.Name)"; Rank = 0; PsType = ''; Kind = 'MethodGroup'; Overloads = $ops }
                        $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'MathMethodGroup' -Force
                        $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $mt -Force
                        return $mt
                    }
                }
                Fail-StaticTs $Expr.Line $Expr.Col "Unknown static member '$($targetT.Name).$($Expr.Name)'."
            }
            if ($targetT.Kind -eq 'Array' -and $Expr.Name -ceq 'length') {
                $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'Length' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $script:BuiltinTypes['i32'] -Force
                return $script:BuiltinTypes['i32']
            }
            if ($targetT.Name -ceq 'string' -and $Expr.Name -ceq 'length') {
                $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'Length' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $script:BuiltinTypes['i32'] -Force
                return $script:BuiltinTypes['i32']
            }
            if ($targetT.Kind -eq 'Class') {
                $cls = $cat[$targetT.Name]
                if ($cls.Fields.ContainsKey($Expr.Name)) {
                    $ft = $cls.Fields[$Expr.Name].Type
                    $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'Field' -Force
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $ft -Force
                    return $ft
                }
                if ($cls.Methods.ContainsKey($Expr.Name)) {
                    $instOps = @($cls.Methods[$Expr.Name] | Where-Object { -not $_.IsStatic })
                    if ($instOps.Count -gt 0) {
                        $mt = [pscustomobject]@{ Name = "$($cls.Name).$($Expr.Name)"; Rank = 0; PsType = ''; Kind = 'MethodGroup'; Overloads = $instOps }
                        $Expr | Add-Member -NotePropertyName MemberKind -NotePropertyValue 'InstanceMethodGroup' -Force
                        $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $mt -Force
                        return $mt
                    }
                }
            }
            Fail-StaticTs $Expr.Line $Expr.Col "Type '$($targetT.Name)' has no accessible member '$($Expr.Name)'."
        }
        'Index' {
            $arrT = Check-Expr $Expr.Target $Ctx
            $idxT = Check-Expr $Expr.Index $Ctx
            if ($arrT.Kind -ne 'Array') { Fail-StaticTs $Expr.Line $Expr.Col "Cannot index non-array type '$($arrT.Name)'." }
            if (-not (Test-IsIntegerType $idxT)) { Fail-StaticTs $Expr.Line $Expr.Col 'Array index must be an integer.' }
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $arrT.ElementType -Force
            return $arrT.ElementType
        }
        'Call' {
            if ($Expr.Callee.Kind -eq 'Ident' -and $script:BuiltinTypes.ContainsKey($Expr.Callee.Name)) {
                $castTarget = $script:BuiltinTypes[$Expr.Callee.Name]
                if ($Expr.Args.Count -ne 1) { Fail-StaticTs $Expr.Line $Expr.Col "Scalar conversion $($Expr.Callee.Name)(x) expects 1 argument." }
                $null = Check-Expr $Expr.Args[0] $Ctx
                $Expr | Add-Member -NotePropertyName CallKind -NotePropertyValue 'ScalarCast' -Force
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $castTarget -Force
                return $castTarget
            }
            $calleeT = Check-Expr $Expr.Callee $Ctx
            if ($calleeT.Kind -ne 'MethodGroup') {
                Fail-StaticTs $Expr.Line $Expr.Col 'Target is not a typed class/static method.'
            }
            foreach ($a in $Expr.Args) { $null = Check-Expr $a $Ctx }
            $matched = Check-OverloadMatch $calleeT.Overloads $Expr.Args $Expr.Line $Expr.Col $calleeT.Name
            $ret = $matched.ReturnType
            if ($Expr.Callee.MemberKind -eq 'MathMethodGroup' -and $Expr.Callee.Name -in @('min', 'Min', 'max', 'Max', 'abs', 'Abs', 'clamp')) {
                $argNumeric = $Expr.Args[0].StaticType
                for ($k = 1; $k -lt $Expr.Args.Count; $k++) {
                    $argNumeric = Merge-NumericType $argNumeric $Expr.Args[$k].StaticType
                }
                if (Test-IsNumericType $argNumeric) { $ret = $argNumeric }
            }
            $Expr | Add-Member -NotePropertyName CallKind -NotePropertyValue $Expr.Callee.MemberKind -Force
            $Expr | Add-Member -NotePropertyName ResolvedMethod -NotePropertyValue $matched -Force
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $ret -Force
            return $ret
        }
        'Cast' {
            $null = Check-Expr $Expr.Expr $Ctx
            $t = Resolve-StaticType $Expr.TypeRef $cat
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $t -Force
            return $t
        }
        'Unary' {
            $et = Check-Expr $Expr.Expr $Ctx
            switch ($Expr.Op) {
                '!' {
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $script:BuiltinTypes['boolean'] -Force
                    return $script:BuiltinTypes['boolean']
                }
                '~' {
                    if (-not (Test-IsIntegerType $et)) { Fail-StaticTs $Expr.Line $Expr.Col 'Bitwise "~" requires integer operand.' }
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $et -Force
                    return $et
                }
                { $_ -in @('++', '--') } {
                    $null = Assert-AssignableTarget $Expr.Expr
                    if (-not (Test-IsNumericType $et)) { Fail-StaticTs $Expr.Line $Expr.Col "'$($Expr.Op)' requires numeric operand." }
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $et -Force
                    return $et
                }
                default {
                    if (-not (Test-IsNumericType $et)) { Fail-StaticTs $Expr.Line $Expr.Col "Unary '$($Expr.Op)' requires numeric operand." }
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $et -Force
                    return $et
                }
            }
        }
        'Binary' {
            $lt = Check-Expr $Expr.Left $Ctx
            $rt = Check-Expr $Expr.Right $Ctx
            switch ($Expr.Op) {
                { $_ -in @('&&', '||') } {
                    $res = $script:BuiltinTypes['boolean']
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                    return $res
                }
                { $_ -in @('===', '!==', '==', '!=', '<', '<=', '>', '>=') } {
                    if ($Expr.Op -in @('===', '!==', '==', '!=') -and (($lt.Kind -eq 'Null' -and $rt.Kind -in @('Class', 'Array')) -or ($rt.Kind -eq 'Null' -and $lt.Kind -in @('Class', 'Array')) -or ($lt.Name -ceq 'string' -and $rt.Kind -eq 'Null') -or ($rt.Name -ceq 'string' -and $lt.Kind -eq 'Null'))) {
                        # nullable reference comparison allowed
                    }
                    elseif ($lt.Name -ceq 'string' -and $rt.Name -ceq 'string') {
                        # string comparison allowed
                    }
                    elseif ((Test-IsNumericType $lt) -and (Test-IsNumericType $rt)) {
                        # numeric comparison allowed
                    }
                    elseif (Test-SameStaticType $lt $rt) {
                        # same enum/bool/IntPtr/object ref equality allowed
                    }
                    else {
                        Fail-StaticTs $Expr.Line $Expr.Col "Incompatible operands for '$($Expr.Op)': $($lt.Name) and $($rt.Name)."
                    }
                    $res = $script:BuiltinTypes['boolean']
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                    return $res
                }
                { $_ -in @('&', '|', '^', '<<', '>>') } {
                    if (-not ((Test-IsIntegerType $lt) -and (Test-IsIntegerType $rt))) {
                        Fail-StaticTs $Expr.Line $Expr.Col "Bitwise operator '$($Expr.Op)' requires integer operands."
                    }
                    $res = if ($lt.Name -ceq 'i64' -or $rt.Name -ceq 'i64') { $script:BuiltinTypes['i64'] } else { $script:BuiltinTypes['i32'] }
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                    return $res
                }
                '+' {
                    if ($lt.Name -ceq 'string' -or $rt.Name -ceq 'string') {
                        $res = $script:BuiltinTypes['string']
                        $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                        return $res
                    }
                    if (-not ((Test-IsNumericType $lt) -and (Test-IsNumericType $rt))) {
                        Fail-StaticTs $Expr.Line $Expr.Col "Incompatible '+' operands: $($lt.Name) and $($rt.Name)."
                    }
                    $res = Merge-NumericType $lt $rt
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                    return $res
                }
                { $_ -in @('-', '*', '/', '%') } {
                    if (-not ((Test-IsNumericType $lt) -and (Test-IsNumericType $rt))) {
                        Fail-StaticTs $Expr.Line $Expr.Col "Operator '$($Expr.Op)' requires numeric operands, got $($lt.Name) and $($rt.Name)."
                    }
                    if ($Expr.Op -ceq '/') {
                        $res = if ($lt.Name -ceq 'f32' -and $rt.Name -ceq 'f32') { $script:BuiltinTypes['f32'] } else { $script:BuiltinTypes['f64'] }
                    }
                    else {
                        $res = Merge-NumericType $lt $rt
                    }
                    $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $res -Force
                    return $res
                }
            }
        }
        'Ternary' {
            $null = Check-Expr $Expr.Cond $Ctx
            $tt = Check-Expr $Expr.Then $Ctx
            $et = Check-Expr $Expr.Else $Ctx
            if (Test-SameStaticType $tt $et) {
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $tt -Force
                return $tt
            }
            if ((Test-IsNumericType $tt) -and (Test-IsNumericType $et)) {
                $m = Merge-NumericType $tt $et
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $m -Force
                return $m
            }
            if ($tt.Kind -eq 'Null' -and ($et.Kind -in @('Class', 'Array') -or $et.Name -ceq 'string')) {
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $et -Force
                return $et
            }
            if ($et.Kind -eq 'Null' -and ($tt.Kind -in @('Class', 'Array') -or $tt.Name -ceq 'string')) {
                $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $tt -Force
                return $tt
            }
            Fail-StaticTs $Expr.Line $Expr.Col "Ternary branches have incompatible types '$($tt.Name)' and '$($et.Name)'."
        }
        'Assign' {
            $lt = Check-Expr $Expr.Left $Ctx
            $kind = Assert-AssignableTarget $Expr.Left
            $rt = Check-Expr $Expr.Right $Ctx
            if ($kind -eq 'Local') {
                $loc = Find-Local $Ctx.Scopes $Expr.Left.Name
                if ($loc.IsConst) { Fail-StaticTs $Expr.Line $Expr.Col "Cannot reassign const '$($Expr.Left.Name)'." }
            }
            if ($Expr.Op -ceq '=') {
                if (-not (Test-CanAssign $lt $rt $Expr.Right)) {
                    Fail-StaticTs $Expr.Line $Expr.Col "Cannot assign '$($rt.Name)' to '$($lt.Name)'."
                }
            }
            elseif ($Expr.Op -ceq '+=') {
                if ($lt.Name -ceq 'string') {
                    # string append allowed
                }
                elseif (-not ((Test-IsNumericType $lt) -and (Test-IsNumericType $rt) -and (Test-CanAssign $lt $rt $Expr.Right))) {
                    Fail-StaticTs $Expr.Line $Expr.Col "Incompatible '+=' assignment: '$($lt.Name)' and '$($rt.Name)'."
                }
            }
            elseif ($Expr.Op -in @('|=', '&=')) {
                if (-not ((Test-IsIntegerType $lt) -and (Test-IsIntegerType $rt))) {
                    Fail-StaticTs $Expr.Line $Expr.Col "Bitwise assignment '$($Expr.Op)' requires integer operands."
                }
            }
            else {
                if (-not ((Test-IsNumericType $lt) -and (Test-IsNumericType $rt))) {
                    Fail-StaticTs $Expr.Line $Expr.Col "Numeric assignment '$($Expr.Op)' requires numeric operands."
                }
            }
            $Expr | Add-Member -NotePropertyName StaticType -NotePropertyValue $lt -Force
            return $lt
        }
    }
    Fail-StaticTs $Expr.Line $Expr.Col "Unsupported AST expression kind '$($Expr.Kind)'."
}

function Check-Stmt($Stmt, $Ctx) {
    switch ($Stmt.Kind) {
        'Empty' { return }
        'Break' { return }
        'Continue' { return }
        'Block' {
            Push-Scope $Ctx.Scopes
            try {
                foreach ($s in $Stmt.Statements) { Check-Stmt $s $Ctx }
            }
            finally { Pop-Scope $Ctx.Scopes }
        }
        'VarDecl' {
            $declType = if ($Stmt.TypeRef) { Resolve-StaticType $Stmt.TypeRef $Ctx.Catalog } else { $null }
            if ($declType -and $declType.Kind -eq 'Void') {
                Fail-StaticTs $Stmt.Line $Stmt.Col "Variable '$($Stmt.Name)' cannot have type void."
            }
            $initType = if ($Stmt.Init) { Check-Expr $Stmt.Init $Ctx } else { $null }
            if ($null -eq $declType) {
                if ($null -eq $initType -or $initType.Kind -in @('Null', 'Void', 'MethodGroup', 'StaticNamespace')) {
                    Fail-StaticTs $Stmt.Line $Stmt.Col "Cannot infer strict static type for '$($Stmt.Name)'; add ': Type'."
                }
                $declType = $initType
            }
            elseif ($initType) {
                if (-not (Test-CanAssign $declType $initType $Stmt.Init)) {
                    Fail-StaticTs $Stmt.Line $Stmt.Col "Cannot initialize '$($declType.Name)' with '$($initType.Name)'."
                }
            }
            $top = $Ctx.Scopes[$Ctx.Scopes.Count - 1]
            if ($top.ContainsKey($Stmt.Name)) {
                Fail-StaticTs $Stmt.Line $Stmt.Col "Duplicate local variable '$($Stmt.Name)'."
            }
            $top[$Stmt.Name] = [pscustomobject]@{ Name = $Stmt.Name; Type = $declType; IsConst = $Stmt.IsConst }
            $Stmt | Add-Member -NotePropertyName ResolvedType -NotePropertyValue $declType -Force
        }
        'ExprStmt' {
            $null = Check-Expr $Stmt.Expr $Ctx
        }
        'If' {
            $null = Check-Expr $Stmt.Cond $Ctx
            Check-Stmt $Stmt.Then $Ctx
            if ($Stmt.Else) { Check-Stmt $Stmt.Else $Ctx }
        }
        'While' {
            $null = Check-Expr $Stmt.Cond $Ctx
            Check-Stmt $Stmt.Body $Ctx
        }
        'For' {
            Push-Scope $Ctx.Scopes
            try {
                if ($Stmt.Init) {
                    if ($Stmt.Init.Kind -eq 'VarDecl') { Check-Stmt $Stmt.Init $Ctx }
                    else { $null = Check-Expr $Stmt.Init $Ctx }
                }
                if ($Stmt.Cond) { $null = Check-Expr $Stmt.Cond $Ctx }
                if ($Stmt.Step) { $null = Check-Expr $Stmt.Step $Ctx }
                Check-Stmt $Stmt.Body $Ctx
            }
            finally { Pop-Scope $Ctx.Scopes }
        }
        'Switch' {
            $tt = Check-Expr $Stmt.Target $Ctx
            foreach ($c in $Stmt.Cases) {
                $lt = Check-Expr $c.Label $Ctx
                if (-not (Test-CanAssign $tt $lt $c.Label)) {
                    Fail-StaticTs $c.Line $c.Col "Switch case label '$($lt.Name)' does not match '$($tt.Name)'."
                }
                Push-Scope $Ctx.Scopes
                try {
                    foreach ($cs in $c.Statements) { Check-Stmt $cs $Ctx }
                }
                finally { Pop-Scope $Ctx.Scopes }
            }
            if ($Stmt.Default) {
                Push-Scope $Ctx.Scopes
                try {
                    foreach ($ds in $Stmt.Default) { Check-Stmt $ds $Ctx }
                }
                finally { Pop-Scope $Ctx.Scopes }
            }
        }
        'Return' {
            $ret = $Ctx.ReturnType
            if ($null -eq $Stmt.Value) {
                if ($ret.Kind -ne 'Void') {
                    Fail-StaticTs $Stmt.Line $Stmt.Col "Missing return value for method returning '$($ret.Name)'."
                }
                return
            }
            if ($ret.Kind -eq 'Void') {
                Fail-StaticTs $Stmt.Line $Stmt.Col 'Void method/constructor cannot return a value.'
            }
            $vt = Check-Expr $Stmt.Value $Ctx
            if (-not (Test-CanAssign $ret $vt $Stmt.Value)) {
                Fail-StaticTs $Stmt.Line $Stmt.Col "Cannot return '$($vt.Name)' from method returning '$($ret.Name)'."
            }
        }
        default { Fail-StaticTs $Stmt.Line $Stmt.Col "Unsupported statement '$($Stmt.Kind)'." }
    }
}

function Invoke-StaticTsCheck($Program, $Catalog) {
    foreach ($imp in $Program.Imports) {
        foreach ($n in $imp.Names) {
            if (-not $Catalog.ContainsKey($n.Name)) {
                Fail-StaticTs $n.Line $n.Col "Imported symbol '$($n.Name)' was not found in referenced declarations."
            }
        }
    }
    # Pass 1: register enums and class stubs
    foreach ($d in $Program.Declarations) {
        if ($Catalog.ContainsKey($d.Name)) {
            Fail-StaticTs $d.Line $d.Col "Duplicate type declaration '$($d.Name)'."
        }
        if ($d.Kind -eq 'Enum') {
            $desc = New-TypeDescriptor -Name $d.Name -PsType $d.Name -Kind 'Enum'
            $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($m in $d.Members) { [void]$set.Add($m.Name) }
            $Catalog[$d.Name] = [pscustomobject]@{
                Name = $d.Name; Kind = 'Enum'; Type = $desc; EnumMembers = $set; Ast = $d; IsExternal = $false
            }
        }
        else {
            $desc = New-TypeDescriptor -Name $d.Name -PsType $d.Name -Kind 'Class'
            $Catalog[$d.Name] = [pscustomobject]@{
                Name = $d.Name; Kind = 'Class'; Type = $desc; Fields = @{}; Methods = @{}; Constructors = @(); Ast = $d; IsExternal = $false
            }
        }
    }
    # Pass 2: resolve field/method/ctor signatures
    foreach ($d in $Program.Declarations) {
        if ($d.Kind -ne 'Class') { continue }
        $cls = $Catalog[$d.Name]
        foreach ($f in $d.Fields) {
            $ft = Resolve-StaticType $f.TypeRef $Catalog
            if ($ft.Kind -eq 'Void') { Fail-StaticTs $f.Line $f.Col "Field '$($f.Name)' cannot be void." }
            $f | Add-Member -NotePropertyName ResolvedType -NotePropertyValue $ft -Force
            $cls.Fields[$f.Name] = [pscustomobject]@{ Name = $f.Name; Type = $ft; IsStatic = $false }
        }
        foreach ($c in $d.Constructors) {
            $ps = @()
            foreach ($p in $c.Parameters) {
                $pt = Resolve-StaticType $p.TypeRef $Catalog
                $p | Add-Member -NotePropertyName ResolvedType -NotePropertyValue $pt -Force
                $ps += [pscustomobject]@{ Name = $p.Name; Type = $pt }
            }
            $cls.Constructors += [pscustomobject]@{ Parameters = $ps; Ast = $c }
        }
        foreach ($m in $d.Methods) {
            $ps = @()
            foreach ($p in $m.Parameters) {
                $pt = Resolve-StaticType $p.TypeRef $Catalog
                $p | Add-Member -NotePropertyName ResolvedType -NotePropertyValue $pt -Force
                $ps += [pscustomobject]@{ Name = $p.Name; Type = $pt }
            }
            $rt = Resolve-StaticType $m.ReturnTypeRef $Catalog
            $m | Add-Member -NotePropertyName ResolvedReturnType -NotePropertyValue $rt -Force
            if (-not $cls.Methods.ContainsKey($m.Name)) { $cls.Methods[$m.Name] = @() }
            $cls.Methods[$m.Name] += [pscustomobject]@{ Name = $m.Name; ReturnType = $rt; Parameters = $ps; IsStatic = $m.IsStatic; Ast = $m }
        }
    }
    # Pass 3: check bodies
    foreach ($d in $Program.Declarations) {
        if ($d.Kind -ne 'Class') { continue }
        $cls = $Catalog[$d.Name]
        foreach ($f in $d.Fields) {
            if ($f.Init) {
                $scopes = [System.Collections.Generic.List[hashtable]]::new()
                $ctx = [pscustomobject]@{ Catalog = $Catalog; CurrentClass = $cls; IsStaticMethod = $false; ReturnType = $f.ResolvedType; Scopes = $scopes }
                $it = Check-Expr $f.Init $ctx
                if (-not (Test-CanAssign $f.ResolvedType $it $f.Init)) {
                    Fail-StaticTs $f.Line $f.Col "Cannot initialize field '$($f.Name)' ($($f.ResolvedType.Name)) with '$($it.Name)'."
                }
            }
        }
        foreach ($c in $d.Constructors) {
            $scopes = [System.Collections.Generic.List[hashtable]]::new()
            Push-Scope $scopes
            foreach ($p in $c.Parameters) {
                $scopes[0][$p.Name] = [pscustomobject]@{ Name = $p.Name; Type = $p.ResolvedType; IsConst = $false }
            }
            $ctx = [pscustomobject]@{ Catalog = $Catalog; CurrentClass = $cls; IsStaticMethod = $false; ReturnType = $script:BuiltinTypes['void']; Scopes = $scopes }
            Check-Stmt $c.Body $ctx
            Pop-Scope $scopes
        }
        foreach ($m in $d.Methods) {
            $scopes = [System.Collections.Generic.List[hashtable]]::new()
            Push-Scope $scopes
            foreach ($p in $m.Parameters) {
                $scopes[0][$p.Name] = [pscustomobject]@{ Name = $p.Name; Type = $p.ResolvedType; IsConst = $false }
            }
            $ctx = [pscustomobject]@{ Catalog = $Catalog; CurrentClass = $cls; IsStaticMethod = $m.IsStatic; ReturnType = $m.ResolvedReturnType; Scopes = $scopes }
            Check-Stmt $m.Body $ctx
            Pop-Scope $scopes
        }
    }
}

# --- PowerShell Emitter ---
function Convert-ToPsStringLiteral([string]$Value) {
    "'" + $Value.Replace("'", "''") + "'"
}

function Convert-ToPsHexInt([string]$HexText) {
    $u = [Convert]::ToUInt32($HexText.Substring(2), 16)
    $bytes = [BitConverter]::GetBytes($u)
    return ([string][BitConverter]::ToInt32($bytes, 0))
}

function Emit-Expr($Expr, $EmitCtx, [System.Collections.Generic.List[string]]$PreStmts) {
    switch ($Expr.Kind) {
        'Paren' {
            $inner = Emit-Expr $Expr.Expr $EmitCtx $PreStmts
            return "($inner)"
        }
        'Literal' {
            switch ($Expr.LitKind) {
                'Int' { return $Expr.Value }
                'Hex' { return (Convert-ToPsHexInt $Expr.Value) }
                'Float' { return $Expr.Value }
                'String' { return (Convert-ToPsStringLiteral $Expr.Value) }
                'Bool' { return $(if ($Expr.Value) { '$true' } else { '$false' }) }
                'Null' { return '$null' }
            }
        }
        'This' { return '$this' }
        'Ident' {
            if ($Expr.IdentKind -eq 'Local') { return ('$' + $Expr.Name) }
            if ($Expr.IdentKind -eq 'TypeRef') { return ("[$($Expr.StaticType.PsType)]") }
            return $Expr.Name
        }
        'New' {
            $argStrs = @()
            foreach ($a in $Expr.Args) { $argStrs += (Emit-Expr $a $EmitCtx $PreStmts) }
            return "[$($Expr.ClassName)]::new($($argStrs -join ', '))"
        }
        'NewArray' {
            $s = Emit-Expr $Expr.Size $EmitCtx $PreStmts
            return "[$($Expr.ElementStaticType.PsType)[]]::new($s)"
        }
        'Member' {
            $tStr = Emit-Expr $Expr.Target $EmitCtx $PreStmts
            switch ($Expr.MemberKind) {
                'EnumMember' { return "${tStr}::$($Expr.Name)" }
                'IntPtrZero' { return '[IntPtr]::Zero' }
                'Length' { return "$tStr.Length" }
                'Field' { return "$tStr.$($Expr.Name)" }
                default { return "$tStr.$($Expr.Name)" }
            }
        }
        'Index' {
            $tStr = Emit-Expr $Expr.Target $EmitCtx $PreStmts
            $iStr = Emit-Expr $Expr.Index $EmitCtx $PreStmts
            return "${tStr}[$iStr]"
        }
        'Call' {
            $argStrs = @()
            for ($i = 0; $i -lt $Expr.Args.Count; $i++) {
                $aStr = Emit-Expr $Expr.Args[$i] $EmitCtx $PreStmts
                $argStrs += $aStr
            }
            if ($Expr.CallKind -eq 'ScalarCast') {
                return "([$($Expr.StaticType.PsType)]($($argStrs[0])))"
            }
            if ($Expr.CallKind -eq 'MathMethodGroup') {
                $fn = switch ($Expr.Callee.Name) {
                    { $_ -in @('abs', 'Abs') } { 'Abs' }
                    { $_ -in @('floor', 'Floor') } { 'Floor' }
                    { $_ -in @('ceil', 'Ceiling') } { 'Ceiling' }
                    { $_ -in @('round', 'Round') } { 'Round' }
                    { $_ -in @('sqrt', 'Sqrt') } { 'Sqrt' }
                    { $_ -in @('sin', 'Sin') } { 'Sin' }
                    { $_ -in @('cos', 'Cos') } { 'Cos' }
                    { $_ -in @('trunc', 'Truncate') } { 'Truncate' }
                    { $_ -in @('min', 'Min') } { 'Min' }
                    { $_ -in @('max', 'Max') } { 'Max' }
                    'clamp' { 'Clamp' }
                }
                return "[Math]::$fn($($argStrs -join ', '))"
            }
            if ($Expr.CallKind -eq 'StaticMethodGroup') {
                $clsStr = Emit-Expr $Expr.Callee.Target $EmitCtx $PreStmts
                return "${clsStr}::$($Expr.Callee.Name)($($argStrs -join ', '))"
            }
            $recvStr = Emit-Expr $Expr.Callee.Target $EmitCtx $PreStmts
            return "$recvStr.$($Expr.Callee.Name)($($argStrs -join ', '))"
        }
        'Cast' {
            $inner = Emit-Expr $Expr.Expr $EmitCtx $PreStmts
            return "([$($Expr.StaticType.PsType)]($inner))"
        }
        'Unary' {
            $inner = Emit-Expr $Expr.Expr $EmitCtx $PreStmts
            switch ($Expr.Op) {
                '!' { return "(-not ($inner))" }
                '-' { return "(-($inner))" }
                '+' { return $inner }
                '~' { return "(-bnot ($inner))" }
                '++' { return $(if ($Expr.Prefix) { "++$inner" } else { "${inner}++" }) }
                '--' { return $(if ($Expr.Prefix) { "--$inner" } else { "${inner}--" }) }
            }
        }
        'Binary' {
            $lStr = Emit-Expr $Expr.Left $EmitCtx $PreStmts
            $rStr = Emit-Expr $Expr.Right $EmitCtx $PreStmts
            $psOp = switch ($Expr.Op) {
                '===' { if ($Expr.Left.StaticType.Name -ceq 'string') { '-ceq' } else { '-eq' } }
                '=='  { if ($Expr.Left.StaticType.Name -ceq 'string') { '-ceq' } else { '-eq' } }
                '!==' { if ($Expr.Left.StaticType.Name -ceq 'string') { '-cne' } else { '-ne' } }
                '!='  { if ($Expr.Left.StaticType.Name -ceq 'string') { '-cne' } else { '-ne' } }
                '<'   { '-lt' }
                '<='  { '-le' }
                '>'   { '-gt' }
                '>='  { '-ge' }
                '&&'  { '-and' }
                '||'  { '-or' }
                '&'   { '-band' }
                '|'   { '-bor' }
                '^'   { '-bxor' }
                '<<'  { '-shl' }
                '>>'  { '-shr' }
                default { $Expr.Op }
            }
            if ($Expr.Op -ceq '/' -and (Test-IsIntegerType $Expr.Left.StaticType) -and (Test-IsIntegerType $Expr.Right.StaticType)) {
                return "(([double]($lStr)) / ([double]($rStr)))"
            }
            return "(($lStr) $psOp ($rStr))"
        }
        'Ternary' {
            $tmp = '$__ts_tmp_' + $EmitCtx.NextId
            $EmitCtx.NextId++
            $condPre = [System.Collections.Generic.List[string]]::new()
            $condStr = Emit-Expr $Expr.Cond $EmitCtx $condPre
            foreach ($ps in $condPre) { $PreStmts.Add($ps) }
            $thenPre = [System.Collections.Generic.List[string]]::new()
            $thenStr = Emit-Expr $Expr.Then $EmitCtx $thenPre
            $elsePre = [System.Collections.Generic.List[string]]::new()
            $elseStr = Emit-Expr $Expr.Else $EmitCtx $elsePre
            $tType = $Expr.StaticType.PsType
            $PreStmts.Add("[$tType] $tmp = $(if ($Expr.StaticType.Kind -eq 'Primitive' -and $Expr.StaticType.Name -ne 'string' -and $Expr.StaticType.Name -ne 'IntPtr') { '0' } else { '$null' })")
            $PreStmts.Add("if ($condStr) {")
            foreach ($ps in $thenPre) { $PreStmts.Add("    $ps") }
            $PreStmts.Add("    $tmp = $thenStr")
            $PreStmts.Add("} else {")
            foreach ($ps in $elsePre) { $PreStmts.Add("    $ps") }
            $PreStmts.Add("    $tmp = $elseStr")
            $PreStmts.Add("}")
            return $tmp
        }
        'Assign' {
            $lStr = Emit-Expr $Expr.Left $EmitCtx $PreStmts
            $rStr = Emit-Expr $Expr.Right $EmitCtx $PreStmts
            $op = switch ($Expr.Op) {
                '|=' { '-bor=' }
                '&=' { '-band=' }
                default { $Expr.Op }
            }
            if ($op -in @('-bor=', '-band=')) {
                $bOp = if ($op -ceq '-bor=') { '-bor' } else { '-band' }
                return "$lStr = (($lStr) $bOp ($rStr))"
            }
            return "$lStr $op $rStr"
        }
    }
}

function Emit-Indent([int]$Depth) { '    ' * $Depth }

function Emit-BlockLines($Block, $EmitCtx, [int]$Depth, [System.Collections.Generic.List[string]]$Lines) {
    foreach ($s in $Block.Statements) {
        Emit-StmtLines $s $EmitCtx $Depth $Lines
    }
}

function Emit-StmtLines($Stmt, $EmitCtx, [int]$Depth, [System.Collections.Generic.List[string]]$Lines) {
    $ind = Emit-Indent $Depth
    $pre = [System.Collections.Generic.List[string]]::new()
    switch ($Stmt.Kind) {
        'Empty' { return }
        'Break' { $Lines.Add("${ind}break"); return }
        'Continue' { $Lines.Add("${ind}continue"); return }
        'Block' {
            $Lines.Add("${ind}if (`$true) {")
            Emit-BlockLines $Stmt $EmitCtx ($Depth + 1) $Lines
            $Lines.Add("${ind}}")
        }
        'VarDecl' {
            $tName = $Stmt.ResolvedType.PsType
            if ($Stmt.Init) {
                $valStr = Emit-Expr $Stmt.Init $EmitCtx $pre
                foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
                $Lines.Add("${ind}[$tName] `$$($Stmt.Name) = $valStr")
            }
            else {
                $def = if ($Stmt.ResolvedType.Name -in @('i32', 'i64')) { '0' }
                elseif ($Stmt.ResolvedType.Name -in @('f32', 'f64')) { '0.0' }
                elseif ($Stmt.ResolvedType.Name -ceq 'boolean') { '$false' }
                elseif ($Stmt.ResolvedType.Name -ceq 'IntPtr') { '[IntPtr]::Zero' }
                else { '$null' }
                $Lines.Add("${ind}[$tName] `$$($Stmt.Name) = $def")
            }
        }
        'ExprStmt' {
            $eStr = Emit-Expr $Stmt.Expr $EmitCtx $pre
            foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
            $voidWrap = ($Stmt.Expr.Kind -eq 'Call' -and $Stmt.Expr.StaticType.Kind -ne 'Void') -or ($Stmt.Expr.Kind -eq 'Unary' -and $Stmt.Expr.Op -in @('++', '--') -and -not ($Stmt.Expr.Expr.Kind -eq 'Ident'))
            if ($Stmt.Expr.Kind -eq 'Call' -and $Stmt.Expr.StaticType.Kind -ne 'Void') {
                $Lines.Add("${ind}[void]$eStr")
            }
            else {
                $Lines.Add("${ind}$eStr")
            }
        }
        'If' {
            $cStr = Emit-Expr $Stmt.Cond $EmitCtx $pre
            foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
            $Lines.Add("${ind}if ($cStr) {")
            if ($Stmt.Then.Kind -eq 'Block') { Emit-BlockLines $Stmt.Then $EmitCtx ($Depth + 1) $Lines }
            else { Emit-StmtLines $Stmt.Then $EmitCtx ($Depth + 1) $Lines }
            $Lines.Add("${ind}}")
            if ($Stmt.Else) {
                $Lines.Add("${ind}else {")
                if ($Stmt.Else.Kind -eq 'Block') { Emit-BlockLines $Stmt.Else $EmitCtx ($Depth + 1) $Lines }
                else { Emit-StmtLines $Stmt.Else $EmitCtx ($Depth + 1) $Lines }
                $Lines.Add("${ind}}")
            }
        }
        'While' {
            $cStr = Emit-Expr $Stmt.Cond $EmitCtx $pre
            foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
            $Lines.Add("${ind}while ($cStr) {")
            if ($Stmt.Body.Kind -eq 'Block') { Emit-BlockLines $Stmt.Body $EmitCtx ($Depth + 1) $Lines }
            else { Emit-StmtLines $Stmt.Body $EmitCtx ($Depth + 1) $Lines }
            $Lines.Add("${ind}}")
        }
        'For' {
            $Lines.Add("${ind}if (`$true) {")
            $inner = $Depth + 1
            $innerInd = Emit-Indent $inner
            if ($Stmt.Init) {
                if ($Stmt.Init.Kind -eq 'VarDecl') { Emit-StmtLines $Stmt.Init $EmitCtx $inner $Lines }
                else {
                    $ip = [System.Collections.Generic.List[string]]::new()
                    $is = Emit-Expr $Stmt.Init $EmitCtx $ip
                    foreach ($ps in $ip) { $Lines.Add("${innerInd}$ps") }
                    $Lines.Add("${innerInd}$is")
                }
            }
            $cp = [System.Collections.Generic.List[string]]::new()
            $condStr = if ($Stmt.Cond) { Emit-Expr $Stmt.Cond $EmitCtx $cp } else { '$true' }
            $sp = [System.Collections.Generic.List[string]]::new()
            $stepStr = if ($Stmt.Step) { Emit-Expr $Stmt.Step $EmitCtx $sp } else { '' }
            if ($cp.Count -eq 0 -and $sp.Count -eq 0) {
                $Lines.Add("${innerInd}for (; $condStr; $stepStr) {")
                if ($Stmt.Body.Kind -eq 'Block') { Emit-BlockLines $Stmt.Body $EmitCtx ($inner + 1) $Lines }
                else { Emit-StmtLines $Stmt.Body $EmitCtx ($inner + 1) $Lines }
                $Lines.Add("${innerInd}}")
            }
            else {
                foreach ($ps in $cp) { $Lines.Add("${innerInd}$ps") }
                $Lines.Add("${innerInd}while ($condStr) {")
                if ($Stmt.Body.Kind -eq 'Block') { Emit-BlockLines $Stmt.Body $EmitCtx ($inner + 1) $Lines }
                else { Emit-StmtLines $Stmt.Body $EmitCtx ($inner + 1) $Lines }
                if ($Stmt.Step) {
                    foreach ($ps in $sp) { $Lines.Add((Emit-Indent ($inner + 1)) + $ps) }
                    $Lines.Add((Emit-Indent ($inner + 1)) + $stepStr)
                }
                $Lines.Add("${innerInd}}")
            }
            $Lines.Add("${ind}}")
        }
        'Switch' {
            $tStr = Emit-Expr $Stmt.Target $EmitCtx $pre
            foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
            $Lines.Add("${ind}switch ($tStr) {")
            foreach ($c in $Stmt.Cases) {
                $lp = [System.Collections.Generic.List[string]]::new()
                $lStr = Emit-Expr $c.Label $EmitCtx $lp
                $Lines.Add("${ind}    $lStr {")
                foreach ($cs in $c.Statements) {
                    Emit-StmtLines $cs $EmitCtx ($Depth + 2) $Lines
                }
                $Lines.Add("${ind}    }")
            }
            if ($Stmt.Default) {
                $Lines.Add("${ind}    default {")
                foreach ($ds in $Stmt.Default) {
                    Emit-StmtLines $ds $EmitCtx ($Depth + 2) $Lines
                }
                $Lines.Add("${ind}    }")
            }
            $Lines.Add("${ind}}")
        }
        'Return' {
            if ($null -eq $Stmt.Value) {
                $Lines.Add("${ind}return")
            }
            else {
                $vStr = Emit-Expr $Stmt.Value $EmitCtx $pre
                foreach ($ps in $pre) { $Lines.Add("${ind}$ps") }
                $Lines.Add("${ind}return $vStr")
            }
        }
    }
}

function Emit-StaticTsProgram($Program) {
    $emitCtx = [pscustomobject]@{ NextId = 0 }
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add('# Generated by ConvertFrom-StaticTs.ps1 (strict Static-TS -> PSC PowerShell)')
    $out.Add('# Do not edit by hand; update the .ts source instead.')
    $out.Add('')

    foreach ($d in $Program.Declarations) {
        if ($d.Kind -eq 'Enum') {
            $out.Add("enum $($d.Name) {")
            foreach ($m in $d.Members) {
                $out.Add("    $($m.Name) = $($m.Value)")
            }
            $out.Add('}')
            $out.Add('')
            continue
        }

        $out.Add("class $($d.Name) {")
        foreach ($f in $d.Fields) {
            $out.Add("    [$($f.ResolvedType.PsType)] `$$($f.Name)")
        }
        if ($d.Fields.Count -gt 0) { $out.Add('') }

        $fieldInits = @($d.Fields | Where-Object { $null -ne $_.Init })
        $ctors = @($d.Constructors)
        if ($ctors.Count -eq 0 -and $fieldInits.Count -gt 0) {
            $ctors = @([pscustomobject]@{ Parameters = @(); Body = [pscustomobject]@{ Kind = 'Block'; Statements = @() } })
        }

        foreach ($c in $ctors) {
            $pStr = ($c.Parameters | ForEach-Object { "[$($_.ResolvedType.PsType)] `$$($_.Name)" }) -join ', '
            $out.Add("    $($d.Name)($pStr) {")
            foreach ($fi in $fieldInits) {
                $pre = [System.Collections.Generic.List[string]]::new()
                $vStr = Emit-Expr $fi.Init $emitCtx $pre
                foreach ($ps in $pre) { $out.Add("        $ps") }
                $out.Add("        `$this.$($fi.Name) = $vStr")
            }
            Emit-BlockLines $c.Body $emitCtx 2 $out
            $out.Add('    }')
            $out.Add('')
        }

        foreach ($m in $d.Methods) {
            $pStr = ($m.Parameters | ForEach-Object { "[$($_.ResolvedType.PsType)] `$$($_.Name)" }) -join ', '
            $prefix = if ($m.IsStatic) { 'static ' } else { '' }
            $out.Add("    ${prefix}[$($m.ResolvedReturnType.PsType)] $($m.Name)($pStr) {")
            Emit-BlockLines $m.Body $emitCtx 2 $out
            $out.Add('    }')
            $out.Add('')
        }
        $out.Add('}')
        $out.Add('')
    }
    return ($out -join "`n")
}

$catalog = Import-PsExternalCatalog $ReferencedPaths
$tokens = Invoke-StaticTsLex $Source
$parser = New-ParserState $tokens
$program = Parse-Program $parser
Invoke-StaticTsCheck $program $catalog
$psOutput = Emit-StaticTsProgram $program

if ($OutPath) {
    $dir = Split-Path $OutPath -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        $null = New-Item -ItemType Directory -Path $dir -Force
    }
    [IO.File]::WriteAllText($OutPath, $psOutput + "`n")
}

if ($PassThru -or -not $OutPath) {
    return $psOutput
}
