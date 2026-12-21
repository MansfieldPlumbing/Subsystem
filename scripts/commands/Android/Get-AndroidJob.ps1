[CmdletBinding()]
param()
Invoke-AndroidCommand dumpsys @('jobscheduler') | ConvertFrom-DumpsysTree
