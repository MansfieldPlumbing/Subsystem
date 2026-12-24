# Kokoroku speech demo for the Subsystem Surface host.
#
# The generator is not in this file. It attaches through KokorokuLink.Current
# from any thread of the same process and hands over 24 kHz mono samples in
# pieces of any size. Nothing here knows about sentences or a fixed length:
# a request starts, samples arrive, and it ends or is stopped.
#
# Every figure on screen is measured in this process for the request shown.
# Without a generator the app says so and shows no figures.

class KokorokuRequest {
    [int] $Id
    [string] $Text
    [string] $Voice
    # A speed test discards the samples as they arrive, so playback cannot
    # hold the generator back.
    [bool] $Silent
    # The samples go to a sound file as they arrive.
    [bool] $Filed
    # Another app asked, through Android. KokorokuSpeech takes the samples, and
    # the text is not shown here.
    [bool] $Service
}

class KokorokuLink {
    static [int] $Rate = 24000
    static [KokorokuLink] $Current = [KokorokuLink]::new()

    [object] $Gate
    [string] $Generator
    [string] $Failure
    [KokorokuRequest] $Request
    [bool] $Taken
    [bool] $Active
    [bool] $Ended
    [int] $NextId

    # The generator supplies these. The app offers whatever is here.
    [string[]] $VoiceIds
    [string[]] $VoiceNames
    [int] $Chosen
    [string] $About
    [string] $Facts
    # Where the voices and the choice are kept between starts, or empty.
    [string] $VoiceFile
    # Somebody is opening the generator or has it open. Only one can.
    [bool] $Claimed
    # The app's screen has been there, and wants the generator to stay.
    [bool] $Opened

    # Results of finished requests, newest last. Never any text they spoke.
    [Collections.Generic.List[string]] $Results
    [int] $Finished
    [int] $LoggedId

    # Pieces of the request the generator could not speak and passed over.
    [int] $Skipped
    [string] $SkipReason

    # Times playback found nothing to play in the middle of a request.
    [int] $Gaps
    [long] $GapAt
    [double] $LongestGap

    # Positions count samples from the start of the request and never wrap.
    [float[]] $Ring
    [long] $Written
    [long] $Released

    # The file being written: 24 kHz mono PCM16 WAV, never held in memory. The
    # file is closed with whatever arrived however the request ends.
    [IO.FileStream] $File
    [byte[]] $FileBytes
    [long] $Headed

    [long] $RequestedAt
    [long] $FirstArrivalAt
    [long] $FirstPlayedAt
    [long] $LastArrivalAt
    [int] $StoppedId
    [long] $StoppedAt
    [long] $StopSeenAt

    # The waveform: lowest and highest sample of each column. Column numbers
    # count from the start of the request, 4 ms each, or 200 ms in a speed test.
    static [int] $Spoken = 96
    static [int] $Tested = 4800
    [float[]] $Lows
    [float[]] $Highs
    [long] $Columns
    [float] $Low
    [float] $High
    [int] $Counted

