#!/bin/bash
# Differential test: IR vs legacy backends, x86_64 + arm64.
# For each program, compile+run through all four backends and compare exit codes.
# Any disagreement is a parity bug. arm64 runs natively on an aarch64 host, else under qemu-aarch64 if present.
KRC="${KRC:-./build/krc3}"
# A stale $KRC silently invalidates every row here. It bit us once as a false
# RED (a Jun-10 krc3 still refused `continue` in a `for` loop, which the
# compiler has supported for months) -- but the dangerous direction is a false
# GREEN: an old binary agreeing with itself across all four backends while the
# real compiler diverges. Refuse to run rather than report on the wrong binary.
if [ -f "$KRC" ]; then
    newest_src=$(ls -t src/*.kr 2>/dev/null | head -1)
    if [ -n "$newest_src" ] && [ "$newest_src" -nt "$KRC" ]; then
        echo "ERROR: $KRC is older than $newest_src -- it does not contain the current compiler." >&2
        echo "       Rebuild (make build) or point KRC at a current binary, e.g. KRC=./build/krc2 $0" >&2
        exit 2
    fi
else
    echo "ERROR: $KRC does not exist. Set KRC= or run 'make build'." >&2
    exit 2
fi
. "$(dirname "$0")/helpers/qemu_bin.sh"
# Scratch under the one scratch root (#250): $KR_TEST_TMP, else $TMPDIR,
# else /tmp (tests/helpers/test_tmp.sh; refuses a bad root, exit 2).
. "$(dirname "$0")/helpers/test_tmp.sh"
KRT_R=$(kr_test_root "$(dirname "$0")/..") || exit 2
# ...and every plain mktemp (no template) of this script lands there too.
export TMPDIR="$KRT_R"
# Leg runners, skips, the per-leg timeout and the test hooks (#379).
. "$(dirname "$0")/helpers/diff_runner.sh"
TMP=$KRT_R/difftest_$$
DIV=0; TOTAL=0; KNOWN=0
run_one() { # arch tag flags -> echoes the exit code, CERR, SKIP or TIMEOUT
    local out="$TMP.$2"
    if diff_skips "$1"; then echo SKIP; return; fi
    if $KRC --arch="$1" $3 "$TMP.kr" -o "$out" >/dev/null 2>&1; then
        chmod +x "$out"
        diff_exec "$1" "$out" >/dev/null 2>&1
        echo "$DIFF_RC"
    else echo "CERR"; fi
}
# The four legs of the current case, in baseline order: IR-x86, legacy-x86,
# IR-a64, legacy-a64. legs_run sets ir_x lg_x ir_a lg_a, counts their skips,
# and sets base to the first leg that ran (empty when every leg skipped, which
# is counted in DIFF_ALLSKIP: such a case neither agrees nor diverges).
legs_run() {
    ir_x=$(run_one x86_64 irx "")
    lg_x=$(run_one x86_64 lgx "--legacy")
    ir_a=$(run_one arm64 ira "")
    lg_a=$(run_one arm64 lga "--legacy")
    base=""
    for v in "$ir_x" "$lg_x" "$ir_a" "$lg_a"; do
        if [ "$v" = SKIP ]; then DIFF_SKIPPED=$((DIFF_SKIPPED+1)); elif [ -z "$base" ]; then base=$v; fi
    done
    [ -n "$base" ] || DIFF_ALLSKIP=$((DIFF_ALLSKIP+1))
}
diff_case() {
    local name="$1"; local src="$2"
    [ -z "$DIFF_ONLY" ] || [ "$name" = "$DIFF_ONLY" ] || return 0
    TOTAL=$((TOTAL+1))
    printf '%s\n' "$src" > "$TMP.kr"
    legs_run
    local bad=0
    if [ -n "$base" ]; then
        for v in "$ir_x" "$lg_x" "$ir_a" "$lg_a"; do
            [ "$v" = "SKIP" ] && continue
            [ "$v" != "$base" ] && bad=1
        done
        [ "$base" = "CERR" ] && bad=1
        # A hung leg is a divergence even when every leg hung alike.
        case " $ir_x $lg_x $ir_a $lg_a " in *" TIMEOUT "*) bad=1 ;; esac
    fi
    if [ "$bad" = "1" ]; then
        DIV=$((DIV+1))
        printf "DIVERGE  %-26s IRx86=%s legx86=%s IRa64=%s lega64=%s\n" "$name" "$ir_x" "$lg_x" "$ir_a" "$lg_a"
    fi
    rm -f "$TMP".*
}

# Agreement AND a specific value. diff_case only asks whether the four
# configs match each other, so for anything where the agreed value is itself
# the point — evaluation order, say — it cannot fail as long as every backend
# moves together. value_case pins the number.
value_case() { # name src expected
    local name="$1"; local src="$2"; local exp="$3"
    [ -z "$DIFF_ONLY" ] || [ "$name" = "$DIFF_ONLY" ] || return 0
    TOTAL=$((TOTAL+1))
    printf '%s\n' "$src" > "$TMP.kr"
    legs_run
    local bad=0
    for v in "$ir_x" "$lg_x" "$ir_a" "$lg_a"; do
        [ "$v" = "SKIP" ] && continue
        [ "$v" != "$exp" ] && bad=1
    done
    if [ "$bad" = "1" ]; then
        DIV=$((DIV+1))
        printf "DIVERGE  %-26s IRx86=%s legx86=%s IRa64=%s lega64=%s (expected %s on every config)\n" \
            "$name" "$ir_x" "$lg_x" "$ir_a" "$lg_a" "$exp"
    fi
    rm -f "$TMP".*
}

# Known evaluation-order divergence between the backends (see the eval-order
# investigation): the case is EXPECTED to disagree, with a specific value per
# backend. It does not fail the run — which order is right is an open language
# decision — but the expected values are PINNED: if either backend's order
# changes (including a fix), this goes red so the change is made consciously
# and this entry is updated or promoted to a plain diff_case.
#
# No case needs it right now: the evaluation-order split it was written for
# was closed by making the order left-to-right, address-before-value, and the
# three rows moved to value_case. Kept for the next real split.
#
# Every leg that ran is compared with its backend's pinned value; a skipped
# leg is left out (#379: on an aarch64 host without qemu-x86_64 the x86_64
# legs skip, and before this the IR-x86 leg was compared unconditionally).
known_div_case() { # name src expected_ir expected_legacy
    local name="$1"; local src="$2"; local exp_ir="$3"; local exp_lg="$4"
    [ -z "$DIFF_ONLY" ] || [ "$name" = "$DIFF_ONLY" ] || return 0
    TOTAL=$((TOTAL+1))
    printf '%s\n' "$src" > "$TMP.kr"
    legs_run
    local bad=0
    [ "$ir_x" != "SKIP" ] && [ "$ir_x" != "$exp_ir" ] && bad=1
    [ "$lg_x" != "SKIP" ] && [ "$lg_x" != "$exp_lg" ] && bad=1
    [ "$ir_a" != "SKIP" ] && [ "$ir_a" != "$exp_ir" ] && bad=1
    [ "$lg_a" != "SKIP" ] && [ "$lg_a" != "$exp_lg" ] && bad=1
    if [ "$bad" = "1" ]; then
        DIV=$((DIV+1))
        printf "DIVERGE  %-26s IRx86=%s legx86=%s IRa64=%s lega64=%s (pinned known-divergent case CHANGED; expected IR=%s legacy=%s)\n" \
            "$name" "$ir_x" "$lg_x" "$ir_a" "$lg_a" "$exp_ir" "$exp_lg"
    elif [ -n "$base" ]; then
        KNOWN=$((KNOWN+1))
        printf "KNOWN-DIVERGE  %-20s IR=%s legacy=%s (evaluation-order split, pinned)\n" \
            "$name" "$exp_ir" "$exp_lg"
    fi
    rm -f "$TMP".*
}

# ---- arithmetic ----
diff_case "add"        'fn main(){exit(10+20+3)}'
diff_case "sub"        'fn main(){exit(50-8)}'
diff_case "mul"        'fn main(){exit(6*7)}'
diff_case "div"        'fn main(){exit(100/3)}'
diff_case "mod"        'fn main(){exit(100%7)}'
diff_case "div_pow2"   'fn main(){u64 x=0; u64 i=0; while i<200 {x=x+1; i=i+1} exit(x/8)}'
diff_case "mod_pow2"   'fn main(){u64 x=0; u64 i=0; while i<203 {x=x+1; i=i+1} exit(x%8)}'
diff_case "div_by1"    'fn main(){u64 x=0; u64 i=0; while i<47 {x=x+1; i=i+1} exit(x/1)}'
diff_case "mod_by1"    'fn main(){u64 x=0; u64 i=0; while i<47 {x=x+1; i=i+1} exit(x%1)}'
diff_case "mod_pow2_2" 'fn main(){u64 x=0; u64 i=0; while i<201 {x=x+1; i=i+1} exit(x%2)}'
diff_case "sdiv_pow2"  'fn main(){i64 a=0-16; i64 b=a/8; exit(b+3)}'
diff_case "precedence" 'fn main(){exit(2+3*4-1)}'
diff_case "paren"      'fn main(){exit((2+3)*4)}'
diff_case "signed_div" 'fn main(){i64 a=0-12; i64 b=5; exit(f64_to_int(int_to_f64(0)))}'
# ---- bitwise ----
diff_case "and"        'fn main(){exit(12 & 10)}'
diff_case "or"         'fn main(){exit(12 | 1)}'
diff_case "xor"        'fn main(){exit(12 ^ 10)}'
diff_case "shl"        'fn main(){exit(1 << 5)}'
diff_case "shr"        'fn main(){exit(160 >> 2)}'
diff_case "bnot"       'fn main(){u64 x=0; exit((~x) & 255)}'
# ---- comparisons (unsigned) ----
diff_case "lt"  'fn main(){u64 a=3; u64 b=5; exit(a<b)}'
diff_case "ge"  'fn main(){u64 a=5; exit(a>=5)}'
diff_case "eq"  'fn main(){exit(7==7)}'
diff_case "ne"  'fn main(){exit(7!=8)}'
# ---- signed comparisons ----
diff_case "signed_lt" 'fn main(){i64 a=0-3; if signed_lt(a,0){exit(1)} exit(0)}'
# ---- signed arithmetic (i64): div/mod/shift must be type-directed in ALL backends ----
diff_case "signed_div_neg" 'fn main(){i64 a=0-17; i64 b=5; exit((a/b) & 255)}'
diff_case "signed_mod_neg" 'fn main(){i64 a=0-17; i64 b=5; exit((a%b) & 255)}'
diff_case "signed_shr_neg" 'fn main(){i64 a=0-16; exit((a>>1) & 255)}'
# ---- signed comparison OPERATORS (i64): <, <=, >, >= must be signed in ALL backends ----
diff_case "signed_lt_op"   'fn main(){i64 a=0-5; i64 b=3; if a<b {exit(1)} exit(2)}'
diff_case "signed_lt_zero" 'fn main(){i64 a=0-5; if a<0 {exit(1)} exit(2)}'
diff_case "signed_gt_op"   'fn main(){i64 a=0-5; i64 b=3; if a>b {exit(1)} exit(2)}'
diff_case "signed_le_op"   'fn main(){i64 a=0-5; i64 b=0-5; if a<=b {exit(1)} exit(2)}'
diff_case "signed_ge_neg"  'fn main(){i64 a=0-2; i64 b=0-9; if a>=b {exit(1)} exit(2)}'
# ---- legacy/arm64 backend parity (critique H8/H11/H13/M14/H6) ----
diff_case "high_bit_cond"  'fn main(){u64 x = 1 << 35; if x {exit(1)} exit(2)}'
diff_case "u16_fields"     'struct P{u16 a;u16 b} fn main(){P p; p.a=5; p.b=7; exit(p.a + p.b)}'
diff_case "nan_lt"         'import "std/math_float.kr"
fn main(){f64 n = int_to_f64(0)/int_to_f64(0); if n < int_to_f64(1) {exit(1)} exit(2)}'
diff_case "signed_param"   'fn isneg(i64 a)->u64{ if a<0 {return 1} return 0 }
fn main(){exit(isneg(0-3))}'
# ---- control flow ----
diff_case "break_in_match" 'fn main(){u64 i=0; while i<10 { match i { 3 => { break } _ => {} } i=i+1 } exit(i)}'
diff_case "if_else"  'fn main(){u64 x=5; if x>3{exit(1)}else{exit(0)}}'
diff_case "elseif3"  'fn f(u64 x)->u64{if x>90{return 5}else if x>80{return 4}else if x>70{return 3}else{return 1}}
fn main(){exit(f(75))}'
diff_case "while_sum" 'fn main(){u64 i=0; u64 s=0; while i<10{s=s+i; i=i+1} exit(s)}'
diff_case "for_sum"  'fn main(){u64 s=0; for i in 0..5{s=s+i} exit(s)}'
diff_case "for_continue" 'fn main(){u64 s=0; for i in 0..10{ if i==3 { continue } s=s+i} exit(s)}'
diff_case "break"    'fn main(){u64 i=0; while i<100{if i==7{break} i=i+1} exit(i)}'
diff_case "continue" 'fn main(){u64 s=0; u64 i=0; while i<10{i=i+1; if i==3{continue} s=s+1} exit(s)}'
diff_case "nested_if" 'fn main(){u64 x=8; if x>5{if x<10{exit(2)}} exit(0)}'
diff_case "match"    'fn main(){u64 x=2; match x{1=>{exit(10)} 2=>{exit(20)} 3=>{exit(30)}} exit(0)}'
diff_case "match_default" 'fn main(){u64 x=9; match x{1=>{exit(10)} 2=>{exit(20)}} exit(99)}'
diff_case "ternary"  'fn main(){u64 x=5; exit(x>3 ? 1 : 0)}'
diff_case "and_sc"   'static u64 g=0
fn s()->u64{g=9; return 1}
fn main(){u64 r=0 && s(); exit(g)}'
diff_case "or_val"   'fn main(){exit(0 || 7)}'
# ---- functions ----
diff_case "recursion" 'fn fib(u64 n)->u64{if n<=1{return n} return fib(n-1)+fib(n-2)}
fn main(){exit(fib(10))}'
diff_case "many_args" 'fn f(u64 a,u64 b,u64 c,u64 d,u64 e,u64 g,u64 h,u64 i)->u64{return a+b+c+d+e+g+h+i}
fn main(){exit(f(1,2,3,4,5,6,7,8))}'
diff_case "call_in_arg" 'fn d(u64 x)->u64{return x*2}
fn main(){exit(d(d(3)))}'
diff_case "method"   'struct P{u64 x;u64 y}
fn P.s(P self)->u64{return self.x+self.y}
fn main(){P p=P{x:3,y:4}; exit(p.s())}'
# ---- structs ----
diff_case "struct_field" 'struct P{u64 x;u64 y}
fn main(){P p; p.x=10; p.y=5; exit(p.x-p.y)}'
diff_case "struct_arg"  'struct P{u64 x;u64 y}
fn add(P p)->u64{return p.x+p.y}
fn main(){P p=P{x:6,y:9}; exit(add(p))}'
diff_case "tuple_destruct" 'fn dm(u64 a,u64 b)->u64{return (a/b,a%b)}
fn main(){(u64 q,u64 r)=dm(17,5); exit(q*10+r)}'
# ---- arrays / slices ----
diff_case "static_arr" 'static u8[4] buf
fn main(){store8(buf,65); store8(buf+1,66); exit(load8(buf)+load8(buf+1))}'
diff_case "slice_len"  'fn t([u64] xs)->u64{u64 s=0; u64 i=0; while i<xs.len{s=s+xs[i]; i=i+1} return s}
fn main(){exit(1)}'
# ---- pointers ----
diff_case "load_store" 'fn main(){u64 p=alloc(8); store64(p,42); exit(load64(p))}'
diff_case "load_store16" 'fn main(){u64 p=alloc(8); store16(p,300); exit(load16(p)-256)}'
# ---- floats ----
diff_case "float_add" 'fn main(){f64 a=int_to_f64(3); f64 b=int_to_f64(4); exit(f64_to_int(a+b))}'
diff_case "float_mul" 'fn main(){f64 a=int_to_f64(6); f64 b=int_to_f64(7); exit(f64_to_int(a*b))}'
diff_case "float_cmp" 'fn main(){f64 a=int_to_f64(3); f64 b=int_to_f64(5); if a<b{exit(1)} exit(0)}'
diff_case "f32_add"   'fn main(){f32 a=int_to_f32(2); f32 b=int_to_f32(3); exit(f32_to_int(a+b))}'
# ---- atomics ----
diff_case "atomic"    'fn main(){u64 p=alloc(8); atomic_store(p,5); atomic_add(p,3); exit(atomic_load(p))}'
# ---- bitfield builtins ----
diff_case "bitfield"  'fn main(){u64 v=0; v=bit_set(v,2); v=bit_set(v,4); exit(v)}'
# ---- globals ----
diff_case "global_mut" 'static u64 g=5
fn bump(){g=g+10}
fn main(){bump(); bump(); exit(g)}'
# ---- sizeof ----
diff_case "sizeof"    'fn main(){exit(sizeof(u64))}'

# Allocation-failure parity. This harness runs x86_64 IR, x86_64 legacy, arm64
# IR *and* arm64 legacy, which is the only automated coverage the arm64 legacy
# alloc/dealloc guards have -- run_test_a64 is IR-only and tests/diff/run.sh's
# backend mode is host-arch. Note it compares the four against each other and
# does not assert an absolute, so it locks in agreement going forward rather
# than detecting the original defect (pre-fix all four segfaulted, and so
# agreed); the asserting rows live in run_tests.sh.
diff_case "alloc_oom"    'fn main(){ u64 p = alloc(0xFFFFFFFFFFFF0000)  if p != 0 { exit(1) }  exit(42) }'
diff_case "dealloc_null" 'fn main(){ dealloc(0)  exit(43) }'
diff_case "alloc_ok"     'fn main(){ u64 p = alloc(64)  if p == 0 { exit(1) }  store64(p, 999)  u64 v = load64(p)  dealloc(p)  if v != 999 { exit(2) }  exit(44) }'

# ---- evaluation order with interfering side effects ----
# seq encodes execution order in decimal digits: f_i appends digit i.
# These lock in the orders both backends currently share; no earlier case had
# two side-effecting operands in one expression, which is why the deref-store
# divergence below survived 73 green parity runs.
diff_case "order_args" 'static u64 seq=0
fn a()->u64{seq=seq*10+1; return 5}
fn b()->u64{seq=seq*10+2; return 6}
fn g(u64 x,u64 y)->u64{return x+y}
fn main(){g(a(),b()); exit(seq)}'
diff_case "order_binop" 'static u64 seq=0
fn a()->u64{seq=seq*10+1; return 5}
fn b()->u64{seq=seq*10+2; return 6}
fn main(){u64 x=a()+b(); if x==999 {exit(255)} exit(seq)}'
diff_case "order_store32" 'static u64 seq=0
static u64 gbuf=0
fn fa()->u64{seq=seq*10+1; return gbuf}
fn fv()->u64{seq=seq*10+2; return 7}
fn main(){gbuf=alloc(8); store32(fa(),fv()); exit(seq)}'
# Stores evaluate the destination ADDRESS (including the subscript) before the
# value, left to right — docs/LANGUAGE.md §4. These are value_case, not
# diff_case: all four configs used to agree on 21 here, so a row that only
# compared the backends against each other would have stayed green through
# both the old order and the new one.
value_case "order_idx_store" 'static u64 seq=0
static u8[16] arr
fn ai()->u64{seq=seq*10+1; return 3}
fn fv()->u64{seq=seq*10+2; return 7}
fn main(){arr[ai()]=fv(); if arr[3]!=7 {exit(255)} exit(seq)}' 12
# `for i in START..END` evaluates both bounds exactly once, before the loop.
# The bound is a VALUE: IR parked the vreg the variable itself lives in, so
# the loop's back-edge wrote the body's new n straight into the "parked" bound
# and IR ran 100 trips where legacy ran 3. These two rows are the pair that
# split.
diff_case "order_for_bounds" 'static u64 seq=0
fn a()->u64{seq=seq*10+1; return 1}
fn b()->u64{seq=seq*10+2; return 2}
fn main(){for i in a()..b() {} exit(seq)}'
diff_case "for_bound_is_a_value" 'fn main(){u64 n=3; u64 c=0
for i in 0..n { n=100; c=c+1 }
exit(c)}'
# These two used to be known_div_case, pinned at IR=12 / legacy=21. The legacy
# backends now evaluate the address first too, so both legs read 12 and the
# rows are plain value-pinned cases. DO NOT silently re-pin them — a red here
# means an evaluation-order change that needs an owner decision.
value_case "order_deref_store" 'static u64 seq=0
static u64 gbuf=0
fn fa()->u64{seq=seq*10+1; return gbuf}
fn fv()->u64{seq=seq*10+2; return 7}
fn main(){gbuf=alloc(8); unsafe{*(fa() as uint32)=fv()}; if load32(gbuf)!=7 {exit(255)} exit(seq)}' 12
value_case "order_sfield_store" 'static u64 seq=0
struct P{u64 x;u64 y}
fn ai()->u64{seq=seq*10+1; return 3}
fn fv()->u64{seq=seq*10+2; return 7}
fn main(){P[10] pts; pts[ai()].x=fv(); if pts[3].x!=7 {exit(255)} exit(seq)}' 12
# The subscript runs before the WHOLE value expression, and the value itself
# runs left to right: 123. Every config used to say 231 — the entire value
# expression ahead of the index — so this is not a two-way swap.
value_case "order_idx_store_whole" 'static u64 seq=0
static u64[16] arr64
fn a()->u64{seq=seq*10+1; return 3}
fn fv()->u64{seq=seq*10+2; return 5}
fn b()->u64{seq=seq*10+3; return 4}
fn main(){arr64[a()]=fv()+b(); if arr64[3]!=9 {exit(255)} exit(seq)}' 123
# The store parks the SUBSCRIPT across the value expression now, so a builtin
# in the value must not destroy it. Measured at 0 on both legacy backends when
# the ordering change was applied without the per-site scratch slots.
value_case "order_idx_store_value_clobbers" 'static u64[16] vc
fn ai()->u64{return 3}
fn main(){u64 m=0; vc[ai()]=write(1,m,0)+77; exit(vc[3])}' 77

# --- builtin ARGUMENT parking ---------------------------------------------
# The argument half of the temp_slot_0/temp_slot_1 family. A multi-argument
# builtin parked already-evaluated arguments in the two shared scratch slots
# while it evaluated the rest, and the rest is free to write those same slots.
# Each of these disagreed IR-vs-legacy on BOTH arches before the fix; the
# measured legacy value is in the comment so a regression is recognisable.
#
# No `import` here on purpose: this harness writes its source to /tmp, where
# `std/` would resolve against the INSTALLED tree rather than this checkout.

# Nested builtin in another builtin's argument list. signed_lt parks its first
# operand, bit_range parks two — write's fd (2) replaced them. legacy: 1+0=1.
value_case "arg_builtin_nested" 'fn main(){u64 s=0
u64 a=signed_lt(5,3+write(2,s,0))
u64 b=bit_range(255,0,4+write(2,s,0))
exit(a+b)}' 15

# store64 parks an ADDRESS, so the clobber was a wild store: legacy SEGFAULTED
# (139) rather than returning a wrong number.
value_case "arg_store64_addr" 'fn main(){u64 s=0
u64 buf=alloc(64)
store64(buf,77+write(2,s,0))
exit(load64(buf))}' 77

# An f-string keeps its running OUTPUT OFFSET in temp_slot_1 across the whole
# segment loop, so a builtin in an interpolation walks the destination pointer
# off the buffer. 'A'+'0'+'B' = 179; legacy read back 114.
value_case "arg_fstring_interp" 'fn main(){u64 s=0
u64 p=f"A{write(2,s,0)}B"
exit(load8(p)+load8(p+1)+load8(p+2))}' 179

# Tuple returns park each element across the evaluation of the later ones.
value_case "arg_tuple_return" 'fn two()->u64{return (11+write(2,"F",0),22+write(2,"G",0))}
fn main(){(u64 a,u64 b)=two(); exit(a+b)}' 33

# No nested call at all: a fractional float LITERAL lowers as int+frac/divisor
# using BOTH scratch slots, so fma_f64s own operands destroyed its parked
# arguments. 2.5*4.5+1.25 = 12.5; legacy produced 0.
value_case "arg_float_literal_scratch" 'fn main(){f64 r=fma_f64(2.5,4.5,1.25)
u64 g=f64_to_int(r*100.0)
exit(g-1000)}' 250

# --- `/=` and `%=` on the legacy backends ----------------------------------
# Both legacy BinOp operator chains paired every compound token with its base
# operator EXCEPT SlashEq (48) with `/` (32) and PercentEq (49) with `%` (33).
# An op_kind matching no arm emitted nothing at all, leaving the accumulator
# holding the LHS, which the enclosing store then wrote back unchanged. Both
# IR backends were correct (ir.kr already spelled `op_kind == 32 || 48`), so
# this was a real IR-vs-legacy divergence: 113 on IR, 253 on legacy — the
# unmodified 23 and 23 rather than the 11 and 3 the division produced.
# The plain-variable form was equally broken, so it is pinned here too.
value_case "divassign_idx" 'fn main(){u64[8] a
a[3]=23
a[3]/=2
u64[8] b
b[3]=23
b[3]%=5
exit(a[3]*10+b[3])}' 113
value_case "divassign_plain" 'fn main(){uint64 x=23
x/=2
uint64 y=23
y%=5
exit(x*10+y)}' 113
# Signed operands must keep using idiv/sdiv, not div/udiv: -24/5 = -4 and
# -24%5 = -4, so (0-s)*10+(0-t) = 44. The discard defect left both at -24,
# which reads back as 264 & 255 = 8.
value_case "divassign_signed" 'fn main(){int64 s=0-24
s/=5
int64 t=0-24
t%=5
exit((0-s)*10+(0-t))}' 44

# Float pointer dereference. `unsafe { *(p as f64) = 2.5 }` stored ZERO on
# both legacy backends and `*(p as f64) -> z` handed z to later readers in the
# integer register class, while both IR backends were correct — a real
# IR-vs-legacy split in both directions. Legacy dispatched the access purely on
# the cast WIDTH and moved the value through rax/x0, where a float expression's
# result is not. Every row poisons the target first: without that, "stored
# zero" and "never stored" read the same.
value_case "ptr_f64_store" 'fn main(){u64 b=alloc(64)
store64(b,0xAAAAAAAAAAAAAAAA)
unsafe { *(b as f64) = 2.5 }
if load64(b)!=0x4004000000000000 { exit(1) }
exit(7)}' 7
value_case "ptr_f64_load" 'fn main(){u64 b=alloc(64)
store64(b,0x4004000000000000)
unsafe { *(b as f64) -> z }
exit(f64_to_int(z*100.0))}' 250
value_case "ptr_f64_roundtrip" 'fn main(){u64 b=alloc(64)
store64(b,0xAAAAAAAAAAAAAAAA)
unsafe { *(b as f64) = 1.25 }
if load64(b)!=0x3FF4000000000000 { exit(1) }
unsafe { *(b as f64) -> z }
exit(f64_to_int(z*4.0))}' 5
# The defect returned the LITERAL right operand instead of the product.
value_case "ptr_f64_arith" 'fn main(){u64 b=alloc(64)
store64(b,0x4004000000000000)
unsafe { *(b as f64) -> z }
f64 w=z*2.0
exit(f64_to_int(w*10.0))}' 50
# f32 shares the dispatch and broke identically; the surviving poison halves
# also pin the store width at 4 bytes.
value_case "ptr_f32_store_load" 'fn main(){u64 b=alloc(64)
store64(b,0xAAAAAAAAAAAAAAAA)
unsafe { *(b as f32) = 2.5f }
if load64(b)!=0xAAAAAAAA40200000 { exit(1) }
unsafe { *(b as f32) -> y }
exit(f32_to_int(y*4.0f))}' 10
# Float RMW: the float arithmetic paths only tested the plain operator kinds,
# so `+=` matched no arm, emitted nothing, and wrote the left operand back —
# the float twin of the divassign rows above.
value_case "ptr_f64_compound" 'fn main(){u64 b=alloc(64)
store64(b,0x4004000000000000)
unsafe { *(b as f64) += 1.5 }
if load64(b)!=0x4010000000000000 { exit(1) }
unsafe { *(b as f64) /= 2.0 }
if load64(b)!=0x4000000000000000 { exit(2) }
exit(7)}' 7
# `volatile` builds the same nodes with data3 bit 4 set: floats must move, and
# a non-float volatile load must stay integer.
value_case "ptr_f64_volatile" 'fn main(){u64 b=alloc(64)
store64(b,0xAAAAAAAAAAAAAAAA)
volatile { *(b as f64) = 2.5 }
if load64(b)!=0x4004000000000000 { exit(1) }
volatile { *(b as f64) -> z }
if f64_to_int(z*2.0)!=5 { exit(2) }
u64 hi=b+4
volatile { *(hi as uint32) -> w }
if w/2!=0x20020000 { exit(3) }
exit(7)}' 7

# main's exit status. Both legacy backends leaked the last statement's value
# out as the status: `fn main() { write(1,"ok\n",3) }` exited 3, the byte
# count, while both IR backends exited 0. These use value_case and not
# diff_case on purpose -- the number IS the assertion, and a diff_case would
# have gone green the moment all four agreed on any value at all.
value_case "main_void_falls_off_end"  'fn main() { write(1, "ok\n", 3) }' 0
value_case "main_void_bare_return"    'fn main() { write(1, "ok\n", 3) return }' 0
value_case "main_void_early_return"   'fn main() { u64 n=write(1,"ok\n",3)
if n==3 { write(1,"e\n",2) return }
write(1,"l\n",2) }' 0
# The positive control for the two rows above: a main that RETURNS a value
# must still deliver it, so a fix that simply hard-codes 0 goes red here.
value_case "main_typed_returns_value" 'fn main() -> uint32 { write(1, "ok\n", 3) return 7 }' 7
value_case "main_typed_conditional_return" 'fn main() -> uint32 { u64 n=write(1,"ok\n",3)
if n==3 { return 5 } else { return 9 } }' 5
# The status still comes from exit() when main calls it, and exit() beats the
# fall-through zero because it never returns to the epilogue.
value_case "main_void_explicit_exit"  'fn main() { write(1, "ok\n", 3) exit(4) }' 4

# L1 (#247): a `loop` whose file has `!=` as its 36th token (the fourth `!=`
# of h). The desugared condition read that token as its operator, so the body
# never ran (0) -- on every backend; under --legacy for almost any token.
value_case "loop_tok35_ne" 'const uint64 C1 = 1
fn h(uint64 a) -> uint64 { return (a != 0) + (a != 0) + (a != 0) + (a != 0) }
fn f(uint64 a) -> uint64 {
    uint64 n = a - 5
    loop {
        n = n + 1
        if n == 7 { break }
    }
    return n
}
fn main() { exit(f(5)) }' 7
# L1 (#248): `return p.go()` on a struct p returning uint64: --legacy took the
# call for a struct value (the stale flag of its struct argument) and read
# memory at the result (139).
value_case "legacy_ret_method_call" 'struct P {
    uint64 a
    uint64 b
}
fn P.go(P self) -> uint64 { return self.a + 2 }
fn f() -> uint64 { P p; p.a = 1; p.b = 2; return p.go() }
fn main() { exit(f()) }' 3

echo "----"
echo "Differential: $((TOTAL-DIV-KNOWN-DIFF_ALLSKIP))/$TOTAL agree across backends, $KNOWN known-divergent (pinned), $DIV diverged."
diff_summary_skips
if [ "$DIV" != "0" ]; then echo "PARITY GAPS FOUND"; exit 1; fi
if diff_skip_fails; then echo "PARITY INCOMPLETE: REQUIRE_FULL_RUN=1 and $DIFF_SKIPPED legs skipped"; exit 1; fi
echo "PARITY OK"
