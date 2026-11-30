#!/bin/sh
# scripts/rv_exec_check.sh — run hosted -rv programs and check what they print.
#
# scripts/parity.sh compares four backends by output; RV32I is not one of them,
# because running its output needs a machine. So everything about that backend
# that is a matter of RUNTIME behaviour rather than emitted instructions had no
# gate at all: `scripts/qemu_virt.sh` covers the bare-metal side, and this covers
# the hosted side.
#
# What that gap cost: a `try_or` whose thunk failed restored sp and fp and not the
# callee-saved registers, so the catching function's own named bindings came back
# holding whatever the failed callee had put there. Five lines of Mere show it. The
# suite had a try_or test whose thunk had no bindings of its own, so there was
# nothing to overwrite and all four backends agreed.
#
# Each program is run on the interpreter and on RV32I, and the two outputs must be
# identical -- so the expected values are not written down anywhere here.
#
# Needs a 32-bit machine: MEMU=<memu checkout>. Without it the programs are still
# COMPILED for RV32I, and this says the running half did not happen.
#
# Usage:
#   sh scripts/rv_exec_check.sh
#   MEMU=/path/to/memu sh scripts/rv_exec_check.sh
set -u
MODE="${1:---all}"
case "$MODE:$#" in
  --all:0|--all:1|--corpus32:1|--corpus64:1|--contracts:1) ;;
  *) echo "usage: rv_exec_check.sh [--all | --corpus32 | --corpus64 | --contracts]" >&2; exit 2 ;;
esac
echo "rv_exec: mode $MODE"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MERE="${MERE:-$ROOT/_build/default/bin/mere.exe}"
CC="${CC:-cc}"
[ -x "$MERE" ] || { echo "rv_exec_check: $MERE not found — run 'dune build'" >&2; exit 1; }
if [ "$MODE" != --all ]; then
  for width in 32 64; do
    [ "$MODE" = --corpus32 ] && [ "$width" = 64 ] && continue
    [ "$MODE" = --corpus64 ] && [ "$width" = 32 ] && continue
    [ -n "${MEMU:-}" ] && [ -f "$MEMU/riscv-runc/rv${width}i_run.mere" ] || {
      echo "rv_exec: RV$width runner required" >&2; exit 2;
    }
  done
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
rc=0; pass=0; fail=0

# The whole parity corpus, not a hand-picked five. That suite exists because four
# backends should agree; RV32I is not one of the four, so nothing compared it
# against anything until now. Sweeping it found a `<` on a nullary variant
# answering from allocation order, a Map comparing non-string keys as strings, and
# a try_or that did not restore the catcher's registers.
#
# The reference is the C backend and not the interpreter: both are compiled
# programs, so neither is doing anything the other cannot.
#
# KNOWN DIFFERENCES, by name and reason. A program not in this list that differs
# fails the gate; a program IN it that stops differing also fails, so the list
# cannot quietly outlive its reasons.
# str_edges left BOTH lists in v0.1.406. Its 64-bit entry was the prelude's
# quadratic string building (fixed: StrBuf is a byte buffer, the splitter finds
# from an offset). Its 32-bit entry's stated reason -- big-integer lines -- had
# gone stale under it: the harness's own freshness check demanded the removal,
# which is exactly the job that check exists to do.
# graphql_stack_portable left BOTH lists in v0.1.408, and again not by my
# judgment: the run after monomorphization landed failed with "is in KNOWN_DIFF
# but now agrees -- remove it", at both widths. Its reason (polymorphic == is a
# word comparison here) was true when written and is not true now, which is the
# only thing this check is for.
# int_width_boundary joined in v0.1.532. It is the fixture that PINS where the
# interpreter's 63-bit int and the compiled backends' 64-bit one part company
# (Q-039), so on a 32-bit target it differs by construction: `bit_shl 1 60` is
# 1152921504606846976 on the C backend and 0 here. ⚠ It was added to the parity
# suite for a different question, turned this gate red, and nothing said so --
# rv_exec_check was in no workflow at all.
# bytes_file_roundtrip and raster joined in v0.1.653, when ByteBuf reached
# RISC-V and they compiled here at all: a checksum `acc * 31 % 1000000007` and
# an RGBA word `r << 24 | ...` pass 2^31, so on a 32-bit int they wrap, as
# int_width_boundary does. Both agree at 64 bits.
# of_json_composite joined in v0.1.654 (JSON on RISC-V): it decodes
# -9007199254740993, past a 32-bit int.
# float_bits and simd_f32x4 joined in v0.1.656 (float32 and the lanes on
# RISC-V): they print IEEE-754 halves and float32 patterns, and every one with
# the top bit set is past a 32-bit int (2147483648 is -2147483648 here). The
# conversions themselves were held to C on 7,517 doubles at both widths.
KNOWN_DIFF="float_edges region_growth int_width_boundary bytes_file_roundtrip raster of_json_composite float_bits simd_f32x4"
# float_edges/str_edges             64-bit values; this backend's int is 32 bits
#   (coll_edges and nul_in_str sat here too, on the strength of a 60-second
#    alarm that was really a measurement of how slow decimal printing is on an
#    emulated CPU -- with a longer alarm both agree, and the freshness check
#    below is what said so. The alarm is 480s for the same reason: a program
#    that was cut off mid-print reads as a difference, and the cut moves with
#    host load, which made the gate FLAKY at 60 and at 240.)
# region_growth                     wants more RAM (and more time) than the sweep gives it
#   (map_compact sat here until v0.1.614, when a Map got an arena to measure)

