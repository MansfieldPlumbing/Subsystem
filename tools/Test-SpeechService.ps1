#requires -Version 7.7
# Runs the text to speech service in a real Java runtime, with stand-ins for
# Android's classes and for the generator: the emitted StartSpeech and its native
# methods, the compiled service, Start-Speech.ps1 and the Kokoroku Surface. No
# activity takes part. Linux with a JDK; PSC needs the AndroidSpeech faculties.
param([Parameter(Mandatory)][string] $PscPath,[string] $JavaHome=$env:JAVA_HOME)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest   # as setup.ps1
$PscPath=(Resolve-Path $PscPath).ProviderPath
if (!$JavaHome) { $JavaHome=Split-Path (Split-Path ([IO.File]::ResolveLinkTarget((Get-Command javac).Source,$true).FullName)) }
$script:RepositoryRoot=Split-Path $PSScriptRoot -Parent
$script:LibDirectory=Join-Path $script:RepositoryRoot lib
$script:PackageName='dev.mansfieldplumbing.pwsh.codextest'; $script:ActivityClassName='MainActivity'; $script:BuildContext=@{}
$script:PersistedMethods=[Collections.Generic.List[object]]::new()
$tree=[Management.Automation.Language.Parser]::ParseFile("$script:RepositoryRoot/setup.ps1",[ref]$null,[ref]$null)
foreach ($node in $tree.EndBlock.Statements) {
    if ($node -is [Management.Automation.Language.FunctionDefinitionAst] -or
        ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -in '$script:Targets','$script:LibRootManifestPath','$script:LibRootManifestSha256','$script:SpeechServiceClass','$script:SpeechReceivers')) { . ([scriptblock]::Create($node.Extent.Text)) }
}
Initialize-ExpressionKit
$script:LibSourceManifest=$script:LibRestoreDirectory=$null
$script:PscApi=$null; $script:PscDocument=$null; $script:PscFaculties=$null
$script:Target=$script:Targets.arm64
$script:JniFunctionTable=Get-JniFunctionTable
$folder=[IO.Directory]::CreateTempSubdirectory('speech-service-')
$script:ApprovedWriteRoots=[Collections.Generic.List[string]]::new(); $script:ApprovedWriteRoots.Add($folder.FullName); $script:WrittenFiles=[Collections.Generic.List[object]]::new()

$tts='public abstract class TextToSpeechService { protected abstract int onIsLanguageAvailable(String l,String c,String v); protected abstract String[] onGetLanguage(); protected abstract int onLoadLanguage(String l,String c,String v);
    protected abstract void onStop(); protected abstract void onSynthesizeText(SynthesisRequest r,SynthesisCallback c); public abstract java.util.List<Voice> onGetVoices();
    public abstract int onIsValidVoiceName(String n); public abstract int onLoadVoice(String n); public abstract String onGetDefaultVoiceNameFor(String l,String c,String v);
    public String ask(String l,String c) { return onIsLanguageAvailable(l,c,"")+" "+onLoadLanguage(l,c,"")+" "+onGetDefaultVoiceNameFor(l,c,""); }
    public String voices() { return onGetVoices()+" "+String.join("-",onGetLanguage()); }
    public String valid(String n) { return onIsValidVoiceName(n)+" "+onLoadVoice(n); }
    // As Android does it: one thread speaks, and stop comes from another.
    public String speak(String text,String voice,int rate,int pitch,int stopAfterMs,int full) throws Exception {
        Sink sink=new Sink(full); Thread one=new Thread(() -> onSynthesizeText(new SynthesisRequest(text,voice,rate,pitch),sink)); long from=System.nanoTime(); one.start();
        if (stopAfterMs>=0) { Thread.sleep(stopAfterMs); sink.stopped=true; onStop(); from=System.nanoTime(); }
        one.join(60000); return (one.isAlive() ? "stuck " : "")+sink.log+sink.count+" bytes, sum "+sink.sum+(stopAfterMs>=0 ? ((System.nanoTime()-from)/1000000<250 ? ", at once" : ", late") : ""); } }'
