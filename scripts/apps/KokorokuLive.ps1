# Connect Kokoroku's live generator to the Kokoroku Surface app.
# The caller has loaded Kokoro.LiveSession.ps1 from the Kokoroku repository and
# opened $Live with Open-KokoroLive. In the Android host, run this in its own
# PowerShell tab or worker with the app's link:
#   $link = [Reflection.Assembly]::Load('Pwsh.Surface').GetType('KokorokuLink',$true)::Current
#   Connect-KokorokuLive -Link $link -Live $live -Name 'Live generator'
# It returns when $Until returns true, which is asked between requests.
# One generator call runs from the first request until then, through any silence:
# Step-KokoroLive sends a silent span itself when nothing has been said for a
# while, so it has to be called while the app is quiet too.

# The next piece of $Text from $At on, for one front end job, and where the
# piece after it starts. The generator's input takes about 15 seconds of speech at
# once, so long text is cut: at a blank line or the end of a sentence if there is one,
# else at a lesser mark, else between words. Digits and symbols count for more,
# as they are read out as words, and so does the end of a sentence, for its pause.
# Text that fits is passed on whole.
function Get-KokorokuPiece([string] $Text,[int] $At,[int] $Limit=200) {
    $size = 0; $sentence = $mark = $space = 0; $end = $Text.Length
    for ($i=$At; $i -lt $Text.Length; $i++) {
        $letter = $Text[$i]
        $size += if ([char]::IsLetter($letter) -or [char]::IsWhiteSpace($letter) -or ".,;:!?'`"()-".Contains($letter)) { 1 } else { 6 }
        if ($size -gt $Limit) {
            $end = if ($sentence) { $sentence } elseif ($mark) { $mark } elseif ($space) { $space } else { [Math]::Max($i,$At+1) }
            break
        }
        if (![char]::IsWhiteSpace($letter)) { continue }
        $space = $i+1
        # A blank line ends a piece as soon as something has been said.
        if ($letter -eq "`n") {
            $next = $i+1
            while ($next -lt $Text.Length -and $Text[$next] -ne "`n" -and [char]::IsWhiteSpace($Text[$next])) { $next++ }
            if ($next -lt $Text.Length -and $Text[$next] -eq "`n") { $end = $next+1; break }
        }
        $before = $i-1
        while ($before -ge $At -and "'`")]`u{2019}`u{201D}".Contains($Text[$before])) { $before-- }
        if ($before -lt $At) { continue }
        if (".!?`u{2026}".Contains($Text[$before])) {
            # The point of Mr. or of an initial ends nothing.
            $word = $before
            while ($word -gt $At -and [char]::IsLetter($Text[$word-1])) { $word-- }
            $word = $Text.Substring($word,$before-$word)
            if ($Text[$before] -cne '.' -or $word -cnotmatch '^(\p{Lu}|Mr|Mrs|Ms|Dr|Prof|Rev|St|Gen|Col|Capt|Lt|Sgt|Gov|Sen|vs|etc)$') { $sentence = $i+1; $size += 8 }
        }
        elseif (",;:`u{2013}`u{2014}".Contains($Text[$before])) { $mark = $i+1 }
    }
    $words = $Text.Substring($At,$end-$At).Split([char[]]$null,[StringSplitOptions]::RemoveEmptyEntries)
    [pscustomobject]@{ Text=($words -join ' '); Next=$end }
}

# The most ticks (80 a second) one piece may have. The input holds 2048 and may
# still have 447 of them waiting for more speech before it can hand any over.
$KokorokuPieceTicks = 1600

