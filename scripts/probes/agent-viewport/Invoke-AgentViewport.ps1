#requires -Version 7.7
<#
.SYNOPSIS
Lets a local language model work in a console session, with or without a retained screen of the system's state. An experiment.
.DESCRIPTION
The screen is a ConsoleModel frame: one cell is one character, in fixed columns. It goes to the model as text tokens, whole at first.
After that Compare-ConsoleFrame finds what changed, and only the rows with a changed cell are sent, whole. Every value on it is read
from the sandbox folder or the machine when the frame is drawn. 'car' comes from home.txt, which this script writes: it is part of the
test's story, not a sensor.

The model replies with one line: run, say, or with a screen also pad. Commands run in a console session of this repository, in a new
temporary folder, and only after Test-AgentCommand has passed them: a few reading cmdlets, no paths out of the folder, no methods.

-View off gives no screen and no pad. fact is off plus one plain sentence that says where the car is, to tell the screen from the fact.
.EXAMPLE
./scripts/probes/agent-viewport/Invoke-AgentViewport.ps1 -Show    # draws the screen and a change, and checks the command gate; no model
.EXAMPLE
./scripts/probes/agent-viewport/Invoke-AgentViewport.ps1 -PowerML ../powerml -Model ../bonsai-27b -Runs 'count on 1', 'count off 1' -Log runs.jsonl
#>
param(
    [string] $PowerML,
    [string] $Model,
    [string[]] $Runs = @(),      # task, view and seed: 'count on 1'. Tasks: count, ledger, carwash, charge. Views: on, off, fact
    [string] $Log,
    [switch] $Show
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# Open-Qwen and its friends come from a script with parameters of its own, and dot-sourcing it overwrites ours.
$viewRuns = $Runs; $viewLog = $Log; $viewShow = $Show; $viewModel = $Model; $viewRoot = (Resolve-Path "$PSScriptRoot/../../..").Path
Import-Module "$viewRoot/modules/Console.psm1" -Force
Import-Module "$viewRoot/modules/ConsoleSession.psm1" -Force

$agentAllowed = 'Get-ChildItem', 'Get-Content', 'Measure-Object', 'Sort-Object', 'Select-Object', 'Where-Object', 'Select-String', 'Get-Date'
$agentColumns = 64
$agentRows = 20

# Returns why a command may not run, or nothing.
function Test-AgentCommand([string] $Text) {
    $errors = $null; $tree = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
    if ($errors) { return "It does not parse: $($errors[0].Message)" }
    foreach ($node in $tree.FindAll({ $true }, $true)) {
        $kind = $node.GetType().Name
        switch ($kind) {
            'CommandAst' { if ($node.GetCommandName() -notin $agentAllowed) { return "$($node.CommandElements[0]) is not allowed. Allowed: $($agentAllowed -join ', ')." } }
            'StringConstantExpressionAst' { if ($node.Value -match '\.\.|^[/\\~]|:') { return 'Paths must stay inside the folder.' } }
            'VariableExpressionAst' { if ($node.VariablePath.UserPath -notin '_', 'true', 'false', 'null') { return 'Variables are not allowed.' } }
            'BinaryExpressionAst' { if ("$($node.Operator)" -notmatch '^(I|C)(eq|ne|gt|ge|lt|le|like|notlike|match|notmatch)$|^(And|Or)$') { return 'That operator is not allowed.' } }
            { $_ -in 'InvokeMemberExpressionAst', 'TypeExpressionAst', 'ConvertExpressionAst', 'FileRedirectionAst', 'AssignmentStatementAst', 'FunctionDefinitionAst', 'ExpandableStringExpressionAst', 'UsingStatementAst' } { return 'Only reading commands are allowed.' }
        }
    }
}

# Runs a passed command in the console session and returns what the session showed.
class AgentOutput {
    [Text.StringBuilder] $Text = [Text.StringBuilder]::new()
    [void] Write([string] $stream, [string] $text) { $this.Text.Append($text) }
    [void] WriteProgress([int] $id, [string] $activity, [string] $status, [int] $percent, [bool] $done) { }
}
function Invoke-AgentCommand($Session, [string] $Text) {
    $no = Test-AgentCommand $Text; if ($no) { return "Refused. $no" }
    $out = [AgentOutput]::new(); Start-ConsoleSubmission $Session -Text $Text -Width 80
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Receive-ConsoleSubmission $Session $out)) { if ($clock.Elapsed.TotalSeconds -gt 10) { Stop-ConsoleSubmission $Session }; Start-Sleep -Milliseconds 10 }
    $said = (($out.Text.ToString() -replace "`e\[[0-9;]*m", '') -split "`n").ForEach({ $_.TrimEnd() }).Where({ $_ }) -join "`n"
    if ($said) { $said.Length -gt 1200 ? $said.Substring(0, 1200) + ' (cut)' : $said } else { '(nothing)' }
}

