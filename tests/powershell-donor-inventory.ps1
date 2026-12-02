# Public donor source inventory. Never imports or executes donor code.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Root)
$ErrorActionPreference='Stop'
$rootItem=Get-Item -LiteralPath $Root
if(-not $rootItem.PSIsContainer){throw 'Source root required'}
$candidates=@(
 @{name='PSOpenAI';manifest='PSOpenAI.psd1';minimum='5.1'},
 @{name='PSAI';manifest='PSAI.psd1';minimum='7.1'},
 @{name='PowerAgent';manifest='PSGoAgent.psd1';minimum='7.2'},
 @{name='AIShell';manifest='';minimum='7.4.6'},
 @{name='PSAITerminal';manifest='PSAITerminal.psd1';minimum='5.1'}
)
foreach($candidate in $candidates){
 $dir=Join-Path $Root $candidate.name
 if(-not (Test-Path -LiteralPath $dir -PathType Container)){throw ('Candidate missing: '+$candidate.name)}
 $files=@(Get-ChildItem -LiteralPath $dir -Recurse -File|Where-Object {$_.FullName -notmatch '[\\/]\.git[\\/]' -and $_.Extension -in @('.ps1','.psm1','.psd1')})
 if($files.Count -gt 2500){throw 'Source count exceeds audit budget'}
 $sourceErrors=0;$parseFiles=0;$dangerous=@{};$requires=@();$parseSamples=@()
 foreach($f in $files){
  if($f.Length -gt 3145728){throw 'Source file exceeds audit budget'}
  $tok=$null;$err=$null
  $ast=[System.Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$tok,[ref]$err)
  $parseFiles++
  $sourceErrors+=@($err).Count
  if(@($err).Count -gt 0 -and $parseSamples.Count -lt 5){$parseSamples+=($f.Name+': '+$err[0].ErrorId)}
  if($ast.ScriptRequirements -and $ast.ScriptRequirements.RequiredPSVersion){$requires+=[string]$ast.ScriptRequirements.RequiredPSVersion}
  foreach($cmd in $ast.FindAll({param($n)$n -is [System.Management.Automation.Language.CommandAst]},$true)){
   $name=$cmd.GetCommandName()
   if($name -in @('Invoke-Expression','iex','Add-Type','Start-Process','Install-Module','Install-PSResource','Unblock-File','Set-ExecutionPolicy','New-PSSession','Invoke-Command','Register-ObjectEvent','Set-PSReadLineKeyHandler','Invoke-WebRequest','Invoke-RestMethod','powershell','powershell.exe','pwsh','pwsh.exe','git','git.exe')){
    if(-not $dangerous.ContainsKey($name)){$dangerous[$name]=0};$dangerous[$name]++
   }elseif(-not $name){if(-not $dangerous.ContainsKey('dynamic_command')){$dangerous['dynamic_command']=0};$dangerous['dynamic_command']++}
  }
 }
 $manifest=$null
 if($candidate.manifest){$match=@(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter $candidate.manifest|Where-Object FullName -notmatch '[\\/]\.git[\\/]');if($match.Count -gt 0){$manifest=Import-PowerShellDataFile -LiteralPath $match[0].FullName}}
 $minimum=$candidate.minimum
 if($manifest -and $manifest.PowerShellVersion){$minimum=[string]$manifest.PowerShellVersion}
 $dllCount=@(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.dll').Count
 $exeCount=@(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.exe').Count
 $projectCount=@(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.csproj').Count
 $license=@(Get-ChildItem -LiteralPath $dir -File|Where-Object Name -match '^(LICENSE|COPYING)(\.|$)')
 $deps=@();$modules=@()
 if($manifest){$deps=@($manifest.RequiredAssemblies|Where-Object {$_});$modules=@($manifest.RequiredModules|Where-Object {$_})}
 $decision='REVIEW_COMPONENTS'
 if([version]$minimum -gt [version]'5.1'){$decision='REFERENCE_OR_PORT_ONLY'}
 if($dllCount -gt 0 -or $exeCount -gt 0 -or $deps.Count -gt 0 -or $projectCount -gt 0){$decision='REFERENCE_OR_PORT_ONLY'}
 # A parse success is never an import, security, runtime, license or deployment pass.
 $receipt=@{candidate=$candidate.name;runtime=[string]$PSVersionTable.PSVersion;declared_minimum=$minimum;source_files=$parseFiles;parse_errors=$sourceErrors;sample_error_ids=$parseSamples;requires=$requires|Sort-Object -Unique;dll_count=$dllCount;exe_count=$exeCount;csproj_count=$projectCount;required_assemblies=$deps;required_modules=$modules;license_file_found=($license.Count -gt 0);review_markers=$dangerous;decision=$decision;executed_donor=$false}
 Write-Host ('DONOR_RECEIPT '+(ConvertTo-Json $receipt -Depth 8 -Compress))
}
