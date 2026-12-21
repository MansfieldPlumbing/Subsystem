[CmdletBinding()]
param([string[]] $RawServiceList)
# Acquire the actual service names and interface descriptors. Executable verbs
# are available only when their interface contract has itself been acquired.
$services=if ($PSBoundParameters.ContainsKey('RawServiceList')) { Get-AndroidService -RawServiceList $RawServiceList } else { Get-AndroidService }
foreach ($service in $services) {
    [pscustomobject]@{Service=$service.Name; Interface=$service.Interface; Verbs=[string[]]@()}
}
