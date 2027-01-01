package gitfixture

import (
 "bytes"
 "context"
 "crypto/sha256"
 "fmt"
 "os"
 "os/exec"
 "path/filepath"
 "strconv"
 "strings"
 "sync"
 "testing"

 abci "github.com/cometbft/cometbft/abci/types"
)

// A public synthetic fixture: one text value on a native Git ref.
// This is an application-method test, not a production ledger or consensus implementation.
const ref = "refs/heads/state"
type state struct {height int64; value string}
func (s state) bytes() []byte {return []byte(fmt.Sprintf("%d\n%s\n",s.height,s.value))}
func (s state) hash() []byte {x:=sha256.Sum256(s.bytes());return x[:]}
func valid(s string) bool {
 if len(s)<1 || len(s)>64 {return false}; for _,c:=range []byte(s){if c<'a'||c>'z'{return false}};return true
}
func parse(b []byte)(state,error){
 a:=strings.Split(string(b),"\n");if len(a)!=3||a[2]!=""||!valid(a[1]){return state{},fmt.Errorf("state encoding")}
 h,e:=strconv.ParseInt(a[0],10,64);if e!=nil||h<0{return state{},fmt.Errorf("state height")}
 s:=state{h,a[1]};if !bytes.Equal(s.bytes(),b){return state{},fmt.Errorf("state canonical")};return s,nil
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
func initRepo(t *testing.T,fmtName string)*App{
 t.Helper();r:=filepath.Join(t.TempDir(),"state.git")
 if out,e:=exec.Command("git","init","-q","--bare","--object-format="+fmtName,r).CombinedOutput();e!=nil{t.Fatalf("init %v %s",e,out)}
 c,e:=build(r,"",state{0,"initial"});if e!=nil{t.Fatal(e)}
 if _,e=git(r,nil,"update-ref",ref,c,"");e!=nil{t.Fatal(e)}
 if _,e=git(r,nil,"symbolic-ref","HEAD",ref);e!=nil{t.Fatal(e)}
 return &App{repo:r}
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
 s.height=r.Height;results:=make([]*abci.ExecTxResult,len(r.Txs))
 for i,tx:=range r.Txs{if !valid(string(tx)){return nil,fmt.Errorf("invalid tx")};s.value=string(tx);results[i]=&abci.ExecTxResult{Code:abci.CodeTypeOK}}
 p,e:=build(a.repo,c,s);if e!=nil{return nil,e}
 a.pending=p;a.expected=c
 return &abci.ResponseFinalizeBlock{TxResults:results,AppHash:s.hash()},nil
}
func (a *App) Commit(_ context.Context,_ *abci.RequestCommit)(*abci.ResponseCommit,error){
 a.mu.Lock();defer a.mu.Unlock();if a.pending==""{return nil,fmt.Errorf("no pending block")}
 if _,e:=git(a.repo,nil,"update-ref",ref,a.pending,a.expected);e!=nil{return nil,e}
 a.pending="";a.expected="";return &abci.ResponseCommit{},nil
}

func TestNativeGitStateBoundary(t *testing.T){
 ctx:=context.Background();var logical []byte
 for _,format:=range []string{"sha1","sha256"}{t.Run(format,func(t *testing.T){
  a,b:=initRepo(t,format),initRepo(t,format)
  for _,x:=range []*App{a,b}{
   bad,e:=x.CheckTx(ctx,&abci.RequestCheckTx{Tx:[]byte("../bad")});if e!=nil||bad.Code==0{t.Fatal("invalid CheckTx")}
   p,e:=x.ProcessProposal(ctx,&abci.RequestProcessProposal{Txs:[][]byte{[]byte("../bad")}});if e!=nil||p.Status!=abci.ResponseProcessProposal_REJECT{t.Fatal("invalid proposal")}
   if _,e=x.FinalizeBlock(ctx,&abci.RequestFinalizeBlock{Height:2});e==nil{t.Fatal("unexpected height accepted")}
  }
  req:=&abci.RequestFinalizeBlock{Height:1,Txs:[][]byte{[]byte("widget")}}
  ra,e:=a.FinalizeBlock(ctx,req);if e!=nil{t.Fatal(e)}
  rb,e:=b.FinalizeBlock(ctx,req);if e!=nil{t.Fatal(e)}
  if !bytes.Equal(ra.AppHash,rb.AppHash){t.Fatal("logical mismatch")}
  if a.pending!=b.pending{t.Fatal("physical mismatch within format")}
  old,e:=a.Info(ctx,&abci.RequestInfo{});if e!=nil||old.LastBlockHeight!=0{t.Fatal("finalize changed accepted ref")}
  // Recover before commit: a new process sees only the accepted ref, not pending objects.
  cold:=&App{repo:a.repo};old,e=cold.Info(ctx,&abci.RequestInfo{});if e!=nil||old.LastBlockHeight!=0{t.Fatal("uncommitted visible")}
  for _,x:=range []*App{a,b}{if _,e=x.Commit(ctx,&abci.RequestCommit{});e!=nil{t.Fatal(e)}}
  q,e:=(&App{repo:a.repo}).Query(ctx,&abci.RequestQuery{});if e!=nil||q.Height!=1||string(q.Value)!="widget"{t.Fatal("restart readback")}
  if _,e=git(a.repo,nil,"gc","--prune=now");e!=nil{t.Fatal(e)}
  dest:=filepath.Join(t.TempDir(),"cold.git")
  if out,e:=exec.Command("git","clone","-q","--bare","--no-local",a.repo,dest).CombinedOutput();e!=nil{t.Fatalf("clone %v %s",e,out)}
  ci,e:=(&App{repo:dest}).Info(ctx,&abci.RequestInfo{});if e!=nil||ci.LastBlockHeight!=1||!bytes.Equal(ci.LastBlockAppHash,ra.AppHash){t.Fatal("clone state")}
  // Competing local application instances cannot both accept a stale expected parent.
  stale:=&App{repo:a.repo}
  if _,e=a.FinalizeBlock(ctx,&abci.RequestFinalizeBlock{Height:2,Txs:[][]byte{[]byte("first")}});e!=nil{t.Fatal(e)}
  if _,e=stale.FinalizeBlock(ctx,&abci.RequestFinalizeBlock{Height:2,Txs:[][]byte{[]byte("second")}});e!=nil{t.Fatal(e)}
  if _,e=a.Commit(ctx,&abci.RequestCommit{});e!=nil{t.Fatal(e)}
  if _,e=stale.Commit(ctx,&abci.RequestCommit{});e==nil{t.Fatal("stale commit accepted")}
  q,e=a.Query(ctx,&abci.RequestQuery{});if e!=nil||string(q.Value)!="first"{t.Fatal("winner lost")}
  if logical==nil{logical=ra.AppHash}else if !bytes.Equal(logical,ra.AppHash){t.Fatal("cross format logical mismatch")}
  t.Logf("PASS %s deterministic app hash %x; staged versus accepted, GC clone, cold restart and stale CAS",format,ra.AppHash)
 })}
}