$sources=[ordered]@{
    'android/speech/tts/Voice'='public class Voice { final String s; public Voice(String n,java.util.Locale l,int q,int d,boolean net,java.util.Set<String> f) { s=n+" "+l.toLanguageTag()+(net ? " network" : ""); } public String toString() { return s; } }'
    'android/speech/tts/SynthesisRequest'='public final class SynthesisRequest { final String t,v; final int r,p; public SynthesisRequest(String t,String v,int r,int p) { this.t=t; this.v=v; this.r=r; this.p=p; }
        public CharSequence getCharSequenceText() { return t; } public String getVoiceName() { return v; } public int getSpeechRate() { return r; } public int getPitch() { return p; } }'
    'android/speech/tts/SynthesisCallback'='public interface SynthesisCallback { int getMaxBufferSize(); int start(int r,int f,int c); int audioAvailable(byte[] b,int o,int l); int done(); void error(); void error(int c); boolean hasStarted(); boolean hasFinished(); }'
    # Slow after "full" bytes, as Android is once it has enough to play.
    'android/speech/tts/Sink'='class Sink implements SynthesisCallback { String log=""; volatile boolean stopped; long sum; int count; final int full; Sink(int full) { this.full=full; }
        public int getMaxBufferSize() { return 8192; } public int start(int r,int f,int c) { log+="start "+r+" "+f+" "+c+", "; return stopped ? -2 : 0; }
        public int audioAvailable(byte[] b,int o,int l) { if (l<1||l>8192) throw new IllegalArgumentException(); if (stopped) return -2; for (int i=0;i<l;i++) sum+=b[o+i]&255; count+=l; if (count>full) try { Thread.sleep(20); } catch (InterruptedException e) { } return 0; }
        public int done() { log+="done, "; return 0; } public void error() { error(-3); } public void error(int c) { log+="error "+c+", "; } public boolean hasStarted() { return true; } public boolean hasFinished() { return false; } }'
    'android/speech/tts/TextToSpeechService'=$tts
    'peer/SpeechService'='public class SpeechService extends android.speech.tts.TextToSpeechService { public native int onIsLanguageAvailable(String l,String c,String v); public native int onLoadLanguage(String l,String c,String v); public native String[] onGetLanguage();
        public native java.util.List<android.speech.tts.Voice> onGetVoices(); public native int onIsValidVoiceName(String n); public native int onLoadVoice(String n); public native String onGetDefaultVoiceNameFor(String l,String c,String v);
        public native void onSynthesizeText(android.speech.tts.SynthesisRequest r,android.speech.tts.SynthesisCallback c); public native void onStop(); public native void end(); }'
}
$files=foreach ($name in $sources.Keys) {
    $file=Join-Path $folder.FullName "$name.java"; [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file,"package $([IO.Path]::GetDirectoryName($name).Replace('/','.'));`n$($sources[$name])"); $file
}
$said=& "$JavaHome/bin/javac" -d "$folder/out" @files 2>&1
if ($LASTEXITCODE) { throw "The stand-in classes did not compile: $said" }

# The app, the service and the managed entry as the APK gets them.
$surface=New-PscSurfaceImage $PscPath $folder.FullName "$script:RepositoryRoot/scripts/graphics/Kokoroku.ps1"
$speech=New-PscSpeechImage $PscPath $folder.FullName
$assembly=[Reflection.Emit.PersistedAssemblyBuilder]::new([Reflection.AssemblyName]::new('SpeechHost'),[object].Assembly)
$module=$assembly.DefineDynamicModule('SpeechHost.dll')
$owner=$module.DefineType('SpeechHost.NativeHost',[Reflection.TypeAttributes]'Public,Abstract,Sealed')
$op=[Reflection.Emit.OpCodes]; $static=[Reflection.MethodAttributes]'Public,Static,HideBySig'; $I=[IntPtr]
function Add-StandIn([string] $Name,[type] $Return,[type[]] $Types,[scriptblock] $Body) { $method=$owner.DefineMethod($Name,$static,$Return,$Types); $il=$method.GetILGenerator(); & $Body; $il.Emit($op::Ret); $method }
$lines=$owner.DefineField('Lines',[Collections.Concurrent.ConcurrentQueue[string]],[Reflection.FieldAttributes]'Public,Static')
$log=Add-StandIn Log ([int]) @([int],[string],[string]) { $il.Emit($op::Ldsfld,$lines); $il.Emit($op::Ldarg_2); $il.Emit($op::Callvirt,$lines.FieldType.GetMethod('Enqueue')); $il.Emit($op::Ldc_I4_0) }
# What Run does for the console, without the activity: a runspace and the script.
$run=Add-StandIn RunScript ([int]) @($I,[object],[string]) {
    $il.Emit($op::Call,[powershell].GetMethod('Create',[type[]]@()))
    $il.Emit($op::Ldstr,'PWSH_APP_SCRIPTS'); $il.Emit($op::Call,[Environment].GetMethod('GetEnvironmentVariable',[type[]]@([string])))
    $il.Emit($op::Ldarg_2); $il.Emit($op::Call,[IO.Path].GetMethod('Combine',[type[]]@([string],[string])))
    $il.Emit($op::Callvirt,[powershell].GetMethod('AddCommand',[type[]]@([string])))
    $il.Emit($op::Callvirt,@([powershell].GetMethods() | Where-Object { $_.Name -ceq 'Invoke' -and !$_.IsGenericMethod -and !$_.GetParameters().Count })[0]); $il.Emit($op::Pop); $il.Emit($op::Ldc_I4_0) }
