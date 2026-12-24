#requires -Version 7.7
# The settings contract as the shell uses it: read from an app's own script without running it, values checked,
# saved with the profiles and read back, shown as a terminal listing and as the command line that sets them.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'modules/ShellProfiles.psm1') -Force
$failures = 0
function Check([bool] $Ok, [string] $What) { if ($Ok) { "  pass $What" } else { "  FAIL $What"; $script:failures++ } }
$dir = [IO.Directory]::CreateTempSubdirectory('shell-settings-')
try {
    $notepad = Get-ShellSettings (Join-Path $root 'scripts/probes/graphics/Notepad.template.ps1') 'Notepad'
    $kinds = ($notepad.Settings | ForEach-Object { "$($_.Key)=$($_.Kind):$($_.Default)" }) -join ' '
    Check ($kinds -ceq 'Zoom=Slider:100 LineNumbers=Toggle:true StatusBar=Toggle:true PowerShellColors=Toggle:true') "Notepad declares $kinds"
    Check ($notepad.Title -ceq 'Notepad' -and $notepad.Find('Zoom').Group -ceq 'View' -and $notepad.Find('Zoom').Bounded) 'title, group and range'
    Check ($null -eq (Get-ShellSettings (Join-Path $root 'scripts/console/SessionInfo.ps1'))) 'a script with no Settings function has no contract'

    $state = Get-ShellProfiles $dir.FullName 'legacy' @()
    $values = Set-ShellSettingValues $state $notepad 'Settings -Zoom 140 -LineNumbers:$false'
    Check ($values['Zoom'] -ceq '140' -and $values['LineNumbers'] -ceq 'false' -and $values['StatusBar'] -ceq 'true') 'a line sets values and keeps the rest'
    $values = Set-ShellSettingValues $state $notepad 'Settings -StatusBar:$false'
    Check ($values['Zoom'] -ceq '140' -and $values['StatusBar'] -ceq 'false') 'a second line keeps the earlier values'
    $reloaded = Get-ShellProfiles $dir.FullName 'legacy' @()
    $again = Get-ShellSettingValues $reloaded $notepad
    Check ($again['Zoom'] -ceq '140' -and $again['LineNumbers'] -ceq 'false' -and $again['StatusBar'] -ceq 'false' -and $again['PowerShellColors'] -ceq 'true') 'values survive a reload'
    Check ($notepad.Invocation($again) -ceq 'Settings -Zoom 140 -LineNumbers:$false -StatusBar:$false') 'the command line for the saved values'
    Check ($notepad.Describe($again).Contains('-Zoom = 140  (Slider 60 to 220) Text size, in percent.')) 'the terminal listing'
    $refused = $false
    try { $null = Set-ShellSettingValues $reloaded $notepad 'Settings -Zoom 500' } catch { $refused = $true }
    Check ($refused -and (Get-ShellSettingValues $reloaded $notepad)['Zoom'] -ceq '140') 'an out-of-range value is refused and nothing changes'
    Set-ProfileChoice $reloaded 'Schemes' 'Dimidium'
    Check ((Get-ShellSettingValues (Get-ShellProfiles $dir.FullName 'legacy' @()) $notepad)['Zoom'] -ceq '140') 'saving a profile choice keeps the settings values'
    $values = Set-ShellSettingValues $reloaded $notepad 'Settings -Zoom 100 -LineNumbers -StatusBar:$true'
    Check (@([IO.File]::ReadAllLines($reloaded.Path) | Where-Object { $_.StartsWith('Card:') }).Count -eq 0) 'values back at their defaults leave nothing saved'

    # The app applies the values through its own Settings function, in its own scope.
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/probes/graphics/Notepad.template.ps1'), [ref]$null, [ref]$errors)
    $declaration = $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Settings' }
    $s = @{ Zoom = 100; Numbers = $true; Status = $true; Syntax = $true; Reveal = $false }
    . ([scriptblock]::Create($declaration.Extent.Text))
    $splat = ConvertTo-ShellSettingArguments $notepad (Get-ShellSettingValues $state $notepad)
    Check ($splat['LineNumbers'] -is [bool] -and $splat['Zoom'] -is [long]) 'typed arguments for the app'
    $splat['Zoom'] = 120
    Settings @splat
    Check ($s.Zoom -eq 120 -and $s.Reveal) "Notepad's own Settings function applies the values"
}
finally { $dir.Delete($true) }
if ($failures) { "[FAIL] $failures checks failed"; exit 1 }
'[PASS] Shell settings contract, storage and application'
