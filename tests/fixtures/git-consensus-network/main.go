package main

import (
 "bytes"
 "context"
 "crypto/sha256"
 "fmt"
 "os"
 "os/exec"
 "strconv"
 "strings"
 "sync"
 "os/signal"
 "syscall"
 "encoding/hex"
 stdlog "log"

 abcisrv "github.com/cometbft/cometbft/abci/server"
 cmtlog "github.com/cometbft/cometbft/libs/log"
 cmtjson "github.com/cometbft/cometbft/libs/json"
 ctypes "github.com/cometbft/cometbft/types"
 rpctypes "github.com/cometbft/cometbft/rpc/core/types"

 abci "github.com/cometbft/cometbft/abci/types"
)

// A public synthetic fixture: one text value on a native Git ref.
// This is an application-method test, not a production ledger or consensus implementation.
const ref = "refs/heads/state"
type state struct {height int64; value string; events,prior string}
func (s state) bytes() []byte {return []byte(fmt.Sprintf("%d\n%s\nprofile-v3-epoch-1\n%s\n%s\n",s.height,s.value,s.events,s.prior))}
func (s state) hash() []byte {x:=sha256.Sum256(s.bytes());return x[:]}
func valid(s string) bool {
 if len(s)<1 || len(s)>64 {return false}; for _,c:=range []byte(s){if c<'a'||c>'z'{return false}};return true
}
func parse(b []byte)(state,error){
 a:=strings.Split(string(b),"\n");if len(a)!=6||a[2]!="profile-v3-epoch-1"||a[5]!=""||!valid(a[1]){return state{},fmt.Errorf("state encoding")}
 h,e:=strconv.ParseInt(a[0],10,64);if e!=nil||h<0{return state{},fmt.Errorf("state height")}
 if h==0 && (a[1]!="initial"||a[3]!="-"||a[4]!="genesis"){return state{},fmt.Errorf("genesis")}
 if h>0 {p,e:=hex.DecodeString(a[4]);if e!=nil||len(p)!=32||hex.EncodeToString(p)!=a[4]{return state{},fmt.Errorf("prior")}}
 if a[3]!="-"{
  txs:=strings.Split(a[3],",");for _,tx:=range txs{if !valid(tx){return state{},fmt.Errorf("tx")}}
  if txs[len(txs)-1]!=a[1]{return state{},fmt.Errorf("replay mismatch")}
 }
 s:=state{h,a[1],a[3],a[4]};if !bytes.Equal(s.bytes(),b){return state{},fmt.Errorf("state canonical")};return s,nil
}
type App struct {
 abci.BaseApplication
 mu sync.Mutex
 repo string
 pending, expected string
}
var _ abci.Application = (*App)(nil)
func git(repo string,in []byte,args ...string)([]byte,error){
 cmd:=exec.Command("git",append([]string{"--git-dir="+repo},args...)...)
 cmd.Env=append(os.Environ(),"LC_ALL=C","GIT_CONFIG_NOSYSTEM=1","GIT_CONFIG_GLOBAL=/dev/null","GIT_NO_REPLACE_OBJECTS=1","GIT_AUTHOR_NAME=Fixture","GIT_AUTHOR_EMAIL=fixture@example.invalid","GIT_COMMITTER_NAME=Fixture","GIT_COMMITTER_EMAIL=fixture@example.invalid","GIT_AUTHOR_DATE=2020-01-01T00:00:00Z","GIT_COMMITTER_DATE=2020-01-01T00:00:00Z")
 cmd.Stdin=bytes.NewReader(in);out,e:=cmd.Output();if e!=nil{return nil,fmt.Errorf("git %s: %w",args[0],e)};return out,nil
}
func id(b []byte)string{return strings.TrimSpace(string(b))}
func build(repo,parent string,s state)(string,error){
 b,e:=git(repo,s.bytes(),"hash-object","-w","--stdin");if e!=nil{return "",e}
 tree,e:=git(repo,[]byte("100644 blob "+id(b)+"\tstate.txt\n"),"mktree");if e!=nil{return "",e}
 args:=[]string{"commit-tree",id(tree),"-m","synthetic state"}
 if parent!=""{args=append(args,"-p",parent)}
 c,e:=git(repo,nil,args...);return id(c),e
}
func openRepo(r,fmtName string)(*App,error){
 if _,e:=os.Stat(r);os.IsNotExist(e){
  if out,e:=exec.Command("git","init","-q","--bare","--object-format="+fmtName,r).CombinedOutput();e!=nil{return nil,fmt.Errorf("init %v %s",e,out)}
  c,e:=build(r,"",state{0,"initial","-","genesis"});if e!=nil{return nil,e}
  if _,e=git(r,nil,"update-ref",ref,c,"");e!=nil{return nil,e}
  if _,e=git(r,nil,"symbolic-ref","HEAD",ref);e!=nil{return nil,e}
 }else if e!=nil{return nil,e}
 a:=&App{repo:r};if _,_,e:=a.current();e!=nil{return nil,e};return a,nil
}
func (a *App) current()(state,string,error){
 b,e:=git(a.repo,nil,"rev-parse","--verify",ref);if e!=nil{return state{},"",e};c:=id(b)
 raw,e:=git(a.repo,nil,"show",c+":state.txt");if e!=nil{return state{},"",e};s,e:=parse(raw);return s,c,e
}
func (a *App) Info(_ context.Context,_ *abci.RequestInfo)(*abci.ResponseInfo,error){
 a.mu.Lock();defer a.mu.Unlock();s,_,e:=a.current();if e!=nil{return nil,e}
 return &abci.ResponseInfo{LastBlockHeight:s.height,LastBlockAppHash:s.hash()},nil
}
func (a *App) Query(_ context.Context,_ *abci.RequestQuery)(*abci.ResponseQuery,error){
 a.mu.Lock();defer a.mu.Unlock();s,_,e:=a.current();if e!=nil{return nil,e};return &abci.ResponseQuery{Code:abci.CodeTypeOK,Value:[]byte(s.value),Height:s.height},nil
}
func (a *App) CheckTx(_ context.Context,r *abci.RequestCheckTx)(*abci.ResponseCheckTx,error){
 if !valid(string(r.Tx)){return &abci.ResponseCheckTx{Code:1},nil};return &abci.ResponseCheckTx{Code:abci.CodeTypeOK},nil
}
func (a *App) ProcessProposal(_ context.Context,r *abci.RequestProcessProposal)(*abci.ResponseProcessProposal,error){
 for _,tx:=range r.Txs{if !valid(string(tx)){return &abci.ResponseProcessProposal{Status:abci.ResponseProcessProposal_REJECT},nil}}
 return &abci.ResponseProcessProposal{Status:abci.ResponseProcessProposal_ACCEPT},nil
}
func (a *App) FinalizeBlock(_ context.Context,r *abci.RequestFinalizeBlock)(*abci.ResponseFinalizeBlock,error){
 a.mu.Lock();defer a.mu.Unlock();s,c,e:=a.current();if e!=nil{return nil,e}
 if r.Height!=s.height+1{return nil,fmt.Errorf("unexpected height")}
 if a.pending!=""{return nil,fmt.Errorf("already pending")}
 s.prior=hex.EncodeToString(s.hash());s.height=r.Height;results:=make([]*abci.ExecTxResult,len(r.Txs))
 for i,tx:=range r.Txs{if !valid(string(tx)){return nil,fmt.Errorf("invalid tx")};s.value=string(tx);results[i]=&abci.ExecTxResult{Code:abci.CodeTypeOK}}
 line:="-";if len(r.Txs)>0{line=string(bytes.Join(r.Txs,[]byte(",")))}
 s.events=line
 p,e:=build(a.repo,c,s);if e!=nil{return nil,e}
 a.pending=p;a.expected=c
 return &abci.ResponseFinalizeBlock{TxResults:results,AppHash:s.hash()},nil
}
func (a *App) Commit(_ context.Context,_ *abci.RequestCommit)(*abci.ResponseCommit,error){
 a.mu.Lock();defer a.mu.Unlock();if a.pending==""{return nil,fmt.Errorf("no pending block")}
 if _,e:=git(a.repo,nil,"update-ref",ref,a.pending,a.expected);e!=nil{return nil,e}
 a.pending="";a.expected="";return &abci.ResponseCommit{},nil
}

