#requires -Version 7.7
# Run in a fresh process like the app's UI runspace.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/Console.psm1"
Import-Module "$PSScriptRoot/../modules/ConsoleSession.psm1"
Import-Module "$PSScriptRoot/../modules/ShellProfiles.psm1"
$root=[IO.Directory]::CreateTempSubdirectory('profile-test-')
$global:ShellTabs=New-ShellTabs
$global:ConsoleOptions=@{}
function Start-LooperTimer {}
$source=Join-Path $PSScriptRoot '../modules/Start-Console.ps1'
if (!(Test-Path $source)) { $source=Join-Path $PSScriptRoot '../scripts/console/Start-Console.ps1' }
$tree=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
$entry=$tree.EndBlock.Statements.Where({$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'global:Open-ConsoleTab'})
. ([scriptblock]::Create($entry[0].Extent.Text))
try {
    $sample=Get-ShellProfiles $root.FullName (Join-Path $root.FullName Profile.ps1) @('yazi','tool')
    $text='throw "must not execute on discovery"'
    $saved=$ShellTabs.SaveScript($root.FullName,$text)
    $discovered=$ShellTabs.Apps($root.FullName)
    if ($discovered.Length -ne 1 -or $discovered[0].Name -cne $saved -or [IO.File]::ReadAllText($discovered[0].FullName) -cne $text) { throw 'Script import' }
    if ($sample.Entries['pty/yazi'].Arguments[0] -cne $root.FullName -or $sample.Entries['pty/tool'].Arguments.Length) {throw 'PTY startup arguments'}
    foreach ($name in 'Dev','Writing') {
        $dir=$root.CreateSubdirectory("Profiles/$name")
        [IO.File]::WriteAllText((Join-Path $dir.FullName 'Profile.ps1'),'$global:identity = $PROFILE')
    }
    # A profile that declares its own settings: -Command runs after the profile, as PowerShell parses it.
    $dir=$root.CreateSubdirectory('Profiles/Tools')
    [IO.File]::WriteAllText((Join-Path $dir.FullName 'Profile.ps1'),@'
function Settings {
    param([string] $Command = '', [string] $Greeting = 'hello')
    $global:greeting = $Greeting
}
$global:identity = $PROFILE
'@)
    $legacy=Join-Path $root.FullName Profile.ps1
    $global:Profiles=Get-ShellProfiles $root.FullName $legacy @('tool')
    $tools=Get-ShellSettings (Join-Path $dir.FullName 'Profile.ps1') 'Profile Tools'
    $line=@'
Settings -Greeting 'hi there' -Command 'function global:Count { $args.Count }; $global:counted = Count ''a b'' "c d" e'
'@
    $null=Set-ShellSettingValues $Profiles $tools $line
    Set-ProfileChoice $Profiles Default Dev
    Set-ProfileChoice $Profiles Schemes 'One Half Dark'
    Set-ProfileChoice $Profiles Edit Writing
    Set-ProfileChoice $Profiles Syntax 'PowerPad Light'
    if ((Get-ProfileColorScope $Profiles) -cne 'Only this profile') {throw 'Color scope of one profile'}
    Set-ProfileChoice $Profiles Edit Defaults
    if ((Get-ProfileColorScope $Profiles) -cne 'Every profile but Writing, which has its own') {throw "Color scope of all profiles: $(Get-ProfileColorScope $Profiles)"}
    $global:Profiles=Get-ShellProfiles $root.FullName $legacy @('tool')
    Open-ConsoleTab
    Open-ConsoleTab Tools
    Open-ConsoleTab Writing
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while (Receive-ShellTabs $ShellTabs) {
        if ($timer.Elapsed.TotalSeconds -gt 15) { throw 'Profile timeout' }
        Start-Sleep -Milliseconds 15
    }
    if ($ShellTabs.Items[0].ProfileId -ne 'Dev' -or $ShellTabs.Active.ProfileId -ne 'Writing') {throw 'Profile resolution'}
    $proxy=$ShellTabs.Items[1].Session.Runspace.SessionStateProxy
    if ($proxy.GetVariable('counted') -ne 3) {throw "Profile -Command argument boundaries: $($proxy.GetVariable('counted'))"}
    if ($proxy.GetVariable('greeting') -cne 'hi there') {throw 'Profile Settings values'}
    if ($null -ne $proxy.GetVariable('ShellProfileCommand') -or $null -ne $proxy.GetVariable('ShellProfileValues')) {throw 'Startup variables leaked into the session'}
    if ($null -ne $ShellTabs.Items[0].Session.Runspace.SessionStateProxy.GetVariable('greeting')) {throw 'Settings ran for a profile without them'}
    foreach ($tab in $ShellTabs.Items) {
        $path=$tab.Session.Runspace.SessionStateProxy.GetVariable('identity')
        if ($path -ne (Join-Path $root.FullName "Profiles/$($tab.ProfileId)/Profile.ps1") -or $tab.ProfileMarker) {throw "Startup failed $path"}
        if ((Get-ProfileChoice $Profiles $tab.ProfileId Schemes) -ne 'One Half Dark') {throw 'Palette inheritance'}
    }
    if ((Get-ProfileChoice $Profiles Dev Syntax) -eq (Get-ProfileChoice $Profiles Writing Syntax)) {throw 'Syntax override leaked'}
    Set-ConsoleScheme $Profiles.Schemes['Solarized Dark']
    if ((Resolve-ConsoleColor 0 0) -ne 0x002b36 -or (Resolve-ConsoleColor 1 1) -ne 0xdc322f) {throw 'Palette'}
    $echo=Format-ConsoleHighlight 'return 42' $Profiles.Syntax['PowerPad Dark']
    if (!$echo.Contains("`e[38;2;213;168;240m") -or (Resolve-ConsoleColor 1 1) -ne 0xdc322f) {throw 'Syntax/ANSI separation'}
    'PASS default resolution, isolated profile startup, profile -Command and settings, persistence and independent syntax/ANSI colors'
}
finally {
    foreach ($tab in $ShellTabs.Items) { $tab.Close() }
    $root.Delete($true)
}
