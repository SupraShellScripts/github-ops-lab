# Generic, synthetic-compatible bootstrap planner; no network or dynamic code.
# Use on authorized diagnostic summaries only. Does not read source mail or repair policy.
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$CensusJson,
 [string]$DecisionJson
)
$ErrorActionPreference='Stop'
if($CensusJson.Length -gt 65536 -or $DecisionJson.Length -gt 4096){throw 'Input exceeds bound'}
$census=ConvertFrom-Json -InputObject $CensusJson
$known=@('PASS','FAIL','ERROR','PRESENT','OBSERVED','NOT_FOUND','NOT_TESTED','UNKNOWN','EXCLUDED')
$rows=@($census.results)
if($rows.Count -lt 1 -or $rows.Count -gt 256){throw 'Invalid result count'}
$seen=@{};$cases=@()
$approvedProbes=@('Local.scratch','Local.binary_roundtrip','Local.binary_bounded_read','Local.sha256','Local.utf8_roundtrip','Local.json_roundtrip','Local.xml_parse','Local.rename_and_append','Local.managed_random_read','Local.zip_roundtrip','Local.cleanup','ESE.scratch','ESE.compile','ESE.native','ESE.functional','ESE.file_cleanup','ESE.reopen_table','ESE.engine_cleanup','PST.header_read','PST.header_parse','PST.encoding','PST.root_NBT','PST.root_BBT','PST.root_read','GenAI.mil.https')
foreach($r in $rows){
 if($r.name -isnot [string] -or $r.name -notmatch '^[A-Za-z][A-Za-z0-9._-]{0,80}$' -or $known -cnotcontains $r.status){throw 'Invalid census row'}
 if($r.status -in @('FAIL','ERROR')){
  if($seen.ContainsKey($r.name)){throw 'Duplicate failed probe name'}
  $seen[$r.name]=$true
  # No exception detail, host configuration, local path, identity or source data leaves this planner.
  # Unknown operational errors require review. No retry or model-selected alternative execution.
  $probe='UNRECOGNIZED_PROBE';if($approvedProbes -ccontains $r.name){$probe=$r.name}
  $category='Unclassified';if($r.detail -match '^Error category: (PermissionDenied|SecurityError|InvalidData|InvalidOperation|ResourceUnavailable|ObjectNotFound|NotImplemented|NotSpecified|ReadError|WriteError|OperationTimeout)(;|$)'){$category=$Matches[1]}
  $actions=@('REVIEW_IMPLEMENTATION','STOP_UNSUPPORTED','STOP_POLICY')
  if($category -in @('PermissionDenied','SecurityError') -or $probe -eq 'UNRECOGNIZED_PROBE'){$actions=@('STOP_POLICY')}
  $cases+= [pscustomobject]@{evidence_id=('CASE-'+($cases.Count+1));probe=$probe;observation=$r.status;category=$category;allowed_actions=$actions}
 }
}
$decision=$null
if($DecisionJson){
 $d=ConvertFrom-Json -InputObject $DecisionJson
 if(@($d).Count -ne 1 -or $d -is [array] -or (@($d.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'action,evidence_id,rationale'){throw 'Invalid proposal shape'}
 $target=@($cases | Where-Object {$_.evidence_id -ceq $d.evidence_id})
 if($target.Count -ne 1 -or $d.action -isnot [string] -or $target[0].allowed_actions -cnotcontains $d.action -or $d.rationale -isnot [string] -or $d.rationale.Length -lt 1 -or $d.rationale.Length -gt 500){throw 'Proposal rejected'}
 $decision=[pscustomobject]@{evidence_id=$d.evidence_id;action=$d.action;rationale=$d.rationale;disposition='ADVISORY_ONLY'}
}
[pscustomobject]@{
 schema='windows.bootstrap-plan.v1'
 status=$(if($cases.Count -eq 0){'NO_OBSERVED_FAILURES'}else{'REVIEW_REQUIRED'})
 cases=$cases
 decision=$decision
 automatic_execution=$false
} | ConvertTo-Json -Depth 7
