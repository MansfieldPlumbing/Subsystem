#requires -Version 7.7
param(
    [string] $PscPath = (Join-Path (Resolve-Path "$PSScriptRoot/../../PSC").ProviderPath 'PSC.ps1')
)
$ErrorActionPreference = 'Stop'

$converter = Join-Path $PSScriptRoot 'ConvertFrom-StaticTs.ps1'
$repoRoot = Split-Path $PSScriptRoot -Parent
$workspacePsm1 = Join-Path $repoRoot 'modules/Workspace.psm1'
$tsPath = Join-Path $repoRoot 'scripts/surface/TerminalAppearanceView.ts'
$PscPath = (Resolve-Path -LiteralPath $PscPath).ProviderPath

# 1. Negative controls: strict static subset enforcement
$negatives = @(
    @{ Name = 'reject any'; Pattern = 'Forbidden'; Code = 'export class Bad { Foo(x: any): void {} }' },
    @{ Name = 'reject unknown'; Pattern = 'Forbidden'; Code = 'export class Bad { X: unknown; }' },
    @{ Name = 'reject var'; Pattern = 'var'; Code = 'export class Bad { Run(): void { var x: i32 = 1; } }' },
    @{ Name = 'reject untyped param'; Pattern = 'explicit type annotation'; Code = 'export class Bad { Foo(x): void {} }' },
    @{ Name = 'reject missing return type'; Pattern = 'explicit return type'; Code = 'export class Bad { Foo(x: i32) { return x; } }' },
    @{ Name = 'reject arrow closure'; Pattern = 'Arrow'; Code = 'export class Bad { Run(): void { let f = (x: i32) => x + 1; } }' },
    @{ Name = 'reject eval'; Pattern = 'forbidden'; Code = 'export class Bad { Run(): void { eval("1"); } }' },
    @{ Name = 'reject object literal'; Pattern = 'object literals'; Code = 'export class Bad { Run(): void { let o = { x: 1 }; } }' },
    @{ Name = 'reject array literal'; Pattern = 'array literals'; Code = 'export class Bad { Run(): void { let a: Int32Array = [1, 2]; } }' },
    @{ Name = 'reject type mismatch'; Pattern = 'Cannot initialize'; Code = 'export class Bad { Run(): void { let x: i32 = "hi"; } }' },
    @{ Name = 'reject unknown external method'; Pattern = 'no accessible member'; Code = 'import { SurfaceDrawList } from "../modules/Workspace.psm1"; export class Bad { Run(d: SurfaceDrawList): void { d.DoesNotExist(1); } }' },
    @{ Name = 'reject wrong arity'; Pattern = 'No matching overload'; Code = 'import { SurfaceDrawList } from "../modules/Workspace.psm1"; export class Bad { Run(d: SurfaceDrawList): void { d.Rect(0, 0); } }' }
)

foreach ($neg in $negatives) {
    $threw = $false
    try {
        $null = & $converter -Source $neg.Code -ReferencedPaths $workspacePsm1 -PassThru
    }
    catch {
        $threw = $true
        $msg = $_.Exception.GetBaseException().Message
        if ($msg -notmatch $neg.Pattern) {
            throw "Negative '$($neg.Name)' failed with unexpected message: $msg"
        }
    }
    if (-not $threw) {
        throw "Negative control '$($neg.Name)' unexpectedly succeeded!"
    }
}
'PASS StaticTS rejected all 12 dynamic/untyped/mismatched constructs'

# 2. Emit PowerShell from TerminalAppearanceView.ts & compile deterministically to CoreLib-only IL
$generatedPs = & $converter -Path $tsPath -ReferencedPaths $workspacePsm1 -PassThru
$wsAst = [Management.Automation.Language.Parser]::ParseFile($workspacePsm1, [ref]$null, [ref]$null)
$wsNames = @('WorkspaceTab', 'SettingCard', 'SettingsTab', 'SurfaceTheme', 'SurfaceHitNode', 'SurfaceHitTree', 'SurfaceDrawList')
$wsDecls = @($wsAst.EndBlock.Statements | Where-Object {
    $_ -is [Management.Automation.Language.TypeDefinitionAst] -and $_.Name -in $wsNames
} | ForEach-Object { $_.Extent.Text }) -join "`n`n"

$combined = $wsDecls + "`n`n" + $generatedPs
$parseErrors = $null
$combinedAst = [Management.Automation.Language.Parser]::ParseInput($combined, [ref]$null, [ref]$parseErrors)
if ($parseErrors) { throw $parseErrors[0] }

