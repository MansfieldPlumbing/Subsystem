#requires -Version 7.7
# Loads PSC faculties the way setup.ps1 does: a faculty that depends on others
# brings their declarations, and a class whose name a constructor shares is
# still found. Needs a PSC with the Rsa faculty, which depends on Sha256.
param([Parameter(Mandatory)][string] $Psc)
Set-StrictMode -Version Latest
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '../setup.ps1'),[ref]$null,[ref]$null)
$f=$ast.Find({$args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Get-PscFaculty'},$true)
. ([scriptblock]::Create($f.Extent.Text))
$PscPath=$Psc; $script:PscFaculties=$null; $script:PscDocument=$null; $script:PscApi=$null
$rsa=(Get-PscFaculty -Faculty Rsa).GetType('PscRsa',$true)
$key=[Security.Cryptography.RSA]::Create(2048); $p=$key.ExportParameters($true); $m=[byte[]](1..99)
"Rsa faculty with its Sha256 dependency signs like .NET: " + ([Convert]::ToHexString($rsa.GetMethod('Sign').Invoke($null,@($m,$p.Modulus,$p.D))) -ceq [Convert]::ToHexString($key.SignData($m,'SHA256',[Security.Cryptography.RSASignaturePadding]::Pkcs1)))
"Surface (primary has a constructor): " + ((Get-PscFaculty -Faculty Surface).GetType('SurfaceDrawList',$true).Name)
"AndroidSurface brings Surface: " + ((Get-PscFaculty -Faculty AndroidSurface).GetType('AndroidCanvasBridge',$true).Name)
"Missing optional: " + ($null -eq (Get-PscFaculty -Faculty NoSuch -Optional))