RVRUN=""
if [ "$MODE" != --corpus64 ] && [ -n "${MEMU:-}" ]; then
  [ -f "$MEMU/riscv-runc/rv32i_run.mere" ] || { echo "FAIL rv_exec: no rv32i_run.mere under MEMU=$MEMU"; exit 1; }
  "$MERE" -c "$MEMU/riscv-runc/rv32i_run.mere" > "$TMP/rvrun.c" 2>"$TMP/err" || {
    echo "FAIL rv_exec: the emulator did not compile"; head -5 "$TMP/err"; exit 1; }
  $CC -O2 -w -o "$TMP/rvrun" "$TMP/rvrun.c" || { echo "FAIL rv_exec: cc refused the emulator"; exit 1; }
  RVRUN="$TMP/rvrun"
fi
# Both machines are built here, before any block runs: the contracts below
# (host_services) use the 64-bit one too. It was built just before the 64-bit
# corpus sweep until v0.1.733.
RVRUN64=""
if [ "$MODE" != --corpus32 ] && [ -n "${MEMU:-}" ] && [ -f "$MEMU/riscv-runc/rv64i_run.mere" ]; then
  if "$MERE" -c "$MEMU/riscv-runc/rv64i_run.mere" > "$TMP/rvrun64.c" 2>"$TMP/err" \
     && $CC -O2 -w -o "$TMP/rvrun64" "$TMP/rvrun64.c" 2>"$TMP/err"; then
    RVRUN64="$TMP/rvrun64"
  else
    echo "rv_exec: the RV64 emulator did not build; the 64-bit column did not run"
  fi
fi

# EXPECTED REFUSALS, by name and reason, with the same freshness contract as
# KNOWN_DIFF: a corpus program the backend refuses at compile time that is NOT
# listed fails the gate, and one that IS listed and now compiles fails too.
# Until v0.1.733 a refusal was only counted and named, and the gate stayed
# green: a builtin applied to more or fewer arguments than its own arity was
# refused here for as long as no corpus program happened to write one, and a
# program that did would only have made the count one larger. A name is
# checked only when its C reference built, so an entry for a program a host
# skips before this point is not stale on that host.
#
# 32 bits: every entry is a literal past this backend's 32-bit int
# ("the literal 4294967295 does not fit"), which is the backend's contract.
EXPECTED_REFUSED32="bitwise bytebuf_edges float_minmax fma index_edges int64_arith int64_bitwise int64_float_conv int_helpers int_width mat4xvec4 prop_int prop_list prop_str prop_utf8 range_limits_wide refusals riscv_core str_index_from_wide vec_sort_stable"
# 64 bits: none.
EXPECTED_REFUSED64=""
listed() { n=$1; shift; for k in "$@"; do [ "$k" = "$n" ] && return 0; done; return 1; }