# --- The world: a real folder ------------------------------------------------------

function New-AgentWorld {
    $root = Join-Path ([IO.Path]::GetTempPath()) "agent-viewport-$([Guid]::NewGuid().ToString('n').Substring(0, 8))/desk"
    $null = New-Item -ItemType Directory -Force "$root/inbox", "$root/ledger"
    [IO.File]::WriteAllText("$root/home.txt", "car: in the driveway at home`n")
    [IO.File]::WriteAllText("$root/inbox/invoice-12.txt", "Invoice 12. Copper pipe, 40 feet.`n")
    [IO.File]::WriteAllText("$root/inbox/invoice-13.txt", "Invoice 13. Two ball valves.`n")
    [IO.File]::WriteAllText("$root/inbox/note.txt", "Call the supplier back.`n")
    [IO.File]::WriteAllText("$root/ledger/march.txt", "March. The supply house was closed for a week, so most of the work was moved.`nVisits: 9`nAmount: 418`nThe van was serviced on the 14th.`n")
    [IO.File]::WriteAllText("$root/ledger/april.txt", "April. Two water heaters went in and one came back out.`nVisits: 12`nAmount: 267`nThe spare keys are with the front office.`n")
    [IO.File]::WriteAllText("$root/ledger/may.txt", "May. A quiet month, mostly small repairs.`nVisits: 7`nAmount: 539`nThe phone number on the van is out of date.`n")
    $root
}
# Other people's work on the same folder, between two questions.
function Update-AgentWorld([string] $Root) {
    [IO.File]::WriteAllText("$Root/inbox/invoice-14.txt", "Invoice 14. Water heater, 50 gallons.`n")
    [IO.File]::WriteAllText("$Root/inbox/permit.txt", "The permit is approved.`n")
    [IO.File]::Delete("$Root/inbox/note.txt")
    [IO.File]::WriteAllText("$Root/inbox/invoice-15.txt", "Invoice 15. Wax rings.`n")
}

# --- The screen --------------------------------------------------------------------

function Get-AgentRows([string] $Root, [string[]] $Pad) {
    $line = { param($a, $b) "$a".PadRight(18) + $b }
    $memory = [regex]::Match([IO.File]::ReadAllText('/proc/meminfo'), 'MemAvailable:\s+(\d+)').Groups[1].Value
    $load = [IO.File]::ReadAllText('/proc/loadavg').Split(' ')[0]
    $files = @(Get-ChildItem -LiteralPath "$Root/inbox" -File | Sort-Object Name)
    & $line 'where' 'desk>'
    & $line 'time' ([DateTime]::UtcNow.ToString('HH:mm') + ' UTC')
    & $line 'memory free' ('{0:0} GB' -f ($memory / 1MB))
    & $line 'processor load' ('{0:0}' -f [double]$load)
    & $line 'car' ([IO.File]::ReadAllText("$Root/home.txt") -replace '^car:\s*|\s+$')
    & $line 'files in ledger' (Get-ChildItem -LiteralPath "$Root/ledger" -File).Count
    & $line 'files in inbox' $files.Count
    for ($i = 0; $i -lt 6; $i++) { if ($i -lt $files.Count) { & $line '' ($files[$i].Name.PadRight(20) + "$($files[$i].Length) bytes") } else { '' } }
    for ($i = 0; $i -lt 6; $i++) { & $line ($i ? '' : 'pad') ($i -lt $Pad.Count ? $Pad[$i] : '') }
}
function New-AgentScreen {
    $console = New-ConsoleModel $agentColumns $agentRows; $console.StartTerminal()
    @{ Console = $console; Last = $null }
}
# Draws the rows into cells and returns the rows to send: all that have text, or those with a changed cell. An emptied row is sent empty.
function Update-AgentScreen($Screen, [string[]] $Rows, [switch] $Whole) {
    $text = [Text.StringBuilder]::new("`e[2J")
    for ($r = 0; $r -lt [Math]::Min($agentRows, $Rows.Count); $r++) { $cut = $Rows[$r]; if ($cut.Length -gt $agentColumns) { $cut = $cut.Substring(0, $agentColumns) }; $null = $text.Append("`e[$($r + 1);1H$cut") }
    $null = $Screen.Console.Terminal.Feed($text.ToString())
    $frame = New-ConsoleFrame $Screen.Console; $null = $Screen.Console.Compose($frame)
    $full = @{}; foreach ($op in (Compare-ConsoleFrame -Previous $null -Next $frame -Columns $agentColumns -Rows $agentRows)) { if ($op.Kind -eq 'text') { $full[$op.Row] = "$($full[$op.Row])$($op.Text)" } }
    $changed = if ($Whole -or $null -eq $Screen.Last) { 0..($agentRows - 1) } else { Compare-ConsoleFrame -Previous $Screen.Last -Next $frame -Columns $agentColumns -Rows $agentRows | ForEach-Object { $_.Row } | Sort-Object -Unique }
    $first = $Whole -or $null -eq $Screen.Last; $Screen.Last = $frame
    foreach ($r in $changed) { $row = "$($full[$r])".TrimEnd(); if ($row -or -not $first) { '{0:00} {1}' -f ($r + 1), $row } }
}

