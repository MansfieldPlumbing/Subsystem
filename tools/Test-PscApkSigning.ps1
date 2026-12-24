#requires -Version 7.0
<#
.SYNOPSIS
Checks that PSC's APK v2 signer writes the same signed APK as setup.ps1's own.

.DESCRIPTION
setup.ps1 hands APK signing to PSC's PscApkSigner when -PscPath names a PSC
with the ApkSigning faculty. This test makes a throwaway RSA certificate in
memory, builds small archives, signs each with setup.ps1's local signer and
with PSC, and wants the same bytes (RSA PKCS#1 v1.5 is deterministic). Each
signed archive is then read back by both verifiers, setup.ps1's Test-SignedApk
and PSC's PscApkSigner.Verify, and a copy with one flipped byte must be refused
by both. Nothing is written to disk.

Exit code: the number of failed checks.

.EXAMPLE
pwsh -NoProfile -File tools/Test-PscApkSigning.ps1 -PscPath ../psc/PSC.ps1
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $PscPath)

$ErrorActionPreference = 'Stop'
$script:PscSource = $PscPath
$root = Split-Path -Parent $PSScriptRoot
$errors = $null
$setupAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'setup.ps1'), [ref]$null, [ref]$errors)
if ($errors.Count) { throw 'setup.ps1 does not parse.' }
foreach ($name in 'Get-PscFaculty', 'Get-LengthPrefixed', 'Get-ApkContentDigest', 'New-SignedApk', 'Test-SignedApk') {
    $definition = @($setupAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $false))
    if ($definition.Count -ne 1) { throw "setup.ps1 defines $name $($definition.Count) times; exactly one is required." }
    . ([scriptblock]::Create($definition[0].Extent.Text))
}
$script:PscApi = $null; $script:PscDocument = $null; $script:PscFaculties = $null

$rsa = [System.Security.Cryptography.RSA]::Create(2048)
$request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=PSC signing test', $rsa,
    [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
$certificate = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))

function New-TestArchive([int] $Size) {
    $stream = [System.IO.MemoryStream]::new()
    $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    $bytes = [byte[]]::new($Size); [System.Random]::new($Size).NextBytes($bytes)
    $entry = $zip.CreateEntry('assets/payload.bin', [System.IO.Compression.CompressionLevel]::NoCompression)
    $writer = $entry.Open(); $writer.Write($bytes, 0, $bytes.Length); $writer.Dispose()
    $entry = $zip.CreateEntry('AndroidManifest.xml'); $writer = $entry.Open(); $writer.Write([byte[]](3, 0, 8, 0), 0, 4); $writer.Dispose()
    $zip.Dispose()
    , $stream.ToArray()
}

$failures = 0
$signer = (Get-PscFaculty -Faculty 'ApkSigning').GetType('PscApkSigner', $true)
foreach ($size in 1, 4096, 1048575, 1048576, 3145729) {
    $apk = New-TestArchive $size
    $PscPath = $null; $local = New-SignedApk -Apk $apk -Certificate $certificate
    $PscPath = $script:PscSource
    $psc = New-SignedApk -Apk $apk -Certificate $certificate
    try {
        $direct = $signer::Sign($apk, $certificate.RawData, $rsa)
        if ([Convert]::ToHexString($local.Bytes) -cne [Convert]::ToHexString($psc.Bytes) -or
            [Convert]::ToHexString($local.Bytes) -cne [Convert]::ToHexString($direct.Bytes)) { throw 'PSC and setup.ps1 signed different bytes.' }
        # PSC's own SHA-256 and RSA, where this PSC has them, sign the same bytes.
        $own = ''
        if ($signer.GetMethod('SignWith')) {
            $numbers = $rsa.ExportParameters($true)
            $mine = $signer::SignWith($apk, $certificate.RawData, $numbers.Modulus, $numbers.Exponent, $numbers.D)
            if ([Convert]::ToHexString($mine.Bytes) -cne [Convert]::ToHexString($direct.Bytes)) { throw 'PSC signed different bytes without .NET cryptography.' }
            $own = ', the same without .NET cryptography'
        }
        $null = Test-SignedApk -Apk $psc.Bytes -Certificate $certificate
        $verified = $signer::Verify([byte[]]$local.Bytes)
        if ([Convert]::ToHexString($verified.Digest) -cne $local.Digest) { throw 'PSC Verify read a different digest.' }
        $broken = [byte[]]$psc.Bytes.Clone(); $broken[30] = $broken[30] -bxor 1
        $refusedLocal = $false; try { $null = Test-SignedApk -Apk $broken -Certificate $certificate } catch { $refusedLocal = $true }
        $refusedPsc = $false; try { $null = $signer::Verify($broken) } catch { $refusedPsc = $true }
        if (-not ($refusedLocal -and $refusedPsc)) { throw "A damaged archive was accepted (setup.ps1 refused: $refusedLocal, PSC refused: $refusedPsc)." }
        Write-Host ('[PASS] {0}-byte payload: {1} identical bytes{2}, both verifiers accept, both refuse one flipped byte' -f $size, $psc.Bytes.Length, $own)
    } catch { $failures++; Write-Host "[FAIL] $size-byte payload: $($_.Exception.Message)" }
}
exit $failures
