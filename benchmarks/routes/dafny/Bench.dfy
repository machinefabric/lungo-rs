// The benchmark programs in Dafny. What Dafny proves of them is what it asks of every program:
// no index out of bounds, no case left out, no overflow of the bounded integers; and that they
// end, except where a method says `decreases *`, as the Lean programs say `partial`.
//
// What the Lean programs keep in a `Nat` is a `nat` here; counters and positions are `long`,
// which compiles to the machine's 64-bit integer; `UInt64` is `bv64`. Dafny 4.11 has no floating
// point, so there is no nbody.

newtype {:nativeType "long"} long = x: int | -0x8000_0000_0000_0000 <= x < 0x8000_0000_0000_0000

datatype List<T> = Nil | Cons(head: T, tail: List<T>)

// ---- binarytrees

datatype Tree = Leaf(value: bv64) | Node(left: Tree, right: Tree)

function Make(seed: bv64, d: nat): Tree
  decreases d
{
  if d == 0 then Leaf(seed) else Node(Make(2 * seed, d - 1), Make(2 * seed + 1, d - 1))
}

function Check(t: Tree): bv64 {
  match t
  case Leaf(v) => v
  case Node(l, r) => (Check(l) * 31) ^ (Check(r) + 0x9E3779B97F4A7C15)
}

function Pow2(n: nat): nat { if n == 0 then 1 else 2 * Pow2(n - 1) }

method Binarytrees(n: nat) {
  var long := Make(1, n);
  print "[";
  var depth := 0;
  while depth <= n
    decreases n + 4 - depth
  {
    var k := Pow2(n - depth + 3);
    var seed: bv64 := 0;
    var i := 0;
    while i < k { seed := seed + 1; i := i + 1; }
    var acc: bv64 := 0;
    while k > 0 {
      k := k - 1;
      seed := seed - 1;
      acc := acc * 17 + Check(Make(seed, depth));
    }
    print if depth > 0 then ", " else "", acc as nat;
    depth := depth + 4;
  }
  print "] ", Check(long) as nat, "\n";
}

// ---- the red-black map

datatype Color = Red | Black
datatype Map = Tip | Bin(color: Color, l: Map, k: nat, v: bool, r: Map)

function Fold<S>(f: (nat, bool, S) -> S, t: Map, acc: S): S {
  match t
  case Tip => acc
  case Bin(_, l, k, v, r) => Fold(f, r, f(k, v, Fold(f, l, acc)))
}

function Balance1(kv: nat, vv: bool, t: Map, n: Map): Map {
  match n
  case Bin(_, Bin(Red, l, kx, vx, r1), ky, vy, r2) => Bin(Red, Bin(Black, l, kx, vx, r1), ky, vy, Bin(Black, r2, kv, vv, t))
  case Bin(_, l1, ky, vy, Bin(Red, l2, kx, vx, r)) => Bin(Red, Bin(Black, l1, ky, vy, l2), kx, vx, Bin(Black, r, kv, vv, t))
  case Bin(_, l, ky, vy, r) => Bin(Black, Bin(Red, l, ky, vy, r), kv, vv, t)
  case Tip => Tip
}

function Balance2(t: Map, kv: nat, vv: bool, n: Map): Map {
  match n
  case Bin(_, Bin(Red, l, kx, vx, r1), ky, vy, r2) => Bin(Red, Bin(Black, t, kv, vv, l), kx, vx, Bin(Black, r1, ky, vy, r2))
  case Bin(_, l1, ky, vy, Bin(Red, l2, kx, vx, r2)) => Bin(Red, Bin(Black, t, kv, vv, l1), ky, vy, Bin(Black, l2, kx, vx, r2))
  case Bin(_, l, ky, vy, r) => Bin(Black, t, kv, vv, Bin(Red, l, ky, vy, r))
  case Tip => Tip
}

function IsRed(t: Map): bool { t.Bin? && t.color.Red? }

function Ins(t: Map, kx: nat, vx: bool): Map {
  match t
  case Tip => Bin(Red, Tip, kx, vx, Tip)
  case Bin(Red, a, ky, vy, b) =>
    if kx < ky then Bin(Red, Ins(a, kx, vx), ky, vy, b)
    else if ky < kx then Bin(Red, a, ky, vy, Ins(b, kx, vx))
    else Bin(Red, a, kx, vx, b)
  case Bin(Black, a, ky, vy, b) =>
    if kx < ky then
      if IsRed(a) then Balance1(ky, vy, b, Ins(a, kx, vx)) else Bin(Black, Ins(a, kx, vx), ky, vy, b)
    else if ky < kx then
      if IsRed(b) then Balance2(a, ky, vy, Ins(b, kx, vx)) else Bin(Black, a, ky, vy, Ins(b, kx, vx))
    else Bin(Black, a, kx, vx, b)
}

