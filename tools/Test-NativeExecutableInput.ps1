# What setup.ps1 admits as a packaged executable, on images made here: headers only, nothing runs.
$ErrorActionPreference = 'Stop'
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '../setup.ps1'), [ref]$null, [ref]$null)
$function = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Read-NativeExecutableInput' }, $true)
. ([scriptblock]::Create($function.Extent.Text))
$directory = [IO.Directory]::CreateTempSubdirectory('native-input-').FullName

function Test-Image([int] $Type, [string] $Interpreter, [string] $Refusal) {
    $image = [byte[]]::new(32768)
    $put = { param([int] $At, [byte[]] $Bytes) [Array]::Copy($Bytes, 0, $image, $At, $Bytes.Length) }
    & $put 0 ([byte[]](0x7F, 0x45, 0x4C, 0x46, 2, 1, 1))
    & $put 16 ([BitConverter]::GetBytes([uint16]$Type)); & $put 18 ([BitConverter]::GetBytes([uint16]183)); & $put 20 ([BitConverter]::GetBytes([uint32]1))
    & $put 24 ([BitConverter]::GetBytes([uint64]0x400)); & $put 32 ([BitConverter]::GetBytes([uint64]64))
    & $put 52 ([BitConverter]::GetBytes([uint16]64)); & $put 54 ([BitConverter]::GetBytes([uint16]56))
    $headers = 1
    & $put 64 ([BitConverter]::GetBytes([uint32]1)); & $put 68 ([BitConverter]::GetBytes([uint32]5))
    & $put 96 ([BitConverter]::GetBytes([uint64]32768)); & $put 104 ([BitConverter]::GetBytes([uint64]32768)); & $put 112 ([BitConverter]::GetBytes([uint64]16384))
    if ($Interpreter) {
        $name = [Text.Encoding]::ASCII.GetBytes("$Interpreter`0")
        & $put 120 ([BitConverter]::GetBytes([uint32]3)); & $put 124 ([BitConverter]::GetBytes([uint32]4))
        & $put 128 ([BitConverter]::GetBytes([uint64]512)); & $put 152 ([BitConverter]::GetBytes([uint64]$name.Length))
        & $put 512 $name
        $headers = 2
    }
    & $put 56 ([BitConverter]::GetBytes([uint16]$headers))
    $path = Join-Path $directory 'probe'
    [IO.File]::WriteAllBytes($path, $image)
    $said = ''
    try { $read = Read-NativeExecutableInput $path (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash; if ($read.Name -cne 'libpwsh-tool-probe.so') { throw "Name $($read.Name)" } }
    catch { $said = $_.Exception.Message }
    if (($Refusal -and !$said.Contains($Refusal)) -or (!$Refusal -and $said)) { throw "Type $Type '$Interpreter': '$said'" }
}

try {
    Test-Image 2 '' ''
    Test-Image 3 '/system/bin/linker64' ''
    Test-Image 2 '/system/bin/linker64' 'dynamic table or interpreter'
    Test-Image 3 '' 'must name /system/bin/linker64'
    Test-Image 3 '/lib/ld-musl-aarch64.so.1' 'must name /system/bin/linker64'
    $image = Join-Path $directory 'probe'
    $library = Join-Path $directory 'libprobe-arena.so'
    Test-Image 3 '' 'must name /system/bin/linker64'
    [IO.File]::Copy($image, $library, $true)
    $read = Read-NativeExecutableInput $library (Get-FileHash -LiteralPath $library -Algorithm SHA256).Hash -Library
    if ($read.Name -cne 'libprobe-arena.so') { throw "Library name $($read.Name)" }
    'PASS a position-independent library keeps its own name'
    'PASS static and bionic PIE executables are admitted; other interpreters are refused'
}
finally { [IO.Directory]::Delete($directory, $true) }
