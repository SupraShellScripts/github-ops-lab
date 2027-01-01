#!/usr/bin/env bash
# Generic public artifact signature interoperability fixture; never use its test key in production.
set -euo pipefail
export LC_ALL=C.UTF-8
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
cd "$root"
go version
rustc --version
cargo --version
cat > main.go <<'EOF'
package main
import (
 "bytes"
 "crypto/ed25519"
 "crypto/sha256"
 "encoding/binary"
 "fmt"
)
func main(){
 var payload bytes.Buffer
 for _,s:=range []string{"artifact-signature-example/v1","Widget","Größe","ชิ้นส่วน"}{
  binary.Write(&payload,binary.BigEndian,uint32(len([]byte(s))))
  payload.WriteString(s)
 }
 seed:=bytes.Repeat([]byte{0x11},ed25519.SeedSize)
 priv:=ed25519.NewKeyFromSeed(seed)
 pub:=priv.Public().(ed25519.PublicKey)
 b:=payload.Bytes()
 dig:=sha256.Sum256(b)
 sig:=ed25519.Sign(priv,b)
 if !ed25519.Verify(pub,b,sig){panic("positive verify")}
 altered:=append([]byte(nil),b...); altered[0]^=1
 if ed25519.Verify(pub,altered,sig){panic("altered verify")}
 fmt.Printf("payload=%x\ndigest=%x\npublic=%x\nsignature=%x\n",b,dig,pub,sig)
}
EOF
GOTOOLCHAIN=local GO111MODULE=off GOPROXY=off GOSUMDB=off go run main.go > go.out
mkdir src
cat > Cargo.toml <<'EOF'
[package]
name = "public-signature-example"
version = "0.1.0"
edition = "2021"
[dependencies]
ed25519-dalek = "=2.2.0"
sha2 = "=0.10.9"
EOF
cat > src/main.rs <<'EOF'
use ed25519_dalek::{SigningKey, Signer, Verifier};
use sha2::{Digest,Sha256};
fn hex<T:AsRef<[u8]>>(x:T)->String { x.as_ref().iter().map(|b|format!("{:02x}",b)).collect() }
fn main(){
 let mut p:Vec<u8>=Vec::new();
 for s in ["artifact-signature-example/v1","Widget","Größe","ชิ้นส่วน"] {
  let b=s.as_bytes();p.extend_from_slice(&(b.len() as u32).to_be_bytes());p.extend_from_slice(b);
 }
 let key=SigningKey::from_bytes(&[0x11;32]);let pubkey=key.verifying_key();
 let sig=key.sign(&p);
 assert!(pubkey.verify(&p,&sig).is_ok());
 let mut altered=p.clone();altered[0]^=1;assert!(pubkey.verify(&altered,&sig).is_err());
 println!("payload={}\ndigest={}\npublic={}\nsignature={}",hex(&p),hex(Sha256::digest(&p)),hex(pubkey.as_bytes()),hex(sig.to_bytes()));
}
EOF
cargo generate-lockfile
sha256sum Cargo.lock
cargo tree --locked
cargo run --locked --quiet > rust.out
diff -u go.out rust.out
cat go.out
echo 'PASS exact cross-language encoding, SHA256, Ed25519 public key and signature; both reject altered bytes'