function Insert(t: Map, k: nat, v: bool): Map {
  if IsRed(t) then
    match Ins(t, k, v)
    case Bin(_, l, k, v, r) => Bin(Black, l, k, v, r)
    case Tip => Tip
  else Ins(t, k, v)
}

function Hash(t: Map): nat { Fold<nat>((k: nat, v: bool, r: nat) => (r * 31 + k) % 1000000007, t, 0) }

method Rbmap(n: nat) {
  var t := Tip;
  var i := n;
  while i > 0 {
    i := i - 1;
    t := Insert(t, (i * 7919 + 13) % 1000003, i % 10 == 0);
  }
  print Fold<nat>((k: nat, v: bool, r: nat) => if v then r + 1 else r, t, 0), " ", Hash(t), "\n";
}

function Leftmost(t: Map, k: nat): nat {
  match t
  case Tip => k
  case Bin(_, l, k, _, _) => Leftmost(l, k)
}

method RbmapShared(n: nat) {
  var t := Tip;
  var kept: List<Map> := Nil;
  var i := n;
  while i > 0 {
    i := i - 1;
    t := Insert(t, (i * 7919 + 13) % 1000003, i % 10 == 0);
    if i % 5 == 0 { kept := Cons(t, kept); }
  }
  kept := Cons(t, kept);
  var length, firsts := 0, 0;
  while kept.Cons?
    decreases kept
  {
    length := length + 1;
    firsts := (firsts * 31 + Leftmost(kept.head, 0)) % 1000000007;
    kept := kept.tail;
  }
  print length, " ", Hash(t), " ", firsts, "\n";
}

// ---- deriv

datatype Expr = Val(n: int) | Var(name: string) | Add(a: Expr, b: Expr) | Mul(a: Expr, b: Expr) | Pow(a: Expr, b: Expr) | Ln(a: Expr)

function Pown(n: int, a: int, acc: int): int
  decreases if n < 0 then 0 else n
{ if n <= 0 then acc else Pown(n - 1, a, acc * a) }

method Plus(f: Expr, g: Expr) returns (e: Expr)
  decreases *
{
  match (f, g) {
    case (Val(n), Val(m)) => e := Val(n + m);
    case _ =>
      if f == Val(0) { e := g; }
      else if g == Val(0) { e := f; }
      else if g.Val? { e := Plus(g, f); }
      else if f.Val? && g.Add? && g.a.Val? { e := Plus(Val(f.n + g.a.n), g.b); }
      else if g.Add? && g.a.Val? { var h := Plus(f, g.b); e := Plus(g.a, h); }
      else if f.Add? { var h := Plus(f.b, g); e := Plus(f.a, h); }
      else { e := Add(f, g); }
  }
}

method Times(f: Expr, g: Expr) returns (e: Expr)
  decreases *
{
  match (f, g) {
    case (Val(n), Val(m)) => e := Val(n * m);
    case _ =>
      if f == Val(0) || g == Val(0) { e := Val(0); }
      else if f == Val(1) { e := g; }
      else if g == Val(1) { e := f; }
      else if g.Val? { e := Times(g, f); }
      else if f.Val? && g.Mul? && g.a.Val? { e := Times(Val(f.n * g.a.n), g.b); }
      else if g.Mul? && g.a.Val? { var h := Times(f, g.b); e := Times(g.a, h); }
      else if f.Mul? { var h := Times(f.b, g); e := Times(f.a, h); }
      else { e := Mul(f, g); }
  }
}

function Power(f: Expr, g: Expr): Expr {
  if f.Val? && g.Val? then Val(Pown(g.n, f.n, 1))
  else if g.Val? && g.n == 0 then Val(1)
  else if g.Val? && g.n == 1 then f
  else if f.Val? && f.n == 0 then Val(0)
  else Pow(f, g)
}

function Log(f: Expr): Expr { if f.Val? && f.n == 1 then Val(0) else Ln(f) }

method D(x: string, e: Expr) returns (r: Expr)
  decreases *
{
  match e {
    case Val(_) => r := Val(0);
    case Var(y) => r := if x == y then Val(1) else Val(0);
    case Add(f, g) => var df := D(x, f); var dg := D(x, g); r := Plus(df, dg);
    case Mul(f, g) =>
      var dg := D(x, g); var l := Times(f, dg);
      var df := D(x, f); var m := Times(g, df);
      r := Plus(l, m);
    case Pow(f, g) =>
      var df := D(x, f); var gdf := Times(g, df); var l := Times(gdf, Power(f, Val(-1)));
      var dg := D(x, g); var m := Times(Log(f), dg);
      var s := Plus(l, m);
      r := Times(Power(f, g), s);
    case Ln(f) => var df := D(x, f); r := Times(df, Power(f, Val(-1)));
  }
}

