# Built-in Cube Surface. The application implementation is compiled by PSC.
$assembly=[Reflection.Assembly]::Load('Pwsh.Stock.Cube')
$type=$assembly.GetType('Surface',$true)
$app=[Activator]::CreateInstance($type)
$session=[SurfaceSession]::new()
foreach ($name in 'Frame','Input','Pointer','Key','Labels') {
    $field=$session.GetType().GetField($name)
    $field.SetValue($session,$type.GetMethod($name).CreateDelegate($field.FieldType,$app))
}
$session
