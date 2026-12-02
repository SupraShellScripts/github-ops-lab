# Source-only experimental DLE remote command facade.
[CmdletBinding()]
param(
 [Parameter(Mandatory)][ValidateSet('Inspect','Publish','Restore')][string]$Command,
 [Parameter(Mandatory)][uri]$RemoteUri,
 [Parameter(Mandatory)][string]$WorksetId,
 [string]$RepositoryPath,
 [string]$DestinationPath,
 [string]$ExpectedRemoteHead,
 [pscredential]$Credential,
 [switch]$AuthorizedRead,
 [switch]$AuthorizedWrite,
 [ValidateSet('Json','Human')][string]$OutputFormat='Json'
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'PSGitLiteRemote.psm1') -ErrorAction Stop
$common=@{RemoteUri=$RemoteUri;WorksetId=$WorksetId;Credential=$Credential}
switch($Command){
 Inspect {$result=Get-GitLiteRemoteHead @common -AuthorizedRead:$AuthorizedRead}
 Publish {
  if(!$RepositoryPath -or !$ExpectedRemoteHead){throw 'REMOTE_PUBLISH_ARGUMENTS_REQUIRED'}
  $result=Publish-GitLiteDleRemote @common -RepositoryPath $RepositoryPath -ExpectedRemoteHead $ExpectedRemoteHead -AuthorizedWrite:$AuthorizedWrite
 }
 Restore {
  if(!$DestinationPath -or !$ExpectedRemoteHead){throw 'REMOTE_RESTORE_ARGUMENTS_REQUIRED'}
  $result=Restore-GitLiteDleRemote @common -DestinationPath $DestinationPath -ExpectedRemoteHead $ExpectedRemoteHead -AuthorizedRead:$AuthorizedRead
 }
}
if($OutputFormat -eq 'Json'){$result|ConvertTo-Json -Depth 6 -Compress}
else{foreach($key in ($result.Keys|Sort-Object)){Write-Output ($key+': '+$result[$key])}}