function Count(e: Expr): nat {
  match e
  case Val(_) => 1
  case Var(_) => 1
  case Add(f, g) => Count(f) + Count(g)
  case Mul(f, g) => Count(f) + Count(g)
  case Pow(f, g) => Count(f) + Count(g)
  case Ln(f) => Count(f)
}

method Deriv(n: nat)
  decreases *
{
  var f := Pow(Var("x"), Var("x"));
  var sizes: List<nat> := Nil;
  var i := 0;
  while i < n
    decreases *
  {
    f := D("x", f);
    sizes := Cons(Count(f), sizes);
    i := i + 1;
  }
  print "[";
  var first := true;
  while sizes.Cons?
    decreases sizes
  {
    print if first then "" else ", ", sizes.head;
    first := false;
    sizes := sizes.tail;
  }
  print "]\n";
}

// ---- const_fold

datatype Term = V(i: nat) | N(n: nat) | Sum(a: Term, b: Term) | Prod(a: Term, b: Term)

function Mk(n: nat, v: nat): Term {
  if n == 0 then if v == 0 then V(1) else N(v)
  else Sum(Mk(n - 1, v + 1), Mk(n - 1, if v == 0 then 0 else v - 1))
}

function AppendAdd(a: Term, c: Term): Term {
  match a
  case Sum(a, b) => Sum(a, AppendAdd(b, c))
  case _ => Sum(a, c)
}

function AppendMul(a: Term, c: Term): Term {
  match a
  case Prod(a, b) => Prod(a, AppendMul(b, c))
  case _ => Prod(a, c)
}

function Reassoc(e: Term): Term {
  match e
  case Sum(a, b) => AppendAdd(Reassoc(a), Reassoc(b))
  case Prod(a, b) => AppendMul(Reassoc(a), Reassoc(b))
  case _ => e
}

function FoldTerm(e: Term): Term {
  match e
  case Sum(a, b) => (
    match (FoldTerm(a), FoldTerm(b))
    case (N(x), N(y)) => N(x + y)
    case (N(x), Sum(e, N(y))) => Sum(N(x + y), e)
    case (N(x), Sum(N(y), e)) => Sum(N(x + y), e)
    case (x, y) => Sum(x, y))
  case Prod(a, b) => (
    match (FoldTerm(a), FoldTerm(b))
    case (N(x), N(y)) => N(x * y)
    case (N(x), Prod(e, N(y))) => Prod(N(x * y), e)
    case (N(x), Prod(N(y), e)) => Prod(N(x * y), e)
    case (x, y) => Prod(x, y))
  case _ => e
}

function Eval(e: Term): nat {
  match e
  case V(_) => 0
  case N(n) => n
  case Sum(a, b) => Eval(a) + Eval(b)
  case Prod(a, b) => Eval(a) * Eval(b)
}

method ConstFold(n: nat) {
  var e := Mk(n, 1);
  print Eval(e), " ", Eval(FoldTerm(Reassoc(e))), "\n";
}

// ---- qsort

method Partition(a: array<bv32>, lo: long, hi: long) returns (m: long)
  requires 0 <= lo < hi && hi as int < a.Length
  modifies a
  ensures lo <= m <= hi
{
  var pivot := a[hi];
  var i, j := lo, lo;
  while j < hi
    invariant lo <= i <= j <= hi
    decreases hi - j
  {
    if a[j] < pivot {
      a[i], a[j] := a[j], a[i];
      i := i + 1;
    }
    j := j + 1;
  }
  a[i], a[hi] := a[hi], a[i];
  return i;
}

method Sort(a: array<bv32>, lo: long, hi: long)
  requires 0 <= lo && -1 <= hi && hi as int < a.Length && a.Length < 0x1000_0000_0000_0000
  requires lo <= hi + 1 + 1
  modifies a
  decreases if hi < lo then 0 else hi as int - lo as int + 1
{
  if lo < hi {
    var mid := (lo + hi) / 2;
    if a[mid] < a[lo] { a[lo], a[mid] := a[mid], a[lo]; }
    if a[hi] < a[lo] { a[lo], a[hi] := a[hi], a[lo]; }
    if a[mid] < a[hi] { a[mid], a[hi] := a[hi], a[mid]; }
    var m := Partition(a, lo, hi);
    Sort(a, lo, m - 1);
    Sort(a, m + 1, hi);
  }
}

method Qsort(n: nat)
  requires 0 < n < 0x1000_0000_0000_0000
{
  var a := new bv32[n];
  var s: bv32 := 42;
  var i: long := 0;
  while i < n as long
    invariant 0 <= i
  {
    a[i] := s;
    s := s * 1664525 + 1013904223;
    i := i + 1;
  }
  Sort(a, 0, n as long - 1);
  var ordered, hash: bv64 := true, 7;
  i := 0;
  while i < n as long
    invariant 0 <= i
  {
    if i + 1 < n as long && a[i] > a[i + 1] { ordered := false; }
    hash := hash * 31 + a[i] as bv64;
    i := i + 1;
  }
  print ordered, " ", hash as nat, "\n";
}

