using module ./Console.psm1
using module ./Shell.psm1

class ConsoleTab : ShellTab {
    [ConsoleModel] $Model
    [hashtable] $Session
    [string] $ProfileMarker
    [string] $ProfileId = 'PowerShell'
    [IO.FileInfo] $Script
    [bool] Busy() { return $null -ne $this.Session.Invocation }
    [void] Close() { Close-ConsoleSession $this.Session }
}

class CanvasTab : ShellTab {
    [hashtable] $App
    [string] $Failure
    [void] Close() {
        if ($this.App.Surface) {
            $this.App.Surface.Pointer.Invoke(3,-1,0,0,0)
            $this.App.Surface.Detach()
            if ($this.App.StopAudio) { & $this.App.StopAudio $this.App.State }
            Remove-CanvasPixels $this.App.State.Buffer
        }
        elseif ($this.App['Close'] -is [scriptblock]) {
            $close=$this.App.Close
            $this.App.Close=$null
            $null=& $close $this.App.State
        }
    }
}

function Close-SurfaceAudio($State) {
    $output=$State.Audio
    $State.Audio=$null
    $State.AudioOffset=0
    $State.AudioFrames=0
    if ($output) {
        try {
            Write-AndroidLog ("SURFACE audio closing written={0} read={1} xruns={2}" -f $output.FramesWritten(),$output.FramesRead(),$output.XRunCount())
        } finally { $output.Dispose() }
    }
}
# Moves one batch of the app's sound to the speaker, or closes the stream when
# the app has nothing going on.
function Update-SurfaceAudio($State) {
    if ($state.Session.ReadAudioPcm16 -and !$state.AudioFailed) {
        try {
            if (!$state.Animating) {
                Close-SurfaceAudio $state
            } else {
                if (!$state.Audio) {
                    if (!$state.AudioSamples) { $state.AudioSamples=[int16[]]::new(4096) }
                    $state.Audio=New-AudioOutput -Channels 2 -Format Pcm16 -SampleRate 44100 -CapacityFrames 4096 -Usage 14
                    if ($state.Audio.Rate -ne 44100) { throw 'Surface requires 44100 Hz output.' }
                    Write-AndroidLog ("SURFACE audio negotiated rate={0} channels={1} format={2}" -f $state.Audio.Rate,$state.Audio.Channels,$state.Audio.Format)
                }
                # Preserve the unwritten part of each interleaved frame batch.
                if ($state.AudioOffset -eq $state.AudioFrames) {
                    $state.AudioOffset=0
                    $state.AudioFrames=$state.Session.ReadAudioPcm16.Invoke($state.AudioSamples,2048)
                    if ($state.AudioFrames -lt 0 -or $state.AudioFrames -gt 2048) { throw 'Surface returned an invalid audio frame count.' }
                }
                if ($state.AudioFrames -gt $state.AudioOffset) {
                    $remaining=$state.AudioFrames-$state.AudioOffset
                    $written=$state.Audio.Write($state.AudioSamples,$state.AudioOffset,$remaining)
                    if ($written -lt 0 -or $written -gt $remaining) { throw "AAudio write returned $written" }
                    $state.AudioOffset+=$written
                }
            }
        } catch {
            $reason=$_.Exception.Message
            $state.AudioFailed=$true
            try { Close-SurfaceAudio $state } catch { Write-AndroidLog 'Surface audio disposal failed' }
            Write-AndroidLog ('Surface audio unavailable: '+$reason)
        }
    }
}
# Keeps the sound going while another tab is in front. Returns false once the
# app has finished. The app is asked for a frame now and then, because that is
# how it says so. Nobody sees that frame.
function Update-BackgroundSurface($State) {
    $State.Ticks++
    if ($State.Ticks % 16 -eq 0) { $State.Animating=$State.Session.Draw([Diagnostics.Stopwatch]::GetTimestamp()) }
    Update-SurfaceAudio $State
    return $State.Animating
}

# One text per app, in the directory Android never copies to a backup, since it
# is whatever the user typed. HOME is files/home.
function Get-SurfaceTextPath($App) {
    if (!$env:HOME) { throw 'There is no private directory' }
    [IO.Path]::GetFullPath("$env:HOME/../../no_backup/$($App.Labels.Invoke()[0] -creplace '[^A-Za-z0-9]','').txt")
}

