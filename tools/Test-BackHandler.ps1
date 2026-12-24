#requires -Version 7.7
# Runs the emitted Java receiver and Register-BackHandler inside a real Java
# runtime, with small stand-ins for the Android classes. Linux with a JDK.
param([string] $JavaHome=$env:JAVA_HOME)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest   # as setup.ps1
if (!$JavaHome) { $JavaHome=Split-Path (Split-Path ([IO.File]::ResolveLinkTarget((Get-Command javac).Source,$true).FullName)) }
$script:RepositoryRoot=Split-Path $PSScriptRoot -Parent
$script:LibDirectory=Join-Path $script:RepositoryRoot lib
$script:PackageName='dev.mansfieldplumbing.pwsh.codextest'; $script:ActivityClassName='MainActivity'; $script:BuildContext=@{}
$script:PersistedMethods=[Collections.Generic.List[object]]::new()
$tree=[Management.Automation.Language.Parser]::ParseFile("$script:RepositoryRoot/setup.ps1",[ref]$null,[ref]$null)
foreach ($node in $tree.EndBlock.Statements) {
    if ($node -is [Management.Automation.Language.FunctionDefinitionAst] -or
        ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -in '$script:Targets','$script:LibRootManifestPath','$script:LibRootManifestSha256')) { . ([scriptblock]::Create($node.Extent.Text)) }
}
Initialize-ExpressionKit
$script:LibSourceManifest=$script:LibRestoreDirectory=$null
$script:Target=$script:Targets.arm64
$script:JniFunctionTable=Get-JniFunctionTable
$folder=[IO.Directory]::CreateTempSubdirectory('back-handler-')
$script:ApprovedWriteRoots=[Collections.Generic.List[string]]::new(); $script:ApprovedWriteRoots.Add($folder.FullName); $script:WrittenFiles=[Collections.Generic.List[object]]::new()
$PscPath=''; $SurfacePath=''; $SettingsFirst=$false; Invoke-DexStep
$SettingsFirst=$true; Invoke-DexStep
$SurfacePath='app'; Invoke-DexStep
Test-NativePeerMethods -CheckDirectory $folder.FullName

$sources=[ordered]@{
    'android/window/OnBackInvokedCallback'='public interface OnBackInvokedCallback { void onBackInvoked(); }'
    # Android's own dispatcher keeps its callbacks in a HashMap too.
    'android/window/OnBackInvokedDispatcher'='public interface OnBackInvokedDispatcher { void registerOnBackInvokedCallback(int priority, OnBackInvokedCallback callback); }'
    'android/app/Activity'='public class Activity implements android.window.OnBackInvokedDispatcher {
        public java.util.HashMap<Object,Integer> callbacks = new java.util.HashMap<>(); public int left;
        public ClassLoader getClassLoader() { return getClass().getClassLoader(); }
        public android.window.OnBackInvokedDispatcher getOnBackInvokedDispatcher() { return this; }
        public void registerOnBackInvokedCallback(int priority, android.window.OnBackInvokedCallback callback) {
            if (callbacks.containsKey(callback) || callback.equals(this) || !callback.equals(callback) || !callback.toString().contains("Back")) throw new IllegalStateException();
            callbacks.put(callback, priority); if (!callbacks.containsKey(callback)) throw new IllegalStateException(); }
        public boolean moveTaskToBack(boolean nonRoot) { if (nonRoot) left++; return true; }
        public int back() { for (Object one : callbacks.keySet()) ((android.window.OnBackInvokedCallback)one).onBackInvoked(); return left; } }'
    'peer/MainActivity'='public class MainActivity extends android.app.Activity implements java.lang.reflect.InvocationHandler {
        public native Object invoke(Object proxy, java.lang.reflect.Method method, Object[] arguments);
        native void n_onActivityResult(int request, int result, android.content.Intent data);
        native void n_onRequestPermissionsResult(int request, String[] names, int[] results); }'
    'android/content/Intent'='public class Intent { }'
}
$files=foreach ($name in $sources.Keys) {
    $file=Join-Path $folder.FullName "$name.java"; [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file,"package $([IO.Path]::GetDirectoryName($name).Replace('/','.'));`n$($sources[$name])"); $file
}
& "$JavaHome/bin/javac" -d "$folder/out" @files 2>&1 | Out-Null
if ($LASTEXITCODE) { throw 'The stand-in classes did not compile' }