function Connect-KokorokuLive {
    param([Parameter(Mandatory)] $Link,[Parameter(Mandatory)] $Live,[Parameter(Mandatory)][string] $Name,
        # How long the app may leave the sound untaken. The generator is not
        # stepped meanwhile and gives up after 60 seconds, of which up to 30 can
        # have passed already.
        [ValidateRange(1,25)][int] $StallSeconds=20,
        [scriptblock] $Until={ $false },
        # What people who report results should name: versions and settings.
        [string] $About='',
        # Voice ids and the names to show, in order. The app offers these.
        [Collections.IDictionary] $Voices=([ordered]@{af_heart='Heart'}))
    $running = $false
    # Older sessions only have the first voice and cannot be told another.
    $canChoose = (Get-Command Add-KokoroLiveText).Parameters.ContainsKey('Voice')
    if (!$canChoose) { $first = @($Voices.Keys)[0]; $Voices = [ordered]@{$first=$Voices[$first]} }
    $request = $null
    $Link.Describe($About)
    $Link.SetVoices([string[]]@($Voices.Keys),[string[]]@($Voices.Values))
    $Link.Attach($Name)
    try {
        while (!(& $Until)) {
            $request = $Link.Take($(if ($running) { 10 } else { 250 }))
            if (!$request) {
                if ($running) {
                    while (Step-KokoroLive $Live) { }
                    $Live.Sound.Clear()
                }
                continue
            }
            if (!$running) { Start-KokoroLive $Live; $running = $true }
            # The first voice is the session's own and needs no name.
            $chosen = if ($request.Voice -cne @($Voices.Keys)[0]) { @{Voice=$request.Voice} } else { @{} }
            $text = $request.Text
            $at = $pieces = $skipped = 0
            $before = @{}
            foreach ($figure in 'FrontMs','LevelMs','PackMs','DspWaitMs') { $before[$figure] = [double]$Live[$figure] }
            $wanted = $true
            while ($wanted) {
                # A few pieces ahead keep every worker busy, however long the text is.
                while ($at -lt $text.Length -and $Live.Waiting.Count -lt 6) {
                    $piece = Get-KokorokuPiece $text $at
                    $at = $piece.Next
                    if ($piece.Text -match '[\p{L}\p{N}]') { Add-KokoroLiveText $Live $piece.Text @chosen; $pieces++ }
                }
                # One piece the front end refuses must not end the session.
                while ($Live.Waiting.Count -and $Live.Waiting.Peek().Error) {
                    $failed = $Live.Waiting.Dequeue()
                    # The input was already promised this piece and takes no other
                    # until it forgets it, with what it had not handed over yet.
                    if ($failed['Planned']) { $Live.Feed.Drop(); $Live.Asked = [Math]::Min($Live.Asked,$Live.Feed.Sets) }
                    $Link.Skip($request.Id,$failed.Error)
                    $skipped++
                }
                if ($at -lt $text.Length -and !$Live.Waiting.Count) { continue }
                # Only the front end knows how long a piece comes out. One too long
                # for the input is cut again, before the session has seen it.
                $next = if ($Live.Waiting.Count) { $Live.Waiting.Peek() }
                $known = !$next -or $next.Error -or $next['F0']
                if ($next -and !$next.Error -and $next['F0'] -and !$next['Planned'] -and $next.F0.Length -gt $KokorokuPieceTicks) {
                    $limit = if ($next['Limit']) { $next.Limit -shr 1 } else { 100 }
                    $later = $Live.Waiting.ToArray()
                    $Live.Waiting.Clear()
                    if ($limit -lt 6) {
                        $Link.Skip($request.Id,'A piece came out longer than the generator takes at once')
                        $skipped++
                    }
                    else {
                        $pieces--
                        for ($from=0; $from -lt $next.Text.Length; ) {
                            $piece = Get-KokorokuPiece $next.Text $from $limit
                            $from = $piece.Next
                            if ($piece.Text -match '[\p{L}\p{N}]') { Add-KokoroLiveText $Live $piece.Text @chosen; $pieces++ }
                        }
                        foreach ($job in $Live.Waiting) { $job['Limit'] = $limit }
                    }
                    for ($i=1; $i -lt $later.Length; $i++) { $Live.Waiting.Enqueue($later[$i]) }
                    continue
                }
                try {
                    if ($known) { $worked = Step-KokoroLive $Live }
                    else {
                        # Its length may become known at any moment: kept out of sight.
                        $later = $Live.Waiting
                        $Live.Waiting = [Collections.Generic.Queue[object]]::new()
                        try { $worked = Step-KokoroLive $Live -Hold } finally { $Live.Waiting = $later }
                    }
                }
                catch {
                    # Refused since the check above.
                    if ($Live.Waiting.Count -and $Live.Waiting.Peek().Error) { continue }
                    throw
                }
                foreach ($piece in $Live.Sound) {
                    $sent = 0
                    $count = $piece.Length -shr 1
                    $blocked = [Diagnostics.Stopwatch]::StartNew()
                    while ($wanted -and $sent -lt $count) {
                        $took = $Link.OfferPcm16($request.Id,$piece,$sent,$count-$sent,100)
                        if ($took -lt 0) { $wanted = $false }
                        elseif ($took) { $sent += $took; $blocked.Restart() }
                        elseif ($blocked.Elapsed.TotalSeconds -ge $StallSeconds) {
                            $Link.Fail($request.Id,'Nothing was playing the sound')
                            $wanted = $false
                        }
                    }
                    if (!$wanted) { break }
                }
                $Live.Sound.Clear()
                if ($wanted) { $wanted = $Link.IsWanted($request.Id) }
                if (!$wanted) { Clear-KokoroLive $Live; break }
                if (!$worked) {
                    if (!$Live.Waiting.Count -and $Live.Feed.Flushed -and !$Live.Feed.Ready() -and $Live.Taken -eq $Live.Feed.Next) { break }
                    foreach ($one in $Live.Crew) { if ($one.Working.IsCompleted) { throw 'A front end worker stopped' } }
                    # Until a worker is done, or a millisecond: the processors are the front end's.
                    if ($Live.Wake) { [void]$Live.Wake.WaitOne(1) } else { [Threading.Thread]::Sleep(0) }
                }
            }
            $figures = foreach ($figure in 'FrontMs','LevelMs','PackMs','DspWaitMs') { "$figure $(([double]$Live[$figure]-$before[$figure]).ToString('F1',[Globalization.CultureInfo]::InvariantCulture))" }
            $Link.Note($request.Id,"$pieces pieces, $($figures -join ', ')")
            if ($wanted) {
                if (!$pieces) { $Link.Fail($request.Id,'There is nothing to say in this text') }
                elseif ($skipped -eq $pieces) { $Link.Fail($request.Id,'The front end could not read this text') }
                else { $Link.Finish($request.Id) }
            }
            $request = $null
        }
        if ($running) { $running = $false; Wait-KokoroLive $Live -Stop }
    }
    catch {
        if ($request) { $Link.Fail($request.Id,$_.Exception.Message) }
        throw
    }
    finally { $Link.Detach() }
}
