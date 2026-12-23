#requires -Version 7.4
<#
.SYNOPSIS
Puts Kokoroku's live generator into the installed Kokoroku app, so it can speak.
.DESCRIPTION
Copies the files scripts/apps/Start-KokorokuLive.ps1 needs into the app's private
storage over ADB, checks each by SHA-256, and copies only what changed. The app
connects to the generator by itself at its next start. Needs a debuggable build,
for run-as. Nothing else on the phone is touched, and no other app.
#>
param(
    # Kokoroku checkout at the live-generator commit that made the files.
    [Parameter(Mandatory)][string] $Kokoroku,
    # Holds libkokoro_generator_tail_skel.so and live-ring.json.
    [Parameter(Mandatory)][string] $EmissionDirectory,
    # Holds the packed Kokoroku.ps1 and Kokoroku.dll, weights.bin, tables.bin and scales.bin.
    [Parameter(Mandatory)][string] $FixtureDirectory,
    # KokoroLiveInput.dll, compiled from that same commit.
    [Parameter(Mandatory)][string] $LiveInputAssembly,
    # Voice packs (.pt) for voices other than the first.
    [string[]] $VoicePacks=@(),
    # The PowerShell ADB client from Kokoroku's Get-KokoroAdbClient.
    [Parameter(Mandatory)][string] $Adb,
    [ValidatePattern('^[a-zA-Z0-9_.]+$')][string] $Package='dev.mansfieldplumbing.pwsh.kokoroku',
    [string] $Soc='SM8550',
    # Check the files on this PC and stop.
    [switch] $CheckOnly
)
$ErrorActionPreference='Stop'
. (Join-Path $Kokoroku 'src/jobs/Kokoro.FoldedTables.ps1')
$session=Join-Path $Kokoroku 'src/runspace/Kokoro.LiveSession.ps1'
$apps=Join-Path (Split-Path $PSScriptRoot) 'scripts/apps'
$tail='files/kokoro/generator-tail'
$files=[ordered]@{
    'files/kokoro/Native.Binding.psm1'=Join-Path $Kokoroku 'src/runspace/Native.Binding.psm1'
    'files/kokoro/dsp/libkokoro_generator_tail_skel.so'=Join-Path $EmissionDirectory 'libkokoro_generator_tail_skel.so'
    "$tail/live-ring.json"=Join-Path $EmissionDirectory 'live-ring.json'
    "$tail/tables.bin"=Get-KokoroBuildTables $EmissionDirectory $FixtureDirectory
    "$tail/weights.bin"=Join-Path $FixtureDirectory 'weights.bin'
    "$tail/scales.bin"=Join-Path $FixtureDirectory 'scales.bin'
    "$tail/KokoroLiveInput.dll"=$LiveInputAssembly
    "$tail/Kokoro.LiveSession.ps1"=$session
    "$tail/system/Kokoroku.ps1"=Join-Path $FixtureDirectory 'Kokoroku.ps1'
    "$tail/system/Kokoroku.dll"=Join-Path $FixtureDirectory 'Kokoroku.dll'
    'files/scripts/KokorokuLive.ps1'=Join-Path $apps 'KokorokuLive.ps1'
    'files/scripts/Start-KokorokuLive.ps1'=Join-Path $apps 'Start-KokorokuLive.ps1'
}
foreach ($pack in $VoicePacks) { $files["$tail/system/$([IO.Path]::GetFileName($pack))"]=$pack }
$missing=@($files.Values | Where-Object { ![IO.File]::Exists((Join-Path $PWD $_)) -and ![IO.File]::Exists($_) })
if ($missing.Count) { throw "Missing on this PC:`n$($missing -join "`n")" }
if ((Get-Item $files["$tail/scales.bin"]).Length -ne 4096) { throw 'scales.bin must hold 512 doubles.' }
# The session and the input class change together. A mismatch would only show on the phone.
$type=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Resolve-Path $LiveInputAssembly))).GetType('KokoroLiveInput',$true)
$source=[IO.File]::ReadAllText((Resolve-Path $session))
foreach ($name in [regex]::Matches($source,'(?i)(?:\$feed|\$Live\.Feed|InputType)(?:\.|::)([A-Z][A-Za-z]+)\(').ForEach({ $_.Groups[1].Value }) | Sort-Object -Unique) {
    if ($name -cne 'new' -and !$type.GetMethod($name)) { throw "KokoroLiveInput.dll has no $name. Build it from the same commit as Kokoro.LiveSession.ps1." }
}
$local=[ordered]@{}
foreach ($target in $files.Keys) { $local[$target]=(Get-FileHash -LiteralPath $files[$target]).Hash.ToLowerInvariant(); "$($local[$target].Substring(0,12))  $target" }
if ($CheckOnly) { 'PASS all files are here and belong together'; return }

if ([IO.Path]::GetFileName($Adb) -cne 'adb.ps1') { throw 'Pass -Adb, the PowerShell ADB client (Get-KokoroAdbClient).' }
$phones=@(& $Adb devices -Api | Where-Object { $_.IsAccessible -or $_.Connected } | ForEach-Object { [string]$_.Index } |
    Where-Object { ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -ceq $Soc })
if ($phones.Count -ne 1) { throw "Expected one attached $Soc phone, found $($phones.Count)." }
function Invoke-Phone([string] $Command) {
    # USB can drop for a moment. Every command here can be repeated.
    for ($try=1;;$try++) {
        try { $result=& $Adb shell -Api -Device $phones[0] $Command; break }
        catch [IO.IOException] { if ($try -eq 10) { throw }; Start-Sleep -Seconds 3 }
    }
    if ([int]$result.ExitCode) { throw "The phone refused: $Command" }
    ([string]$result.Stdout).Trim()
}
$temp="/data/local/tmp/kokoroku-$([guid]::NewGuid().ToString('N'))"
$null=Invoke-Phone "run-as $Package mkdir -p files/kokoro/dsp $tail/system files/scripts && mkdir -p $temp"
try {
    # Closed first: a running generator has these files open.
    $null=Invoke-Phone "am force-stop $Package"
    $copied=0
    foreach ($target in $files.Keys) {
        if ((Invoke-Phone "run-as $Package sha256sum $target 2>/dev/null || true").Split(' ')[0] -ceq $local[$target]) { continue }
        for ($try=1;;$try++) {
            try { $null=& $Adb push -Api -Device $phones[0] (Resolve-Path $files[$target]).ProviderPath "$temp/file"; break }
            catch [IO.IOException] { if ($try -eq 10) { throw }; Start-Sleep -Seconds 3 }
        }
        $null=Invoke-Phone "run-as $Package cp $temp/file $target.new"
        if ((Invoke-Phone "run-as $Package sha256sum $target.new").Split(' ')[0] -cne $local[$target]) { throw "$target arrived damaged." }
        $null=Invoke-Phone "run-as $Package mv $target.new $target"
        $null=Invoke-Phone "rm $temp/file"
        $copied++
    }
}
finally { $null=Invoke-Phone "rm -r $temp" }
"PASS $copied of $($files.Count) files copied and checked. Open Kokoroku: it connects by itself."
