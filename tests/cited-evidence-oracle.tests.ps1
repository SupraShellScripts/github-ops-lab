# Test-only native driver. All fixture/output paths belong to this isolated CI workcell.
#requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'RUNNER_TEMP is required' }
$root = Join-Path $env:RUNNER_TEMP 'cited-evidence-oracle-artifact'
if (Test-Path -LiteralPath $root) { throw 'Test destination already exists' }
$null = New-Item -ItemType Directory -Path $root
$oracle = Join-Path $PSScriptRoot 'cited-evidence-oracle.py'
$entry = Join-Path $PSScriptRoot '../scripts/evidence/New-CitedEvidenceReport.ps1'
& python $oracle generate $root
if ($LASTEXITCODE -ne 0) { throw 'Fixture generation failed' }
$cases = @(
    @{ name='full'; start='2024-02-01'; end='2024-02-29'; period='Monthly' },
    @{ name='selected'; start='2024-02-01'; end='2024-02-29'; period='Monthly'; selection='selected' },
    @{ name='empty'; start='2024-02-01'; end='2024-02-29'; period='Monthly'; selection='empty' },
    @{ name='single'; start='2024-02-01'; end='2024-02-29'; period='Monthly'; selection='single' },
    @{ name='no-range'; start='2024-04-01'; end='2024-04-01'; period='Custom' }
)
foreach ($case in $cases) {
    $parameters = @{
        EvidencePath=(Join-Path $root 'observations.json')
        PeriodStart=$case.start
        PeriodEnd=$case.end
        Period=$case.period
    }
    if ($case.ContainsKey('selection')) {
        $parameters.SelectionPath = Join-Path $root ($case.selection + '.selection.json')
    }
    foreach ($suffix in @('', '-repeat')) {
        $result = & $entry @parameters -Format Json
        $result | Set-Content -LiteralPath (Join-Path $root ($case.name + $suffix + '.json')) -Encoding UTF8
        $markdown = & $entry @parameters -Format Markdown
        $markdown | Set-Content -LiteralPath (Join-Path $root ($case.name + $suffix + '.md')) -Encoding UTF8
    }
}
& python $oracle verify $root
if ($LASTEXITCODE -ne 0) { throw 'Independent evidence oracle failed' }
Write-Host ('PASS native report comparison on ' + $PSVersionTable.PSVersion)