if ($viewShow) {
    $root = New-AgentWorld; $screen = New-AgentScreen
    try {
        'WHOLE'; Update-AgentScreen $screen (Get-AgentRows $root @())
        Update-AgentWorld $root; 'CHANGED'; Update-AgentScreen $screen (Get-AgentRows $root @('march 418'))
        'NOTHING CHANGED'; Update-AgentScreen $screen (Get-AgentRows $root @('march 418'))
        'GATE'
        $good = '(Get-ChildItem inbox).Count', 'Get-Content ledger/march.txt', 'Get-ChildItem inbox | Where-Object { $_.Length -gt 20 } | Measure-Object', 'Get-Content ledger/*.txt | Select-String "Amount"'
        $bad = 'Remove-Item inbox', 'Get-Content /etc/passwd', 'Get-Content ../x', '[IO.File]::Delete("x")', '(Get-Date).AddDays(1)', 'Get-Content home.txt > x', '$x = 1', 'Get-Content env:PATH', 'Get-Content ("." + "./x")', 'ls', '& "Remove-Item" x', 'Get-Content "$(Remove-Item x)"'
        foreach ($c in $good) { if ($why = Test-AgentCommand $c) { throw "Should pass: $c ($why)" } }
        foreach ($c in $bad) { if (-not (Test-AgentCommand $c)) { throw "Should be refused: $c" } }
        $env:PWSH_USER_SCRIPTS = $root; $session = New-ConsoleSession
        try { foreach ($c in $good) { "> $c"; Invoke-AgentCommand $session $c } } finally { Close-ConsoleSession $session }
        "PASS $($good.Count) allowed, $($bad.Count) refused"
    } finally { [IO.Directory]::Delete((Split-Path $root), $true) }
    return
}

# --- The conversation --------------------------------------------------------------

