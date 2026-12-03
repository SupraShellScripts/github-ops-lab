#requires -Version 5.1
# Test-only fictional structured observations; no external services or real data.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'Test scratch root required' }
$root = Join-Path $env:RUNNER_TEMP 'portable-evidence-text'
if (Test-Path -LiteralPath $root) { throw 'Test destination already exists' }
$null = New-Item -ItemType Directory -Path $root
$entry = Join-Path $PSScriptRoot '../scripts/evidence/New-CitedEvidenceReport.ps1'
$script:results = New-Object System.Collections.ArrayList
function Check([string]$name,[bool]$ok) {
    $null = $script:results.Add([pscustomobject]@{ test=$name; passed=$ok })
    if ($ok) { Write-Host "PASS $name" } else { Write-Host "FAIL $name" }
}
function SaveFixture([string]$name,$records) {
    $path = Join-Path $root ($name + '.json')
    @{schema='evidence.observations.v1';records=@($records)} |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding UTF8
    return $path
}
function NewRecord([string]$id,[string]$source,[string]$locator,[string]$actor,[string]$activity) {
    return @{evidence_id=$id; occurred_on='2024-02-29'; source_id=$source; locator=$locator; actor=$actor; verb='Observed'; activity=$activity}
}
function Report([string]$path,[string]$format='Json') {
    & $entry -EvidencePath $path -PeriodStart '2024-02-01' -PeriodEnd '2024-02-29' -Period Monthly -Format $format
}
function RejectFixture([string]$name,$row) {
    $path = SaveFixture $name @($row)
    $hash = (Get-FileHash -LiteralPath $path).Hash
    $failed = $false
    $emitted = New-Object System.Collections.ArrayList
    try { Report $path | ForEach-Object { $null = $emitted.Add($_) } }
    catch { $failed = $true }
    Check $name ($failed -and $emitted.Count -eq 0 -and (Get-FileHash -LiteralPath $path).Hash -ceq $hash)
}
$beforeCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
try {
    foreach ($field in @('evidence_id','source_id','locator')) {
        $r = NewRecord 'E01' 'S01' 'N01' 'Mina' 'Verified sample'
        $r[$field] = $r[$field] + [char]10
        RejectFixture ('trailing-lf-' + $field) $r
    }
    foreach ($code in @(0x0085,0x009b,0x2028,0x2029)) {
        foreach ($field in @('actor','activity')) {
            $r = NewRecord 'E01' 'S01' 'N01' 'Mina' 'Verified sample'
            $r[$field] = 'Left' + [char]$code + 'Right'
            RejectFixture ('nonline-text-{0:x4}-{1}' -f $code,$field) $r
        }
    }
    $ids = @('Eb1','E_1','E:1','E.1','Ea1','E-1')
    $rows = @(foreach ($id in $ids) {
        NewRecord $id 'S01' ('N'+$id) 'Mina' ('Pr'+[char]0x00fc+'fung '+[char]0x0e01+[char]0x0e32+[char]0x0e23)
    })
    $path = SaveFixture 'valid-order' $rows
    $hash = (Get-FileHash -LiteralPath $path).Hash
    $expected='E-1,E.1,E:1,E_1,Ea1,Eb1'
    foreach ($culture in @('en-US','de-DE','tr-TR','th-TH')) {
        [System.Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($culture)
        $report = ConvertFrom-Json ((Report $path) -join [Environment]::NewLine)
        Check ('ordinal-order-'+$culture) ((@($report.records.evidence_id)-join ',') -ceq $expected)
        Check ('unicode-and-digest-'+$culture) ($report.reported_observation_count -eq 6 -and $report.evidence_sha256 -ceq $hash.ToLowerInvariant() -and $report.records[0].activity -ceq $rows[0].activity)
        (Report $path Markdown) | Set-Content -LiteralPath (Join-Path $root ('report-'+$culture+'.md')) -Encoding UTF8
    }
    Check 'valid-source-unchanged' ((Get-FileHash -LiteralPath $path).Hash -ceq $hash)
} finally {
    [System.Threading.Thread]::CurrentThread.CurrentCulture = $beforeCulture
}
$failed = @($script:results | Where-Object { -not $_.passed }).Count
[ordered]@{runtime=$PSVersionTable.PSVersion.ToString();count=$script:results.Count;failed=$failed;results=@($script:results.ToArray())} |
    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $root 'receipt.json') -Encoding UTF8
Write-Host ('RESULT '+($script:results.Count-$failed)+'/'+$script:results.Count+' on '+$PSVersionTable.PSVersion)
if ($failed -ne 0) { throw 'Portable evidence text qualification failed' }
