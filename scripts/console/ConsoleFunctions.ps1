# Shell conveniences acquired from Subsystem-Research's alias table and shell-functions.ps1.
# The canonical PowerShell cmdlets retain their normal provider semantics.
$aliases = [ordered]@{
    sl='Set-Location'; chdir='Set-Location'; pwd='Get-Location'; pushd='Push-Location'; popd='Pop-Location'
    ls='Get-ChildItem'; dir='Get-ChildItem'; gci='Get-ChildItem'; cat='Get-Content'; type='Get-Content'; gc='Get-Content'
    echo='Write-Output'; write='Write-Output'; cp='Copy-Item'; copy='Copy-Item'; cpi='Copy-Item'
    mv='Move-Item'; move='Move-Item'; mi='Move-Item'; rm='Remove-Item'; del='Remove-Item'; rd='Remove-Item'
    ri='Remove-Item'; rmdir='Remove-Item'; erase='Remove-Item'; ren='Rename-Item'; rni='Rename-Item'
    h='Get-History'; history='Get-History'; ghy='Get-History'; clhy='Clear-History'; man='Get-Help'; help='Get-Help'
    gip='Get-ItemProperty'; which='Get-Command'; gcm='Get-Command'; ps='Get-Process'; gps='Get-Process'
    kill='Stop-Process'; sps='Stop-Process'; grep='Select-String'; sls='Select-String'; sort='Sort-Object'
    tee='Tee-Object'; diff='Compare-Object'; compare='Compare-Object'; measure='Measure-Object'
    curl='Invoke-WebRequest'; wget='Invoke-WebRequest'; iwr='Invoke-WebRequest'; irm='Invoke-RestMethod'
    alias='Get-Alias'; gal='Get-Alias'; sal='Set-Alias'; foreach='ForEach-Object'; '%'='ForEach-Object'
    where='Where-Object'; '?'='Where-Object'; select='Select-Object'; clear='Clear-Host'; cls='Clear-Host'
}
foreach ($entry in $aliases.GetEnumerator()) {
    $existing=Get-Item -LiteralPath ('Alias:'+$entry.Key) -ErrorAction Ignore
    if ($existing -and $existing.Definition -ceq $entry.Value) { continue }
    if ($existing) { Set-Alias -Name $entry.Key -Value $entry.Value -Option $existing.Options -Scope Global -Force }
    else { Set-Alias -Name $entry.Key -Value $entry.Value -Scope Global }
}

# The next line typed at the console while this command runs. The console hands it over only while this waits, and Ctrl+C
# ends the wait. The wait is in short steps because a stop cannot interrupt a blocking .NET call.
function global:Read-ConsoleLine {
    if (!$ConsoleInput) { throw 'This host has no console input.' }
    $line = $null
    $ConsoleInput.Asked.Set()
    try {
        while (!$ConsoleInput.Lines.TryTake([ref]$line, 100)) {}
        $line
    }
    finally { $ConsoleInput.Asked.Reset() }
}

function global:Set-ConsoleLocation {
    [CmdletBinding(DefaultParameterSetName='Path')]
    param([Parameter(Position=0,ParameterSetName='Path')][string]$Path,
          [Parameter(Mandatory,ParameterSetName='Literal')][string]$LiteralPath,
          [switch]$PassThru)
    if ($PSCmdlet.ParameterSetName -eq 'Literal') {
        Set-Location -LiteralPath $LiteralPath -PassThru:$PassThru
        return
    }
    if (!$Path) { $Path=if ($env:PWSH_USER_SCRIPTS) { $env:PWSH_USER_SCRIPTS } else { $HOME } }
    try { Set-Location -Path $Path -PassThru:$PassThru -ErrorAction Stop; return }
    catch {
        if ($_.Exception -isnot [Management.Automation.ItemNotFoundException] -or
            (Get-Location).Provider.Name -ne 'FileSystem' -or [WildcardPattern]::ContainsWildcardCharacters($Path)) { throw }
        $requested=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if (![IO.Path]::IsPathFullyQualified($requested)) { throw }
        $root=[IO.Path]::GetPathRoot($requested)
        $resolved=$root
        foreach ($part in $requested.Substring($root.Length).Split([IO.Path]::DirectorySeparatorChar,[StringSplitOptions]::RemoveEmptyEntries)) {
            $exact=[IO.Path]::Combine($resolved,$part)
            if ([IO.Directory]::Exists($exact)) { $resolved=$exact; continue }
            if (![IO.Directory]::Exists($resolved)) { throw }
            $matches=@([IO.DirectoryInfo]::new($resolved).EnumerateDirectories() | Where-Object { [string]::Equals($_.Name,$part,[StringComparison]::OrdinalIgnoreCase) })
            if ($matches.Count -ne 1) { throw }
            $resolved=$matches[0].FullName
        }
        Set-Location -LiteralPath $resolved -PassThru:$PassThru
    }
}
$cdAlias=Get-Item -LiteralPath Alias:cd -ErrorAction Ignore
if ($cdAlias) { Set-Alias cd Set-ConsoleLocation -Option $cdAlias.Options -Scope Global -Force }
else { Set-Alias cd Set-ConsoleLocation -Scope Global }
function global:cd.. { Set-Location .. }
function global:cd... { Set-Location ../.. }
function global:Clear-Host { Write-Host -NoNewline "`e[2J`e[H" }
function global:mkdir { param([Parameter(ValueFromPipeline=$true)][string[]]$Path) process { New-Item -ItemType Directory -Path $Path } }
function global:deltree { param([Parameter(ValueFromPipeline=$true)][string[]]$Path) process { Remove-Item -Recurse -Force -Path $Path } }
function global:ipconfig {
    [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object OperationalStatus -eq 'Up' |
        ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
        Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and ![System.Net.IPAddress]::IsLoopback($_.Address) } |
        Select-Object Address,IPv4Mask
}

