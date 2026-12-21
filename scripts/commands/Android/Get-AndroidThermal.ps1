[CmdletBinding()]
param()
Invoke-AndroidCommand dumpsys @('thermalservice') | ConvertFrom-DumpsysTree
