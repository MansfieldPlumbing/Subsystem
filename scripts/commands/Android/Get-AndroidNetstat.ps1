[CmdletBinding()]
param()
Invoke-AndroidCommand dumpsys @('netstats') | ConvertFrom-DumpsysTree
