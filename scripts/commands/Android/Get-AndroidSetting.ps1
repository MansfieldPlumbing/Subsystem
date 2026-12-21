[CmdletBinding()]
param([Parameter(Position=0)][string]$Key,
      [Parameter(Position=1)][ValidateSet('global','system','secure')][string]$Scope='global')
if (![string]::IsNullOrWhiteSpace($Key)) {
    $value=(Invoke-AndroidCommand settings @('get',$Scope,$Key)).Trim()
    if ($value -ne 'null') { [pscustomobject]@{Scope=$Scope;Key=$Key;Value=$value} }
} else {
    foreach ($item in (Invoke-AndroidCommand settings @('list',$Scope) | ConvertFrom-Settings)) {
        [pscustomobject]@{Scope=$Scope;Key=$item.Key;Value=$item.Value}
    }
}