$prepare=Add-StandIn Prepare ([void]) @() { }
$fromJava=Add-StandIn FromJava ($I) @($I,$I) { $il.Emit($op::Ldarg_1) }
Add-SpeechEntry $module $owner $speech.Assembly.GetType('AndroidSpeechService',$true) $surface.Assembly.GetType('Surface',$true) $run $prepare $log $fromJava 64
[void]$owner.CreateType()
$stream=[IO.MemoryStream]::new(); $assembly.Save($stream)
$context=[Runtime.Loader.AssemblyLoadContext]::Default
$app=$context.LoadFromStream([IO.MemoryStream]::new($surface.Bytes)); $service=$context.LoadFromStream([IO.MemoryStream]::new($speech.Bytes)).GetType('AndroidSpeechService',$true)
$null=$stream.Seek(0,'Begin'); $native=$context.LoadFromStream($stream).GetType('SpeechHost.NativeHost',$true)
$native::Lines=[Collections.Concurrent.ConcurrentQueue[string]]::new()

# The generator: one second of a ramp for each word, and slow to open.
$scripts=[IO.Directory]::CreateDirectory("$folder/files/scripts").FullName
$env:PWSH_USER_SCRIPTS=$scripts; $env:PWSH_APP_SCRIPTS="$script:RepositoryRoot/scripts/speech"
$generator=@'
param([scriptblock] $Until={ $false })
$link=[Reflection.Assembly]::Load('Pwsh.Surface').GetType('KokorokuLink',$true)::Current
if (!$link.Claim()) { throw 'taken' }
try {
    Start-Sleep -Milliseconds 700
    $link.SetVoices([string[]]@('af_heart','bf_emma'),[string[]]@('Heart','Emma')); $link.Attach('Stand-in')
    try {
        while (!(& $Until)) {
            $request=$link.Take(20); if (!$request) { continue }
            if ($request.Text -ceq 'fail now') { $link.Fail($request.Id,'cannot say fail now'); continue }
            if ($request.Text -ceq 'break now') { throw 'broken by break now' }
            $words=$request.Text.Split(' ').Length; if ($request.Voice -ceq 'bf_emma') { $words*=2 }
            $samples=[float[]]::new(24000); for ($i=0;$i -lt 24000;$i++) { $samples[$i]=[float](($i%1000)/2000.0) }
            for ($word=0;$word -lt $words;$word++) { $sent=0; while ($sent -ge 0 -and $sent -lt 24000) { $took=$link.Offer($request.Id,$samples,$sent,24000-$sent,100); $sent=if ($took -lt 0) { -1 } else { $sent+$took } }; if ($sent -lt 0) { break } }
            $link.Finish($request.Id)
        }
    }
    finally { $link.Detach() }
}
finally { $link.Release() }
'@

