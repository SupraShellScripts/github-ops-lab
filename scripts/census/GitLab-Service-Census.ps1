# Explicitly authorized, bounded, read-only service census. No installation.
# Production accepts only HTTPS; fixture transport is local in-process, never network.
[CmdletBinding(DefaultParameterSetName='Passive')]
param(
 [Parameter(ParameterSetName='Live',Mandatory=$true)][uri]$BaseUri,
 [Parameter(ParameterSetName='Live',Mandatory=$true)][ValidateRange(1,2147483647)][int]$ProjectId,
 [Parameter(ParameterSetName='Live')][switch]$AuthorizedRead,
 [Parameter(ParameterSetName='Live')][securestring]$AccessToken,
 [Parameter(ParameterSetName='Fixture',Mandatory=$true)][ValidateSet('Available','Denied','Partial','Unavailable')][string]$SyntheticFixture
)
$ErrorActionPreference='Stop'
$rows=@()
$script:requests=0
$script:stop=$false
$script:tokenText=$null
function Row([string]$name,[string]$status,[string]$detail){
 [pscustomobject]@{name=$name;status=$status;detail=$detail}
}
function Request([string]$name,[string]$path){
 if($script:stop){return Row $name 'NOT_TESTED' 'Stopped after denial or transport failure.'}
 if($script:requests -ge 12){return Row $name 'NOT_TESTED' 'Request budget reached.'}
 $script:requests++
 if($SyntheticFixture){
  if($SyntheticFixture -eq 'Denied'){ $script:stop=$true;return Row $name 'DENIED' 'Synthetic HTTP 401.'}
  if($SyntheticFixture -eq 'Unavailable'){ $script:stop=$true;return Row $name 'UNKNOWN' 'Synthetic transport failure.'}
  if($SyntheticFixture -eq 'Partial' -and $name -in @('GitLab.runners','GitLab.packages')){return Row $name 'UNKNOWN' 'Synthetic HTTP 404; not proof of absence.'}
  return Row $name 'PASS' 'Synthetic successful response; no live request.'
 }
 try{
  $headers=@{Accept='application/json'}
  if($script:tokenText){$headers['PRIVATE-TOKEN']=$script:tokenText}
  $url=$script:base+$path
  # Only fixed GET paths; never follow redirects or weaken certificate validation.
  $response=Invoke-WebRequest -Uri $url -Headers $headers -Method Get -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 10 -ErrorAction Stop
  $code=[int]$response.StatusCode
  if($code -lt 200 -or $code -gt 299){$script:stop=$true;return Row $name 'UNKNOWN' ('HTTP '+$code+'; stopped.')}
  if([string]$response.Headers['Content-Type'] -notmatch 'application/(json|[A-Za-z0-9.+-]+\+json)'){
   $script:stop=$true;return Row $name 'UNKNOWN' 'Unexpected response type; stopped.'
  }
  # Never echo the body or internal metadata. A valid JSON response is evidence of readable API only.
  if($response.Content.Length -gt 1048576){$script:stop=$true;return Row $name 'UNKNOWN' 'Response exceeds parsing budget; stopped.'}
  $parsed=ConvertFrom-Json -InputObject $response.Content
  if($name -eq 'GitLab.version' -and $parsed.version -is [string] -and $parsed.version -match '^\d{1,4}\.\d{1,4}\.\d{1,4}([.-][A-Za-z0-9.-]{1,32})?$'){
   return Row $name 'PASS' ('Version '+$parsed.version)
  }
  return Row $name 'PASS' 'Authorized GET returned JSON; write permission not tested.'
 }catch{
  $code=0
  if($_.Exception.Response){try{$code=[int]$_.Exception.Response.StatusCode}catch{$code=0}}
  if($code -in @(401,403)){ $script:stop=$true;return Row $name 'DENIED' ('HTTP '+$code+'; no retries.')}
  if($code -eq 404){return Row $name 'UNKNOWN' 'HTTP 404; absent or hidden.'}
  $script:stop=$true
  if($code -gt 0){return Row $name 'UNKNOWN' ('HTTP '+$code+'; stopped.')}
  return Row $name 'UNKNOWN' 'Transport or response error; stopped.'
 }finally{$headers=$null;$response=$null;$parsed=$null}
}
foreach($app in @('git.exe','ssh.exe','pwsh.exe')){
 $found=Get-Command -Name $app -CommandType Application -ErrorAction SilentlyContinue
 $rows+=Row ('Executable.'+$app) $(if($found){'PRESENT'}else{'UNKNOWN'}) 'Passive resolution only; never launched.'
}
$rows+=Row 'GitLab.ssh' 'NOT_TESTED' 'No SSH connection attempted.'
$rows+=Row 'GitLab.git_http' 'NOT_TESTED' 'No Git protocol negotiation attempted.'
$rows+=Row 'GitLab.writes' 'NOT_TESTED' 'No writes, branch creation, or pipelines triggered.'
$rows+=Row 'GitLab.authentication_methods' 'NOT_TESTED' 'No guessing or enumeration of credentials.'
if($SyntheticFixture -or ($PSCmdlet.ParameterSetName -eq 'Live' -and $AuthorizedRead)){
 if(-not $SyntheticFixture){
  if(-not $BaseUri.IsAbsoluteUri -or $BaseUri.Scheme -cne 'https' -or $BaseUri.UserInfo -or $BaseUri.Query -or $BaseUri.Fragment -or -not $BaseUri.Host){throw 'Explicit approved HTTPS base without credentials, query or fragment required.'}
  if($BaseUri.AbsolutePath -match '(^|/)api(/|$)'){throw 'Supply instance root, not API endpoint.'}
  $script:base=$BaseUri.AbsoluteUri.TrimEnd('/')+'/api/v4'
  if($AccessToken){
   if($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage'){throw 'Approved token conversion requires FullLanguage; no alternative attempted.'}
   $c=New-Object System.Management.Automation.PSCredential('token',$AccessToken)
   $script:tokenText=$c.GetNetworkCredential().Password
   if($script:tokenText -notmatch '^[!-~]{1,512}$'){throw 'Invalid token shape.'}
  }
 }
 try{
  $rows+=Request 'GitLab.version' '/version'
  $rows+=Request 'GitLab.authenticated_user' '/user'
  # No broad group or repository enumeration; scope to one explicit project.
  $prefix='/projects/'+$(if($SyntheticFixture){'1'}else{[string]$ProjectId})
  foreach($spec in @(
   @('GitLab.project',''),
   @('GitLab.tree','/repository/tree?per_page=1'),
   @('GitLab.branches','/repository/branches?per_page=1'),
   @('GitLab.commits','/repository/commits?per_page=1'),
   @('GitLab.merge_requests','/merge_requests?per_page=1'),
   @('GitLab.issues','/issues?per_page=1'),
   @('GitLab.pipelines','/pipelines?per_page=1'),
   @('GitLab.runners','/runners?per_page=1'),
   @('GitLab.packages','/packages?per_page=1'),
   @('GitLab.protected_branches','/protected_branches?per_page=1')
  )){
   $rows+=Request $spec[0] ($prefix+$spec[1])
  }
 }finally{$script:tokenText=$null;$c=$null}
}else{
 $rows+=Row 'GitLab.api' 'NOT_TESTED' 'Passive by default. Explicit endpoint, project and authorization required.'
}
[pscustomobject]@{schema='service.gitlab-census.v1';mode=$(if($SyntheticFixture){'synthetic'}elseif($AuthorizedRead){'authorized-read'}else{'passive'});requests=$script:requests;results=$rows}|ConvertTo-Json -Depth 6
