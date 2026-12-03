#requires -Version 5.1
# Test-only fixture replay; never invokes a model or publishes a report.
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'Scratch required' }
$root=Join-Path $env:RUNNER_TEMP 'task-verdict-holdout'
if (Test-Path -LiteralPath $root) { throw 'Scratch exists' }
$null=New-Item -ItemType Directory -Path $root
$oracle=Join-Path $PSScriptRoot 'cited-task-verdict-oracle.py'
$entry=Join-Path $PSScriptRoot '../scripts/evidence/New-CitedEvidenceReport.ps1'
& python $oracle prepare $root
if ($LASTEXITCODE -ne 0) { throw 'Prepare failed' }
$plan=Get-Content -LiteralPath (Join-Path $root 'plan.json') -Raw | ConvertFrom-Json
$results=New-Object System.Collections.ArrayList
foreach ($case in @($plan)) {
    $rendered=$false
    try {
        $json=& $entry -EvidencePath (Join-Path $root 'observations.json') -SelectionPath (Join-Path $root ($case.name+'.selection.json')) -PeriodStart '2024-02-01' -PeriodEnd '2024-02-29' -Period Monthly
        $json | Set-Content -LiteralPath (Join-Path $root ($case.name+'.report.json')) -Encoding UTF8
        $rendered=$true
    } catch { }
    $null=$results.Add([pscustomobject]@{name=$case.name;rendered=$rendered})
}
ConvertTo-Json -InputObject @($results.ToArray()) -Depth 4 | Set-Content -LiteralPath (Join-Path $root 'renderer-observations.json') -Encoding UTF8
& python $oracle verify $root
if ($LASTEXITCODE -ne 0) { throw 'Oracle comparison failed' }
Write-Host ('PASS task verdict holdout on '+$PSVersionTable.PSVersion)