# Does what a packaged app asks of its tab. An app asks by itself, so only small
# reversible things are here: nothing is sent, and reading the clipboard or a
# document follows the user's own tap on the app.
function Invoke-SurfaceRequest($State) {
    $app=$State.Session
    if (!$app.Request -or !$app.Answer) { return }
    # Bounded, so an app that keeps asking cannot hold the activity thread.
    for ($i=0;$i -lt 8;$i++) {
        $want=$app.Request.Invoke()
        if (!$want) { return }
        $kind,$text=$want.Split("`n",2)
        try {
            switch -CaseSensitive ($kind) {
                'full' { $State.Full=$true; Request-WindowDraw }
                'settings' { Switch-ConsoleTab 4 }
                'workspace' { Show-ShellTabs }
                'keyboard' { Show-ShellKeyboard }
                'hide' { Hide-ShellKeyboard }
                'paste' { $app.Answer.Invoke('insert',(Get-AndroidClipboard)) }
                'copy' { Set-AndroidClipboard -Text $text; $app.Answer.Invoke('copied','') }
                'device' { $app.Answer.Invoke('device',"App build: $($app.Labels.Method.Module.ModuleVersionId)`n$(Get-AndroidDeviceSummary)") }
                'conditions' { $app.Answer.Invoke('conditions',(Get-AndroidConditionSummary)) }
                'run' { Start-SurfaceScript $text }
                'keep' {
                    $path=Get-SurfaceTextPath $app
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                    [IO.File]::WriteAllText("$path.new",$text)
                    [IO.File]::Move("$path.new",$path,$true)
                }
                'kept' {
                    $path=Get-SurfaceTextPath $app
                    $app.Answer.Invoke('kept',$(if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path) } else { '' }))
                }
                { $_ -cin 'open','create' } {
                    $answer=$app.Answer
                    $done={
                        param($result,$value)
                        $answer.Invoke($result,$value)
                        Request-WindowDraw
                    }.GetNewClosure()
                    if ($kind -ceq 'open') { Open-AndroidTextDocument -OnComplete $done }
                    else { New-AndroidDocument -Name $text -OnComplete $done }
                }
                default { throw "This host does not know '$kind'." }
            }
        }
        catch { $app.Answer.Invoke('failed',$_.Exception.GetBaseException().Message) }
    }
}
function Open-SurfaceTab([ShellTabs] $Tabs,$Session) {
    if (!$Session) { $Session=$Tabs.Surface }
    $session=$Session
    if (!$session) { throw 'No packaged surface application' }
    foreach ($item in $Tabs.Items) {
        if ($item -is [CanvasTab] -and $item.App.Surface -eq $session) { $Tabs.Select($item); return }
    }
    $view=[CanvasTab]::new()
    $view.Caption=$session.Labels.Invoke()[0]
    $view.App=@{
        Surface=$session
        State=@{Session=$session;Buffer=@{};Scale=0.0;Full=$false;Background=$false;Ticks=0;Animating=$false;Down=$false;Audio=$null;AudioSamples=$null;AudioOffset=0;AudioFrames=0;AudioFailed=$false}
        StopAudio={
            param($state)
            Close-SurfaceAudio $state
        }
        Draw={
            param($state,$canvas,$width,$height)
            $side=[Math]::Min([double]$width,[double]$height)
            if ($state.Full) {
                # 512 pixels across the shorter side, and as many as fit along the other.
                $state.Scale=$side/512
                $state.Session.Resize([Math]::Clamp([int][Math]::Floor($width/$state.Scale+0.001),512,2048),[Math]::Clamp([int][Math]::Floor($height/$state.Scale+0.001),512,2048))
            }
            else { $state.Scale=$side/$state.Session.Width }
            $state.Left=($width-$state.Session.Width*$state.Scale)*0.5
            $state.Top=($height-$state.Session.Height*$state.Scale)*0.5
            $state.Animating=$state.Session.Draw([Diagnostics.Stopwatch]::GetTimestamp())
            Update-SurfaceAudio $state
            Move-CanvasOrigin $canvas $state.Left $state.Top
            Add-CanvasPixels $canvas $state.Buffer $state.Session.Pixels $state.Session.Width $state.Scale -Height $state.Session.Height
            Invoke-SurfaceRequest $state
        }
        Input={
            param($state,$event,$x,$y)
            if ($event.Type -eq 'key') {
                $used=$state.Session.Key.Invoke($event.KeyCode,$event.Action,$event.MetaState)
                # A key the app leaves alone arrives as the character it types.
                if (!$used -and $state.Session.Answer -and $event.Action -eq 0 -and $event.Unicode -ge 32 -and !($event.MetaState -band 0x1000)) {
                    $state.Session.Answer.Invoke('insert',[char]::ConvertFromUtf32($event.Unicode))
                    $used=$true
                }
                Invoke-SurfaceRequest $state
                return $used
            }
            if ($state.Scale -le 0) { return $false }
            $action=$event.Action
            if ($event.Pointers -gt 1) { $action=3 }
            $px=($x-$state.Left)/$state.Scale
            $py=($y-$state.Top)/$state.Scale
            if ($action -eq 0) {
                $state.Down=$px -ge 0 -and $py -ge 0 -and $px -lt $state.Session.Width -and $py -lt $state.Session.Height
            }
            if (!$state.Down -or $action -notin 0,1,2,3) { return $false }
            $state.Session.Pointer.Invoke($action,0,$px,$py,[Environment]::TickCount64)
            if ($action -in 1,3) { $state.Down=$false }
            Invoke-SurfaceRequest $state
            return $true
        }
    }
    $session.Attach(512,512)
    $Tabs.Add($view)
    if ($session.Answer) {
        $session.Answer.Invoke('ready','')
        Invoke-SurfaceRequest $view.App.State
    }
}

