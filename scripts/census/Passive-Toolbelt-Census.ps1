#requires -Version 5.1
# Passive, fixed catalog. Only named already-imported cmdlet metadata is inspected.
# No execution of discovered commands, registry/file inspection, network or file writes.
# Run under the normal organizational approval and script execution process.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$groups=@(
 @{id='text_search';commands=@('Select-String');role='Extract and search approved text'}
 @{id='collection_transform';commands=@('Sort-Object','Group-Object','Select-Object','Where-Object','ForEach-Object');role='Compose deterministic data transformations'}
 @{id='comparison';commands=@('Compare-Object','Measure-Object');role='Compare candidate outputs and compute metrics'}
 @{id='csv';commands=@('Import-Csv','Export-Csv','ConvertFrom-Csv','ConvertTo-Csv');role='Typed tabular interchange'}
 @{id='json';commands=@('ConvertFrom-Json','ConvertTo-Json');role='Agent contracts and state records'}
 @{id='xml';commands=@('Select-Xml','ConvertTo-Xml');role='Approved structured document parsing'}
 @{id='html_report';commands=@('ConvertTo-Html');role='Human-readable report generation'}
 @{id='time';commands=@('Get-Date','New-TimeSpan');role='Temporal intervals and explicit timestamp handling'}
 @{id='culture';commands=@('Get-Culture','Get-UICulture');role='Localization context'}
 @{id='file_artifacts';commands=@('Get-Content','Set-Content','Test-Path','Get-Item','Move-Item');role='Approved local artifacts and checkpoint lifecycle'}
 @{id='integrity';commands=@('Get-FileHash','Get-AuthenticodeSignature');role='Hash and signature evidence'}
 @{id='archive';commands=@('Compress-Archive','Expand-Archive');role='Source and document packages'}
 @{id='timing';commands=@('Measure-Command');role='Bounded performance qualification'}
 @{id='tool_metadata';commands=@('Get-Command','Get-Help');role='Review tool contracts and documentation'}
)
$records=@()
foreach($g in $groups){
 $observed=@()
 foreach($name in $g.commands){
  try{
   # ListImported limits lookup; do not invoke the returned cmdlet or import a module.
   $match=@(Get-Command -Name $name -CommandType Cmdlet -ListImported -ErrorAction Stop)
   if($match.Count -gt 0){$observed+=@($name)}
  }catch{
   if($_.CategoryInfo.Category -ne 'ObjectNotFound'){
    # Stop on other errors rather than trying an alternative interface.
    throw 'CENSUS_METADATA_UNAVAILABLE_STOP'
   }
  }
 }
 $state='UNKNOWN'
 if($observed.Count -eq $g.commands.Count){$state='PRESENT_METADATA'}
 elseif($observed.Count -gt 0){$state='PARTIAL_METADATA'}
 $records+=@{id=$g.id;role=$g.role;required_commands=$g.commands;observed_commands=$observed;discovery=$state;functional='NOT_TESTED';authorization='UNASSESSED';active=$false}
}
# Human/service-owner confirmation only; do not make a tenant request.
$manual=@(
 @{id='office_desktop';role='Approved Word, Excel and PowerPoint import/export'}
 @{id='power_query';role='Approved tabular transformation and refresh'}
 @{id='sharepoint_lists';role='Approved structured knowledge and work queues'}
 @{id='sharepoint_documents';role='Approved versioned artifact custody'}
 @{id='power_automate';role='Approved flows, notifications and approval routing'}
 @{id='power_apps';role='Approved human review interfaces'}
 @{id='dataverse';role='Approved structured service records'}
 @{id='power_bi';role='Approved evidence reporting'}
 @{id='graph';role='Approved permission-scoped API access'}
 @{id='approved_reasoning_service';role='Approved structured inference'}
)
$services=@()
foreach($m in $manual){$services+=@{id=$m.id;role=$m.role;discovery='OPERATOR_REVIEW_REQUIRED';functional='NOT_TESTED';authorization='UNASSESSED';active=$false}}
# No account, machine, path, endpoint, content or security-product details.
@{schema='native.toolbelt.census.v1';profile='PASSIVE_METADATA_ONLY';runtime=[string]$PSVersionTable.PSVersion;capabilities=$records;service_review=$services;automatic_activation=$false}|ConvertTo-Json -Depth 7
