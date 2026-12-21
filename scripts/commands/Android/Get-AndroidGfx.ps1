[CmdletBinding()]
param([Parameter(Position=0)][string]$Package)
$arguments=@('gfxinfo')
if ($Package) { $arguments+= $Package }
Invoke-AndroidCommand dumpsys $arguments | ConvertFrom-DumpsysTree