# The receiver as the APK gets it.
$assembly=[Reflection.Emit.PersistedAssemblyBuilder]::new([Reflection.AssemblyName]::new('BackHost'),[object].Assembly)
$module=$assembly.DefineDynamicModule('BackHost.dll')
$owner=$module.DefineType('Dev.MansfieldPlumbing.Pwsh.NativeHost',[Reflection.TypeAttributes]'Public,Abstract,Sealed')
$logType=$module.DefineType('BackHost.Log',[Reflection.TypeAttributes]'Public,Abstract,Sealed')
$log=$logType.DefineMethod('Write',[Reflection.MethodAttributes]'Public,Static',[int],[type[]]@([int],[string],[string]))
$il=$log.GetILGenerator(); $il.Emit([Reflection.Emit.OpCodes]::Ldc_I4_0); $il.Emit([Reflection.Emit.OpCodes]::Ret); [void]$logType.CreateType()
$null=Add-NativePeerMethods -Module $module -Owner $owner -LogWrite $log -ErrorPriority 6
[void]$owner.CreateType()
$stream=[IO.MemoryStream]::new(); $assembly.Save($stream); $loaded=[Reflection.Assembly]::Load($stream.ToArray())

# AndroidCanvas's own functions. The module as a whole needs Android to load.
$Interop=[Runtime.InteropServices.Marshal]; $I=[IntPtr]; $script:DelegateTypes=@{}; $script:PscJni=$null; $script:PscJniArguments=$false; $script:BackIds=$null
$script:Emit=[Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly([Reflection.AssemblyName]::new('BackCalls'),'Run').DefineDynamicModule('Calls')
$canvas=[Management.Automation.Language.Parser]::ParseFile("$script:RepositoryRoot/modules/AndroidCanvas.psm1",[ref]$null,[ref]$null)
$wanted='Get-NativeDelegateType','New-NativeFunction','Get-JniFunction','Assert-NoJavaException','Invoke-WithUtf8','Get-JavaClass','Get-JavaMethod','New-JavaString','Remove-JavaLocalRef','Invoke-JavaCall','ConvertFrom-JavaString','Get-ActivityObject','Register-BackHandler','Register-ActivityPauseHandler'
foreach ($node in $canvas.EndBlock.Statements) {
    if (($node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $wanted) -or
        ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -ceq '$script:JniSlot')) { . ([scriptblock]::Create($node.Extent.Text)) }
}
$script:Problems=[Collections.Generic.List[string]]::new()
function Write-AndroidLog($Text) { $script:Problems.Add($Text) }

