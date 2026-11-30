#!/bin/sh
# scripts/downstream_rv_check.sh -- the downstreams in test/downstream/RV still
# compile for RISC-V against the compiler in this tree.
#
# WHY. downstream_check emits C and downstream_cc_check compiles C and LLVM IR,
# so a RISC-V backend change that refuses what the other backends accept was
# invisible to every downstream gate. mere-ruby is built for RV64 (and run on
# memu, the CPU written in Mere) -- and it stopped compiling there when it
# first wrote `(map_get hooks 0) ()`, which the RV backend refused while C,
# LLVM and Wasm lowered it. Nothing built it for RISC-V, so the first to know
# was a person, two weeks later (v0.1.733).
#
# The check is `mere <flag> --ram <MB> <entry>` in the directory the row's
# prepare command prints (or the checkout itself): emission only, as
# downstream_check's is. A required checkout that is absent is a failure, not a
# skip: this is a gate about one repository.
#
# --poison runs the failure classes first: a refused program, a prepare command
# that fails, a missing checkout. Each must fail, for its own reason.
#
# Usage:
#   MERE_DOWNSTREAM=<dir of checkouts> sh scripts/downstream_rv_check.sh [--poison]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MERE="${MERE:-$ROOT/_build/default/bin/mere.exe}"
REPOS="$ROOT/test/downstream/REPOS"
TABLE="${DOWNSTREAM_RV_TABLE:-$ROOT/test/downstream/RV}"
BOUND="${DOWNSTREAM_RV_TIMEOUT:-900}"
DIR="${MERE_DOWNSTREAM:-}"
[ -x "$MERE" ] || { echo "downstream_rv: $MERE not found -- run 'dune build'" >&2; exit 2; }
[ -f "$TABLE" ] || { echo "FAIL downstream_rv: $TABLE not found"; exit 1; }
if [ -z "$DIR" ]; then
  echo "downstream_rv: SKIP (set MERE_DOWNSTREAM=<dir of checkouts>)"
  exit 3
fi

# row <repo> <flag> <ram> <prepare...>: 0 ok, 1 failed (and says why)
row() {
  repo=$1 flag=$2 ram=$3; shift 3
  entry=$(awk -v r="$repo" '$1 == r { print $2; exit }' "$REPOS")
  [ -n "$entry" ] || { echo "FAIL downstream_rv[$repo]: not a row of test/downstream/REPOS"; return 1; }
  [ -d "$DIR/$repo" ] || { echo "FAIL downstream_rv[$repo]: required checkout missing"; return 1; }
  err=$(mktemp)
  tree="$DIR/$repo"
  if [ "$1" != "-" ]; then
    tree=$(cd "$DIR/$repo" && "$@" 2>"$err") && [ -n "$tree" ] && [ -d "$tree" ] || {
      echo "FAIL downstream_rv[$repo]: the prepare command failed: $*"
      sed -n '1,3p' "$err" | sed 's/^/        /'; rm -f "$err"; return 1; }
  fi
  t0=$(date +%s)
  ( cd "$tree" && sh "$ROOT/scripts/bounded.sh" "$BOUND" "$MERE" "$flag" --ram "$ram" "$entry" > /dev/null 2>"$err" )
  rc=$?
  secs=$(( $(date +%s) - t0 ))
  # the prepared copy is the prepare command's temporary directory; nothing
  # else is removed
  if [ "$tree" != "$DIR/$repo" ]; then
    case "$tree" in "${TMPDIR:-/tmp}"*|/tmp/*) rm -rf "$tree" ;; esac
  fi
  if [ "$rc" = 0 ]; then
    echo "  ok    $repo $flag --ram $ram ($entry) ${secs}s"; rm -f "$err"; return 0
  elif [ "$rc" = 201 ]; then
    echo "FAIL downstream_rv[$repo]: $flag outlived ${BOUND}s (a timeout, not a refusal -- raise DOWNSTREAM_RV_TIMEOUT or make the compiler faster)"
  else
    echo "FAIL downstream_rv[$repo]: $entry no longer compiles with $flag (${secs}s)"
    sed -n '1,4p' "$err" | sed 's/^/        /'
  fi
  rm -f "$err"; return 1
}

if [ "${1:-}" = "--poison" ]; then
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  pf=0
  mkdir -p "$T/dl/mere-ruby"
  # a builtin RISC-V really does not have, so the refusal is the backend's own
  printf 'let _ = tty_raw ();\nprint_int 1\n' > "$T/dl/mere-ruby/main.mere"
  # The checkout directory is an argument, not `DIR=... expect`: an assignment
  # in front of a shell function outlives the call in some shells, and the real
  # rows below would then read the poison's directory.
  expect() {  # expect <dir> <label> <wanted text> <repo> <flag> <ram> <prepare...>
    pdir=$1 label=$2 want=$3; shift 3
    out=$(DIR="$pdir"; row "$@" 2>&1)
    if [ $? -eq 0 ]; then echo "  FAIL  POISON NOT CAUGHT ($label)"; pf=1
    elif printf '%s' "$out" | grep -qF "$want"; then echo "  ok    POISON ($label)"
    else echo "  FAIL  POISON CAUGHT FOR THE WRONG REASON ($label)"; printf '%s\n' "$out" | sed 's/^/        /'; pf=1; fi
  }
  expect "$T/dl" "a refused program" "no longer compiles with -rv64" mere-ruby -rv64 32 -
  expect "$T/dl" "a prepare command that fails" "the prepare command failed" mere-ruby -rv64 32 sh -c 'exit 1'
  expect "$T/absent" "a missing checkout" "required checkout missing" mere-ruby -rv64 32 -
  [ "$pf" = 0 ] || exit 1
  echo "downstream_rv --poison: ok (a refusal, a failed prepare and a missing checkout each fail for their own reason)"
fi

fails=0; ran=0
while read -r repo flag ram prep; do
  case "$repo" in ''|\#*) continue ;; esac
  ran=$((ran + 1))
  # shellcheck disable=SC2086 -- the prepare command is words
  row "$repo" "$flag" "$ram" $prep || fails=$((fails + 1))
done < "$TABLE"
[ "$ran" -gt 0 ] || { echo "FAIL downstream_rv: $TABLE has no rows -- a gate that checks nothing does not pass"; exit 1; }
if [ "$fails" -gt 0 ]; then echo "downstream_rv: $fails of $ran failed"; exit 1; fi
echo "downstream_rv: $ran checked"
