# Native Windows Capability Census v0.4.0
# Windows PowerShell 5.1. Default: passive, no file writes or network calls.
# Run only under your organization's approved script execution procedures.
# LocalTests: tiny synthetic files in an approved local scratch directory.
# DotNetReadTest: optional managed read/seek, only in FullLanguage.
# ArchiveTest: optional built-in ZIP round trip. Requires LocalTests.
# PstPath: explicit local PST header read; PstRootTest: optional two root pages.
# HttpsEndpoint: one explicitly authorized HTTPS HEAD; no credentials or payload.
# EseTest: explicit opt-in Add-Type and native ESE disposable database test.
# No COM, external executable launches, security-product inspection, policy
# changes or message extraction. No native calls or compilation by default.
[CmdletBinding()]
param(
    [switch]$LocalTests,
    [switch]$ArchiveTest,
    [switch]$DotNetReadTest,
    [string]$PstPath,
    [switch]$PstRootTest,
    [string]$HttpsEndpoint,
    [switch]$EseTest,
    [string]$ScratchRoot = $env:TEMP
)

$results = @()
function New-Result {
    param([string]$Name, [string]$Status, [string]$Detail)
    [pscustomobject]@{ name = $Name; status = $Status; detail = $Detail }
}
function Invoke-CensusTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        $ok = & $Test
        if ($ok -eq $true) { New-Result $Name 'PASS' 'Synthetic test succeeded.' }
        else { New-Result $Name 'FAIL' 'Result did not match expected value.' }
    } catch {
        # Do not export error messages, paths, stack traces or account names.
        New-Result $Name 'ERROR' ('Error category: ' + $_.CategoryInfo.Category)
    }
}
function Test-CensusPath {
    param([string]$Name, [string]$Path)
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop) {
            New-Result $Name 'PRESENT' 'File exists; use not tested.'
        } else { New-Result $Name 'NOT_FOUND' 'Not found in checked location.' }
    } catch { New-Result $Name 'UNKNOWN' ('Error category: ' + $_.CategoryInfo.Category) }
}

$mode = [string]$ExecutionContext.SessionState.LanguageMode
$results += New-Result 'PowerShell.version' 'OBSERVED' ([string]$PSVersionTable.PSVersion)
$results += New-Result 'PowerShell.edition' 'OBSERVED' ([string]$PSVersionTable.PSEdition)
$results += New-Result 'PowerShell.language_mode' 'OBSERVED' $mode
$results += New-Result 'PowerShell.process_architecture' 'OBSERVED' ([string]$env:PROCESSOR_ARCHITECTURE)
try {
    foreach ($policy in (Get-ExecutionPolicy -List -ErrorAction Stop)) {
        $results += New-Result ('ExecutionPolicy.' + $policy.Scope) 'OBSERVED' ([string]$policy.ExecutionPolicy)
    }
} catch { $results += New-Result 'ExecutionPolicy' 'UNKNOWN' 'Could not read policy.' }
try {
    $os = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    foreach ($field in @('CurrentBuildNumber','UBR','DisplayVersion','EditionID')) {
        if ($null -ne $os.$field) { $results += New-Result ('Windows.' + $field) 'OBSERVED' ([string]$os.$field) }
        else { $results += New-Result ('Windows.' + $field) 'UNKNOWN' 'Value not present.' }
    }
} catch { $results += New-Result 'Windows.version' 'UNKNOWN' 'Could not read version metadata.' }
try {
    $fx = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction Stop
    $results += New-Result 'DotNetFramework.release' 'OBSERVED' ([string]$fx.Release)
} catch { $results += New-Result 'DotNetFramework.release' 'UNKNOWN' 'Could not read release metadata.' }