$library=[Runtime.InteropServices.NativeLibrary]::Load("$JavaHome/lib/server/libjvm.so")
$options=$Interop::AllocHGlobal(32); $path=$Interop::StringToCoTaskMemUTF8("-Djava.class.path=$folder/out"); $signals=$Interop::StringToCoTaskMemUTF8('-Xrs')
foreach ($entry in @(0,$path),@(8,[IntPtr]::Zero),@(16,$signals),@(24,[IntPtr]::Zero)) { $Interop::WriteIntPtr($options,$entry[0],$entry[1]) }
$settings=$Interop::AllocHGlobal(24); $Interop::WriteInt32($settings,0,0x10008); $Interop::WriteInt32($settings,4,2); $Interop::WriteIntPtr($settings,8,$options); $Interop::WriteInt64($settings,16,0)
$slots=$Interop::AllocHGlobal(16)
$create=New-NativeFunction ([Runtime.InteropServices.NativeLibrary]::GetExport($library,'JNI_CreateJavaVM')) ([int]) @($I,$I,$I)
if ($create.Invoke($slots,[IntPtr]::Add($slots,8),$settings) -ne 0) { throw 'Java did not start' }
$script:JniEnv=$Interop::ReadIntPtr($slots,8)
$script:Jni=@{}
foreach ($entry in @('ExceptionCheck',[byte]),@('ExceptionDescribe',[void]),@('ExceptionClear',[void]),@('FindClass',$I,$I),@('NewGlobalRef',$I,$I),@('DeleteLocalRef',[void],$I),
    @('GetMethodID',$I,$I,$I,$I),@('GetStaticMethodID',$I,$I,$I,$I),@('NewString',$I,$I,[int]),@('NewObjectA',$I,$I,$I,$I),@('CallObjectMethodA',$I,$I,$I,$I),@('CallStaticObjectMethodA',$I,$I,$I,$I),
    @('CallVoidMethodA',[void],$I,$I,$I),@('CallIntMethodA',[int],$I,$I,$I),@('CallBooleanMethodA',[byte],$I,$I,$I),@('GetStringLength',[int],$I),@('GetStringChars',$I,$I,$I),@('ReleaseStringChars',[void],$I,$I)) {
    $script:Jni[$entry[0]]=Get-JniFunction $entry[0] $entry[1] ([type[]]@($entry | Select-Object -Skip 2))
}
$class=Get-JavaClass 'peer/MainActivity'
$peer=$script:Jni.NewGlobalRef.Invoke($script:JniEnv,(Invoke-JavaCall $script:Jni.NewObjectA $class (Get-JavaMethod $class '<init>' '()V')))
$back=Get-JavaMethod $class 'back' '()I'
$script:Activity=$Interop::AllocHGlobal(64); $callbacks=$Interop::AllocHGlobal(128)
foreach ($entry in @(0,$callbacks),@(8,$Interop::ReadIntPtr($slots,0)),@(16,$script:JniEnv),@(24,$peer)) { $Interop::WriteIntPtr($script:Activity,$entry[0],$entry[1]) }
$null=$loaded.GetType('Dev.MansfieldPlumbing.Pwsh.JavaPeers',$true).GetMethod('Bind').Invoke($null,[object[]]@($script:Activity))

$script:Events=[Collections.Generic.List[string]]::new(); $script:Uses=''; $script:AfterInput={ $script:Events.Add('after') }
$script:HandleInput={ param($event) if ($event.KeyCode -ne 4) { throw 'Not Back' }; $script:Events.Add("$($event.Action)"); if ($script:Uses -ceq 'throw') { throw 'Deliberate' }; "$($event.Action)" -ceq $script:Uses }
function Test-Back([string] $Uses,[int] $Left) {
    $script:Uses=$Uses; $script:Events.Clear()
    $count=Invoke-JavaCall $script:Jni.CallIntMethodA $peer $back
    if ($count -ne $Left -or ($Uses -cne 'throw' -and ($script:Events -join ',') -cne '0,1,after')) { throw "Back used by '$Uses': left $count times, events $($script:Events -join ',')" }
}
$script:Level=35; function Get-AndroidApiLevel { $script:Level }

Register-BackHandler
if ((Invoke-JavaCall $script:Jni.CallIntMethodA $peer $back) -ne 0 -or $script:Events.Count) { throw 'Registered on an Android that still sends the key' }
$script:Level=36; Register-BackHandler
Test-Back 0 0; Test-Back 1 0; Test-Back none 1; Test-Back 1 1
[GC]::Collect(); [GC]::WaitForPendingFinalizers(); Test-Back 1 1
if ($script:Problems.Count) { throw ($script:Problems -join '; ') }
Test-Back throw 2
if ($script:Problems.Count -ne 1 -or $script:Problems[0] -notmatch 'Deliberate') { throw 'A failing handler went unreported' }
Register-ActivityPauseHandler { $script:Events.Add('pause') }
$script:Events.Clear()
$pause=New-NativeFunction ($Interop::ReadIntPtr($callbacks,24)) ([void]) @($I)
$pause.Invoke($script:Activity); if (($script:Events -join ',') -cne 'pause') { throw 'Pause was not delivered' }
$folder.Delete($true)
'PASS Back reaches the input handler through the emitted Java receiver, and leaves the app only when nothing wants it'
