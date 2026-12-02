# Source-only entry point. Passive unless individual probes are selected.
[CmdletBinding()]
param(
 [switch]$LocalTests,[switch]$ArchiveTest,[switch]$DotNetReadTest,[switch]$EseTest,
 [string]$PstPath,[switch]$PstRootTest,[string]$HttpsEndpoint,
 [string]$ScratchRoot=$env:TEMP,
 [uri]$GitLabBaseUri,[int]$GitLabProjectId,
 [switch]$GitLabAuthorizedRead,[securestring]$GitLabAccessToken
)
$ErrorActionPreference='Stop'
$nativePath=Join-Path $PSScriptRoot 'Native-Windows-Census.ps1'
$gitPath=Join-Path $PSScriptRoot 'GitLab-Service-Census.ps1'
if($GitLabAuthorizedRead -and (-not $GitLabBaseUri -or $GitLabProjectId -lt 1)){throw 'Explicit GitLab instance and project required.'}
$opt=@{LocalTests=$LocalTests;ArchiveTest=$ArchiveTest;DotNetReadTest=$DotNetReadTest;EseTest=$EseTest;PstRootTest=$PstRootTest;ScratchRoot=$ScratchRoot}
if($PstPath){$opt.PstPath=$PstPath}
if($HttpsEndpoint){$opt.HttpsEndpoint=$HttpsEndpoint}
$native=ConvertFrom-Json ((& $nativePath @opt)-join [Environment]::NewLine)
$gitOpt=@{}
if($GitLabAuthorizedRead){$gitOpt=@{BaseUri=$GitLabBaseUri;ProjectId=$GitLabProjectId;AuthorizedRead=$true};if($GitLabAccessToken){$gitOpt.AccessToken=$GitLabAccessToken}}
$git=ConvertFrom-Json ((& $gitPath @gitOpt)-join [Environment]::NewLine)
function HasPass($r,[string]$name){return (@($r.results|Where-Object {$_.name -ceq $name -and $_.status -ceq 'PASS'}).Count -eq 1)}
$decisions=@()
$localOk=(HasPass $native 'Local.binary_roundtrip') -and (HasPass $native 'Local.sha256') -and (HasPass $native 'Local.json_roundtrip')
$decisions+=@{provider='FileBacked';qualification=$(if($localOk){'PRIMITIVES_PASS'}else{'UNQUALIFIED'});active=$false}
$eseOk=HasPass $native 'ESE.functional'
$decisions+=@{provider='ESE';qualification=$(if($eseOk){'TABLE_LIFECYCLE_ONLY'}else{'UNQUALIFIED'});active=$false}
$decisions+=@{provider='PST';qualification=$(if((HasPass $native 'PST.root_NBT') -and (HasPass $native 'PST.root_BBT')){'ROOT_READS_ONLY'}else{'UNQUALIFIED'});active=$false}
$decisions+=@{provider='Reasoning';qualification=$(if(HasPass $native 'Network.https'){'HTTPS_RESPONSE_ONLY'}else{'UNQUALIFIED'});active=$false}
$gitOk=(HasPass $git 'GitLab.authenticated_user') -and (HasPass $git 'GitLab.project') -and (HasPass $git 'GitLab.tree')
$decisions+=@{provider='GitLab';qualification=$(if($gitOk){'READ_ONLY_OBSERVED'}else{'UNQUALIFIED'});active=$false}
$decisions+=@{provider='SSH';qualification='UNQUALIFIED';active=$false}
@{schema='native.bootstrap.v1';version='0.1.0-candidate';native=$native;gitlab=$git;provider_assessment=$decisions;automatic_activation=$false}|ConvertTo-Json -Depth 10
