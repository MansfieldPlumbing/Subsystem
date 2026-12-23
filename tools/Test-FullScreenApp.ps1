# Draw and touch a full screen app through the console's own handlers, with
# stand-ins for Android. Run in a fresh process: the handlers are global.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../modules/ConsoleSession.psm1"
$ast=[Management.Automation.Language.Parser]::ParseFile((Resolve-Path "$PSScriptRoot/../scripts/console/Start-Console.ps1").ProviderPath,[ref]$null,[ref]$null)
$global:timers=[Collections.Generic.HashSet[string]]::new(); $global:actions=@{}; $global:strip=0; $global:keyboard=0; $global:closed=0
function Register-InputHandler($Handle) { $script:inputHandler=$Handle }
function Register-ActivityPauseHandler($OnPause) { $script:pauseHandler=$OnPause }
function Register-WindowDrawHandler($Draw) { $script:drawHandler=$Draw }
function Register-LooperTimer($Name,$OnElapsed) { $global:actions[$Name]=$OnElapsed }
function global:Start-LooperTimer($Name,$Milliseconds) { if ($Name) { [void]$global:timers.Add($Name) } }
function global:Stop-LooperTimer($Name) { if ($Name) { [void]$global:timers.Remove($Name) } }
foreach ($name in 'Request-WindowDraw','Hide-WorkspaceKeyboard','Add-CanvasText','Add-CanvasCircle','Restore-CanvasState','Add-CanvasRect','Move-CanvasOrigin','Remove-CanvasPixels','Write-AndroidLog','Show-AppMenu','Show-WorkspaceSettings','Start-ConsoleTab') {
    Set-Item "function:global:$name" ([scriptblock]::Create(''))
}
function global:Add-CanvasRoundRect { $global:strip++ }
function global:Save-CanvasState { 1 }
function global:Set-CanvasClip { $true }
function global:Measure-CanvasText($Text,$Size) { $Text.Length*$Size*0.56 }
function global:Get-CanvasSize { @{Width=1440;Height=3216} }
function global:Get-SystemBarInsets([switch] $Gestures,[switch] $Keyboard) { @{Left=0;Top=130;Right=0;Bottom=$(if ($Keyboard) { [Math]::Max(48,$global:keyboard) } else { 48 })} }
function global:Clear-Canvas($Canvas,$Color) { $global:cleared=$Color }
function global:ConvertTo-CanvasColor([int] $Rgb) { $Rgb }
function global:Get-ProfileChoice { 'x' }
function global:Add-CanvasPixels($Canvas,$Buffer,$Pixels,$Side,$Scale,$Height) { $global:shown="${Side}x$Height" }
function global:New-AudioOutput {
    $output=[pscustomobject]@{Rate=44100;Channels=2;Format=1}
    $output | Add-Member ScriptMethod Write { param($samples,$at,$count) $count }
    $output | Add-Member ScriptMethod Dispose { $global:closed++ }
    foreach ($name in 'FramesWritten','FramesRead','XRunCount') { $output | Add-Member ScriptMethod $name { 0 } }
    $output
}
$global:Profiles=@{Schemes=@{x=@(0,0x0c0c0c)};Syntax=@{x=0}}
$global:G=@{}; $global:ConsoleTabs=New-ConsoleTabs; $tabs=$global:ConsoleTabs
foreach ($statement in $ast.EndBlock.Statements) {
    $text=$statement.Extent.Text
    if (($statement -is [Management.Automation.Language.FunctionDefinitionAst] -and $statement.Name -in 'global:Switch-ConsoleTab','global:Update-TabFocus','global:Show-WorkspaceTabs','global:Start-SurfaceScript','global:Invoke-AppMenuInput') -or
        $text.StartsWith('Register-InputHandler ') -or $text.StartsWith('Register-ActivityPauseHandler ') -or $text.StartsWith('Register-WindowDrawHandler ') -or $text.StartsWith('Register-LooperTimer -Name SurfaceSound ')) { . ([scriptblock]::Create($text)) }
}
function Assert-That([bool] $Condition,[string] $Message) { if (!$Condition) { throw $Message } }
$global:wants=[Collections.Generic.Queue[string]]::new(); $global:pointers=[Collections.Generic.List[string]]::new(); $global:active=$true; $global:reads=0; $global:keys=@()
$session=[Activator]::CreateInstance($tabs.GetType().Assembly.GetType('SurfaceSession',$true))
$session.Labels=[Func[string[]]] { , [string[]]@('App') }
$session.Frame=[Func[int[],int,int,double,bool]] { param($pixels,$w,$h,$seconds) $pixels[0]=-15789805; return $global:active }
$session.Pointer=[Action[int,int,double,double,long]] { param($phase,$id,$x,$y,$time) $global:pointers.Add("$phase $id $([int]$x) $([int]$y)") }
$session.Key=[Func[int,int,int,bool]] { param($code,$action,$meta) $global:keys+=$code; return $global:keys.Count -eq 1 }
$session.ReadAudioPcm16=[Func[int16[],int,int]] { param($pcm,$max) $global:reads++; 100 }
$session.Request=[Func[string]] { if ($global:wants.Count) { $global:wants.Dequeue() } else { '' } }
$global:answers=[Collections.Generic.List[string]]::new()
$session.Answer=[Action[string,string]] { param($kind,$text) $global:answers.Add($kind); if ($kind -ceq 'ready') { $global:wants.Enqueue('full') } }
Add-ConsoleTab $tabs; $shell=$tabs.Active
$tabs.Surface=$session; Open-SurfaceTab $tabs; $app=$tabs.Active
& $drawHandler 1; & $drawHandler 1
Assert-That ($tabs.Bare -and $global:strip -eq 0) 'The tab strip was drawn over the app'
Assert-That ($global:shown -ceq '512x1080' -and $global:cleared -eq 0x0f1113) "Drew $global:shown on $($global:cleared.ToString('x'))"
[void](& $inputHandler @{Type='motion';X=720;Y=131;Action=0;Pointers=1})
Assert-That ($global:pointers[-1] -ceq '0 0 256 0') "The top of the screen reached the app as $($global:pointers[-1])"
$global:keyboard=1200; & $drawHandler 1; Assert-That ($global:shown -ceq '512x670') "Above the keyboard: $global:shown"; $global:keyboard=0; & $drawHandler 1
'PASS a full screen app fills the space between the system bars and above the keyboard, with no tab strip'

