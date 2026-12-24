# DRAFT: checked on a PC against a stand-in for the DSP library. Not yet run on
# a phone.
# Opens Kokoroku's live generator inside this app and connects it to the
# Kokoroku Surface. Run it in its own PowerShell tab. It keeps that tab until
# stopped, and closes everything it opened.
# The steps follow src/runspace/KokoroGeneratorTailProbe.ps1 in the Kokoroku
# repository, and $Root has the layout tools/Invoke-GeneratorTailProbe.ps1 -Live
# makes on the phone:
#   Native.Binding.psm1
#   dsp/libkokoro_generator_tail_skel.so
#   generator-tail/ live-ring.clixml, KokoroLiveInput.dll, Kokoro.LiveSession.ps1,
#                   weights.bin, tables.bin, scales.bin
#   generator-tail/system/ Kokoroku.ps1, Kokoroku.dll
param([string] $Root,[string] $Composition='Preferred',[ValidateRange(1,8)][int] $Workers=3,
    [string] $Name='Live generator',$Link,
    [Collections.IDictionary] $Voices,
    [scriptblock] $Until={ $false })
$ErrorActionPreference = 'Stop'
if (!$Root) {
    if (!$env:PWSH_USER_SCRIPTS) { throw 'Give -Root, the folder with the generator files.' }
    $Root = [IO.Path]::Combine([IO.Path]::GetDirectoryName($env:PWSH_USER_SCRIPTS.TrimEnd('/')),'kokoro')
}
$dir = [IO.Path]::Combine($Root,'generator-tail')
$library = 'libkokoro_generator_tail_skel.so'
$paths = @{
    Binding=[IO.Path]::Combine($Root,'Native.Binding.psm1'); Library=[IO.Path]::Combine($Root,'dsp',$library)
    System=[IO.Path]::Combine($dir,'system','Kokoroku.ps1'); Assembly=[IO.Path]::Combine($dir,'system','Kokoroku.dll')
    Ring=[IO.Path]::Combine($dir,'live-ring.clixml'); Input=[IO.Path]::Combine($dir,'KokoroLiveInput.dll'); Session=[IO.Path]::Combine($dir,'Kokoro.LiveSession.ps1')
    Weights=[IO.Path]::Combine($dir,'weights.bin'); Tables=[IO.Path]::Combine($dir,'tables.bin'); Scales=[IO.Path]::Combine($dir,'scales.bin')
}
$missing = @($paths.Values | Where-Object { ![IO.File]::Exists($_) } | Sort-Object)
if ($missing.Count) { throw "Missing generator files:`n$($missing -join "`n")" }
if (!$Link) { $Link = [Reflection.Assembly]::Load('Pwsh.Surface').GetType('KokorokuLink',$true)::Current }
if (!$Link.Claim()) { throw "The app is already connected to '$($Link.Generator)', or opening it." }
try {

. $paths.Session
. $paths.System
. ([IO.Path]::Combine($PSScriptRoot,'KokorokuLive.ps1'))

$marshal = [Runtime.InteropServices.Marshal]
$loader = [Runtime.InteropServices.NativeLibrary]
$abi = [Management.Automation.Language.Parser]::ParseFile($paths.Binding,[ref] $null,[ref] $null).GetScriptBlock().InvokeReturnAsIs()

# The DSP looks for the library along this path. FastRPC reads it with getenv,
# which does not see changes made through .NET alone.
$search = "$([IO.Path]::Combine($Root,'dsp'));/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp"
$libc = $loader::Load('libc.so')
$value = $marshal::StringToCoTaskMemUTF8($search)
try {
    $setenv = & $abi.BindExport $libc 'setenv' ([int]) ([Type[]]@([IntPtr],[IntPtr],[int]))
    foreach ($variable in 'ADSP_LIBRARY_PATH','DSP_LIBRARY_PATH') {
        [Environment]::SetEnvironmentVariable($variable,$search)
        $key = $marshal::StringToCoTaskMemUTF8($variable)
        try { if ($setenv.Invoke($key,$value,1) -ne 0) { throw "Setting $variable failed." } }
        finally { $marshal::FreeCoTaskMem($key) }
    }
}
finally { $marshal::FreeCoTaskMem($value); $loader::Free($libc) }

# Left loaded on purpose: the app lives on, and FastRPC may have threads of its own.
$native = $loader::Load('libcdsprpc.so')
$control = & $abi.BindExport $native 'remote_session_control' ([int]) ([Type[]]@([uint32],[IntPtr],[uint32]))
$open = & $abi.BindExport $native 'remote_handle64_open' ([int]) ([Type[]]@([IntPtr],([uint64]).MakeByRefType()))
$invoke = & $abi.BindExport $native 'remote_handle64_invoke' ([int]) ([Type[]]@([uint64],[uint32],[IntPtr]))
$close = & $abi.BindExport $native 'remote_handle64_close' ([int]) ([Type[]]@([uint64]))

$payloads = [Collections.Generic.List[object]]::new()
$opened = $false; $live = $null
try {
    # DSPRPC_CONTROL_UNSIGNED_MODULE (2) for the compute DSP (3).
    $config = $marshal::AllocHGlobal(8)
    try {
        $marshal::WriteInt32($config,0,3); $marshal::WriteInt32($config,4,1)
        $rc = $control.Invoke([uint32]2,$config,[uint32]8)
        if ($rc -ne 0) { throw "The phone refused an unsigned DSP session ($rc)." }
    }
    finally { $marshal::FreeHGlobal($config) }
    $uri = $marshal::StringToCoTaskMemUTF8("file:///${library}?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    try {
        $arguments = [object[]]@($uri,[uint64]0)
        $rc = [int]$open.DynamicInvoke($arguments)
        if ($rc -ne 0) { throw "The DSP refused the generator library ($rc)." }
        $handle = [uint64]$arguments[1]; $opened = $true
    }
    finally { $marshal::FreeCoTaskMem($uri) }

    # The front end workers get the cmdlets a console tab has, by type. The app
    # has no module files to load them from.
    $state = [initialsessionstate]::CreateDefault2()
    $state.Variables.Add([Management.Automation.Runspaces.SessionStateVariableEntry]::new('PSModuleAutoLoadingPreference','None',$null))
    foreach ($module in 'Management','Utility') {
        foreach ($type in [Reflection.Assembly]::Load("Microsoft.PowerShell.Commands.$module").GetExportedTypes()) {
            $cmdlet = $type.GetCustomAttributes([Management.Automation.CmdletAttribute],$false)
            if ($cmdlet.Count) { $state.Commands.Add([Management.Automation.Runspaces.SessionStateCmdletEntry]::new("$($cmdlet[0].VerbName)-$($cmdlet[0].NounName)",$type,$null)) }
        }
    }

    $scales = [double[]]::new(512)
    [Buffer]::BlockCopy([IO.File]::ReadAllBytes($paths.Scales),0,$scales,0,4096)
    $live = Open-KokoroLive @{
        Abi=$abi; Native=$native; Invoke=$invoke; Handle=$handle; Payloads=$payloads
        Weights=[IO.File]::ReadAllBytes($paths.Weights); Tables=[IO.File]::ReadAllBytes($paths.Tables); Scales=$scales
        Ring=[Management.Automation.PSSerializer]::Deserialize([IO.File]::ReadAllText($paths.Ring))
        InputType=[Reflection.Assembly]::LoadFile($paths.Input).GetType('KokoroLiveInput',$true)
        System=$paths.System; Composition=$Composition; Workers=$Workers; State=$state
    }
    # The voices this front end says it can speak. Before it had a list, Heart.
    if (!$Voices) {
        $Voices = [ordered]@{}
        if ($live.Kokoroku.PSObject.Methods['Choices']) { foreach ($choice in $live.Kokoroku.Choices()) { $Voices[$choice.Name] = $choice.Label } }
        if (!$Voices.Count) { $Voices['af_heart'] = 'Heart' }
    }
    # Which build this is, for copied results.
    $versions = foreach ($part in 'Library','Weights','System','Session') { "$($part.ToLowerInvariant()) $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($paths[$part]))).Substring(0,12))" }
    $about = "Generator files (SHA-256): $($versions -join ', ')`nFront end: $Composition, $Workers workers"
    Connect-KokorokuLive -Link $Link -Live $live -Name $Name -Until $Until -About $about -Voices $Voices
}
finally {
    $ended = $true
    if ($live) {
        try { Close-KokoroLive $live } catch { Write-Warning "Closing the live session: $($_.Exception.Message)" }
        # Set while a generator call has not returned.
        $ended = !$live.Call
    }
    if (!$ended) { Write-Warning 'The generator call did not return. Its memory stays allocated until the app is closed.' }
    else {
        foreach ($payload in $payloads) {
            $rc = $payload.Unmap.Invoke(3,[uint64]$payload.RemoteAddress,[UIntPtr]::new([uint64]$payload.MappedBytes))
            if ($rc -eq 0) { $payload.Free.Invoke($payload.Pointer) } else { Write-Warning "Shared memory was not unmapped ($rc) and stays allocated until the app is closed." }
        }
        if ($opened) { [void]$close.Invoke($handle) }
    }
}
}
finally { $Link.Release() }
