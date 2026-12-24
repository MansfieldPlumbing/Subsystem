#requires -Version 7.7
# The console's settings commands against a private copy of the app folders.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$dir = [IO.Directory]::CreateTempSubdirectory('shell-setting-commands-')
$savedApps = $env:PWSH_APP_SCRIPTS; $savedUser = $env:PWSH_USER_SCRIPTS
try {
    $apps = [IO.Directory]::CreateDirectory((Join-Path $dir.FullName 'stock')).FullName
    $user = [IO.Directory]::CreateDirectory((Join-Path $dir.FullName 'user')).FullName
    # Notepad goes in the user folder: a stock Notepad.ps1 makes the profile loader read the compiled PowerPad palette.
    [void][IO.Directory]::CreateDirectory((Join-Path $user 'Apps'))
    Copy-Item (Join-Path $root 'scripts/probes/graphics/Notepad.template.ps1') (Join-Path $user 'Apps/Notepad.ps1')
    [IO.File]::WriteAllText((Join-Path $apps 'Clock.ps1'), "function Settings { param([bool] `$Seconds = `$false) }`n'not run'")
    [IO.File]::WriteAllText((Join-Path $user 'Apps/Plain.ps1'), "'no settings here'")
    $env:PWSH_APP_SCRIPTS = $apps; $env:PWSH_USER_SCRIPTS = $user
    . (Join-Path $root 'scripts/console/ConsoleFunctions.ps1')
    $owners = @(Get-ShellSettingOwner | ForEach-Object Name) -join ','
    if ($owners -cne 'Clock,Notepad') { throw "Owners: $owners" }
    $line = Set-ShellSetting Notepad '-Zoom 150 -StatusBar:$false'
    if ($line -cne 'Settings -Zoom 150 -StatusBar:$false') { throw "Set: $line" }
    $listing = Get-ShellSetting Notepad
    if (!$listing.Contains('-Zoom = 150') -or !$listing.Contains('-StatusBar = false')) { throw "Get: $listing" }
    $refused = $false; try { $null = Set-ShellSetting Notepad '-Zoom 999' } catch { $refused = $true }
    if (!$refused) { throw 'An out-of-range zoom was accepted.' }
    $missing = $false; try { $null = Get-ShellSetting Plain } catch { $missing = $true }
    if (!$missing) { throw 'A script without settings was listed.' }
    if ((Set-ShellSetting clock 'Settings -Seconds') -cne 'Settings -Seconds:$true') { throw 'Clock' }
    '[PASS] Get-ShellSetting and Set-ShellSetting read, check and save app settings'
}
finally {
    $env:PWSH_APP_SCRIPTS = $savedApps; $env:PWSH_USER_SCRIPTS = $savedUser
    $dir.Delete($true)
}
