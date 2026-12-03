# PSGitLite DLE smart HTTP v0 SHA-1 transport, experimental bounded subset.
# Native PowerShell / built-in .NET. No git.exe, shell execution or credential discovery.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'psgitlite-dle/PSGitLiteDle.psm1') -ErrorAction Stop
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'psgitlite-native/PSGitLiteCore.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'PSGitLiteWirePack.psm1') -ErrorAction Stop
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'psgitlite-dle/PSGitLiteRecoveryV2.psm1')
$script:Ascii=[Text.Encoding]::ASCII
$script:Utf8=[Text.UTF8Encoding]::new($false,$true)
$script:Zero='0'*40
$script:Limit=17825792
function Assert-Oid([string]$id){if($id -cnotmatch '^[0-9a-f]{40}$'){throw 'REMOTE_OID_REQUIRED'}}
function RemoteRef([string]$workset){
 if($workset -cnotmatch '^[a-z0-9][a-z0-9_-]{0,47}$'){throw 'REMOTE_WORKSET_LOWERCASE_REQUIRED'}
 return 'refs/heads/dle-'+$workset
}
function Validate-Remote([uri]$uri,[switch]$SyntheticLoopback,[pscredential]$Credential){
 if(!$uri.IsAbsoluteUri -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or !$uri.Host -or
    $uri.AbsolutePath -cnotmatch '^/[A-Za-z0-9._/-]+\.git$' -or $uri.AbsolutePath -match '(^|/)\.\.?(/|$)|//'){
  throw 'REMOTE_EXPLICIT_REPOSITORY_URI_REQUIRED'
 }
 if($SyntheticLoopback){
  if($uri.Scheme -cne 'http' -or $uri.Host -cne '127.0.0.1' -or $Credential){throw 'REMOTE_SYNTHETIC_LOOPBACK_ONLY'}
 }elseif($uri.Scheme -cne 'https'){throw 'REMOTE_HTTPS_REQUIRED'}
}
function Request([uri]$uri,[string]$service,[string]$method,[byte[]]$body,[pscredential]$credential,[switch]$SyntheticLoopback){
 Validate-Remote $uri -SyntheticLoopback:$SyntheticLoopback -Credential $credential
 $target=$uri.AbsoluteUri.TrimEnd('/')
 if($method -ceq 'GET'){$target+='/info/refs?service=git-'+$service;$expected='application/x-git-'+$service+'-advertisement'}
 else{$target+='/git-'+$service;$expected='application/x-git-'+$service+'-result'}
 $req=[Net.HttpWebRequest][Net.WebRequest]::Create($target)
 $req.Method=$method;$req.AllowAutoRedirect=$false;$req.Timeout=30000;$req.ReadWriteTimeout=30000
 $req.CachePolicy=[Net.Cache.RequestCachePolicy]::new([Net.Cache.RequestCacheLevel]::NoCacheNoStore)
 $req.UseDefaultCredentials=$false;$req.Accept=$expected;$req.UserAgent='PSGitLite-DLE-RDTE/0.1'
 if($credential){
  $name=$credential.UserName
  if(!$name -or $name.Contains(':') -or $name -match '[\x00-\x1f]'){throw 'REMOTE_CREDENTIAL_SHAPE'}
  $password=$credential.GetNetworkCredential().Password
  if(!$password -or $password -match '[\x00-\x1f]'){throw 'REMOTE_CREDENTIAL_SHAPE'}
  $auth=[Convert]::ToBase64String($script:Utf8.GetBytes($name+':'+$password))
  $req.Headers['Authorization']='Basic '+$auth
  $password=$null;$auth=$null
 }
 $response=$null;$stream=$null;$out=$null
 try{
  if($method -ceq 'POST'){
   if(!$body -or $body.Length -gt $script:Limit){throw 'REMOTE_REQUEST_BOUND'}
   $req.ContentType='application/x-git-'+$service+'-request';$req.ContentLength=$body.Length
   $w=$req.GetRequestStream();try{$w.Write($body,0,$body.Length)}finally{$w.Dispose()}
  }
  $response=$req.GetResponse()
  if([int]$response.StatusCode -ne 200){throw 'REMOTE_HTTP_STATUS'}
  if(([string]$response.ContentType).Split(';')[0].Trim() -cne $expected){throw 'REMOTE_CONTENT_TYPE'}
  if($response.ContentLength -gt $script:Limit){throw 'REMOTE_RESPONSE_BOUND'}
  $stream=$response.GetResponseStream();$out=[IO.MemoryStream]::new();$buf=New-Object byte[] 16384
  while(($n=$stream.Read($buf,0,$buf.Length)) -gt 0){if($out.Length+$n -gt $script:Limit){throw 'REMOTE_RESPONSE_BOUND'};$out.Write($buf,0,$n)}
  return ,$out.ToArray()
 }catch [Net.WebException] {
  $code=0;if($_.Exception.Response){try{$code=[int]$_.Exception.Response.StatusCode}finally{$_.Exception.Response.Close()}}
  if($code -in @(401,403)){throw 'REMOTE_AUTHORIZATION_DENIED_STOP'}
  if($method -ceq 'POST'){throw ('REMOTE_POST_UNCERTAIN_RECONCILE_HTTP_'+$code)}
  throw ('REMOTE_READ_FAILED_HTTP_'+$code)
 }finally{
  if($stream){$stream.Dispose()};if($response){$response.Close()};if($out){$out.Dispose()}
  $req.Abort()
 }
}
function Pkt([string]$text){
 $b=$script:Utf8.GetBytes($text);if($b.Length -gt 65516){throw 'REMOTE_PKT_LIMIT'}
 return ,([byte[]]($script:Ascii.GetBytes(('{0:x4}' -f ($b.Length+4)))+$b))
}
function ReadPkt([byte[]]$b,[ref]$p){
 if($p.Value+4 -gt $b.Length){throw 'REMOTE_PKT_TRUNCATED'}
 $s=$script:Ascii.GetString($b,$p.Value,4);if($s -cnotmatch '^[a-fA-F0-9]{4}$'){throw 'REMOTE_PKT_LENGTH'}
 $n=[Convert]::ToInt32($s,16);$p.Value+=4
 if(!$n){return @{flush=$true;text=''}}
 if($n -lt 4 -or $n -gt 65520 -or $p.Value+$n-4 -gt $b.Length){throw 'REMOTE_PKT_RANGE'}
 $t=$script:Utf8.GetString($b,$p.Value,$n-4);$p.Value+=$n-4
 return @{flush=$false;text=$t}
}
function Advertisement([uri]$uri,[string]$service,[pscredential]$credential,[switch]$SyntheticLoopback){
 $bytes=Request $uri $service 'GET' $null $credential -SyntheticLoopback:$SyntheticLoopback
 [int]$p=0;$h=ReadPkt $bytes ([ref]$p)
 if($h.flush -or $h.text.TrimEnd([char]10) -cne ('# service=git-'+$service)){throw 'REMOTE_SERVICE_ADVERTISEMENT'}
 $flush=ReadPkt $bytes ([ref]$p);if(!$flush.flush){throw 'REMOTE_SERVICE_FLUSH'}
 $refs=New-Object Collections.ArrayList;$caps=@();$first=$true;$seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
 while($true){
  $r=ReadPkt $bytes ([ref]$p);if($r.flush){break}
  $t=$r.text.TrimEnd([char]10)
  $nul=$t.IndexOf([char]0)
  if($nul -ge 0){if(!$first){throw 'REMOTE_CAPABILITY_POSITION'};$caps=@($t.Substring($nul+1).Split(' ')|Where-Object {$_});$t=$t.Substring(0,$nul)}
  $first=$false
  if($t -cnotmatch '^([0-9a-f]{40}) ([^ \x00-\x1f]+)$'){throw 'REMOTE_REF_ADVERTISEMENT'}
  $oid=$Matches[1];$name=$Matches[2]
  if($oid -ceq $script:Zero -and $name -ceq 'capabilities^{}'){continue}
  if(!$seen.Add($name) -or $refs.Count -ge 4096){throw 'REMOTE_REF_BOUND_OR_DUPLICATE'}
  [void]$refs.Add(@{name=$name;oid=$oid})
 }
 if($p -ne $bytes.Length){throw 'REMOTE_ADVERTISEMENT_TRAILING_BYTES'}
 foreach($c in $caps){if($c.StartsWith('object-format=') -and $c -cne 'object-format=sha1'){throw 'REMOTE_SHA1_ONLY'}}
 return @{refs=@($refs.ToArray());capabilities=$caps}
}
function Head($ad,[string]$ref){
 $found=@($ad.refs|Where-Object {$_.name -ceq $ref})
 if($found.Count -gt 1){throw 'REMOTE_DUPLICATE_REF'};if(!$found.Count){return $script:Zero};return [string]$found[0].oid
}
function Get-GitLiteRemoteHead {
 [CmdletBinding()]param([Parameter(Mandatory)][uri]$RemoteUri,[Parameter(Mandatory)][string]$WorksetId,[switch]$AuthorizedRead,[pscredential]$Credential,[switch]$SyntheticLoopback)
 if(!$AuthorizedRead){throw 'REMOTE_READ_NOT_AUTHORIZED'}
 $ref=RemoteRef $WorksetId;$ad=Advertisement $RemoteUri 'upload-pack' $Credential -SyntheticLoopback:$SyntheticLoopback
 return @{ref=$ref;head=(Head $ad $ref);protocol='smart-http-v0-sha1';reference_count=$ad.refs.Count;write_authority=$false}
}
function Objects([string]$root,[string]$workset){
 $snap=Get-GitLiteDleSnapshot -RepositoryPath $root -WorksetId $workset
 if(!$snap.Head -or $snap.LockPresent){throw 'REMOTE_LOCAL_DLE_NOT_READY'}
 $history=@(Get-GitLiteDleHistory -RepositoryPath $root -WorksetId $workset -MaxCount 128)
 if(!$history.Count -or $history[0].Head -cne $snap.Head -or $history[-1].Parent){throw 'REMOTE_HISTORY_BOUND'}
 $chronological=@($history);[array]::Reverse($chronological)
 $decision=Get-PSGitLiteRecoveryDecision -Events @($chronological|ForEach-Object {$_.Event})
 $set=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
 $list=New-Object Collections.ArrayList
 foreach($h in $history){
  $commit=Get-GitLiteObject -RepositoryPath $root -Sha $h.Head
  if($commit.Type -cne 'commit'){throw 'REMOTE_COMMIT_TYPE'}
  if($set.Add($h.Head)){[void]$list.Add($h.Head)}
  $header=$script:Utf8.GetString($commit.Data).Split([char]10)[0]
  if($header -cnotmatch '^tree ([0-9a-f]{40})$'){throw 'REMOTE_COMMIT_TREE'}
  $tid=$Matches[1];$tree=Get-GitLiteObject -RepositoryPath $root -Sha $tid
  if($tree.Type -cne 'tree'){throw 'REMOTE_TREE_TYPE'}
  if($set.Add($tid)){[void]$list.Add($tid)}
  $p=0
  foreach($name in @('baton.md','checkpoint.json','event.json')){
   $nul=[Array]::IndexOf($tree.Data,[byte]0,$p)
   if($nul -lt 0 -or $nul+21 -gt $tree.Data.Length -or $script:Ascii.GetString($tree.Data,$p,$nul-$p) -cne ('100644 '+$name)){throw 'REMOTE_TREE_ENTRY'}
   $id=([BitConverter]::ToString($tree.Data,$nul+1,20)).Replace('-','').ToLowerInvariant()
   $blob=Get-GitLiteObject -RepositoryPath $root -Sha $id;if($blob.Type -cne 'blob'){throw 'REMOTE_BLOB_TYPE'}
   if($set.Add($id)){[void]$list.Add($id)};$p=$nul+21
  }
  if($p -ne $tree.Data.Length){throw 'REMOTE_TREE_TRAILING'}
 }
 $check=Get-GitLiteDleSnapshot -RepositoryPath $root -WorksetId $workset
 if($check.Head -cne $snap.Head -or $check.LockPresent){throw 'REMOTE_LOCAL_CHANGED'}
 return @{head=$snap.Head;history=@($history.Head);object_ids=@($list.ToArray());recovery=$decision.Verdict}
}
function Publish-GitLiteDleRemote {
 [CmdletBinding()]param(
 [Parameter(Mandatory)][uri]$RemoteUri,[Parameter(Mandatory)][string]$RepositoryPath,[Parameter(Mandatory)][string]$WorksetId,
 [Parameter(Mandatory)][string]$ExpectedRemoteHead,[switch]$AuthorizedWrite,[pscredential]$Credential,[switch]$SyntheticLoopback)
 if(!$AuthorizedWrite){throw 'REMOTE_WRITE_NOT_AUTHORIZED'}
 Assert-Oid $ExpectedRemoteHead;$ref=RemoteRef $WorksetId
 $local=Objects $RepositoryPath $WorksetId
 $ad=Advertisement $RemoteUri 'receive-pack' $Credential -SyntheticLoopback:$SyntheticLoopback
 $old=Head $ad $ref
 if($old -ceq $local.head){return @{status='ALREADY_SYNCED';head=$old;ref=$ref;post_performed=$false}}
 if($old -cne $ExpectedRemoteHead){throw 'REMOTE_STALE_HEAD'}
 if($old -cne $script:Zero -and $local.history -cnotcontains $old){throw 'REMOTE_NON_FAST_FORWARD'}
 if($ad.capabilities -cnotcontains 'report-status'){throw 'REMOTE_REPORT_STATUS_REQUIRED'}
 $pack=Write-GitLiteWirePack -RepositoryPath $RepositoryPath -ObjectIds $local.object_ids
 $command=$old+' '+$local.head+' '+$ref+[char]0+'report-status'+[char]10
 [byte[]]$body=(Pkt $command)+$script:Ascii.GetBytes('0000')+$pack
 $bytes=Request $RemoteUri 'receive-pack' 'POST' $body $Credential -SyntheticLoopback:$SyntheticLoopback
 [int]$p=0;$a=ReadPkt $bytes ([ref]$p);$b=ReadPkt $bytes ([ref]$p);$end=ReadPkt $bytes ([ref]$p)
 if($a.flush -or $a.text.TrimEnd([char]10) -cne 'unpack ok' -or $b.flush -or $b.text.TrimEnd([char]10) -cne ('ok '+$ref) -or !$end.flush -or $p -ne $bytes.Length){throw 'REMOTE_PUSH_NOT_CONFIRMED_RECONCILE'}
 # The server may already have committed the update. Never classify lost readback
 # as an ordinary retryable read error or automatically replay the POST.
 try {
  $readback=Get-GitLiteRemoteHead -RemoteUri $RemoteUri -WorksetId $WorksetId -AuthorizedRead -Credential $Credential -SyntheticLoopback:$SyntheticLoopback
 } catch {throw 'REMOTE_POST_READBACK_UNAVAILABLE_RECONCILE'}
 if($readback.head -cne $local.head){throw 'REMOTE_POST_READBACK_CHANGED_RECONCILE'}
 return @{status='PUBLISHED_VERIFIED';head=$local.head;previous_head=$old;ref=$ref;post_performed=$true;objects=$local.object_ids.Count}
}
function Assert-RestoreParent([string]$path){
 $parent=[IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($path))
 if(!$parent.Exists){throw 'REMOTE_RESTORE_PARENT_REQUIRED'}
 while($parent){if($parent.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'REMOTE_RESTORE_REPARSE'};$parent=$parent.Parent}
}
function Restore-GitLiteDleRemote {
 [CmdletBinding()]param(
 [Parameter(Mandatory)][uri]$RemoteUri,[Parameter(Mandatory)][string]$DestinationPath,[Parameter(Mandatory)][string]$WorksetId,
 [Parameter(Mandatory)][string]$ExpectedRemoteHead,[switch]$AuthorizedRead,[pscredential]$Credential,[switch]$SyntheticLoopback)
 if(!$AuthorizedRead){throw 'REMOTE_READ_NOT_AUTHORIZED'}
 Assert-Oid $ExpectedRemoteHead;if($ExpectedRemoteHead -ceq $script:Zero){throw 'REMOTE_EMPTY_RESTORE'}
 $ref=RemoteRef $WorksetId;$dest=[IO.Path]::GetFullPath($DestinationPath)
 if(Test-Path -LiteralPath $dest){throw 'REMOTE_RESTORE_FRESH_DESTINATION_REQUIRED'}
 Assert-RestoreParent $dest
 $ad=Advertisement $RemoteUri 'upload-pack' $Credential -SyntheticLoopback:$SyntheticLoopback
 if((Head $ad $ref) -cne $ExpectedRemoteHead){throw 'REMOTE_STALE_HEAD'}
 $caps=@();if($ad.capabilities -ccontains 'ofs-delta'){$caps+='ofs-delta'};if($ad.capabilities -ccontains 'no-progress'){$caps+='no-progress'}
 $want='want '+$ExpectedRemoteHead;if($caps.Count){$want+=' '+($caps -join ' ')};$want+=[char]10
 [byte[]]$body=(Pkt $want)+$script:Ascii.GetBytes('0000')+(Pkt ('done'+[char]10))
 $bytes=Request $RemoteUri 'upload-pack' 'POST' $body $Credential -SyntheticLoopback:$SyntheticLoopback
 [int]$p=0;$r=ReadPkt $bytes ([ref]$p)
 if($r.flush -or $r.text.TrimEnd([char]10) -cne 'NAK' -or $p+32 -gt $bytes.Length){throw 'REMOTE_FETCH_NEGOTIATION'}
 $pack=New-Object byte[] ($bytes.Length-$p);[Array]::Copy($bytes,$p,$pack,0,$pack.Length)
 # Stage in a uniquely named sibling. Never initialize or write into a destination
 # that a competing actor could have created during the network operation.
 Assert-RestoreParent $dest
 if(Test-Path -LiteralPath $dest){throw 'REMOTE_RESTORE_DESTINATION_CHANGED'}
 $stage=[IO.Path]::Combine([IO.Path]::GetDirectoryName($dest),('.psgl-'+[guid]::NewGuid().ToString('N')))
 if(Test-Path -LiteralPath $stage){throw 'REMOTE_RESTORE_STAGE_COLLISION'}
 $localRef=$null
 try{
  $null=Initialize-GitLiteDle -RepositoryPath $stage
  $imported=Import-GitLiteWirePack -RepositoryPath $stage -Pack $pack
  if($imported.object_ids -cnotcontains $ExpectedRemoteHead){throw 'REMOTE_FETCH_HEAD_MISSING'}
  $directory=Join-Path $stage '.git/refs/airea51/dle';[void][IO.Directory]::CreateDirectory($directory)
  $localRef=Join-Path $directory $WorksetId
  [IO.File]::WriteAllText($localRef,$ExpectedRemoteHead+[char]10,$script:Utf8)
  $local=Objects $stage $WorksetId
  if($local.head -cne $ExpectedRemoteHead -or $local.object_ids.Count -ne $imported.count){throw 'REMOTE_FETCH_CLOSURE'}
  $after=Get-GitLiteRemoteHead -RemoteUri $RemoteUri -WorksetId $WorksetId -AuthorizedRead -Credential $Credential -SyntheticLoopback:$SyntheticLoopback
  if($after.head -cne $ExpectedRemoteHead){throw 'REMOTE_FETCH_STALE_RECONCILE'}
  Assert-RestoreParent $dest
  if(Test-Path -LiteralPath $dest){throw 'REMOTE_RESTORE_DESTINATION_CHANGED'}
  # Same-parent move; a destination collision fails rather than merging trees.
  try{[IO.Directory]::Move($stage,$dest)}catch{throw 'REMOTE_RESTORE_PROMOTION_FAILED'}
 }catch{
  # Keep partial objects quarantined for local inspection, but no usable DLE ref.
  # Do not recursively remove a path that might be subject to external races.
  if($localRef -and [IO.File]::Exists($localRef)){[IO.File]::Delete($localRef)}
  throw
 }
 return @{status='RESTORED_VERIFIED_HISTORY';head=$ExpectedRemoteHead;ref=$ref;commits=$local.history.Count;objects=$local.object_ids.Count;recovery=$local.recovery;automatic_execution=$false}
}
Export-ModuleMember -Function Get-GitLiteRemoteHead,Publish-GitLiteDleRemote,Restore-GitLiteDleRemote
