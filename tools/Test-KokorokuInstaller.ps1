#requires -Version 7.7
# Which generator files the installer accepts, with and without live-package.clixml. No
# phone: -CheckOnly with placeholder files. Pass a Kokoroku checkout with the live generator, and PSC.ps1.
param([Parameter(Mandatory)][string] $Kokoroku, [Parameter(Mandatory)][string] $PscPath)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PscPath=(Resolve-Path $PscPath).ProviderPath
$folder=[IO.Directory]::CreateTempSubdirectory('installer-').FullName
try {
    foreach ($name in 'libkokoro_generator_tail_skel.so','live-ring.clixml','tables.bin','weights.bin','Kokoroku.ps1','Kokoroku.dll') { [IO.File]::WriteAllText("$folder/$name",$name) }
    [IO.File]::WriteAllBytes("$folder/scales.bin",[byte[]]::new(4096))
    $source=[IO.File]::ReadAllText((Resolve-Path "$Kokoroku/src/runspace/Kokoro.LiveInput.ps1").ProviderPath)
    function Test-Input([string] $Name,[string] $Text,[bool] $Accept) {
        [IO.File]::WriteAllText("$folder/$Name.ps1",$Text)
        # A process of its own, as on the PC: PSC orders its output differently in each.
        $null=& (Get-Process -Id $PID).Path -NoProfile -File $PscPath -Mode Compile -SourcePath "$folder/$Name.ps1" -DeclarationsOnly -ClassNames KokoroLiveInput -OutputPath "$folder/$Name.dll"
        $refusal=''
        try { $result=@(& "$PSScriptRoot/Install-KokorokuGenerator.ps1" -Kokoroku $Kokoroku -EmissionDirectory $folder -FixtureDirectory $folder -LiveInputAssembly "$folder/$Name.dll" -PscPath $PscPath -Adb none -CheckOnly 3>$null)[-1] }
        catch { $refusal=[string]$_ }
        if ($Accept -and ($refusal -or $result -cnotlike 'PASS*')) { throw "$Name was refused: $refusal" }
        if (!$Accept -and $refusal -cnotlike '*was not built from this checkout*') { throw "$Name was not refused as it should be: $refusal" }
        "PASS $Name $(if ($Accept) { 'accepted' } else { "refused: $refusal" })"
    }
    function Edit-Source([string] $Old,[string] $New) {
        if (!$source.Contains($Old)) { throw "The source no longer has '$Old'; choose another change for this test." }
        $source.Replace($Old,$New)
    }
    Test-Input same $source $true
    Test-Input comment "# A comment changes nothing.`n$source" $true
    # The same method names throughout, so only the contents tell these apart.
    Test-Input number (Edit-Source '2221713035' '2221713037') $false
    Test-Input text (Edit-Source 'The run has ended.' 'The run is over.') $false
    Test-Input field (Edit-Source '[bool] $Flushed ' '[int] $Flushed ') $false

    # The whole set against live-package.clixml. The PSC comparison plays no part here.
    $listPath="$folder/live-package.clixml"
    $paths=[ordered]@{}
    foreach ($name in 'libkokoro_generator_tail_skel.so','live-ring.clixml','tables.bin','weights.bin','scales.bin','Kokoroku.ps1','Kokoroku.dll') { $paths[$name]="$folder/$name" }
    $paths['KokoroLiveInput.dll']="$folder/same.dll"; foreach ($name in 'Kokoro.LiveSession.ps1','Native.Binding.psm1') { $paths[$name]="$Kokoroku/src/runspace/$name" }
    function New-List {
        $list=[ordered]@{ Format=1; Library=[ordered]@{ Commit='a'*40; Clean=$true }; Packed=[ordered]@{ Commit='b'*40; Clean=$true }; Files=[ordered]@{} }
        foreach ($name in $paths.Keys) { $list.Files[$name]=(Get-FileHash -LiteralPath $paths[$name]).Hash }
        $list
    }
    function Test-List([string] $Name,$List,[string] $Refusal='',[string] $Warning='',[hashtable] $Options=@{}) {
        if ($List) { $List | Export-Clixml -Depth 4 -LiteralPath $listPath } else { [IO.File]::Delete($listPath) }
        $caught=''; $warnings=@(); $result=@()
        try { $result=@(& "$PSScriptRoot/Install-KokorokuGenerator.ps1" -Kokoroku $Kokoroku -EmissionDirectory $folder -FixtureDirectory $folder -LiveInputAssembly "$folder/same.dll" -Adb none -CheckOnly @Options -WarningVariable warnings 3>$null) }
        catch { $caught=[string]$_ }
        if ($Refusal -and $caught -cnotlike "*$Refusal*") { throw "${Name}: expected a refusal with '$Refusal', got '$caught'." }
        if (!$Refusal -and ($caught -or $result[-1] -cnotlike 'PASS*')) { throw "$Name was refused: $caught" }
        if (("$warnings" -ne '') -ne ($Warning -ne '') -or "$warnings" -cnotlike "*$Warning*") { throw "${Name}: expected the warning '$Warning', got '$warnings'." }
        "PASS list: $Name"
    }
    $release=@{ Release=$true }
    Test-List 'complete' (New-List)
    Test-List 'complete, for a release' (New-List) -Options $release
    foreach ($name in $paths.Keys) {
        $list=New-List; $list.Files.Remove($name); Test-List "$name not listed" $list "does not list $name"
        $list=New-List; $list.Files[$name]='0'*64; Test-List "$name differs" $list "$name is not the file"
    }
    $list=New-List; $list.Files['other.bin']='0'*64; Test-List 'a listed file missing' $list 'lists other.bin'
    foreach ($format in 2,'1',$null) { $list=New-List; $list.Format=$format; Test-List "format '$format'" $list 'not Format 1' }
    foreach ($part in 'Library','Packed') {
        $list=New-List; $list[$part].Clean=$false
        Test-List "$part not clean" $list -Warning "$part was built from"
        Test-List "$part not clean, for a release" $list 'needs a clean build' -Options $release
        $list=New-List; $list[$part].Clean='false'; Test-List "$part clean as text" $list "which commit made $part"
        $list=New-List; $list[$part].Commit='abc'; Test-List "$part without a full commit" $list "which commit made $part"
    }
    [IO.File]::WriteAllText("$folder/voice.pt",'voice')
    Test-List 'a voice not listed' (New-List) -Warning 'does not list voice.pt' -Options @{ VoicePacks="$folder/voice.pt" }
    Test-List 'none' $null -Warning 'No live-package.clixml' -Options @{ PscPath=$PscPath }
    Test-List 'none, for a release' $null 'A release needs live-package.clixml' -Options @{ PscPath=$PscPath; Release=$true }
    Test-List 'none, and no PSC' $null 'pass -PscPath' -Warning 'No live-package.clixml'
}
finally { [IO.Directory]::Delete($folder,$true) }