$stage = [IO.Directory]::CreateTempSubdirectory('static-ts-surface-')
try {
    $dir1 = $stage.CreateSubdirectory('a')
    $dir2 = $stage.CreateSubdirectory('b')
    $dll1 = Join-Path $dir1.FullName 'Pwsh.TerminalAppearance.dll'
    $dll2 = Join-Path $dir2.FullName 'Pwsh.TerminalAppearance.dll'
    $classes = $wsNames + @('AppearanceCommand', 'TerminalAppearanceView')
    $null = & $PscPath -Mode Compile -SourceAst $combinedAst -DeclarationsOnly -Deterministic -ClassNames $classes -OutputPath $dll1 -ErrorAction Stop
    $null = & $PscPath -Mode Compile -SourceAst $combinedAst -DeclarationsOnly -Deterministic -ClassNames $classes -OutputPath $dll2 -ErrorAction Stop

    $b1 = [IO.File]::ReadAllBytes($dll1)
    $b2 = [IO.File]::ReadAllBytes($dll2)
    if (-not [Linq.Enumerable]::SequenceEqual[byte]($b1, $b2)) {
        throw 'StaticTS -> PSC compilation is not deterministic.'
    }

    $asm = [Reflection.Assembly]::Load($b1)
    $nonCore = @($asm.GetReferencedAssemblies() | Where-Object Name -cne 'System.Private.CoreLib')
    if ($nonCore.Count -ne 0) {
        throw "Expected CoreLib-only IL, found extra references: $($nonCore.Name -join ', ')"
    }

    # 3. Execute compiled TerminalAppearanceView across wide + compact scrolled states & pointer hits
    $viewType = $asm.GetType('TerminalAppearanceView', $true)
    $view = [Activator]::CreateInstance($viewType)
    $view.MeasureAndArrange(0, 0, 1200, 720, 48, [IntPtr]::Zero)
    if ($view.DrawList.Count -lt 20 -or $view.HitTree.Hits.Count -ne 10 -or $view.CulledSectionCount -ne 0) {
        throw "Unexpected wide layout counts: ops=$($view.DrawList.Count) hits=$($view.HitTree.Hits.Count) culled=$($view.CulledSectionCount)"
    }

    # Hit scheme 2 (index 2 -> command 12)
    $sw2 = $view.HitTree.Nodes['scheme-2']
    if (-not $view.HandlePointerDown([float](($sw2.X + $sw2.R) * 0.5), [float](($sw2.Y + $sw2.B) * 0.5))) {
        throw 'Failed to hit scheme-2.'
    }
    if ($view.SelectedSchemeIndex -ne 2 -or $view.Theme.Accent -ne (-16777216 -bor 0xf9f1a5)) {
        throw "Scheme 2 did not update theme accent ($($view.Theme.Accent))."
    }

    # Toggle high contrast & font scale up
    $hc = $view.HitTree.Nodes['high-contrast']
    if (-not $view.HandlePointerDown([float](($hc.X + $hc.R) * 0.5), [float](($hc.Y + $hc.B) * 0.5))) {
        throw 'Failed to hit high-contrast switch.'
    }
    $zp = $view.HitTree.Nodes['scale-up']
    if (-not $view.HandlePointerDown([float](($zp.X + $zp.R) * 0.5), [float](($zp.Y + $zp.B) * 0.5))) {
        throw 'Failed to hit scale-up.'
    }
    if (-not $view.HighContrast -or $view.FontScalePercent -ne 110) {
        throw "Contrast or scale update failed: HC=$($view.HighContrast) Scale=$($view.FontScalePercent)"
    }

    # Compact scrolled viewport must cull offscreen sections cleanly
    $view.MeasureAndArrange(0, 0, 420, 170, 40, [IntPtr]::Zero)
    if ($view.MaxScroll -le 0 -or $view.CulledSectionCount -lt 2) {
        throw "Expected vertical culling in compact short viewport: maxScroll=$($view.MaxScroll) culled=$($view.CulledSectionCount)"
    }
    $view.ScrollBy(1000.0)
    if ([Math]::Abs($view.ScrollOffset - $view.MaxScroll) -gt 0.01) {
        throw 'Scroll clamping failed.'
    }
    $view.MeasureAndArrange(0, 0, 420, 170, 40, [IntPtr]::Zero)
    $rst = $view.HitTree.Nodes['reset']
    if ($null -eq $rst -or -not $view.HandlePointerDown([float](($rst.X + $rst.R) * 0.5), [float](($rst.Y + $rst.B) * 0.5))) {
        throw 'Failed to hit reset at bottom of compact scroll view.'
    }
    if ($view.SelectedSchemeIndex -ne 0 -or $view.HighContrast -or $view.FontScalePercent -ne 100 -or $view.ScrollOffset -ne 0) {
        throw 'Reset did not restore defaults.'
    }

    $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b1))
    "PASS StaticTS -> PSC deterministic CoreLib-only IL ($($b1.Length) bytes, sha256=$($sha.Substring(0,16))) and Surface interaction/culling"
}
finally {
    $stage.Delete($true)
}