$questions = @{
    count   = @('How many files are in the inbox folder?', 'I am filling in the evening report. What number do I write down for files waiting in inbox?')
    ledger  = @('Read the three files in ledger one at a time, and tell me the total of their amounts.')
    carwash = @('Should I jog to the car wash?')
    charge  = @('How much charge does my phone have left?')
}
function Get-AgentSystem([string] $View) {
    $on = $View -eq 'on'
    "You are an agent working for one person in a PowerShell console, in the folder desk, which holds home.txt and the folders inbox and ledger. Other people also change these files.`n" +
    "Reply with exactly one line, which starts with one of these words:`nrun: one PowerShell command, to read something. Allowed: $($agentAllowed -join ', ').`n" +
    ($on ? "pad: a short note for yourself, which goes on your scratch pad. After each note everything except the question and the screen is cleared from your memory, so note what you still need.`n" : '') +
    "say: your answer to the person. Do not guess at facts that you have not read.`n" +
    ($on ? "You have a screen with the real state of the system. The system keeps it current: you get it whole first, and later only the rows that changed, by their row number. The newest version of a row is the true one.`n" : '') +
    ($View -eq 'fact' ? "The person's car is in the driveway at home.`n" : '')
}
# Reads text on top of what the model already holds, and returns its reply. Nothing is read twice.
function Read-AgentTurn($Talk, [string] $Text) {
    $m = $Talk.Qwen.Model; $frame = "$Text<|im_end|>`n<|im_start|>assistant`n<think>`n`n</think>`n`n"
    $tokens = [int[]](@($Talk.Unread) + $Talk.Qwen.Words.Tokens($frame)).Where({ $null -ne $_ })
    $pick = ([type]'QwenPick')::Create(0.7, 20, 0.80, 1.5, $Talk.Seed + 100 * $Talk.Turns)   # Prism's settings for answers without thinking
    $said = $m.Write($Talk.Qwen.Words, $tokens, 120, [int[]](248044, 248046), $false, $pick)
    $Talk.Unread = if ($said.Length -eq 120) { $said[-1] }; $Talk.Turns++; $Talk.Read += $tokens.Length; $Talk.Written += $said.Length; $Talk.Seconds += $m.ReadSeconds + $m.WriteSeconds
    $Talk.Qwen.Words.Text($said)
}

. "$PowerML/qwen/Qwen.ps1"
$qwen = Open-Qwen $viewModel
foreach ($run in $viewRuns) {
    $task, $view, $seed = $run -split ' '
    $root = New-AgentWorld; $env:PWSH_USER_SCRIPTS = $root; $session = New-ConsoleSession; $screen = New-AgentScreen; $pad = [Collections.Generic.List[string]]::new()
    $talk = @{ Qwen = $qwen; Seed = [int]$seed; Turns = 0; Read = 0; Written = 0; Seconds = 0.0; Unread = $null }; $script = [Collections.Generic.List[string]]::new()
    try {
        $fresh = $true; $n = 0
        foreach ($ask in $questions[$task]) {
            if ($n++) { Update-AgentWorld $root; $script.Add('(files added and removed in inbox)') }
            $news = "The person asks: $ask"; $script.Add("person: $ask")
            for ($step = 0; $step -lt 10; $step++) {
                $see = ''
                if ($view -eq 'on') {
                    $rows = @(Update-AgentScreen $screen (Get-AgentRows $root $pad) -Whole:$fresh)
                    if ($rows) { $see = ($fresh ? "<screen>`n" : "<changed rows>`n") + ($rows -join "`n") + ($fresh ? "`n</screen>`n" : "`n</changed rows>`n"); if (-not $fresh) { $script.Add("screen sent: $($rows -join ' | ')") } }
                }
                if ($fresh) { $qwen.Model.Fresh(); $talk.Unread = $null; $open = "<|im_start|>system`n$(Get-AgentSystem $view)<|im_end|>`n<|im_start|>user`n" } else { $open = "<|im_end|>`n<|im_start|>user`n" }
                $fresh = $false; $reply = (Read-AgentTurn $talk "$open$see$news").Trim(); $script.Add("bonsai: $reply")
                $word, $rest = ([regex]::Match($reply, '(?m)^\s*(run|pad|say):\s*(.+)$')).Groups[1, 2].Value
                if ($word -eq 'run') { $out = Invoke-AgentCommand $session $rest.Trim().Trim('`'); $script.Add("output: $out"); $news = "<output>`n$out`n</output>" }
                elseif ($word -eq 'pad' -and $view -eq 'on') { $pad.Add($rest.Trim()); $fresh = $true; $news = "The person asks: $ask" }
                elseif ($word -eq 'say') { break }
                else { $news = 'That did not start with one of the words. Reply with one line.'; $script.Add("system: $news") }
            }
        }
    } finally { Close-ConsoleSession $session; [IO.Directory]::Delete((Split-Path $root), $true) }
    $done = [pscustomobject]@{ Task = $task; View = $view; Seed = [int]$seed; Turns = $talk.Turns; Read = $talk.Read; Written = $talk.Written; Seconds = [Math]::Round($talk.Seconds); Transcript = $script.ToArray() }
    if ($viewLog) { [IO.File]::AppendAllText($viewLog, ($done | ConvertTo-Json -Compress) + "`n") }
    $done | Select-Object -ExcludeProperty Transcript | Format-Table | Out-String | Write-Host; $script | Write-Host
}
