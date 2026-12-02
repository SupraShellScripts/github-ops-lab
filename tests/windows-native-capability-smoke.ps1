# Synthetic Windows capability smoke. No network, Office or real data.
$ErrorActionPreference = 'Stop'
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') { throw 'CI FullLanguage required' }
$dir = Join-Path $env:RUNNER_TEMP ('native-smoke-' + (New-Guid))
$null = New-Item -ItemType Directory -Path $dir
function Assert($ok, $name) {
    if (-not $ok) { throw "FAIL: $name" }
    Write-Output "PASS: $name"
}
try {
    Write-Output "Runtime: $($PSVersionTable.PSVersion)"
    $bin = Join-Path $dir 'sample.bin'
    [byte[]]$expected = 0,1,2,127,128,255,42,10
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        Set-Content -LiteralPath $bin -Value $expected -AsByteStream
        $actual = Get-Content -LiteralPath $bin -AsByteStream -ReadCount 0
        $bounded = Get-Content -LiteralPath $bin -AsByteStream -TotalCount 4
    } else {
        Set-Content -LiteralPath $bin -Value $expected -Encoding Byte
        $actual = Get-Content -LiteralPath $bin -Encoding Byte -ReadCount 0
        $bounded = Get-Content -LiteralPath $bin -Encoding Byte -TotalCount 4
    }
    Assert (($actual -join ',') -eq ($expected -join ',')) 'binary roundtrip'
    Assert (($bounded -join ',') -eq '0,1,2,127') 'bounded read'
    $hash = '7960B0F4C8D96F5DE820359EDBAF73E98EE8BCAAB6468AECD84211F10B722F98'
    Assert ((Get-FileHash -LiteralPath $bin -Algorithm SHA256).Hash -eq $hash) 'SHA256'
    $txt = Join-Path $dir 'sample.txt'
    $sample = 'English-' + [char]0x00E4 + '-' + [char]0x0E01
    Set-Content -LiteralPath $txt -Value $sample -Encoding UTF8 -NoNewline
    Assert ((Get-Content -LiteralPath $txt -Raw -Encoding UTF8) -ceq $sample) 'Unicode'
    $obj = ConvertFrom-Json (ConvertTo-Json -InputObject ([pscustomobject]@{id='SYN-001';count=2;items=@('a','b')}) -Depth 4)
    Assert ($obj.id -eq 'SYN-001' -and $obj.count -eq 2 -and ($obj.items -join ',') -eq 'a,b') 'JSON'
    [xml]$doc = '<root><item id="1">sample</item></root>'
    Assert ($doc.root.item.id -eq '1' -and $doc.root.item.'#text' -eq 'sample') 'XML'
    $moved = Join-Path $dir 'moved.txt'
    Move-Item -LiteralPath $txt -Destination $moved
    Add-Content -LiteralPath $moved -Value 'SYN-END' -Encoding UTF8
    Assert ((-not (Test-Path -LiteralPath $txt)) -and ((Get-Content -LiteralPath $moved -Raw -Encoding UTF8) -match 'SYN-END')) 'rename append'
    $s = [IO.File]::OpenRead($bin)
    try { $null = $s.Seek(5,[IO.SeekOrigin]::Begin); Assert ($s.Length -eq 8 -and $s.ReadByte() -eq 255) 'managed seek' } finally { $s.Dispose() }
    $zip = Join-Path $dir 'sample.zip'; $expanded = Join-Path $dir 'expanded'
    Compress-Archive -LiteralPath $bin -DestinationPath $zip -CompressionLevel Fastest
    Expand-Archive -LiteralPath $zip -DestinationPath $expanded
    Assert ((Get-FileHash -LiteralPath (Join-Path $expanded 'sample.bin')).Hash -eq $hash) 'ZIP'
    # Structural synthetic binary fixture, NOT a valid complete PST.
    [byte[]]$fixture = New-Object byte[] 2048
    [byte[]]$magic = 33,66,68,78
    [Array]::Copy($magic,0,$fixture,0,4)
    $fixture[8]=83; $fixture[9]=77; $fixture[10]=23; $fixture[512]=128
    [Array]::Copy([BitConverter]::GetBytes([uint64]1024),0,$fixture,224,8)
    [Array]::Copy([BitConverter]::GetBytes([uint64]1536),0,$fixture,240,8)
    $fixture[1520]=129; $fixture[1521]=129; $fixture[2032]=128; $fixture[2033]=128
    $p = Join-Path $dir 'synthetic.bin'
    [IO.File]::WriteAllBytes($p,$fixture)
    if ($PSVersionTable.PSVersion.Major -ge 7) { $h=@(Get-Content -LiteralPath $p -AsByteStream -TotalCount 564) }
    else { $h=@(Get-Content -LiteralPath $p -Encoding Byte -TotalCount 564) }
    Assert ($h.Count -eq 564 -and ($h[0..3] -join ',') -eq '33,66,68,78') 'bounded header'
    $s=[IO.File]::Open($p,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $offs=@([BitConverter]::ToUInt64([byte[]]$h,224),[BitConverter]::ToUInt64([byte[]]$h,240))
        $types=@(129,128)
        for($i=0;$i -lt 2;$i++){
            $off=$offs[$i]
            Assert ($off -ge 512 -and $off % 512 -eq 0 -and $off -le ($s.Length-512)) "root range $i"
            $null=$s.Seek([long]$off,[IO.SeekOrigin]::Begin)
            $page=New-Object byte[] 512; $n=0
            while($n -lt 512){$got=$s.Read($page,$n,512-$n);if($got -le 0){break};$n+=$got}
            Assert ($n -eq 512 -and $page[496] -eq $types[$i] -and $page[497] -eq $types[$i]) "root page $i"
        }
    } finally { $s.Dispose() }
    $ese=Join-Path $dir 'ese'; $null=New-Item -ItemType Directory -Path $ese
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public static class NativeSmoke {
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
 static void Check(string n,int code){if(code<0)throw new Exception(n+" JET_ERR="+code);}
 public static void Run(string folder){
  IntPtr i=IntPtr.Zero,s=IntPtr.Zero,t=IntPtr.Zero; uint db=0;
  bool allocated=false,session=false,database=false,table=false;
  try {
   string dir=folder.TrimEnd('\\')+"\\";
   Check("instance",JetCreateInstanceW(out i,"Synthetic-"+Guid.NewGuid().ToString("N"))); allocated=true;
   Check("system",JetSetSystemParameterW(ref i,IntPtr.Zero,0,UIntPtr.Zero,dir));
   Check("log",JetSetSystemParameterW(ref i,IntPtr.Zero,2,UIntPtr.Zero,dir));
   Check("temp",JetSetSystemParameterW(ref i,IntPtr.Zero,1,UIntPtr.Zero,Path.Combine(folder,"temp.edb")));
   Check("size",JetSetSystemParameterW(ref i,IntPtr.Zero,11,new UIntPtr(1024),null));
   Check("init",JetInit(ref i));
   Check("session",JetBeginSessionW(i,out s,null,null)); session=true;
   Check("db",JetCreateDatabaseW(s,Path.Combine(folder,"census.edb"),null,out db,0)); database=true;
   Check("table",JetCreateTableW(s,db,"Synthetic",1,100,out t)); table=true;
   Check("close",JetCloseTable(s,t)); table=false;
   Check("open",JetOpenTableW(s,db,"Synthetic",IntPtr.Zero,0,0,out t)); table=true;
  } finally {
   int a=0,b=0,c=0,d=0;
   if(table)a=JetCloseTable(s,t);
   if(database)b=JetCloseDatabase(s,db,0);
   if(session)c=JetEndSession(s,0);
   if(allocated && i!=IntPtr.Zero)d=JetTerm(i);
   Check("cleanup table",a);Check("cleanup db",b);Check("cleanup session",c);Check("term",d);
  }
 }
}
'@
    [NativeSmoke]::Run($ese)
    Assert (Test-Path -LiteralPath (Join-Path $ese 'census.edb')) 'ESE table create and reopen'
} finally {
    # Hosted CI only, unique synthetic directory created above.
    Remove-Item -LiteralPath $dir -Recurse -Force
}
