# Android's text to speech service for a Surface app that can speak. PSC
# compiles this class with its own AndroidSpeechBridge into Pwsh.Speech.dll;
# setup.ps1 registers the static methods as the native half of the Java service.
#
# Android asks from several threads: the main thread, its binder threads and one
# synthesis thread. None of them has a runspace, so nothing here is PowerShell
# at run time. The generator is opened by Start-Speech.ps1 on a thread of its own.
class AndroidSpeechService {
    static [object] $Gate = [object]::new()
    static [AndroidSpeechService] $Current
    # Android has the service open. Working says that Start-Speech.ps1 runs.
    static [bool] $Alive
    static [bool] $Working
    static [bool] $Stopped
    static [long] $UsedAt

    # The voice named in the app, whichever it is when somebody speaks.
    static [string] $Preferred = 'chosen-in-the-app'
    # How long an unused generator stays open, and how long a request waits for one.
    static [int] $KeepMs = 600000
    static [int] $OpenMs = 30000

    [AndroidSpeechBridge] $Bridge
    [Action[string]] $Log
    # The app's half, bound by name to the Surface's static methods.
    [Func[string[]]] $SpeechVoices
    [Func[string]] $SpeechVoice
    [Func[string,string]] $SpeechLocale
    [Func[string]] $SpeechScript
    [Func[bool]] $SpeechReady
    [Func[bool]] $SpeechKeep
    [Func[string,string,int,int,int]] $SpeechBegin
    [Func[int,byte[],int]] $SpeechRead
    [Action[int]] $SpeechEnd

    # ---- The service's life. Begin says whether a worker has to be started.