    KokorokuLink() {
        $this.Gate = [object]::new()
        $this.Generator = ''
        $this.Failure = ''
        $this.About = ''
        $this.VoiceIds = [string[]]@('af_heart')
        $this.VoiceNames = [string[]]@('Heart')
        $this.Results = [Collections.Generic.List[string]]::new()
        $this.Ring = [float[]]::new(12*24000)
        $this.Lows = [float[]]::new(2048)
        $this.Highs = [float[]]::new(2048)
        $this.VoiceFile = ''
        [string] $scripts = [Environment]::GetEnvironmentVariable('PWSH_USER_SCRIPTS')
        if (![string]::IsNullOrEmpty($scripts)) { $this.Recall([IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::TrimEndingDirectorySeparator($scripts)),'kokoroku-voices.txt')) }
    }

    # The voices of the last generator, so that they can be listed and chosen
    # before this one is open. The first line is the chosen id, then an id, a tab
    # and a name on each. A file that cannot be read counts as none.
    [void] Recall([string] $File) {
        $this.VoiceFile = $File
        [string[]] $kept = [string[]]@()
        try { if ([IO.File]::Exists($File)) { $kept = [IO.File]::ReadAllLines($File) } }
        catch { return }
        if ($kept.Length -lt 2) { return }
        [string[]] $ids = [string[]]::new($kept.Length-1)
        [string[]] $names = [string[]]::new($kept.Length-1)
        for ([int] $i=0;$i -lt $ids.Length;$i++) {
            [int] $tab = $kept[$i+1].IndexOf([char]9)
            if ($tab -lt 1 -or $tab -eq $kept[$i+1].Length-1) { return }
            $ids[$i] = $kept[$i+1].Substring(0,$tab)
            $names[$i] = $kept[$i+1].Substring($tab+1)
        }
        $this.VoiceIds = $ids
        $this.VoiceNames = $names
        $this.Chosen = [Math]::Max(0,[Array]::IndexOf[string]($ids,$kept[0]))
    }

    [void] Remember() {
        if ($this.VoiceFile.Length -eq 0) { return }
        [string[]] $lines = [string[]]::new($this.VoiceIds.Length+1)
        $lines[0] = $this.VoiceIds[$this.Chosen]
        for ([int] $i=0;$i -lt $this.VoiceIds.Length;$i++) { $lines[$i+1] = [string]::Join([string][char]9,[string[]]@($this.VoiceIds[$i],$this.VoiceNames[$i])) }
        # Losing the choice at the next start is no reason to stop speaking now.
        try {
            [string] $fresh = [IO.Path]::ChangeExtension($this.VoiceFile,'new')
            [IO.File]::WriteAllLines($fresh,$lines)
            [IO.File]::Move($fresh,$this.VoiceFile,$true)
        }
        catch { return }
    }

    [void] Choose([int] $Index) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($Index -lt 0 -or $Index -ge $this.VoiceIds.Length -or $Index -eq $this.Chosen) { return }
            $this.Chosen = $Index
            $this.Remember()
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    static [double] Milliseconds([long] $From,[long] $To) {
        return ($To-$From)*1000.0/[Diagnostics.Stopwatch]::Frequency
    }

    # ---- Generator side: call these from the generator's own thread.

    # True for the one that may open the generator, until it calls Release.
    [bool] Claim() {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($this.Claimed -or $this.Generator.Length -gt 0) { return $false }
            $this.Claimed = $true
            return $true
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Release() {
        [Threading.Monitor]::Enter($this.Gate)
        try { $this.Claimed = $false }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Attach([string] $Name) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            $this.Generator = $Name
            $this.Failure = ''
            [Threading.Monitor]::PulseAll($this.Gate)
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # Details of the generator for people who report results: versions, not
    # anything about the person or the phone.
    [void] Describe([string] $Text) {
        [Threading.Monitor]::Enter($this.Gate)
        try { $this.About = $Text }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # The voices this generator can speak, by id and by name to show. A request
    # carries the id. The chosen voice is kept when it is still offered.
    [void] SetVoices([string[]] $Ids,[string[]] $Names) {
        if ($Ids.Length -eq 0 -or $Ids.Length -ne $Names.Length) { throw [ArgumentException]::new('Every voice needs an id and a name') }
        [Threading.Monitor]::Enter($this.Gate)
        try {
            [string] $kept = $this.VoiceIds[$this.Chosen]
            $this.VoiceIds = $Ids
            $this.VoiceNames = $Names
            $this.Chosen = [Math]::Max(0,[Array]::IndexOf[string]($Ids,$kept))
            $this.Remember()
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # The generator's own figures for a request, added to its result.
    [void] Note([int] $Id,[string] $Text) {
        [Threading.Monitor]::Enter($this.Gate)
        try { if ($null -ne $this.Request -and $this.Request.Id -eq $Id) { $this.Facts = $Text } }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # A piece of the text could not be spoken. The rest goes on.
    [void] Skip([int] $Id,[string] $Reason) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($null -eq $this.Request -or $this.Request.Id -ne $Id) { return }
            $this.Skipped++
            $this.SkipReason = $Reason
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Detach() {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($this.Active -and !$this.Ended) { $this.Failure = 'The generator disconnected' }
            $this.Generator = ''
            $this.Active = $false
            $this.CloseFile()
            $this.Log()
            $this.Request = $null
            [Threading.Monitor]::PulseAll($this.Gate)
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # Waits for the next request. Returns null when the time is up.
    [KokorokuRequest] Take([int] $TimeoutMs) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            $this.SeeStop()
            if ($null -eq $this.Request -or $this.Taken) { [void][Threading.Monitor]::Wait($this.Gate,$TimeoutMs) }
            if ($null -eq $this.Request -or $this.Taken) { return $null }
            $this.Taken = $true
            return $this.Request
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # Speech that starts without a text request, such as speech to speech.
    [int] Begin([string] $Label,[bool] $Silent) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            $this.Open($Label,$Silent)
            $this.Taken = $true
            return $this.Request.Id
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # Returns how many samples were accepted, 0 when the time is up with no
    # room, or -1 when this request was stopped and generation must end.
    [int] Offer([int] $Id,[float[]] $Samples,[int] $Offset,[int] $Count,[int] $TimeoutMs) {
        if ($null -eq $Samples -or $Offset -lt 0 -or $Count -lt 0 -or $Count -gt $Samples.Length-$Offset) {
            throw [ArgumentException]::new('Invalid sample range')
        }
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if (!$this.Owns($Id)) { return -1 }
            if ($Count -eq 0) { return 0 }
            [int] $room = $this.Room()
            if ($room -eq 0) {
                [void][Threading.Monitor]::Wait($this.Gate,$TimeoutMs)
                if (!$this.Owns($Id)) { return -1 }
                $room = $this.Room()
            }
            [int] $take = [Math]::Min($room,$Count)
            if ($take -eq 0) { return 0 }
            [bool] $silent = $this.Request.Silent
            [int] $at = [int]($this.Written % $this.Ring.Length)
            if ($null -ne $this.File -and !$this.Store($Samples,$Offset,$take)) { return -1 }
            for ([int] $i=0;$i -lt $take;$i++) {
                [float] $value = $Samples[$Offset+$i]
                if (![float]::IsFinite($value)) { throw [ArgumentException]::new('The generator returned a sample that is not a number') }
                if ($silent) { $this.Measure($value,[KokorokuLink]::Tested) }
                else {
                    $this.Ring[$at] = $value
                    $at++
                    if ($at -eq $this.Ring.Length) { $at = 0 }
                }
            }
            if ($this.Written -eq 0L) { $this.FirstArrivalAt = [Diagnostics.Stopwatch]::GetTimestamp() }
            $this.Written += $take
            if ($silent) { $this.Released = $this.Written }
            $this.LastArrivalAt = [Diagnostics.Stopwatch]::GetTimestamp()
            if ($this.Request.Service) { [Threading.Monitor]::PulseAll($this.Gate) }
            return $take
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # The same for little-endian 16-bit samples. Offset and Count are samples.
    [int] OfferPcm16([int] $Id,[byte[]] $Bytes,[int] $Offset,[int] $Count,[int] $TimeoutMs) {
        if ($null -eq $Bytes -or $Offset -lt 0 -or $Count -lt 0 -or $Count -gt ($Bytes.Length -shr 1)-$Offset) {
            throw [ArgumentException]::new('Invalid sample range')
        }
        [float[]] $samples = [float[]]::new($Count)
        for ([int] $i=0;$i -lt $Count;$i++) { $samples[$i] = [float]([BitConverter]::ToInt16($Bytes,2*($Offset+$i))/32767.0) }
        return $this.Offer($Id,$samples,0,$Count,$TimeoutMs)
    }

    # True while the request is still wanted. Poll this during long waits.
    [bool] IsWanted([int] $Id) {
        [Threading.Monitor]::Enter($this.Gate)
        try { return $this.Owns($Id) }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Finish([int] $Id) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if (!$this.Owns($Id)) { return }
            $this.Ended = $true
            $this.CloseFile()
            if ($this.Request.Silent -or $this.Written -eq 0) { $this.Active = $false }
            [Threading.Monitor]::PulseAll($this.Gate)
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Fail([int] $Id,[string] $Message) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if (!$this.Owns($Id)) { return }
            $this.Failure = $Message
            if ($this.Request.Service) { $this.Failure = [KokorokuLink]::Scrub($Message,$this.Request.Text) }
            $this.Active = $false
            $this.CloseFile()
            [Threading.Monitor]::PulseAll($this.Gate)
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # ---- App side. Say also works from a PowerShell tab.

    [bool] Say([string] $Text) { return $this.Ask($Text,$false) }
    [bool] Test([string] $Text) { return $this.Ask($Text,$true) }

    # Speaks into a file as fast as it can be made, unheard. The link closes
    # the file, also when it cannot start.
    [bool] Save([string] $Text,[IO.FileStream] $To) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if (!$To.CanSeek -or $this.Generator.Length -eq 0 -or [string]::IsNullOrWhiteSpace($Text)) { $To.Dispose(); return $false }
            $this.Open($Text,$true)
            $this.Request.Filed = $true
            $this.File = $To
            $this.Headed = 0L
            $this.FileBytes = [byte[]]::new(65536)
            return $this.Head()
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [bool] Ask([string] $Text,[bool] $Silent) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($this.Generator.Length -eq 0 -or [string]::IsNullOrWhiteSpace($Text)) { return $false }
            $this.Open($Text,$Silent)
            return $true
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Stop() {
        [Threading.Monitor]::Enter($this.Gate)
        try { $this.Cancel() }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # ---- The caller of everything below holds Gate.

    # Writes the WAV header for the samples so far and returns to the end.
    [bool] Head() {
        [byte[]] $header = [byte[]]@(82,73,70,70,0,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,1,0,1,0,192,93,0,0,128,187,0,0,2,0,16,0,100,97,116,97,0,0,0,0)
        [long] $size = 2L*$this.Written
        for ([int] $i=0;$i -lt 4;$i++) {
            $header[4+$i] = [byte]((($size+36L) -shr (8*$i)) -band 255L)
            $header[40+$i] = [byte](($size -shr (8*$i)) -band 255L)
        }
        try {
            $this.File.Position = 0L
            $this.File.Write($header,0,44)
            $this.File.Position = 44L+$size
            $this.Headed = $this.Written
            return $true
        }
        catch { return $this.Unwritten($_.Exception.Message) }
    }

    [bool] Unwritten([string] $Reason) {
        $this.Failure = 'Could not write the file: '+$Reason
        $this.Active = $false
        [IO.FileStream] $broken = $this.File
        $this.File = $null
        try { if ($null -ne $broken) { $broken.Dispose() } }
        catch { return $false }
        return $false
    }

    [bool] Store([float[]] $Samples,[int] $Offset,[int] $Count) {
        # The format counts its bytes in 32 bits: a little under 25 hours.
        if (2L*($this.Written+$Count) -gt 4294967258L) {
            $this.Failure = 'The file is full at 24 hours of speech'
            $this.Active = $false
            $this.CloseFile()
            return $false
        }
        # A header now and then, so the file plays even if the app is killed.
        if ($this.Written-$this.Headed -gt 14400000L -and !$this.Head()) { return $false }
        try {
            [int] $used = 0
            for ([int] $i=0;$i -lt $Count;$i++) {
                [int] $value = [int][Math]::Round([Math]::Clamp([double]$Samples[$Offset+$i],-1.0,1.0)*32767.0)
                $this.FileBytes[$used] = [byte]($value -band 255)
                $this.FileBytes[$used+1] = [byte](($value -shr 8) -band 255)
                $used += 2
                if ($used -eq $this.FileBytes.Length) { $this.File.Write($this.FileBytes,0,$used); $used = 0 }
            }
            if ($used -gt 0) { $this.File.Write($this.FileBytes,0,$used) }
            return $true
        }
        catch { return $this.Unwritten($_.Exception.Message) }
    }

    [void] CloseFile() {
        if ($null -eq $this.File -or !$this.Head()) { return }
        [IO.FileStream] $done = $this.File
        $this.File = $null
        try { $done.Dispose() }
        catch { $this.Failure = 'Could not write the file: '+$_.Exception.Message }
    }

    [void] Open([string] $Text,[bool] $Silent) {
        $this.Cancel()
        $this.Log()
        $this.NextId++
        $next = [KokorokuRequest]::new()
        $next.Id = $this.NextId
        $next.Text = $Text
        $next.Voice = $this.VoiceIds[$this.Chosen]
        $next.Silent = $Silent
        $this.Request = $next
        $this.Taken = $false
        $this.Active = $true
        $this.Ended = $false
        $this.Failure = ''
        $this.Written = 0L
        $this.Released = 0L
        $this.FirstArrivalAt = 0L
        $this.FirstPlayedAt = 0L
        $this.Facts = ''
        $this.Skipped = 0
        $this.SkipReason = ''
        $this.Gaps = 0
        $this.GapAt = 0L
        $this.LongestGap = 0.0
        $this.LastArrivalAt = 0L
        $this.Columns = 0L
        $this.Low = 0.0
        $this.High = 0.0
        $this.Counted = 0
        $this.RequestedAt = [Diagnostics.Stopwatch]::GetTimestamp()
        [Threading.Monitor]::PulseAll($this.Gate)
    }

    [void] Cancel() {
        if (!$this.Active) { return }
        $this.Active = $false
        $this.CloseFile()
        $this.StoppedId = 0
        # Only a generator that is still working has anything to stop.
        if ($this.Taken -and !$this.Ended) {
            $this.StoppedId = $this.Request.Id
            $this.StopSeenAt = 0L
            $this.StoppedAt = [Diagnostics.Stopwatch]::GetTimestamp()
        }
        [Threading.Monitor]::PulseAll($this.Gate)
    }

    # One line about the request that just ended.
    [void] Log() {
        if ($null -eq $this.Request -or $this.LoggedId -eq $this.Request.Id) { return }
        $this.LoggedId = $this.Request.Id
        [string] $kind = 'Speech'
        if ($this.Request.Silent) { $kind = 'Speed test' }
        if ($this.Request.Filed) { $kind = 'Saved audio' }
        if ($this.Request.Service) { $kind = 'Speech for another app' }
        [string] $line = $kind+', voice '+$this.Request.Voice+', '+$this.Request.Text.Length.ToString([Globalization.CultureInfo]::InvariantCulture)+' characters'
        if ($this.Written -gt 0L) {
            [double] $speech = $this.Written/[double][KokorokuLink]::Rate
            $line += ', '+[KokorokuLink]::Show($speech,'F2')+' s of speech'
            $line += ', first samples after '+[KokorokuLink]::Show([KokorokuLink]::Milliseconds($this.RequestedAt,$this.FirstArrivalAt),'F1')+' ms'
            if ($this.Request.Silent) {
                [double] $elapsed = [Math]::Max(0.001,[KokorokuLink]::Milliseconds($this.RequestedAt,$this.LastArrivalAt))
                $line += ', all after '+[KokorokuLink]::Show($elapsed,'F1')+' ms, '+[KokorokuLink]::Show($speech*1000.0/$elapsed,'F1')+'x real time'
            }
            elseif ($this.FirstPlayedAt -gt 0L) {
                $line += ', first sound sent out after '+[KokorokuLink]::Show([KokorokuLink]::Milliseconds($this.RequestedAt,$this.FirstPlayedAt),'F1')+' ms'
                $line += ', nothing to play '+$this.Gaps.ToString([Globalization.CultureInfo]::InvariantCulture)+' times'
                if ($this.Gaps -gt 0) { $line += ' (longest '+[KokorokuLink]::Show($this.LongestGap,'F0')+' ms)' }
            }
            else { $line += ', not played' }
        }
        else { $line += ', no sound' }
        if ($this.StoppedId -eq $this.Request.Id) {
            $line += ', stopped'
            if ($this.StopSeenAt -gt 0L) { $line += ' in '+[KokorokuLink]::Show([KokorokuLink]::Milliseconds($this.StoppedAt,$this.StopSeenAt),'F1')+' ms' }
        }
        if ($this.Facts.Length -gt 0) { $line += '; '+$this.Facts }
        if ($this.Skipped -gt 0) { $line += '; skipped '+$this.Skipped.ToString([Globalization.CultureInfo]::InvariantCulture)+' pieces of the text, last because: '+[KokorokuLink]::Scrub($this.SkipReason,$this.Request.Text) }
        if ($this.Failure.Length -gt 0) { $line += '; error: '+[KokorokuLink]::Scrub($this.Failure,$this.Request.Text) }
        $this.Finished++
        $this.Results.Add($this.Finished.ToString([Globalization.CultureInfo]::InvariantCulture)+'. '+$line)
        if ($this.Results.Count -gt 20) { $this.Results.RemoveAt(0) }
    }

    static [string] Show([double] $Value,[string] $Format) { return $Value.ToString($Format,[Globalization.CultureInfo]::InvariantCulture) }

    # An error can quote what was spoken. Every word that is also in the text
    # goes, except these common words of an error message.
    static [string] Scrub([string] $Message,[string] $Text) {
        [Collections.Generic.HashSet[string]] $said = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        [int] $start = 0
        for ([int] $i=0;$i -le $Text.Length;$i++) {
            if ($i -lt $Text.Length -and [char]::IsLetterOrDigit($Text[$i])) { continue }
            if ($i -gt $start) { [void]$said.Add($Text.Substring($start,$i-$start)) }
            $start = $i+1
        }
        foreach ($word in 'the a an at of to in is was not no with and for could generator sound text line'.Split([char]' ')) { [void]$said.Remove($word) }
        [string] $clean = ''
        $start = 0
        for ([int] $i=0;$i -le $Message.Length;$i++) {
            if ($i -lt $Message.Length -and [char]::IsLetterOrDigit($Message[$i])) { continue }
            if ($i -gt $start) {
                [string] $word = $Message.Substring($start,$i-$start)
                if ($said.Contains($word)) { $word = '[...]' }
                $clean += $word
            }
            if ($i -lt $Message.Length) {
                [char] $mark = $Message[$i]
                # Symbols outside plain text can only be quoted from the text.
                if ([int]$mark -ge 128) { $clean += '?' }
                elseif ([int]$mark -lt 32) { $clean += ' ' }
                else { $clean += $mark.ToString() }
            }
            $start = $i+1
        }
        if ($clean.Length -gt 400) { $clean = $clean.Substring(0,400)+'...' }
        return $clean
    }

    [void] SeeStop() {
        if ($this.StoppedId -ne 0 -and $this.StopSeenAt -eq 0L) { $this.StopSeenAt = [Diagnostics.Stopwatch]::GetTimestamp() }
    }

    [bool] Owns([int] $Id) {
        if ($Id -eq $this.StoppedId) { $this.SeeStop() }
        return $this.Active -and !$this.Ended -and $this.Request.Id -eq $Id
    }

    [int] Room() { return [int]($this.Ring.Length-($this.Written-$this.Released)) }

    [void] Measure([float] $Value,[int] $Span) {
        if ($Value -lt $this.Low) { $this.Low = $Value }
        if ($Value -gt $this.High) { $this.High = $Value }
        $this.Counted++
        if ($this.Counted -lt $Span) { return }
        [int] $at = [int]($this.Columns % $this.Lows.Length)
        $this.Lows[$at] = $this.Low
        $this.Highs[$at] = $this.High
        $this.Columns++
        $this.Low = 0.0
        $this.High = 0.0
        $this.Counted = 0
    }
}

# 24 kHz mono to the host's 44.1 kHz stereo PCM16. The ratio is exactly
# 147/80, so 147 fixed filters cover every output position without drift.
class KokorokuPlayer {
    static [int] $Half = 16
    [float[]] $Filters
    [int] $Id
    [long] $Position
    [int] $Phase
    [int] $Tail

    KokorokuPlayer() {
        [int] $width = 2*[KokorokuPlayer]::Half
        $this.Filters = [float[]]::new(147*$width)
        [double[]] $row = [double[]]::new($width)
        for ([int] $p=0;$p -lt 147;$p++) {
            [double] $sum = 0.0
            for ([int] $k=0;$k -lt $width;$k++) {
                [double] $x = ($k-[KokorokuPlayer]::Half+1)-$p/147.0
                [double] $r = $x/[KokorokuPlayer]::Half
                [double] $window = 0.0
                if ([Math]::Abs($r) -lt 1.0) { $window = [KokorokuPlayer]::Bessel(8.0*[Math]::Sqrt(1.0-$r*$r))/[KokorokuPlayer]::Bessel(8.0) }
                [double] $sinc = 1.0
                [double] $a = [Math]::PI*0.94*$x
                if ([Math]::Abs($a) -gt 0.000000001) { $sinc = [Math]::Sin($a)/$a }
                $row[$k] = $sinc*$window
                $sum += $row[$k]
            }
            for ([int] $k=0;$k -lt $width;$k++) { $this.Filters[$p*$width+$k] = [float]($row[$k]/$sum) }
        }
    }

    static [double] Bessel([double] $X) {
        [double] $sum = 1.0
        [double] $term = 1.0
        for ([int] $n=1;$n -lt 40;$n++) {
            $term *= ($X/(2.0*$n))*($X/(2.0*$n))
            $sum += $term
        }
        return $sum
    }

    [int] Read([KokorokuLink] $Link,[short[]] $Target,[int] $MaxFrames) {
        [Threading.Monitor]::Enter($Link.Gate)
        try {
            if (!$Link.Active -or $Link.Request.Silent -or $Link.Request.Service) { return 0 }
            if ($this.Id -ne $Link.Request.Id) {
                $this.Id = $Link.Request.Id
                $this.Position = 0L
                $this.Phase = 0
                $this.Tail = 0
            }
            [int] $look = [KokorokuPlayer]::Half
            [int] $width = 2*$look
            [int] $size = $Link.Ring.Length
            [int] $frames = 0
            [int] $limit = [Math]::Min($MaxFrames,$Target.Length -shr 1)
            while ($frames -lt $limit) {
                if ($this.Position -ge $Link.Written) { break }
                if (!$Link.Ended -and $this.Position+$look -ge $Link.Written) { break }
                [double] $sum = 0.0
                [int] $filter = $this.Phase*$width
                [long] $from = $this.Position-$look+1
                for ([int] $k=0;$k -lt $width;$k++) {
                    [long] $source = $from+$k
                    if ($source -ge 0L -and $source -lt $Link.Written) { $sum += $Link.Ring[[int]($source % $size)]*$this.Filters[$filter+$k] }
                }
                [short] $value = [short][Math]::Round([Math]::Clamp($sum,-1.0,1.0)*32767.0)
                $Target[2*$frames] = $value
                $Target[2*$frames+1] = $value
                $frames++
                $this.Phase += 80
                if ($this.Phase -ge 147) {
                    $this.Phase -= 147
                    $Link.Measure($Link.Ring[[int]($this.Position % $size)],[KokorokuLink]::Spoken)
                    $this.Position++
                }
            }
            if ($frames -gt 0 -and $Link.GapAt -gt 0L) {
                $Link.LongestGap = [Math]::Max($Link.LongestGap,[KokorokuLink]::Milliseconds($Link.GapAt,[Diagnostics.Stopwatch]::GetTimestamp()))
                $Link.GapAt = 0L
            }
            elseif ($frames -eq 0 -and $limit -gt 0 -and !$Link.Ended -and $Link.FirstPlayedAt -gt 0L -and $Link.GapAt -eq 0L) {
                $Link.GapAt = [Diagnostics.Stopwatch]::GetTimestamp()
                $Link.Gaps++
            }
            # Keep the filter's look-back and give the rest to the generator.
            [long] $keep = [Math]::Max(0L,[Math]::Min($this.Position,$Link.Written)-$look+1)
            if ($keep -gt $Link.Released) {
                $Link.Released = $keep
                [Threading.Monitor]::PulseAll($Link.Gate)
            }
            if ($frames -gt 0 -and $Link.FirstPlayedAt -eq 0L) { $Link.FirstPlayedAt = [Diagnostics.Stopwatch]::GetTimestamp() }
            if ($Link.Ended -and $this.Position -ge $Link.Written) {
                # The host closes its stream as soon as the app goes idle.
                # Silence longer than its buffer lets the last word out first.
                while ($frames -lt $limit -and $this.Tail -lt 8192) {
                    $Target[2*$frames] = 0
                    $Target[2*$frames+1] = 0
                    $frames++
                    $this.Tail++
                }
                if ($frames -eq 0) { $Link.Active = $false }
            }
            return $frames
        }
        finally { [Threading.Monitor]::Exit($Link.Gate) }
    }
}

# Samples that are read in order and dropped once they are behind.
class KokorokuTrack {
    [float[]] $Data
    [int] $Count

    KokorokuTrack() { $this.Data = [float[]]::new(8192) }

    [void] Need([int] $More) {
        if ($this.Count+$More -le $this.Data.Length) { return }
        [float[]] $larger = [float[]]::new([Math]::Max(2*$this.Data.Length,$this.Count+$More))
        [Array]::Copy($this.Data,$larger,$this.Count)
        $this.Data = $larger
    }

    [void] Add([float] $Value) {
        $this.Need(1)
        $this.Data[$this.Count] = $Value
        $this.Count++
    }

    [void] Drop([int] $From) {
        if ($From -le 0) { return }
        $this.Count -= $From
        [Array]::Copy($this.Data,$From,$this.Data,0,$this.Count)
    }
}

# Speed and pitch, as Android's percentages. At 100 and 100 the samples pass as
# they are. Speed joins 40 ms pieces where they fit best, so the pitch stays.
# Pitch reads the samples faster or slower, after a change of speed that keeps
# the length.
class KokorokuShaper {
    static [int] $Hop = 480
    static [int] $Reach = 240
    static [int] $Half = 16
    static [int] $Phases = 256

    [double] $Speed
    [double] $Pitch
    [KokorokuTrack] $Input
    [KokorokuTrack] $Middle
    [KokorokuTrack] $Output
    # Where the next piece is wanted, in samples from the start of Input.
    [double] $At
    # How the piece before goes on, which the next one should resemble.
    [float[]] $Tail
    [bool] $Begun
    # Where the next pitched sample is, from the start of Middle.
    [double] $From
    [float[]] $Filters
    # How much came in, and how much of Middle and Output has been made.
    [long] $Given
    [long] $Joined
    [long] $Made
    [bool] $Closed

    KokorokuShaper([int] $Rate,[int] $PitchPercent) {
        $this.Pitch = [Math]::Clamp($PitchPercent,25,400)/100.0
        $this.Speed = [Math]::Clamp($Rate,20,600)/100.0/$this.Pitch
        $this.Input = [KokorokuTrack]::new()
        $this.Middle = $this.Input
        $this.Output = $this.Input
        if ($this.Speed -ne 1.0) {
            $this.Middle = [KokorokuTrack]::new()
            $this.Output = $this.Middle
            $this.Tail = [float[]]::new([KokorokuShaper]::Hop)
        }
        if ($this.Pitch -ne 1.0) {
            $this.Output = [KokorokuTrack]::new()
            [int] $width = 2*[KokorokuShaper]::Half
            [int] $steps = [KokorokuShaper]::Phases
            # A higher pitch would fold what lies above the new top back down.
            [double] $cut = 0.94*[Math]::Min(1.0,1.0/$this.Pitch)
            $this.Filters = [float[]]::new($steps*$width)
            for ([int] $p=0;$p -lt $steps;$p++) {
                [double] $sum = 0.0
                for ([int] $k=0;$k -lt $width;$k++) {
                    [double] $x = ($k-[KokorokuShaper]::Half+1)-$p/[double]$steps
                    [double] $r = $x/[KokorokuShaper]::Half
                    [double] $value = 0.0
                    if ([Math]::Abs($r) -lt 1.0) { $value = [KokorokuPlayer]::Bessel(8.0*[Math]::Sqrt(1.0-$r*$r)) }
                    [double] $a = [Math]::PI*$cut*$x
                    if ([Math]::Abs($a) -gt 0.000000001) { $value *= [Math]::Sin($a)/$a }
                    $this.Filters[$p*$width+$k] = [float]$value
                    $sum += $value
                }
                for ([int] $k=0;$k -lt $width;$k++) { $this.Filters[$p*$width+$k] = [float]($this.Filters[$p*$width+$k]/$sum) }
            }
        }
    }

    [bool] Plain() { return $this.Speed -eq 1.0 -and $this.Pitch -eq 1.0 }

    # No more is coming. Silence follows, so that the last piece is whole, and
    # what it adds is cut off again.
    [void] Close() {
        if ($this.Closed) { return }
        $this.Closed = $true
        if ($this.Plain()) { return }
        [long] $span = [long][Math]::Round($this.Given/$this.Speed)
        [long] $all = [long][Math]::Round($this.Given/$this.Speed/$this.Pitch)
        if ($this.Speed -ne 1.0) {
            [long] $silence = 4L*[KokorokuShaper]::Hop+[KokorokuShaper]::Reach+[long]([KokorokuShaper]::Hop*$this.Speed)
            for ([long] $i=0L;$i -lt $silence;$i++) { $this.Input.Add([float]0.0) }
            $this.Join()
            if ($this.Joined -gt $span) { $this.Middle.Count = [int][Math]::Max(0L,$this.Middle.Count-($this.Joined-$span)) }
        }
        if ($this.Pitch -ne 1.0) {
            for ([int] $i=0;$i -lt 2*[KokorokuShaper]::Half;$i++) { $this.Middle.Add([float]0.0) }
            $this.Tune()
            if ($this.Made -gt $all) { $this.Output.Count = [int][Math]::Max(0L,$this.Output.Count-($this.Made-$all)) }
        }
    }

    [void] Work() {
        if ($this.Speed -ne 1.0) { $this.Join() }
        if ($this.Pitch -ne 1.0) { $this.Tune() }
    }

    # Waveform similarity overlap-add.
    [void] Join() {
        [int] $size = [KokorokuShaper]::Hop
        [int] $far = [KokorokuShaper]::Reach
        while ($true) {
            [int] $want = [int][Math]::Floor($this.At)
            if ($want+$far+2*$size -gt $this.Input.Count) { break }
            [float[]] $data = $this.Input.Data
            [int] $best = $want
            $this.Middle.Need($size)
            if (!$this.Begun) {
                [Array]::Copy($data,$want,$this.Middle.Data,$this.Middle.Count,$size)
                $this.Begun = $true
            }
            else {
                [int] $least = [Math]::Max(0,$want-$far)
                [double] $top = -2.0
                [int] $near = $want
                for ([int] $try=$least;$try -le $want+$far;$try+=4) {
                    [double] $like = $this.Likeness($data,$try,4)
                    if ($like -gt $top) { $top = $like; $near = $try }
                }
                $top = -2.0
                for ([int] $try=[Math]::Max($least,$near-3);$try -le [Math]::Min($want+$far,$near+3);$try++) {
                    [double] $like = $this.Likeness($data,$try,1)
                    if ($like -gt $top) { $top = $like; $best = $try }
                }
                for ([int] $i=0;$i -lt $size;$i++) {
                    [double] $in = 0.5-0.5*[Math]::Cos([Math]::PI*($i+0.5)/$size)
                    $this.Middle.Data[$this.Middle.Count+$i] = [float]($this.Tail[$i]*(1.0-$in)+$data[$best+$i]*$in)
                }
            }
            $this.Middle.Count += $size
            $this.Joined += $size
            [Array]::Copy($data,$best+$size,$this.Tail,0,$size)
            $this.At += $size*$this.Speed
            [int] $behind = [Math]::Min([int][Math]::Floor($this.At)-$far,$this.Input.Count)
            if ($behind -gt 4096) {
                $this.Input.Drop($behind)
                $this.At -= $behind
            }
        }
    }

    # How alike the wanted continuation and the samples at Start are, -1 to 1.
    [double] Likeness([float[]] $Data,[int] $Start,[int] $Step) {
        [double] $both = 0.0
        [double] $one = 0.000000001
        for ([int] $i=0;$i -lt $this.Tail.Length;$i+=$Step) {
            [double] $value = $Data[$Start+$i]
            $both += $value*$this.Tail[$i]
            $one += $value*$value
        }
        return $both/[Math]::Sqrt($one)
    }

    [void] Tune() {
        [int] $look = [KokorokuShaper]::Half
        [int] $width = 2*$look
        while ($true) {
            [int] $whole = [int][Math]::Floor($this.From)
            [int] $phase = [int][Math]::Floor(($this.From-$whole)*[KokorokuShaper]::Phases)
            if ($whole+$look -ge $this.Middle.Count) { break }
            [double] $sum = 0.0
            [int] $first = $whole-$look+1
            for ([int] $k=0;$k -lt $width;$k++) {
                if ($first+$k -ge 0) { $sum += $this.Middle.Data[$first+$k]*$this.Filters[$phase*$width+$k] }
            }
            $this.Output.Add([float]$sum)
            $this.Made++
            $this.From += $this.Pitch
        }
        [int] $behind = [Math]::Min([int][Math]::Floor($this.From)-$look,$this.Middle.Count)
        if ($behind -gt 4096) {
            $this.Middle.Drop($behind)
            $this.From -= $behind
        }
    }
}

# Speech for other apps. Android asks through its speech service, one request at
# a time, and takes the samples as 24 kHz mono PCM16 as fast as it has room.
class KokorokuSpeech {
    static [int] $Id
    static [KokorokuShaper] $Shaper

    # The request's number, or 0 while there is no generator. The newest request
    # wins, whether it comes from this app or another.
    static [int] Begin([KokorokuLink] $Link,[string] $Text,[string] $Voice,[int] $Rate,[int] $Pitch) {
        [Threading.Monitor]::Enter($Link.Gate)
        try {
            if ($Link.Generator.Length -eq 0) { return 0 }
            $Link.Open($Text,$false)
            $Link.Request.Service = $true
            if ([Array]::IndexOf[string]($Link.VoiceIds,$Voice) -ge 0) { $Link.Request.Voice = $Voice }
            [KokorokuSpeech]::Id = $Link.Request.Id
            [KokorokuSpeech]::Shaper = [KokorokuShaper]::new($Rate,$Pitch)
            return $Link.Request.Id
        }
        finally { [Threading.Monitor]::Exit($Link.Gate) }
    }

    # Returns how many bytes were written, 0 when none came within a moment, -1
    # at the end, or -2 when the request failed or gave way to another.
    static [int] Read([KokorokuLink] $Link,[int] $Id,[byte[]] $Bytes) {
        [Threading.Monitor]::Enter($Link.Gate)
        try {
            if ($Id -ne [KokorokuSpeech]::Id -or $null -eq $Link.Request -or $Link.Request.Id -ne $Id) { return -2 }
            if (!$Link.Active) { if ($Link.Ended) { return -1 }; return -2 }
            if ($Link.Released -eq $Link.Written -and !$Link.Ended) {
                [void][Threading.Monitor]::Wait($Link.Gate,20)
                if ($null -eq $Link.Request -or $Link.Request.Id -ne $Id) { return -2 }
                if (!$Link.Active) { if ($Link.Ended) { return -1 }; return -2 }
            }
            [KokorokuShaper] $shape = [KokorokuSpeech]::Shaper
            [int] $want = $Bytes.Length -shr 1
            while ($shape.Output.Count -lt $want -and $Link.Released -lt $Link.Written) {
                [int] $count = [int][Math]::Min(4800L,$Link.Written-$Link.Released)
                $shape.Input.Need($count)
                for ([int] $i=0;$i -lt $count;$i++) {
                    [float] $value = $Link.Ring[[int](($Link.Released+$i) % $Link.Ring.Length)]
                    $shape.Input.Data[$shape.Input.Count+$i] = $value
                    $Link.Measure($value,[KokorokuLink]::Spoken)
                }
                $shape.Input.Count += $count
                $shape.Given += $count
                $Link.Released += $count
                [Threading.Monitor]::PulseAll($Link.Gate)
                $shape.Work()
            }
            if ($Link.Ended -and $Link.Released -eq $Link.Written) { $shape.Close() }
            [int] $take = [Math]::Min($want,$shape.Output.Count)
            for ([int] $i=0;$i -lt $take;$i++) {
                [int] $level = [int][Math]::Round([Math]::Clamp([double]$shape.Output.Data[$i],-1.0,1.0)*32767.0)
                $Bytes[2*$i] = [byte]($level -band 255)
                $Bytes[2*$i+1] = [byte](($level -shr 8) -band 255)
            }
            # What Work still looks at is never behind: it is not in Output.
            $shape.Output.Drop($take)
            if ($take -gt 0) {
                if ($Link.FirstPlayedAt -eq 0L) { $Link.FirstPlayedAt = [Diagnostics.Stopwatch]::GetTimestamp() }
                return 2*$take
            }
            if (!$shape.Closed) { return 0 }
            $Link.Active = $false
            return -1
        }
        finally { [Threading.Monitor]::Exit($Link.Gate) }
    }

    # Nobody wants the rest.
    static [void] End([KokorokuLink] $Link,[int] $Id) {
        [Threading.Monitor]::Enter($Link.Gate)
        try { if ($null -ne $Link.Request -and $Link.Request.Id -eq $Id) { $Link.Cancel() } }
        finally { [Threading.Monitor]::Exit($Link.Gate) }
    }
}

# Antialiased single-stroke lettering. Each line is a character followed by
# column and row digits. Capitals span rows 0 to 6 and descenders reach row 8.
class KokorokuInk {
    static [string] $Strokes = 'A0602204246;0444|B06003041423303;3344453606|C4130100105163645|D06003041453606|E40000646;0333|F400006;0333|G4130100105163645434323|H0006;4046;0343|I0006|J4045361605|K0006;4003;0346|L000646|M0600234046|N06004640|O103041453616050110|P06003041423303|Q103041453616050110;2446|R06003041423303;2346|S413010010213334445361605|T0040;2026|U000516364540|V002640|W0016233640|X0046;4006|Y002340;2326|Z00400646|0103041453616050110|1011016|201103041420646|301103041423313;334445361605|436300444|5400002324345361605|6413010010516364544331304|7004016|8103041423313020110;334445361605041333|9051636454130100102133342|a12324346;441405163645|b0006;0312324345361605|c4332120305163645|d4046;4332120305163645|e04444332120305163645|f30201116;0222|g4247381807;4332120305163645|h0006;0312324346|i0206;0000|j22271808;2020|k0006;3204;1336|l0006|m0602;03122326;23324346|n0602;0312324346|o123243453616050312|p0208;0312324345361605|q4248;4332120305163645|r0602;031232|s43321203143445361605|t10152636;0232|u0205163645;4246|v022642|w0216233642|x0246;4206|y0226;4218|z02420646|.0606|,0607|''0001|-0333|!0004;0606|?01103041422324;2626|:0303;0606|/4006|+2125;0343|"0001;2021|(10010516|)00111506|;0303;0607|&460201102031320405162644|%4006;0001111000;3536464535|$413010010213334445361605;2026|#1016;3036;0242;0444|@3432221324344341301001051646|*1115;0224;0422|=0232;0434|_0646|<310335|>013305|[10000616|]00101606|{20111203141526|}00111223141506|\0046|~03122332|^021022|`0011'
    # Letters outside plain ASCII are drawn as their nearest plain letter. The
    # generator still gets the text as written.
    static [string] $Fancy = "`u{2018}`u{2019}`u{201C}`u{201D}`u{2013}`u{2014}`u{2212}`u{2026}`u{00A0}`u{00E0}`u{00E1}`u{00E2}`u{00E3}`u{00E4}`u{00E5}`u{00E7}`u{00E8}`u{00E9}`u{00EA}`u{00EB}`u{00EC}`u{00ED}`u{00EE}`u{00EF}`u{00F1}`u{00F2}`u{00F3}`u{00F4}`u{00F5}`u{00F6}`u{00F8}`u{00F9}`u{00FA}`u{00FB}`u{00FC}`u{00FD}`u{00C0}`u{00C1}`u{00C4}`u{00C5}`u{00C7}`u{00C8}`u{00C9}`u{00CA}`u{00D1}`u{00D3}`u{00D6}`u{00D8}`u{00DA}`u{00DC}"
    static [string] $Plain = '''''""---. aaaaaaceeeeiiiinoooooouuuuyAAAACEEENOOOUU'
    [string[]] $Glyphs
    [int[]] $Widths
    [int[]] $Pixels
    [int] $Width
    [int] $Height

    KokorokuInk() {
        $this.Glyphs = [string[]]::new(128)
        $this.Widths = [int[]]::new(128)
        foreach ($entry in [KokorokuInk]::Strokes.Split([char]'|')) {
            [int] $code = [int]$entry[0]
            [string] $path = $entry.Substring(1)
            [int] $right = 0
            [int] $i = 0
            while ($i -lt $path.Length) {
                if ($path[$i] -eq [char]';') { $i++; continue }
                $right = [Math]::Max($right,[int]$path[$i]-48)
                $i += 2
            }
            $this.Glyphs[$code] = $path
            $this.Widths[$code] = $right
        }
        # The separator of the table above, and a box for unknown letters.
        $this.Glyphs[124] = '0006'
        $this.Glyphs[127] = '0006363000'
        $this.Widths[127] = 3
    }

    [void] Box([int] $X,[int] $Y,[int] $W,[int] $H,[int] $Color) {
        [int] $right = [Math]::Min($this.Width,$X+$W)
        [int] $bottom = [Math]::Min($this.Height,$Y+$H)
        for ([int] $row=[Math]::Max(0,$Y);$row -lt $bottom;$row++) {
            for ([int] $col=[Math]::Max(0,$X);$col -lt $right;$col++) { $this.Pixels[$row*$this.Width+$col] = $Color }
        }
    }

    [void] Blend([int] $Index,[int] $Color,[double] $Cover) {
        [int] $old = $this.Pixels[$Index]
        [int] $r = ($old -shr 16) -band 255
        [int] $g = ($old -shr 8) -band 255
        [int] $b = $old -band 255
        $r += [int][Math]::Round(((($Color -shr 16) -band 255)-$r)*$Cover)
        $g += [int][Math]::Round(((($Color -shr 8) -band 255)-$g)*$Cover)
        $b += [int][Math]::Round((($Color -band 255)-$b)*$Cover)
        $this.Pixels[$Index] = -16777216 -bor ($r -shl 16) -bor ($g -shl 8) -bor $b
    }

    [void] Line([double] $X0,[double] $Y0,[double] $X1,[double] $Y1,[double] $Radius,[int] $Color) {
        [int] $left = [Math]::Max(0,[int][Math]::Floor([Math]::Min($X0,$X1)-$Radius-1.0))
        [int] $right = [Math]::Min($this.Width-1,[int][Math]::Ceiling([Math]::Max($X0,$X1)+$Radius+1.0))
        [int] $top = [Math]::Max(0,[int][Math]::Floor([Math]::Min($Y0,$Y1)-$Radius-1.0))
        [int] $bottom = [Math]::Min($this.Height-1,[int][Math]::Ceiling([Math]::Max($Y0,$Y1)+$Radius+1.0))
        [double] $dx = $X1-$X0
        [double] $dy = $Y1-$Y0
        [double] $length = $dx*$dx+$dy*$dy
        for ([int] $y=$top;$y -le $bottom;$y++) {
            for ([int] $x=$left;$x -le $right;$x++) {
                [double] $px = $x+0.5-$X0
                [double] $py = $y+0.5-$Y0
                [double] $t = 0.0
                if ($length -gt 0.0) { $t = [Math]::Clamp(($px*$dx+$py*$dy)/$length,0.0,1.0) }
                $px -= $t*$dx
                $py -= $t*$dy
                [double] $cover = $Radius+0.5-[Math]::Sqrt($px*$px+$py*$py)
                if ($cover -gt 0.0) { $this.Blend($y*$this.Width+$x,$Color,[Math]::Min(1.0,$cover)) }
            }
        }
    }

    [int] Glyph([char] $Letter) {
        [int] $code = [int]$Letter
        if ($code -ge 128) {
            [int] $at = [KokorokuInk]::Fancy.IndexOf($Letter)
            if ($at -lt 0) { return 127 }
            $code = [int][KokorokuInk]::Plain[$at]
        }
        if ($null -eq $this.Glyphs[$code]) { return 127 }
        return $code
    }

    [double] Advance([char] $Letter) {
        if ([int]$Letter -eq 32 -or [int]$Letter -eq 160) { return 3.0 }
        return $this.Widths[$this.Glyph($Letter)]+1.8
    }

    [double] Measure([string] $Text,[double] $Unit) {
        [double] $total = 0.0
        for ([int] $i=0;$i -lt $Text.Length;$i++) {
            if ($Text[$i] -eq [char]' ') { $total += 3.0 }
            else { $total += $this.Advance($Text[$i]) }
        }
        return [Math]::Max(0.0,$total-1.8)*$Unit
    }

    # X and Y locate the top left of the capitals. Unit is one grid step.
    [void] Text([string] $Text,[double] $X,[double] $Y,[double] $Unit,[double] $Radius,[int] $Color) {
        [double] $pen = $X
        for ([int] $i=0;$i -lt $Text.Length;$i++) {
            if ([int]$Text[$i] -eq 32 -or [int]$Text[$i] -eq 160) { $pen += 3.0*$Unit; continue }
            [int] $code = $this.Glyph($Text[$i])
            [string] $path = $this.Glyphs[$code]
            [bool] $down = $false
            [double] $lastX = 0.0
            [double] $lastY = 0.0
            [int] $j = 0
            while ($j -lt $path.Length) {
                if ($path[$j] -eq [char]';') { $down = $false; $j++; continue }
                [double] $nextX = $pen+([int]$path[$j]-48)*$Unit
                [double] $nextY = $Y+([int]$path[$j+1]-48)*$Unit
                if ($down) { $this.Line($lastX,$lastY,$nextX,$nextY,$Radius,$Color) }
                $down = $true
                $lastX = $nextX
                $lastY = $nextY
                $j += 2
            }
            $pen += ($this.Widths[$code]+1.8)*$Unit
        }
    }

    [void] Centered([string] $Text,[double] $X,[double] $Y,[double] $Unit,[double] $Radius,[int] $Color) {
        $this.Text($Text,$X-$this.Measure($Text,$Unit)*0.5,$Y,$Unit,$Radius,$Color)
    }
}

class Surface {
    static [int] $Night = -15789805
    static [int] $Panel = -14999515
    static [int] $Paper = -920072
    static [int] $Faint = -7564120
    static [int] $Accent = -36797
    static [int] $Alarm = -20561
    static [int] $LongestText = 1048576

    [KokorokuLink] $Link
    [KokorokuPlayer] $Player
    [KokorokuInk] $Ink
    [string[]] $Samples
    [int] $NextSample
    [string] $Text
    # 0 the main screen, 1 the text, 2 the voices.
    [int] $Screen
    # The surface, at least 512 each way. Head is the height of the title row,
    # which is there once the app has the whole screen. Drop is how far the
    # buttons sit below their place on a 512 surface.
    [int] $Wide
    [int] $Head
    [int] $Drop
    [int] $Pressed
    [double] $Unheard
    [string] $Notice

    # What the app wants from its host, and what the host has told it.
    [Collections.Generic.Queue[string]] $Wants
    [bool] $Hosted
    [bool] $Starting
    [bool] $Copying
    [string] $Device
    [string] $Conditions
    # The text to save once the person has picked a place for it.
    [string] $Saving
    # The text as the host last kept it for the next start.
    [string] $Stored

    # The text screen. Lines holds where each wrapped line starts.
    [int] $Caret
    [string] $Preedit
    [Collections.Generic.List[int]] $Lines
    [bool] $Changed
    [int] $FirstLine
    [int] $FirstVoice
    [bool] $Dragging
    [double] $TouchY
    [int] $TouchFirst

    # What the speaker is taken to have reached, in samples of request HeardId.
    [int] $HeardId
    [double] $Heard
    [long] $HeardAt

    Surface() {
        $this.Link = [KokorokuLink]::Current
        $this.Player = [KokorokuPlayer]::new()
        $this.Ink = [KokorokuInk]::new()
        $this.Wants = [Collections.Generic.Queue[string]]::new()
        $this.Lines = [Collections.Generic.List[int]]::new()
        $this.Notice = ''
        $this.Device = ''
        $this.Conditions = ''
        $this.Preedit = ''
        $this.Saving = ''
        $this.Wide = 512
        $this.Samples = [string[]]@(
            'Hello. This voice is being made on this phone, right now, with nothing sent to the cloud.',
            'Yes, of course.',
            'The rain had stopped by the time we reached the harbor. Boats knocked softly against the wood, and somewhere above us a window opened. Are you coming up, she called, or do you plan to stand there all night?'
        )
        $this.NextSample = 1
        $this.Text = $this.Samples[0]
        $this.Stored = $this.Text
    }

    # ---- What Android's speech service asks, from its own threads and also when
    # this app has no screen.

    static [string[]] SpeechVoices() { return [KokorokuLink]::Current.VoiceIds }
    static [string] SpeechVoice() {
        [KokorokuLink] $from = [KokorokuLink]::Current
        [Threading.Monitor]::Enter($from.Gate)
        try { return $from.VoiceIds[$from.Chosen] }
        finally { [Threading.Monitor]::Exit($from.Gate) }
    }
    # Kokoro's voices are named for how they speak: a for American English, b for British.
    static [string] SpeechLocale([string] $Voice) {
        if ($Voice.StartsWith('b',[StringComparison]::Ordinal)) { return 'en-GB' }
        return 'en-US'
    }
    # The script that opens the generator, among the person's own scripts.
    static [string] SpeechScript() { return 'Start-KokorokuLive.ps1' }
    # Somebody has the generator, or is opening it.
    static [bool] SpeechReady() { return [KokorokuLink]::Current.Claimed -or [KokorokuLink]::Current.Generator.Length -gt 0 }
    # This app wants the generator to stay, whoever opened it.
    static [bool] SpeechKeep() { return [KokorokuLink]::Current.Opened }
    static [int] SpeechBegin([string] $Text,[string] $Voice,[int] $Rate,[int] $Pitch) { return [KokorokuSpeech]::Begin([KokorokuLink]::Current,$Text,$Voice,$Rate,$Pitch) }
    static [int] SpeechRead([int] $Id,[byte[]] $Bytes) { return [KokorokuSpeech]::Read([KokorokuLink]::Current,$Id,$Bytes) }
    static [void] SpeechEnd([int] $Id) { [KokorokuSpeech]::End([KokorokuLink]::Current,$Id) }

    [string[]] Labels() { return [string[]]@('Kokoroku','Speak','Stop','Speed test','Text','Voice','Copy results','Save audio') }

    [void] Input([int] $Command) {
        if ($Command -le 0) { return }
        $this.Notice = ''
        if ($Command -eq 1) { $this.Begin($false) }
        elseif ($Command -eq 2) { $this.Link.Stop() }
        elseif ($Command -eq 3) { $this.Begin($true) }
        elseif ($Command -eq 4) {
            $this.Screen = 1
            $this.Caret = $this.Text.Length
            $this.Changed = $true
        }
        elseif ($Command -eq 5) { $this.Leave(2) }
        elseif ($Command -eq 6) {
            if (!$this.Hosted) { $this.Notice = 'Use Open in tab to copy results'; return }
            $this.Copying = $true
            $this.Wants.Enqueue('conditions')
        }
        elseif ($Command -eq 7) {
            if (!$this.Hosted) { $this.Notice = 'Use Open in tab to save audio'; return }
            if ($this.Link.Generator.Length -eq 0) { $this.Notice = 'There is no generator to speak'; return }
            $this.Leave(0)
            if ([string]::IsNullOrWhiteSpace($this.Text)) { $this.Notice = 'There is no text to speak'; return }
            $this.Saving = $this.Text
            $this.Wants.Enqueue('create'+[string][char]10+$this.FileName())
        }
    }

    # The first words and the voice, in letters every file system takes.
    [string] FileName() {
        [string] $name = ''
        for ([int] $i=0;$i -lt $this.Text.Length -and $name.Length -lt 48;$i++) {
            [char] $letter = $this.Text[$i]
            if ([char]::IsLetterOrDigit($letter)) { $name += $letter.ToString() }
            elseif ([int]$letter -eq 39 -or [int]$letter -eq 8217) { continue }
            elseif ($name.Length -gt 0 -and $name[$name.Length-1] -ne [char]' ') {
                if ($name.Length -ge 32) { break }
                $name += ' '
            }
        }
        $name = $name.Trim()
        if ($name.Length -eq 0) { $name = 'Kokoroku' }
        return $name+' - '+$this.Link.VoiceNames[$this.Link.Chosen]+'.wav'
    }

    [void] Begin([bool] $Silent) {
        $this.Leave(0)
        if ([string]::IsNullOrWhiteSpace($this.Text)) { $this.Notice = 'There is no text to speak'; return }
        if ($Silent) { [void]$this.Link.Test($this.Text) }
        else { [void]$this.Link.Say($this.Text) }
    }

    [void] Leave([int] $To) {
        if ($this.Screen -eq 1) {
            $this.Preedit = ''
            if ($this.Hosted) { $this.Wants.Enqueue('hide') }
        }
        $this.Screen = $To
    }

    # ---- The host asks after each touch, key and frame, and answers each kind.

    [string] Request() {
        # Unless the speech service has the generator, or is just opening it.
        if ($this.Starting -and !$this.Link.Claimed) {
            $this.Starting = $false
            if ($this.Link.Generator.Length -eq 0) { $this.Wants.Enqueue('run'+[string][char]10+'Start-KokorokuLive') }
        }
        if ($this.Wants.Count -eq 0) { return '' }
        return $this.Wants.Dequeue()
    }

    [void] Answer([string] $Kind,[string] $Value) {
        if ($Kind -ceq 'ready') {
            $this.Hosted = $true
            $this.Head = 52
            $this.Wants.Enqueue('full')
            $this.Wants.Enqueue('kept')
            $this.Wants.Enqueue('device')
            $this.Link.Opened = $true
            $this.Starting = $true
        }
        elseif ($Kind -ceq 'pause') {
            [string] $now = $this.Shown()
            if ($now -cne $this.Stored) { $this.Wants.Enqueue('keep'+[string][char]10+$now) }
            $this.Stored = $now
        }
        elseif ($Kind -ceq 'kept') {
            if ($Value.Length -eq 0 -or $Value.Length -gt [Surface]::LongestText) { return }
            $this.Text = [Surface]::Tidy($Value)
            $this.Stored = $this.Text
            $this.Caret = $this.Text.Length
            $this.FirstLine = 0
            $this.Changed = $true
        }
        elseif ($Kind -ceq 'device') { $this.Device = $Value }
        elseif ($Kind -ceq 'conditions') {
            $this.Conditions = $Value
            if ($this.Copying) { $this.Wants.Enqueue('copy'+[string][char]10+$this.Report()) }
            $this.Copying = $false
        }
        elseif ($Kind -ceq 'copied') { $this.Notice = 'Results copied. Paste them anywhere.' }
        elseif ($Kind -ceq 'failed') {
            $this.Copying = $false
            $this.Notice = [Surface]::Tidy($Value).Replace([char]10,[char]32)
        }
        elseif ($Kind -ceq 'file') {
            # An open file, as its number. It is this app's to close.
            [IO.FileStream] $to = [IO.FileStream]::new([Microsoft.Win32.SafeHandles.SafeFileHandle]::new([IntPtr]::new([int]::Parse($Value)),$true),[IO.FileAccess]::Write,65536)
            [bool] $begun = $this.Link.Save($this.Saving,$to)
            $this.Saving = ''
            if (!$begun -and $this.Link.Failure.Length -eq 0) { $this.Notice = 'That place cannot be saved to. Pick one on the phone.' }
        }
        elseif ($this.Screen -ne 1) { return }
        elseif ($Kind -ceq 'insert') { $this.Insert($Value) }
        elseif ($Kind -ceq 'erase') { $this.Erase() }
        elseif ($Kind -ceq 'compose') {
            $this.Preedit = [Surface]::Tidy($Value)
            $this.Changed = $true
        }
        elseif ($Kind -ceq 'document') {
            [string] $all = [Surface]::Tidy($Value)
            if ($all.Length -gt [Surface]::LongestText) { $this.Notice = 'That file is too long'; return }
            $this.Text = $all
            $this.Caret = 0
            $this.FirstLine = 0
            $this.Changed = $true
        }
    }

    static [string] Tidy([string] $Value) {
        [Text.StringBuilder] $clean = [Text.StringBuilder]::new($Value.Length)
        for ([int] $i=0;$i -lt $Value.Length;$i++) {
            [int] $code = [int]$Value[$i]
            if ($code -eq 13) {
                if ($i+1 -lt $Value.Length -and [int]$Value[$i+1] -eq 10) { continue }
                $code = 10
            }
            if ($code -eq 9) { $code = 32 }
            if (($code -lt 32 -and $code -ne 10) -or $code -eq 127 -or $code -eq 8203 -or $code -eq 65279) { continue }
            [void]$clean.Append([char]$code)
        }
        return $clean.ToString()
    }

    [void] Insert([string] $Value) {
        [string] $new = [Surface]::Tidy($Value)
        if ($new.Length -eq 0) { return }
        if ($this.Text.Length+$new.Length -gt [Surface]::LongestText) { $this.Notice = 'That text is too long'; return }
        $this.Preedit = ''
        $this.Notice = ''
        $this.Text = $this.Text.Insert($this.Caret,$new)
        $this.Caret += $new.Length
        $this.Changed = $true
    }

    [void] Erase() {
        if ($this.Caret -eq 0) { return }
        [int] $size = 1
        if ($this.Caret -gt 1 -and [char]::IsLowSurrogate($this.Text[$this.Caret-1])) { $size = 2 }
        $this.Caret -= $size
        $this.Text = $this.Text.Remove($this.Caret,$size)
        $this.Changed = $true
    }

    # What Copy results puts on the clipboard. The text itself, names, accounts
    # and serial numbers are never part of it.
    [string] Report() {
        [string] $line = [string][char]10
        [string] $all = 'Kokoroku results'+$line
        if ($this.Device.Length -gt 0) { $all += $this.Device+$line }
        if ($this.Conditions.Length -gt 0) { $all += 'Now: '+$this.Conditions+$line }
        [Threading.Monitor]::Enter($this.Link.Gate)
        try {
            if (!$this.Link.Active) { $this.Link.Log() }
            [string] $source = $this.Link.Generator
            if ($source.Length -eq 0) { $source = 'none connected' }
            $all += 'Generator: '+$source+$line
            if ($this.Link.About.Length -gt 0) { $all += $this.Link.About+$line }
            $all += 'Voice chosen: '+$this.Link.VoiceNames[$this.Link.Chosen]+' ('+$this.Link.VoiceIds[$this.Link.Chosen]+')'+$line
            if ($this.Link.Results.Count -eq 0) { $all += 'No results yet'+$line }
            foreach ($result in $this.Link.Results) { $all += $result+$line }
        }
        finally { [Threading.Monitor]::Exit($this.Link.Gate) }
        return $all+'The spoken text is not included.'
    }

    # ---- Touch and keys. Buttons are two rows along the bottom.

    [int] Row([int] $Which) {
        if ($this.Screen -eq 2) { return $Which }
        if ($this.Screen -eq 1 -and $Which -eq 1) { return 2 }
        return 3
    }

    [int] Hit([double] $X,[double] $Y) {
        # Settings and Workspace, in the title row.
        if ($Y -lt $this.Head) {
            if ($X -ge $this.Wide-124.0) { return 12 }
            if ($X -ge $this.Wide-224.0) { return 11 }
            return 0
        }
        [double] $row = $this.Wide-40.0
        if ($X -lt 20.0 -or $X -ge 20.0+$row) { return 0 }
        # The text on the main screen opens the text screen.
        if ($this.Screen -eq 0 -and $Y -ge $this.ParagraphTop()-6.0 -and $Y -lt 364.0+$this.Drop) { return 2 }
        [int] $top = $this.Row(0)
        [int] $bottom = $this.Row(1)
        if ($Y -ge 372.0+$this.Drop -and $Y -lt 428.0+$this.Drop -and $top -gt 0) { return 1+[Math]::Min($top-1,[int][Math]::Floor(($X-20.0)*$top/$row)) }
        if ($Y -ge 436.0+$this.Drop -and $Y -lt 492.0+$this.Drop) { return 1+$top+[Math]::Min($bottom-1,[int][Math]::Floor(($X-20.0)*$bottom/$row)) }
        return 0
    }

    [int] TextRows() { return [int][Math]::Floor((322.0+$this.Drop-$this.Head)/23.0) }
    [int] VoiceRows() { return [int][Math]::Floor((322.0+$this.Drop-$this.Head)/52.0) }
    [int] ParagraphRows() { return [Math]::Max(2,3+[int][Math]::Floor(($this.Drop-$this.Head)*0.25/23.0)) }
    [int] ParagraphTop() { return 365+$this.Drop-23*$this.ParagraphRows() }

    [void] Press([int] $Button) {
        # Speech goes on behind the tabs. Coming back shows the same screen.
        if ($Button -eq 11) { $this.Wants.Enqueue('settings'); return }
        if ($Button -eq 12) { $this.Wants.Enqueue('workspace'); return }
        if ($this.Screen -eq 0) {
            # Android's own notice about a copy covers the lower left for some
            # seconds, so what is needed most is above it.
            [int[]] $commands = [int[]]@(1,4,5,6,3,7)
            $this.Input($commands[$Button-1])
            return
        }
        $this.Notice = ''
        if ($this.Screen -eq 2) { $this.Leave(0); return }
        if ($Button -eq 5) { $this.Leave(0); return }
        if ($Button -eq 4) {
            $this.Text = $this.Samples[$this.NextSample]
            $this.NextSample = ($this.NextSample+1) % $this.Samples.Length
            $this.Caret = $this.Text.Length
            $this.Preedit = ''
            $this.Changed = $true
        }
        elseif ($Button -eq 3) {
            $this.Text = ''
            $this.Preedit = ''
            $this.Caret = 0
            $this.Changed = $true
        }
        elseif (!$this.Hosted) { $this.Notice = 'Use Open in tab for your own text' }
        elseif ($Button -eq 1) { $this.Wants.Enqueue('paste') }
        else { $this.Wants.Enqueue('open') }
    }

    [void] Pointer([int] $Phase,[int] $Id,[double] $X,[double] $Y,[long] $TimeMs) {
        if ($Phase -eq 3) {
            $this.Pressed = 0
            $this.Dragging = $false
            $this.TouchY = 0.0
            # The host sends -1 when the view closes or pauses.
            if ($Id -eq -1) { $this.Link.Stop() }
            return
        }
        [int] $button = $this.Hit($X,$Y)
        if ($Phase -eq 0) {
            $this.Pressed = $button
            $this.TouchY = 0.0
            $this.Dragging = $false
            # Stop acts on touch rather than on release.
            if ($this.Screen -eq 0 -and $button -eq 1 -and $this.Link.Active) {
                $this.Link.Stop()
                $this.Pressed = 0
            }
            elseif ($this.Screen -gt 0 -and $Y -ge $this.Head -and $Y -lt 346.0+$this.Drop) {
                $this.TouchY = [Math]::Max(1.0,$Y)
                $this.TouchFirst = $this.FirstLine
                if ($this.Screen -eq 2) { $this.TouchFirst = $this.FirstVoice }
            }
        }
        elseif ($this.TouchY -gt 0.0) {
            [double] $step = 23.0
            if ($this.Screen -eq 2) { $step = 52.0 }
            [double] $moved = $this.TouchY-$Y
            if ([Math]::Abs($moved) -gt 12.0) { $this.Dragging = $true }
            if ($this.Dragging) {
                [int] $to = $this.TouchFirst+[int][Math]::Round($moved/$step)
                if ($this.Screen -eq 2) { $this.FirstVoice = [Math]::Clamp($to,0,[Math]::Max(0,$this.Link.VoiceIds.Length-$this.VoiceRows())) }
                else { $this.FirstLine = [Math]::Clamp($to,0,[Math]::Max(0,$this.Lines.Count-$this.TextRows())) }
            }
            if ($Phase -eq 1) {
                $this.TouchY = 0.0
                if (!$this.Dragging) { $this.Tap($X,$Y) }
                $this.Dragging = $false
            }
        }
        elseif ($Phase -eq 1) {
            [int] $held = $this.Pressed
            $this.Pressed = 0
            if ($held -ne 0 -and $held -eq $button) { $this.Press($button) }
        }
    }

    [void] Tap([double] $X,[double] $Y) {
        if ($this.Screen -eq 2) {
            [int] $row = $this.FirstVoice+[int][Math]::Floor(($Y-20.0-$this.Head)/52.0)
            if ($Y -ge 20.0+$this.Head -and $row -lt $this.FirstVoice+$this.VoiceRows() -and $row -lt $this.Link.VoiceIds.Length) {
                $this.Link.Choose($row)
                $this.Leave(0)
            }
            return
        }
        if ($this.Preedit.Length -eq 0) {
            $this.Layout()
            [int] $line = [Math]::Clamp($this.FirstLine+[int][Math]::Floor(($Y-18.0-$this.Head)/23.0),0,$this.Lines.Count-1)
            [int] $at = $this.Lines[$line]
            [int] $end = $this.LineEnd($this.Text,$line)
            [double] $pen = 28.0
            while ($at -lt $end) {
                [double] $width = 2.0*$this.Ink.Advance($this.Text[$at])
                if ($X -lt $pen+$width*0.5) { break }
                $pen += $width
                $at++
            }
            if ($at -gt 0 -and $at -lt $this.Text.Length -and [char]::IsLowSurrogate($this.Text[$at])) { $at-- }
            $this.Caret = $at
        }
        $this.Notice = ''
        if ($this.Hosted) { $this.Wants.Enqueue('keyboard') }
        else { $this.Notice = 'Use Open in tab for your own text' }
    }

    # Space or Enter speaks and stops, S tests speed, T opens the text, V the
    # voices, C copies the results and W saves the audio. Keys it leaves alone arrive as text.
    [bool] Key([int] $Code,[int] $Action,[int] $Meta) {
        # Android's Back leaves the text and the voices, then the app.
        if ($Code -eq 4) {
            if ($this.Screen -eq 0) { return $false }
            if ($Action -eq 1) { $this.Leave(0) }
            return $true
        }
        if ($this.Screen -eq 1) { return $this.EditKey($Code,$Action,$Meta) }
        if ($Code -eq 111 -and $this.Screen -ne 0) {
            if ($Action -eq 0) { $this.Leave(0) }
            return $true
        }
        if ($Code -ne 62 -and $Code -ne 66 -and $Code -ne 47 -and $Code -ne 48 -and $Code -ne 50 -and $Code -ne 31 -and $Code -ne 51) { return $false }
        if ($Action -ne 0) { return $true }
        if ($Code -eq 47) { $this.Input(3) }
        elseif ($Code -eq 48) { $this.Input(4) }
        elseif ($Code -eq 50) { $this.Input(5) }
        elseif ($Code -eq 31) { $this.Input(6) }
        elseif ($Code -eq 51) { $this.Input(7) }
        elseif ($this.Link.Active) { $this.Input(2) }
        else { $this.Input(1) }
        return $true
    }

    [bool] EditKey([int] $Code,[int] $Action,[int] $Meta) {
        [bool] $control = ($Meta -band 4096) -ne 0
        if ($control -and $Code -eq 50) {
            if ($Action -eq 0 -and $this.Hosted) { $this.Wants.Enqueue('paste') }
            return $true
        }
        if ($Code -ne 67 -and $Code -ne 112 -and $Code -ne 66 -and $Code -ne 160 -and $Code -ne 111 -and
            ($Code -lt 19 -or $Code -gt 22) -and $Code -ne 122 -and $Code -ne 123) { return $false }
        if ($Action -ne 0) { return $true }
        $this.Layout()
        if ($Code -eq 67) { $this.Erase() }
        elseif ($Code -eq 112) {
            if ($this.Caret -lt $this.Text.Length) { $this.Step(1); $this.Erase() }
        }
        elseif ($Code -eq 66 -or $Code -eq 160) { $this.Insert([string][char]10) }
        elseif ($Code -eq 111) { $this.Leave(0) }
        elseif ($Code -eq 21) { $this.Step(-1) }
        elseif ($Code -eq 22) { $this.Step(1) }
        else {
            [int] $line = $this.LineOf($this.Caret)
            [int] $column = $this.Caret-$this.Lines[$line]
            if ($Code -eq 122) { $column = 0 }
            elseif ($Code -eq 123) { $column = [int]::MaxValue-$this.Text.Length }
            elseif ($Code -eq 19) { $line = [Math]::Max(0,$line-1) }
            else { $line = [Math]::Min($this.Lines.Count-1,$line+1) }
            $this.Caret = [Math]::Min($this.LineEnd($this.Text,$line),$this.Lines[$line]+$column)
            $this.Show()
        }
        return $true
    }

    [void] Step([int] $By) {
        [int] $to = [Math]::Clamp($this.Caret+$By,0,$this.Text.Length)
        if ($to -gt 0 -and $to -lt $this.Text.Length -and [char]::IsLowSurrogate($this.Text[$to])) { $to += $By }
        $this.Caret = $to
        $this.Show()
    }

    # ---- Wrapped text.

    [string] Shown() {
        if ($this.Preedit.Length -eq 0) { return $this.Text }
        return $this.Text.Insert($this.Caret,$this.Preedit)
    }

    [void] Wrap([string] $Value,[double] $Limit) {
        $this.Lines.Clear()
        $this.Lines.Add(0)
        [int] $from = 0
        [int] $space = -1
        [double] $pen = 0.0
        [int] $i = 0
        while ($i -lt $Value.Length) {
            [int] $code = [int]$Value[$i]
            if ($code -eq 10) {
                $from = $i+1
                $this.Lines.Add($from)
                $space = -1
                $pen = 0.0
                $i++
                continue
            }
            if ($code -eq 32) { $space = $i }
            $pen += $this.Ink.Advance($Value[$i])
            if ($pen -gt $Limit -and $code -ne 32 -and $i -gt $from) {
                if ($space -ge $from) { $from = $space+1 }
                else { $from = $i }
                $this.Lines.Add($from)
                $space = -1
                $pen = 0.0
                $i = $from
                continue
            }
            $i++
        }
    }

    [int] LineOf([int] $At) {
        [int] $low = 0
        [int] $high = $this.Lines.Count-1
        while ($low -lt $high) {
            [int] $middle = ($low+$high+1) -shr 1
            if ($this.Lines[$middle] -le $At) { $low = $middle }
            else { $high = $middle-1 }
        }
        return $low
    }

    # Where the caret can go at the end of a line: before its break.
    [int] LineEnd([string] $Value,[int] $Line) {
        if ($Line -ge $this.Lines.Count-1) { return $Value.Length }
        [int] $next = $this.Lines[$Line+1]
        # A word too long for a line is cut with nothing between.
        if ([int]$Value[$next-1] -eq 32 -or [int]$Value[$next-1] -eq 10) { return $next-1 }
        return $next
    }

    # Wraps the text again if it changed since the last time.
    [void] Layout() {
        if (!$this.Changed) { return }
        $this.Changed = $false
        $this.Wrap($this.Shown(),($this.Wide-56)*0.5)
        $this.Show()
    }

    # Scrolls to the caret.
    [void] Show() {
        [int] $line = $this.LineOf($this.Caret+$this.Preedit.Length)
        $this.FirstLine = [Math]::Clamp($this.FirstLine,[Math]::Max(0,$line+1-$this.TextRows()),$line)
    }

    [int] ReadAudioPcm16([short[]] $Samples,[int] $MaxFrames) {
        $this.Unheard = 0.0
        return $this.Player.Read($this.Link,$Samples,$MaxFrames)
    }

    # Samples are handed over in batches up to 6144 frames ahead of the speaker:
    # the host's stream holds 4096 and the host itself 2048. So the waveform
    # follows the clock from the first batch, waits when sound runs out, and is
    # never further behind than those batches. The caller holds the link's gate.
    [long] Follow() {
        [KokorokuLink] $from = $this.Link
        if ($null -eq $from.Request) { return 0L }
        if ($from.Request.Silent) { return $from.Columns }
        if ($from.FirstPlayedAt -eq 0L) { return 0L }
        if ($this.HeardId -ne $from.Request.Id) {
            $this.HeardId = $from.Request.Id
            $this.Heard = 0.0
            $this.HeardAt = $from.FirstPlayedAt
        }
        [long] $now = [Diagnostics.Stopwatch]::GetTimestamp()
        if ($from.Active -and $this.Player.Id -eq $this.HeardId) {
            [double] $given = [double]$this.Player.Position
            $this.Heard += [KokorokuLink]::Milliseconds($this.HeardAt,$now)*[KokorokuLink]::Rate/1000.0
            $this.Heard = [Math]::Clamp($this.Heard,[Math]::Max(0.0,$given-3344.0),$given)
        }
        $this.HeardAt = $now
        return [Math]::Min($from.Columns,[long][Math]::Floor($this.Heard/[KokorokuLink]::Spoken))
    }

    # One column per pixel, newest at the right. The square root scale keeps
    # quiet speech visible, so heights compare loudness only roughly.
    [void] Wave([float[]] $Low,[float[]] $High,[double] $Middle,[double] $Reach) {
        [int] $count = $Low.Length
        [int] $left = $this.Ink.Width-24-$count
        for ([int] $i=0;$i -lt $count;$i++) {
            [double] $top = $Middle-0.7-[Math]::Sqrt([Math]::Min(1.0,[double]$High[$i]))*$Reach
            [double] $bottom = $Middle+0.7+[Math]::Sqrt([Math]::Min(1.0,-[double]$Low[$i]))*$Reach
            # Older sound fades towards the left.
            [double] $light = 0.25+0.75*($i+1)/$count
            [int] $last = [int][Math]::Ceiling($bottom)
            for ([int] $y=[int][Math]::Floor($top);$y -lt $last;$y++) {
                [double] $cover = [Math]::Min($bottom,$y+1.0)-[Math]::Max($top,[double]$y)
                $this.Ink.Blend($y*$this.Ink.Width+$left+$i,[Surface]::Accent,$cover*$light)
            }
        }
    }

    static [string] Number([double] $Value,[string] $Format) {
        return $Value.ToString($Format,[Globalization.CultureInfo]::InvariantCulture)
    }

    # The first lines of a text of any length.
    [void] Paragraph([string] $Value,[int] $Top,[int] $Rows) {
        [string] $start = $Value
        [int] $most = $Rows*[int]($this.Wide/3)
        if ($start.Length -gt $most) { $start = $start.Substring(0,$most) }
        $start = $start.Replace([char]10,[char]32)
        [Collections.Generic.List[int]] $kept = $this.Lines
        $this.Lines = [Collections.Generic.List[int]]::new()
        $this.Wrap($start,($this.Wide-56)*0.5)
        for ([int] $row=0;$row -lt [Math]::Min($Rows,$this.Lines.Count);$row++) {
            [string] $line = $start.Substring($this.Lines[$row],$this.LineEnd($start,$row)-$this.Lines[$row])
            if ($row -eq $Rows-1 -and $this.Lines.Count -gt $Rows) {
                while ($line.Length -gt 0 -and $this.Ink.Measure($line+'...',2.0) -gt $this.Wide-52.0) { $line = $line.Substring(0,$line.Length-1) }
                $line += '...'
            }
            $this.Ink.Text($line,24.0,$Top+$row*23.0,2.0,0.85,[Surface]::Paper)
        }
        $this.Lines = $kept
    }

    # Writes down a request that has ended.
    [void] Settle() {
        [Threading.Monitor]::Enter($this.Link.Gate)
        try { if (!$this.Link.Active) { $this.Link.Log() } }
        finally { [Threading.Monitor]::Exit($this.Link.Gate) }
    }

    [void] Buttons([string[]] $Names,[bool] $CanSpeak) {
        [int] $index = 0
        for ([int] $which=0;$which -lt 2;$which++) {
            [int] $count = $this.Row($which)
            for ([int] $i=0;$i -lt $count;$i++) {
                [int] $left = 20+[int][Math]::Round($i*($this.Wide-40.0)/$count)
                [int] $right = 18+[int][Math]::Round(($i+1)*($this.Wide-40.0)/$count)
                [int] $fill = [Surface]::Panel
                if ($this.Screen -eq 0 -and $index -eq 0) { $fill = [Surface]::Accent }
                [int] $color = [Surface]::Paper
                if ($fill -eq [Surface]::Accent) { $color = [Surface]::Night }
                if ($this.Screen -eq 0 -and ($index -eq 0 -or $index -gt 3) -and !$CanSpeak) { $fill = [Surface]::Panel; $color = [Surface]::Faint }
                if ($this.Pressed -eq $index+1) { $fill = [Surface]::Faint; $color = [Surface]::Paper }
                $this.Ink.Box($left,372+$this.Drop+64*$which,$right-$left,56,$fill)
                [string] $name = $Names[$index]
                [double] $unit = 2.2
                while ($name.Length -gt 1 -and $this.Ink.Measure($name,$unit) -gt $right-$left-14.0) { $name = $name.Substring(0,$name.Length-1) }
                $this.Ink.Centered($name,($left+$right)*0.5,393.0+$this.Drop+64*$which,$unit,1.0,$color)
                $index++
            }
        }
    }

    [void] DrawText() {
        $this.Layout()
        [string] $value = $this.Shown()
        $this.Ink.Box(20,12+$this.Head,$this.Wide-40,330+$this.Drop-$this.Head,[Surface]::Panel)
        [int] $at = $this.Caret+$this.Preedit.Length
        [int] $line = $this.LineOf($at)
        for ([int] $row=0;$row -lt $this.TextRows() -and $this.FirstLine+$row -lt $this.Lines.Count;$row++) {
            [int] $index = $this.FirstLine+$row
            [int] $from = $this.Lines[$index]
            [int] $end = $this.LineEnd($value,$index)
            [double] $y = 22.0+$this.Head+23.0*$row
            if ($end -gt $from) { $this.Ink.Text($value.Substring($from,$end-$from),28.0,$y,2.0,0.85,[Surface]::Paper) }
            if ($index -eq $line) {
                [double] $x = 27.0
                if ($at -gt $from) {
                    for ([int] $i=$from;$i -lt $at;$i++) { $x += 2.0*$this.Ink.Advance($value[$i]) }
                    $x -= 1.0
                }
                $this.Ink.Line($x,$y-3.0,$x,$y+15.0,1.0,[Surface]::Accent)
            }
        }
        if ($value.Length -eq 0) { $this.Ink.Text('Tap here to type, or use the buttons',36.0,22.0+$this.Head,2.0,0.85,[Surface]::Faint) }
        [string] $status = $this.Text.Length.ToString([Globalization.CultureInfo]::InvariantCulture)+' characters'
        [int] $color = [Surface]::Faint
        if ($this.Notice.Length -gt 0) { $status = $this.Notice; $color = [Surface]::Accent }
        $this.Ink.Text($status,24.0,351.0+$this.Drop,1.7,0.8,$color)
        $this.Buttons([string[]]@('Paste','Open .txt','Clear','Sample text','Done'),$true)
    }

    [void] DrawVoices() {
        [string[]] $names = $this.Link.VoiceNames
        for ([int] $row=0;$row -lt $this.VoiceRows() -and $this.FirstVoice+$row -lt $names.Length;$row++) {
            [int] $index = $this.FirstVoice+$row
            [int] $color = [Surface]::Paper
            [int] $fill = [Surface]::Panel
            if ($index -eq $this.Link.Chosen) { $fill = [Surface]::Accent; $color = [Surface]::Night }
            $this.Ink.Box(20,20+$this.Head+52*$row,$this.Wide-40,48,$fill)
            $this.Ink.Text($names[$index],36.0,37.0+$this.Head+52*$row,2.4,1.1,$color)
        }
        if ($names.Length -gt $this.VoiceRows()) { $this.Ink.Text('Drag the list for more voices',24.0,346.0+$this.Drop,2.0,0.85,[Surface]::Faint) }
        $this.Buttons([string[]]@('Done'),$true)
    }

    [bool] Frame([int[]] $Pixels,[int] $Width,[int] $Height,[double] $Seconds) {
        if ($Width -lt 512 -or $Height -lt 512 -or $Width -gt 2048 -or $Height -gt 2048) { throw [ArgumentException]::new('Kokoroku needs 512 to 2048 pixels each way') }
        # A new width wraps the text again, and the keyboard changes how much of
        # it fits, so the caret is brought back into view.
        if ($Width -ne $this.Wide -or $Height -ne 512+$this.Drop) { $this.Changed = $true }
        $this.Wide = $Width
        $this.Drop = $Height-512
        [string] $big = ''
        [string] $caption = 'Ready'
        [string] $detail = ''
        [string] $words = $this.Text
        [string] $voice = ''
        [string] $source = ''
        [int] $color = [Surface]::Paper
        [bool] $running = $false
        [bool] $testing = $false
        [float[]] $low = [float[]]::new($Width-48)
        [float[]] $high = [float[]]::new($Width-48)
        [Threading.Monitor]::Enter($this.Link.Gate)
        try {
            # Leave the processor to the generator during a speed test.
            if ($this.Link.Active -and $this.Link.Request.Silent) { [void][Threading.Monitor]::Wait($this.Link.Gate,33) }
            $source = $this.Link.Generator
            $voice = $this.Link.VoiceNames[$this.Link.Chosen]
            $running = $this.Link.Active
            [KokorokuRequest] $request = $this.Link.Request
            if ($null -ne $request) { $testing = $request.Silent }
            if ($running) {
                $words = $request.Text
                if ($request.Service) { $words = 'Another app is using the voice.' }
            }
            [long] $column = $this.Follow()-$low.Length
            for ([int] $i=0;$i -lt $low.Length;$i++) {
                if ($column+$i -lt 0L) { continue }
                [int] $slot = [int](($column+$i) % $this.Link.Lows.Length)
                $low[$i] = $this.Link.Lows[$slot]
                $high[$i] = $this.Link.Highs[$slot]
            }
            if ($this.Link.Failure.Length -gt 0) {
                $caption = 'Stopped by a problem'
                $detail = $this.Link.Failure
                $color = [Surface]::Alarm
            }
            elseif ($source.Length -eq 0) {
                $caption = 'No generator connected'
                $detail = 'Nothing is measured until one connects'
            }
            elseif ($null -eq $request) { $detail = 'Tap Speak to hear the text below' }
            elseif ($request.Service) {
                $caption = 'Spoke for another app'
                if ($running) { $caption = 'Speaking for another app' }
                $detail = [Surface]::Number($this.Link.Written/[double][KokorokuLink]::Rate,'F1')+' s of speech'
            }
            elseif (!$running -and $this.Link.StoppedId -eq $request.Id) {
                $caption = 'Stopping'
                if ($this.Link.StopSeenAt -gt 0L) {
                    $big = [Surface]::Number([KokorokuLink]::Milliseconds($this.Link.StoppedAt,$this.Link.StopSeenAt),'F0')+' ms'
                    $caption = 'from Stop until the generator stopped'
                    if ($request.Filed) { $detail = 'The file has '+[Surface]::Number($this.Link.Written/[double][KokorokuLink]::Rate,'F1')+' s of speech' }
                }
                else { $running = $true }
            }
            elseif ($testing) {
                $caption = 'Waiting for the first sound'
                if ($this.Link.Written -gt 0L) {
                    [double] $speech = $this.Link.Written/[double][KokorokuLink]::Rate
                    [double] $elapsed = [KokorokuLink]::Milliseconds($this.Link.RequestedAt,$this.Link.LastArrivalAt)
                    [double] $speed = $speech*1000.0/[Math]::Max(0.001,$elapsed)
                    [string] $places = 'F0'
                    if ($speed -lt 99.5) { $places = 'F1' }
                    $big = [Surface]::Number($speed,$places)+'x'
                    $caption = 'real time, from tap to last sample'
                    if ($running) { $caption = 'real time so far' }
                    $detail = [Surface]::Number($speech,'F1')+' s of speech in '+[Surface]::Number($elapsed,'F0')+' ms, silent'
                    if ($request.Filed) {
                        $detail = [Surface]::Number($speech,'F1')+' s of speech written'
                        if (!$running) { $caption = 'Audio saved' }
                    }
                }
                elseif (!$running) { $caption = 'The generator returned no sound' }
            }
            else {
                $caption = 'Waiting for the first sound'
                if ($this.Link.FirstPlayedAt -gt 0L) {
                    $big = [Surface]::Number([KokorokuLink]::Milliseconds($this.Link.RequestedAt,$this.Link.FirstPlayedAt),'F0')+' ms'
                    $caption = 'from tap to first sound sent out'
                    [double] $played = [Math]::Min($this.Player.Position,$this.Link.Written)/[double][KokorokuLink]::Rate
                    $detail = [Surface]::Number($played,'F1')+' s played'
                    if ($this.Link.Skipped -gt 0) { $detail += ', '+$this.Link.Skipped.ToString([Globalization.CultureInfo]::InvariantCulture)+' pieces of text skipped' }
                }
                elseif (!$running) { $caption = 'The generator returned no sound' }
                if ($running -and $this.Link.Written -gt 0L) {
                    # Only the workspace tab has a speaker.
                    $this.Unheard += $Seconds
                    if ($this.Unheard -gt 1.0 -and $this.Link.FirstPlayedAt -eq 0L) { $caption = 'Use Open in tab to hear the sound' }
                }
            }
        }
        finally { [Threading.Monitor]::Exit($this.Link.Gate) }
        if (!$running) { $this.Settle() }

        [Array]::Fill($Pixels,[Surface]::Night)
        $this.Ink.Pixels = $Pixels
        $this.Ink.Width = $Width
        $this.Ink.Height = $Height
        # On a small surface the host shows the app's name above it.
        if ($this.Head -gt 0) {
            $this.Ink.Text('Kokoroku',24.0,20.0,2.6,1.3,[Surface]::Paper)
            for ([int] $i=0;$i -lt 2;$i++) {
                [int] $shade = [Surface]::Faint
                if ($this.Pressed -eq 11+$i) { $shade = [Surface]::Paper }
                if ($i -eq 0) { $this.Ink.Centered('Settings',$Width-172.0,23.0,1.8,0.85,$shade) }
                else { $this.Ink.Centered('Workspace',$Width-70.0,23.0,1.8,0.85,$shade) }
            }
        }
        if ($this.Screen -eq 1) { $this.DrawText(); return $running }
        if ($this.Screen -eq 2) { $this.DrawVoices(); return $running }
        if ($source.Length -gt 0) {
            [double] $room = $this.Ink.Measure($source,2.0)
            $this.Ink.Text($source,$Width-24.0-$room,14.0+$this.Head,2.0,0.85,[Surface]::Faint)
        }
        if ($big.Length -gt 0) { $this.Ink.Centered($big,$Width*0.5,40.0+$this.Head,12.0,5.0,[Surface]::Accent) }
        if ($this.Notice.Length -gt 0) { $detail = $this.Notice }
        while ($detail.Length -gt 1 -and $this.Ink.Measure($detail,2.0) -gt $Width-40.0) { $detail = $detail.Substring(0,$detail.Length-1) }
        [double] $line = 132.0+$this.Head
        if ($big.Length -eq 0) { $line = 80.0+$this.Head }
        $this.Ink.Centered($caption,$Width*0.5,$line,2.4,1.1,$color)
        if ($detail.Length -gt 0) { $this.Ink.Centered($detail,$Width*0.5,$line+25.0,2.0,0.85,[Surface]::Faint) }
        # The waveform takes what is left between the figures and the text.
        [double] $from = 178.0+$this.Head
        [double] $until = $this.ParagraphTop()-14.0
        $this.Wave($low,$high,($from+$until)*0.5,($until-$from)*0.5-4.0)
        $this.Paragraph($words,$this.ParagraphTop(),$this.ParagraphRows())
        [string[]] $names = [string[]]@('Speak','Text',('Voice: '+$voice),'Copy results','Speed test','Save audio')
        if ($running) { $names[0] = 'Stop' }
        $this.Buttons($names,($source.Length -gt 0))
        return $running
    }
}