// ---- array_shared

method ArrayShared(n: nat)
  requires n < 0x1000_0000_0000_0000
{
  var base: seq<nat> := seq(1000, i requires 0 <= i < 1000 => i);
  var acc: nat := 1;
  var left: long := n as long;
  while left > 0
    invariant 0 <= left
  {
    left := left - 1;
    var i := left % 1000;
    var changed := base[i as int := acc % 1000];
    acc := (acc * 31 + changed[i] + changed[(i + 1) % 1000] + base[i]) % 1000000007;
  }
  print acc, "\n";
}

// ---- numbers

method NatSmall(n: nat)
  decreases *
{
  var acc: nat := 0;
  var i := n;
  while i > 0
    decreases *
  {
    var k: nat := i;
    while k > 1
      decreases *
    {
      if k % 2 == 0 { k := k / 2; } else { k := 3 * k + 1; }
      acc := acc + 1;
    }
    i := i - 1;
  }
  print acc, "\n";
}

// The same on the machine's integers. That no number on the way outgrows them is not proved, since
// nobody knows how far the numbers go; it is checked at every step that could.
method NatSmallBounded(n: nat)
  requires n < 0x1000_0000_0000_0000
  decreases *
{
  var acc: long := 0;
  var i: long := n as long;
  while i > 0
    decreases *
  {
    var k := i;
    while k > 1
      decreases *
    {
      if k % 2 == 0 { k := k / 2; }
      else {
        expect k < 0x2000_0000_0000_0000, "the number is too large";
        k := 3 * k + 1;
      }
      expect acc < 0x7000_0000_0000_0000, "the count is too large";
      acc := acc + 1;
    }
    i := i - 1;
  }
  print acc, "\n";
}

method DigitSum(n: nat) returns (acc: nat) {
  acc := 0;
  var m := n;
  while m > 0 {
    acc := (acc * 31 + m % 1000000007) % 998244353;
    m := m / 1000000007;
  }
}

method Digits(n: nat) returns (s: string) {
  if n < 10 { return [n as char + '0']; }
  var m := n;
  var small: List<char> := Nil;
  // Taken off in pieces of 18 digits, so that the big divisions are few.
  while m >= 1000000000000000000 {
    var piece := m % 1000000000000000000;
    m := m / 1000000000000000000;
    var k := 0;
    while k < 18 {
      small := Cons((piece % 10) as char + '0', small);
      piece := piece / 10;
      k := k + 1;
    }
  }
  while m > 0 {
    small := Cons((m % 10) as char + '0', small);
    m := m / 10;
  }
  s := [];
  while small.Cons?
    decreases small
  {
    s := s + [small.head];
    small := small.tail;
  }
}

method NatBig(n: nat) {
  var f: nat := 1;
  var i := n;
  while i > 0 { f := f * i; i := i - 1; }
  var g, next: nat := 0, 1;
  i := 0;
  while i < 20 * n { g, next := next, g + next; i := i + 1; }
  var a := DigitSum(f);
  var b := DigitSum(g);
  var text := Digits(f * g);
  print a, " ", b, " ", |text|, " ", if g == 0 then f * f % 1000000007 else f * f % g % 1000000007, "\n";
}

method Uint64Loop(n: nat)
  requires n < 0x1000_0000_0000_0000
{
  var s: bv64, h: bv64 := 88172645463325252, 14695981039346656037;
  var left: long := n as long;
  while left > 0
    invariant 0 <= left
  {
    left := left - 1;
    s := s ^ (s >> 12);
    s := s ^ (s << 25);
    s := s ^ (s >> 27);
    h := (h ^ (s * 2685821657736338717)) * 1099511628211;
    h := (h << 23) | (h >> 41);
  }
  print h as nat, "\n";
}

// ---- bytes and text: UTF-8 bytes, in buffers that grow

class Buffer {
  var data: array<bv8>
  var size: long
  ghost predicate Valid()
    reads this
  { 0 <= size && size as int <= data.Length && 0 < data.Length < 0x1000_0000_0000_0000 }

  constructor (capacity: nat)
    requires 0 < capacity < 0x1000_0000_0000_0000
    ensures Valid() && size == 0 && fresh(data)
  {
    data := new bv8[capacity](_ => 0);
    size := 0;
  }

  method Push(b: bv8)
    requires Valid()
    modifies this, data
    ensures Valid() && (fresh(data) || data == old(data))
  {
    if size as int == data.Length {
      expect data.Length < 0x0800_0000_0000_0000, "the buffer is too large";
      var more := new bv8[2 * data.Length](_ => 0);
      var i: long := 0;
      while i < size
        invariant 0 <= i <= size && Valid() && size as int == data.Length && more.Length == 2 * data.Length && fresh(more)
        invariant data == old(data)
      { more[i] := data[i]; i := i + 1; }
      data := more;
    }
    data[size] := b;
    size := size + 1;
  }

