$ErrorActionPreference='Stop'
$entry=Join-Path $PSScriptRoot '../scripts/evidence/New-CitedEvidenceReport.ps1'
$root=Join-Path $env:RUNNER_TEMP ('evidence-report-'+(New-Guid))
$null=New-Item -ItemType Directory -Path $root
$n=0
function Check($ok,$label){if(-not $ok){throw "FAIL: $label"};$script:n++;Write-Host "PASS: $label"}
function WriteJson($name,$obj){$path=Join-Path $root $name;$obj|ConvertTo-Json -Depth 10|Set-Content -LiteralPath $path -Encoding UTF8;return $path}
function Record($id,$date,$actor,$verb,$activity,$source,$loc){return @{evidence_id=$id;occurred_on=$date;actor=$actor;verb=$verb;activity=$activity;source_id=$source;locator=$loc}}
function RunReport($path,$start,$end,$period,$sel){
 $argsMap=@{EvidencePath=$path;PeriodStart=$start;PeriodEnd=$end;Period=$period}
 if($sel){$argsMap.SelectionPath=$sel}
 return ConvertFrom-Json ((& $entry @argsMap)-join [Environment]::NewLine)
}
function ExpectReject([scriptblock]$fn,$label){$rejected=$false;try{$null=& $fn}catch{$rejected=$true};Check $rejected $label}
try{
 $tokens=$null;$errors=$null
 $null=[System.Management.Automation.Language.Parser]::ParseFile($entry,[ref]$tokens,[ref]$errors)
 Check (@($errors).Count -eq 0) 'native script syntax'
 $records=@(
 (Record 'E003' '2026-11-08' 'Alex' 'Completed' 'Upgrade' 'ARCHIVE-A' 'NODE-003'),
 (Record 'E001' '2026-11-02' 'Alex' 'Proposed' 'Upgrade' 'ARCHIVE-A' 'NODE-001'),
 (Record 'E002' '2026-11-04' 'Jordan' 'Approved' 'Upgrade' 'ARCHIVE-A' 'NODE-002'),
 (Record 'E004' '2026-10-31' 'Alex' 'Discussed' 'Earlier work' 'ARCHIVE-A' 'NODE-004'),
 (Record 'E005' '2026-12-01' 'Jordan' 'Observed' ('Text '+[char]0x00E4+' '+[char]0x0E01+' <tag> [x]') 'ARCHIVE-B' 'NODE-005'),
 (Record 'E006' '2026-11-08' 'Alex' 'Completed' 'Upgrade' 'ARCHIVE-B' 'NODE-003')
 )
 $p=WriteJson 'observations.json' @{schema='evidence.observations.v1';records=$records}
 $hash=(Get-FileHash -LiteralPath $p).Hash.ToLowerInvariant()
 $r=RunReport $p '2026-11-02' '2026-11-08' 'Weekly' $null
 Check ($r.reported_observation_count -eq 4 -and $r.coverage -ceq 'ALL_ELIGIBLE_OBSERVATIONS') 'inclusive weekly interval'
 Check ((@($r.records.evidence_id)-join ',') -ceq 'E001,E002,E003,E006') 'stable chronological order'
 Check ($r.records[0].actor -ceq 'Alex' -and $r.records[0].verb -ceq 'Proposed' -and $r.records[1].actor -ceq 'Jordan' -and $r.records[1].verb -ceq 'Approved') 'distinct contribution and approval'
 Check ($r.records[2].citation.source_id -ceq 'ARCHIVE-A' -and $r.records[3].citation.source_id -ceq 'ARCHIVE-B') 'preserve distinct source occurrences'
 Check ($r.evidence_sha256 -ceq $hash) 'exact input byte digest'
 $r=RunReport $p '2026-11-01' '2026-11-30' 'Monthly' $null
 Check ($r.reported_observation_count -eq 4) 'monthly filter'
 $r=RunReport $p '2026-10-01' '2026-12-31' 'Quarterly' $null
 Check ($r.reported_observation_count -eq 6) 'quarterly filter'
 $r=RunReport $p '2026-01-01' '2026-12-31' 'Annual' $null
 Check ($r.reported_observation_count -eq 6) 'annual filter'
 Check ($r.records[-1].activity -ceq $records[4].activity) 'multilingual text preserved'
 $r=RunReport $p '2026-01-01' '2026-01-01' 'Custom' $null
 Check ($r.reported_observation_count -eq 0 -and @($r.records).Count -eq 0) 'empty period is valid'
 $sel=WriteJson 'selection.json' @{schema='evidence.selection.v1';evidence_ids=@('E002','E001')}
 $r=RunReport $p '2026-11-01' '2026-11-30' 'Monthly' $sel
 Check ($r.coverage -ceq 'SELECTED_SUBSET' -and $r.reported_observation_count -eq 2 -and $r.eligible_observation_count -eq 4) 'model selection cannot imply completeness'
 Check ($r.records[0].evidence_id -ceq 'E001' -and $r.selection_sha256 -ceq (Get-FileHash -LiteralPath $sel).Hash.ToLowerInvariant()) 'selection bound to exact bytes'
 $md=(& $entry -EvidencePath $p -PeriodStart '2026-01-01' -PeriodEnd '2026-12-31' -Period Annual -Format Markdown)-join [Environment]::NewLine
 Check ($md -match '\[E001\]' -and $md -match 'ARCHIVE-A / NODE-001' -and $md -match '&lt;tag&gt;' -and $md -notmatch '<tag>') 'human report citations and safe markup'
 Set-Content -LiteralPath (Join-Path $root 'sample-report.md') -Value $md -Encoding UTF8
 $r=RunReport $p '2026-01-01' '2026-12-31' 'Annual' $null
 $r|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $root 'sample-report.json') -Encoding UTF8
 $destination=Join-Path $env:RUNNER_TEMP 'report-artifact'
 $null=New-Item -ItemType Directory -Path $destination -Force
 Copy-Item -LiteralPath (Join-Path $root 'sample-report.md'),(Join-Path $root 'sample-report.json') -Destination $destination
 foreach($ids in @(@('E999'),@('E001','E001'),@('E004'),@('e001'))){
  $bad=WriteJson 'bad-selection.json' @{schema='evidence.selection.v1';evidence_ids=@($ids)}
  ExpectReject {RunReport $p '2026-11-01' '2026-11-30' 'Monthly' $bad} 'invalid selection rejected'
 }
 $bad=WriteJson 'bad-selection.json' @{schema='evidence.selection.v1';evidence_ids=@('E001');claim='Invented impact'}
 ExpectReject {RunReport $p '2026-11-01' '2026-11-30' 'Monthly' $bad} 'model-created claim field rejected'
 $bad=WriteJson 'bad.json' @{schema='evidence.observations.v1';records=@($records[0],$records[0])}
 ExpectReject {RunReport $bad '2026-11-01' '2026-11-30' 'Monthly' $null} 'duplicate evidence ID rejected'
 $bad=WriteJson 'bad.json' @{schema='evidence.observations.v1';records=@($records[0],(Record 'E099' '2026-11-08' 'Alex' 'Completed' 'Upgrade' 'ARCHIVE-A' 'NODE-003'))}
 ExpectReject {RunReport $bad '2026-11-01' '2026-11-30' 'Monthly' $null} 'duplicate source occurrence rejected'
 ExpectReject {RunReport $p '2026-11-31' '2026-12-01' 'Custom' $null} 'invalid calendar date rejected'
 ExpectReject {RunReport $p '2026-12-01' '2026-11-01' 'Custom' $null} 'reversed interval rejected'
 $big=Join-Path $root 'big.json';[IO.File]::WriteAllBytes($big,(New-Object byte[] 1048577))
 ExpectReject {RunReport $big '2026-01-01' '2026-12-31' 'Annual' $null} 'input byte budget enforced'
 Check ((Get-FileHash -LiteralPath $p).Hash.ToLowerInvariant() -ceq $hash) 'input unchanged'
 Write-Host "QUALIFIED: $n structured evidence report assertions on $($PSVersionTable.PSVersion)"
}finally{Remove-Item -LiteralPath $root -Recurse -Force}