class TerminalTab : ShellTab {
    [string] $ProfileId
    [ConsoleModel] $Model
    [hashtable] $Pty
    [bool] Busy() { return !$this.Pty.Exited }
    [void] Close() { Stop-PwshPty $this.Pty }
}

function Receive-ShellTabs([ShellTabs] $Tabs) {
    $pending = $false
    foreach ($tab in $Tabs.Items) {
        if ($tab -isnot [ConsoleTab] -or -not $tab.Busy()) { continue }
        if (Receive-ConsoleSubmission $tab.Session $tab.Model) {
            $tab.Attention = $tab -ne $Tabs.Active
            $tab.Model.SetPrompt('PS> ')
            if ($tab.ProfileMarker) {
                [IO.File]::Delete($tab.ProfileMarker)
                $tab.ProfileMarker = $null
            }
        }
        else { $pending = $true }
    }
    return $pending
}

function New-ShellTabs([string] $Directory) {
    if ($Directory) { return [ShellTabs]::Open($Directory) }
    return [ShellTabs]::new()
}

function Add-TerminalTab {
    param([ShellTabs] $Tabs, [string] $Name, [string[]] $ArgumentList = @())
    $tab = [TerminalTab]::new()
    $tab.Caption = $Name
    $tab.ProfileId = "pty/$Name"
    $tab.Model = New-ConsoleModel 80 24
    $tab.Model.StartTerminal()
    $tab.Pty = Start-PwshPty -Name $Name -ArgumentList $ArgumentList -Columns 80 -Rows 24
    try { $Tabs.Add($tab) }
    catch { $tab.Close(); throw }
}

# An app that declares a Settings function in its script gets its saved values when it opens, and the
# Settings page draws the same contract. The script returns that function as Settings, closed over its state.
function Initialize-AppSettings([hashtable] $App, [IO.FileInfo] $Script) {
    if ($App['Settings'] -isnot [scriptblock] -or !(Get-Command Get-ShellSettings -ErrorAction Ignore)) { return }
    $owner = $Script.Name.Substring(0,$Script.Name.IndexOf('.'))
    $contract = Get-ShellSettings $Script.FullName $owner
    if (!$contract) { return }
    $App.Contract = $contract
    if (!$global:Profiles) { return }
    $values = Get-ShellSettingValues $global:Profiles $contract
    if ($contract.Invocation($values) -cne 'Settings') {
        $arguments = ConvertTo-ShellSettingArguments $contract $values
        $null = & $App.Settings @arguments
    }
}

