[CmdletBinding()]
param()
Invoke-AndroidCommand dumpsys @('alarm') | ConvertFrom-DumpsysTree
