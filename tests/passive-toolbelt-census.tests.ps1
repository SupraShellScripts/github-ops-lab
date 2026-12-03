#requires -Version 5.1
$ErrorActionPreference='Stop'
$path=Join-Path $PSScriptRoot '../scripts/census/Passive-Toolbelt-Census.ps1'
$count=0
function Check($ok,[string]$name){if(!$ok){throw "FAIL: $name"};$script:count++;Write-Host "PASS: $name"}
# Static AST is a CI test, never a capability probe on the restricted host.
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
Check ($errors.Count -eq 0) 'PowerShell source parses'
$calls=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.CommandAst]},$true))
Check ($calls.Count -eq 2) 'exactly two source command call sites'
foreach($c in $calls){Check ($c.GetCommandName() -in @('Get-Command','ConvertTo-Json')) 'only metadata and JSON output commands'}
$lookup=@($calls|Where-Object {$_.GetCommandName() -ceq 'Get-Command'})
Check ($lookup.Count -eq 1 -and $lookup[0].Extent.Text -match '-ListImported') 'no automatic broad command inventory'
$dynamic=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst]},$true))
Check ($dynamic.Count -eq 0) 'no managed/native method calls'
$redirs=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.RedirectionAst]},$true))
Check ($redirs.Count -eq 0) 'no output redirection'
$doc=ConvertFrom-Json ((& $path)-join "\n")
Check ($doc.schema -ceq 'native.toolbelt.census.v1') 'versioned schema'
Check ($doc.profile -ceq 'PASSIVE_METADATA_ONLY' -and !$doc.automatic_activation) 'no automatic activation'
Check (@($doc.capabilities).Count -eq 14) '14 fixed capability groups'
Check (@($doc.service_review).Count -eq 10) '10 fixed service review entries'
$ids=@()
foreach($cap in $doc.capabilities){
 Check ($cap.id -notin $ids) ('unique id '+$cap.id)
 $ids+=@($cap.id)
 Check ($cap.functional -ceq 'NOT_TESTED' -and $cap.authorization -ceq 'UNASSESSED' -and !$cap.active) ('no false admission '+$cap.id)
 Check ($cap.discovery -in @('UNKNOWN','PARTIAL_METADATA','PRESENT_METADATA')) ('metadata state '+$cap.id)
 foreach($name in $cap.observed_commands){Check ($name -cin $cap.required_commands) ('observed command belongs to catalog '+$cap.id)}
}
foreach($s in $doc.service_review){
 Check ($s.discovery -ceq 'OPERATOR_REVIEW_REQUIRED' -and $s.functional -ceq 'NOT_TESTED' -and $s.authorization -ceq 'UNASSESSED' -and !$s.active) ('manual only '+$s.id)
}
$names=@($doc.PSObject.Properties.Name)
Check (@($names|Where-Object {$_ -notin @('schema','profile','runtime','capabilities','service_review','automatic_activation')}).Count -eq 0) 'top-level sanitized fields only'
Write-Host "PASSIVE_TOOLBELT_CENSUS_QUALIFIED $count assertions $($PSVersionTable.PSVersion)"
