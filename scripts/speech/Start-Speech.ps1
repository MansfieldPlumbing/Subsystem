# Keeps the app's generator open while Android uses this app to speak. The host
# runs this in a runspace of its own, without an activity, so there is no screen
# and no console: what goes wrong is written to Android's log.
$ErrorActionPreference = 'Stop'
$service = [Reflection.Assembly]::Load('Pwsh.Speech').GetType('AndroidSpeechService',$true)
# The generator's script asks this only once it is open. A closure, because that
# script has variables of its own.
$seen = @{ Open=$false }
$until = { $seen.Open = $true; !$service::Wanted() }.GetNewClosure()
$said = ''; $pause = 1
while ($true) {
    if (!$service::Wanted()) { if ($service::Leave()) { return }; continue }
    # The app may have opened it from its own tab. This takes over once that ends.
    if ($service::Current.SpeechReady.Invoke()) { [Threading.Thread]::Sleep(500); continue }
    $problem = ''; $seen.Open = $false
    try {
        $script = [IO.Path]::Combine($env:PWSH_USER_SCRIPTS,$service::Current.SpeechScript.Invoke())
        if (![IO.File]::Exists($script)) { throw "$script is not there yet" }
        & $script -Until $until
        $said = ''; $pause = 1
    }
    catch {
        # From then on an error can quote what somebody wanted spoken.
        $problem = if ($seen.Open) { $_.Exception.GetType().FullName } else { $_.Exception.Message }
        $problem = "$problem at $([IO.Path]::GetFileName($_.InvocationInfo.ScriptName)):$($_.InvocationInfo.ScriptLineNumber)"
    }
    if (!$problem) { continue }
    if ($problem -cne $said) { $service::Current.Log.Invoke("SPEECH the generator did not open: $problem"); $said = $problem }
    [Threading.Thread]::Sleep(1000*$pause)
    $pause = [Math]::Min(30,2*$pause)
}