foreach ($dll in @('esent.dll','esentutl.exe','winsqlite3.dll','crypt32.dll','bcrypt.dll','zipfldr.dll')) {
    $results += Test-CensusPath ('Windows.' + $dll) (Join-Path $env:WINDIR ('System32\' + $dll))
}
$results += New-Result 'Windows.native_sqlite_api' 'NOT_TESTED' 'SQLite DLL presence only.'
# Passive PowerShell 7 discovery: no child process or profiles executed.
$pwsh = Get-Command -Name pwsh.exe -CommandType Application -ErrorAction SilentlyContinue
if ($pwsh) { $results += New-Result 'PowerShell7.path_discovery' 'PRESENT' 'Executable resolves on PATH; launch not tested.' }
else { $results += New-Result 'PowerShell7.path_discovery' 'UNKNOWN' 'Executable not resolved on PATH.' }
$locationIndex = 0
foreach ($pf in @($env:ProgramFiles, $env:ProgramW6432, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique) {
    $results += Test-CensusPath ('PowerShell7.standard_location.' + (++$locationIndex)) (Join-Path $pf 'PowerShell\7\pwsh.exe')
}
if ($PSVersionTable.PSVersion.Major -ge 7 -and $PSVersionTable.PSEdition -eq 'Core') {
    $results += New-Result 'PowerShell7.runtime' 'PASS' ('Census is running in PowerShell ' + $PSVersionTable.PSVersion)
} else { $results += New-Result 'PowerShell7.runtime' 'NOT_TESTED' 'Open approved PowerShell 7 normally and run this census there to qualify it.' }
foreach ($app in @('git.exe','ssh.exe')) {
    $present = Get-Command -Name $app -CommandType Application -ErrorAction SilentlyContinue
    if ($present) { $results += New-Result ('Executable.'+$app) 'PRESENT' 'Executable resolves; never launched.' }
    else { $results += New-Result ('Executable.'+$app) 'UNKNOWN' 'Not resolved on PATH; launch not tested.' }
}
$results += New-Result 'Network.ssh' 'NOT_TESTED' 'Executable presence only; no connection.'
$results += New-Result 'Command.Add-Type' 'OBSERVED' 'ESE test requires explicit permission for dynamic compilation and native calls; availability alone is not permission.'
$results += New-Result 'Office.COM.MAPI' 'EXCLUDED' 'Not probed; excluded from this census.'

# Only inspect currently imported commands; do not enumerate all modules or applications.
foreach ($cmd in @('Get-Content','Set-Content','Add-Content','Get-FileHash','ConvertTo-Json','ConvertFrom-Json','ConvertTo-Xml','Compress-Archive','Expand-Archive','Invoke-RestMethod','Invoke-WebRequest','New-Guid','Get-Item','Move-Item')) {
    $found = Get-Command -Name $cmd -ListImported -CommandType Cmdlet,Function -ErrorAction SilentlyContinue
    if ($found) { $results += New-Result ('Command.' + $cmd) 'PRESENT' 'Currently imported; use not established.' }
    else { $results += New-Result ('Command.' + $cmd) 'UNKNOWN' 'Not currently imported; may exist in a built-in module.' }
}
foreach ($module in @('Microsoft.PowerShell.Management','Microsoft.PowerShell.Utility','Microsoft.PowerShell.Security','Microsoft.PowerShell.Archive')) {
    $results += Test-CensusPath ('BuiltInModule.' + $module) (Join-Path $PSHOME ('Modules\' + $module + '\' + $module + '.psd1'))
}

if ($LocalTests) {
    $scratch = $null
    $created = $false
    try {
        # Require a local drive-letter path, not UNC, provider or relative paths.
        if ($ScratchRoot -notmatch '^[A-Za-z]:\\' -or $ScratchRoot -match '[*?\[\]]') { throw 'Local absolute path required.' }
        $root = Get-Item -LiteralPath $ScratchRoot -ErrorAction Stop
        if (-not $root.PSIsContainer -or $root.PSProvider.Name -ne 'FileSystem' -or ($root.Attributes -band 1024)) { throw 'Ordinary directory required.' }
        if ($root.PSDrive.DisplayRoot -like '\\*' -or $root.PSDrive.Root -like '\\*') { throw 'Mapped network drive not permitted.' }
        # Operator must choose an approved local (not mapped/synced) scratch root.
        $scratch = Join-Path $root.FullName ('Native-Census-' + (New-Guid -ErrorAction Stop))
        $null = New-Item -ItemType Directory -Path $scratch -ErrorAction Stop
        $created = $true
        $results += New-Result 'Local.scratch' 'PASS' 'Created unique synthetic scratch directory.'
    } catch { $results += New-Result 'Local.scratch' 'ERROR' ('Error category: ' + $_.CategoryInfo.Category) }
    if (-not $created) { $results += New-Result 'Local.tests' 'NOT_TESTED' 'Scratch setup failed; no synthetic tests run.' }
    if ($created) {
        $bin = Join-Path $scratch 'sample.bin'
        $txt = Join-Path $scratch 'sample.txt'
        $moved = Join-Path $scratch 'moved.txt'
        $zip = Join-Path $scratch 'sample.zip'
        $expanded = Join-Path $scratch 'expanded'
        try {
            $results += Invoke-CensusTest 'Local.binary_roundtrip' {
                [byte[]]$expected = 0,1,2,127,128,255,42,10
                if ($PSVersionTable.PSVersion.Major -ge 7) {
                    Set-Content -LiteralPath $bin -Value $expected -AsByteStream -ErrorAction Stop
                    $actual = Get-Content -LiteralPath $bin -AsByteStream -ReadCount 0 -ErrorAction Stop
                } else {
                    Set-Content -LiteralPath $bin -Value $expected -Encoding Byte -ErrorAction Stop
                    $actual = Get-Content -LiteralPath $bin -Encoding Byte -ReadCount 0 -ErrorAction Stop
                }
                ($actual.Count -eq 8 -and ($actual -join ',') -eq ($expected -join ','))
            }
            $results += Invoke-CensusTest 'Local.binary_bounded_read' {
                if ($PSVersionTable.PSVersion.Major -ge 7) { $actual = Get-Content -LiteralPath $bin -AsByteStream -TotalCount 4 -ErrorAction Stop }
                else { $actual = Get-Content -LiteralPath $bin -Encoding Byte -TotalCount 4 -ErrorAction Stop }
                (($actual -join ',') -eq '0,1,2,127')
            }
            $results += Invoke-CensusTest 'Local.sha256' {
                $hash = Get-FileHash -LiteralPath $bin -Algorithm SHA256 -ErrorAction Stop
                ($hash.Hash -eq '7960B0F4C8D96F5DE820359EDBAF73E98EE8BCAAB6468AECD84211F10B722F98')
            }
            $results += Invoke-CensusTest 'Local.utf8_roundtrip' {
                $sample = 'English-' + [char]0x00E4 + '-' + [char]0x0E01
                Set-Content -LiteralPath $txt -Value $sample -Encoding UTF8 -NoNewline -ErrorAction Stop
                ((Get-Content -LiteralPath $txt -Raw -Encoding UTF8 -ErrorAction Stop) -ceq $sample)
            }
            $results += Invoke-CensusTest 'Local.json_roundtrip' {
                $inputObject = [pscustomobject]@{ id = 'SYN-001'; count = 2; items = @('a','b') }
                $json = ConvertTo-Json -InputObject $inputObject -Depth 4 -ErrorAction Stop
                $obj = ConvertFrom-Json -InputObject $json -ErrorAction Stop
                ($obj.id -eq 'SYN-001' -and $obj.count -eq 2 -and ($obj.items -join ',') -eq 'a,b')
            }
            $results += Invoke-CensusTest 'Local.xml_parse' {
                [xml]$doc = '<root><item id="1">sample</item></root>'
                ($doc.root.item.id -eq '1' -and $doc.root.item.'#text' -eq 'sample')
            }
            $results += Invoke-CensusTest 'Local.rename_and_append' {
                Move-Item -LiteralPath $txt -Destination $moved -ErrorAction Stop
                Add-Content -LiteralPath $moved -Value 'SYN-END' -Encoding UTF8 -ErrorAction Stop
                ((-not (Test-Path -LiteralPath $txt)) -and ((Get-Content -LiteralPath $moved -Raw -Encoding UTF8 -ErrorAction Stop) -match 'SYN-END'))
            }
            if ($DotNetReadTest -and $mode -eq 'FullLanguage') {
                $results += Invoke-CensusTest 'Local.managed_random_read' {
                    $stream = $null
                    try {
                        $stream = [System.IO.File]::OpenRead($bin)
                        $null = $stream.Seek(5, [System.IO.SeekOrigin]::Begin)
                        ($stream.Length -eq 8 -and $stream.ReadByte() -eq 255)
                    } finally { if ($null -ne $stream) { $stream.Dispose() } }
                }
            } else { $results += New-Result 'Local.managed_random_read' 'NOT_TESTED' 'Requires explicit DotNetReadTest and FullLanguage.' }
            if ($ArchiveTest) {
                $results += Invoke-CensusTest 'Local.zip_roundtrip' {
                    Compress-Archive -LiteralPath $bin -DestinationPath $zip -CompressionLevel Fastest -ErrorAction Stop
                    Expand-Archive -LiteralPath $zip -DestinationPath $expanded -ErrorAction Stop
                    $copy = Join-Path $expanded 'sample.bin'
                    ((Get-FileHash -LiteralPath $copy -Algorithm SHA256 -ErrorAction Stop).Hash -eq '7960B0F4C8D96F5DE820359EDBAF73E98EE8BCAAB6468AECD84211F10B722F98')
                }
            } else { $results += New-Result 'Local.zip_roundtrip' 'NOT_TESTED' 'Requires explicit ArchiveTest.' }
        } finally {
            # Remove only named synthetic files and directories created by this run.
            # No recursive deletion, no force, no user files.
            $cleanupOk = $true
            foreach ($target in @((Join-Path $expanded 'sample.bin'),$expanded,$zip,$moved,$txt,$bin,$scratch)) {
                try {
                    if (Test-Path -LiteralPath $target -ErrorAction Stop) {
                        # Do not prompt to recursively delete an unexpected nonempty directory.
                        $item = Get-Item -LiteralPath $target -ErrorAction Stop
                        if ($item.PSIsContainer -and @(Get-ChildItem -LiteralPath $target -Force -ErrorAction Stop).Count -gt 0) {
                            $cleanupOk = $false
                        } else { Remove-Item -LiteralPath $target -ErrorAction Stop -Confirm:$false }
                    }
                } catch { $cleanupOk = $false }
            }
            if ($cleanupOk) { $results += New-Result 'Local.cleanup' 'PASS' 'Synthetic scratch files removed.' }
            else { $results += New-Result 'Local.cleanup' 'ERROR' 'Some synthetic files may remain in the selected scratch root; no recursive cleanup attempted.' }
        }
    }
} else {
    $results += New-Result 'Local.tests' 'NOT_TESTED' 'Passive mode; use LocalTests only if approved.'
    if ($ArchiveTest -or $DotNetReadTest) { $results += New-Result 'Local.optional_tests' 'NOT_TESTED' 'Optional tests require LocalTests.' }
}

# Optional ESE test. No fallback or retries if compilation/native access fails.
# Run only if dynamic compilation and native database use are authorized.
if (-not $EseTest) {
    $results += New-Result 'ESE.functional' 'NOT_TESTED' 'Requires explicit EseTest.'
} elseif ($mode -ne 'FullLanguage') {
    $results += New-Result 'ESE.functional' 'NOT_TESTED' 'FullLanguage required; no compilation attempted.'
} elseif (-not (Test-Path -LiteralPath (Join-Path $env:WINDIR 'System32\esent.dll') -PathType Leaf)) {
    $results += New-Result 'ESE.functional' 'NOT_TESTED' 'Native DLL not found.'
} else {
    $eseDir = $null
    $eseCreated = $false
    $nativeStarted = $false
    $safeCleanup = $false
    $stage = 'scratch'
    try {
        if ($ScratchRoot -notmatch '^[A-Za-z]:\\' -or $ScratchRoot -match '[*?\[\]]') { throw 'Local absolute path required.' }
        $root = Get-Item -LiteralPath $ScratchRoot -ErrorAction Stop
        if (-not $root.PSIsContainer -or $root.PSProvider.Name -ne 'FileSystem' -or ($root.Attributes -band 1024) -or $root.PSDrive.DisplayRoot -like '\\*' -or $root.PSDrive.Root -like '\\*') { throw 'Ordinary local directory required.' }
        $eseDir = Join-Path $root.FullName ('Native-ESE-' + (New-Guid -ErrorAction Stop))
        if ($eseDir.Length -gt 210) { throw 'Scratch path too long.' }
        $null = New-Item -ItemType Directory -Path $eseDir -ErrorAction Stop
        $eseCreated = $true
        $stage = 'compile'
        if (-not ('NativeCensus.EseProbe040' -as [type])) {
            Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
namespace NativeCensus {
 public static class EseProbe040 {
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetCreateInstanceW(out IntPtr instance, string name);
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetSetSystemParameterW(ref IntPtr instance, IntPtr session, uint param, UIntPtr value, string text);
  [DllImport("esent.dll", ExactSpelling=true)] static extern int JetInit(ref IntPtr instance);
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetBeginSessionW(IntPtr instance, out IntPtr session, string user, string password);
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetCreateDatabaseW(IntPtr session, string filename, string connect, out uint dbid, uint flags);
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetCreateTableW(IntPtr session, uint dbid, string name, uint pages, uint density, out IntPtr table);
  [DllImport("esent.dll", ExactSpelling=true, CharSet=CharSet.Unicode)] static extern int JetOpenTableW(IntPtr session, uint dbid, string name, IntPtr parameters, uint parameterSize, uint flags, out IntPtr table);
  [DllImport("esent.dll", ExactSpelling=true)] static extern int JetCloseTable(IntPtr session, IntPtr table);
  [DllImport("esent.dll", ExactSpelling=true)] static extern int JetCloseDatabase(IntPtr session, uint dbid, uint flags);
  [DllImport("esent.dll", ExactSpelling=true)] static extern int JetEndSession(IntPtr session, uint flags);
  [DllImport("esent.dll", ExactSpelling=true)] static extern int JetTerm(IntPtr instance);
  static bool Check(List<string> result, string name, int code) {
   result.Add(name + "|" + (code < 0 ? "FAIL" : (code == 0 ? "PASS" : "OBSERVED")) + "|JET_ERR=" + code);
   return code >= 0;
  }
  public static string[] Run(string folder) {
   var r = new List<string>(); IntPtr instance=IntPtr.Zero, session=IntPtr.Zero, table=IntPtr.Zero;
   uint db=0; bool allocated=false, opened=false, sessionOpen=false, tableOpen=false, clean=true;
   string stage="create_instance";
   try {
    do {
     string dir=folder.TrimEnd('\\')+"\\";
     if (!(allocated=Check(r,stage,JetCreateInstanceW(out instance,"NativeCensus-"+Guid.NewGuid().ToString("N"))))) break;
     stage="system_path"; if (!Check(r,stage,JetSetSystemParameterW(ref instance,IntPtr.Zero,0,UIntPtr.Zero,dir))) break;
     stage="log_path"; if (!Check(r,stage,JetSetSystemParameterW(ref instance,IntPtr.Zero,2,UIntPtr.Zero,dir))) break;
     stage="temp_path"; if (!Check(r,stage,JetSetSystemParameterW(ref instance,IntPtr.Zero,1,UIntPtr.Zero,Path.Combine(folder,"temp.edb")))) break;
     stage="log_size"; if (!Check(r,stage,JetSetSystemParameterW(ref instance,IntPtr.Zero,11,new UIntPtr(1024),null))) break;
     stage="init"; if (!Check(r,stage,JetInit(ref instance))) break;
     stage="session"; if (!(sessionOpen=Check(r,stage,JetBeginSessionW(instance,out session,null,null)))) break;
     stage="create_db"; if (!(opened=Check(r,stage,JetCreateDatabaseW(session,Path.Combine(folder,"census.edb"),null,out db,0)))) break;
     stage="create_table"; if (!(tableOpen=Check(r,stage,JetCreateTableW(session,db,"Synthetic",1,100,out table)))) break;
     stage="close_table"; if (!Check(r,stage,JetCloseTable(session,table))) break; tableOpen=false;
     stage="reopen_table"; tableOpen=Check(r,stage,JetOpenTableW(session,db,"Synthetic",IntPtr.Zero,0,0,out table));
    } while(false);
   } catch (Exception ex) { r.Add(stage+"|ERROR|Exception type: "+ex.GetType().Name); }
   finally {
    // Cleanup only handles actually opened by this probe; no retries of failed operations except handle closure.
    if(tableOpen) { try { clean &= Check(r,"cleanup_table",JetCloseTable(session,table)); } catch { clean=false; } }
    if(opened) { try { clean &= Check(r,"cleanup_db",JetCloseDatabase(session,db,0)); } catch { clean=false; } }
    if(sessionOpen) { try { clean &= Check(r,"cleanup_session",JetEndSession(session,0)); } catch { clean=false; } }
    if(allocated && instance!=IntPtr.Zero) { try { clean &= Check(r,"terminate",JetTerm(instance)); } catch { clean=false; } }
    r.Add("engine_cleanup|"+(clean?"PASS":"ERROR")+"|"+(clean?"Handles closed or not allocated.":"Handle cleanup not confirmed."));
   }
   return r.ToArray();
  }
 }
}
'@
        }
        $results += New-Result 'ESE.compile' 'PASS' 'Interop type available; native calls are separately tested.'
        $stage = 'native'
        $nativeStarted = $true
        $rows = [NativeCensus.EseProbe040]::Run($eseDir)
        $reopenOk = $false
        foreach ($row in $rows) {
            $parts = $row -split '\|',3
            $results += New-Result ('ESE.' + $parts[0]) $parts[1] $parts[2]
            if ($parts[0] -eq 'engine_cleanup' -and $parts[1] -eq 'PASS') { $safeCleanup = $true }
            if ($parts[0] -eq 'reopen_table' -and $parts[1] -eq 'PASS') { $reopenOk = $true }
        }
        if ($reopenOk -and $safeCleanup) { $results += New-Result 'ESE.functional' 'PASS' 'Disposable database and table created; table reopened; engine closed. Row I/O not tested.' }
        else { $results += New-Result 'ESE.functional' 'FAIL' 'Database/table round trip or clean termination not confirmed. No alternate access attempted.' }
    } catch { $results += New-Result ('ESE.' + $stage) 'ERROR' ('Error category: ' + $_.CategoryInfo.Category + '; no alternate access attempted.') }
    finally {
        if ($eseCreated -and (-not $nativeStarted -or $safeCleanup)) {
            try {
                # Only expected ESE file names in this newly created isolated directory.
                foreach ($item in @(Get-ChildItem -LiteralPath $eseDir -Force -ErrorAction Stop)) {
                    if (-not $item.PSIsContainer -and -not ($item.Attributes -band 1024) -and $item.Name -match '^(census\.(edb(\.jfm)?|jfm)|temp\.(edb(\.jfm)?|jfm)|edb[a-z0-9]*\.(log|jtx|jrs|chk|jcp)|res[0-9]+\.log)$') {
                        Remove-Item -LiteralPath $item.FullName -ErrorAction Stop -Confirm:$false
                    }
                }
                if (@(Get-ChildItem -LiteralPath $eseDir -Force -ErrorAction Stop).Count -eq 0) {
                    Remove-Item -LiteralPath $eseDir -ErrorAction Stop -Confirm:$false
                    $results += New-Result 'ESE.file_cleanup' 'PASS' 'Disposable ESE files removed.'
                } else { $results += New-Result 'ESE.file_cleanup' 'OBSERVED' 'Unexpected files retained in dedicated scratch directory; no recursive removal.' }
            } catch { $results += New-Result 'ESE.file_cleanup' 'ERROR' 'Cleanup incomplete; synthetic files may remain.' }
        } elseif ($eseCreated) { $results += New-Result 'ESE.file_cleanup' 'NOT_TESTED' 'Engine cleanup not confirmed; scratch retained.' }
    }
}

# Explicitly selected local PST only. No folder enumeration, content extraction,
# decoding, repair, full-file hash, or writes to the source file.
if ($PstPath) {
    $pst = $null
    $header = $null
    try {
        if ($PstPath -notmatch '^[A-Za-z]:\\' -or $PstPath -match '[*?\[\]]') { throw 'Local absolute PST path required.' }
        $pst = Get-Item -LiteralPath $PstPath -ErrorAction Stop
        if ($pst.PSIsContainer -or $pst.PSProvider.Name -ne 'FileSystem' -or $pst.Extension -ne '.pst' -or ($pst.Attributes -band 1024) -or $pst.PSDrive.DisplayRoot -like '\\*' -or $pst.PSDrive.Root -like '\\*') { throw 'Ordinary local PST file required.' }
        # Operator must choose an approved local, closed export (not synced storage).
        if ($PSVersionTable.PSVersion.Major -ge 7) { $header = @(Get-Content -LiteralPath $pst.FullName -AsByteStream -TotalCount 564 -ErrorAction Stop) }
        else { $header = @(Get-Content -LiteralPath $pst.FullName -Encoding Byte -TotalCount 564 -ErrorAction Stop) }
        $results += New-Result 'PST.header_read' 'PASS' ('Bounded bytes read: ' + $header.Count)
    } catch { $results += New-Result 'PST.header_read' 'ERROR' ('Error category: ' + $_.CategoryInfo.Category) }
    if ($null -ne $header) {
        if ($header.Count -lt 12 -or ($header[0..3] -join ',') -ne '33,66,68,78' -or ($header[8..9] -join ',') -ne '83,77') {
            $results += New-Result 'PST.header_parse' 'FAIL' 'Truncated or unrecognized PST signature; no additional reads.'
        } else {
            $version = [int]$header[10] + 256 * [int]$header[11]
            $results += New-Result 'PST.header_parse' 'PASS' ('PST signature and version parsed; version=' + $version + '; CRC not verified.')
            $cryptOffset = -1
            if ($version -in 14,15) { $cryptOffset = 461; $results += New-Result 'PST.format' 'OBSERVED' 'ANSI' }
            elseif ($version -eq 23) { $cryptOffset = 513; $results += New-Result 'PST.format' 'OBSERVED' 'Unicode (512-byte pages)' }
            elseif ($version -eq 37) { $results += New-Result 'PST.format' 'OBSERVED' 'WIP-capable version; no further reads.' }
            else { $results += New-Result 'PST.format' 'OBSERVED' 'Other version; root layout not qualified.' }
            $allowRoots = $false
            if ($cryptOffset -ge 0 -and $header.Count -gt $cryptOffset) {
                if ($header[$cryptOffset - 1] -eq 128) {
                    $crypt = [int]$header[$cryptOffset]
                    $results += New-Result 'PST.encoding' 'OBSERVED' ('Header encoding method=' + $crypt + '; no decoding attempted.')
                    if ($crypt -in 0,1,2) { $allowRoots = $true }
                } else { $results += New-Result 'PST.encoding' 'FAIL' 'Unexpected header sentinel; no further reads.' }
            } else { $results += New-Result 'PST.encoding' 'NOT_TESTED' 'Unsupported or incomplete header layout.' }
            if ($PstRootTest -and $allowRoots -and $mode -eq 'FullLanguage') {
                $stream = $null
                try {
                    # No sharing with writers; if in use, stop instead of retrying.
                    $stream = [System.IO.File]::Open($pst.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                    $bytes = [byte[]]$header
                    if ($version -eq 23) {
                        $offsets = @([BitConverter]::ToUInt64($bytes,224),[BitConverter]::ToUInt64($bytes,240))
                        $trailer = 496
                    } else {
                        $offsets = @([BitConverter]::ToUInt32($bytes,188),[BitConverter]::ToUInt32($bytes,196))
                        $trailer = 500
                    }
                    $types = @(129,128)
                    $labels = @('NBT','BBT')
                    for ($i=0; $i -lt 2; $i++) {
                        $name = 'PST.root_' + $labels[$i]
                        $off = $offsets[$i]
                        if ($stream.Length -lt 1024 -or $off -lt 512 -or ($off % 512) -ne 0 -or $off -gt ($stream.Length - 512)) {
                            $results += New-Result $name 'FAIL' 'Root page offset outside permitted bounds or unaligned.'
                            break
                        }
                        $null = $stream.Seek([long]$off,[System.IO.SeekOrigin]::Begin)
                        $page = New-Object byte[] 512
                        $n = 0
                        while ($n -lt 512) {
                            $got = $stream.Read($page,$n,512-$n)
                            if ($got -le 0) { break }
                            $n += $got
                        }
                        if ($n -eq 512 -and $page[$trailer] -eq $types[$i] -and $page[$trailer+1] -eq $types[$i]) {
                            $results += New-Result $name 'PASS' 'Read one 512-byte root page; trailer type matches. CRC and entries not validated.'
                        } else {
                            $results += New-Result $name 'FAIL' 'Short read or unexpected page type; stopped.'
                            break
                        }
                    }
                } catch { $results += New-Result 'PST.root_read' 'ERROR' ('Error category: ' + $_.CategoryInfo.Category) }
                finally { if ($null -ne $stream) { $stream.Dispose() } }
            } else { $results += New-Result 'PST.root_read' 'NOT_TESTED' 'Requires explicit PstRootTest, FullLanguage, and recognized non-WIP header.' }
        }
    }
} else { $results += New-Result 'PST.header_read' 'NOT_TESTED' 'No explicitly selected PST.' }
$results += New-Result 'PST.message_extraction' 'NOT_TESTED' 'No message bodies, identities, attachment data or decrypted content extracted.'

# One HTTPS HEAD to the official portal only. No redirect following, cookies,
# explicit credentials, client certificates, payload, API guessing or retries.
if ($HttpsEndpoint) {
    try {
        # Reject userinfo, query, fragments, non-HTTPS and ambiguous host strings.
        $uri = [uri]$HttpsEndpoint
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -cne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or -not $uri.Host) {
            throw 'An explicit HTTPS endpoint without credentials or query is required.'
        }
        $response = Invoke-WebRequest -Uri $HttpsEndpoint -Method Head -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 10 -ErrorAction Stop
        $code = [int]$response.StatusCode
        $results += New-Result 'Network.https' 'PASS' ('HTTP ' + $code + '; portal response only.')
    } catch {
        $code = 0
        if ($null -ne $_.Exception.Response) {
            try { $code = [int]$_.Exception.Response.StatusCode } catch { $code = 0 }
        }
        if ($code -ge 100 -and $code -le 599) {
            $results += New-Result 'Network.https' 'OBSERVED' ('HTTP ' + $code + '; response may be from portal or intermediary; no redirect followed.')
        } else {
            $results += New-Result 'Network.https' 'ERROR' ('Error category: ' + $_.CategoryInfo.Category + '; no retries.')
        }
    }
} else { $results += New-Result 'Network.https' 'NOT_TESTED' 'Requires explicit HttpsEndpoint.' }
$results += New-Result 'Network.reasoning_api' 'NOT_TESTED' 'No authenticated inference, endpoint discovery or credential access.'

$report = [pscustomobject]@{
    schema = 'native.windows-census.v1'
    script_version = '0.4.0'
    mode = $(if ($LocalTests -or $PstPath -or $HttpsEndpoint -or $EseTest) { 'selected-functional' } else { 'passive' })
    results = $results
}
try { ConvertTo-Json -InputObject $report -Depth 6 -ErrorAction Stop }
catch { $results | Format-Table -AutoSize; Write-Warning 'JSON serialization failed; table shown instead.' }