#!/usr/bin/env bash
# Standalone stock Git object/ref interoperability fixture.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_AUTHOR_DATE=2020-01-01T00:00:00Z GIT_COMMITTER_DATE=2020-01-01T00:00:00Z
fmt=${1:-sha1}
git --version
git init -q --bare --object-format="$fmt" "$root/origin.git"
g(){ git --git-dir="$root/origin.git" "$@"; }
b=$(printf 'widget revision 1\n' | g hash-object -w --stdin)
t=$(printf '100644 blob %s\tproduct.txt\n' "$b" | g mktree)
a=$(g commit-tree "$t" -m 'initial')
g update-ref refs/heads/main "$a" ""
g symbolic-ref HEAD refs/heads/main
b2=$(printf 'widget revision 2\n' | g hash-object -w --stdin)
t2=$(printf '100644 blob %s\tproduct.txt\n' "$b2" | g mktree)
c=$(g commit-tree "$t2" -p "$a" -m 'candidate')
d=$(g commit-tree "$t" -p "$a" -m 'other candidate')
g update-ref refs/heads/main "$c" "$a"
if g update-ref refs/heads/main "$d" "$a" 2>"$root/stale.err"; then exit 1; fi
test "$(g rev-parse refs/heads/main)" = "$c"
echo "PASS $fmt expected-parent update and stale refusal"
g update-ref refs/heads/alternative "$d" ""
g fsck --strict --full
echo "PASS $fmt branching, object verification"
# Ordinary branch, actual Git tree entries, no dependencies outside Git.
rec=$(printf 'commit %s\n' "$c" | g hash-object -w --stdin)
rt=$(printf '100644 blob %s\tproduct.txt\n100644 blob %s\treceipt.txt\n' "$b2" "$rec" | g mktree)
e=$(g commit-tree "$rt" -p "$c" -m 'record')
g update-ref refs/heads/main "$e" "$c"
g gc --prune=now
git clone -q --no-local "$root/origin.git" "$root/clone"
git -C "$root/clone" fsck --strict --full
test "$(git -C "$root/clone" rev-parse HEAD)" = "$e"
test "$(git -C "$root/clone" show HEAD:receipt.txt)" = "commit $c"
g bundle create "$root/portable.bundle" --all >/dev/null
git clone -q -b main "$root/portable.bundle" "$root/bundle"
git -C "$root/bundle" fsck --strict --full
test "$(git -C "$root/bundle" rev-parse HEAD)" = "$e"
test "$(git -C "$root/bundle" show HEAD:product.txt)" = "widget revision 2"
echo "PASS $fmt reachable record survives GC, clone, bundle"
# An ordinary Git ref can be rewound; independent pinned comparison detects it.
g update-ref refs/heads/main "$a" "$e"
g fsck --strict --full
test "$(g rev-parse refs/heads/main)" != "$e"
echo "PASS $fmt independent pin detects rewind; fsck remains object-integrity check"
