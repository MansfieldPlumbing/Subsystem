#requires -Version 7.0
<#
.SYNOPSIS
Checks modules/PlatformBindings.psd1 against PowerPad's Windows imports and
writes docs/platform-bindings.md from it.

.DESCRIPTION
Every Windows entry without a '+' must be a function PowerPad.ps1 imports
through LibraryImport, and every function PowerPad imports must appear in some
row, so the table covers PowerPad's whole Windows surface. Names must be unique
and every row must name a call on each platform. With -Write, the table is
rendered to docs/platform-bindings.md.

Exit code: the number of failed checks.

.EXAMPLE
pwsh -NoProfile -File tools/Test-PlatformBindings.ps1 -PowerPadPath ../Powerpad/PowerPad.ps1 -Write
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $PowerPadPath, [switch] $Write)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$table = Import-PowerShellDataFile -LiteralPath (Join-Path $root 'modules/PlatformBindings.psd1')
$failures = 0

$lines = [IO.File]::ReadAllLines((Resolve-Path -LiteralPath $PowerPadPath).ProviderPath)
$imports = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
for ($i = 0; $i -lt $lines.Length; $i++) {
    $import = [regex]::Match($lines[$i], "LibraryImport\('([^']+)'(.*)\)\]")
    if (-not $import.Success) { continue }
    $library = [IO.Path]::GetFileNameWithoutExtension($import.Groups[1].Value).ToLowerInvariant()
    $entry = [regex]::Match($import.Groups[2].Value, "EntryPoint\s*=\s*'([^']+)'")
    for ($j = $i + 1; $j -lt [Math]::Min($i + 4, $lines.Length); $j++) {
        $method = [regex]::Match($lines[$j], 'static\s+(?:extern\s+)?\[[^\]]+\]\s*([A-Za-z0-9_]+)\s*\(')
        if ($method.Success) {
            $name = if ($entry.Success) { $entry.Groups[1].Value } else { $method.Groups[1].Value }
            [void]$imports.Add("$library!$name"); break
        }
    }
}

$seen = @{}
$covered = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($row in $table.Bindings) {
    if ($seen.ContainsKey($row.Name)) { $failures++; Write-Host "[FAIL] $($row.Name) appears twice." }
    $seen[$row.Name] = $true
    foreach ($platform in 'Windows', 'Android', 'Wayland') {
        if (@($row[$platform]).Count -eq 0) { $failures++; Write-Host "[FAIL] $($row.Name) names no $platform call." }
    }
    foreach ($call in @($row.Windows)) {
        if ($call.StartsWith('+')) { continue }
        if ($imports.Contains($call)) { [void]$covered.Add($call) }
        else { $failures++; Write-Host "[FAIL] $($row.Name): PowerPad does not import $call. Mark it + if it is a call PowerPad lacks." }
    }
}
foreach ($import in $imports) {
    if (-not $covered.Contains($import)) { $failures++; Write-Host "[FAIL] PowerPad imports $import, which no row names." }
}
if ($failures -eq 0) {
    Write-Host ('[PASS] {0} capabilities cover all {1} Windows functions PowerPad imports.' -f $table.Bindings.Count, $imports.Count)
}

