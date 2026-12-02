$ErrorActionPreference='Stop'
$entry=Join-Path $PSScriptRoot '../scripts/census/Bootstrap-Census.ps1'
$root=Join-Path $env:RUNNER_TEMP ('bootstrap-integration-'+(New-Guid))
$null=New-Item -ItemType Directory -Path $root
$n=0
function Check($ok,$label){if(-not $ok){throw "FAIL: $label"};$script:n++;Write-Host "PASS: $label"}
function Run([hashtable]$options){return ConvertFrom-Json ((& $entry @options)-join [Environment]::NewLine)}
try{
 $r=Run @{ScratchRoot=$root}
 Check ($r.schema -ceq 'native.bootstrap.v1' -and $r.native.mode -ceq 'passive' -and $r.gitlab.requests -eq 0) 'unified passive census'
 Check (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 0) 'passive leaves scratch unchanged'
 Check (@($r.provider_assessment|Where-Object active).Count -eq 0 -and $r.automatic_activation -eq $false) 'no implicit provider activation'
 Check (@($r.provider_assessment|Where-Object qualification -ne 'UNQUALIFIED').Count -eq 0) 'presence does not imply qualification'
 $r=Run @{ScratchRoot=$root;GitLabBaseUri='https://invalid.example';GitLabProjectId=1}
 Check ($r.gitlab.requests -eq 0) 'endpoint without read authorization is passive'
 $r=Run @{ScratchRoot=$root;LocalTests=$true}
 Check ((@($r.provider_assessment|Where-Object provider -eq 'FileBacked')[0].qualification) -ceq 'PRIMITIVES_PASS') 'file storage primitives qualified only'
 Check ((@($r.provider_assessment|Where-Object provider -eq 'ESE')[0].qualification) -ceq 'UNQUALIFIED') 'ESE not implicitly qualified'
 Check (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 0) 'local cleanup'
 $rejected=$false;try{$null=Run @{GitLabAuthorizedRead=$true}}catch{$rejected=$true}
 Check $rejected 'no unspecified authenticated requests'
 $rs=[runspacefactory]::CreateRunspace();$rs.Open();$ps=[powershell]::Create();$ps.Runspace=$rs
 try {
  $rs.SessionStateProxy.LanguageMode='ConstrainedLanguage'
  $null=$ps.AddCommand($entry)
  $out=$ps.Invoke()
  if($ps.HadErrors){$ps.Streams.Error|ForEach-Object {Write-Host ('Synthetic CLM '+$_.FullyQualifiedErrorId)};throw 'CLM bootstrap failed'}
  $r=ConvertFrom-Json ($out -join [Environment]::NewLine)
  Check ($r.gitlab.requests -eq 0 -and $r.automatic_activation -eq $false) 'unified passive bootstrap under simulated CLM'
 }finally{$ps.Dispose();$rs.Dispose()}
 Write-Host "QUALIFIED: $n integrated bootstrap assertions on $($PSVersionTable.PSVersion)"
}finally{Remove-Item -LiteralPath $root -Recurse -Force}
