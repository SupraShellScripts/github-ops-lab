package main
import("testing";"context";"os";"path/filepath";"bytes"; abci "github.com/cometbft/cometbft/abci/types")
func TestPrecondition(t *testing.T){
 ctx:=context.Background()
 file:=func(n string)[]byte{b,e:=os.ReadFile(filepath.Join(os.Getenv("FIX"),n+".json"));if e!=nil{t.Fatal(e)};return b}
 a,e:=openRepo(filepath.Join(t.TempDir(),"state"),"sha256");if e!=nil{t.Fatal(e)}
 a.policy,e=policy(file("policy"));if e!=nil{t.Fatal(e)}
 if _,e=a.InitChain(ctx,&abci.RequestInitChain{AppStateBytes:[]byte("{}")});e==nil{t.Fatal("unbound genesis")}
 if _,e=a.InitChain(ctx,&abci.RequestInitChain{AppStateBytes:file("policy")});e!=nil{t.Fatal(e)}
 first,second:=file("r1"),file("r2")
 for _,names:=range [][]string{{"r2"},{"r1","r1"},{"r1","r2","r2"},{"r1","skip"},{"r1","regress"},{"r1","wrongparent"},{"foreign"},{"identity"},{"modified"},{"duplicate"},{"condition"}}{
  var txs [][]byte;for _,n:=range names{txs=append(txs,file(n))}
  p,e:=a.ProcessProposal(ctx,&abci.RequestProcessProposal{Txs:txs})
  if e!=nil||p.Status!=abci.ResponseProcessProposal_REJECT{t.Fatal(names)}
  if _,e=a.FinalizeBlock(ctx,&abci.RequestFinalizeBlock{Height:1,Txs:txs});e==nil||a.pending!=""{t.Fatal("pending",names)}
  st,_,e:=a.current();if e!=nil||st.height!=0{t.Fatal("mutated")}
 }
 mixed:=[][]byte{second,first,file("wrongparent"),second,first}
 p,e:=a.PrepareProposal(ctx,&abci.RequestPrepareProposal{Txs:mixed,MaxTxBytes:2048});if e!=nil||len(p.Txs)!=2||!bytes.Equal(p.Txs[0],first)||!bytes.Equal(p.Txs[1],second){t.Fatal("order")}
 q,e:=a.ProcessProposal(ctx,&abci.RequestProcessProposal{Txs:p.Txs});if e!=nil||q.Status!=abci.ResponseProcessProposal_ACCEPT{t.Fatal("admission")}
 if _,e=a.FinalizeBlock(ctx,&abci.RequestFinalizeBlock{Height:1,Txs:p.Txs});e!=nil{t.Fatal(e)}
 if _,e=a.Commit(ctx,&abci.RequestCommit{});e!=nil{t.Fatal(e)}
 if res,e:=a.CheckTx(ctx,&abci.RequestCheckTx{Tx:second});e!=nil||res.Code==0{t.Fatal("replay")}
 t.Log("PASS 11 invalid proposals and forced finalizations unchanged, genesis mismatch, ordered pair committed, replay refused")
}