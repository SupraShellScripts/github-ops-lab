# Independent Git fixtures; product code is not modified.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'RUNNER_TEMP_REQUIRED' }
$fixture = Join-Path $env:RUNNER_TEMP 'fictional-pack-matrix'
& python (Join-Path $PSScriptRoot 'pack_matrix.py') $fixture
if ($LASTEXITCODE -ne 0) { throw 'FIXTURE_PRODUCER_FAILED' }
$manifest = Get-Content -LiteralPath (Join-Path $fixture 'matrix.json') -Raw | ConvertFrom-Json
Import-Module (Join-Path $PSScriptRoot 'PSGitLitePack.psm1') -Force
$measurements = New-Object System.Collections.ArrayList
foreach ($cell in @($manifest.cells)) {
    $repo = Join-Path $fixture $cell.cell
    $pack = @(Get-ChildItem -LiteralPath (Join-Path $repo '.git/objects/pack') -Filter '*.pack')
    if ($pack.Count -ne 1 -or $pack[0].Length -ne $cell.packBytes -or
        (Get-FileHash -LiteralPath $pack[0].FullName -Algorithm SHA256).Hash.ToLowerInvariant() -cne $cell.packSha256) {
        throw 'PACK_FIXTURE_CHANGED'
    }
    foreach ($row in @($cell.selected)) {
        $times = @()
        for ($i=0; $i -lt 3; $i++) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $result = Get-GitLitePackedObject -RepositoryPath $repo -Sha $row.oid
            $watch.Stop()
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $digest = ([BitConverter]::ToString($sha.ComputeHash([byte[]]$result.Data))).Replace('-','').ToLowerInvariant() }
            finally { $sha.Dispose() }
            if ($result.Sha -cne $row.oid -or $result.Type -cne 'blob' -or
                $result.Data.Length -ne $row.bytes -or $digest -cne $row.sha256) { throw 'PACKED_BLOB_DIFFERENTIAL_FAILED' }
            $times += $watch.Elapsed.TotalMilliseconds
        }
        $null = $measurements.Add([ordered]@{
            cell=$cell.cell; oid=$row.oid; packSha256=$cell.packSha256; milliseconds=$times; verified=$true
        })
    }
}
$receipt = [ordered]@{schema='fictional-git-pack-reader-v1'; powershell=$PSVersionTable.PSVersion.ToString();
    git=$manifest.git; cells=$manifest.cells; measurements=@($measurements.ToArray()); reads=3*$measurements.Count}
$receipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $env:RUNNER_TEMP 'pack-reader-receipt.json') -Encoding UTF8
Write-Output ("PASS verified reads=" + $receipt.reads)