function Add-ConsoleTab {
    param([ShellTabs] $Tabs, [hashtable] $Options = @{}, [string] $ProfilePath, [IO.FileInfo] $Script)
    if ($Script) {
        $Script.Refresh()
        if (!$Script.Exists -or $Script.LinkTarget -or $Script.Directory.LinkTarget -or $Script.Extension -cne '.ps1') {
            throw 'App is unavailable. Reopen the menu.'
        }
    }
    $stock = $Script -and $env:PWSH_APP_SCRIPTS -and $Script.Directory.FullName -ceq [IO.Path]::TrimEndingDirectorySeparator($env:PWSH_APP_SCRIPTS)
    if ($stock -and $Script.Name -ceq 'Cube.ps1') {
        $session = & $Script.FullName
        Open-SurfaceTab $Tabs $session
        return
    }
    if ($Script -and ($Script.Name.EndsWith('.canvas.ps1',[StringComparison]::Ordinal) -or ($stock -and $Script.Name -ceq 'Notepad.ps1'))) {
        $view = [CanvasTab]::new()
        $view.Caption = if ($stock) { $Script.BaseName } else { $Script.Name.Substring(0,$Script.Name.Length-11) }
        $view.App = & $Script.FullName
        if ($view.App.Draw -isnot [scriptblock] -or $view.App.Input -isnot [scriptblock]) {
            throw 'Canvas apps must provide Draw and Input handlers.'
        }
        if ($view.App['Close'] -and $view.App.Close -isnot [scriptblock]) {
            throw 'Canvas app Close handler must be a scriptblock.'
        }
        if ($view.App.Caption -is [scriptblock]) { $view.Caption = & $view.App.Caption $view.App.State }
        Initialize-AppSettings $view.App $Script
        $Tabs.Add($view)
        return
    }
    $tab = [ConsoleTab]::new()
    $cols = if ($Tabs.Active -is [ConsoleTab]) { $Tabs.Active.Model.GetCols() } else { 80 }
    $tab.Model = New-ConsoleModel $cols 24
    $tab.Session = @{ Options=$Options; ProfilePath=$ProfilePath; Closing=$false; Invocation=$null }
    try {
        if ($Script) {
            $tab.Script = $Script
            $tab.Caption = [IO.Path]::GetFileNameWithoutExtension($Script.Name)
            $tab.Model.SetPrompt('Running> ')
            Start-ConsoleSubmission $tab.Session -ProfilePath $Script.FullName -Width $cols
        }
        $Tabs.Add($tab)
        if (!$Script) { $tab.Caption = "PowerShell $($tab.Id)" }
    }
    catch { Close-ConsoleSession $tab.Session; throw }
}

# The UI owns the model. The worker owns PowerShell execution and writes to
# PowerShell's synchronized output buffers. Only the UI drains them.
# Empty PowerShell tabs can be edited and closed before a provider is needed.
function Initialize-ConsoleWorker($Session) {
    if ($Session.Runspace) { return }
    if ($Session.Closing) { throw 'The console session is closed.' }
    $options = $Session.Options
    $worker = New-ConsoleSession @options
    try {
        if ($Session.ProfilePath) { $worker.Runspace.SessionStateProxy.SetVariable('PROFILE',$Session.ProfilePath) }
        foreach ($key in $worker.Keys) { $Session[$key] = $worker[$key] }
    }
    catch { Close-ConsoleSession $worker; throw }
}