func (a *App) InitChain(_ context.Context,_ *abci.RequestInitChain)(*abci.ResponseInitChain,error){
 a.mu.Lock();defer a.mu.Unlock();s,_,e:=a.current();if e!=nil{return nil,e}
 return &abci.ResponseInitChain{AppHash:s.hash()},nil
}
func verify(genesis,receipt,statefile string)error{
 gen,e:=ctypes.GenesisDocFromFile(genesis);if e!=nil{return e}
 vals:=make([]*ctypes.Validator,len(gen.Validators));for i,v:=range gen.Validators{vals[i]=ctypes.NewValidator(v.PubKey,v.Power)}
 set:=ctypes.NewValidatorSet(vals)
 raw,e:=os.ReadFile(receipt);if e!=nil{return e}
 var answer struct{Result rpctypes.ResultCommit `json:"result"`}
 if e=cmtjson.Unmarshal(raw,&answer);e!=nil{return e};r:=answer.Result
 if !r.CanonicalCommit{return fmt.Errorf("not canonical commit")}
 if e=r.SignedHeader.ValidateBasic(gen.ChainID);e!=nil{return e}
 if !bytes.Equal(r.Header.ValidatorsHash,set.Hash()){return fmt.Errorf("trusted validator set mismatch")}
 if e=set.VerifyCommit(gen.ChainID,r.Commit.BlockID,r.Header.Height,r.Commit);e!=nil{return e}
 raw,e=os.ReadFile(statefile);if e!=nil{return e};s,e:=parse(raw);if e!=nil{return e}
 if s.height+1!=r.Header.Height||!bytes.Equal(s.hash(),r.Header.AppHash){return fmt.Errorf("poststate binding")}
 fmt.Printf("verified header=%d state=%d digest=%s\n",r.Header.Height,s.height,hex.EncodeToString(s.hash()))
 return nil
}
func run()error{
 if len(os.Args)<2{return fmt.Errorf("serve REPO FORMAT ADDRESS or verify GENESIS RECEIPT STATE")}
 switch os.Args[1]{
 case "scale":
  current:=state{0,"initial","-","genesis"}
  total,full,history:=0,0,0
  for i:=1;i<=100000;i++{
   current=state{int64(i),"widget","widget",hex.EncodeToString(current.hash())}
   b:=current.bytes();t,e:=parse(b);if e!=nil||t!=current{return fmt.Errorf("roundtrip")}
   total+=len(b);history+=len("widget\n");full+=len(fmt.Sprintf("%d\nwidget\nprofile-v2-epoch-1\n",i))+history
   if i==1000||i==10000||i==100000{fmt.Printf("SCALE events=%d v2Logical=%d v3Logical=%d root=%x\n",i,full,total,current.hash())}
  };return nil
 case "lineage":
  if len(os.Args)!=5{return fmt.Errorf("lineage args")}
  repo,tip:=os.Args[2],os.Args[3]
  expected,e:=os.ReadFile(os.Args[4]);if e!=nil{return e}
  final,e:=parse(expected);if e!=nil{return e}
  ids,e:=git(repo,nil,"rev-list","--reverse",tip);if e!=nil{return e}
  list:=strings.Fields(string(ids));if int64(len(list))!=final.height+1{return fmt.Errorf("depth")}
  prev:="genesis";value:="initial"
  for i,c:=range list{
   obj,e:=git(repo,nil,"cat-file","commit",c);if e!=nil{return e}
   parents:=[]string{};for _,line:=range strings.Split(strings.SplitN(string(obj),"\n\n",2)[0],"\n"){if strings.HasPrefix(line,"parent "){parents=append(parents,line[7:])}}
   if (i==0&&len(parents)!=0)||(i>0&&(len(parents)!=1||parents[0]!=list[i-1])){return fmt.Errorf("parent")}
   b,e:=git(repo,nil,"cat-file","blob",c+":state.txt");if e!=nil{return e}
   t,e:=parse(b);if e!=nil{return e}
   if t.height!=int64(i)||t.prior!=prev||(t.events=="-"&&t.value!=value){return fmt.Errorf("history mismatch")}
   prev=hex.EncodeToString(t.hash());value=t.value
   if i==len(list)-1&&!bytes.Equal(b,expected){return fmt.Errorf("tip binding")}
  }
  fmt.Println("PASS verified ordered history and replay");return nil
 case "verify": if len(os.Args)!=5{return fmt.Errorf("verify args")};return verify(os.Args[2],os.Args[3],os.Args[4])
 case "serve":
  if len(os.Args)!=5{return fmt.Errorf("serve args")}
  a,e:=openRepo(os.Args[2],os.Args[3]);if e!=nil{return e}
  svc,e:=abcisrv.NewServer(os.Args[4],"socket",a);if e!=nil{return e};svc.SetLogger(cmtlog.NewNopLogger())
  if e=svc.Start();e!=nil{return e};ctx,stop:=signal.NotifyContext(context.Background(),os.Interrupt,syscall.SIGTERM);defer stop();<-ctx.Done();return svc.Stop()
 default:return fmt.Errorf("unknown command")
 }
}
func main(){if e:=run();e!=nil{stdlog.Fatal(e)}}