Assert-That ((& $inputHandler @{Type='key';Action=1;KeyCode=4;MetaState=0}) -and !(& $inputHandler @{Type='key';Action=1;KeyCode=4;MetaState=0})) 'Back did not go to the app, then to Android'
# Its workspace button: the same running app becomes one tab beside the shell.
$global:pointers.Clear(); $global:wants.Enqueue('workspace'); [void](& $inputHandler @{Type='motion';X=720;Y=500;Action=0;Pointers=1})
Assert-That ($tabs.Active -eq $shell -and $tabs.Items.Count -eq 2 -and $app.App.State.Background -and $global:timers.Contains('SurfaceSound')) 'The workspace did not open beside the app'
Assert-That (!($global:pointers -match '^3 -1') -and !$global:closed) 'Opening the workspace stopped the sound'
$tabs.Bare=$false; Assert-That ($tabs.Layout(1440,3216,0,130,0,48) -and $tabs.ContentTop -gt 130) 'The strip has no room'
$before=$global:reads; foreach ($i in 1..20) { & $global:actions.SurfaceSound }; Assert-That ($global:reads -eq $before+20) 'Sound stopped behind the shell'
Switch-ConsoleTab 7 -Target $app; & $drawHandler 1
Assert-That ($tabs.Active -eq $app -and $tabs.Bare -and !$app.App.State.Background -and !$global:closed) 'Going back did not restore the app'
$global:wants.Enqueue('settings'); & $drawHandler 1
Assert-That ($tabs.Active -eq $tabs.Settings -and $app.App.State.Background) 'Settings did not open over the speaking app'
$global:active=$false; foreach ($i in 1..20) { & $global:actions.SurfaceSound }
Assert-That ($global:closed -eq 1 -and !$app.App.State.Background) 'The sound stream stayed open after the end'
[void](& $inputHandler @{Type='key';Action=1;KeyCode=4;MetaState=0}); Assert-That ($tabs.Active -eq $app) 'Back in Settings did not return to the app'

# Android sends one Back as a press and a release. A menu takes both, and what is behind it neither.
$global:keys=@(1); $global:wants.Clear(); Switch-ConsoleTab 4; $global:AppMenu=@{New=@();Open=@();Unit=10;Section=0;First=0;Focus=-1;Press=-2}
$used=foreach ($action in 0,1) { & $inputHandler @{Type='key';Action=$action;KeyCode=4;MetaState=0;Unicode=0} }
Assert-That (($used -join ',') -ceq 'True,True' -and !$global:AppMenu -and $tabs.Active -eq $tabs.Settings) 'Back closed more than the menu'
$used=foreach ($action in 0,1) { & $inputHandler @{Type='key';Action=$action;KeyCode=4;MetaState=0;Unicode=0} }
Assert-That (($used -join ',') -ceq 'True,True' -and $tabs.Active -eq $app) 'Back did not leave Settings'
$global:answers.Clear(); & $pauseHandler; Assert-That (($global:answers -join ',') -ceq 'pause') 'The app was not told it left the front'

# A script the app needs runs behind it, once, and the workspace still opens on the shell.
$folder=[IO.Directory]::CreateTempSubdirectory('surface-script-'); $before=$env:PWSH_USER_SCRIPTS; $env:PWSH_USER_SCRIPTS=$folder.FullName; $global:ConsoleOptions=@{}
try {
    [IO.File]::WriteAllText("$folder/Wait-Here.ps1",'Start-Sleep 60')
    $count=$tabs.Items.Count; $global:wants.Enqueue("run`nWait-Here"); $global:wants.Enqueue("run`nWait-Here"); & $drawHandler 1
    Assert-That ($tabs.Active -eq $app -and $tabs.Items.Count -eq $count+1 -and !$global:answers.Contains('failed')) 'The script did not start once behind the app'
    foreach ($name in 'Missing','../Wait-Here') { $global:answers.Clear(); $global:wants.Enqueue("run`n$name"); & $drawHandler 1; Assert-That ($global:answers.Contains('failed')) "$name was run" }
    Show-WorkspaceTabs; Assert-That ($tabs.Active -eq $shell) 'The workspace opened on the script'
}
finally { foreach ($tab in $tabs.Items) { if ($tab.Script) { $tab.Close() } }; $env:PWSH_USER_SCRIPTS=$before; $folder.Delete($true) }
'PASS Settings and the workspace open without stopping the sound, and both lead back to the same app'
