#requires -Version 7.0
<#
.SYNOPSIS
Checks that PSC's ELF writer produces a store library setup.ps1 accepts.

.DESCRIPTION
With -PscPath, setup.ps1 writes the assembly-store library through
New-PscElfPayloadLibrary (PSC's PscElfCodeLibrary) instead of
New-ElfPayloadLibrary. This test loads setup.ps1's functions from its syntax
tree, writes a library both ways for each target with a fixed pseudo-random
payload, and runs setup.ps1's own Test-ElfPayloadLibrary on both. The two
writers lay the file out differently, so the bytes are not expected to match;
the payload, symbol, soname and loader-visible tables must.

Exit code: the number of failed checks.

.EXAMPLE
pwsh -NoProfile -File tools/Test-PscElfPayload.ps1 -PscPath ../psc/PSC.ps1
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $PscPath, [int] $PayloadBytes = 70000)

$ErrorActionPreference = 'Stop'
$compiler = (Resolve-Path -LiteralPath $PscPath -ErrorAction Stop).ProviderPath
$root = Split-Path -Parent $PSScriptRoot
$errors = $null
$setupAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'setup.ps1'), [ref]$null, [ref]$errors)
if ($errors.Count) { throw 'setup.ps1 does not parse.' }
foreach ($definition in $setupAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -is [Management.Automation.Language.NamedBlockAst] }, $false)) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
foreach ($name in '$script:Targets', '$script:LibRootManifestSha256') {
    $assignment = @($setupAst.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -ceq $name }, $false))
    if ($assignment.Count -ne 1) { throw "setup.ps1 assigns $name $($assignment.Count) times; exactly one is required." }
    . ([scriptblock]::Create($assignment[0].Extent.Text))
}
$script:RepositoryRoot = $root
$script:LibDirectory = Join-Path $root 'lib'
$script:LibRootManifestPath = 'manifest.json'

$payload = [byte[]]::new($PayloadBytes)
([Random]::new(7)).NextBytes($payload)
$failures = 0
foreach ($architecture in 'arm64', 'x64', 'arm32') {
    $script:Target = $script:Targets[$architecture]
    foreach ($writer in 'local', 'psc') {
        $PscPath = if ($writer -ceq 'psc') { $compiler } else { '' }
        try {
            $library = if ($writer -ceq 'psc') {
                New-PscElfPayloadLibrary -Soname 'libassembly-store.so' -SymbolName 'assembly_store_bundled_assemblies' -Payload $payload -PageSize 16384
            } else {
                New-ElfPayloadLibrary -Soname 'libassembly-store.so' -SymbolName 'assembly_store_bundled_assemblies' -Payload $payload -PageSize 16384
            }
            $null = Test-ElfPayloadLibrary -Library $library -Payload $payload
            Write-Host ('[PASS] {0} {1}: {2} bytes, payload at 0x{3:X}' -f $architecture, $writer, $library.Bytes.Length, $library.PayloadOffset)
        } catch {
            $failures++
            Write-Host "[FAIL] $architecture ${writer}: $($_.Exception.Message)"
        }
    }
}
exit $failures
