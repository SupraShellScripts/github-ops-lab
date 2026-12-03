# Deterministic reporting donor for structured evidence. No PST parser or live model.
# FullLanguage with built-in managed file reads; no external executable or dependency.
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$EvidencePath,
 [Parameter(Mandatory=$true)][string]$PeriodStart,
 [Parameter(Mandatory=$true)][string]$PeriodEnd,
 [ValidateSet('Weekly','Monthly','Quarterly','Annual','Custom')][string]$Period='Custom',
 [string]$SelectionPath,
 [ValidateSet('Json','Markdown')][string]$Format='Json'
)
$ErrorActionPreference='Stop'
function ReadBoundedJson([string]$path){
 $item=Get-Item -LiteralPath $path
 if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Regular non-reparse input file required.'}
 $stream=[IO.File]::Open($item.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
 try {
  if($stream.Length -lt 1 -or $stream.Length -gt 1048576){throw 'Input outside 1 MiB budget.'}
  [byte[]]$bytes=New-Object byte[] ([int]$stream.Length)
  $n=0
  while($n -lt $bytes.Length){$got=$stream.Read($bytes,$n,$bytes.Length-$n);if($got -le 0){throw 'Short input read.'};$n+=$got}
  if($stream.Length -ne $bytes.Length){throw 'Input changed during read.'}
  $sha=[Security.Cryptography.SHA256]::Create()
  try{$digest=([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
  $decoder=New-Object System.Text.UTF8Encoding($false,$true)
  $s=$decoder.GetString($bytes)
  if($s.Length -gt 0 -and $s[0] -eq [char]0xfeff){$s=$s.Substring(1)}
  $obj=ConvertFrom-Json -InputObject $s
  return @{document=$obj;sha256=$digest}
 }finally{$stream.Dispose()}
}
function CheckShape($obj,[string]$fields){
 if($null -eq $obj -or $obj -is [array] -or $obj -isnot [pscustomobject]){throw 'Object required.'}
 [string[]]$names=@($obj.PSObject.Properties.Name)
 [Array]::Sort($names,[StringComparer]::Ordinal)
 if(($names-join ',') -cne $fields){throw 'Unexpected or missing fields.'}
}
function IsoDate([string]$s){
 if($s -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z'){throw 'ISO calendar date required.'}
 return [datetime]::ParseExact($s,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
}
function CheckId($value){
 if($value -isnot [string] -or $value -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._:-]{0,79}\z'){throw 'Invalid evidence identifier.'}
}
function CheckText($value){
 if($value -isnot [string] -or $value.Length -lt 1 -or $value.Length -gt 500 -or $value -match '[\x00-\x1f\x7f-\x9f\u2028\u2029]'){throw 'Invalid bounded single-line evidence text.'}
}
function EscapeMd([string]$s){
 return ($s.Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;') -replace '([\\\[\]\x60*_!#|])','\$1')
}
$start=IsoDate $PeriodStart;$end=IsoDate $PeriodEnd
if($end -lt $start -or ($end-$start).TotalDays -gt 366){throw 'Invalid report interval.'}
$doc=ReadBoundedJson $EvidencePath
CheckShape $doc.document 'records,schema'
if($doc.document.schema -cne 'evidence.observations.v1' -or $doc.document.records -isnot [array] -or $doc.document.records.Count -gt 512){throw 'Invalid observation document or record budget.'}
$seen=@{};$occurrences=@{};$eligible=@{}
foreach($r in $doc.document.records){
 CheckShape $r 'activity,actor,evidence_id,locator,occurred_on,source_id,verb'
 foreach($id in @($r.evidence_id,$r.locator,$r.source_id)){CheckId $id}
 if($seen.ContainsKey($r.evidence_id)){throw 'Duplicate evidence ID.'};$seen[$r.evidence_id]=$true
 $occ=$r.source_id+'|'+$r.locator
 if($occurrences.ContainsKey($occ)){throw 'Duplicate source occurrence.'};$occurrences[$occ]=$true
 CheckText $r.actor;CheckText $r.activity
 if($r.verb -isnot [string] -or @('Proposed','Approved','Completed','Observed','Discussed','Deferred','Cancelled') -cnotcontains $r.verb){throw 'Unsupported observation verb.'}
 if($r.occurred_on -isnot [string]){throw 'Date must be a string.'}
 $date=IsoDate $r.occurred_on
 if($date -ge $start -and $date -le $end){$eligible[$r.evidence_id]=$r}
}
$selectionSha=$null;$selected=@()
if($SelectionPath){
 $sel=ReadBoundedJson $SelectionPath
 CheckShape $sel.document 'evidence_ids,schema'
 if($sel.document.schema -cne 'evidence.selection.v1' -or $sel.document.evidence_ids -isnot [array] -or $sel.document.evidence_ids.Count -gt 512){throw 'Invalid selection contract.'}
 $chosen=@{}
 foreach($id in $sel.document.evidence_ids){
  CheckId $id
  if($chosen.ContainsKey($id) -or -not $eligible.ContainsKey($id) -or $eligible[$id].evidence_id -cne $id){throw 'Unknown, duplicate or out-of-period selection.'}
  $chosen[$id]=$true;$selected+=,$eligible[$id]
 }
 $selectionSha=$sel.sha256
}else{$selected=@($eligible.Values)}
# ISO dates and ASCII identifiers form an unambiguous ordinal key.
# The identifier is already unique under the existing duplicate policy.
[string[]]$keys=@()
$byKey=@{}
foreach($r in $selected){
 $key=$r.occurred_on+'|'+$r.evidence_id
 $keys+= $key
 $byKey[$key]=$r
}
[Array]::Sort($keys,[StringComparer]::Ordinal)
$selected=@(foreach($key in $keys){$byKey[$key]})
$records=@(foreach($r in $selected){
 @{evidence_id=$r.evidence_id;occurred_on=$r.occurred_on;actor=$r.actor;verb=$r.verb;activity=$r.activity;citation=@{source_id=$r.source_id;locator=$r.locator}}
})
$report=@{schema='evidence.report.v1';period=$Period;period_start=$PeriodStart;period_end=$PeriodEnd;evidence_sha256=$doc.sha256;selection_sha256=$selectionSha;eligible_observation_count=$eligible.Count;reported_observation_count=$records.Count;coverage=$(if($records.Count -eq $eligible.Count){'ALL_ELIGIBLE_OBSERVATIONS'}else{'SELECTED_SUBSET'});records=$records;limitations=@('Structured input only; no PST extraction or source completeness claim.','Records are observations, not independently established outcomes or personal performance metrics.')}
if($Format -eq 'Json'){$report|ConvertTo-Json -Depth 8;return}
'# '+$Period+' evidence report'
''
'Period: '+$PeriodStart+' through '+$PeriodEnd
''
'Coverage: '+$report.coverage+' ('+$records.Count+' of '+$eligible.Count+' eligible observations)'
''
foreach($r in $records){
 '- '+$r.occurred_on+' | '+(EscapeMd $r.actor)+' | '+$r.verb+' | '+(EscapeMd $r.activity)+' ['+(EscapeMd $r.evidence_id)+'] (source: '+(EscapeMd $r.citation.source_id)+' / '+(EscapeMd $r.citation.locator)+')'
}
''
'## Limitations'
foreach($l in $report.limitations){'- '+$l}
