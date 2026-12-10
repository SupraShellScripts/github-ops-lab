# Tests the actual generic census entry point, not just its primitives.
$ErrorActionPreference='Stop'
$scriptPath=Join-Path $PSScriptRoot '../scripts/census/Native-Windows-Census.ps1'
$root=Join-Path $env:RUNNER_TEMP ('census-exact-'+(New-Guid))
$null=New-Item -ItemType Directory -Path $root
$checks=0
function Check($ok,[string]$name){if(-not $ok){throw "FAIL: $name"};$script:checks++;Write-Host "PASS: $name"}
function ReadCensus([hashtable]$options){$raw=& $scriptPath @options;return ConvertFrom-Json -InputObject ($raw -join [Environment]::NewLine)}
function Status($r,$name){$rows=@($r.results|Where-Object {$_.name -ceq $name});if($rows.Count -ne 1){throw "Expected exactly one result: $name"};return $rows[0].status}
function Fixture([string]$name,[int]$version=23,[int]$offset=1024,[int]$type=129){
 [byte[]]$bytes=New-Object byte[] 2048
 $bytes[0]=33;$bytes[1]=66;$bytes[2]=68;$bytes[3]=78;$bytes[8]=83;$bytes[9]=77;$bytes[10]=$version
 if($version -in 14,15){
  $bytes[460]=128
  [Array]::Copy([BitConverter]::GetBytes([uint32]$offset),0,$bytes,188,4)
  [Array]::Copy([BitConverter]::GetBytes([uint32]1536),0,$bytes,196,4)
  $trailer=500
 } else {
  $bytes[512]=128
  [Array]::Copy([BitConverter]::GetBytes([uint64]$offset),0,$bytes,224,8)
  [Array]::Copy([BitConverter]::GetBytes([uint64]1536),0,$bytes,240,8)
  $trailer=496
 }
 $bytes[(1024+$trailer)]=$type;$bytes[(1025+$trailer)]=$type
 $bytes[(1536+$trailer)]=128;$bytes[(1537+$trailer)]=128
 $p=Join-Path $root ($name+'.pst');[IO.File]::WriteAllBytes($p,$bytes);return $p
}
try{
 $tokens=$null;$errors=$null
 $null=[System.Management.Automation.Language.Parser]::ParseFile($scriptPath,[ref]$tokens,[ref]$errors)
 Check (@($errors).Count -eq 0) 'actual census parses'
 $r=ReadCensus @{ScratchRoot=$root}
 Check ($r.schema -ceq 'native.windows-census.v1' -and $r.script_version -ceq '0.4.0') 'versioned machine-readable output'
 Check ($r.mode -ceq 'passive') 'passive by default'
 Check ((Status $r 'ESE.functional') -ceq 'NOT_TESTED' -and (Status $r 'Network.https') -ceq 'NOT_TESTED' -and (Status $r 'PST.header_read') -ceq 'NOT_TESTED') 'active probes not implicitly exercised'
 Check ((Status $r 'Network.ssh') -ceq 'NOT_TESTED') 'SSH not implicitly exercised'
 Check (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 0) 'passive scratch untouched'
 Check (@($r.results|Group-Object name|Where-Object Count -gt 1).Count -eq 0) 'unique probe identifiers'
 $r=ReadCensus @{ScratchRoot=$root;LocalTests=$true;ArchiveTest=$true;DotNetReadTest=$true;EseTest=$true}
 foreach($n in @('Local.scratch','Local.binary_roundtrip','Local.binary_bounded_read','Local.sha256','Local.utf8_roundtrip','Local.json_roundtrip','Local.xml_parse','Local.rename_and_append','Local.managed_random_read','Local.zip_roundtrip','Local.cleanup','ESE.compile','ESE.reopen_table','ESE.engine_cleanup','ESE.functional')){
  Check ((Status $r $n) -ceq 'PASS') "exact $n"
 }
 Check (@($r.results|Where-Object status -in @('ERROR','FAIL')).Count -eq 0) 'no failed functional probes'
 if((Status $r 'ESE.file_cleanup') -cne 'PASS'){ $r.results|Where-Object name -eq 'ESE.file_cleanup'|ConvertTo-Json -Compress|Write-Host; Get-ChildItem -LiteralPath $root -Force -Recurse|ForEach-Object { Write-Host ('Synthetic remainder: '+$_.Name+' directory='+$_.PSIsContainer) } }
 Check ((Status $r 'ESE.file_cleanup') -ceq 'PASS') 'ESE cleanup'
 Check (@(Get-ChildItem -LiteralPath $root -Force).Count -eq 0) 'synthetic scratch cleaned'
 foreach($v in 14,15,23){
  $p=Fixture ("version"+$v) $v
  $sha=(Get-FileHash -LiteralPath $p).Hash
  $r=ReadCensus @{PstPath=$p;PstRootTest=$true;ScratchRoot=$root}
  foreach($n in @('PST.header_read','PST.header_parse','PST.root_NBT','PST.root_BBT')){Check ((Status $r $n) -ceq 'PASS') "$v $n"}
  Check ((Get-FileHash -LiteralPath $p).Hash -ceq $sha) "$v immutable source"
 }
 $p=Fixture 'bad-offset' 23 1025
 $r=ReadCensus @{PstPath=$p;PstRootTest=$true}
 Check ((Status $r 'PST.root_NBT') -ceq 'FAIL' -and @($r.results|Where-Object name -eq 'PST.root_BBT').Count -eq 0) 'invalid root stops subsequent reads'
 $p=Fixture 'bad-trailer' 23 1024 128
 $r=ReadCensus @{PstPath=$p;PstRootTest=$true}
 Check ((Status $r 'PST.root_NBT') -ceq 'FAIL') 'unexpected root type rejected'
 $p=Fixture 'unsupported' 37
 $r=ReadCensus @{PstPath=$p;PstRootTest=$true}
 Check ((Status $r 'PST.root_read') -ceq 'NOT_TESTED') 'unsupported version not traversed'
 $p=Join-Path $root 'short.pst';[IO.File]::WriteAllBytes($p,[byte[]]@(33,66,68,78))
 $r=ReadCensus @{PstPath=$p;PstRootTest=$true}
 Check ((Status $r 'PST.header_parse') -ceq 'FAIL') 'truncated signature rejected'
 $r=ReadCensus @{ScratchRoot=$root;HttpsEndpoint='http://127.0.0.1:1/'}
 Check ((Status $r 'Network.https') -ceq 'ERROR') 'insecure endpoint refused before request'
 # Provider-independent simulation, not WDAC or AppLocker enforcement.
 $rs=[runspacefactory]::CreateRunspace();$rs.Open()
 $ps=[powershell]::Create();$ps.Runspace=$rs
 try {
  $rs.SessionStateProxy.LanguageMode='ConstrainedLanguage'
  $null=$ps.AddCommand($scriptPath).AddParameter('EseTest',$true)
  $output=$ps.Invoke()
  if($ps.HadErrors){foreach($e in $ps.Streams.Error){Write-Host ('Synthetic CLM error: '+$e.FullyQualifiedErrorId+'; '+$e.Exception.Message+'; '+$e.InvocationInfo.PositionMessage)};throw 'Constrained Language synthetic invocation produced errors'}
  $clm=ConvertFrom-Json ($output -join [Environment]::NewLine)
  Check ((Status $clm 'ESE.functional') -ceq 'NOT_TESTED') 'simulated constrained mode skips native compilation'
  Check ((@($clm.results|Where-Object name -eq 'PowerShell.language_mode')[0].detail) -ceq 'ConstrainedLanguage') 'constrained mode observed'
 } finally {$ps.Dispose();$rs.Dispose()}
 Write-Host "QUALIFIED: $checks exact entry-point assertions on $($PSVersionTable.PSVersion)"
}finally{Remove-Item -LiteralPath $root -Recurse -Force}
