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
    # A speed test discards the samples as they arrive, so playback cannot
    # hold the generator back.
    [bool] $Silent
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

    # Positions count samples from the start of the request and never wrap.
    [float[]] $Ring
    [long] $Written
    [long] $Released

    [long] $RequestedAt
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
        $this.Ring = [float[]]::new(12*24000)
        $this.Lows = [float[]]::new(1024)
        $this.Highs = [float[]]::new(1024)
    }

    static [double] Milliseconds([long] $From,[long] $To) {
        return ($To-$From)*1000.0/[Diagnostics.Stopwatch]::Frequency
    }

    # ---- Generator side: call these from the generator's own thread.

    [void] Attach([string] $Name) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            $this.Generator = $Name
            $this.Failure = ''
            [Threading.Monitor]::PulseAll($this.Gate)
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Detach() {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if ($this.Active -and !$this.Ended) { $this.Failure = 'The generator disconnected' }
            $this.Generator = ''
            $this.Active = $false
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
            $this.Written += $take
            if ($silent) { $this.Released = $this.Written }
            $this.LastArrivalAt = [Diagnostics.Stopwatch]::GetTimestamp()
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
            if ($this.Request.Silent -or $this.Written -eq 0) { $this.Active = $false }
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    [void] Fail([int] $Id,[string] $Message) {
        [Threading.Monitor]::Enter($this.Gate)
        try {
            if (!$this.Owns($Id)) { return }
            $this.Failure = $Message
            $this.Active = $false
        }
        finally { [Threading.Monitor]::Exit($this.Gate) }
    }

    # ---- App side. Say also works from a PowerShell tab.

    [bool] Say([string] $Text) { return $this.Ask($Text,$false) }
    [bool] Test([string] $Text) { return $this.Ask($Text,$true) }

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

    [void] Open([string] $Text,[bool] $Silent) {
        $this.Cancel()
        $this.NextId++
        $next = [KokorokuRequest]::new()
        $next.Id = $this.NextId
        $next.Text = $Text
        $next.Silent = $Silent
        $this.Request = $next
        $this.Taken = $false
        $this.Active = $true
        $this.Ended = $false
        $this.Failure = ''
        $this.Written = 0L
        $this.Released = 0L
        $this.FirstPlayedAt = 0L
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
        $this.StoppedId = 0
        # Only a generator that is still working has anything to stop.
        if ($this.Taken -and !$this.Ended) {
            $this.StoppedId = $this.Request.Id
            $this.StopSeenAt = 0L
            $this.StoppedAt = [Diagnostics.Stopwatch]::GetTimestamp()
        }
        [Threading.Monitor]::PulseAll($this.Gate)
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
            if (!$Link.Active -or $Link.Request.Silent) { return 0 }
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

# Antialiased single-stroke lettering. Each line is a character followed by
# column and row digits. Capitals span rows 0 to 6 and descenders reach row 8.
class KokorokuInk {
    static [string] $Strokes = 'A0602204246;0444|B06003041423303;3344453606|C4130100105163645|D06003041453606|E40000646;0333|F400006;0333|G4130100105163645434323|H0006;4046;0343|I0006|J4045361605|K0006;4003;0346|L000646|M0600234046|N06004640|O103041453616050110|P06003041423303|Q103041453616050110;2446|R06003041423303;2346|S413010010213334445361605|T0040;2026|U000516364540|V002640|W0016233640|X0046;4006|Y002340;2326|Z00400646|0103041453616050110|1011016|201103041420646|301103041423313;334445361605|436300444|5400002324345361605|6413010010516364544331304|7004016|8103041423313020110;334445361605041333|9051636454130100102133342|a12324346;441405163645|b0006;0312324345361605|c4332120305163645|d4046;4332120305163645|e04444332120305163645|f30201116;0222|g4247381807;4332120305163645|h0006;0312324346|i0206;0000|j22271808;2020|k0006;3204;1336|l0006|m0602;03122326;23324346|n0602;0312324346|o123243453616050312|p0208;0312324345361605|q4248;4332120305163645|r0602;031232|s43321203143445361605|t10152636;0232|u0205163645;4246|v022642|w0216233642|x0246;4206|y0226;4218|z02420646|.0606|,0607|''0001|-0333|!0004;0606|?01103041422324;2626|:0303;0606|/4006|+2125;0343'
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
        if ($code -ge 128 -or $null -eq $this.Glyphs[$code]) { return 63 }
        return $code
    }

    [double] Measure([string] $Text,[double] $Unit) {
        [double] $total = 0.0
        for ([int] $i=0;$i -lt $Text.Length;$i++) {
            if ($Text[$i] -eq [char]' ') { $total += 3.0 }
            else { $total += $this.Widths[$this.Glyph($Text[$i])]+1.8 }
        }
        return [Math]::Max(0.0,$total-1.8)*$Unit
    }

    # X and Y locate the top left of the capitals. Unit is one grid step.
    [void] Text([string] $Text,[double] $X,[double] $Y,[double] $Unit,[double] $Radius,[int] $Color) {
        [double] $pen = $X
        for ([int] $i=0;$i -lt $Text.Length;$i++) {
            if ($Text[$i] -eq [char]' ') { $pen += 3.0*$Unit; continue }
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

    [KokorokuLink] $Link
    [KokorokuPlayer] $Player
    [KokorokuInk] $Ink
    [string[]] $Texts
    [int] $Chosen
    [int] $Pressed
    [double] $Unheard
    # What the speaker is taken to have reached, in samples of request HeardId.
    [int] $HeardId
    [double] $Heard
    [long] $HeardAt

    Surface() {
        $this.Link = [KokorokuLink]::Current
        $this.Player = [KokorokuPlayer]::new()
        $this.Ink = [KokorokuInk]::new()
        $this.Texts = [string[]]@(
            'Hello. This voice is being made on this phone, right now, with nothing sent to the cloud.',
            'Yes, of course.',
            'The rain had stopped by the time we reached the harbor. Boats knocked softly against the wood, and somewhere above us a window opened. Are you coming up, she called, or do you plan to stand there all night?'
        )
    }

    [string[]] Labels() { return [string[]]@('Kokoroku','Speak','Stop','Speed test','Next text') }

    [void] Input([int] $Command) {
        if ($Command -eq 1) { [void]$this.Link.Say($this.Texts[$this.Chosen]) }
        elseif ($Command -eq 2) { $this.Link.Stop() }
        elseif ($Command -eq 3) { [void]$this.Link.Test($this.Texts[$this.Chosen]) }
        elseif ($Command -eq 4) { $this.Chosen = ($this.Chosen+1) % $this.Texts.Length }
    }

    [int] Hit([double] $X,[double] $Y) {
        if ($Y -lt 428.0 -or $Y -ge 492.0 -or $X -lt 20.0 -or $X -ge 492.0) { return 0 }
        return 1+[Math]::Min(2,[int][Math]::Floor(($X-20.0)/157.4))
    }

    [void] Pointer([int] $Phase,[int] $Id,[double] $X,[double] $Y,[long] $TimeMs) {
        if ($Phase -eq 3) {
            $this.Pressed = 0
            # The host sends -1 when the view closes or pauses.
            if ($Id -eq -1) { $this.Link.Stop() }
            return
        }
        [int] $button = $this.Hit($X,$Y)
        if ($Phase -eq 0) {
            $this.Pressed = $button
            # Stop acts on touch rather than on release.
            if ($button -eq 1 -and $this.Link.Active) {
                $this.Link.Stop()
                $this.Pressed = 0
            }
        }
        elseif ($Phase -eq 1) {
            [int] $held = $this.Pressed
            $this.Pressed = 0
            if ($held -eq 0 -or $held -ne $button) { return }
            if ($button -eq 1) { $this.Input(1) }
            else { $this.Input($button+1) }
        }
    }

    # Space or Enter speaks and stops, S tests speed, N changes the text.
    [bool] Key([int] $Code,[int] $Action,[int] $Meta) {
        if ($Code -ne 62 -and $Code -ne 66 -and $Code -ne 47 -and $Code -ne 42) { return $false }
        if ($Action -ne 0) { return $true }
        if ($Code -eq 47) { $this.Input(3) }
        elseif ($Code -eq 42) { $this.Input(4) }
        elseif ($this.Link.Active) { $this.Input(2) }
        else { $this.Input(1) }
        return $true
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
        for ([int] $i=0;$i -lt $count;$i++) {
            [double] $top = $Middle-0.7-[Math]::Sqrt([Math]::Min(1.0,[double]$High[$i]))*$Reach
            [double] $bottom = $Middle+0.7+[Math]::Sqrt([Math]::Min(1.0,-[double]$Low[$i]))*$Reach
            # Older sound fades towards the left.
            [double] $light = 0.25+0.75*($i+1)/$count
            [int] $last = [int][Math]::Ceiling($bottom)
            for ([int] $y=[int][Math]::Floor($top);$y -lt $last;$y++) {
                [double] $cover = [Math]::Min($bottom,$y+1.0)-[Math]::Max($top,[double]$y)
                $this.Ink.Blend($y*$this.Ink.Width+24+$i,[Surface]::Accent,$cover*$light)
            }
        }
    }

    static [string] Number([double] $Value,[string] $Format) {
        return $Value.ToString($Format,[Globalization.CultureInfo]::InvariantCulture)
    }

    [void] Paragraph([string] $Text,[int] $Top,[int] $Lines) {
        [string] $line = ''
        [int] $row = 0
        foreach ($word in $Text.Split([char]' ')) {
            [string] $longer = $word
            if ($line.Length -gt 0) { $longer = $line+' '+$word }
            if ($line.Length -gt 0 -and $this.Ink.Measure($longer,2.0) -gt 440.0) {
                if ($row -eq $Lines-1) { $line += '...'; break }
                $this.Ink.Text($line,24.0,$Top+$row*23.0,2.0,0.85,[Surface]::Paper)
                $row++
                $longer = $word
            }
            $line = $longer
        }
        $this.Ink.Text($line,24.0,$Top+$row*23.0,2.0,0.85,[Surface]::Paper)
    }

    [bool] Frame([int[]] $Pixels,[int] $Width,[int] $Height,[double] $Seconds) {
        if ($Width -ne 512 -or $Height -ne 512) { throw [ArgumentException]::new('Kokoroku draws a 512 by 512 surface') }
        [string] $big = ''
        [string] $caption = 'Ready'
        [string] $detail = ''
        [string] $text = $this.Texts[$this.Chosen]
        [string] $source = ''
        [int] $color = [Surface]::Paper
        [bool] $running = $false
        [bool] $testing = $false
        [float[]] $low = [float[]]::new(464)
        [float[]] $high = [float[]]::new(464)
        [Threading.Monitor]::Enter($this.Link.Gate)
        try {
            # Leave the processor to the generator during a speed test.
            if ($this.Link.Active -and $this.Link.Request.Silent) { [void][Threading.Monitor]::Wait($this.Link.Gate,33) }
            $source = $this.Link.Generator
            $running = $this.Link.Active
            [KokorokuRequest] $request = $this.Link.Request
            if ($null -ne $request) { $testing = $request.Silent }
            if ($running) { $text = $request.Text }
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
            elseif (!$running -and $this.Link.StoppedId -eq $request.Id) {
                $caption = 'Stopping'
                if ($this.Link.StopSeenAt -gt 0L) {
                    $big = [Surface]::Number([KokorokuLink]::Milliseconds($this.Link.StoppedAt,$this.Link.StopSeenAt),'F0')+' ms'
                    $caption = 'from Stop until the generator stopped'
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

        [Array]::Fill($Pixels,[Surface]::Night)
        $this.Ink.Pixels = $Pixels
        $this.Ink.Width = $Width
        $this.Ink.Height = $Height
        # The host already shows the app's name above the surface.
        if ($source.Length -gt 0) {
            [double] $room = $this.Ink.Measure($source,2.0)
            $this.Ink.Text($source,488.0-$room,20.0,2.0,0.85,[Surface]::Faint)
        }
        if ($big.Length -gt 0) { $this.Ink.Centered($big,256.0,50.0,13.0,5.5,[Surface]::Accent) }
        [double] $line = 150.0
        if ($big.Length -eq 0) { $line = 92.0 }
        $this.Ink.Centered($caption,256.0,$line,2.4,1.1,$color)
        if ($detail.Length -gt 0) { $this.Ink.Centered($detail,256.0,$line+27.0,2.0,0.85,[Surface]::Faint) }
        $this.Wave($low,$high,264.0,62.0)
        $this.Paragraph($text,344,3)
        [string[]] $names = [string[]]@('Speak','Speed test','Next text')
        if ($running) { $names[0] = 'Stop' }
        for ([int] $i=0;$i -lt 3;$i++) {
            [int] $fill = [Surface]::Panel
            if ($i -eq 0) { $fill = [Surface]::Accent }
            if ($source.Length -eq 0 -and $i -lt 2) { $fill = [Surface]::Panel }
            if ($this.Pressed -eq $i+1) { $fill = [Surface]::Faint }
            [int] $x = 20+$i*158
            $this.Ink.Box($x,428,156,64,$fill)
            [int] $label = [Surface]::Paper
            if ($fill -eq [Surface]::Accent) { $label = [Surface]::Night }
            if ($source.Length -eq 0 -and $i -lt 2) { $label = [Surface]::Faint }
            $this.Ink.Centered($names[$i],$x+78.0,453.0,2.4,1.1,$label)
        }
        return $running
    }
}
