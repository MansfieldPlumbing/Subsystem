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
function Connect-KokorokuLive {
    param([Parameter(Mandatory)] $Link,[Parameter(Mandatory)] $Live,[Parameter(Mandatory)][string] $Name,
        # How long the app may leave the sound untaken. The generator is not
        # stepped meanwhile and gives up after 60 seconds, of which up to 30 can
        # have passed already.
        [ValidateRange(1,25)][int] $StallSeconds=20,
        [scriptblock] $Until={ $false })
    $running = $false
    $request = $null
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
            Add-KokoroLiveText $Live $request.Text
            $wanted = $true
            while ($wanted) {
                $worked = Step-KokoroLive $Live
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
                    [Threading.Thread]::Sleep(0)
                }
            }
            if ($wanted) { $Link.Finish($request.Id) }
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