# Which Android calls Subsystem already makes: a name search over its own
# sources, not proof that the call works. A java: entry counts when one file
# names both the class (as JNI spells it, a/b/C$Inner) and the member.
$sources = [Collections.Generic.List[string]]::new()
$sources.Add([IO.File]::ReadAllText((Join-Path $root 'setup.ps1')))
foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $root 'modules') -Filter '*.psm1') +
                  @(Get-ChildItem -LiteralPath (Join-Path $root 'scripts') -Filter '*.ps1' -Recurse)) {
    $sources.Add([IO.File]::ReadAllText($file.FullName))
}
function Test-SubsystemCall([string] $Call) {
    $kind, $name = $Call.Split(':', 2)
    if ($kind -cne 'java') {
        $pattern = '\b' + [regex]::Escape($name) + '\b'
        foreach ($text in $sources) { if ([regex]::IsMatch($text, $pattern)) { return $true } }
        return $false
    }
    $parts = $name.Split('.')
    $member = $parts[-1]
    $package = @($parts[0..($parts.Length - 2)] | Where-Object { $_ -cmatch '^[a-z]' })
    $types = @($parts[0..($parts.Length - 2)] | Where-Object { $_ -cmatch '^[A-Z]' })
    $class = ($package -join '/') + '/' + ($types -join '$')
    $memberPattern = if ($member -cmatch '^ACTION_') {
        [regex]::Escape($member) + '|android\.intent\.action\.' + [regex]::Escape($member.Substring(7))
    } else { "['""]" + [regex]::Escape($member) + "['""]" }
    foreach ($text in $sources) {
        if ($text.Contains($class) -and [regex]::IsMatch($text, $memberPattern)) { return $true }
    }
    return $false
}
$made = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$androidCalls = 0
$rowsWithNone = [Collections.Generic.List[string]]::new()
foreach ($row in $table.Bindings) {
    $any = $false
    foreach ($call in @($row.Android)) {
        $androidCalls++
        if (Test-SubsystemCall $call) { [void]$made.Add($call); $any = $true }
    }
    if (-not $any) { $rowsWithNone.Add($row.Name) }
}
Write-Host ('[INFO] Subsystem already makes {0} of {1} Android calls; {2} capabilities have none yet.' -f $made.Count, $androidCalls, $rowsWithNone.Count)

if ($Write) {
    $format = { param($calls) (@($calls) | ForEach-Object { '`' + $_.TrimStart('+') + '`' + $(if ($_.StartsWith('+')) { ' (new)' } elseif ($made.Contains($_)) { ' (in Subsystem)' } else { '' }) }) -join '<br>' }
    $out = [Text.StringBuilder]::new()
    [void]$out.AppendLine('# Platform bindings')
    [void]$out.AppendLine()
    [void]$out.AppendLine('Written by `tools/Test-PlatformBindings.ps1` from `modules/PlatformBindings.psd1`; edit the table, not this page.')
    [void]$out.AppendLine()
    [void]$out.AppendLine('One row is one capability under one honest name, with the calls that realize it on Windows (as PowerPad imports them), Android and Wayland or Linux. "(new)" marks a Windows call PowerPad does not import yet. Android entries say whether they are NDK exports (`ndk:`), JNIEnv functions (`jni:`) or framework calls through JNI (`java:`).')
    [void]$out.AppendLine()
    [void]$out.AppendLine(('"(in Subsystem)" marks an Android call that Subsystem''s own sources already name: {0} of {1}. That is a name search, not proof the call works. These {2} capabilities have no Android call in Subsystem yet: {3}.' -f $made.Count, $androidCalls, $rowsWithNone.Count, ($rowsWithNone -join ', ')))
    foreach ($area in @($table.Bindings | ForEach-Object { $_.Area } | Select-Object -Unique)) {
        [void]$out.AppendLine()
        [void]$out.AppendLine("## $area")
        [void]$out.AppendLine()
        [void]$out.AppendLine('| Capability | Windows | Android | Wayland and Linux |')
        [void]$out.AppendLine('| --- | --- | --- | --- |')
        $why = [Collections.Generic.List[string]]::new()
        foreach ($row in @($table.Bindings | Where-Object { $_.Area -ceq $area })) {
            [void]$out.AppendLine(('| **{0}** | {1} | {2} | {3} |' -f $row.Name, (& $format $row.Windows), (& $format $row.Android), (& $format $row.Wayland)))
            if ($row.Why) { $why.Add("- **$($row.Name):** $($row.Why)") }
        }
        if ($why.Count) { [void]$out.AppendLine(); foreach ($line in $why) { [void]$out.AppendLine($line) } }
    }
    [IO.File]::WriteAllText((Join-Path $root 'docs/platform-bindings.md'), $out.ToString())
}
exit $failures