# Java. The functions are AndroidCanvas's; the module as a whole needs Android.
$Interop=[Runtime.InteropServices.Marshal]; $script:DelegateTypes=@{}; $script:PscJni=$null; $script:PscJniArguments=$false
$script:Emit=[Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly([Reflection.AssemblyName]::new('SpeechCalls'),'Run').DefineDynamicModule('Calls')
$canvas=[Management.Automation.Language.Parser]::ParseFile("$script:RepositoryRoot/modules/AndroidCanvas.psm1",[ref]$null,[ref]$null)
$wanted='Get-NativeDelegateType','New-NativeFunction','Get-JniFunction','Assert-NoJavaException','Invoke-WithUtf8','Get-JavaClass','Get-JavaMethod','New-JavaString','Remove-JavaLocalRef','Invoke-JavaCall','ConvertFrom-JavaString'
foreach ($node in $canvas.EndBlock.Statements) {
    if (($node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $wanted) -or
        ($node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -ceq '$script:JniSlot')) { . ([scriptblock]::Create($node.Extent.Text)) }
}
$library=[Runtime.InteropServices.NativeLibrary]::Load("$JavaHome/lib/server/libjvm.so")
$choices="-Djava.class.path=$folder/out",'-Xrs','-Xcheck:jni'; $options=$Interop::AllocHGlobal(16*$choices.Length)
for ($n=0;$n -lt $choices.Length;$n++) { $Interop::WriteIntPtr($options,16*$n,$Interop::StringToCoTaskMemUTF8($choices[$n])); $Interop::WriteInt64($options,16*$n+8,0) }
$settings=$Interop::AllocHGlobal(24); $Interop::WriteInt32($settings,0,0x10008); $Interop::WriteInt32($settings,4,$choices.Length); $Interop::WriteIntPtr($settings,8,$options); $Interop::WriteInt64($settings,16,0)
$slots=$Interop::AllocHGlobal(16)
$create=New-NativeFunction ([Runtime.InteropServices.NativeLibrary]::GetExport($library,'JNI_CreateJavaVM')) ([int]) @($I,$I,$I)
if ($create.Invoke($slots,[IntPtr]::Add($slots,8),$settings) -ne 0) { throw 'Java did not start' }
$script:JniEnv=$Interop::ReadIntPtr($slots,8); $script:Jni=@{}
foreach ($entry in @('ExceptionCheck',[byte]),@('ExceptionDescribe',[void]),@('ExceptionClear',[void]),@('FindClass',$I,$I),@('NewGlobalRef',$I,$I),@('DeleteLocalRef',[void],$I),
    @('GetMethodID',$I,$I,$I,$I),@('NewString',$I,$I,[int]),@('NewObjectA',$I,$I,$I,$I),@('CallObjectMethodA',$I,$I,$I,$I),@('CallVoidMethodA',[void],$I,$I,$I),
    @('GetStringLength',[int],$I),@('GetStringChars',$I,$I,$I),@('ReleaseStringChars',[void],$I,$I)) {
    $script:Jni[$entry[0]]=Get-JniFunction $entry[0] $entry[1] ([type[]]@($entry | Select-Object -Skip 2))
}
$class=Get-JavaClass 'peer/SpeechService'
function New-Service {
    $peer=$script:Jni.NewGlobalRef.Invoke($script:JniEnv,(Invoke-JavaCall $script:Jni.NewObjectA $class (Get-JavaMethod $class '<init>' '()V')))
    if ($native::StartSpeech($script:JniEnv,$peer,$peer) -ne 0x50575348) { throw "The service did not start: $($native::Lines -join '; ')" }
    $peer
}
function Ask([string] $Name,[object[]] $Values=@()) {
    $text='Ljava/lang/String;'; $kinds=-join @($Values | ForEach-Object { if ($_ -is [string]) { $text } else { 'I' } })
    $arguments=@($Values | ForEach-Object { if ($_ -is [string]) { New-JavaString $_ } else { $_ } })
    ConvertFrom-JavaString (Invoke-JavaCall $script:Jni.CallObjectMethodA $script:peer (Get-JavaMethod $class $Name "($kinds)$text") $arguments)
}
function Assert-Is([string] $Got,[string] $Wanted,[string] $What) { if ($Got -cne $Wanted) { throw "${What}: '$Got', not '$Wanted'. Log: $($native::Lines -join '; ')" } }
function Wait-For([scriptblock] $What,[string] $Name) { $clock=[Diagnostics.Stopwatch]::StartNew(); while (!(& $What)) { if ($clock.ElapsedMilliseconds -gt 10000) { throw "$Name did not happen. Log: $($native::Lines -join '; ')" }; Start-Sleep -Milliseconds 20 } }
$link=$app.GetType('KokorokuLink',$true)::Current
# 24000 samples of the ramp, as bytes.
$sum=0L; for ($n=0;$n -lt 1000;$n++) { $level=[int][Math]::Round([double][float]($n/2000.0)*32767); $sum+=($level -band 255)+($level -shr 8) }; $sum*=24
$never=-1
function Get-Expected([int] $Seconds) { "start 24000 2 1, done, $(48000*$Seconds) bytes, sum $($sum*$Seconds)" }

# Android's first questions come at once, long before a generator is open.
$script:peer=New-Service
Assert-Is (Ask ask 'eng','USA') '1 1 chosen-in-the-app' 'English'
Assert-Is (Ask ask 'en','GB') '0 0 chosen-in-the-app' 'English without a British voice'
Assert-Is (Ask ask 'deu','DEU') '-2 -2 null' 'German'
Assert-Is (Ask voices) '[chosen-in-the-app en-US, af_heart en-US] eng-USA-' 'The voices'
"PASS the service starts without an activity and answers before the generator is open"

# No generator files: one line in the log, and a request waits and is told.
Wait-For { @($native::Lines) -cmatch 'did not open' } 'The missing generator'
$service::OpenMs=300; Assert-Is (Ask speak 'one two','chosen-in-the-app',100,100,$never,1000000) 'start 24000 2 1, error -9, 0 bytes, sum 0' 'A request without a generator'
$service::OpenMs=30000
[IO.File]::WriteAllText("$scripts/Start-KokorokuLive.ps1",$generator)
Assert-Is (Ask speak 'one two','chosen-in-the-app',100,100,$never,1000000) (Get-Expected 2) 'The first request'
if (@(@($native::Lines) -cmatch 'did not open').Count -ne 1) { throw "The same problem was logged more than once: $($native::Lines -join '; ')" }
"PASS a request waits for the generator and gets every sample; without one it fails with 'not installed yet'"

Assert-Is (Ask voices) '[chosen-in-the-app en-US, af_heart en-US, bf_emma en-GB] eng-USA-' 'The generator''s voices'
Assert-Is "$(Ask ask 'eng','GBR'), $(Ask valid 'bf_emma'), $(Ask valid 'nobody')" '1 1 chosen-in-the-app, 0 0, -1 -1' 'A British voice'
Assert-Is (Ask speak 'one','bf_emma',100,100,$never,1000000) (Get-Expected 2) 'A voice the other app named'
$link.Choose(1); Assert-Is (Ask speak 'one','chosen-in-the-app',100,100,$never,1000000) (Get-Expected 2) 'The voice chosen in the app'
Assert-Is (Ask voices) '[chosen-in-the-app en-GB, af_heart en-US, bf_emma en-GB] eng-GBR-' 'The choice in the list'
$link.Choose(0)
$half=Ask speak 'one two','af_heart',200,100,$never,1000000; if ($half -cnotmatch '^start 24000 2 1, done, 48000 bytes') { throw "Twice as fast was $half" }
Assert-Is (Ask speak ' ... ','af_heart',100,100,$never,1000000) 'start 24000 2 1, done, 0 bytes, sum 0' 'A text without words'
"PASS voices, the choice made in the app, and speed reach the generator"

$cut=Ask speak 'one two three four five six seven eight nine ten','af_heart',100,100,300,50000
if ($cut -cnotmatch '^start 24000 2 1, (\d+) bytes, sum \d+, at once$' -or [int]$Matches[1] -ge 480000 -or [int]$Matches[1] -lt 8192) { throw "Stop gave $cut" }
Assert-Is (Ask speak 'one','af_heart',100,100,$never,1000000) (Get-Expected 1) 'The request after a stop'
Assert-Is (Ask speak 'fail now','af_heart',100,100,$never,1000000) 'start 24000 2 1, error -3, 0 bytes, sum 0' 'A failed request'
Assert-Is (Ask speak 'break now','af_heart',100,100,$never,1000000) 'start 24000 2 1, error -3, 0 bytes, sum 0' 'A generator that broke'
Assert-Is (Ask speak 'one','af_heart',100,100,$never,1000000) (Get-Expected 1) 'The request after a generator broke'
if (@($native::Lines) -cmatch 'break now|fail now|cannot say') { throw "The log repeats what was spoken: $($native::Lines -join '; ')" }
"PASS stop takes effect at once, a broken generator is opened again, and the log holds none of the text"

# Android closes and opens the service as apps come and go. One generator stays.
function Close-Service { $null=Invoke-JavaCall $script:Jni.CallVoidMethodA $script:peer (Get-JavaMethod $class 'end' '()V') }
$opened=@($native::Lines).Count
Close-Service; Start-Sleep -Milliseconds 100; if (!$link.Generator) { throw 'The generator was closed at once' }
$script:peer=New-Service; Assert-Is (Ask speak 'one','af_heart',100,100,$never,1000000) (Get-Expected 1) 'A second service'
Close-Service; $service::KeepMs=200; Wait-For { !$service::Working } 'Closing an unused generator'
if ($link.Generator -or $link.Claimed) { throw 'The unused generator stayed open' }
$script:peer=New-Service; Assert-Is (Ask speak 'one','af_heart',100,100,$never,1000000) (Get-Expected 1) 'A service after the generator was closed'
$link.Opened=$true; Close-Service; Start-Sleep -Milliseconds 600; if (!$link.Generator) { throw 'The generator was taken from the app' }
if (@(@($native::Lines) -cmatch 'failed').Count) { throw "Failures were logged: $($native::Lines -join '; ')" }
"PASS the generator outlives a closed service, closes when unused, and stays while the app is open"
$folder.Delete($true)
[Environment]::Exit(0)
