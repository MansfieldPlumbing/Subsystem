#requires -Version 7.7
param(
    [string] $PscPath = (Join-Path (Resolve-Path "$PSScriptRoot/../../PSC-latest").ProviderPath 'PSC.ps1'),
    [int] $Warmups = 10,
    [int] $Iterations = 50
)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path $PSScriptRoot -Parent
$script:RepositoryRoot = $repoRoot
$PscPath = (Resolve-Path -LiteralPath $PscPath).ProviderPath

# Load compiled Pwsh.Workspace.dll (exact production image via setup.ps1 helpers)
$setup = Join-Path $repoRoot 'setup.ps1'
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($setup, [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $statement.Name -in 'New-PscWorkspaceImages', 'New-PscModuleImage', 'Get-PscSharedModuleSource', 'New-PscDeclarationImage') {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}
$stage = [IO.Directory]::CreateTempSubdirectory('settings-perf-')
try {
    $SettingsFirst = $true
    $image = New-PscWorkspaceImages $PscPath $stage.FullName
    $wsPath = Join-Path $stage.FullName 'Pwsh.Workspace.dll'
    [IO.File]::WriteAllBytes($wsPath, $image.Workspace)
    $wsAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($wsPath))
    $bridgeType = $wsAsm.GetType('AndroidCanvasBridge', $true)
    $sceneType = $wsAsm.GetType('SurfaceSettingsScene', $true)
    $drawListType = $wsAsm.GetType('SurfaceDrawList', $true)
    $tabsType = $wsAsm.GetType('ConsoleTabs', $true)

    # 1. Verify AndroidCanvasBridge JNI elision + MeasureText cache
    $bridge = [Activator]::CreateInstance($bridgeType)
    $counts = @{
        VoidCalls = 0; SetColor = 0; SetTextSize = 0; SetTypeface = 0
        DrawColor = 0; DrawRect = 0; DrawRoundRect = 0; DrawCircle = 0; DrawText = 0
        MeasureText = 0; NewString = 0; DeleteLocalRef = 0; Save = 0; Restore = 0; Clip = 0; SaveDepth = 1
    }
    $idSetColor = [IntPtr]101
    $idSetSize = [IntPtr]102
    $idSetType = [IntPtr]103
    $idDrawColor = [IntPtr]201
    $idDrawRect = [IntPtr]202
    $idDrawRoundRect = [IntPtr]203
    $idDrawCircle = [IntPtr]204
    $idDrawText = [IntPtr]205
    $idMeasure = [IntPtr]206
    $idSave = [IntPtr]207
    $idRestore = [IntPtr]208
    $idClip = [IntPtr]209
    $idTrans = [IntPtr]210

    $bridge.SetColorId = $idSetColor
    $bridge.SetTextSizeId = $idSetSize
    $bridge.SetTypefaceId = $idSetType
    $bridge.DrawColor = $idDrawColor
    $bridge.DrawRectId = $idDrawRect
    $bridge.DrawRoundRectId = $idDrawRoundRect
    $bridge.DrawCircleId = $idDrawCircle
    $bridge.DrawTextId = $idDrawText
    $bridge.MeasureTextId = $idMeasure
    $bridge.SaveId = $idSave
    $bridge.RestoreToCountId = $idRestore
    $bridge.ClipRectId = $idClip
    $bridge.TranslateId = $idTrans
    $bridge.GetWidth = [IntPtr]211
    $bridge.GetHeight = [IntPtr]212

    $bridge.CallVoidMethodA = [Action[IntPtr, IntPtr, IntPtr, IntPtr]] {
        param($env, $obj, $mid, $argsPtr)
        $counts.VoidCalls++
        if ($mid -eq $idSetColor) { $counts.SetColor++ }
        elseif ($mid -eq $idSetSize) { $counts.SetTextSize++ }
        elseif ($mid -eq $idSetType) { $counts.SetTypeface++ }
        elseif ($mid -eq $idDrawColor) { $counts.DrawColor++ }
        elseif ($mid -eq $idDrawRect) { $counts.DrawRect++ }
        elseif ($mid -eq $idDrawRoundRect) { $counts.DrawRoundRect++ }
        elseif ($mid -eq $idDrawCircle) { $counts.DrawCircle++ }
        elseif ($mid -eq $idDrawText) { $counts.DrawText++ }
        elseif ($mid -eq $idRestore) {
            $target = [Runtime.InteropServices.Marshal]::ReadInt32($argsPtr)
            if ($target -lt 1 -or $target -gt $counts.SaveDepth) { throw "Invalid restore count $target" }
            $counts.SaveDepth = $target
            $counts.Restore++
        }
    }
    $bridge.CallObjectMethodA = [Func[IntPtr, IntPtr, IntPtr, IntPtr, IntPtr]] {
        param($env, $obj, $mid, $argsPtr)
        if ($mid -eq $idSetType) { $counts.SetTypeface++ }
        return [IntPtr]300
    }
    $bridge.CallIntMethodA = [Func[IntPtr, IntPtr, IntPtr, IntPtr, int]] {
        param($env, $obj, $mid, $argsPtr)
        if ($mid -eq $idSave) { $counts.Save++; $prior = $counts.SaveDepth; $counts.SaveDepth++; return [int]$prior }
        return 700
    }
    $bridge.CallFloatMethodA = [Func[IntPtr, IntPtr, IntPtr, IntPtr, float]] {
        param($env, $obj, $mid, $argsPtr)
        $counts.MeasureText++
        return [float]42.0
    }
    $bridge.CallBooleanMethodA = [Func[IntPtr, IntPtr, IntPtr, IntPtr, byte]] {
        param($env, $obj, $mid, $argsPtr)
        if ($mid -eq $idClip) { $counts.Clip++ }
        return [byte]1
    }
    $bridge.NewString = [Func[IntPtr, IntPtr, int, IntPtr]] {
        param($env, $chars, $len)
        $counts.NewString++
        return [IntPtr]400
    }
    $bridge.DeleteLocalRef = [Action[IntPtr, IntPtr]] {
        param($env, $ref)
        $counts.DeleteLocalRef++
    }
    $bridge.ExceptionCheck = [Func[IntPtr, byte]] { param($env) return [byte]0 }
    $bridge.ExceptionDescribe = [Action[IntPtr]] { param($env) }
    $bridge.ExceptionClear = [Action[IntPtr]] { param($env) }

    $monoPtr = [IntPtr]999
    $bridge.Bind([IntPtr]1, [IntPtr]2, $monoPtr)
    try {
        $list = [Activator]::CreateInstance($drawListType)
        $list.Save(); $list.Save(); $list.Restore(1)
        $bridge.Execute([IntPtr]77, $list)
        if ($counts.Restore -ne 1 -or $counts.SaveDepth -ne 1) { throw 'Explicit restore must unwind both saved levels exactly once.' }
        $list.ClearCommands(); $counts.Restore = 0
        $list.Save(); $list.Save(); $list.Restore(2); $list.Restore(-1)
        $bridge.Execute([IntPtr]77, $list)
        if ($counts.Restore -ne 2 -or $counts.SaveDepth -ne 1) { throw 'Mixed explicit and implicit restores must unwind each save exactly once.' }
        $list.ClearCommands(); $counts.Restore = 0
        $list.Save(); $list.Save(); $list.Restore(2)
        $bridge.Execute([IntPtr]77, $list)
        if ($counts.Restore -ne 2 -or $counts.SaveDepth -ne 1) { throw 'Finally must unwind only the remaining save.' }
        'PASS explicit, implicit and final Canvas restores preserve the save stack'

        # MeasureText caching: 100 calls across 4 distinct labels -> only 4 JNI calls
        for ($i = 0; $i -lt 100; $i++) {
            [void]$bridge.MeasureText(("Label-" + ($i % 4)), [float]18.0, $monoPtr)
        }
        if ($counts.MeasureText -ne 4 -or $counts.NewString -ne 4) {
            throw "Expected MeasureText cache to limit JNI calls to 4, got $($counts.MeasureText)"
        }

        # Execute SurfaceSettingsScene + AndroidCanvasBridge Paint state elision test
        $scene = [Activator]::CreateInstance($sceneType)
        $tabs = $tabsType::Open($stage.FullName)
        $tabs.OpenSettings()
        $choiceLabels = [string[]]@('PowerShell', 'PowerShell', 'Campbell', 'OneHalfDark')
        $optionLabels = $null
        $schemeColors = [int[]]@(0xcccccc, 0x0c0c0c, 0xffffff, 0x767676, 0x0c0c0c, 0xc50f1f, 0x13a10e, 0xc19c00, 0x0037da, 0x881798, 0x3a96dd, 0xcccccc, 0x767676, 0xe74856, 0x16c60c, 0xf9f1a5, 0x3b78ff, 0xb4009e, 0x61d6d6, 0xf2f2f2)
        $syntaxColors = [int[]]@(0x6a9955, 0xce9178, 0x9cdcfe, 0xb5cea8, 0x4ec9b0, 0x569cd6)

        $scene.Build($tabs.Settings, [float]0.0, [float]48.0, [float]700.0, [float]1352.0, [float]48.0, [IntPtr]::Zero, $choiceLabels, $optionLabels, $schemeColors, $syntaxColors)
        $counts.NewString = 0; $counts.DeleteLocalRef = 0; $counts.SetColor = 0; $counts.SetTextSize = 0; $counts.SetTypeface = 0

        $bridge.Execute([IntPtr]77, $scene.DrawList)
        $primitiveOps = $counts.DrawRect + $counts.DrawRoundRect + $counts.DrawCircle + $counts.DrawText
        # Uncached per-primitive execution would invoke SetColor once per primitive and SetTypeface/SetTextSize once per DrawText
        $naivePaintCalls = $primitiveOps + ($counts.DrawText * 2)
        $actualPaintCalls = $counts.SetColor + $counts.SetTextSize + $counts.SetTypeface
        if ($actualPaintCalls -ge $naivePaintCalls) {
            throw "Paint elision did not reduce state changes ($actualPaintCalls vs $naivePaintCalls)."
        }
        $elidedPct = [Math]::Round(100.0 * ($naivePaintCalls - $actualPaintCalls) / $naivePaintCalls, 1)
        "PASS AndroidCanvasBridge Paint elision reduced JNI state calls $naivePaintCalls -> $actualPaintCalls (-$elidedPct%), MeasureText cached 100->4 JNI calls"

        # Verify Bridge Execute throughput for 100 frames
        $swBridge = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt 100; $i++) { $bridge.Execute([IntPtr]77, $scene.DrawList) }
        $swBridge.Stop()
        $bridgePerFrameMs = $swBridge.Elapsed.TotalMilliseconds / 100.0
        "INFO Host compiled SurfaceSettingsScene + AndroidCanvasBridge stub-JNI execute: {0:F3} ms/frame (ops={1}, hits={2})" -f $bridgePerFrameMs, $scene.DrawList.Count, $scene.HitTree.Hits.Count
    }
    finally {
        $bridge.Dispose()
    }

    # 2. Full Show-WorkspaceSettings benchmark in Start-Console.ps1 (direct comparison to 97fa73a baseline)
    $startConsole = Join-Path $repoRoot 'scripts/console/Start-Console.ps1'
    $scErrors = $null
    $scAst = [Management.Automation.Language.Parser]::ParseFile($startConsole, [ref]$null, [ref]$scErrors)
    if ($scErrors) { throw $scErrors[0] }
    $fnDefs = @{}
    foreach ($fn in $scAst.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
        $short = $fn.Name -replace '^global:', ''
        $fnDefs[$short] = $fn.Extent.Text
    }

    foreach ($name in 'ConvertTo-CanvasColor', 'Show-WorkspaceSettings', 'Get-SettingsHit', 'Move-SettingsViewport', 'Invoke-SettingsAction') {
        if (-not $fnDefs.ContainsKey($name)) { throw "Missing function $name in Start-Console.ps1" }
        . ([scriptblock]::Create($fnDefs[$name]))
    }

    Import-Module (Join-Path $repoRoot 'modules/WorkspaceProfiles.psm1')
    $global:Profiles = Get-WorkspaceProfiles $stage.FullName 'legacy' @('pwsh', 'bash')
    $global:ConsoleTabs = $tabsType::Open($stage.FullName)
    $global:ConsoleTabs.OpenSettings()
    $global:TabFont = [IntPtr]::Zero
    $global:ConsoleFont = [IntPtr]::Zero
    $global:SettingsViewport = $null

    $stubStats = @{ Total = 0; Text = 0; Rect = 0; RoundRect = 0; Circle = 0 }
    function Add-CanvasRect { $stubStats.Total++; $stubStats.Rect++ }
    function Add-CanvasRoundRect { $stubStats.Total++; $stubStats.RoundRect++ }
    function Add-CanvasCircle { $stubStats.Total++; $stubStats.Circle++ }
    function Add-CanvasText { $stubStats.Total++; $stubStats.Text++ }
    function Save-CanvasState { return 1 }
    function Restore-CanvasState {}
    function Set-CanvasClip { return $true }
    function Move-CanvasOrigin {}
    function Measure-CanvasText { param($Text, $Size, $Typeface) return [float]($Text.Length * $Size * 0.5) }
    function Invoke-AndroidCommand { param($Command) return 'bash' }

    foreach ($case in @(
        @{ Label = 'Portrait 700x1400'; W = 700; H = 1400; Unit = 48; MaxCalls = 130 },
        @{ Label = 'Compact Phone 700x750'; W = 700; H = 750; Unit = 48; MaxCalls = 90 },
        @{ Label = 'Landscape 1600x700'; W = 1600; H = 700; Unit = 48; MaxCalls = 90 }
    )) {
        for ($w = 0; $w -lt $Warmups; $w++) {
            $null = Show-WorkspaceSettings ([IntPtr]1) 0 48 $case.W ($case.H - 48) $case.Unit
        }
        $samples = [double[]]::new($Iterations)
        $stubStats.Total = 0; $stubStats.Text = 0; $stubStats.Rect = 0; $stubStats.RoundRect = 0; $stubStats.Circle = 0
        for ($it = 0; $it -lt $Iterations; $it++) {
            $t0 = [Diagnostics.Stopwatch]::GetTimestamp()
            $null = Show-WorkspaceSettings ([IntPtr]1) 0 48 $case.W ($case.H - 48) $case.Unit
            $samples[$it] = [Diagnostics.Stopwatch]::GetElapsedTime($t0).TotalMilliseconds
        }
        [Array]::Sort($samples)
        $median = $samples[[int][Math]::Floor($Iterations * 0.5)]
        $p95 = $samples[[int][Math]::Floor($Iterations * 0.95)]
        $avgCalls = [Math]::Round($stubStats.Total / [double]$Iterations, 1)
        if ($median -gt 10.0) {
            throw "$($case.Label) median $median ms exceeds 10 ms host budget."
        }
        if ($avgCalls -gt $case.MaxCalls) {
            throw "$($case.Label) draw calls ($avgCalls) exceeded expected limit ($($case.MaxCalls))."
        }
        "PASS Host Show-WorkspaceSettings $($case.Label): median=$($median.ToString('F3')) ms, p95=$($p95.ToString('F3')) ms, avgCalls=$avgCalls, hits=$($global:SettingsViewport.Rect.Count)"
    }
}
finally {
    $stage.Delete($true)
}