  method PushAll(s: seq<bv8>)
    requires Valid() && |s| < 0x1000_0000_0000_0000
    modifies this, data
    ensures Valid() && (fresh(data) || data == old(data))
  {
    var i: long := 0;
    while i < |s| as long
      invariant 0 <= i <= |s| as long && Valid() && (fresh(data) || data == old(data))
    { Push(s[i]); i := i + 1; }
  }

  method PushNumber(n: nat)
    requires Valid()
    modifies this, data
    ensures Valid() && (fresh(data) || data == old(data))
    decreases n
  {
    if n >= 10 { PushNumber(n / 10); }
    Push(48 + (n % 10) as bv8);
  }
}

method Bytearray(n: nat)
  requires 0 < n < 0x1000_0000_0000_0000
{
  var b := new bv8[n];
  var s: bv64 := 1;
  var i: long := 0;
  while i < n as long
    invariant 0 <= i <= n as long
  {
    b[i] := (s >> 56) as bv8;
    s := s * 6364136223846793005 + 1442695040888963407;
    i := i + 1;
  }
  var low: bv8 := (n % 256) as bv8;
  while i > 0
    invariant 0 <= i <= n as long
  {
    i := i - 1;
    low := low - 1;
    b[i] := b[i] ^ low;
  }
  var h: bv64 := 14695981039346656037;
  while i < n as long
    invariant 0 <= i <= n as long
  {
    h := (h ^ (b[i] as bv64)) * 1099511628211;
    i := i + 1;
  }
  print n, " ", h as nat, "\n";
}

// The character at i of UTF-8 of one and two bytes, which is all these texts hold, and its length.
method Decode(a: array<bv8>, size: long, i: long) returns (c: bv64, bytes: long)
  requires 0 <= i < size && size as int <= a.Length
  ensures 1 <= bytes <= 2
{
  if a[i] < 128 || i + 1 == size { return a[i] as bv64, 1; }
  return ((a[i] & 31) as bv64 << 6) | (a[i + 1] & 63) as bv64, 2;
}

method HashText(a: array<bv8>, size: long) returns (h: bv64)
  requires 0 <= size && size as int <= a.Length < 0x1000_0000_0000_0000
{
  h := 7;
  var i: long := 0;
  while i < size
    invariant 0 <= i <= size + 1
    decreases size as int - i as int
  {
    var c, bytes := Decode(a, size, i);
    h := h * 31 + c;
    i := i + bytes;
  }
}

// a[lo..hi], copied alone: compiled to C#, the expression itself first copies all of `a`.
method Slice(a: array<bv8>, lo: long, hi: long) returns (s: seq<bv8>)
  requires 0 <= lo <= hi && hi as int <= a.Length
{
  var piece := new bv8[hi - lo](_ => 0);
  var i: long := 0;
  while i < hi - lo
    invariant 0 <= i <= hi - lo
  { piece[i] := a[lo + i]; i := i + 1; }
  s := piece[..];
}

method Strings(n: nat)
  requires n < 0x1000_0000_0000_0000
{
  var text := new Buffer(16);
  var left := n;
  while left > 0
    invariant text.Valid() && fresh(text) && fresh(text.data)
  {
    left := left - 1;
    text.PushNumber(left * 7919 % 100003);
    text.Push(32);
    if left % 3 == 0 { text.Push(195); text.Push(169); }
  }
  // The words are pieces of the text, as slices are in the other languages' libraries.
  var words: List<seq<bv8>> := Nil;
  var i: long, start: long := 0, 0;
  while i < text.size
    invariant 0 <= start <= i <= text.size
    invariant text.Valid()
    decreases text.size - i
  {
    if text.data[i] == 32 {
      var word := Slice(text.data, start, i);
      words := Cons(word, words);
      start := i + 1;
    }
    i := i + 1;
  }
  var final := Slice(text.data, start, text.size);
  words := Cons(final, words);
  var back: List<seq<bv8>> := Nil;
  while words.Cons?
    decreases words
  { back := Cons(words.head, back); words := words.tail; }
  var count, sum: nat := 0, 0;
  var joined := new Buffer(16);
  ghost var written := text.data;
  while back.Cons?
    invariant joined.Valid() && fresh(joined) && fresh(joined.data)
    invariant text.Valid() && text.data == written && joined != text && joined.data != written
    decreases back
  {
    var w := back.head;
    expect |w| < 0x1000_0000_0000_0000;
    var number: nat, length: nat, digits, k: long := 0, 0, true, 0;
    while k < |w| as long
      invariant 0 <= k <= |w| as long
    {
      if 48 <= w[k] <= 57 { number := number * 10 + (w[k] - 48) as nat; } else { digits := false; }
      if w[k] & 192 != 128 { length := length + 1; }
      k := k + 1;
    }
    sum := sum + if digits && length > 0 then number else length;
    if count > 0 { joined.Push(45); }
    joined.PushAll(w);
    count := count + 1;
    back := back.tail;
  }
  var hash := HashText(text.data, text.size);
  var dashes := 0;
  i := 0;
  while i < joined.size
    invariant 0 <= i <= joined.size
  { if joined.data[i] == 45 { dashes := dashes + 1; } i := i + 1; }
  print count, " ", sum, " ", hash as nat, " ", joined.size, " ", dashes, "\n";
}

