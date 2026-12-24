#requires -Version 7.7
<#
.SYNOPSIS
Puts Kokoroku's live generator into the installed Kokoroku app, so it can speak.
.DESCRIPTION
Copies the files scripts/apps/Start-KokorokuLive.ps1 needs into the app's private
storage over ADB, checks each by SHA-256, and copies only what changed. The app
connects to the generator by itself at its next start. Needs a debuggable build,
for run-as. Nothing else on the phone is touched, and no other app.

The files must belong together. Kokoroku's build lists them, with their hashes and
the commits that made them, in live-package.clixml beside the generator library. Every
listed file must match. Without that list, which only a test build may lack, just
KokoroLiveInput.dll is checked, against what the checkout's own source compiles to.
#>
param(
    # Kokoroku checkout at the live-generator commit that made the files.
    [Parameter(Mandatory)][string] $Kokoroku,
    # Holds libkokoro_generator_tail_skel.so, live-ring.clixml and live-package.clixml.
    [Parameter(Mandatory)][string] $EmissionDirectory,
    # Holds the packed Kokoroku.ps1 and Kokoroku.dll, weights.bin, tables.bin and scales.bin.
    [Parameter(Mandatory)][string] $FixtureDirectory,
    # KokoroLiveInput.dll, compiled from that same commit.
    [Parameter(Mandatory)][string] $LiveInputAssembly,
    # Only without live-package.clixml: PSC.ps1, the version that compiled the DLL.
    [string] $PscPath='',
    # Voice packs (.pt) for voices other than the first.
    [string[]] $VoicePacks=@(),
    # The PowerShell ADB client from Kokoroku's Get-KokoroAdbClient.
    [Parameter(Mandatory)][string] $Adb,
    [ValidatePattern('^[a-zA-Z0-9_.]+$')][string] $Package='dev.mansfieldplumbing.pwsh.kokoroku',
    [string] $Soc='SM8550',
    # For a release: live-package.clixml is required, and must come from clean checkouts.
    [switch] $Release,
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
    "$tail/live-ring.clixml"=Join-Path $EmissionDirectory 'live-ring.clixml'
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
$local=[ordered]@{}
foreach ($target in $files.Keys) { $local[$target]=(Get-FileHash -LiteralPath $files[$target]).Hash.ToLowerInvariant(); "$($local[$target].Substring(0,12))  $target" }
$listPath=Join-Path $EmissionDirectory 'live-package.clixml'
if ([IO.File]::Exists((Join-Path $PWD $listPath)) -or [IO.File]::Exists($listPath)) {
    $list=Import-Clixml -LiteralPath $listPath
    if ($list -isnot [Collections.IDictionary] -or $list['Format'] -isnot [int] -or $list['Format'] -ne 1) { throw 'live-package.clixml is not Format 1.' }
    foreach ($part in 'Library','Packed') {
        $origin=$list[$part]
        if ($origin -isnot [Collections.IDictionary] -or $origin['Commit'] -notmatch '\A[0-9a-f]{40}\z' -or $origin['Clean'] -isnot [bool]) { throw "live-package.clixml does not say which commit made $part." }
        if (!$origin['Clean']) {
            $text="$part was built from $($origin['Commit']) with uncommitted changes."
            if ($Release) { throw "$text A release needs a clean build." }
            Write-Warning $text
        }
    }
    $names=$list['Files']
    if ($names -isnot [Collections.IDictionary]) { throw 'live-package.clixml lists no files.' }
    $targets=@{}
    foreach ($target in $files.Keys) { $targets[$target.Split('/')[-1]]=$target }
    foreach ($name in 'libkokoro_generator_tail_skel.so','live-ring.clixml','tables.bin','weights.bin','scales.bin','Kokoroku.ps1','Kokoroku.dll','KokoroLiveInput.dll','Kokoro.LiveSession.ps1','Native.Binding.psm1') {
        if (!$names.Contains($name)) { throw "live-package.clixml does not list $name." }
    }
    foreach ($name in $names.Keys) {
        if (!$targets.ContainsKey($name)) { throw "live-package.clixml lists $name, which is not among the files to install." }
        if ($names[$name] -isnot [string] -or $names[$name] -ine $local[$targets[$name]]) { throw "$name is not the file live-package.clixml lists: $($files[$targets[$name]])" }
    }
    foreach ($pack in $VoicePacks) {
        if (!$names.Contains([IO.Path]::GetFileName($pack))) { Write-Warning "live-package.clixml does not list $([IO.Path]::GetFileName($pack)), so it is not checked." }
    }
    $checked="$($names.Count) match live-package.clixml (library $($list['Library']['Commit'].Substring(0,7)), packed $($list['Packed']['Commit'].Substring(0,7)))"
}
else {
    if ($Release) { throw "A release needs live-package.clixml beside the generator library: $listPath" }
    Write-Warning 'No live-package.clixml: only KokoroLiveInput.dll is checked. Match the other files by hand.'
    if (!$PscPath) { throw 'Without live-package.clixml, pass -PscPath to check KokoroLiveInput.dll.' }
    # The session and the input class change together. A mismatch would only show on the phone.
    # PSC numbers its references differently from run to run, so equal sources don't give equal files:
    # compare what the images say, with every reference written out by name.
    $opcodes=@{}
    foreach ($field in [Reflection.Emit.OpCodes].GetFields('Public,Static')) { $code=$field.GetValue($null); $opcodes[[int]$code.Value -band 0xFFFF]=$code }
    function Get-ImageContent([byte[]] $Image) {
        $assembly=[Reflection.Assembly]::Load($Image); $module=$assembly.ManifestModule
        $lines=foreach ($type in $assembly.GetTypes()) {
            $name=$type.FullName
            "$name : $($type.BaseType) $($type.Attributes) $($type.GetInterfaces() -join ',')"
            foreach ($field in $type.GetFields('Public,NonPublic,Static,Instance,DeclaredOnly')) {
                if ($field.Attributes -band [Reflection.FieldAttributes]::HasFieldRVA) { throw "$name.$($field.Name) holds raw data, which this check can't compare." }
                "$name.$field $($field.Attributes) $(if ($field.IsLiteral) { $field.GetRawConstantValue() })"
            }
            foreach ($method in @($type.GetConstructors('Public,NonPublic,Static,Instance,DeclaredOnly'))+@($type.GetMethods('Public,NonPublic,Static,Instance,DeclaredOnly'))) {
                $text=[Text.StringBuilder]::new("$name.$method $($method.Attributes)"); $body=$method.GetMethodBody()
                if ($body) {
                    $null=$text.Append(" $($body.InitLocals) $($body.LocalVariables -join ',') $($body.ExceptionHandlingClauses -join ',')")
                    $il=$body.GetILAsByteArray()
                    for ($at=0;$at -lt $il.Length;) {
                        $value=[int]$il[$at++]; if ($value -eq 0xFE) { $value=0xFE00 -bor $il[$at++] }
                        $code=$opcodes[$value]; $null=$text.Append("; $($code.Name) ")
                        $size=switch ($code.OperandType) {
                            'InlineNone' { 0 }
                            { $_ -in 'ShortInlineBrTarget','ShortInlineI','ShortInlineVar' } { 1 }
                            'InlineVar' { 2 }
                            { $_ -in 'InlineI8','InlineR' } { 8 }
                            'InlineSwitch' { 4+4*[BitConverter]::ToInt32($il,$at) }
                            default { 4 }
                        }
                        if ($code.OperandType -eq 'InlineString') { $null=$text.Append($module.ResolveString([BitConverter]::ToInt32($il,$at))) }
                        elseif ($code.OperandType -in 'InlineField','InlineMethod','InlineTok','InlineType') {
                            $member=$module.ResolveMember([BitConverter]::ToInt32($il,$at)); $null=$text.Append("$($member.DeclaringType) $member")
                        }
                        elseif ($size) { $null=$text.Append([Convert]::ToHexString($il,$at,$size)) }
                        $at+=$size
                    }
                }
                $text.ToString()
            }
        }
        # The file's own name is no difference.
        $lines | ForEach-Object { $_.Replace(", $($assembly.FullName)",'') } | Sort-Object -CaseSensitive
    }
    $check=[IO.Directory]::CreateTempSubdirectory('live-input-')
    try {
        $made=Join-Path $check.FullName 'KokoroLiveInput.dll'
        $null=& (Resolve-Path $PscPath).ProviderPath -Mode Compile -SourcePath (Resolve-Path (Join-Path $Kokoroku 'src/runspace/Kokoro.LiveInput.ps1')).ProviderPath -DeclarationsOnly -ClassNames KokoroLiveInput -OutputPath $made
        $expected=@(Get-ImageContent ([IO.File]::ReadAllBytes($made)))
    }
    finally { $check.Delete($true) }
    $given=@(Get-ImageContent ([IO.File]::ReadAllBytes((Resolve-Path $LiveInputAssembly))))
    if (($expected -join "`n") -cne ($given -join "`n")) {
        $changed=@(Compare-Object $expected $given -CaseSensitive | ForEach-Object { ($_.InputObject -split '[;(]')[0] } | Select-Object -Unique -First 3)
        throw "KokoroLiveInput.dll was not built from this checkout's Kokoro.LiveInput.ps1. Different: $($changed -join ', '). Build it again from this commit with this PSC."
    }
    $checked="KokoroLiveInput.dll is this checkout's own"
}
if ($CheckOnly) { "PASS all files are here, and $checked"; return }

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
