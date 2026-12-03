# Independent native Git smart HTTP qualification. Git and Python are oracle-only.
$ErrorActionPreference='Stop'
# Keep the fixture root short: native Git temporary object names add path depth.
$root=Join-Path $env:RUNNER_TEMP ('rd-'+([guid]::NewGuid().ToString('N').Substring(0,12)))
$null=New-Item -ItemType Directory -Path $root
$serverRoot=Join-Path $root 'remotes';$null=New-Item -ItemType Directory -Path $serverRoot
Import-Module (Join-Path $PSScriptRoot 'PSGitLiteRemote.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot '../psgitlite-dle/PSGitLiteDle.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot '../psgitlite-dle/PSGitLiteRecoveryV2.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'PSGitLiteWirePack.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot '../psgitlite-native/PSGitLiteCore.psm1') -ErrorAction Stop
$checks=0;$process=$null
function Check($ok,[string]$name){if(!$ok){throw "FAIL: $name"};$script:checks++;Write-Host "PASS: $name"}
function Reject([scriptblock]$action,[string]$expected,[string]$name){
 $actual='';try{$null=& $action}catch{$actual=$_.Exception.Message}
 Check ($actual -match [regex]::Escape($expected)) $name
}
function Oracle([string[]]$GitArguments){
 $ErrorActionPreference='Continue'
 $out=@(& git @GitArguments 2>&1)
 if($LASTEXITCODE -ne 0){throw ('Native Git oracle failed: '+($out -join ' '))}
 return $out
}
try{
 $paths=@('github-like/owner/dle.git','gitlab-like/group/subgroup/dle.git')
 foreach($path in $paths){
  $repo=Join-Path $serverRoot $path
  $null=New-Item -ItemType Directory -Path $repo -Force
  $null=Oracle @('init','--bare','--initial-branch=main',$repo)
  $null=Oracle @('-C',$repo,'config','http.receivepack','true')
  $null=Oracle @('-C',$repo,'config','receive.denyNonFastForwards','true')
  $null=Oracle @('-C',$repo,'config','pack.window','50')
 }
 $portFile=Join-Path $root 'port.txt'
 $fixture=Join-Path $PSScriptRoot 'fixture-http-backend.py'
 $python=(Get-Command python -CommandType Application|Select-Object -First 1).Source
 $process=Start-Process -FilePath $python -ArgumentList @(('"{0}"' -f $fixture),'--root',('"{0}"' -f $serverRoot),'--port-file',('"{0}"' -f $portFile)) -PassThru
 for($i=0;$i -lt 100 -and !(Test-Path -LiteralPath $portFile);$i++){if($process.HasExited){throw 'Fixture server exited'};Start-Sleep -Milliseconds 100}
 if(!(Test-Path -LiteralPath $portFile)){throw 'Fixture readiness timeout'}
 $port=[int](Get-Content -LiteralPath $portFile -Raw)
 $zero='0'*40
 foreach($path in $paths){
  $kind=$path.Split('/')[0]
  $remote=[uri]("http://127.0.0.1:$port/"+$path);$bare=Join-Path $serverRoot $path
  $local=Join-Path $root ($kind+'-original');$restored=Join-Path $root ($kind+'-restored');$fresh=Join-Path $root ($kind+'-fresh')
  $null=Initialize-GitLiteDle -RepositoryPath $local
  $common=@{RepositoryPath=$local;WorksetId='demo';SchemaVariant='v2';EventKind='EXTERNAL_EFFECT';EffectId='effect-a';StepId='step-a'}
  $a=New-GitLiteDleCheckpoint @common -RequestId 'request-a' -Phase Apply -Status INTENT -Message 'Synthetic intent' -NextBaton 'Observe synthetic effect' -IntendedEffect 'Synthetic marker'
  $b=New-GitLiteDleCheckpoint -RepositoryPath $local -WorksetId demo -SchemaVariant v2 -EventKind CHECKPOINT -RequestId request-b -StepId independent -Phase Verify -Status VERIFIED -Message 'Independent checkpoint' -NextBaton 'Observe synthetic effect' -ExpectedHead $a.Head
  Reject {Get-GitLiteRemoteHead -RemoteUri $remote -WorksetId demo -SyntheticLoopback} 'REMOTE_READ_NOT_AUTHORIZED' "$kind read requires authorization"
  Reject {Get-GitLiteRemoteHead -RemoteUri $remote -WorksetId demo -AuthorizedRead} 'REMOTE_HTTPS_REQUIRED' "$kind plain HTTP forbidden without fixture mode"
  Reject {Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $local -WorksetId demo -ExpectedRemoteHead $zero -SyntheticLoopback} 'REMOTE_WRITE_NOT_AUTHORIZED' "$kind write requires authorization"
  $head=Get-GitLiteRemoteHead -RemoteUri $remote -WorksetId demo -AuthorizedRead -SyntheticLoopback
  Check ($head.head -ceq $zero) "$kind empty advertised remote"
  $published=Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $local -WorksetId demo -ExpectedRemoteHead $zero -AuthorizedWrite -SyntheticLoopback
  Check ($published.status -ceq 'PUBLISHED_VERIFIED' -and $published.head -ceq $b.Head) "$kind native push and readback preserves commit"
  $ref='refs/heads/dle-demo';$oracleHead=@(Oracle @('-C',$bare,'rev-parse',$ref))[-1]
  Check ([string]$oracleHead -ceq $b.Head) "$kind independent Git sees exact head"
  $null=Oracle @('-C',$bare,'fsck','--full','--no-reflogs')
  Check $true "$kind native Git fsck"
  $retry=Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $local -WorksetId demo -ExpectedRemoteHead $zero -AuthorizedWrite -SyntheticLoopback
  Check ($retry.status -ceq 'ALREADY_SYNCED' -and !$retry.post_performed) "$kind repeat push is idempotent"
  $null=Oracle @('-C',$bare,'repack','-ad')
  $out=Restore-GitLiteDleRemote -RemoteUri $remote -DestinationPath $restored -WorksetId demo -ExpectedRemoteHead $b.Head -AuthorizedRead -SyntheticLoopback
  Check ($out.head -ceq $b.Head -and $out.commits -eq 2 -and $out.recovery -ceq 'RECONCILE_REQUIRED') "$kind fresh restore preserves pending effect"
  $s=Get-PSGitLiteDleSafeResume -RepositoryPath $restored -WorksetId demo
  Check ($s.Head -ceq $b.Head -and $s.Assessment.PendingEffects.Count -eq 1 -and !$s.AutoReexecuteAllowed) "$kind independent recovery assessor holds unresolved effect"
  $common.RepositoryPath=$restored
  $c=New-GitLiteDleCheckpoint @common -RequestId request-c -Phase Observe -Status OBSERVED -Message 'Synthetic observation' -NextBaton 'Verify synthetic effect' -ExpectedHead $b.Head -ObservedEffect 'Marker observed'
  $d=New-GitLiteDleCheckpoint @common -RequestId request-d -Phase Verify -Status VERIFIED -Message 'Synthetic verification' -NextBaton 'Continue synthetic work' -ExpectedHead $c.Head -ObservedEffect 'Marker verified' -EvidenceRefs @('fixture:independent-witness')
  Reject {Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $restored -WorksetId demo -ExpectedRemoteHead $zero -AuthorizedWrite -SyntheticLoopback} 'REMOTE_STALE_HEAD' "$kind stale remote expectation refused"
  $p=Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $restored -WorksetId demo -ExpectedRemoteHead $b.Head -AuthorizedWrite -SyntheticLoopback
  Check ($p.status -ceq 'PUBLISHED_VERIFIED' -and $p.head -ceq $d.Head -and $p.previous_head -ceq $b.Head) "$kind fast-forward checkpoint synchronization"
  Reject {Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $local -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedWrite -SyntheticLoopback} 'REMOTE_NON_FAST_FORWARD' "$kind cannot overwrite newer remote history"
  Reject {Restore-GitLiteDleRemote -RemoteUri $remote -DestinationPath $restored -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedRead -SyntheticLoopback} 'REMOTE_RESTORE_FRESH_DESTINATION_REQUIRED' "$kind restore never overwrites existing workspace"
  $null=Oracle @('-C',$bare,'repack','-ad')
  $final=Restore-GitLiteDleRemote -RemoteUri $remote -DestinationPath $fresh -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedRead -SyntheticLoopback
  Check ($final.head -ceq $d.Head -and $final.commits -eq 4 -and $final.recovery -ceq 'CONTINUE_FROM_BATON' -and !$final.automatic_execution) "$kind fresh actor restores verified baton without replay"
  $s=Get-PSGitLiteDleSafeResume -RepositoryPath $fresh -WorksetId demo
  Check ($s.Head -ceq $d.Head -and $s.NextBaton -ceq 'Continue synthetic work' -and !$s.AutoReexecuteAllowed) "$kind exact durable next baton"
  $history=@(Get-GitLiteDleHistory -RepositoryPath $fresh -WorksetId demo -MaxCount 128)
  Check (($history.Head -join ',') -ceq (@($d.Head,$c.Head,$b.Head,$a.Head)-join ',')) "$kind exact full Git ancestry across remote"
  $null=Oracle @('-C',$fresh,'fsck','--full','--no-reflogs')
  Check $true "$kind restored object store passes native Git fsck"
  $null=Oracle @('-C',$bare,'fsck','--full','--no-reflogs')
  Check $true "$kind server object store passes native Git fsck after update"
  # A competing actor creates a workspace while the pack is being fetched.
  $raced=Join-Path $root ($kind+'-raced')
  [IO.File]::WriteAllText((Join-Path $serverRoot '.race-next-fetch'),'1')
  Reject {Restore-GitLiteDleRemote -RemoteUri $remote -DestinationPath $raced -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedRead -SyntheticLoopback} 'REMOTE_RESTORE_DESTINATION_CHANGED' "$kind restore refuses a destination created during fetch"
  Check (([IO.File]::ReadAllText((Join-Path $raced 'sentinel.txt')) -ceq 'competing workspace') -and !(Test-Path -LiteralPath (Join-Path $raced '.git'))) "$kind competing workspace stays untouched"
  # Lose readback AFTER the independent native server accepted a new update.
  $e=New-GitLiteDleCheckpoint -RepositoryPath $fresh -WorksetId demo -SchemaVariant v2 -EventKind CHECKPOINT -RequestId request-e -StepId independent-next -Phase Verify -Status VERIFIED -Message 'Synthetic checkpoint' -NextBaton 'Observe prior write' -ExpectedHead $d.Head
  [IO.File]::WriteAllText((Join-Path $serverRoot '.fail-next-upload-advertisement'),'1')
  Reject {Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $fresh -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedWrite -SyntheticLoopback} 'REMOTE_POST_READBACK_UNAVAILABLE_RECONCILE' "$kind committed write with lost readback requires reconciliation"
  $observed=@(Oracle @('-C',$bare,'rev-parse',$ref))[-1]
  Check ([string]$observed -ceq $e.Head) "$kind independent native oracle confirms uncertain write"
  $retry=Publish-GitLiteDleRemote -RemoteUri $remote -RepositoryPath $fresh -WorksetId demo -ExpectedRemoteHead $d.Head -AuthorizedWrite -SyntheticLoopback
  Check ($retry.status -ceq 'ALREADY_SYNCED' -and !$retry.post_performed -and $retry.head -ceq $e.Head) "$kind reconciliation does not replay a committed write"
 }
 # Independently validate a wire pack with empty and larger UTF-8/binary payload.
 $packRoot=Join-Path $root 'pack-origin';$dest=Join-Path $root 'pack-dest'
 $null=Initialize-GitLiteDle -RepositoryPath $packRoot
 $null=Initialize-GitLiteDle -RepositoryPath $dest
 $one=New-GitLiteObject -RepositoryPath $packRoot -Type blob -Payload ([byte[]]@())
 [byte[]]$data=[Text.Encoding]::UTF8.GetBytes((('Test '+[char]0x00e4+' '+[char]0x0e01+' repeated ') * 256))
 $two=New-GitLiteObject -RepositoryPath $packRoot -Type blob -Payload $data
 $wire=Write-GitLiteWirePack -RepositoryPath $packRoot -ObjectIds @($one,$two)
 $packFile=Join-Path $root 'native-oracle.pack';[IO.File]::WriteAllBytes($packFile,$wire)
 $null=Oracle @('-C',$dest,'index-pack',$packFile)
 Check $true 'native Git accepts generated wire pack'
 $import=Import-GitLiteWirePack -RepositoryPath $dest -Pack $wire
 Check ($import.count -eq 2 -and $import.object_ids -ccontains $one -and $import.object_ids -ccontains $two) 'native pack roundtrip with exact empty and Unicode object IDs'
 $bad=[byte[]]$wire.Clone();$bad[$bad.Length-1]=$bad[$bad.Length-1] -bxor 1
 Reject {Import-GitLiteWirePack -RepositoryPath $dest -Pack $bad} 'PACK_CHECKSUM' 'corrupt pack rejected'
 Write-Host "QUALIFIED: $checks native Git smart HTTP DLE assertions on $($PSVersionTable.PSVersion)"
}finally{
 if($process -and !$process.HasExited){Stop-Process -Id $process.Id -ErrorAction SilentlyContinue;$process.WaitForExit(5000)|Out-Null}
 Remove-Item -LiteralPath $root -Recurse -Force
}
