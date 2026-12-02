# Bounded SHA-1 Git wire pack writer/reader for DLE-only transport.
# Windows PowerShell 5.1 + built-in .NET. No external Git process.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'psgitlite-native/PSGitLiteCore.psm1') -ErrorAction Stop
$script:Bound=16777216
$script:ObjectBound=1048576
$script:Ascii=[Text.Encoding]::ASCII
function Hex([byte[]]$b){([BitConverter]::ToString($b)).Replace('-','').ToLowerInvariant()}
function Sha([byte[]]$b){$h=[Security.Cryptography.SHA1]::Create();try{return ,$h.ComputeHash($b)}finally{$h.Dispose()}}
function Slice([byte[]]$b,[long]$p,[long]$n){if($p -lt 0 -or $n -lt 0 -or $p+$n -gt $b.Length){throw 'PACK_RANGE'};$a=New-Object byte[] ([int]$n);[Array]::Copy($b,[int]$p,$a,0,[int]$n);return ,$a}
function U32([byte[]]$b,[int]$p){if($p -lt 0 -or $p+4 -gt $b.Length){throw 'PACK_U32'};[uint64]$n=0;for($j=0;$j -lt 4;$j++){$n=($n -shl 8) -bor [uint64]$b[$p+$j]};return [uint32]$n}
function Write32([IO.Stream]$s,[uint32]$n){foreach($k in 24,16,8,0){$s.WriteByte([byte](($n -shr $k) -band 255))}}
function Adler([byte[]]$b){[uint32]$a=1;[uint32]$z=0;foreach($v in $b){$a=($a+$v)%65521;$z=($z+$a)%65521};return [uint32](([uint64]$z -shl 16) -bor $a)}
function Write-GitLiteWirePack {
 [CmdletBinding()]param([Parameter(Mandatory)][string]$RepositoryPath,[Parameter(Mandatory)][string[]]$ObjectIds)
 if($ObjectIds.Count -lt 1 -or $ObjectIds.Count -gt 640){throw 'PACK_OBJECT_COUNT'}
 $seen=@{};$m=[IO.MemoryStream]::new();[long]$total=0
 try{
  $head=$script:Ascii.GetBytes('PACK');$m.Write($head,0,4);Write32 $m 2;Write32 $m $ObjectIds.Count
  foreach($id in $ObjectIds){
   if($id -cnotmatch '^[0-9a-f]{40}$' -or $seen.ContainsKey($id)){throw 'PACK_OBJECT_ID'};$seen[$id]=$true
   $o=Get-GitLiteObject -RepositoryPath $RepositoryPath -Sha $id
   $type=@{commit=1;tree=2;blob=3}[$o.Type];if(!$type -or $o.Data.Length -gt $script:ObjectBound){throw 'PACK_OBJECT_TYPE_OR_SIZE'}
   $total+=$o.Data.Length;if($total -gt $script:Bound){throw 'PACK_TOTAL_EXPANSION'}
   [long]$size=$o.Data.Length;$v=($type -shl 4) -bor ($size -band 15);$size=$size -shr 4
   if($size){$v=$v -bor 128};$m.WriteByte([byte]$v)
   while($size){$v=$size -band 127;$size=$size -shr 7;if($size){$v=$v -bor 128};$m.WriteByte([byte]$v)}
   $m.WriteByte(0x78);$m.WriteByte(0x9c)
   if(!$o.Data.Length){$m.WriteByte(3);$m.WriteByte(0)}else{
    $def=[IO.Compression.DeflateStream]::new($m,[IO.Compression.CompressionMode]::Compress,$true)
    try{$def.Write($o.Data,0,$o.Data.Length)}finally{$def.Dispose()}
   }
   Write32 $m (Adler $o.Data)
   if($m.Length -gt $script:Bound){throw 'PACK_WIRE_LIMIT'}
  }
  $digest=Sha $m.ToArray();$m.Write($digest,0,$digest.Length)
  return ,$m.ToArray()
 }finally{$m.Dispose()}
}
# Determine the precise end of each RFC1951 stream. DeflateStream alone can read
# ahead into the next object, so stream.Position is not a framing oracle.
function Bits($s,[int]$n){
 if($n -lt 0 -or $n -gt 16 -or $s.pos+$n -gt $s.limit){throw 'DEFLATE_BITS'}
 [int]$v=0;for($j=0;$j -lt $n;$j++){$p=[int]($s.pos -shr 3);$v=$v -bor ((($s.bytes[$p] -shr ($s.pos -band 7)) -band 1) -shl $j);$s.pos++}
 return $v
}
function Huff([int[]]$lengths){
 $counts=New-Object int[] 16;$next=New-Object int[] 16;$map=@{};[int]$max=0
 foreach($n in $lengths){if($n -lt 0 -or $n -gt 15){throw 'DEFLATE_CODE_LENGTH'};if($n){$counts[$n]++;if($n -gt $max){$max=$n}}}
 [int]$code=0;for($n=1;$n -le 15;$n++){$code=($code+$counts[$n-1]) -shl 1;$next[$n]=$code;if($code+$counts[$n] -gt (1 -shl $n)){throw 'DEFLATE_OVERSUBSCRIBED'}}
 for($j=0;$j -lt $lengths.Length;$j++){$n=$lengths[$j];if($n){$map[($n*65536+$next[$n])]=$j;$next[$n]++}}
 return @{map=$map;max=$max}
}
function Symbol($s,$h){
 [int]$c=0;for($n=1;$n -le $h.max;$n++){$c=($c -shl 1) -bor (Bits $s 1);$key=$n*65536+$c;if($h.map.ContainsKey($key)){return [int]$h.map[$key]}}
 throw 'DEFLATE_INVALID_SYMBOL'
}
function DeflateEnd([byte[]]$b,[int]$start,[int]$limit,[int]$expected){
 $s=@{bytes=$b;pos=($start*8);limit=($limit*8)}
 $lenBase=@(3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258)
 $lenExtra=@(0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0)
 $distBase=@(1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577)
 $distExtra=@(0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13)
 [int]$out=0;[int]$blocks=0
 do{
  $blocks++;if($blocks -gt 4096){throw 'DEFLATE_BLOCK_LIMIT'}
  $final=Bits $s 1;$kind=Bits $s 2
  if($kind -eq 0){
   $s.pos=($s.pos+7) -band (-bnot 7);$n=Bits $s 16;$inv=Bits $s 16
   if(($n -bxor $inv) -ne 65535 -or $s.pos+$n*8 -gt $s.limit){throw 'DEFLATE_STORED_BLOCK'}
   $s.pos+=$n*8;$out+=$n
  }else{
   if($kind -eq 1){$ll=New-Object int[] 288;for($j=0;$j -lt 288;$j++){$ll[$j]=if($j -lt 144){8}elseif($j -lt 256){9}elseif($j -lt 280){7}else{8}};$dd=New-Object int[] 32;for($j=0;$j -lt 32;$j++){$dd[$j]=5}}
   elseif($kind -eq 2){
    $nl=(Bits $s 5)+257;$nd=(Bits $s 5)+1;$nc=(Bits $s 4)+4;if($nl -gt 286){throw 'DEFLATE_HLIT'}
    $order=@(16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15);$cl=New-Object int[] 19
    for($j=0;$j -lt $nc;$j++){$cl[$order[$j]]=Bits $s 3};$ct=Huff $cl
    $all=New-Object int[] ($nl+$nd);$j=0
    while($j -lt $all.Length){
     $x=Symbol $s $ct
     if($x -le 15){$all[$j]=$x;$j++;continue}
     $value=0
     if($x -eq 16){if(!$j){throw 'DEFLATE_REPEAT'};$value=$all[$j-1];$repeat=(Bits $s 2)+3}elseif($x -eq 17){$repeat=(Bits $s 3)+3}elseif($x -eq 18){$repeat=(Bits $s 7)+11}else{throw 'DEFLATE_REPEAT'}
     if($j+$repeat -gt $all.Length){throw 'DEFLATE_REPEAT_RANGE'};for($k=0;$k -lt $repeat;$k++){$all[$j]=$value;$j++}
    }
    $ll=New-Object int[] $nl;$dd=New-Object int[] $nd;[Array]::Copy($all,0,$ll,0,$nl);[Array]::Copy($all,$nl,$dd,0,$nd)
   }else{throw 'DEFLATE_RESERVED_BLOCK'}
   if($ll[256] -eq 0){throw 'DEFLATE_NO_END'};$lit=Huff $ll;$dist=Huff $dd
   while($true){
    $symbol=Symbol $s $lit
    if($symbol -lt 256){$out++}elseif($symbol -eq 256){break}else{
     $i=$symbol-257;if($i -lt 0 -or $i -ge $lenBase.Count){throw 'DEFLATE_LENGTH'}
     $length=$lenBase[$i]+(Bits $s $lenExtra[$i]);$i=Symbol $s $dist
     if($i -ge $distBase.Count){throw 'DEFLATE_DISTANCE'};$distance=$distBase[$i]+(Bits $s $distExtra[$i])
     if($distance -gt $out){throw 'DEFLATE_BACKREF'};$out+=$length
    }
    if($out -gt $expected){throw 'DEFLATE_EXPANSION'}
   }
  }
  if($out -gt $expected){throw 'DEFLATE_EXPANSION'}
 }while(!$final)
 if($out -ne $expected){throw 'DEFLATE_SIZE'}
 return [int](($s.pos+7) -shr 3)
}
function Inflate([byte[]]$b,[ref]$p,[int]$limit,[int]$size){
 $start=[int]$p.Value
 if($start+6 -gt $limit -or ($b[$start] -band 15) -ne 8 -or ($b[$start] -shr 4) -gt 7 -or (($b[$start]*256+$b[$start+1])%31) -ne 0 -or ($b[$start+1] -band 32)){throw 'PACK_ZLIB_HEADER'}
 $end=DeflateEnd $b ($start+2) ($limit-4) $size
 if($end+4 -gt $limit){throw 'PACK_ZLIB_TRAILER'}
 $input=[IO.MemoryStream]::new($b,$start+2,$end-$start-2,$false);$out=[IO.MemoryStream]::new()
 try{
  $z=[IO.Compression.DeflateStream]::new($input,[IO.Compression.CompressionMode]::Decompress,$true)
  try{$buf=New-Object byte[] 8192;while(($n=$z.Read($buf,0,$buf.Length)) -gt 0){if($out.Length+$n -gt $size){throw 'PACK_INFLATE_LIMIT'};$out.Write($buf,0,$n)}}finally{$z.Dispose()}
  $data=$out.ToArray();if($data.Length -ne $size -or (Adler $data) -ne (U32 $b $end)){throw 'PACK_ZLIB_INTEGRITY'}
  $p.Value=$end+4;return ,$data
 }finally{$input.Dispose();$out.Dispose()}
}
function DeltaInt([byte[]]$d,[ref]$p){
 [long]$v=0;[int]$shift=0
 do{if($p.Value -ge $d.Length -or $shift -gt 28){throw 'DELTA_INTEGER'};$c=$d[$p.Value];$p.Value++;$v=$v -bor ([long]($c -band 127) -shl $shift);$shift+=7}while($c -band 128)
 return $v
}
function ApplyDelta([byte[]]$base,[byte[]]$delta){
 [int]$p=0;$a=DeltaInt $delta ([ref]$p);$n=DeltaInt $delta ([ref]$p)
 if($a -ne $base.Length -or $n -gt $script:ObjectBound){throw 'DELTA_SIZE'}
 $m=[IO.MemoryStream]::new()
 try{while($p -lt $delta.Length){
  $c=$delta[$p];$p++
  if($c -band 128){[long]$o=0;[long]$k=0
   for($j=0;$j -lt 4;$j++){if($c -band (1 -shl $j)){if($p -ge $delta.Length){throw 'DELTA_TRUNCATED'};$o=$o -bor ([long]$delta[$p] -shl ($j*8));$p++}}
   for($j=0;$j -lt 3;$j++){if($c -band (16 -shl $j)){if($p -ge $delta.Length){throw 'DELTA_TRUNCATED'};$k=$k -bor ([long]$delta[$p] -shl ($j*8));$p++}}
   if(!$k){$k=65536};if($o+$k -gt $base.Length -or $m.Length+$k -gt $n){throw 'DELTA_COPY_RANGE'};$m.Write($base,[int]$o,[int]$k)
  }elseif($c){if($p+$c -gt $delta.Length -or $m.Length+$c -gt $n){throw 'DELTA_INSERT_RANGE'};$m.Write($delta,$p,$c);$p+=$c}else{throw 'DELTA_ZERO_OPCODE'}
 };if($m.Length -ne $n){throw 'DELTA_RESULT_SIZE'};return ,$m.ToArray()}finally{$m.Dispose()}
}
function Import-GitLiteWirePack {
 [CmdletBinding()]param([Parameter(Mandatory)][string]$RepositoryPath,[Parameter(Mandatory)][byte[]]$Pack)
 if($Pack.Length -lt 32 -or $Pack.Length -gt $script:Bound+20 -or $script:Ascii.GetString($Pack,0,4) -cne 'PACK' -or (U32 $Pack 4) -notin @(2,3)){throw 'PACK_HEADER'}
 $limit=$Pack.Length-20
 if((Hex (Sha (Slice $Pack 0 $limit))) -cne (Hex (Slice $Pack $limit 20))){throw 'PACK_CHECKSUM'}
 $count=U32 $Pack 8;if(!$count -or $count -gt 640){throw 'PACK_COUNT'}
 $entries=@();$offsets=@{};[int]$p=12;[long]$expanded=0
 for($i=0;$i -lt $count;$i++){
  $off=$p;if($p -ge $limit){throw 'PACK_TRUNCATED'};$c=[int]$Pack[$p];$p++;$type=($c -shr 4) -band 7;[long]$size=$c -band 15;$shift=4
  while($c -band 128){if($p -ge $limit -or $shift -gt 28){throw 'PACK_ENTRY_SIZE'};$c=$Pack[$p];$p++;$size=$size -bor ([long]($c -band 127) -shl $shift);$shift+=7}
  if($size -gt $script:ObjectBound -or $type -notin @(1,2,3,6,7)){throw 'PACK_ENTRY_UNSUPPORTED'}
  $baseOff=-1;$baseId=''
  if($type -eq 6){if($p -ge $limit){throw 'PACK_OFS'};$c=$Pack[$p];$p++;[long]$distance=$c -band 127
   while($c -band 128){if($p -ge $limit -or $distance -gt $off){throw 'PACK_OFS'};$c=$Pack[$p];$p++;$distance=(($distance+1) -shl 7) -bor ($c -band 127)}
   $baseOff=$off-$distance;if(!$offsets.ContainsKey([int]$baseOff)){throw 'PACK_OFS_BASE'}
  }elseif($type -eq 7){if($p+20 -gt $limit){throw 'PACK_REF'};$baseId=Hex (Slice $Pack $p 20);$p+=20}
  $data=Inflate $Pack ([ref]$p) $limit ([int]$size);$expanded+=$data.Length;if($expanded -gt $script:Bound){throw 'PACK_EXPANSION_LIMIT'}
  $e=@{offset=$off;type=$type;data=$data;baseOff=$baseOff;baseId=$baseId;oid='';kind='';depth=0}
  $entries+=,$e;$offsets[$off]=$e
 }
 if($p -ne $limit){throw 'PACK_TRAILING_BYTES'}
 $byId=@{};$remaining=$entries.Count
 # Only bounded, fully contained packs; thin packs and external bases refused.
 for($pass=0;$pass -le 32 -and $remaining;$pass++){
  $progress=0
  foreach($e in $entries){
   if($e.oid){continue}
   if($e.type -in @(1,2,3)){$e.kind=@{1='commit';2='tree';3='blob'}[[int]$e.type]}
   else{
    $base=$null;if($e.type -eq 6){$base=$offsets[[int]$e.baseOff]}elseif($byId.ContainsKey($e.baseId)){$base=$byId[$e.baseId]}
    if(!$base -or !$base.oid){continue}
    $e.depth=$base.depth+1;if($e.depth -gt 32){throw 'PACK_DELTA_DEPTH'}
    $e.data=ApplyDelta $base.data $e.data;$e.kind=$base.kind;$expanded+=$e.data.Length;if($expanded -gt $script:Bound){throw 'PACK_DELTA_EXPANSION'}
   }
   $id=New-GitLiteObject -RepositoryPath $RepositoryPath -Type $e.kind -Payload $e.data
   if($byId.ContainsKey($id)){throw 'PACK_DUPLICATE_OBJECT'};$e.oid=$id;$byId[$id]=$e;$progress++;$remaining--
  }
  if(!$progress -and $remaining){throw 'PACK_UNRESOLVED_DELTA'}
 }
 if($remaining){throw 'PACK_DELTA_DEPTH'}
 return @{count=$count;object_ids=@($byId.Keys)}
}
Export-ModuleMember -Function Write-GitLiteWirePack,Import-GitLiteWirePack
