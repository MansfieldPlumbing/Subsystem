#requires -Version 7.0
<#
.SYNOPSIS
    Generate README.md from docs/readme-source.md.
.DESCRIPTION
    Edit the source document and run this script to refresh the public README.
    Use -Check to compare the committed output without writing it.
#>
[CmdletBinding()]
param([switch]$Check)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'docs/readme-source.md'
$destination = Join-Path $root 'README.md'
$encoding = [System.Text.UTF8Encoding]::new($false)
$body = [System.IO.File]::ReadAllText($source).Replace("`r`n", "`n").Replace("`r", "`n")
$output = "<!-- Generated from docs/readme-source.md by tools/Update-Readme.ps1. -->`n`n" + $body

if ($Check) {
    if (!(Test-Path -LiteralPath $destination) -or
        [System.IO.File]::ReadAllText($destination).Replace("`r`n", "`n") -cne $output) {
        throw 'README.md is out of date. Run tools/Update-Readme.ps1.'
    }
    Write-Host 'README.md matches its source.'
    return
}

[System.IO.File]::WriteAllText($destination, $output, $encoding)
Write-Host 'Generated README.md.'
