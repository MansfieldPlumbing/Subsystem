#requires -Version 7.7
<#
.SYNOPSIS
Acquire one pinned ARM64 executable for setup.ps1 -NativeExecutable.
.DESCRIPTION
Use -Entry for a ZIP member, omit for a raw ELF. No archive paths are
extracted. The -Yazi preset opens the workspace file browser. setup.ps1
remains responsible for validating the full static ELF and APK.
#>
[CmdletBinding(DefaultParameterSetName='Download')]
param(
    [Parameter(Mandatory,ParameterSetName='Yazi')][switch]$Yazi,
    [Parameter(Mandatory,ParameterSetName='Download')][ValidatePattern('^[a-z0-9][a-z0-9-]{0,47}$')][string]$Name,
    [Parameter(Mandatory,ParameterSetName='Download')][uri]$Uri,
    [Parameter(Mandatory,ParameterSetName='Download')][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$Sha256,
    [Parameter(ParameterSetName='Download')][string]$Entry,
    [Parameter(Mandatory)][string]$Directory
)
$ErrorActionPreference='Stop'
if ($Yazi) {
    $Name='yazi'
    $Uri=[uri]'https://github.com/sxyazi/yazi/releases/download/v26.9.1/yazi-aarch64-unknown-linux-musl.zip'
    $Sha256='dd569daecaae914185f295634109295ccd25c1b42b02eb89a74f651970024f2e'
    $Entry='yazi-aarch64-unknown-linux-musl/yazi'
}
if (!$Uri.IsAbsoluteUri -or $Uri.Scheme -ne 'https' -or $Name -cnotmatch '\A[a-z0-9][a-z0-9-]{0,47}\z') { throw 'Use HTTPS and a lowercase tool name.' }
$folder=[IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory))
$target=Join-Path $folder.FullName $Name
$temp=$target+'.'+[guid]::NewGuid().ToString('N')
try {
    Invoke-WebRequest -Uri $Uri -OutFile $temp
    if ((Get-FileHash -LiteralPath $temp).Hash -ne $Sha256) { throw 'Download SHA-256 mismatch' }
    $binary=$temp
    if ($Entry) {
        $zip=[IO.Compression.ZipFile]::OpenRead($temp)
        try {
            $matchesFound=@($zip.Entries.Where({$_.FullName -ceq $Entry}))
            if ($matchesFound.Count -ne 1 -or $matchesFound[0].Length -gt 512MB) { throw 'Missing, duplicate or oversized executable' }
            $binary=$temp+'.elf'
            [IO.Compression.ZipFileExtensions]::ExtractToFile($matchesFound[0],$binary)
        } finally { $zip.Dispose() }
    }
    $header=[byte[]]::new(20)
    $file=[IO.File]::OpenRead($binary)
    try { $file.ReadExactly($header,0,20) } finally { $file.Dispose() }
    if ([Convert]::ToHexString($header,0,6) -cne '7F454C460201' -or [BitConverter]::ToUInt16($header,18) -ne 183) { throw 'Expected a little-endian AArch64 ELF64 executable' }
    $digest=(Get-FileHash -LiteralPath $binary).Hash
    if ([IO.File]::Exists($target)) {
        if ((Get-FileHash -LiteralPath $target).Hash -ne $digest) { throw "Different binary already exists at $target" }
    } else { [IO.File]::Move($binary,$target) }
    @{NativeExecutable=$target;NativeExecutableSha256=$digest}
} finally {
    [IO.File]::Delete($temp)
    [IO.File]::Delete($temp+'.elf')
}