function New-ConsoleSession {
    param([string] $NativeModulePath, [hashtable] $NativeBindings)
    $state = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
    $runspace = [runspacefactory]::CreateRunspace($state)
    $runspace.ThreadOptions = 'ReuseThread'
    try {
        $runspace.Open()
        # Android loads these assemblies from its mapped store by identity.
        $assemblies = [Reflection.Assembly[]]@(
            [Reflection.Assembly]::Load('Microsoft.PowerShell.Commands.Management')
            [Reflection.Assembly]::Load('Microsoft.PowerShell.Commands.Utility')
            [Reflection.Assembly]::Load('Microsoft.PowerShell.Security')
        )
        $import = [powershell]::Create($runspace)
        try {
            [void]$import.AddCommand('Import-Module').AddParameter('Assembly', $assemblies).AddParameter('ErrorAction', 'Stop')
            [void]$import.Invoke()
            if ($import.Streams.Error.Count) { throw $import.Streams.Error[0] }
            if ($env:PWSH_USER_SCRIPTS -and [IO.Directory]::Exists($env:PWSH_USER_SCRIPTS)) {
                $import.Commands.Clear()
                [void]$import.AddCommand('Set-Location').AddParameter('LiteralPath',$env:PWSH_USER_SCRIPTS).AddParameter('ErrorAction','Stop')
                [void]$import.Invoke()
                if ($import.Streams.Error.Count) { throw $import.Streams.Error[0] }
            }
            $shell=Join-Path $PSScriptRoot 'ConsoleFunctions.ps1'
            if (![IO.File]::Exists($shell)) { $shell=Join-Path $PSScriptRoot '../scripts/console/ConsoleFunctions.ps1' }
            if ([IO.File]::Exists($shell)) {
                $import.Commands.Clear()
                [void]$import.AddCommand($shell,$false)
                [void]$import.Invoke()
                if ($import.Streams.Error.Count) { throw $import.Streams.Error[0] }
            }
            if ($NativeModulePath) {
                $import.Commands.Clear()
                [void]$import.AddCommand('Import-Module').AddParameter('Name', $NativeModulePath).
                    AddParameter('ArgumentList', [object[]]@($NativeBindings)).AddParameter('ErrorAction', 'Stop')
                [void]$import.Invoke()
                if ($import.Streams.Error.Count) { throw $import.Streams.Error[0] }
            }
        }
        finally { $import.Dispose() }
        $formatter = $runspace.SessionStateProxy.InvokeCommand.GetCommand('Out-String', 'Cmdlet')
        if (-not $formatter) { throw 'The PowerShell session did not register Out-String.' }
    }
    catch { $runspace.Dispose(); throw }
    @{
        Runspace = $runspace; Formatter = $formatter; Invocation = $null; Result = $null; Output = $null; Stop = $null
        Closing = $false; Progress = [Collections.Generic.HashSet[int]]::new()
    }
}

function Close-ConsoleSession {
    param($Session)
    $Session.Closing = $true
    if ($Session.Invocation) {
        Stop-ConsoleSubmission $Session
        return
    }
    if ($Session.Runspace) {
        $Session.Runspace.Dispose()
        $Session.Runspace = $Session.Formatter = $null
    }
}

function Invoke-ConsoleSessionCompletion {
    param($Session, $Model, [switch] $Reverse)
    if ($Session.Closing -or $Session.Invocation) { return 0 }
    Initialize-ConsoleWorker $Session
    $pipeline = [powershell]::Create($Session.Runspace)
    try { Invoke-ConsoleCompletion $Model -Pipeline $pipeline -Reverse:$Reverse }
    finally { $pipeline.Dispose() }
}

