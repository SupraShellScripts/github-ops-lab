$ErrorActionPreference='Stop'
$entry=Join-Path $PSScriptRoot '../scripts/census/GitLab-Service-Census.ps1'
$n=0
function Check($ok,$label){if(-not $ok){throw "FAIL: $label"};$script:n++;Write-Host "PASS: $label"}
function Run([hashtable]$options){return ConvertFrom-Json ((& $entry @options)-join [Environment]::NewLine)}
function Status($r,$name){$v=@($r.results|Where-Object name -ceq $name);if($v.Count -ne 1){throw "Missing or duplicate: $name"};return $v[0].status}
$tokens=$null;$errors=$null
$null=[System.Management.Automation.Language.Parser]::ParseFile($entry,[ref]$tokens,[ref]$errors)
Check (@($errors).Count -eq 0) 'script syntax'
$r=Run @{}
Check ($r.mode -ceq 'passive' -and $r.requests -eq 0) 'passive no network'
Check ((Status $r 'GitLab.ssh') -ceq 'NOT_TESTED' -and (Status $r 'GitLab.writes') -ceq 'NOT_TESTED') 'SSH and writes not implicitly tested'
$r=Run @{BaseUri='https://invalid.example';ProjectId=1}
Check ($r.requests -eq 0 -and $r.mode -ceq 'passive') 'endpoint alone does not grant authorization'
$r=Run @{SyntheticFixture='Available'}
Check ($r.mode -ceq 'synthetic' -and $r.requests -eq 12) 'bounded fixture requests'
Check (@($r.results|Where-Object status -eq 'PASS').Count -eq 12) 'synthetic GET capability rows'
Check ((Status $r 'GitLab.writes') -ceq 'NOT_TESTED') 'read success not write authorization'
$r=Run @{SyntheticFixture='Denied'}
Check ($r.requests -eq 1 -and (Status $r 'GitLab.version') -ceq 'DENIED') 'first denial stops'
Check ((Status $r 'GitLab.tree') -ceq 'NOT_TESTED') 'no later requests after denial'
$r=Run @{SyntheticFixture='Unavailable'}
Check ($r.requests -eq 1 -and (Status $r 'GitLab.version') -ceq 'UNKNOWN') 'transport failure stops'
$r=Run @{SyntheticFixture='Partial'}
Check ($r.requests -eq 12 -and (Status $r 'GitLab.runners') -ceq 'UNKNOWN' -and (Status $r 'GitLab.packages') -ceq 'UNKNOWN') '404 does not prove absence'
foreach($u in @('http://127.0.0.1:1','https://user:pass@invalid.example','https://invalid.example/?secret=x','https://invalid.example/#x','https://invalid.example/api/v4')){
 $rejected=$false
 try{$null=Run @{BaseUri=$u;ProjectId=1;AuthorizedRead=$true}}catch{$rejected=$true}
 Check $rejected 'invalid endpoint rejected prior to network'
}
Check (@($r.results|Group-Object name|Where-Object Count -gt 1).Count -eq 0) 'unique probe identifiers'
Write-Host "QUALIFIED: $n GitLab service census contract assertions on $($PSVersionTable.PSVersion)"
