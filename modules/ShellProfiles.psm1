# PSC's Settings and SettingsReader faculties, kept the same here for builds without PSC.
# tools/Test-PscSharedClasses.ps1 reports any difference.
# Settings: the settings contract of an app, declared once in the app's own script as a function named Settings whose
# parameters are the settings. The contract owns each setting: its type, default, permitted values, validation,
# description and group. A graphical card, a terminal listing, a command line and an agent's reflection are each a
# realization of it, and none of them owns a setting. The contract is read from the function's syntax and never run:
# a parameter's type and validation attributes choose its kind, its comment-based help gives the descriptions,
# [ComponentModel.Category('...')] its group, and literal defaults the defaults. Values travel as text, and as the
# command line that calls the function, which a person or an agent can read and type. When values change, the host
# calls the app's own Settings function, in the app's own runspace, with every resolved value: that call is the app's
# change notification, and its body applies them.
enum PscSettingKind { Toggle; Choice; Slider; Number; Text; Color; Path }
class PscSetting {
    [string] $Key
    [PscSettingKind] $Kind
    [string] $Title
    [string] $Description
    [string] $Default
    [string[]] $Choices
    [double] $Minimum
    [double] $Maximum
    [bool] $Bounded
    [bool] $Whole
    [string] $Group
    # The value in its one spelling, or an error that says why it is refused.
    [string] Normalize([string]$Text){
        if($null -eq $Text){$Text=''}
        [string]$trimmed=$Text.Trim()
        if($this.Kind -eq [PscSettingKind]::Toggle){
            [string]$lower=$trimmed.ToLowerInvariant()
            if($lower -ceq 'true' -or $lower -ceq '$true' -or $lower -ceq '1'){return 'true'}
            if($lower -ceq 'false' -or $lower -ceq '$false' -or $lower -ceq '0'){return 'false'}
            throw [ArgumentException]::new($this.Key+' takes true or false.')
        }
        if($this.Kind -eq [PscSettingKind]::Choice){
            foreach($choice in $this.Choices){if([string]::Equals($choice,$trimmed,[StringComparison]::OrdinalIgnoreCase)){return $choice}}
            throw [ArgumentException]::new($this.Key+' takes one of: '+[string]::Join(', ',$this.Choices)+'.')
        }
        if($this.Kind -eq [PscSettingKind]::Slider -or $this.Kind -eq [PscSettingKind]::Number){
            [double]$number=0
            if(![double]::TryParse($trimmed,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$number)){
                throw [ArgumentException]::new($this.Key+' takes a number.')
            }
            if($this.Whole -and $number -ne [Math]::Floor($number)){throw [ArgumentException]::new($this.Key+' takes a whole number.')}
            if($this.Bounded -and ($number -lt $this.Minimum -or $number -gt $this.Maximum)){
                throw [ArgumentException]::new($this.Key+' takes a number from '+$this.Minimum.ToString([Globalization.CultureInfo]::InvariantCulture)+' to '+$this.Maximum.ToString([Globalization.CultureInfo]::InvariantCulture)+'.')
            }
            return $number.ToString([Globalization.CultureInfo]::InvariantCulture)
        }
        if($this.Kind -eq [PscSettingKind]::Color){
            [bool]$ok=$trimmed.Length -eq 7 -and $trimmed[0] -eq '#'
            for([int]$i=1;$ok -and $i -lt 7;$i++){[char]$digit=[char]::ToUpperInvariant($trimmed[$i]);$ok=($digit -ge [char]48 -and $digit -le [char]57) -or ($digit -ge [char]65 -and $digit -le [char]70)}
            if(!$ok){throw [ArgumentException]::new($this.Key+' takes a color as #RRGGBB.')}
            return $trimmed.ToUpperInvariant()
        }
        return $Text
    }
}
class PscSettingsContract {
    [string] $Name
    [string] $Title
    [string] $Description
    [PscSetting[]] $Settings
    [PscSetting] Find([string]$Key){
        foreach($setting in $this.Settings){if([string]::Equals($setting.Key,$Key,[StringComparison]::OrdinalIgnoreCase)){return $setting}}
        return $null
    }
    # Each setting's value: the one given, or its default.
    [Collections.Generic.Dictionary[string,string]] Resolve([Collections.Generic.Dictionary[string,string]]$Given){
        [Collections.Generic.Dictionary[string,string]]$resolved=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach($setting in $this.Settings){
            [string]$text=$setting.Default
            if($null -ne $Given -and $Given.ContainsKey($setting.Key)){$text=$setting.Normalize($Given[$setting.Key])}
            $resolved[$setting.Key]=$text
        }
        return $resolved
    }
    # The terminal's realization: one line per setting, with its kind, value and what it accepts.
    [string] Describe([Collections.Generic.Dictionary[string,string]]$Given){
        [Collections.Generic.Dictionary[string,string]]$resolved=$this.Resolve($Given)
        [Text.StringBuilder]$text=[Text.StringBuilder]::new()
        [void]$text.Append($this.Title)
        if($this.Description.Length -gt 0){[void]$text.Append(': ').Append($this.Description)}
        [void]$text.Append("`n")
        foreach($setting in $this.Settings){
            [void]$text.Append('  -').Append($setting.Key).Append(' = ').Append($resolved[$setting.Key]).Append('  (').Append($setting.Kind.ToString())
            if($setting.Kind -eq [PscSettingKind]::Choice){[void]$text.Append(': ').Append([string]::Join(', ',$setting.Choices))}
            if($setting.Bounded){[void]$text.Append(' ').Append($setting.Minimum.ToString([Globalization.CultureInfo]::InvariantCulture)).Append(' to ').Append($setting.Maximum.ToString([Globalization.CultureInfo]::InvariantCulture))}
            [void]$text.Append(')')
            if($setting.Description.Length -gt 0){[void]$text.Append(' ').Append($setting.Description)}
            [void]$text.Append("`n")
        }
        return $text.ToString()
    }
    # The command line that gives these values: every value that differs from its default, in declared order.
    [string] Invocation([Collections.Generic.Dictionary[string,string]]$Given){
        [Text.StringBuilder]$line=[Text.StringBuilder]::new('Settings')
        foreach($setting in $this.Settings){
            if($null -eq $Given -or !$Given.ContainsKey($setting.Key)){continue}
            [string]$text=$setting.Normalize($Given[$setting.Key])
            if([string]::Equals($text,$setting.Default,[StringComparison]::Ordinal)){continue}
            [void]$line.Append(' -').Append($setting.Key)
            if($setting.Kind -eq [PscSettingKind]::Toggle){[void]$line.Append(':$').Append($text);continue}
            if($setting.Kind -eq [PscSettingKind]::Slider -or $setting.Kind -eq [PscSettingKind]::Number){[void]$line.Append(' ').Append($text);continue}
            [void]$line.Append(" '").Append($text.Replace("'","''")).Append("'")
        }
        return $line.ToString()
    }
    # The values a typed command line gives. Only Settings, its own parameters and literal values are read.
    [Collections.Generic.Dictionary[string,string]] Parse([string]$Line){
        [Collections.Generic.Dictionary[string,string]]$values=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
        [Collections.Generic.List[string]]$words=[PscSettingsContract]::Words($Line)
        if($words.Count -eq 0 -or ![string]::Equals($words[0],'Settings',[StringComparison]::OrdinalIgnoreCase)){
            throw [ArgumentException]::new('A settings line starts with Settings.')
        }
        [int]$at=1
        while($at -lt $words.Count){
            [string]$word=$words[$at]
            if($word.Length -lt 2 -or $word[0] -ne '-'){throw [ArgumentException]::new('Expected a -Name, found '+$word+'.')}
            [string]$wanted=$word.Substring(1)
            # A typed [string] is never null in PowerShell, so whether a value is attached is kept apart.
            [string]$attached=''
            [bool]$hasAttached=$false
            [int]$colon=$wanted.IndexOf(':')
            if($colon -ge 0){$attached=$wanted.Substring($colon+1);$wanted=$wanted.Substring(0,$colon);$hasAttached=$true}
            [PscSetting]$setting=$this.Find($wanted)
            if($null -eq $setting){throw [ArgumentException]::new($this.Title+' has no setting named '+$wanted+'.')}
            if($hasAttached){$values[$setting.Key]=$setting.Normalize($attached);$at++;continue}
            if($setting.Kind -eq [PscSettingKind]::Toggle -and ($at+1 -ge $words.Count -or $words[$at+1].StartsWith('-'))){
                $values[$setting.Key]='true';$at++;continue
            }
            if($at+1 -ge $words.Count){throw [ArgumentException]::new($wanted+' needs a value.')}
            $values[$setting.Key]=$setting.Normalize($words[$at+1])
            $at+=2
        }
        return $values
    }
    # Splits a line into words: quoted text in ' or " (with '' or "" for a quote), or runs of other characters.
    static [Collections.Generic.List[string]] Words([string]$Line){
        [Collections.Generic.List[string]]$found=[Collections.Generic.List[string]]::new()
        if($null -eq $Line){return $found}
        [int]$i=0
        while($i -lt $Line.Length){
            [char]$c=$Line[$i]
            if([char]::IsWhiteSpace($c)){$i++;continue}
            [Text.StringBuilder]$word=[Text.StringBuilder]::new()
            if($c -eq [char]39 -or $c -eq [char]34){
                [char]$quote=$c
                $i++
                [bool]$closed=$false
                while($i -lt $Line.Length){
                    if($Line[$i] -eq $quote){
                        if($i+1 -lt $Line.Length -and $Line[$i+1] -eq $quote){[void]$word.Append($quote);$i+=2;continue}
                        $closed=$true;$i++;break
                    }
                    [void]$word.Append($Line[$i]);$i++
                }
                if(!$closed){throw [ArgumentException]::new('A quoted value is not closed.')}
            }
            else{
                while($i -lt $Line.Length -and ![char]::IsWhiteSpace($Line[$i])){
                    if($Line[$i] -eq [char]39 -or $Line[$i] -eq [char]34){
                        # -Name:'value' keeps its quoted value attached.
                        [Collections.Generic.List[string]]$rest=[PscSettingsContract]::Words($Line.Substring($i))
                        if($rest.Count -gt 0){[void]$word.Append($rest[0])}
                        $found.Add($word.ToString())
                        for([int]$r=1;$r -lt $rest.Count;$r++){$found.Add($rest[$r])}
                        return $found
                    }
                    [void]$word.Append($Line[$i]);$i++
                }
            }
            $found.Add($word.ToString())
        }
        return $found
    }
}