// ---- closures

// Named, since Dafny 4.11's verifier fails on a shift inside a lambda.
function Mix(x: bv64, c: bv64): bv64 { x ^ (c << 7) }
function Shift(x: bv64, c: bv64): bv64 { (x >> 3) + c }

function Table(k: bv64, i: nat): List<bv64 -> bv64>
  requires i <= 16
  decreases 16 - i
{
  if i == 16 then Nil else
    var c := (i as bv64) + k;
    var f: bv64 -> bv64 :=
      if i % 4 == 0 then (x: bv64) => x + c
      else if i % 4 == 1 then (x: bv64) => x * (2 * c + 1)
      else if i % 4 == 2 then (x: bv64) => Mix(x, c)
      else (x: bv64) => Shift(x, c);
    Cons(f, Table(k, i + 1))
}

function Compose(fs: List<bv64 -> bv64>, f: bv64 -> bv64): bv64 -> bv64 {
  match fs
  case Nil => f
  case Cons(g, rest) => Compose(rest, (x: bv64) => g(f(x)))
}

method Closures(n: nat)
  requires n < 0x1_0000_0000_0000_0000
{
  var x: bv64 := 1;
  var k: bv64 := n as bv64;
  var left := n;
  while left > 0 {
    left := left - 1;
    k := k - 1;
    x := Compose(Table(k, 0), (y: bv64) => y)(x);
  }
  print x as nat, "\n";
}

// ---- json

datatype Value = Null | Bool(b: bool) | Num(n: int) | Str(s: seq<bv8>) | Arr(items: List<Value>) | Obj(fields: List<(seq<bv8>, Value)>)

function Ascii(s: string): seq<bv8>
  requires forall i | 0 <= i < |s| :: s[i] < 128 as char
{ seq(|s|, i requires 0 <= i < |s| => s[i] as bv8) }

datatype Keys = Keys(id: seq<bv8>, delta: seq<bv8>, name: seq<bv8>, live: seq<bv8>, tags: seq<bv8>, alpha: seq<bv8>, record: seq<bv8>, end: seq<bv8>)

method DigitsOf(n: nat) returns (s: seq<bv8>) {
  s := if n == 0 then [48] else [];
  var m := n;
  while m > 0 { s := [48 + (m % 10) as bv8] + s; m := m / 10; }
}

method Record(n: nat, k: Keys) returns (v: Value) {
  var digits := DigitsOf(n);
  v := Obj(Cons((k.id, Num(n)), Cons((k.delta, Num(500 - n * 7919 % 1000)),
       Cons((k.name, Str(k.record + digits + k.end)), Cons((k.live, Bool(n % 2 == 0)),
       Cons((k.tags, Arr(Cons(Str(k.alpha), Cons(Null, Cons(Num(n * n), Nil))))), Nil))))));
}

method Escape(s: seq<bv8>, out: Buffer)
  requires out.Valid()
  modifies out, out.data
  ensures out.Valid() && (fresh(out.data) || out.data == old(out.data))
{
  expect |s| < 0x1000_0000_0000_0000;
  out.Push(34);
  var i: long := 0;
  while i < |s| as long
    invariant 0 <= i <= |s| as long && out.Valid() && (fresh(out.data) || out.data == old(out.data))
  {
    var c := s[i];
    if c == 34 { out.Push(92); out.Push(34); }
    else if c == 92 { out.Push(92); out.Push(92); }
    else if c == 10 { out.Push(92); out.Push(110); }
    else { out.Push(c); }
    i := i + 1;
  }
  out.Push(34);
}

