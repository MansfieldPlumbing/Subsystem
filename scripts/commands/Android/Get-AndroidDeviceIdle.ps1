[CmdletBinding()]
param()
Invoke-AndroidCommand dumpsys @('deviceidle') | ConvertFrom-DumpsysTree