    static [bool] Begin([AndroidSpeechService] $Next,[IntPtr] $Env) {
        $Next.Bridge.Open($Env)
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try {
            [AndroidSpeechService]::Current = $Next
            [AndroidSpeechService]::Alive = $true
            [AndroidSpeechService]::UsedAt = [Environment]::TickCount64
            if ([AndroidSpeechService]::Working) { return $false }
            [AndroidSpeechService]::Working = $true
            return $true
        }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # After Android's last call to this service.
    static [void] Ended([IntPtr] $Env,[IntPtr] $Peer) {
        try {
            [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
            try {
                [AndroidSpeechService]::Alive = $false
                [AndroidSpeechService]::UsedAt = [Environment]::TickCount64
            }
            finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
            [AndroidSpeechService]::Current.Bridge.Close($Env)
        }
        catch { [AndroidSpeechService]::Report('end',$_.Exception) }
    }

    # Whether the generator should stay open.
    static [bool] Wanted() {
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try {
            if ([AndroidSpeechService]::Alive -or [AndroidSpeechService]::Current.SpeechKeep.Invoke()) { return $true }
            return [Environment]::TickCount64-[AndroidSpeechService]::UsedAt -lt [AndroidSpeechService]::KeepMs
        }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # The worker's last call. False when Android has come back meanwhile.
    static [bool] Leave() {
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try {
            if ([AndroidSpeechService]::Wanted()) { return $false }
            [AndroidSpeechService]::Working = $false
            return $true
        }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # The worker is gone, however it ended.
    static [void] Gone() {
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try { [AndroidSpeechService]::Working = $false }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # An error can quote what somebody wanted spoken, so only its kind is logged.
    static [void] Report([string] $Step,[Exception] $Problem) {
        try { [AndroidSpeechService]::Current.Log.Invoke([string]::Join(' ',[string[]]@('SPEECH',$Step,'failed:',$Problem.GetBaseException().GetType().FullName))) }
        catch { return }
    }

    # ---- Languages and voices. Android writes them eng-USA, some apps en-US.

    static [string] Long([string] $Code) {
        [string] $upper = $Code.ToUpperInvariant()
        if ($upper -ceq 'EN') { return 'ENG' }
        if ($upper -ceq 'US') { return 'USA' }
        if ($upper -ceq 'GB') { return 'GBR' }
        return $upper
    }

    # TextToSpeech's scale: 1 the language in that country, 0 the language, -2 neither.
    [int] Match([string] $Language,[string] $Country) {
        [string] $spoken = [AndroidSpeechService]::Long($Language)
        [string] $place = [AndroidSpeechService]::Long($Country)
        [int] $best = -2
        foreach ($voice in $this.SpeechVoices.Invoke()) {
            [string[]] $parts = $this.SpeechLocale.Invoke($voice).Split([char]'-')
            if ([AndroidSpeechService]::Long($parts[0]) -cne $spoken) { continue }
            $best = [Math]::Max($best,0)
            if ([AndroidSpeechService]::Long($parts[1]) -ceq $place) { $best = 1 }
        }
        return $best
    }

    static [int] Available([IntPtr] $Env,[IntPtr] $Peer,[IntPtr] $Language,[IntPtr] $Country,[IntPtr] $Variant) {
        try {
            [AndroidSpeechService] $service = [AndroidSpeechService]::Current
            return $service.Match($service.Bridge.ReadText($Env,$Language),$service.Bridge.ReadText($Env,$Country))
        }
        catch { [AndroidSpeechService]::Report('language',$_.Exception); return -2 }
    }

    static [IntPtr] Language([IntPtr] $Env,[IntPtr] $Peer) {
        try {
            [AndroidSpeechService] $service = [AndroidSpeechService]::Current
            [string[]] $parts = $service.SpeechLocale.Invoke($service.SpeechVoice.Invoke()).Split([char]'-')
            return $service.Bridge.TextArray($Env,[string[]]@([AndroidSpeechService]::Long($parts[0]).ToLowerInvariant(),[AndroidSpeechService]::Long($parts[1]),''))
        }
        catch { [AndroidSpeechService]::Report('language',$_.Exception); return [IntPtr]::Zero }
    }

    static [IntPtr] ListVoices([IntPtr] $Env,[IntPtr] $Peer) {
        try {
            [AndroidSpeechService] $service = [AndroidSpeechService]::Current
            [string[]] $ids = $service.SpeechVoices.Invoke()
            [string[]] $names = [string[]]::new($ids.Length+1)
            [string[]] $languages = [string[]]::new($names.Length)
            [string[]] $countries = [string[]]::new($names.Length)
            for ([int] $i=0;$i -lt $names.Length;$i++) {
                [string] $id = $service.SpeechVoice.Invoke()
                $names[$i] = [AndroidSpeechService]::Preferred
                if ($i -gt 0) { $id = $ids[$i-1]; $names[$i] = $id }
                [string[]] $parts = $service.SpeechLocale.Invoke($id).Split([char]'-')
                $languages[$i] = $parts[0]
                $countries[$i] = $parts[1]
            }
            # Voice.QUALITY_HIGH and Voice.LATENCY_LOW.
            return $service.Bridge.VoiceList($Env,$names,$languages,$countries,400,200)
        }
        catch { [AndroidSpeechService]::Report('voices',$_.Exception); return [IntPtr]::Zero }
    }

    static [int] Valid([IntPtr] $Env,[IntPtr] $Peer,[IntPtr] $Name) {
        try {
            [AndroidSpeechService] $service = [AndroidSpeechService]::Current
            [string] $wanted = $service.Bridge.ReadText($Env,$Name)
            if ($wanted -ceq [AndroidSpeechService]::Preferred) { return 0 }
            if ([Array]::IndexOf[string]($service.SpeechVoices.Invoke(),$wanted) -ge 0) { return 0 }
            return -1
        }
        catch { [AndroidSpeechService]::Report('voice',$_.Exception); return -1 }
    }

    # Android keeps this name for the asking app, so it stands for the choice and
    # not for the voice that is chosen now.
    static [IntPtr] Default([IntPtr] $Env,[IntPtr] $Peer,[IntPtr] $Language,[IntPtr] $Country,[IntPtr] $Variant) {
        try {
            [AndroidSpeechService] $service = [AndroidSpeechService]::Current
            if ($service.Match($service.Bridge.ReadText($Env,$Language),$service.Bridge.ReadText($Env,$Country)) -lt 0) { return [IntPtr]::Zero }
            return $service.Bridge.WriteText($Env,[AndroidSpeechService]::Preferred)
        }
        catch { [AndroidSpeechService]::Report('default voice',$_.Exception); return [IntPtr]::Zero }
    }

    # ---- Speech.

    static [void] SetStopped([bool] $Value) {
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try {
            [AndroidSpeechService]::Stopped = $Value
            [AndroidSpeechService]::UsedAt = [Environment]::TickCount64
            [Threading.Monitor]::PulseAll([AndroidSpeechService]::Gate)
        }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # Waits a moment, unless the request has been stopped.
    static [bool] IsStopped([int] $WaitMs) {
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try {
            if (![AndroidSpeechService]::Stopped -and $WaitMs -gt 0) { [void][Threading.Monitor]::Wait([AndroidSpeechService]::Gate,$WaitMs) }
            return [AndroidSpeechService]::Stopped
        }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    # From another thread than the one that speaks.
    static [void] Stop([IntPtr] $Env,[IntPtr] $Peer) {
        try { [AndroidSpeechService]::SetStopped($true) }
        catch { [AndroidSpeechService]::Report('stop',$_.Exception) }
    }

    # Returns when the sound has been handed over. Android calls it once at a time.
    static [void] Synthesize([IntPtr] $Env,[IntPtr] $Peer,[IntPtr] $Request,[IntPtr] $Callback) {
        [AndroidSpeechService] $service = [AndroidSpeechService]::Current
        try {
            [AndroidSpeechService]::SetStopped($false)
            $service.Speak($Env,$Request,$Callback)
        }
        catch {
            [AndroidSpeechService]::Report('synthesis',$_.Exception)
            try { $service.Bridge.Fail($Env,$Callback,-3) }
            catch { [AndroidSpeechService]::Report('error report',$_.Exception) }
        }
        [Threading.Monitor]::Enter([AndroidSpeechService]::Gate)
        try { [AndroidSpeechService]::UsedAt = [Environment]::TickCount64 }
        finally { [Threading.Monitor]::Exit([AndroidSpeechService]::Gate) }
    }

    [void] Speak([IntPtr] $Env,[IntPtr] $Request,[IntPtr] $Callback) {
        [AndroidSpeechBridge] $android = $this.Bridge
        [string] $text = $android.RequestText($Env,$Request)
        [string] $voice = $android.RequestVoice($Env,$Request)
        [int] $rate = $android.RequestRate($Env,$Request)
        [int] $pitch = $android.RequestPitch($Env,$Request)
        if ($voice.Length -eq 0 -or $voice -ceq [AndroidSpeechService]::Preferred) { $voice = $this.SpeechVoice.Invoke() }
        # A stop that came before this request was cleared is answered here.
        if ($android.StartPcm16($Env,$Callback,24000,1) -ne 0) { return }
        [bool] $words = $false
        foreach ($letter in $text.ToCharArray()) { if ([char]::IsLetterOrDigit($letter)) { $words = $true; break } }
        # A screen reader sends single marks too. They have no sound.
        if (!$words) { [void]$android.Done($Env,$Callback); return }

        [long] $from = [Environment]::TickCount64
        [int] $id = $this.SpeechBegin.Invoke($text,$voice,$rate,$pitch)
        while ($id -eq 0) {
            if ([AndroidSpeechService]::IsStopped(50)) { return }
            if ([Environment]::TickCount64-$from -gt [AndroidSpeechService]::OpenMs) {
                $this.Log.Invoke('SPEECH gave up waiting for the generator')
                $android.Fail($Env,$Callback,-9)
                return
            }
            $id = $this.SpeechBegin.Invoke($text,$voice,$rate,$pitch)
        }
        try {
            [byte[]] $bytes = [byte[]]::new([Math]::Clamp($android.BufferSize($Env,$Callback),512,65536) -band -2)
            $from = [Environment]::TickCount64
            while ($true) {
                if ([AndroidSpeechService]::IsStopped(0)) { return }
                [int] $count = $this.SpeechRead.Invoke($id,$bytes)
                if ($count -gt 0) {
                    if ($android.Audio($Env,$Callback,$bytes,$count) -ne 0) { return }
                    $from = [Environment]::TickCount64
                }
                elseif ($count -eq -1) { [void]$android.Done($Env,$Callback); return }
                elseif ($count -lt 0 -or [Environment]::TickCount64-$from -gt [AndroidSpeechService]::OpenMs) {
                    if (![AndroidSpeechService]::IsStopped(0)) { $android.Fail($Env,$Callback,-3) }
                    return
                }
            }
        }
        # Nothing to end once all of it was read.
        finally { $this.SpeechEnd.Invoke($id) }
    }
}