# Settings, as the console realizes them. Each app or profile declares its settings with a Settings function in
# its own script; these commands read that contract without running the script, and keep the values with the
# shell's profiles, so a person and an agent change the same settings under the same checks.
function global:Get-ShellSettingOwner {
    [CmdletBinding()]
    param([string]$Name)
    $module=Join-Path $PSScriptRoot 'ShellProfiles.psm1'
    if (![IO.File]::Exists($module)) { $module=Join-Path $PSScriptRoot '../../modules/ShellProfiles.psm1' }
    Import-Module $module -Scope Global -ErrorAction Stop
    $scripts=[ordered]@{}
    foreach ($folder in $env:PWSH_APP_SCRIPTS,$(if ($env:PWSH_USER_SCRIPTS) { [IO.Path]::Combine($env:PWSH_USER_SCRIPTS,'Apps') })) {
        if (!$folder -or ![IO.Directory]::Exists($folder)) { continue }
        foreach ($file in [IO.DirectoryInfo]::new($folder).EnumerateFiles('*.ps1')) {
            if ($file.LinkTarget) { continue }
            $owner=$file.Name.Substring(0,$file.Name.IndexOf('.'))
            if (!$scripts.Contains($owner)) { $scripts[$owner]=$file.FullName }
        }
    }
    if ($env:PWSH_USER_SCRIPTS) {
        $state=Get-ShellProfiles $env:PWSH_USER_SCRIPTS '' @()
        foreach ($entry in $state.Entries.GetEnumerator()) {
            if ($entry.Value.Path -and [IO.File]::Exists($entry.Value.Path)) { $scripts["Profile $($entry.Key)"]=$entry.Value.Path }
        }
    }
    foreach ($pair in $scripts.GetEnumerator()) {
        if ($Name -and ![string]::Equals($pair.Key,$Name,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $contract=Get-ShellSettings $pair.Value $pair.Key
        if ($contract) { $contract }
    }
}

function global:Get-ShellSetting {
    <#
    .SYNOPSIS
    Lists the settings an app or profile declares, with their saved values. Without -Name, lists every owner.
    #>
    [CmdletBinding()]
    param([Parameter(Position=0)][string]$Name)
    $contracts=@(Get-ShellSettingOwner $Name)
    if ($Name -and !$contracts.Count) { throw "No app or profile named $Name declares settings." }
    $state=Get-ShellProfiles $env:PWSH_USER_SCRIPTS '' @()
    foreach ($contract in $contracts) { $contract.Describe((Get-ShellSettingValues $state $contract)) }
}

function global:Set-ShellSetting {
    <#
    .SYNOPSIS
    Sets an app's or profile's settings from a line such as '-Zoom 120 -LineNumbers:$false', checked against
    what the app declares, and prints the command line for the values now saved.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory,Position=0)][string]$Name,[Parameter(Mandatory,Position=1)][string]$Line)
    $contracts=@(Get-ShellSettingOwner $Name)
    if ($contracts.Count -ne 1) { throw "No app or profile named $Name declares settings." }
    if (!$Line.TrimStart().StartsWith('Settings',[StringComparison]::OrdinalIgnoreCase)) { $Line="Settings $Line" }
    $state=Get-ShellProfiles $env:PWSH_USER_SCRIPTS '' @()
    $contracts[0].Invocation((Set-ShellSettingValues $state $contracts[0] $Line))
}