echoed=0; known=0; nocref=0; refused=0; refused_names=""
if [ "$MODE" = --all ] || [ "$MODE" = --corpus32 ]; then
for p in "$ROOT"/test/parity/*.mere; do
  name=$(basename "$p" .mere)
  if "$MERE" -c "$p" > "$TMP/ref.c" 2>/dev/null && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  # v0.1.501: no `grep -v '^()$'` here. It existed to drop the auto-printed
  # unit line, which Q-136 removed at the source in v0.1.494 -- and it would
  # also have dropped a `()` a program PRINTED, which is a difference this
  # gate is supposed to see. The flake it was documented against was grep's
  # binary-file heuristic on nul_in_str (whose output HAS a NUL) swallowing
  # lines nondeterministically; with no grep in the path there is no
  # heuristic to be caught by.
  ( ulimit -t 60; "$TMP/ref" ) > "$TMP/i.out" 2>&1
  else
    nocref=$((nocref+1)); continue   # not a C-backend program; nothing to compare against
  fi
  if "$MERE" -rv --ram 32 "$p" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    if listed "$name" $EXPECTED_REFUSED32; then
      printf '  FAIL  %s is in EXPECTED_REFUSED32 but -rv compiles it now — remove it\n' "$name"
      fail=$((fail+1)); rc=1
    fi
  else
    # Refused for a named reason. COUNTED and NAMED, not silently dropped:
    # this gate's "N passed" read as coverage of the corpus, and it was really
    # coverage of the roughly half of it this backend accepts (70 of 144 were
    # skipped here, invisibly, when this was a bare `continue`). A gate that
    # does not state its denominator claims the whole corpus every time it
    # goes green. v0.1.733: and a refusal not on the list is a failure.
    refused=$((refused+1)); refused_names="$refused_names $name"
    if ! listed "$name" $EXPECTED_REFUSED32; then
      printf '  FAIL  %s (-rv refused it, and it is not in EXPECTED_REFUSED32)\n' "$name"
      head -2 "$TMP/rverr" | sed 's/^/    /'
      fail=$((fail+1)); rc=1
    fi
    continue
  fi
  if [ -z "$RVRUN" ]; then pass=$((pass+1)); continue; fi
  ( cd "$TMP" && perl -e 'alarm 480; exec @ARGV' ./rvrun 32 2>&1 ) | grep -a -v '^rvrun: ' > "$TMP/r.out"
  # The reference prints the program's own final value -- unless that value is
  # unit, which since v0.1.494 prints nothing -- and an RV32I binary never
  # does, so an output that matches except for that last line is the ONE
  # accepted shape. Spelled out rather than filtered: the whole-file compare
  # below is tried FIRST, so a real difference in the last line is still a
  # difference, and after Q-136 most programs here match whole.
  sed '$d' "$TMP/i.out" > "$TMP/i.trim"
  expected_diff=no
  for k in $KNOWN_DIFF; do [ "$k" = "$name" ] && expected_diff=yes; done
  if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then agree=yes
  elif [ -s "$TMP/r.out" ] && diff -q "$TMP/i.trim" "$TMP/r.out" >/dev/null; then agree=yes; echoed=$((echoed+1))
  else agree=no; fi
  if [ "$agree" = yes ] && [ "$expected_diff" = yes ]; then
    printf '  FAIL  %s is in KNOWN_DIFF but now agrees — remove it from the list\n' "$name"
    fail=$((fail+1)); rc=1
  elif [ "$agree" = yes ]; then pass=$((pass+1))
  elif [ "$expected_diff" = yes ]; then known=$((known+1))
  else
    printf '  FAIL  %s (RV32I disagrees with the C backend)\n' "$name"
    # -a: these outputs can contain NUL, and without it diff says only "binary
    # files differ", which names nothing.
    diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
    fail=$((fail+1)); rc=1
  fi
done

fi

if [ "$MODE" = --all ] || [ "$MODE" = --contracts ]; then
# test/rv/ holds programs that cannot sit in the parity corpus because some
# OTHER backend refuses them. region_map_escape: Wasm refuses a map mutation
# inside a region at compile time (it rolls the whole block back); this backend
# keeps the heap instead, and the C reference agrees on what the program prints.
name=region_map_escape
if "$MERE" -c "$ROOT/test/rv/region_map_escape.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null \
   && "$MERE" -rv "$ROOT/test/rv/region_map_escape.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
  ( ulimit -t 60; "$TMP/ref" ) > "$TMP/i.out" 2>&1
  if [ -z "$RVRUN" ]; then pass=$((pass+1))
  else
    ( cd "$TMP" && perl -e 'alarm 60; exec @ARGV' ./rvrun 8 2>&1 ) | grep -a -v '^rvrun: ' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s (a region does not reclaim a live map cell)\n' "$name"; pass=$((pass+1))
    else
      printf '  FAIL  %s\n' "$name"; diff "$TMP/i.out" "$TMP/r.out" | head -6 | sed 's/^/    /'
      fail=$((fail+1)); rc=1
    fi
  fi
else
  printf '  FAIL  %s did not build\n' "$name"; head -2 "$TMP/rverr"; fail=$((fail+1)); rc=1
fi

# poly_eq_word was here: a pin whose EXPECTED OUTPUT was the wrong answer, so it
# would break the day the backend learned to specialize. It broke in v0.1.408
# and is gone. Its replacement is test/parity/poly_eq_mono.mere, which asserts
# the RIGHT answer -- so it is swept by the corpus loop above at both widths
# against the C backend, and by scripts/parity.sh on the other four, instead of
# needing a bespoke block here. A pin says "this is still wrong"; a test says
# "this is still right", and only the second one survives being fixed.

# host_services: time, random_int and now_ms have no other backend to diff
# against -- nondeterministic by contract -- so the program checks properties
# and this requires every line to say ok, and ALL of them to be there. It used
# to require only "no FAIL and at least one ok", which a run that aborts
# halfway (an unanswered extern, say) passes: the lines before the abort are
# ok and the abort's message does not say FAIL. v0.1.733: and at both widths;
# it ran at 32 bits only.
HOST_SERVICES_OK=9
name=host_services
for w in 32 64; do
  flag=-rv; runner="$RVRUN"; bin=./rvrun
  [ "$w" = 64 ] && { flag=-rv64; runner="$RVRUN64"; bin=./rvrun64; }
  if "$MERE" $flag "$ROOT/test/rv/host_services.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    if [ -z "$runner" ]; then pass=$((pass+1))
    else
      ( cd "$TMP" && perl -e 'alarm 60; exec @ARGV' $bin 8 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
      oks=$(grep -c '^ok' "$TMP/r.out")
      lines=$(wc -l < "$TMP/r.out" | tr -d ' ')
      if [ "$oks" != "$HOST_SERVICES_OK" ] || [ "$lines" != "$HOST_SERVICES_OK" ]; then
        printf '  FAIL  %s@%s (%s of %s properties hold, %s lines)\n' "$name" "$w" "$oks" "$HOST_SERVICES_OK" "$lines"
        grep -a -v '^ok' "$TMP/r.out" | head -6 | sed 's/^/    /'
        fail=$((fail+1)); rc=1
      else
        printf '  ok    %s@%s (%s properties hold)\n' "$name" "$w" "$oks"
        pass=$((pass+1))
      fi
    fi
  else
    printf '  FAIL  %s@%s did not build\n' "$name" "$w"; head -2 "$TMP/rverr"; fail=$((fail+1)); rc=1
  fi
done

# One case cannot be a differential: an `extern fn` that nothing implements has no
# behaviour on any other backend to compare against -- the interpreter refuses the
# program outright ("no interp mock implementation"). So its expectation is written
# out, and it is the only one here that is. What it pins is that the refusal is a
# `fail` and not an exit, which is what lets a program cope at all.
EXPECTED='pid=-1 other=99
still running'
name=extern_catchable
if "$MERE" -rv "$ROOT/test/rv/extern_catchable.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
  if [ -z "$RVRUN" ]; then
    printf '  ok    %s (built for RV32I; not run)\n' "$name"; pass=$((pass+1))
  else
    got=$( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' ./rvrun 8 2>&1 | grep -a -v '^rvrun: ' )
    if [ "$got" = "$EXPECTED" ]; then
      printf '  ok    %s (an unimplemented extern is catchable)\n' "$name"; pass=$((pass+1))
    else
      printf '  FAIL  %s\n    expected: %s\n    got:      %s\n' "$name" "$EXPECTED" "$got"
      fail=$((fail+1)); rc=1
    fi
  fi
else
  printf '  FAIL  %s (-rv refused it)\n' "$name"; head -3 "$TMP/rverr"; fail=$((fail+1)); rc=1
fi

fi

# --- the same corpus, at 64 bits ---------------------------------------------
# rvrun64 is the RV64IM core; the reference stays the C backend, whose int is
# also 64 bits -- so the width-related known-differences of the 32-bit column
# (float_edges, str_edges's big-integer lines, coll_edges) vanish here, and the
# list below is what remains. Same freshness contract in both directions.
# str_edges left this list in v0.1.406: its 64-bit difference was never the
# int width (that is the THIRTY-TWO-bit reason) -- it was the prelude's string
# builders and splitter being O(n^2) in total allocation, which walked a 200KB
# test's heap into the stack. StrBuf is a real byte buffer now and the
# splitter finds from an offset instead of copying the tail per piece.
KNOWN_DIFF64="region_growth"
# float_bits joined on an x86-64 host in v0.1.659, the version after RISC-V
# began to compile it (656): it prints the bits of `inf - inf`, and that NaN is
# the machine's. x86-64's default NaN has the sign bit set (0xfff80000 in the
# high half), arm64's and RISC-V's canonical NaN does not (0x7ff80000) -- so
# RV64 agrees with C on an arm64 host and not on CI's x86-64, and the freshness
# check would fail one of the two if the entry did not depend on the host. 656
# was gated on arm64 and went red in CI.
case "$(uname -m)" in x86_64|amd64) KNOWN_DIFF64="$KNOWN_DIFF64 float_bits" ;; esac
# region_growth            wants more RAM than the sweep gives it (no reclaim)
# str_edges                the prelude's string builders are concat-quadratic and
#                          strbuf is concat-backed: 200k chars = GBs of dead heap.
#                          The fix is a real byte-buffer strbuf, recorded work.
pass64=0; fail64=0; known64=0; refused64=0; refused64_names=""
if { [ "$MODE" = --all ] || [ "$MODE" = --corpus64 ]; } && [ -n "$RVRUN64" ]; then
  for p in "$ROOT"/test/parity/*.mere; do
    name=$(basename "$p" .mere)
    if "$MERE" -c "$p" > "$TMP/ref.c" 2>/dev/null && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
      # v0.1.501: no `grep -v '^()$'` here. It existed to drop the auto-printed
      # unit line, which Q-136 removed at the source -- and it would also have
      # dropped a `()` a program PRINTED, which is a difference this gate is
      # supposed to see.
      ( ulimit -t 60; "$TMP/ref" ) > "$TMP/i.out" 2>&1
    else continue; fi
    # counted and named, same as the 32-bit sweep: the denominator is the claim.
    # v0.1.733: and pinned, as at 32 bits. The list is empty: at 64 bits the
    # whole corpus compiles, so any refusal is a regression.
    if ! "$MERE" -rv64 --ram 32 "$p" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      refused64=$((refused64+1)); refused64_names="$refused64_names $name"
      if ! listed "$name" $EXPECTED_REFUSED64; then
        printf '  FAIL  %s@64 (-rv64 refused it, and it is not in EXPECTED_REFUSED64)\n' "$name"
        head -2 "$TMP/rverr" | sed 's/^/    /'
        fail64=$((fail64 + 1)); rc=1
      fi
      continue
    elif listed "$name" $EXPECTED_REFUSED64; then
      printf '  FAIL  %s@64 is in EXPECTED_REFUSED64 but -rv64 compiles it now — remove it\n' "$name"
      fail64=$((fail64 + 1)); rc=1
    fi
    ( cd "$TMP" && perl -e 'alarm 480; exec @ARGV' ./rvrun64 32 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    sed '$d' "$TMP/i.out" > "$TMP/i.trim"
    expected_diff=no
    for k in $KNOWN_DIFF64; do [ "$k" = "$name" ] && expected_diff=yes; done
    # v0.1.623: the trimmed comparison (C's final value dropped) only when the
    # RV run printed something -- an EMPTY run used to agree with any one-line
    # program, and region_growth trapping with no output passed for agreement
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null \
       || { [ -s "$TMP/r.out" ] && diff -q "$TMP/i.trim" "$TMP/r.out" >/dev/null; }
    then agree=yes; else agree=no; fi
    if [ "$agree" = yes ] && [ "$expected_diff" = yes ]; then
      printf '  FAIL  %s@64 is in KNOWN_DIFF64 but now agrees — remove it\n' "$name"
      fail64=$((fail64 + 1)); rc=1
    elif [ "$agree" = yes ]; then pass64=$((pass64 + 1))
    elif [ "$expected_diff" = yes ]; then known64=$((known64 + 1))
    else
      printf '  FAIL  %s@64 (RV64 disagrees with the C backend)\n' "$name"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -6 | sed 's/^/    /'
      fail64=$((fail64 + 1)); rc=1
    fi
  done
  echo "rv_exec: $pass64 passed, $fail64 failed, $known64 known-different at 64 bits (C backend vs RV64 on the Mere-written CPU)"
  echo "rv_exec: $refused64 of the corpus refused by -rv64 at compile time (not run here; a name not in EXPECTED_REFUSED64 failed above):"
  echo "$refused64_names" | tr ' ' '\n' | grep -v '^$' | sort | tr '\n' ' ' | sed 's/^/rv_exec:   /;s/ $//'
  echo ""
fi

# Split CI modes require their execution oracle; compile-only success is
# reserved for the developer's default --all mode.
case "$MODE" in
  --corpus32) [ -n "$RVRUN" ] || { echo "rv_exec: RV32 runner required" >&2; exit 2; } ;;
  --corpus64) [ -n "$RVRUN64" ] || { echo "rv_exec: RV64 runner required" >&2; exit 2; } ;;
  --contracts) [ -n "$RVRUN" ] && [ -n "$RVRUN64" ] || { echo "rv_exec: both runners required" >&2; exit 2; } ;;
esac

if [ "$MODE" = --all ] || [ "$MODE" = --contracts ]; then
# print_bytes and the machine a refusal names, at both widths. Written-out
# expectations, like extern_catchable: the interpreter has no RV32I/RV64I to
# name. The NUL is shown as `@` so the comparison is on text.
name=print_bytes_and_names
for w in 32 64; do
  if [ $w = 32 ]; then flag=-rv; run="$RVRUN"; tag=RV32I; else flag=-rv64; run="$RVRUN64"; tag=RV64I; fi
  [ -n "$run" ] || continue
  exp="a@b
$tag:
$tag:"
  if "$MERE" $flag --ram 16 "$ROOT/test/rv/print_bytes_and_names.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    got=$( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$run" 16 2>&1 | grep -a -v '^rvrun' | tr '\000' '@' )
    if [ "$got" = "$exp" ]; then
      printf '  ok    %s@%s (a NUL goes out with print_bytes; refusals say %s)\n' "$name" $w $tag; pass=$((pass+1))
    else
      printf '  FAIL  %s@%s\n    expected: %s\n    got:      %s\n' "$name" $w "$exp" "$got"; fail=$((fail+1)); rc=1
    fi
  else
    printf '  FAIL  %s@%s (%s refused it)\n' "$name" $w $flag; head -3 "$TMP/rverr"; fail=$((fail+1)); rc=1
  fi
done

# host_read_file: `read_file` / `file_exists` on the hosted target, against the
# C backend. Both sides run IN "$TMP" with the fixtures beside them -- deliberate,
# because the reference otherwise runs in the repo root and the emulator in a temp
# dir, and a relative path would then name two different files (or one that only
# exists on one side, which reads as a backend difference).
#
# The fixtures are made here rather than committed: a NUL-bearing and a
# 20KB file in the tree are awkward, and this way the harness that knows the
# expected content is the thing that wrote it.
name=host_read_file
rfpass=0; rffail=0
printf 'hello from a real file\nsecond line\n' > "$TMP/rv_fixture.txt"
printf 'a\000b\000c' > "$TMP/rv_nul.dat"
: > "$TMP/rv_empty.dat"
{ printf 'START'; i=0; while [ $i -lt 2000 ]; do printf 'xxxxxxxxxx'; i=$((i+1)); done; printf 'END'; } > "$TMP/rv_big.dat"
rm -f "$TMP/rv_absent.txt"
if "$MERE" -c "$ROOT/test/rv/host_read_file.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  ( cd "$TMP" && ulimit -t 60; ./ref ) > "$TMP/i.out" 2>&1
  for width in 32 64; do
    if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
    if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/host_read_file.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; rffail=$((rffail+1)); rc=1; continue
    fi
    if [ -z "$emu" ]; then rfpass=$((rfpass+1)); continue; fi
    ( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s:%s (a script on disk, NULs, empty, past one chunk, and a catchable miss)\n' "$name" "$width"
      rfpass=$((rfpass+1))
    else
      printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
      rffail=$((rffail+1)); rc=1
    fi
  done
  # --bare must still refuse them: the list `read_file` was on was protecting the
  # machine-only target, and that reason is still good. A lowering that quietly
  # gave --bare a filesystem would be wrong in the permissive direction.
  #
  # The REASON is checked, not just the refusal. The first version of this ran
  # host_read_file.mere under --bare and passed -- on "the program needs a
  # top-level main", because a --bare program must have one. It was reading a
  # refusal it had caused itself and calling it evidence. host_read_file_bare.mere
  # exists to have that main, so the only thing left to refuse is the filesystem.
  if "$MERE" -rv --bare --ram 8 "$ROOT/test/rv/host_read_file_bare.mere" > /dev/null 2>"$TMP/bareerr"; then
    printf '  FAIL  %s:bare — --bare accepted read_file; a machine has no filesystem\n' "$name"
    rffail=$((rffail+1)); rc=1
  elif grep -q "no host filesystem" "$TMP/bareerr"; then
    printf '  ok    %s:bare (refused by name, not by accident)\n' "$name"
    rfpass=$((rfpass+1))
  else
    printf '  FAIL  %s:bare — refused, but for the wrong reason:\n' "$name"
    head -1 "$TMP/bareerr" | sed 's/^/    /'
    rffail=$((rffail+1)); rc=1
  fi
else
  printf '  FAIL  %s: the C reference did not build\n' "$name"; rffail=$((rffail+1)); rc=1
fi
echo "rv_exec: $rfpass passed, $rffail failed for read_file (both widths, and --bare still refuses)"

# host_externs (v0.1.630-631): the C runtime's own externs that RISC-V answers
# through the host -- getpid, access with its mode, rmdir, stat into one
# snapshot, proc_last_errno after a directory call -- line for line against C.
# In "$TMP", as the file gates above are, so both sides name the same files.
name=host_externs
hxpass=0; hxfail=0
if "$MERE" -c "$ROOT/test/rv/host_externs.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  ( cd "$TMP" && ulimit -t 60; ./ref ) > "$TMP/i.out" 2>&1
  for width in 32 64; do
    if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
    if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/host_externs.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; hxfail=$((hxfail+1)); rc=1; continue
    fi
    if [ -z "$emu" ]; then hxpass=$((hxpass+1)); continue; fi
    ( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s:%s (getpid, access, rmdir, stat, chdir, links, rename, utime, umask, flock, errno)\n' "$name" "$width"
      hxpass=$((hxpass+1))
    else
      printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
      hxfail=$((hxfail+1)); rc=1
    fi
  done
else
  printf '  FAIL  %s: the C reference did not build\n' "$name"; hxfail=$((hxfail+1)); rc=1
fi
echo "rv_exec: $hxpass passed, $hxfail failed for the host externs (both widths)"

# host_spawn (v0.1.660): proc_spawn / proc_waitpid / proc_wait_status, which
# memu runs with the host's posix_spawn -- an empty and a given environment,
# dup2 / open as file actions, a new process group, chdir, a missing program,
# WNOHANG, a signal's status, a refused open flag, ECHILD -- against C.
name=host_spawn
hspass=0; hsfail=0
if "$MERE" -c "$ROOT/test/rv/host_spawn.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  ( cd "$TMP" && rm -f spawn_out.txt && ulimit -t 60; ./ref ) > "$TMP/i.out" 2>&1
  for width in 32 64; do
    if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
    if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/host_spawn.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; hsfail=$((hsfail+1)); rc=1; continue
    fi
    if [ -z "$emu" ]; then hspass=$((hspass+1)); continue; fi
    ( cd "$TMP" && rm -f spawn_out.txt && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s:%s (environments, file actions, group, chdir, waitpid and its status)\n' "$name" "$width"
      hspass=$((hspass+1))
    else
      printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
      hsfail=$((hsfail+1)); rc=1
    fi
  done
else
  printf '  FAIL  %s: the C reference did not build\n' "$name"; hsfail=$((hsfail+1)); rc=1
fi
echo "rv_exec: $hspass passed, $hsfail failed for proc_spawn (both widths)"

# host_exec (v0.1.682): proc_exec (a missing program, then this process
# becoming sh with a given environment, a dup2 and a directory -- the pid
# stays), proc_set_title as ps shows it, an out-of-band byte sent with
# sock_send's MSG_OOB and seen by fd_except_ready -- against C. On RISC-V
# memu runs them on the host: its title, its exec, its pid.
name=host_exec
hepass=0; hefail=0
if "$MERE" -c "$ROOT/test/rv/host_exec.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  ( cd "$TMP" && ulimit -t 60; ./ref ) > "$TMP/i.out" 2>&1
  for width in 32 64; do
    if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
    if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/host_exec.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; hefail=$((hefail+1)); rc=1; continue
    fi
    if [ -z "$emu" ]; then hepass=$((hepass+1)); continue; fi
    ( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s:%s (exec keeps the pid, the title ps shows, an out-of-band byte)\n' "$name" "$width"
      hepass=$((hepass+1))
    else
      printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
      hefail=$((hefail+1)); rc=1
    fi
  done
else
  printf '  FAIL  %s: the C reference did not build\n' "$name"; hefail=$((hefail+1)); rc=1
fi
echo "rv_exec: $hepass passed, $hefail failed for proc_exec (both widths)"

# host_files (v0.1.640): the file builtins over those descriptors -- File,
# positioned reads and writes, lines, whole files as bytes, mkdir_p -- both widths.
# host_fds (v0.1.634): the C runtime's descriptors -- fd_open with each mode,
# read/write through the byte arena, seek with each whence, dup and dup2,
# isatty, O_NONBLOCK, fd_last_errno -- and host_pipe, RV64 only (the C runtime
# packs a pipe's two descriptors into one int). memu hands the guest the
# host's own descriptors, so a write is in the file before the close, as on C.
fdpass=0; fdfail=0
for name in host_fds host_pipe host_files host_net host_run host_signals; do
  if "$MERE" -c "$ROOT/test/rv/$name.mere" > "$TMP/ref.c" 2>/dev/null \
     && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
    ( cd "$TMP" && ulimit -t 60; ./ref ) > "$TMP/i.out" 2>&1
    if [ "$name" = host_pipe ]; then widths=64; else widths="32 64"; fi
    for width in $widths; do
      if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
      if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/$name.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
        printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; fdfail=$((fdfail+1)); rc=1; continue
      fi
      if [ -z "$emu" ]; then fdpass=$((fdpass+1)); continue; fi
      ( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
      if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
        printf '  ok    %s:%s\n' "$name" "$width"
        fdpass=$((fdpass+1))
      else
        printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
        diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
        fdfail=$((fdfail+1)); rc=1
      fi
    done
  else
    printf '  FAIL  %s: the C reference did not build\n' "$name"; fdfail=$((fdfail+1)); rc=1
  fi
done
echo "rv_exec: $fdpass passed, $fdfail failed for the descriptors"

# host_run_self (v0.1.646): a program that starts itself again, as
# mere-ruby's RbConfig.ruby does -- the interpreter found through
# /proc/<pid>/exe or lsof is memu, and memu started with a script's arguments
# runs the same program on the same CPU. From another directory too, an
# argument named `trace` stays the program's, memu's own MEMU_* variables
# stay out of the program's ENV, and a descriptor the parent's shell opened
# is the child's (a memu without that writes it to stdout). On C the interpreter is the program itself,
# so the expectation is written here.
name=host_run_self
for width in 32 64; do
  if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; arch=riscv64; else flag=-rv; emu="$RVRUN"; arch=riscv32; fi
  [ -n "$emu" ] || continue
  exp="parent
child $arch x y
end
0
child $arch from-root
end
0
child $arch trace
end
0
12
end
0
through fd 5
end"
  if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/$name.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; rc=1; continue
  fi
  got=$( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 | grep -a -v '^rvrun' )
  if [ "$got" = "$exp" ]; then printf '  ok    %s:%s (the child is this program on this CPU)\n' "$name" "$width"
  else printf '  FAIL  %s:%s\n' "$name" "$width"; printf '%s\n' "$got" | head -8 | sed 's/^/    got: /'; rc=1; fi
done

# big_ram (v0.1.650): a hosted RV64 program may have more than 256 MB. Built
# with --ram 272, its stack starts just under 272 MB and the recursion runs it
# down through 0x10000000, where the devices are and which RAM covers for a
# hosted program. The C reference gets a stack big enough for the same depth.
# The same size stays refused for -rv and for --bare (RAM would cover the
# devices a bare program drives).
name=big_ram
case "$(uname -s)" in Darwin) BIGSTACK="-Wl,-stack_size,0x10000000" ;; *) BIGSTACK="" ;; esac
if [ -n "$RVRUN64" ] && "$MERE" -c "$ROOT/test/rv/$name.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w $BIGSTACK -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  exp=$( cd "$TMP" && { ulimit -s unlimited 2>/dev/null || ulimit -s 262144 2>/dev/null; ./ref 2>&1; } )
  if "$MERE" -rv64 --ram 272 "$ROOT/test/rv/$name.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    got=$( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$RVRUN64" 272 2>&1 | grep -a -v '^rvrun' )
    if [ "$got" = "$exp" ]; then printf '  ok    %s (RV64, 272 MB, the stack through the device window)\n' "$name"
    else printf '  FAIL  %s\n    expected: %s\n    got:      %s\n' "$name" "$(echo $exp)" "$(echo $got)"; rc=1; fi
  else printf '  FAIL  %s: -rv64 --ram 272 refused\n' "$name"; head -2 "$TMP/rverr"; rc=1; fi
  # (not `refused`: that name counts the corpus refused at compile time below)
  for rflags in "-rv --ram 272" "-rv64 --bare --ram 272"; do
    if "$MERE" $rflags "$ROOT/test/rv/$name.mere" > /dev/null 2>&1; then
      printf '  FAIL  %s: `%s` accepted -- RAM would cover the devices\n' "$name" "$rflags"; rc=1
    else printf '  ok    %s: `%s` still refused\n' "$name" "$rflags"; fi
  done
fi

# host_run_signal (v0.1.645): run's 128 + signal is in Linux's numbers on
# RISC-V whatever the host -- memu translates a BSD-numbered host's. C on
# macOS answers in macOS's numbers, so the expectation is written out here
# (SIGUSR1 10, SIGUSR2 12, SIGBUS 7). An untranslated memu on macOS says
# 158 159 138 and goes red.
name=host_run_signal
exp="138
140
135"
for width in 32 64; do
  if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
  [ -n "$emu" ] || continue
  if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/$name.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
    printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; rc=1; continue
  fi
  got=$( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 2>&1 | grep -a -v '^rvrun' )
  if [ "$got" = "$exp" ]; then printf '  ok    %s:%s (128 + Linux signal numbers)\n' "$name" "$width"
  else printf '  FAIL  %s:%s\n    expected: %s\n    got:      %s\n' "$name" "$width" "$(echo $exp)" "$(echo $got)"; rc=1; fi
done

# host_write_file: the write half, same contract. stdin is piped from a fixture
# THE HARNESS WRITES, and the same bytes go to both sides -- read_stdin drains
# whatever it is given, so feeding the two sides differently would report a
# backend difference that is really a harness difference. Runs in "$TMP" like
# the read gate, because the files it writes must land where the other side's
# read_file will look.
name=host_write_file
wfpass=0; wffail=0
printf 'line1\nline2 for stdin\n' > "$TMP/rv_stdin_fixture"
if "$MERE" -c "$ROOT/test/rv/host_write_file.mere" > "$TMP/ref.c" 2>/dev/null \
   && $CC -O1 -w -o "$TMP/ref" "$TMP/ref.c" 2>/dev/null; then
  ( cd "$TMP" && ulimit -t 60; ./ref < rv_stdin_fixture ) > "$TMP/i.out" 2>&1
  for width in 32 64; do
    if [ "$width" = 64 ]; then flag=-rv64; emu="$RVRUN64"; else flag=-rv; emu="$RVRUN"; fi
    if ! "$MERE" $flag --ram 16 "$ROOT/test/rv/host_write_file.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"; head -2 "$TMP/rverr"; wffail=$((wffail+1)); rc=1; continue
    fi
    if [ -z "$emu" ]; then wfpass=$((wfpass+1)); continue; fi
    ( cd "$TMP" && perl -e 'alarm 120; exec @ARGV' "$emu" 16 < rv_stdin_fixture 2>&1 ) | grep -a -v '^rvrun' > "$TMP/r.out"
    if diff -q "$TMP/i.out" "$TMP/r.out" >/dev/null; then
      printf '  ok    %s:%s (roundtrip, truncate, NULs, empty, past one chunk, a catchable miss, stdin)\n' "$name" "$width"
      wfpass=$((wfpass+1))
    else
      printf '  FAIL  %s:%s (RV%s disagrees with the C backend)\n' "$name" "$width" "$width"
      diff -a "$TMP/i.out" "$TMP/r.out" | head -8 | sed 's/^/    /'
      wffail=$((wffail+1)); rc=1
    fi
  done
  # --bare: same protection as read_file, checked for the same right reason
  if "$MERE" -rv --bare --ram 8 "$ROOT/test/rv/host_write_file_bare.mere" > /dev/null 2>"$TMP/bareerr"; then
    printf '  FAIL  %s:bare — --bare accepted write_file; a machine has no filesystem\n' "$name"
    wffail=$((wffail+1)); rc=1
  elif grep -q "no host filesystem" "$TMP/bareerr"; then
    printf '  ok    %s:bare (refused by name, not by accident)\n' "$name"
    wfpass=$((wfpass+1))
  else
    printf '  FAIL  %s:bare — refused, but for the wrong reason:\n' "$name"
    head -1 "$TMP/bareerr" | sed 's/^/    /'
    wffail=$((wffail+1)); rc=1
  fi
else
  printf '  FAIL  %s: the C reference did not build\n' "$name"; wffail=$((wffail+1)); rc=1
fi
echo "rv_exec: $wfpass passed, $wffail failed for write_file/read_stdin (both widths, and --bare still refuses)"

# These fixtures must execute, even when a corpus sweep could count a compile
# refusal. The oracles are hand-written rather than derived from another backend.
for name in factory_inference with_scope or_pattern float_compound_eq_order; do
  for width in 32 64; do
    if [ "$width" = 32 ]; then runner="$RVRUN"; flag=-rv
    else runner="$RVRUN64"; flag=-rv64; fi
    [ -n "$runner" ] || continue
    if ! "$MERE" "$flag" --ram 32 "$ROOT/test/parity/$name.mere" > "$TMP/prog.bin" 2>"$TMP/rverr"; then
      printf '  FAIL  %s:%s did not build\n' "$name" "$width"
      head -3 "$TMP/rverr"; fail=$((fail+1)); rc=1; continue
    fi
    ( cd "$TMP" && perl -e 'alarm 60; exec @ARGV' "$runner" 32 ) > "$TMP/r.raw" 2>&1
    status=$?
    grep -a -v '^rvrun' "$TMP/r.raw" > "$TMP/r.out"
    if [ "$status" -eq 0 ] && cmp -s "$ROOT/test/parity/$name.expected" "$TMP/r.out"; then
      if [ "$name" = or_pattern ]; then
        printf '  ok    %s:%s (bindings and stack restoration match the explicit oracle)\n' "$name" "$width"
      elif [ "$name" = float_compound_eq_order ]; then
        # (a compound float's == and order: __eq_ calls __feq, and both stay
        #  reachable with no bare float comparison in the program)
        printf '  ok    %s:%s (floats inside compound values compare by value)\n' "$name" "$width"
      else
        printf '  ok    %s:%s (scope cleanup and body result match the explicit oracle)\n' "$name" "$width"
      fi
      pass=$((pass+1))
    else
      printf '  FAIL  %s:%s (exit %s or wrong output)\n' "$name" "$width" "$status"
      diff -a "$ROOT/test/parity/$name.expected" "$TMP/r.out" | head -8
      fail=$((fail+1)); rc=1
    fi
  done
done

fi

if [ "$MODE" = --contracts ]; then
  echo "rv_exec: $pass passed, $fail failed in additional boundary checks (both widths)"
elif [ "$MODE" != --corpus64 ]; then
  if [ -z "$RVRUN" ]; then
    echo "rv_exec: $pass built, $fail failed — nothing RAN; set MEMU=<memu checkout> for that half"
  else
    echo "rv_exec: $pass passed, $fail failed, $known known-different (C backend vs RV32I on the Mere-written CPU)"
    echo "rv_exec: $echoed of those matched except the program's own final value, which only a compiled-in main prints"
    echo "rv_exec: $refused of the corpus refused by -rv at compile time (not run here; a name not in EXPECTED_REFUSED32 failed above):"
    echo "$refused_names" | tr ' ' '\n' | grep -v '^$' | sort | tr '\n' ' ' | sed 's/^/rv_exec:   /;s/ $//'
    echo ""
  fi
fi
exit $rc
