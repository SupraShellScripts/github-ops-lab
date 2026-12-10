# Windows CI-only synthetic ESE qualification. Not an AIrea51 collector or PST runtime.
# Requires explicit FullLanguage dynamic compilation; never run on a restricted host without approval.
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or !$env:RUNNER_TEMP){throw 'CI_SYNTHETIC_ONLY'}
if($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage'){throw 'FULL_LANGUAGE_REQUIRED'}
$dir=Join-Path $env:RUNNER_TEMP ('ese-rdte-'+[guid]::NewGuid().ToString('N').Substring(0,12))
$null=New-Item -ItemType Directory -Path $dir -ErrorAction Stop
try {
 Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public sealed class EseRowQualification : IDisposable {
 [StructLayout(LayoutKind.Sequential)] struct Column {
  public uint cbStruct,columnid,coltyp;
  public ushort country,language,cp,collate;
  public uint cbMax,grbit;
 }
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetCreateInstanceW(out IntPtr i,string name);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetSetSystemParameterW(ref IntPtr i,IntPtr s,uint p,UIntPtr v,string text);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetInit(ref IntPtr i);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetBeginSessionW(IntPtr i,out IntPtr s,string user,string password);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetCreateDatabaseW(IntPtr s,string file,string connect,out uint db,uint flags);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetAttachDatabaseW(IntPtr s,string file,uint flags);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetOpenDatabaseW(IntPtr s,string file,string connect,out uint db,uint flags);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetCreateTableW(IntPtr s,uint db,string name,uint pages,uint density,out IntPtr t);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetOpenTableW(IntPtr s,uint db,string name,IntPtr parameters,uint cb,uint flags,out IntPtr t);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetAddColumnW(IntPtr s,IntPtr t,string name,ref Column def,IntPtr d,uint cb,out uint id);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Ansi)] static extern int JetCreateIndexA(IntPtr s,IntPtr t,string name,uint flags,byte[] key,uint cb,uint density);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetSetCurrentIndexW(IntPtr s,IntPtr t,string name);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetBeginTransaction(IntPtr s);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetCommitTransaction(IntPtr s,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetRollback(IntPtr s,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetPrepareUpdate(IntPtr s,IntPtr t,uint prep);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetSetColumn(IntPtr s,IntPtr t,uint col,byte[] data,uint cb,uint flags,IntPtr info);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetUpdate(IntPtr s,IntPtr t,IntPtr bookmark,uint cb,IntPtr actual);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetMakeKey(IntPtr s,IntPtr t,byte[] data,uint cb,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetSeek(IntPtr s,IntPtr t,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetRetrieveColumn(IntPtr s,IntPtr t,uint col,[Out] byte[] data,uint cb,out uint actual,uint flags,IntPtr info);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetMove(IntPtr s,IntPtr t,int rows,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetCloseTable(IntPtr s,IntPtr t);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetCloseDatabase(IntPtr s,uint db,uint flags);
 [DllImport("esent.dll",ExactSpelling=true,CharSet=CharSet.Unicode)] static extern int JetDetachDatabaseW(IntPtr s,string file);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetEndSession(IntPtr s,uint flags);
 [DllImport("esent.dll",ExactSpelling=true)] static extern int JetTerm(IntPtr i);
 const uint ColLong=4, ColText=10, ColBinary=9, IndexPrimaryUnique=3;
 const int RecordNotFound=-1601, KeyDuplicate=-1605, NoCurrentRecord=-1603;
 IntPtr i=IntPtr.Zero,s=IntPtr.Zero,t=IntPtr.Zero;
 uint db,keyId,textId,binId;
 bool allocated,session,attached,opened,table,transaction;
 string file;
 static void Check(string name,int rc){if(rc!=0)throw new Exception(name+" JET_ERR="+rc);}
 static void Assert(string name,bool ok){if(!ok)throw new Exception("FAIL: "+name);Console.WriteLine("PASS: "+name);}
 static readonly string Sample="English-\u00e4-\u0e01";
 static readonly byte[] Bytes=new byte[]{0,1,128,255,42};
 public void Open(string folder,bool create) {
  file=Path.Combine(folder,"rows.edb");
  Check("instance",JetCreateInstanceW(out i,"SyntheticRows-"+Guid.NewGuid().ToString("N")));allocated=true;
  string dir=folder.TrimEnd('\\')+"\\";
  Check("system",JetSetSystemParameterW(ref i,IntPtr.Zero,0,UIntPtr.Zero,dir));
  Check("log",JetSetSystemParameterW(ref i,IntPtr.Zero,2,UIntPtr.Zero,dir));
  Check("temp",JetSetSystemParameterW(ref i,IntPtr.Zero,1,UIntPtr.Zero,Path.Combine(folder,"temp.edb")));
  Check("logsize",JetSetSystemParameterW(ref i,IntPtr.Zero,11,new UIntPtr(1024),null));
  Check("init",JetInit(ref i));
  Check("session",JetBeginSessionW(i,out s,null,null));session=true;
  if(create) {
   Check("database",JetCreateDatabaseW(s,file,null,out db,0));attached=true;opened=true;
   Begin();
   Check("table",JetCreateTableW(s,db,"SyntheticRows",1,100,out t));table=true;
   keyId=Add("RowId",ColLong,4,0);textId=Add("TextValue",ColText,128,1200);binId=Add("BytesValue",ColBinary,128,0);
   byte[] key=Encoding.ASCII.GetBytes("+RowId\0\0");
   Check("primary index",JetCreateIndexA(s,t,"ById",IndexPrimaryUnique,key,(uint)key.Length,100));
   Commit();
   Assert("transactional schema and unique primary index",true);
  } else {
   Check("attach",JetAttachDatabaseW(s,file,0));attached=true;
   Check("open db",JetOpenDatabaseW(s,file,null,out db,0));opened=true;
   Check("open table",JetOpenTableW(s,db,"SyntheticRows",IntPtr.Zero,0,0,out t));table=true;
  }
  Check("select primary",JetSetCurrentIndexW(s,t,"ById"));
 }
 uint Add(string name,uint typ,uint max,ushort cp){
  Column c=new Column();c.cbStruct=(uint)Marshal.SizeOf(typeof(Column));c.coltyp=typ;c.cbMax=max;c.cp=cp;
  uint id;Check("column "+name,JetAddColumnW(s,t,name,ref c,IntPtr.Zero,0,out id));return id;
 }
 void Begin(){Check("begin",JetBeginTransaction(s));transaction=true;}
 void Commit(){Check("commit",JetCommitTransaction(s,0));transaction=false;}
 void Rollback(){Check("rollback",JetRollback(s,0));transaction=false;}
 void Set(uint col,byte[] data){Check("set column",JetSetColumn(s,t,col,data,(uint)data.Length,0,IntPtr.Zero));}
 int Insert(int id,string value){
  Check("prepare insert",JetPrepareUpdate(s,t,0));
  Set(keyId,BitConverter.GetBytes(id));Set(textId,Encoding.Unicode.GetBytes(value));Set(binId,Bytes);
  return JetUpdate(s,t,IntPtr.Zero,0,IntPtr.Zero);
 }
 int Seek(int id){
  byte[] k=BitConverter.GetBytes(id);
  Check("make key",JetMakeKey(s,t,k,(uint)k.Length,1));
  return JetSeek(s,t,1);
 }
 byte[] Read(uint col){
  byte[] b=new byte[128];uint n;Check("retrieve column",JetRetrieveColumn(s,t,col,b,(uint)b.Length,out n,0,IntPtr.Zero));
  if(n>b.Length)throw new Exception("retrieve size bound");Array.Resize(ref b,(int)n);return b;
 }
 int Id(){return BitConverter.ToInt32(Read(keyId),0);}
 void VerifyRows(){
  Check("seek 7",Seek(7));
  Assert("exact index lookup",Id()==7);
  Assert("Unicode text roundtrip",Encoding.Unicode.GetString(Read(textId))==Sample);
  Assert("binary roundtrip",Convert.ToBase64String(Read(binId))==Convert.ToBase64String(Bytes));
  Assert("rolled-back row absent",Seek(9)==RecordNotFound);
  Check("first",JetMove(s,t,int.MinValue,0));Assert("primary order first",Id()==2);
  Check("next",JetMove(s,t,1,0));Assert("primary order next",Id()==7);
  Assert("exact two committed rows",JetMove(s,t,1,0)==NoCurrentRecord);
 }
 public static void Run(string folder){
  uint k=0,txt=0,bin=0;
  using(var a=new EseRowQualification()){
   a.Open(folder,true);
   k=a.keyId;txt=a.textId;bin=a.binId;
   a.Begin();Check("insert 7",a.Insert(7,Sample));Check("insert 2",a.Insert(2,"second"));a.Commit();
   Assert("two committed inserts",true);
   a.Begin();Check("insert 9",a.Insert(9,"rollback"));a.Rollback();
   a.Begin();int dup=a.Insert(7,"duplicate");a.Rollback();Assert("duplicate key rejected",dup==KeyDuplicate);
   a.Begin();a.VerifyRows();a.Commit();
  }
  Assert("engine clean close before restart",true);
  using(var b=new EseRowQualification()){
   b.Open(folder,false);
   b.keyId=k;b.textId=txt;b.binId=bin;
   b.Begin();b.VerifyRows();b.Commit();
  }
  Assert("clean restart persisted only committed rows",true);
 }
 public void Dispose(){
  // Always attempt every applicable close, even after an earlier failure.
  int a=0,b=0,c=0,d=0,e=0,f=0;
  if(transaction)a=JetRollback(s,0);
  if(table)b=JetCloseTable(s,t);
  if(opened)c=JetCloseDatabase(s,db,0);
  if(attached)d=JetDetachDatabaseW(s,file);
  if(session)e=JetEndSession(s,0);
  if(allocated&&i!=IntPtr.Zero)f=JetTerm(i);
  if(a<0||b<0||c<0||d<0||e<0||f<0)throw new Exception("cleanup failed: "+a+","+b+","+c+","+d+","+e+","+f);
 }
}
'@
 [EseRowQualification]::Run($dir)
 Write-Host ('ESE_ROW_TRANSACTION_QUALIFIED '+$PSVersionTable.PSVersion)
} finally {
 # Scratch is a unique directory owned by this CI test, never a user path.
 Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
}
if(Test-Path -LiteralPath $dir){throw 'ESE_SCRATCH_CLEANUP_FAILED'}
Write-Host 'PASS: disposable scratch removed'
