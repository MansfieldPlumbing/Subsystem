#requires -Version 7.0
<#
.SYNOPSIS
Checks that PSC's A64 encoder emits the same words as setup.ps1's own encoders.

.DESCRIPTION
setup.ps1 routes its New-A64* encoders to PSC's PscNativeEncoding when -PscPath
is given. This test loads those functions from setup.ps1's syntax tree, encodes
a sweep of operands with the local encoders (no PSC) and again through PSC, and
compares every word. Out-of-range operands must be refused by both. Every PSC
word is also read back with the independent decoder Read-A64Instruction.

Exit code: the number of failed checks.

.EXAMPLE
pwsh -NoProfile -File tools/Test-PscNativeEncoding.ps1 -PscPath ../psc/PSC.ps1
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $PscPath)

$ErrorActionPreference = 'Stop'
$compiler = (Resolve-Path -LiteralPath $PscPath -ErrorAction Stop).ProviderPath
$root = Split-Path -Parent $PSScriptRoot
$errors = $null
$setupAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'setup.ps1'), [ref]$null, [ref]$errors)
if ($errors.Count) { throw 'setup.ps1 does not parse.' }
$names = @('Get-PscFaculty', 'Get-PscNativeEncoding', 'Read-A64Instruction',
    'New-A64MovWide', 'New-A64MovRegister', 'New-A64Adr', 'New-A64LdrUnsigned', 'New-A64BranchRegister',
    'New-A64PairTransfer', 'New-A64AddImmediate', 'New-A64AddRegister', 'New-A64CompareImmediate',
    'New-A64LoadStore', 'New-A64Branch')
foreach ($name in $names) {
    $definition = @($setupAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $false))
    if ($definition.Count -ne 1) { throw "setup.ps1 defines $name $($definition.Count) times; exactly one is required." }
    . ([scriptblock]::Create($definition[0].Extent.Text))
}

# Each case is a call; the same calls run once per encoder.
$cases = [System.Collections.Generic.List[object]]::new()
$regs = 0, 1, 7, 16, 29, 30
foreach ($op in 'movz', 'movn') { foreach ($rd in 0, 5, 31) { foreach ($imm in 0, 1, 0x1234, 0xFFFF) { foreach ($is64 in $true, $false) {
    $cases.Add(@{ F = 'New-A64MovWide'; A = @{ Op = $op; Rd = $rd; Imm16 = $imm; Is64 = $is64 } }) } } } }
foreach ($rd in $regs) { foreach ($rm in $regs) { $cases.Add(@{ F = 'New-A64MovRegister'; A = @{ Rd = $rd; Rm = $rm } }) } }
foreach ($op in 'adr', 'adrp') { foreach ($imm in -1048576, -5, 0, 3, 4096, 1048575, 1048576, -1048577) {
    $cases.Add(@{ F = 'New-A64Adr'; A = @{ Op = $op; Rd = 9; Imm21 = $imm } }) } }
foreach ($off in 0, 8, 4096, 32760, 4) { $cases.Add(@{ F = 'New-A64LdrUnsigned'; A = @{ Rt = 16; Rn = 31; Offset = $off } }) }
foreach ($op in 'br', 'ret') { foreach ($rn in 0, 16, 30) { $cases.Add(@{ F = 'New-A64BranchRegister'; A = @{ Op = $op; Rn = $rn } }) } }
foreach ($op in 'stp-pre', 'ldp-post', 'stp', 'ldp') { foreach ($off in -512, -16, 0, 16, 504, 12, 512) {
    $cases.Add(@{ F = 'New-A64PairTransfer'; A = @{ Op = $op; Rt = 29; Rt2 = 30; Rn = 31; Offset = $off } }) } }
foreach ($rd in 0, 31) { foreach ($rn in 0, 31) { foreach ($imm in 0, 16, 4095) { $cases.Add(@{ F = 'New-A64AddImmediate'; A = @{ Rd = $rd; Rn = $rn; Imm = $imm } }) } } }
foreach ($rd in $regs) { $cases.Add(@{ F = 'New-A64AddRegister'; A = @{ Rd = $rd; Rn = 1; Rm = 2 } }) }
foreach ($rn in $regs) { foreach ($imm in 0, 1, 4095) { $cases.Add(@{ F = 'New-A64CompareImmediate'; A = @{ Rn = $rn; Imm = $imm } }) } }
foreach ($op in 'ldr64', 'ldr32', 'str64') { foreach ($off in 0, 4, 8, 16380, 32760, 2, -8) {
    $cases.Add(@{ F = 'New-A64LoadStore'; A = @{ Op = $op; Rt = 3; Rn = 31; Offset = $off } }) } }
foreach ($op in 'b', 'b.hs', 'cbz', 'cbnz') { foreach ($d in -134217728, -1048576, -4, 0, 4, 1048572, 134217724, 2, 1048576) { foreach ($is64 in $true, $false) {
    $cases.Add(@{ F = 'New-A64Branch'; A = @{ Op = $op; Distance = $d; Rt = 5; Is64 = $is64 } }) } } }

function Invoke-Case($case) {
    $arguments = $case.A
    try { return [pscustomobject]@{ Word = (& $case.F @arguments); Refused = $false } }
    catch { return [pscustomobject]@{ Word = $null; Refused = $true } }
}

$PscPath = ''
$script:PscNativeEncodingType = $null
$local = foreach ($case in $cases) { Invoke-Case $case }

$PscPath = $compiler
$psc = Get-PscNativeEncoding
if ($null -eq $psc) { throw 'PSC did not supply PscNativeEncoding.' }
$routed = foreach ($case in $cases) { Invoke-Case $case }

$failures = 0
$words = 0
$refusals = 0
for ($i = 0; $i -lt $cases.Count; $i++) {
    $a = $local[$i]; $b = $routed[$i]
    $label = '{0} {1}' -f $cases[$i].F, (($cases[$i].A.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')
    if ($a.Refused -ne $b.Refused) {
        $failures++; Write-Host "[FAIL] $label refused locally: $($a.Refused), by PSC: $($b.Refused)"; continue
    }
    if ($a.Refused) { $refusals++; continue }
    if ([uint32]$a.Word -ne [uint32]$b.Word) {
        $failures++; Write-Host ('[FAIL] {0} local {1:X8}, PSC {2:X8}' -f $label, [uint32]$a.Word, [uint32]$b.Word); continue
    }
    try { $null = Read-A64Instruction -Word ([uint32]$b.Word) }
    catch { $failures++; Write-Host ('[FAIL] {0} decoder refused {1:X8}' -f $label, [uint32]$b.Word); continue }
    $words++
}
Write-Host ('[{0}] {1} cases: {2} identical words decoded, {3} refused by both, {4} failures.' -f $(if ($failures) { 'FAIL' } else { 'PASS' }), $cases.Count, $words, $refusals, $failures)
exit $failures