method Print(v: Value, out: Buffer)
  requires out.Valid()
  modifies out, out.data
  ensures out.Valid() && (fresh(out.data) || out.data == old(out.data))
  decreases v
{
  match v {
    case Null => out.PushAll([110, 117, 108, 108]);
    case Bool(b) => out.PushAll(if b then [116, 114, 117, 101] else [102, 97, 108, 115, 101]);
    case Num(n) => if n < 0 { out.Push(45); out.PushNumber(-n); } else { out.PushNumber(n); }
    case Str(s) => Escape(s, out);
    case Arr(items) =>
      out.Push(91);
      var rest, first := items, true;
      while rest.Cons?
        invariant rest == items || rest < items
        invariant out.Valid() && (fresh(out.data) || out.data == old(out.data))
        decreases rest
      {
        if !first { out.Push(44); }
        first := false;
        Print(rest.head, out);
        rest := rest.tail;
      }
      out.Push(93);
    case Obj(fields) =>
      out.Push(123);
      var rest, first := fields, true;
      while rest.Cons?
        invariant rest == fields || rest < fields
        invariant out.Valid() && (fresh(out.data) || out.data == old(out.data))
        decreases rest
      {
        if !first { out.Push(44); }
        first := false;
        Escape(rest.head.0, out);
        out.Push(58);
        Print(rest.head.1, out);
        rest := rest.tail;
      }
      out.Push(125);
  }
}

datatype Parsed<T> = Ok(value: T, next: long) | Wrong(at: long)

class Parser {
  const b: array<bv8>
  const size: long
  ghost predicate Valid() { 0 <= size && size as int <= b.Length < 0x1000_0000_0000_0000 }

  constructor (b: array<bv8>, size: long)
    requires 0 <= size && size as int <= b.Length < 0x1000_0000_0000_0000
    ensures Valid()
  { this.b := b; this.size := size; }

  function At(i: long): bv8
    requires Valid() && 0 <= i
    reads this, b
  { if i < size then b[i] else 0 }

  method Number(start: long) returns (n: nat, i: long)
    requires Valid() && 0 <= start <= size + 1
    ensures 0 <= i <= size + 1
  {
    n, i := 0, start;
    while i < size && 48 <= b[i] <= 57
      invariant 0 <= i <= size + 1
      decreases size + 1 - i
    { n := n * 10 + (b[i] - 48) as nat; i := i + 1; }
  }

  method ValidUtf8(a: array<bv8>, n: long) returns (valid: bool)
    requires 0 <= n && n as int <= a.Length < 0x1000_0000_0000_0000
  {
    var i: long := 0;
    while i < n
      invariant 0 <= i
      decreases n as int - i as int
    {
      var c := a[i];
      var need: long := if c < 128 then 0 else if 194 <= c < 224 then 1 else if 224 <= c < 240 then 2 else if 240 <= c < 245 then 3 else 4;
      if need == 4 || i + need >= n { return false; }
      var k: long := 1;
      while k <= need
        invariant 1 <= k
        decreases need as int + 1 - k as int
      { if a[i + k] & 192 != 128 { return false; } k := k + 1; }
      if (c == 224 && a[i + 1] < 160) || (c == 237 && a[i + 1] >= 160) || (c == 240 && a[i + 1] < 144) || (c == 244 && a[i + 1] >= 144) { return false; }
      i := i + need + 1;
    }
    return true;
  }

  method Text(start: long) returns (r: Parsed<seq<bv8>>)
    requires Valid() && 0 <= start <= size + 1
    ensures r.Ok? ==> 0 <= r.next <= size
  {
    var out := new Buffer(16);
    var i := start;
    while i < size && b[i] != 34
      invariant 0 <= i <= size + 1 && out.Valid() && fresh(out) && fresh(out.data)
      decreases size + 1 - i
    {
      if b[i] == 92 {
        var e := At(i + 1);
        if e == 110 { out.Push(10); }
        else if e == 34 || e == 92 { out.Push(e); }
        else { return Wrong(i); }
        i := i + 2;
      } else { out.Push(b[i]); i := i + 1; }
    }
    if i >= size { return Wrong(i); }
    var valid := ValidUtf8(out.data, out.size);
    if !valid { return Wrong(i); }
    return Ok(out.data[..out.size], i + 1);
  }

  method Word(i: long, w: seq<bv8>, v: Value) returns (r: Parsed<Value>)
    requires Valid() && 0 <= i <= size && |w| < 8
    ensures r.Ok? ==> 0 <= r.next <= size
  {
    if i as int + |w| > size as int { return Wrong(i); }
    var k: long := 0;
    while k < |w| as long
      invariant 0 <= k
    { if b[i + k] != w[k] { return Wrong(i); } k := k + 1; }
    return Ok(v, i + |w| as long);
  }

  method Value(i: long) returns (r: Parsed<Value>)
    requires Valid() && 0 <= i <= size
    ensures r.Ok? ==> 0 <= r.next <= size + 1
    decreases *
  {
    var c := At(i);
    if c == 34 {
      var s := Text(i + 1);
      r := if s.Ok? then Ok(Str(s.value), s.next) else Wrong(s.at);
    } else if c == 91 {
      if At(i + 1) == 93 { r := Ok(Arr(Nil), i + 2); } else { r := Items(i + 1); }
    } else if c == 123 {
      if At(i + 1) == 125 { r := Ok(Obj(Nil), i + 2); } else { r := Fields(i + 1); }
    } else if c == 45 {
      var n, j := Number(i + 1);
      var m: int := n;
      r := Ok(Num(-m), j);
    } else if 48 <= c <= 57 {
      var n, j := Number(i);
      r := Ok(Num(n), j);
    } else if c == 110 { r := Word(i, [110, 117, 108, 108], Null); }
    else if c == 116 { r := Word(i, [116, 114, 117, 101], Bool(true)); }
    else { r := Word(i, [102, 97, 108, 115, 101], Bool(false)); }
  }

