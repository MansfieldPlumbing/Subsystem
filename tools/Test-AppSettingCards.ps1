#requires -Version 7.7
# The Settings page draws the open app's own settings from the Settings function in its script, saves what
# is tapped there with the profiles, and has the app apply it. Run in its own pwsh process.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module "$root/modules/ConsoleSession.psm1"
Import-Module "$root/modules/ShellProfiles.psm1"
$source = "$root/scripts/console/Start-Console.ps1"
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
function Request-WindowDraw {}
function Add-CanvasText {}
function Add-CanvasRoundRect {}
function Add-CanvasCircle {}
function Add-CanvasRect {}
function Save-CanvasState { 1 }
function Restore-CanvasState {}
function Set-CanvasClip { $true }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst] -and $statement.Name -in
        'global:Sync-AppSettingsPage', 'global:Set-AppSetting', 'global:Show-ShellSettings', 'global:Invoke-SettingsAction', 'global:Get-SettingsHit') {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}
$failures = 0
function Check([bool] $Ok, [string] $What) { if ($Ok) { "  pass $What" } else { "  FAIL $What"; $script:failures++ } }

$dir = [IO.Directory]::CreateTempSubdirectory('app-setting-cards-')
try {
    $global:Profiles = Get-ShellProfiles $dir.FullName '' @()
    $script = Join-Path $dir.FullName 'Demo.canvas.ps1'
    [IO.File]::WriteAllText($script, @'
$s = @{ Theme = 'Dark'; Size = 12; Wrap = $true; Ink = '#336699'; Applied = 0 }
function Settings {
    <#
    .SYNOPSIS
    Demo
    .PARAMETER Theme
    Colors for the page.
    .PARAMETER Size
    Text size, in points.
    #>
    param(
        [ValidateSet('Dark', 'Light', 'Paper')][string] $Theme = 'Dark',
        [ValidateRange(8, 32)][int] $Size = 12,
        [bool] $Wrap = $true,
        [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string] $Ink = '#336699'
    )
    $s.Theme = $Theme; $s.Size = $Size; $s.Wrap = $Wrap; $s.Ink = $Ink; $s.Applied++
}
@{ State = $s; Draw = { param($s, $c, $w, $h) }; Input = { param($s, $e, $x, $y) $false }; Settings = ${function:Settings}.GetNewClosure() }
'@)
    $contract = Get-ShellSettings $script 'Demo'
    $null = Set-ShellSettingValues $global:Profiles $contract 'Settings -Size 20'

    $global:ShellTabs = New-ShellTabs
    $tabs = $global:ShellTabs
    Add-ConsoleTab $tabs -Script ([IO.FileInfo]::new($script))
    $app = $tabs.Active.App
    Check ($app.State.Size -eq 20 -and $app.State.Applied -eq 1) 'saved values reach the app when it opens'

    $tabs.OpenSettings()
    $prefs = $tabs.Settings
    Show-ShellSettings 1 0 100 1400 900 100
    Check ($prefs.Pages[-1] -ceq 'Demo' -and $prefs.Pages.Length -eq 5) 'the app gets the last page of Settings'
    $kinds = @($prefs.Cards | Where-Object Page -eq 4 | ForEach-Object Kind) -join ','
    Check ($kinds -ceq 'Choice,Step,Toggle,Value') "card kinds follow the contract ($kinds)"
    Check ($prefs.AppLabel(301) -ceq '20' -and $prefs.Enabled(302)) 'cards show the saved values'
    Invoke-SettingsAction 104
    Show-ShellSettings 1 0 100 1400 900 100
    Check ($prefs.Category -eq 4 -and [bool]$global:SettingsLayout.Where({ $_.Command -eq 701 }).Count) 'the app page opens from the rail and its plus button can be tapped'

    Invoke-SettingsAction 701
    Check ($app.State.Size -eq 21 -and (Get-ShellSettingValues $global:Profiles $contract)['Size'] -ceq '21') 'plus raises the size and saves it'
    Invoke-SettingsAction 301
    Check ($app.State.Size -eq 12) 'tapping the value resets it'
    Invoke-SettingsAction 302
    Check (!$app.State.Wrap) 'the toggle turns wrapping off'
    Invoke-SettingsAction 300
    Show-ShellSettings 1 0 100 1400 900 100
    $option = $global:SettingsViewport.Choices.Keys | Where-Object { $global:SettingsViewport.Choices[$_].Value -ceq 'Paper' }
    Check ($null -ne $option) 'the choice opens its options'
    Invoke-SettingsAction $option
    Check ($app.State.Theme -ceq 'Paper' -and $global:SettingsViewport.Expanded -eq 0) 'picking an option applies it'
    Show-ShellSettings 1 0 100 1400 900 100
    Check ($prefs.AppLabel(300) -ceq 'Paper') 'the card shows the new choice'
    Invoke-SettingsAction 303
    Check ($prefs.Warning -like '*Set-ShellSetting*' -and $app.State.Ink -ceq '#336699') 'a color says where to change it'
    Check ($contract.Invocation((Get-ShellSettingValues $global:Profiles $contract)) -ceq "Settings -Theme 'Paper' -Wrap:`$false") 'the console sees the same saved values'

    foreach ($region in $global:SettingsLayout) {
        if ((Get-SettingsHit (($region.X + $region.R) / 2) (($region.Y + $region.B) / 2)) -ne $region.Command) { Check $false "card $($region.Command) can be reached" }
    }
    Add-ConsoleTab $tabs
    $tabs.OpenSettings()
    Show-ShellSettings 1 0 100 1400 900 100
    Check ($prefs.Pages.Length -eq 4 -and !$prefs.AppName) 'a console tab leaves the page out'
}
finally { $dir.Delete($true) }
if ($failures) { throw "$failures app settings checks failed." }
'[PASS] The Settings page draws, saves and applies the open app''s own settings'
