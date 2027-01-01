import {generateKeyPairSync,sign,verify,createHash,createPublicKey} from "node:crypto";
import {readFileSync as read, writeFileSync as write} from "node:fs";
import assert from "node:assert/strict";
const encode=x=>Buffer.from(JSON.stringify(x));
const id=x=>createHash("sha256").update("release-v1\0").update(x).digest("hex").replace(/./g,c=>String.fromCharCode(97+parseInt(c,16)));
const message=p=>Buffer.concat([Buffer.from("product-v1\0"),encode(p)]);
if(process.argv[2]==="issue"){
 const {publicKey,privateKey}=generateKeyPairSync("ed25519");
 write("public.der",publicKey.export({format:"der",type:"spki"}));
 let previous=null;
 for(let revision=1;revision<=2;revision++){
  const p={model:"urn:example:gear",serial:"urn:example:unit:42",revision,previous,condition:revision===1?"assembled":"inspected"};
  const emit=(name,x,sk=privateKey)=>write(name,encode({product:x,signature:sign(null,message(x),sk).toString("base64")}));
  if(revision===1){
   emit("foreign.json",p,generateKeyPairSync("ed25519").privateKey);
   emit("identity.json",{...p,serial:"urn:example:unit:43"});
   emit("condition.json",{...p,condition:"inspected"});
  }else{
   emit("wrongparent.json",{...p,previous:"a".repeat(64)});
   emit("skip.json",{...p,revision:3});
   emit("regress.json",{...p,condition:"assembled"});
  }
  const r=encode({product:p,signature:sign(null,message(p),privateKey).toString("base64")});
  write("r"+revision+".json",r);previous=id(r);write("id"+revision,previous);
 }
 write("policy.json",encode({publisher:read("public.der").subarray(-32).toString("hex"),first:read("id1","utf8")}));
 write("duplicate.json",read("r1.json","utf8").replace('{"product":','{"product":null,"product":'));
 write("modified.json",read("r1.json","utf8").replace("assembled","inspected"));
}else{
 const key=createPublicKey({key:read("public.der"),format:"der",type:"spki"});
 const readRelease=b=>{
  const {product:p,signature}=JSON.parse(b);
  const {model,serial,revision,previous,condition}=p;
  assert.deepEqual(b,encode({product:{model,serial,revision,previous,condition},signature}));
  assert.equal(model,"urn:example:gear");assert.equal(serial,"urn:example:unit:42");
  assert(verify(null,message(p),key,Buffer.from(signature,"base64")));
  return p;
 };
 const first=read("r1.json"),last=read("r2.json"),one=readRelease(first),two=readRelease(last);
 assert.equal(one.revision,1);assert.equal(one.previous,null);assert.equal(two.revision,2);assert.equal(two.previous,id(first));
 assert.equal(one.condition,"assembled");assert.equal(two.condition,"inspected");
 const txs=read("events","utf8").trim().split("\n").filter(x=>x!=="-");
 assert.deepEqual(txs,[id(first),id(last)]);
 const accept=b=>{readRelease(b);assert.equal(id(b),txs.at(-1))};
 accept(last);assert.throws(()=>accept(first));
 assert.throws(()=>accept(Buffer.from(last.toString().replace("inspected","assembled"))));
 assert.throws(()=>accept(Buffer.from(last.toString().replace('{"product":','{"product":null,"product":'))));
 console.log("PASS certified ordered releases, stable model and serial, revision predecessor, older valid release rejected, altered status and duplicate field refused");
}