  method Items(start: long) returns (r: Parsed<Value>)
    requires Valid() && 0 <= start <= size + 1
    ensures r.Ok? ==> 0 <= r.next <= size + 1
    decreases *
  {
    var i := start;
    var acc: List<Value> := Nil;
    while true
      invariant 0 <= i <= size + 1
      decreases *
    {
      if i > size { return Wrong(i); }
      var v := Value(i);
      if v.Wrong? { return Wrong(v.at); }
      acc := Cons(v.value, acc);
      if v.next >= size { return Wrong(v.next); }
      if b[v.next] == 44 { i := v.next + 1; }
      else if b[v.next] == 93 { return Ok(Arr(Reverse(acc, Nil)), v.next + 1); }
      else { return Wrong(v.next); }
    }
  }

  method Fields(start: long) returns (r: Parsed<Value>)
    requires Valid() && 0 <= start <= size + 1
    ensures r.Ok? ==> 0 <= r.next <= size + 1
    decreases *
  {
    var i := start;
    var acc: List<(seq<bv8>, Value)> := Nil;
    while true
      invariant 0 <= i <= size + 1
      decreases *
    {
      if At(i) != 34 { return Wrong(i); }
      var k := Text(i + 1);
      if k.Wrong? { return Wrong(k.at); }
      if At(k.next) != 58 { return Wrong(k.next); }
      var v := Value(k.next + 1);
      if v.Wrong? { return Wrong(v.at); }
      acc := Cons((k.value, v.value), acc);
      if v.next >= size { return Wrong(v.next); }
      if b[v.next] == 44 { i := v.next + 1; }
      else if b[v.next] == 125 { return Ok(Obj(Reverse(acc, Nil)), v.next + 1); }
      else { return Wrong(v.next); }
    }
  }
}

function {:tailrecursion} Reverse<T>(l: List<T>, acc: List<T>): List<T> {
  match l
  case Nil => acc
  case Cons(h, t) => Reverse(t, Cons(h, acc))
}

method Json(n: nat)
  decreases *
{
  var k := Keys(Ascii("id"), Ascii("delta"), Ascii("name"), Ascii("live"), Ascii("tags"), Ascii("alpha"), Ascii("record \""), Ascii("\"\n"));
  var records: List<Value> := Nil;
  var i := n;
  while i > 0 {
    i := i - 1;
    var r := Record(i, k);
    records := Cons(r, records);
  }
  var text := new Buffer(16);
  Print(Arr(records), text);
  var parser := new Parser(text.data, text.size);
  var v := parser.Value(0);
  if v.Wrong? { print "error at ", v.at, "\n"; return; }
  var again := new Buffer(16);
  Print(v.value, again);
  var same := again.size == text.size;
  var j: long := 0;
  while same && j < again.size
    invariant 0 <= j && (same ==> again.size == text.size)
    decreases again.size as int - j as int
  { if again.data[j] != text.data[j] { same := false; } j := j + 1; }
  var h := HashText(again.data, again.size);
  print text.size, " ", v.next, " ", same, " ", h as nat, "\n";
}

// ----

method Main(args: seq<string>)
  decreases *
{
  expect |args| == 3, "usage: bench-dafny PROGRAM SIZE";
  var n: nat, i: nat := 0, 0;
  while i < |args[2]| {
    expect '0' <= args[2][i] <= '9', "the size is a number";
    var digit: nat := args[2][i] as int - 48;
    n := n * 10 + digit;
    i := i + 1;
  }
  expect 0 < n < 0x1000_0000_0000_0000, "the size is out of range";
  match args[1] {
    case "empty" => print n, "\n";
    case "binarytrees" => Binarytrees(n);
    case "rbmap" => Rbmap(n);
    case "rbmap_shared" => RbmapShared(n);
    case "deriv" => Deriv(n);
    case "const_fold" => ConstFold(n);
    case "qsort" => Qsort(n);
    case "array_shared" => ArrayShared(n);
    case "nat_small" => NatSmall(n);
    case "nat_small_bounded" => NatSmallBounded(n);
    case "nat_big" => NatBig(n);
    case "uint64_loop" => Uint64Loop(n);
    case "strings" => Strings(n);
    case "bytearray" => Bytearray(n);
    case "closures" => Closures(n);
    case "json" => Json(n);
    case _ => expect false, "no such program";
  }
}
