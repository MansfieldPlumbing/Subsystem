# Connect Kokoroku's live generator to the Kokoroku Surface app.
# The caller has loaded Kokoro.LiveSession.ps1 from the Kokoroku repository and
# opened $Live with Open-KokoroLive. In the Android host, run this in its own
# PowerShell tab or worker with the app's link:
#   $link = [Reflection.Assembly]::Load('Pwsh.Surface').GetType('KokorokuLink',$true)::Current
#   Connect-KokorokuLive -Link $link -Live $live -Name 'Live generator'
# It returns when $Until returns true, which is asked between requests.
function Connect-KokorokuLive {
    param([Parameter(Mandatory)] $Link,[Parameter(Mandatory)] $Live,[Parameter(Mandatory)][string] $Name,
        # The generator gives up after waiting 60 seconds, so it is stopped
        # first and started again with the next request.
        [ValidateRange(1,55)][int] $QuietSeconds=45,
        [scriptblock] $Until={ $false })
    $running = $false
    $request = $null
    $quiet = [Diagnostics.Stopwatch]::StartNew()
    $Link.Attach($Name)
    try {
        while (!(& $Until)) {
            $request = $Link.Take(250)
            if (!$request) {
                if ($running -and $quiet.Elapsed.TotalSeconds -ge $QuietSeconds) {
                    $running = $false
                    Wait-KokoroLive $Live -Stop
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
                        elseif ($blocked.Elapsed.TotalSeconds -ge $QuietSeconds) {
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
                    [Threading.Thread]::Sleep(0)
                }
            }
            if ($wanted) { $Link.Finish($request.Id) }
            $request = $null
            $quiet.Restart()
        }
        if ($running) { $running = $false; Wait-KokoroLive $Live -Stop }
    }
    catch {
        if ($request) { $Link.Fail($request.Id,$_.Exception.Message) }
        throw
    }
    finally { $Link.Detach() }
}
