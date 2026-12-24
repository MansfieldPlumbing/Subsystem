#requires -Version 7.0
<#
.SYNOPSIS
Checks that PSC's binary XML and DEX writers produce setup.ps1's manifest and
Java peer byte for byte.

.DESCRIPTION
setup.ps1 describes the manifest as binary XML nodes and the Java peer as a DEX
plan; ConvertTo-BinaryAxml and ConvertTo-DexImage hand them to PSC's BinaryXml
and Dex faculties when -PscPath names a PSC that has them. This test writes
each manifest variant (debuggable or not, with and without a speech service) and each peer variant (plain,
SettingsFirst, SettingsFirst with a Surface) once with the local writers and
once with PSC, wants the same bytes, and has Test-JavaPeerDex read every DEX
back. Nothing is written to disk.

Exit code: the number of failed checks.

.EXAMPLE
pwsh -NoProfile -File tools/Test-PscAndroidFormats.ps1 -PscPath ../psc/PSC.ps1
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $PscPath)

$ErrorActionPreference = 'Stop'
$script:PscSource = $PscPath
$root = Split-Path -Parent $PSScriptRoot
$errors = $null
$setupAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'setup.ps1'), [ref]$null, [ref]$errors)
if ($errors.Count) { throw 'setup.ps1 does not parse.' }
foreach ($name in 'Get-PscFaculty', 'New-ResStringPool', 'ConvertTo-BinaryAxml', 'New-BinaryAxmlManifest',
    'Get-JavaPeerContract', 'ConvertTo-JniDescriptor', 'New-JavaPeerDex', 'ConvertTo-DexImage', 'ConvertTo-PscDexImage', 'Write-Uleb128', 'Get-Adler32', 'Write-ByteSpan', 'Test-JavaPeerDex') {
    $definition = @($setupAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $false))
    if ($definition.Count -ne 1) { throw "setup.ps1 defines $name $($definition.Count) times; exactly one is required." }
    . ([scriptblock]::Create($definition[0].Extent.Text))
}
$script:SpeechServiceClass = 'SpeechService'; $script:PscApi = $null; $script:PscDocument = $null; $script:PscFaculties = $null

function Invoke-Both([scriptblock] $Make) {
    $PscPath = $null; $local = [byte[]](& $Make)
    $PscPath = $script:PscSource; $psc = [byte[]](& $Make)
    , @($local, $psc)
}

$failures = 0
foreach ($case in @($false, ''), @($true, ''), @($true, 'Kokoroku')) {
    $debuggable, $speech = $case
    $script:BuildContext = @{}; if ($speech) { $script:BuildContext.Speech = $speech }
    try {
        $pair = Invoke-Both { New-BinaryAxmlManifest -PackageName 'dev.mansfieldplumbing.pwsh.preview' -ActivityClassName 'MainActivity' -ActivityLabel 'Pwsh Preview' -MinSdkVersion 26 }
        if ([Convert]::ToHexString($pair[0]) -cne [Convert]::ToHexString($pair[1])) { throw 'PSC and setup.ps1 wrote different manifests.' }
        Write-Host ('[PASS] manifest, debuggable {0}, speech {1}: {2} identical bytes' -f $debuggable, [bool]$speech, $pair[1].Length)
    } catch { $failures++; Write-Host "[FAIL] manifest, debuggable ${debuggable}, speech $([bool]$speech): $($_.Exception.Message)" }
}
$descriptor = 'Ldev/mansfieldplumbing/pwsh/preview/MainActivity;'
foreach ($variant in 'plain', 'SettingsFirst', 'SettingsFirst+Surface') {
    $SettingsFirst = $variant -ne 'plain'
    $SurfacePath = if ($variant -eq 'SettingsFirst+Surface') { 'surface.ps1' } else { '' }
    try {
        $pair = Invoke-Both { ConvertTo-DexImage -Plan (New-JavaPeerDex -ClassDescriptor $descriptor) }
        if ([Convert]::ToHexString($pair[0]) -cne [Convert]::ToHexString($pair[1])) { throw 'PSC and setup.ps1 wrote different DEX images.' }
        $report = Test-JavaPeerDex -Dex $pair[1] -ExpectedDescriptor $descriptor
        $contract = Get-JavaPeerContract
        $declared = @($report.Methods.Keys | Where-Object { $report.Methods[$_].Flags -band 0x100 } | ForEach-Object { $_ + $report.Methods[$_].Descriptor } | Sort-Object)
        $expected = @($contract.Natives.Keys | ForEach-Object { $_ + (ConvertTo-JniDescriptor $contract.Natives[$_]) } | Sort-Object)
        if (($declared -join ' ') -cne ($expected -join ' ')) { throw "Natives $($declared -join ' ') do not match the contract $($expected -join ' ')." }
        Write-Host ('[PASS] Java peer, {0}: {1} identical bytes, {2} methods read back' -f $variant, $pair[1].Length, $report.Methods.Count)
    } catch { $failures++; Write-Host "[FAIL] Java peer, ${variant}: $($_.Exception.Message)" }
}
foreach ($faculty in 'BinaryXml', 'Dex') {
    if ($null -eq $script:PscFaculties -or -not $script:PscFaculties.ContainsKey($faculty)) { $failures++; Write-Host "[FAIL] PSC's $faculty faculty was never used." }
}
exit $failures
