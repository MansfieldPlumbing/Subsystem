#requires -Version 7.7
# Checks that the classes Subsystem's modules share with PSC's faculties have
# not drifted apart. Line endings are not compared. setup.ps1 compiles PSC's copy when -PscPath is given and
# the module's copy otherwise, so a difference means the two builds differ.
param([Parameter(Mandatory)][string] $PscPath)
$ErrorActionPreference = 'Stop'
$PscPath = (Resolve-Path -LiteralPath $PscPath).ProviderPath
$modules = [ordered]@{
    Surface = 'modules/Shell.psm1'
    AndroidSurface = 'modules/Shell.psm1'
    Terminal = 'modules/Console.psm1'
    Settings = 'modules/ShellProfiles.psm1'
    SettingsReader = 'modules/ShellProfiles.psm1'
}
$api = & $PscPath -Mode Api
$document = $api.OpenDocument($PscPath)
$failures = [Collections.Generic.List[string]]::new()
$same = 0
foreach ($faculty in $modules.Keys) {
    $unit = @($api.FacultyUnits | Where-Object { $_.Name -ceq $faculty })
    if ($unit.Count -ne 1) { "[SKIP] PSC has no $faculty faculty."; continue }
    $path = Join-Path (Split-Path $PSScriptRoot -Parent) $modules[$faculty]
    $errors = $null
    $scope = [Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$errors)
    if ($errors) { throw $errors[0] }
    $local = @{}
    foreach ($statement in $scope.EndBlock.Statements) {
        if ($statement -is [Management.Automation.Language.TypeDefinitionAst]) { $local[$statement.Name] = $statement.Extent.Text }
    }
    foreach ($name in $unit[0].Declarations) {
        $theirs = @($document.Query('Declaration',$name,'',8) | Where-Object {
            $_.Target -is [Management.Automation.Language.TypeDefinitionAst] -and $_.Target.Name -ceq $name })
        if ($theirs.Count -ne 1) { $failures.Add("PSC declares $($theirs.Count) classes named $name."); continue }
        if (-not $local.ContainsKey($name)) { $failures.Add("$($modules[$faculty]) has no $name."); continue }
        if ($theirs[0].Target.Extent.Text.Replace("`r`n","`n") -cne $local[$name].Replace("`r`n","`n")) { $failures.Add("$name differs between PSC's $faculty faculty and $($modules[$faculty])."); continue }
        $same++
    }
}
if ($failures.Count) { $failures | ForEach-Object { "[FAIL] $_" }; exit 1 }
"[PASS] $same classes are the same in PSC and Subsystem."
