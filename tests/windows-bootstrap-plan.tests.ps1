$ErrorActionPreference='Stop'
function Check($ok,$name){if(-not $ok){throw "FAIL: $name"};Write-Host "PASS: $name"}
$planner=Join-Path $PSScriptRoot 'windows-bootstrap-plan.ps1'
$report='{"results":[{"name":"Local.binary_roundtrip","status":"PASS","detail":"synthetic"},{"name":"ESE.compile","status":"ERROR","detail":"PRIVATE-PATH-SENTINEL"},{"name":"PST.root_NBT","status":"FAIL","detail":"PRIVATE-DATA-SENTINEL"}]}'
$p=ConvertFrom-Json (& $planner -CensusJson $report)
Check ($p.status -ceq 'REVIEW_REQUIRED' -and @($p.cases).Count -eq 2) 'failed probes become separate diagnostic cases'
Check (($p|ConvertTo-Json -Depth 7) -notmatch 'PRIVATE-' -and $p.automatic_execution -eq $false) 'detail excluded and automatic execution disabled'
$d='{"evidence_id":"CASE-1","action":"STOP_POLICY","rationale":"Respect application control."}'
$p=ConvertFrom-Json (& $planner -CensusJson $report -DecisionJson $d)
Check ($p.decision.disposition -ceq 'ADVISORY_ONLY' -and $p.decision.action -ceq 'STOP_POLICY') 'policy stop retained'
foreach($bad in @(
 '{"evidence_id":"CASE-1","action":"EXECUTE_CODE","rationale":"x"}',
 '{"evidence_id":"CASE-3","action":"STOP_POLICY","rationale":"x"}',
 '{"evidence_id":"CASE-1","action":"STOP_POLICY","rationale":"x","command":"x"}'
)){
 $reject=$false;try{$null=& $planner -CensusJson $report -DecisionJson $bad}catch{$reject=$true}
 Check $reject 'invalid decision rejected'
}
$p=ConvertFrom-Json (& $planner -CensusJson '{"results":[{"name":"Local.binary","status":"PASS"}]}')
Check ($p.status -ceq 'NO_OBSERVED_FAILURES' -and @($p.cases).Count -eq 0) 'successful census requires no reasoning'
