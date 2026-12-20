#requires -Version 7.7
param([Parameter(Mandatory)][string]$PscPath,[Parameter(Mandatory)][string]$RuntimeDirectory)
$ErrorActionPreference = 'Stop'
$api = & (Resolve-Path -LiteralPath $PscPath).Path -Mode Api
$doc = $api.OpenDocument($api.Script)
$archive = $doc.Query('Declaration','PscZipArchive','',2)
if ($archive.Count -ne 1) { throw 'Expected a unique archive declaration' }
$project = $api.EnterProject((Resolve-Path "$PSScriptRoot/../setup.ps1").Path)
try {
    $caller = $api.SelectUnit('New-PscApkArchive')
    $calls = $caller.Callees().Where({$_.To -ceq 'LowerDeclarations'})
    if ($calls.Count -ne 1 -or $null -ne $calls[0].Callee()) { throw 'Reassess the archive call site' }
    $site = $calls[0]
    $candidates = $doc.Query('Declaration',$site.To,'PscApi',3)
    if ($candidates.Count -ne 2) { throw 'Reassess the overload set' }
    $null = [Reflection.Assembly]::LoadFrom((Resolve-Path "$RuntimeDirectory/DiscoveryMechanisms.dll").Path)
    $origin = [InquiryOrigin]::new()
    $origin.Source = $caller
    $block = [InquiryBlock]::new()
    $block.Owner = $site
    $block.Roots = @($origin)
    $case = [InquiryCase]::new()
    $case.Referent = $site
    $case.Context = $project
    $case.Block = $block
    $arity = [InquiryAxis]::new()
    $arity.SemanticMember = $site
    $actual = [InquiryReading]::new()
    $actual.Axis = $arity
    $actual.Observation = $site
    $actual.Value = $site.Ast.Arguments.Count
    $case.Readings = @($actual)
    foreach ($candidate in $candidates) {
        $reading = [InquiryReading]::new()
        $reading.Axis = [InquiryAxis]::new()
        $reading.Axis.SemanticMember = $candidate
        $reading.Observation = $candidate
        $reading.Value = $candidate.Target.Parameters.Count
        $case.Readings += $reading
    }
    $judgments = foreach ($reading in $case.Readings[1..2]) {
        [InquiryJudgment]::Compare($project,$arity,$reading.Axis,@($case),@($origin),$null)
    }
    if ($actual.Value -ne 2 -or $judgments.Where({$_.Reliance -eq 'Demoted'}).Count -ne 1 -or
        $judgments.Where({$_.Reliance -eq 'Insufficient'}).Count -ne 1 -or $null -ne $site.Callee() -or
        ![object]::ReferenceEquals($site,$judgments[0].Evidence[0].Referent)) { throw 'Arity evidence or unresolved identity changed' }
    "PASS retained unresolved site and two candidate contracts. One arity mismatch, one unresolved. $($site.Reason)"
    # Independently exercise the known receiver. No call-site binding is involved.
    $zip = $api.FacultyUnits.Where({$_.Primary -ceq $archive[0].Name})[0]
    try { $null = $api.LowerDeclarations($zip.Declarations); throw 'Root scope now works. Reassess the consumer.' }
    catch { if (!$_.Exception.GetBaseException().Message.Contains('existing top-level types')) { throw } }
    'REPRO known PSC receiver with ZIP faculty declarations still loses nested scope'
} finally { $api.CloseSession() }
