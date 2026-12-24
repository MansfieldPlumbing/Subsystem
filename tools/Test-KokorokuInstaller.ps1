#requires -Version 7.7
# Which KokoroLiveInput.dll the generator installer accepts. No phone: -CheckOnly with
# placeholder files. Pass a Kokoroku checkout with the live generator, and PSC.ps1.
param([Parameter(Mandatory)][string] $Kokoroku, [Parameter(Mandatory)][string] $PscPath)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$PscPath=(Resolve-Path $PscPath).ProviderPath
$folder=[IO.Directory]::CreateTempSubdirectory('installer-').FullName
try {
    foreach ($name in 'libkokoro_generator_tail_skel.so','live-ring.json','tables.bin','weights.bin','Kokoroku.ps1','Kokoroku.dll') { [IO.File]::WriteAllText("$folder/$name",$name) }
    [IO.File]::WriteAllBytes("$folder/scales.bin",[byte[]]::new(4096))
    $source=[IO.File]::ReadAllText((Resolve-Path "$Kokoroku/src/runspace/Kokoro.LiveInput.ps1").ProviderPath)
    function Test-Input([string] $Name,[string] $Text,[bool] $Accept) {
        [IO.File]::WriteAllText("$folder/$Name.ps1",$Text)
        # A process of its own, as on the PC: PSC orders its output differently in each.
        $null=& (Get-Process -Id $PID).Path -NoProfile -File $PscPath -Mode Compile -SourcePath "$folder/$Name.ps1" -DeclarationsOnly -ClassNames KokoroLiveInput -OutputPath "$folder/$Name.dll"
        $refusal=''
        try { $result=@(& "$PSScriptRoot/Install-KokorokuGenerator.ps1" -Kokoroku $Kokoroku -EmissionDirectory $folder -FixtureDirectory $folder -LiveInputAssembly "$folder/$Name.dll" -PscPath $PscPath -Adb none -CheckOnly)[-1] }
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
}
finally { [IO.Directory]::Delete($folder,$true) }