function Start-ConsoleSubmission {
    param($Session, [string] $Text, [string] $ProfilePath, [int] $Width, [hashtable] $ProfileSettings, [string] $StartupCommand)
    if ($Session.Closing) { throw 'The console session is closed.' }
    if ($Session.Invocation) { throw 'A console command is already running.' }
    Initialize-ConsoleWorker $Session
    $pipeline = [powershell]::Create($Session.Runspace)
    try {
        if ($ProfilePath -and ($ProfileSettings -or $StartupCommand)) {
            # The profile, then its own Settings function with the saved values, then its -Command. The command is
            # PowerShell source, parsed by PowerShell as typed, so its quoting and argument boundaries stay as written.
            # All three run in the session's global scope and share one formatted output, like the profile alone.
            # The script runs in global scope, so its own three variables are removed again when it ends.
            [void]$pipeline.AddScript('param($ShellProfilePath,$ShellProfileValues,$ShellProfileCommand) try { . $ShellProfilePath; if ($ShellProfileValues) { Settings @ShellProfileValues }; if ($ShellProfileCommand) { . ([scriptblock]::Create($ShellProfileCommand)) } } finally { Remove-Variable ShellProfilePath,ShellProfileValues,ShellProfileCommand -ErrorAction Ignore }', $false).
                AddArgument($ProfilePath).AddArgument($ProfileSettings).AddArgument($StartupCommand)
        }
        elseif ($ProfilePath) {
            [void]$pipeline.AddCommand($ProfilePath, $false)
        }
        else {
            # Submit the source directly to the engine in the session's global scope.
            [void]$pipeline.AddScript($Text, $false)
        }
        [void]$pipeline.AddCommand($Session.Formatter).AddParameter('Stream').AddParameter('Width', [Math]::Max(2, $Width))
        $output = [Management.Automation.PSDataCollection[psobject]]::new()
        try { $result = $pipeline.BeginInvoke[psobject, psobject]($null, $output) }
        catch { $output.Dispose(); throw }
        $Session.Invocation = $pipeline
        $Session.Output = $output
        $Session.Result = $result
    }
    catch { $pipeline.Dispose(); throw }
}

function Stop-ConsoleSubmission {
    param($Session)
    if ($Session.Invocation -and -not $Session.Result.IsCompleted -and -not $Session.Stop) {
        $Session.Stop = $Session.Invocation.BeginStop($null, $null)
    }
}

function Receive-ConsoleSubmission {
    param($Session, $Model)
    $pipeline = $Session.Invocation
    if (-not $pipeline) { return $false }
    $finished = $Session.Result.IsCompleted -and (-not $Session.Stop -or $Session.Stop.IsCompleted)
    foreach ($line in $Session.Output.ReadAll()) {
        $Model.Write('Output', "$line`n")
    }
    foreach ($errorRecord in $pipeline.Streams.Error.ReadAll()) {
        $Model.Write('Error', "$errorRecord`n")
    }
    foreach ($stream in 'Warning', 'Verbose', 'Debug') {
        foreach ($record in $pipeline.Streams.$stream.ReadAll()) {
            $Model.Write($stream, "$($record.Message)`n")
        }
    }
    foreach ($record in $pipeline.Streams.Information.ReadAll()) {
        $Model.Write('Output', "$($record.MessageData)`n")
    }
    foreach ($record in $pipeline.Streams.Progress.ReadAll()) {
        $completed = $record.RecordType -eq 'Completed'
        $Model.WriteProgress($record.ActivityId, $record.Activity, $record.StatusDescription, $record.PercentComplete, $completed)
        if ($completed) { [void]$Session.Progress.Remove($record.ActivityId) }
        else { [void]$Session.Progress.Add($record.ActivityId) }
    }
    if (-not $finished) { return $false }
    try {
        if ($Session.Stop) { $pipeline.EndStop($Session.Stop) }
        [void]$pipeline.EndInvoke($Session.Result)
    }
    catch {
        if ($pipeline.InvocationStateInfo.State -eq 'Stopped') {
            $Model.Write('Warning', "Command cancelled.`n")
        }
        else {
            $reason = $pipeline.InvocationStateInfo.Reason
            $position = $reason.ErrorRecord.InvocationInfo.PositionMessage
            if ($position) { $Model.Write('Error', "$position`n") }
            $Model.Write('Error', "$($reason.Message)`n")
        }
    }
    finally {
        $pipeline.Dispose()
        $Session.Output.Dispose()
        $Session.Invocation = $Session.Result = $Session.Output = $Session.Stop = $null
        foreach ($id in $Session.Progress) { $Model.WriteProgress($id, '', '', 0, $true) }
        $Session.Progress.Clear()
        if ($Session.Closing) { Close-ConsoleSession $Session }
    }
    $true
}

Export-ModuleMember -Function Open-SurfaceTab, Invoke-SurfaceRequest, Update-BackgroundSurface, New-ShellTabs, Receive-ShellTabs, Add-TerminalTab, Add-ConsoleTab, New-ConsoleSession, Close-ConsoleSession, Invoke-ConsoleSessionCompletion,
    Start-ConsoleSubmission, Stop-ConsoleSubmission, Receive-ConsoleSubmission