# SettingsReader: reads the settings contract a script's Settings function declares, from its syntax tree, and writes one for a script
# that has none.
class PscSettingsReader {
    static [string] Words([string]$Key){
        [Text.StringBuilder]$spoken=[Text.StringBuilder]::new()
        for([int]$i=0;$i -lt $Key.Length;$i++){
            [char]$c=$Key[$i]
            if($i -gt 0 -and [char]::IsUpper($c) -and ![char]::IsUpper($Key[$i-1])){[void]$spoken.Append(' ').Append([char]::ToLowerInvariant($c));continue}
            [void]$spoken.Append($c)
        }
        return $spoken.ToString()
    }
    # True when Literal can read the expression without running anything.
    static [bool] IsLiteral([System.Management.Automation.Language.Ast]$Value){
        if($Value -is [System.Management.Automation.Language.StringConstantExpressionAst]){
            return ([System.Management.Automation.Language.StringConstantExpressionAst]$Value).StringConstantType -ne [System.Management.Automation.Language.StringConstantType]::BareWord
        }
        if($Value -is [System.Management.Automation.Language.ConstantExpressionAst]){return $true}
        if($Value -is [System.Management.Automation.Language.VariableExpressionAst]){
            [string]$variable=([System.Management.Automation.Language.VariableExpressionAst]$Value).VariablePath.UserPath
            return [string]::Equals($variable,'true',[StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($variable,'false',[StringComparison]::OrdinalIgnoreCase)
        }
        if($Value -is [System.Management.Automation.Language.UnaryExpressionAst]){
            [System.Management.Automation.Language.UnaryExpressionAst]$unary=[System.Management.Automation.Language.UnaryExpressionAst]$Value
            return $unary.TokenKind -eq [System.Management.Automation.Language.TokenKind]::Minus -and $unary.Child -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                $unary.Child -isnot [System.Management.Automation.Language.StringConstantExpressionAst]
        }
        return $false
    }
    # A literal's text. Call IsLiteral first: a typed [string] cannot carry null to say it is not one.
    static [string] Literal([System.Management.Automation.Language.Ast]$Value){
        # StringConstantExpressionAst.Value hides ConstantExpressionAst.Value, so read it through the base type.
        if($Value -is [System.Management.Automation.Language.StringConstantExpressionAst]){return [string](([System.Management.Automation.Language.ConstantExpressionAst]$Value).Value)}
        if($Value -is [System.Management.Automation.Language.ConstantExpressionAst]){
            [object]$constant=([System.Management.Automation.Language.ConstantExpressionAst]$Value).Value
            if($constant -is [IFormattable]){return ([IFormattable]$constant).ToString($null,[Globalization.CultureInfo]::InvariantCulture)}
            return [string]$constant
        }
        if($Value -is [System.Management.Automation.Language.VariableExpressionAst]){
            [string]$variable=([System.Management.Automation.Language.VariableExpressionAst]$Value).VariablePath.UserPath
            if([string]::Equals($variable,'true',[StringComparison]::OrdinalIgnoreCase)){return 'true'}
            if([string]::Equals($variable,'false',[StringComparison]::OrdinalIgnoreCase)){return 'false'}
        }
        if($Value -is [System.Management.Automation.Language.UnaryExpressionAst]){
            [System.Management.Automation.Language.UnaryExpressionAst]$unary=[System.Management.Automation.Language.UnaryExpressionAst]$Value
            if($unary.TokenKind -eq [System.Management.Automation.Language.TokenKind]::Minus){
                if([PscSettingsReader]::IsLiteral($unary.Child)){return '-'+[PscSettingsReader]::Literal($unary.Child)}
            }
        }
        return $null
    }
    # Each method takes the script's end block (ScriptBlockAst.EndBlock), where a script's top-level statements are.
    static [System.Management.Automation.Language.FunctionDefinitionAst] Function([System.Management.Automation.Language.NamedBlockAst]$Block){
        if($null -eq $Block){return $null}
        foreach($statement in $Block.Statements){
            if($statement -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
               [string]::Equals(([System.Management.Automation.Language.FunctionDefinitionAst]$statement).Name,'Settings',[StringComparison]::OrdinalIgnoreCase)){
                return [System.Management.Automation.Language.FunctionDefinitionAst]$statement
            }
        }
        return $null
    }
    # The card a script declares, or null when it declares none. Nothing in the script runs.
    static [PscSettingsContract] Read([System.Management.Automation.Language.NamedBlockAst]$Block,[string]$Owner){
        [System.Management.Automation.Language.FunctionDefinitionAst]$declaration=[PscSettingsReader]::Function($Block)
        if($null -eq $declaration){return $null}
        [PscSettingsContract]$card=[PscSettingsContract]::new()
        $card.Name=$Owner
        $card.Title=$Owner
        $card.Description=''
        [System.Management.Automation.Language.CommentHelpInfo]$help=$declaration.GetHelpContent()
        if($null -ne $help){
            if(![string]::IsNullOrWhiteSpace($help.Synopsis)){$card.Title=$help.Synopsis.Trim()}
            if(![string]::IsNullOrWhiteSpace($help.Description)){$card.Description=$help.Description.Trim()}
        }
        [Collections.Generic.List[PscSetting]]$found=[Collections.Generic.List[PscSetting]]::new()
        [System.Collections.ObjectModel.ReadOnlyCollection[System.Management.Automation.Language.ParameterAst]]$parameters=$declaration.Parameters
        if($null -eq $parameters -and $null -ne $declaration.Body.ParamBlock){$parameters=$declaration.Body.ParamBlock.Parameters}
        if($null -ne $parameters){
            foreach($parameter in $parameters){$found.Add([PscSettingsReader]::Setting($parameter,$help))}
        }
        $card.Settings=$found.ToArray()
        return $card
    }
    static [PscSetting] Setting([System.Management.Automation.Language.ParameterAst]$Parameter,[System.Management.Automation.Language.CommentHelpInfo]$Help){
        [PscSetting]$setting=[PscSetting]::new()
        $setting.Key=$Parameter.Name.VariablePath.UserPath
        $setting.Title=[PscSettingsReader]::Words($setting.Key)
        $setting.Description=''
        $setting.Choices=[string[]]::new(0)
        $setting.Group=''
        if($null -ne $Help -and $null -ne $Help.Parameters){
            [string]$upper=$setting.Key.ToUpperInvariant()
            if($Help.Parameters.ContainsKey($upper)){$setting.Description=([string]$Help.Parameters[$upper]).Trim()}
        }
        [type]$declared=$Parameter.StaticType
        [string]$pattern=''
        [Collections.Generic.List[string]]$set=$null
        foreach($attribute in $Parameter.Attributes){
            if($attribute -isnot [System.Management.Automation.Language.AttributeAst]){continue}
            [System.Management.Automation.Language.AttributeAst]$named=[System.Management.Automation.Language.AttributeAst]$attribute
            [string]$kind=$named.TypeName.Name
            if([string]::Equals($kind,'ValidateSet',[StringComparison]::OrdinalIgnoreCase)){
                $set=[Collections.Generic.List[string]]::new()
                foreach($argument in $named.PositionalArguments){
                    if(![PscSettingsReader]::IsLiteral($argument)){throw [InvalidOperationException]::new($setting.Key+': ValidateSet takes literal choices only.')}
                    $set.Add([PscSettingsReader]::Literal($argument))
                }
            }
            elseif([string]::Equals($kind,'ValidateRange',[StringComparison]::OrdinalIgnoreCase)){
                if($named.PositionalArguments.Count -ne 2){throw [InvalidOperationException]::new($setting.Key+': ValidateRange takes a minimum and a maximum.')}
                if(![PscSettingsReader]::IsLiteral($named.PositionalArguments[0]) -or ![PscSettingsReader]::IsLiteral($named.PositionalArguments[1])){throw [InvalidOperationException]::new($setting.Key+': ValidateRange takes literal bounds only.')}
                [string]$low=[PscSettingsReader]::Literal($named.PositionalArguments[0])
                [string]$high=[PscSettingsReader]::Literal($named.PositionalArguments[1])
                $setting.Minimum=[double]::Parse($low,[Globalization.CultureInfo]::InvariantCulture)
                $setting.Maximum=[double]::Parse($high,[Globalization.CultureInfo]::InvariantCulture)
                $setting.Bounded=$true
            }
            elseif(([string]::Equals($kind,'Category',[StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($kind,'ComponentModel.Category',[StringComparison]::OrdinalIgnoreCase) -or
                    [string]::Equals($kind,'System.ComponentModel.Category',[StringComparison]::OrdinalIgnoreCase)) -and
                   $named.PositionalArguments.Count -eq 1 -and [PscSettingsReader]::IsLiteral($named.PositionalArguments[0])){
                $setting.Group=[PscSettingsReader]::Literal($named.PositionalArguments[0])
            }
            elseif([string]::Equals($kind,'ValidatePattern',[StringComparison]::OrdinalIgnoreCase) -and $named.PositionalArguments.Count -ge 1 -and
                   [PscSettingsReader]::IsLiteral($named.PositionalArguments[0])){
                $pattern=[PscSettingsReader]::Literal($named.PositionalArguments[0])
            }
        }
        [bool]$numeric=[object]::ReferenceEquals($declared,[int]) -or [object]::ReferenceEquals($declared,[long]) -or
            [object]::ReferenceEquals($declared,[double]) -or [object]::ReferenceEquals($declared,[single]) -or
            [object]::ReferenceEquals($declared,[byte]) -or [object]::ReferenceEquals($declared,[decimal])
        if([object]::ReferenceEquals($declared,[bool]) -or [object]::ReferenceEquals($declared,[System.Management.Automation.SwitchParameter])){$setting.Kind=[PscSettingKind]::Toggle}
        elseif($null -ne $set){$setting.Kind=[PscSettingKind]::Choice;$setting.Choices=$set.ToArray()}
        elseif($numeric){
            $setting.Whole=![object]::ReferenceEquals($declared,[double]) -and ![object]::ReferenceEquals($declared,[single]) -and ![object]::ReferenceEquals($declared,[decimal])
            if($setting.Bounded){$setting.Kind=[PscSettingKind]::Slider}else{$setting.Kind=[PscSettingKind]::Number}
        }
        elseif([string]::Equals($pattern,'^#[0-9A-Fa-f]{6}$',[StringComparison]::Ordinal)){$setting.Kind=[PscSettingKind]::Color}
        elseif([object]::ReferenceEquals($declared,[IO.DirectoryInfo]) -or [object]::ReferenceEquals($declared,[IO.FileInfo])){$setting.Kind=[PscSettingKind]::Path}
        else{$setting.Kind=[PscSettingKind]::Text}
        [string]$value=''
        if($null -ne $Parameter.DefaultValue){
            if(![PscSettingsReader]::IsLiteral($Parameter.DefaultValue)){throw [InvalidOperationException]::new($setting.Key+': a setting''s default must be a literal, so Settings can read it without running the script.')}
            $value=[PscSettingsReader]::Literal($Parameter.DefaultValue)
        }
        elseif($setting.Kind -eq [PscSettingKind]::Toggle){$value='false'}
        elseif($setting.Kind -eq [PscSettingKind]::Choice){$value=$setting.Choices[0]}
        elseif($setting.Kind -eq [PscSettingKind]::Slider){$value=$setting.Minimum.ToString([Globalization.CultureInfo]::InvariantCulture)}
        elseif($setting.Kind -eq [PscSettingKind]::Number){$value='0'}
        elseif($setting.Kind -eq [PscSettingKind]::Color){$value='#000000'}
        else{$value=''}
        $setting.Default=$setting.Normalize($value)
        return $setting
    }
    # A Settings function for a script that has none, from the script's top-level variables set to literals.
    static [string] Generate([System.Management.Automation.Language.NamedBlockAst]$Block,[string]$Owner){
        if($null -ne [PscSettingsReader]::Function($Block)){throw [InvalidOperationException]::new($Owner+' already declares Settings.')}
        [Collections.Generic.List[string]]$lines=[Collections.Generic.List[string]]::new()
        [Collections.Generic.List[string]]$keys=[Collections.Generic.List[string]]::new()
        if($null -ne $Block){
            foreach($statement in $Block.Statements){
                if($statement -isnot [System.Management.Automation.Language.AssignmentStatementAst]){continue}
                [System.Management.Automation.Language.AssignmentStatementAst]$assignment=[System.Management.Automation.Language.AssignmentStatementAst]$statement
                if($assignment.Operator -ne [System.Management.Automation.Language.TokenKind]::Equals){continue}
                [System.Management.Automation.Language.ExpressionAst]$target=$assignment.Left
                if($target -is [System.Management.Automation.Language.ConvertExpressionAst]){$target=([System.Management.Automation.Language.ConvertExpressionAst]$target).Child}
                if($target -isnot [System.Management.Automation.Language.VariableExpressionAst]){continue}
                [string]$key=([System.Management.Automation.Language.VariableExpressionAst]$target).VariablePath.UserPath
                if($key.Contains(':') -or $keys.Contains($key)){continue}
                if($assignment.Right -isnot [System.Management.Automation.Language.CommandExpressionAst]){continue}
                [System.Management.Automation.Language.ExpressionAst]$right=([System.Management.Automation.Language.CommandExpressionAst]$assignment.Right).Expression
                if(![PscSettingsReader]::IsLiteral($right)){continue}
                [string]$text=[PscSettingsReader]::Literal($right)
                [string]$spelled=''
                if($right -is [System.Management.Automation.Language.VariableExpressionAst]){$spelled='[bool] $'+$key+' = $'+$text}
                elseif($right -is [System.Management.Automation.Language.StringConstantExpressionAst]){$spelled='[string] $'+$key+" = '"+$text.Replace("'","''")+"'"}
                else{
                    [object]$constant=$null
                    if($right -is [System.Management.Automation.Language.ConstantExpressionAst]){$constant=([System.Management.Automation.Language.ConstantExpressionAst]$right).Value}
                    if($constant -is [int] -or $constant -is [long]){$spelled='[int] $'+$key+' = '+$text}
                    elseif($constant -is [double]){$spelled='[double] $'+$key+' = '+$text}
                    else{continue}
                }
                $keys.Add($key)
                $lines.Add($spelled)
            }
        }
        [Text.StringBuilder]$out=[Text.StringBuilder]::new()
        [void]$out.Append("function Settings {`n    <#`n    .SYNOPSIS`n    ").Append($Owner).Append("`n    #>`n    param(")
        for([int]$i=0;$i -lt $lines.Count;$i++){
            [void]$out.Append("`n        ").Append($lines[$i])
            if($i -lt $lines.Count-1){[void]$out.Append(',')}
        }
        [void]$out.Append("`n    )`n    @{")
        foreach($key in $keys){[void]$out.Append(' ').Append($key).Append(' = $').Append($key).Append(';')}
        [void]$out.Append(" }`n}`n")
        return $out.ToString()
    }
}

# Profile IDs are stable directory names, never executable command lines.
# The settings file contains preferences only. New named shells are opt-in.
function Get-ShellProfiles([string]$Root,[string]$Legacy,[string[]]$Tools) {
    $dir=[IO.Directory]::CreateDirectory([IO.Path]::Combine($Root,'Profiles'))
    if ($dir.LinkTarget) { throw 'Linked profile directory' }
    $entries=[ordered]@{}
    $entries['PowerShell']=@{Name='PowerShell';Path=$Legacy}
    foreach ($folder in $dir.EnumerateDirectories()) {
        if ($folder.LinkTarget -or $folder.Name -notmatch '^[\p{L}\p{N}_-][\p{L}\p{N} _-]{0,39}$' -or $folder.Name -eq 'Defaults') {continue}
        $path=[IO.Path]::Combine($folder.FullName,'Profile.ps1')
        if ([IO.FileInfo]::new($path).LinkTarget) {continue}
        $entries[$folder.Name]=@{Name=$folder.Name;Path=$path}
    }
    foreach ($tool in $Tools) {
        if (!$tool) { continue }
        $entry=@{Name=$tool;Tool=$tool;Arguments=[string[]]@()}
        if ($tool -ceq 'yazi') {
            $entry.Name='Files · yazi'
            $entry.Arguments=[string[]]@([IO.Path]::GetFullPath($Root))
        }
        $entries["pty/$tool"]=$entry
    }
    $state=@{Entries=$entries;Default='PowerShell';Edit='Defaults';Overrides=@{};Root=$dir.FullName
        Path=[IO.Path]::Combine($dir.FullName,'appearance.txt');Schemes=[ordered]@{};Syntax=[ordered]@{}}
    # PowerPadColorScheme.TerminalDefaults: foreground, background, cursor,
    # selection, then 16 ANSI colors. Keep the donor order.
    $tables=@(
        'Dimidium|#BAB7B6|#141414|#37E57B|#8DB8E5|#000000|#CF494C|#60B442|#DB9C11|#0575D8|#AF5ED2|#1DB6BB|#BAB7B6|#817E7E|#FF643B|#37E57B|#FCCD1A|#688DFD|#ED6FE9|#32E0FB|#DEE3E4'
        'Ottosson|#bebebe|#000000|#ffffff|#92a4fd|#000000|#be2c21|#3fae3a|#be9a4a|#204dbe|#bb54be|#00a7b2|#bebebe|#808080|#ff3e30|#58ea51|#ffc944|#2f6aff|#fc74ff|#00e1f0|#ffffff'
        'Campbell|#CCCCCC|#0C0C0C|#FFFFFF|#FFFFFF|#0C0C0C|#C50F1F|#13A10E|#C19C00|#0037DA|#881798|#3A96DD|#CCCCCC|#767676|#E74856|#16C60C|#F9F1A5|#3B78FF|#B4009E|#61D6D6|#F2F2F2'
        'Campbell Powershell|#CCCCCC|#012456|#FFFFFF|#FFFFFF|#0C0C0C|#C50F1F|#13A10E|#C19C00|#0037DA|#881798|#3A96DD|#CCCCCC|#767676|#E74856|#16C60C|#F9F1A5|#3B78FF|#B4009E|#61D6D6|#F2F2F2'
        'Vintage|#C0C0C0|#000000|#FFFFFF|#FFFFFF|#000000|#800000|#008000|#808000|#000080|#800080|#008080|#C0C0C0|#808080|#FF0000|#00FF00|#FFFF00|#0000FF|#FF00FF|#00FFFF|#FFFFFF'
        'One Half Dark|#DCDFE4|#282C34|#FFFFFF|#FFFFFF|#282C34|#E06C75|#98C379|#E5C07B|#61AFEF|#C678DD|#56B6C2|#DCDFE4|#5A6374|#E06C75|#98C379|#E5C07B|#61AFEF|#C678DD|#56B6C2|#DCDFE4'
        'One Half Light|#383A42|#FAFAFA|#4F525D|#383A42|#383A42|#E45649|#50A14F|#C18301|#0184BC|#A626A4|#0997B3|#FAFAFA|#4F525D|#DF6C75|#98C379|#E4C07A|#61AFEF|#C577DD|#56B5C1|#FFFFFF'
        'Solarized Dark|#839496|#002B36|#FFFFFF|#FFFFFF|#002B36|#DC322F|#859900|#B58900|#268BD2|#D33682|#2AA198|#EEE8D5|#073642|#CB4B16|#586E75|#657B83|#839496|#6C71C4|#93A1A1|#FDF6E3'
        'Solarized Light|#657B83|#FDF6E3|#002B36|#2C4D57|#002B36|#DC322F|#859900|#B58900|#268BD2|#D33682|#2AA198|#EEE8D5|#073642|#CB4B16|#586E75|#657B83|#839496|#6C71C4|#93A1A1|#FDF6E3'
        'Tango Dark|#D3D7CF|#000000|#FFFFFF|#FFFFFF|#000000|#CC0000|#4E9A06|#C4A000|#3465A4|#75507B|#06989A|#D3D7CF|#555753|#EF2929|#8AE234|#FCE94F|#729FCF|#AD7FA8|#34E2E2|#EEEEEC'
        'Tango Light|#555753|#FFFFFF|#000000|#141414|#000000|#CC0000|#4E9A06|#C4A000|#3465A4|#75507B|#06989A|#D3D7CF|#555753|#EF2929|#8AE234|#FCE94F|#729FCF|#AD7FA8|#34E2E2|#EEEEEC'
        'Dark+|#cccccc|#1e1e1e|#808080|#ffffff|#000000|#cd3131|#0dbc79|#e5e510|#2472c8|#bc3fbc|#11a8cd|#e5e5e5|#666666|#f14c4c|#23d18b|#f5f543|#3b8eea|#d670d6|#29b8db|#e5e5e5'
        'VSCode Dark Modern|#CCCCCC|#1F1F1F|#FFFFFF|#264F78|#000000|#CD3131|#0DBC79|#E5E510|#2472C8|#BC3FBC|#11A8CD|#E5E5E5|#666666|#F14C4C|#23D18B|#F5F543|#3B8EEA|#D670D6|#29B8DB|#E5E5E5'
        'VSCode Light Modern|#3B3B3B|#FFFFFF|#000000|#ADD6FF|#000000|#CD3131|#00BC00|#949800|#0451A5|#BC05BC|#0598BC|#555555|#666666|#CD3131|#14CE14|#B5BA00|#0451A5|#BC05BC|#0598BC|#A5A5A5'
        'CGA|#AAAAAA|#000000|#00AA00|#FFFFFF|#000000|#AA0000|#00AA00|#AA5500|#0000AA|#AA00AA|#00AAAA|#AAAAAA|#555555|#FF5555|#55FF55|#FFFF55|#5555FF|#FF55FF|#55FFFF|#FFFFFF'
        'IBM 5153|#AAAAAA|#000000|#00AA00|#FFFFFF|#000000|#AA0000|#00AA00|#C47E00|#0000AA|#AA00AA|#00AAAA|#AAAAAA|#555555|#FF5555|#55FF55|#FFFF55|#5555FF|#FF55FF|#55FFFF|#FFFFFF'
    )
    if ($env:PWSH_APP_SCRIPTS -and [IO.File]::Exists([IO.Path]::Combine($env:PWSH_APP_SCRIPTS,'Notepad.ps1'))) {
        # The stock build acquires the palette from the same compiled PowerPad
        # image used by Notepad. Existing plain console builds use the donor data.
        $paletteType=[Reflection.Assembly]::Load('PowerPad.Document').GetType('PowerPadColorScheme',$true)
        foreach ($option in $paletteType::TerminalOptions()) {
            if ($option.Value -eq 'custom') { continue }
            $scheme=$paletteType::ResolveTerminal($option.Value,[string[]]@())
            $colors=@($scheme.Foreground,$scheme.Background,$scheme.CursorColor,$scheme.SelectionBackground)+$scheme.Ansi
            $state.Schemes[$scheme.Name]=[int[]]@(foreach ($rgb in $colors) { [Convert]::ToInt32($rgb.Substring(1),16) })
        }
    } else {
        foreach ($line in $tables) {
            $parts=$line.Split('|')
            $state.Schemes[$parts[0]]=[int[]]@(foreach ($rgb in $parts[1..20]) { [Convert]::ToInt32($rgb.Substring(1),16) })
        }
    }
    # Keep PowerPad presets intact and offer a vivid yellow variation.
    $vivid=[int[]]$state.Schemes['Campbell'].Clone()
    $vivid[7]=0xd0d000
    $vivid[15]=0xffff00
    $state.Schemes['Campbell (vivid yellow)']=$vivid
    # PowerPadSettings.ResolveSyntax, in PowerPadSyntaxColors index order.
    $state.Syntax['PowerPad Dark']=@(0x9da8ba,0xff8994,0xa5db9f,0xf0ce8b,0x9dbbff,0xd5a8f0,0x98dee7)
    $state.Syntax['PowerPad Light']=@(0x626b79,0xb42943,0x28652a,0x745208,0x2959a5,0x803277,0x246970)
    $state.Syntax['Visual Studio Dark+']=@(0x6a9955,0x569cd6,0xce9178,0xb5cea8,0x9cdcfe,0xc586c0,0x4ec9b0)
    $state.Syntax['Visual Studio Light+']=@(0x008000,0x0000ff,0xa31515,0x098658,0x001080,0xaf00db,0x267f99)
    if ([IO.File]::Exists($state.Path)) {
        foreach ($line in [IO.File]::ReadAllLines($state.Path)) {
            # Settings values: Card:<owner>|<setting>|<value as text>.
            if ($line.StartsWith('Card:',[StringComparison]::Ordinal)) {
                $card,$name,$text=$line.Split('|',3)
                if ($null -ne $text) { $state.Overrides["$card|$name"]=$text }
                continue
            }
            $id,$key,$val=$line.Split('|')
            if ($key -eq 'Default' -and $entries.Contains($val)) { $state.Default=$val;continue }
            if ($id -ne 'Defaults' -and !$entries.Contains($id)) {continue}
            if (($key -eq 'Schemes' -and $state.Schemes.Contains($val)) -or
                ($key -eq 'Syntax' -and $state.Syntax.Contains($val))) { $state.Overrides["$id|$key"]=$val }
        }
    }
    return $state
}

function Get-ProfileChoice($State,$Id,$Key) {
    $value=$State.Overrides["$Id|$Key"]
    if (!$value) { $value=$State.Overrides["Defaults|$Key"] }
    if ($value) { return $value }
    if ($Key -eq 'Syntax') { return 'Visual Studio Dark+' }
    return 'Campbell (vivid yellow)'
}

function Set-ProfileChoice($State,$Key,$Value) {
    $id=$State.Edit
    if ($Key -eq 'Edit') {
        if ($Value -ne 'Defaults' -and !$State.Entries.Contains($Value)) {throw 'Unknown profile'}
        $State.Edit=$Value
        return
    }
    $next=$State.Overrides.Clone()
    $default=$State.Default
    if ($Key -eq 'Default' -and $State.Entries.Contains($Value)) { $default=$Value }
    elseif ($Key -in 'Syntax','Schemes') {
        if ($Value -eq 'Inherit') { $next.Remove("$id|$Key") }
        elseif ($State[$Key].Contains($Value)) { $next["$id|$Key"]=$Value }
        else { throw 'Unknown scheme' }
    }
    else { throw 'Unknown profile choice' }
    Save-ShellProfiles $State $default $next
}

# Who the scheme and syntax choices on the Settings page reach. Defaults reach every profile that has
# no color choice of its own, so the line names any that keep their own.
function Get-ProfileColorScope($State) {
    if ($State.Edit -cne 'Defaults') { return 'Only this profile' }
    $own=[Collections.Generic.List[string]]::new()
    foreach ($id in $State.Entries.Keys) {
        if (($State.Overrides.ContainsKey("$id|Schemes") -or $State.Overrides.ContainsKey("$id|Syntax")) -and !$own.Contains($id)) { $own.Add($id) }
    }
    if (!$own.Count) { return 'Every profile' }
    $names=@($own | ForEach-Object { if ($_.StartsWith('pty/',[StringComparison]::Ordinal)) { $_.Substring(4) } else { $_ } })
    if ($names.Count -eq 1) { return "Every profile but $($names[0]), which has its own" }
    if ($names.Count -eq 2) { return "Every profile but $($names[0]) and $($names[1])" }
    return "Every profile but $($names.Count) with their own colors"
}

function Save-ShellProfiles($State,[string]$Default,$Overrides) {
    $lines=@("Shell|Default|$Default") + @(foreach ($pair in $Overrides.GetEnumerator()) { "$($pair.Key)|$($pair.Value)" })
    $temp=$State.Path+'.'+[guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllLines($temp,[string[]]$lines)
    [IO.File]::Move($temp,$State.Path,$true)
    $State.Default=$Default
    $State.Overrides=$Overrides
}

# The settings contract a script declares with its Settings function, or $null. The script is parsed, never run.
function Get-ShellSettings([string]$Path,[string]$Owner) {
    if (!$Owner) { $Owner=[IO.Path]::GetFileNameWithoutExtension($Path) }
    $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$null,[ref]$errors)
    if ($errors) { throw "$Owner does not parse: $($errors[0].Message)" }
    [PscSettingsReader]::Read($ast.EndBlock,$Owner)
}

# The values saved for an owner's settings, as text, every setting resolved.
function Get-ShellSettingValues($State,[PscSettingsContract]$Contract) {
    $given=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($setting in $Contract.Settings) {
        $key="Card:$($Contract.Name)|$($setting.Key)"
        if ($State.Overrides.Contains($key)) {
            # A value saved under an earlier contract may no longer fit; the default takes its place.
            try { $given[$setting.Key]=$setting.Normalize($State.Overrides[$key]) } catch { }
        }
    }
    , $Contract.Resolve($given)
}

# Sets an owner's settings from a line such as 'Settings -Zoom 120', checked against its contract, and saves
# the values that differ from their defaults. A setting the line leaves out keeps its saved value.
function Set-ShellSettingValues($State,[PscSettingsContract]$Contract,[string]$Line) {
    $changed=$Contract.Parse($Line)
    $current=Get-ShellSettingValues $State $Contract
    foreach ($pair in $changed.GetEnumerator()) { $current[$pair.Key]=$pair.Value }
    $next=$State.Overrides.Clone()
    foreach ($setting in $Contract.Settings) {
        $key="Card:$($Contract.Name)|$($setting.Key)"
        $next.Remove($key)
        if ($current[$setting.Key] -cne $setting.Default) { $next[$key]=$current[$setting.Key] }
    }
    Save-ShellProfiles $State $State.Default $next
    , $current
}
# Typed arguments for an app's own Settings function: the host splats them in the app's runspace when values change.
function ConvertTo-ShellSettingArguments([PscSettingsContract]$Contract,$Values) {
    $arguments=@{}
    foreach ($setting in $Contract.Settings) {
        $text=$Values[$setting.Key]
        $arguments[$setting.Key]=switch ($setting.Kind.ToString()) {
            'Toggle' { $text -ceq 'true' }
            { $_ -in 'Slider','Number' } { if ($setting.Whole) { [long]::Parse($text,[Globalization.CultureInfo]::InvariantCulture) } else { [double]::Parse($text,[Globalization.CultureInfo]::InvariantCulture) } }
            default { $text }
        }
    }
    $arguments
}
Export-ModuleMember -Function Get-ShellProfiles,Get-ProfileChoice,Set-ProfileChoice,Get-ProfileColorScope,Get-ShellSettings,Get-ShellSettingValues,Set-ShellSettingValues,ConvertTo-ShellSettingArguments
