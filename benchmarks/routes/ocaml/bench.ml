(* The benchmark programs in OCaml, what Rocq extracts to. Written by hand and not extracted:
   algebraic types, recursion and values that do not change, as extraction gives, with OCaml's
   int for Nat, Int64 for the 64-bit integers, zarith for the big numbers, and arrays changed in
   place only where the Lean program's are. *)

module Binarytrees = struct
  type tree = Leaf of int64 | Node of tree * tree

  let rec make seed d =
    if d = 0 then Leaf seed
    else
      let twice = Int64.mul 2L seed in
      let l = make twice (d - 1) in
      Node (l, make (Int64.add twice 1L) (d - 1))

  let rec check = function
    | Leaf v -> v
    | Node (l, r) ->
      Int64.logxor (Int64.mul (check l) 31L) (Int64.add (check r) 0x9E3779B97F4A7C15L)

  let rec rounds depth k acc =
    if k = 0 then acc
    else
      rounds depth (k - 1)
        (Int64.add (Int64.mul acc 17L) (check (make (Int64.of_int (k - 1)) depth)))

  let run n =
    let long = make 1L n in
    let totals =
      List.init ((n / 4) + 1) (fun i -> rounds (4 * i) (1 lsl (n - (4 * i) + 3)) 0L) in
    Printf.sprintf "[%s] %Lu" (String.concat ", " (List.map (Printf.sprintf "%Lu") totals)) (check long)
end

module Redblack = struct
  type color = Red | Black
  type tree = Leaf | Node of color * tree * int * bool * tree

  let rec fold f t acc =
    match t with
    | Leaf -> acc
    | Node (_, l, k, v, r) -> fold f r (f k v (fold f l acc))

  let balance1 kv vv t n =
    match n with
    | Node (_, Node (Red, l, kx, vx, r1), ky, vy, r2) ->
      Node (Red, Node (Black, l, kx, vx, r1), ky, vy, Node (Black, r2, kv, vv, t))
    | Node (_, l1, ky, vy, Node (Red, l2, kx, vx, r)) ->
      Node (Red, Node (Black, l1, ky, vy, l2), kx, vx, Node (Black, r, kv, vv, t))
    | Node (_, l, ky, vy, r) -> Node (Black, Node (Red, l, ky, vy, r), kv, vv, t)
    | Leaf -> Leaf

  let balance2 t kv vv n =
    match n with
    | Node (_, Node (Red, l, kx, vx, r1), ky, vy, r2) ->
      Node (Red, Node (Black, t, kv, vv, l), kx, vx, Node (Black, r1, ky, vy, r2))
    | Node (_, l1, ky, vy, Node (Red, l2, kx, vx, r2)) ->
      Node (Red, Node (Black, t, kv, vv, l1), ky, vy, Node (Black, l2, kx, vx, r2))
    | Node (_, l, ky, vy, r) -> Node (Black, t, kv, vv, Node (Red, l, ky, vy, r))
    | Leaf -> Leaf

  let is_red = function Node (Red, _, _, _, _) -> true | _ -> false

  let rec ins t kx vx =
    match t with
    | Leaf -> Node (Red, Leaf, kx, vx, Leaf)
    | Node (Red, a, ky, vy, b) ->
      if kx < ky then Node (Red, ins a kx vx, ky, vy, b)
      else if ky < kx then Node (Red, a, ky, vy, ins b kx vx)
      else Node (Red, a, kx, vx, b)
    | Node (Black, a, ky, vy, b) ->
      if kx < ky then
        if is_red a then balance1 ky vy b (ins a kx vx) else Node (Black, ins a kx vx, ky, vy, b)
      else if ky < kx then
        if is_red b then balance2 a ky vy (ins b kx vx) else Node (Black, a, ky, vy, ins b kx vx)
      else Node (Black, a, kx, vx, b)

  let set_black = function Node (_, l, k, v, r) -> Node (Black, l, k, v, r) | Leaf -> Leaf
  let insert t k v = if is_red t then set_black (ins t k v) else ins t k v
  let scramble i = ((i * 7919) + 13) mod 1000003
  let hash k _ r = ((r * 31) + k) mod 1000000007
end

module Rbmap = struct
  open Redblack

  let rec build n t = if n = 0 then t else build (n - 1) (insert t (scramble (n - 1)) ((n - 1) mod 10 = 0))

  let run n =
    let t = build n Leaf in
    Printf.sprintf "%d %d" (fold (fun _ v r -> if v then r + 1 else r) t 0) (fold hash t 0)
end

module Rbmap_shared = struct
  open Redblack

  let rec build n t kept =
    if n = 0 then t :: kept
    else
      let i = n - 1 in
      let t = insert t (scramble i) (i mod 10 = 0) in
      build i t (if i mod 5 = 0 then t :: kept else kept)

  let rec leftmost t k = match t with Leaf -> k | Node (_, l, k, _, _) -> leftmost l k

  let run n =
    let kept = build n Leaf [] in
    let last = match kept with t :: _ -> fold hash t 0 | [] -> 0 in
    Printf.sprintf "%d %d %d" (List.length kept) last
      (List.fold_left (fun r t -> ((r * 31) + leftmost t 0) mod 1000000007) 0 kept)
end

module Deriv = struct
  type expr =
    | Val of int
    | Var of string
    | Add of expr * expr
    | Mul of expr * expr
    | Pow of expr * expr
    | Ln of expr

  let rec pown n a acc = if n <= 0 then acc else pown (n - 1) a (acc * a)

  let rec add f g =
    match (f, g) with
    | Val n, Val m -> Val (n + m)
    | Val 0, f -> f
    | f, Val 0 -> f
    | f, Val n -> add (Val n) f
    | Val n, Add (Val m, g) -> add (Val (n + m)) g
    | f, Add (Val n, g) -> add (Val n) (add f g)
    | Add (f, g), h -> add f (add g h)
    | f, g -> Add (f, g)

  let rec mul f g =
    match (f, g) with
    | Val n, Val m -> Val (n * m)
    | Val 0, _ -> Val 0
    | _, Val 0 -> Val 0
    | Val 1, f -> f
    | f, Val 1 -> f
    | f, Val n -> mul (Val n) f
    | Val n, Mul (Val m, f) -> mul (Val (n * m)) f
    | f, Mul (Val n, g) -> mul (Val n) (mul f g)
    | Mul (f, g), h -> mul f (mul g h)
    | f, g -> Mul (f, g)

  let pow f g =
    match (f, g) with
    | Val m, Val n -> Val (pown n m 1)
    | _, Val 0 -> Val 1
    | f, Val 1 -> f
    | Val 0, _ -> Val 0
    | f, g -> Pow (f, g)

  let ln = function Val 1 -> Val 0 | f -> Ln f

  let rec d x = function
    | Val _ -> Val 0
    | Var y -> if String.equal x y then Val 1 else Val 0
    | Add (f, g) -> add (d x f) (d x g)
    | Mul (f, g) -> add (mul f (d x g)) (mul g (d x f))
    | Pow (f, g) ->
      mul (pow f g) (add (mul (mul g (d x f)) (pow f (Val (-1)))) (mul (ln f) (d x g)))
    | Ln f -> mul (d x f) (pow f (Val (-1)))

  let rec count = function
    | Val _ | Var _ -> 1
    | Add (f, g) | Mul (f, g) | Pow (f, g) -> count f + count g
    | Ln f -> count f

  let rec nest n f sizes =
    if n = 0 then sizes
    else
      let f = d "x" f in
      nest (n - 1) f (count f :: sizes)

  let run n =
    let x = Var "x" in
    Printf.sprintf "[%s]" (String.concat ", " (List.map string_of_int (nest n (Pow (x, x)) [])))
end

module Const_fold = struct
  type expr = Var of int | Val of int | Add of expr * expr | Mul of expr * expr

  let rec mk n v =
    if n = 0 then if v = 0 then Var 1 else Val v
    else
      let l = mk (n - 1) (v + 1) in
      Add (l, mk (n - 1) (if v = 0 then 0 else v - 1))

  let rec append_add a c = match a with Add (a, b) -> Add (a, append_add b c) | a -> Add (a, c)
  let rec append_mul a c = match a with Mul (a, b) -> Mul (a, append_mul b c) | a -> Mul (a, c)

  let rec reassoc = function
    | Add (a, b) ->
      let a = reassoc a in
      append_add a (reassoc b)
    | Mul (a, b) ->
      let a = reassoc a in
      append_mul a (reassoc b)
    | e -> e

  let rec fold = function
    | Add (a, b) -> (
      let a = fold a in
      match (a, fold b) with
      | Val x, Val y -> Val (x + y)
      | Val x, Add (e, Val y) -> Add (Val (x + y), e)
      | Val x, Add (Val y, e) -> Add (Val (x + y), e)
      | x, y -> Add (x, y))
    | Mul (a, b) -> (
      let a = fold a in
      match (a, fold b) with
      | Val x, Val y -> Val (x * y)
      | Val x, Mul (e, Val y) -> Mul (Val (x * y), e)
      | Val x, Mul (Val y, e) -> Mul (Val (x * y), e)
      | x, y -> Mul (x, y))
    | e -> e

  let rec eval = function
    | Var _ -> 0
    | Val v -> v
    | Add (a, b) -> eval a + eval b
    | Mul (a, b) -> eval a * eval b

  let run n =
    let e = mk n 1 in
    let before = eval e in
    Printf.sprintf "%d %d" before (eval (fold (reassoc e)))
end

module Qsort = struct
  let swap (a : int array) i j =
    let x = a.(i) in
    a.(i) <- a.(j);
    a.(j) <- x

  let rec partition (a : int array) hi pivot i j =
    if j < hi then
      if a.(j) < pivot then (
        swap a i j;
        partition a hi pivot (i + 1) (j + 1))
      else partition a hi pivot i (j + 1)
    else (
      swap a i hi;
      i)

  let rec sort (a : int array) lo hi =
    if lo < hi then (
      let mid = (lo + hi) / 2 in
      if a.(mid) < a.(lo) then swap a lo mid;
      if a.(hi) < a.(lo) then swap a lo hi;
      if a.(mid) < a.(hi) then swap a mid hi;
      let m = partition a hi a.(hi) lo lo in
      sort a lo (max 0 (m - 1));
      sort a (m + 1) hi)

  let run n =
    let s = ref 42 in
    let a = Array.make n 0 in
    for i = 0 to n - 1 do
      a.(i) <- !s;
      s := ((!s * 1664525) + 1013904223) land 0xFFFFFFFF
    done;
    sort a 0 (n - 1);
    let rec ordered i = i + 1 >= n || (a.(i) <= a.(i + 1) && ordered (i + 1)) in
    let hash = Array.fold_left (fun h x -> Int64.add (Int64.mul h 31L) (Int64.of_int x)) 7L a in
    Printf.sprintf "%b %Lu" (ordered 0) hash
end

module Array_shared = struct
  let rec step base n acc =
    if n = 0 then acc
    else
      let i = (n - 1) mod 1000 in
      let changed = Array.copy base in
      changed.(i) <- acc mod 1000;
      step base (n - 1) (((acc * 31) + changed.(i) + changed.((i + 1) mod 1000) + base.(i)) mod 1000000007)

  let run n = string_of_int (step (Array.init 1000 Fun.id) n 1)
end

module Nat_small = struct
  let rec steps n acc =
    if n <= 1 then acc else if n mod 2 = 0 then steps (n / 2) (acc + 1) else steps ((3 * n) + 1) (acc + 1)

  let rec total n acc = if n = 0 then acc else total (n - 1) (acc + steps n 0)
  let run n = string_of_int (total n 0)
end

module Nat_big = struct
  let rec fact n acc = if n = 0 then acc else fact (n - 1) (Z.mul acc (Z.of_int n))
  let rec fib n a b = if n = 0 then a else fib (n - 1) b (Z.add a b)
  let base = Z.of_int 1000000007

  let rec digit_sum n acc =
    if Z.equal n Z.zero then acc
    else digit_sum (Z.div n base) (((acc * 31) + Z.to_int (Z.rem n base)) mod 998244353)

  let run n =
    let f = fact n Z.one in
    let g = fib (20 * n) Z.zero Z.one in
    Printf.sprintf "%d %d %d %s" (digit_sum f 0) (digit_sum g 0)
      (String.length (Z.to_string (Z.mul f g)))
      (Z.to_string (Z.rem (Z.rem (Z.mul f f) g) base))
end

module Uint64_loop = struct
  let rec loop n s h =
    if n = 0 then h
    else
      let open Int64 in
      let s = logxor s (shift_right_logical s 12) in
      let s = logxor s (shift_left s 25) in
      let s = logxor s (shift_right_logical s 27) in
      let h = mul (logxor h (mul s 2685821657736338717L)) 1099511628211L in
      loop (n - 1) s (logor (shift_left h 23) (shift_right_logical h 41))

  let run n = Printf.sprintf "%Lu" (loop n 88172645463325252L 0xcbf29ce484222325L)
end

module Nbody = struct
  type body = { x : float; y : float; z : float; vx : float; vy : float; vz : float; m : float }

  let pull dt b o =
    let dx = b.x -. o.x and dy = b.y -. o.y and dz = b.z -. o.z in
    let d2 = (dx *. dx) +. (dy *. dy) +. (dz *. dz) +. 0.01 in
    let mag = dt /. (d2 *. sqrt d2) in
    { b with
      vx = b.vx -. (dx *. o.m *. mag);
      vy = b.vy -. (dy *. o.m *. mag);
      vz = b.vz -. (dz *. o.m *. mag) }

  let move dt b = { b with x = b.x +. (dt *. b.vx); y = b.y +. (dt *. b.vy); z = b.z +. (dt *. b.vz) }
  let step dt bodies = List.map (fun b -> move dt (List.fold_left (pull dt) b bodies)) bodies
  let rec steps dt n bodies = if n = 0 then bodies else steps dt (n - 1) (step dt bodies)

  let energy bodies =
    List.fold_left
      (fun e b -> e +. (0.5 *. b.m *. ((b.vx *. b.vx) +. (b.vy *. b.vy) +. (b.vz *. b.vz))))
      0.0 bodies

  let body x y z vx vy vz m = { x; y; z; vx; vy; vz; m }

  let start =
    [ body 0. 0. 0. 0. 0. 0. 39.5;
      body 4.84 (-1.16) (-0.10) 0.6 2.8 (-0.02) 0.037;
      body 8.34 4.12 (-0.4) (-1.01) 1.8 0.008 0.011;
      body 12.89 (-15.11) (-0.22) 1.08 0.86 (-0.01) 0.0017;
      body 15.37 (-25.9) 0.179 0.979 0.594 (-0.034) 0.002 ]

  let run n =
    let final = steps 0.01 n start in
    let bits f = Printf.sprintf "%Lu" (Int64.bits_of_float f) in
    Printf.sprintf "%s [%s]" (bits (energy final)) (String.concat ", " (List.map (fun b -> bits b.x) final))
end

(* The characters of valid UTF-8, one after the other. *)
let fold_chars f acc s =
  let n = String.length s in
  let rec go i acc =
    if i >= n then acc
    else
      let d = String.get_utf_8_uchar s i in
      go (i + Uchar.utf_decode_length d) (f acc (Uchar.to_int (Uchar.utf_decode_uchar d)))
  in
  go 0 acc

let hash_chars s = fold_chars (fun h c -> Int64.add (Int64.mul h 31L) (Int64.of_int c)) 7L s

module Strings = struct
  let rec write n b =
    if n > 0 then (
      let i = n - 1 in
      Buffer.add_string b (string_of_int (i * 7919 mod 100003));
      Buffer.add_string b (if i mod 3 = 0 then " é" else " ");
      write i b)

  let value w =
    if w <> "" && String.for_all (fun c -> c >= '0' && c <= '9') w then int_of_string w
    else fold_chars (fun k _ -> k + 1) 0 w

  let run n =
    let b = Buffer.create 16 in
    write n b;
    let text = Buffer.contents b in
    let words = String.split_on_char ' ' text in
    let sum = List.fold_left (fun acc w -> acc + value w) 0 words in
    let joined = String.concat "-" words in
    Printf.sprintf "%d %d %Lu %d %d" (List.length words) sum (hash_chars text) (String.length joined)
      (fold_chars (fun k c -> if c = 45 then k + 1 else k) 0 joined)
end

module Bytearray = struct
  let rec fill b n i s =
    if i < n then (
      Bytes.unsafe_set b i (Char.unsafe_chr (Int64.to_int (Int64.shift_right_logical s 56)));
      fill b n (i + 1) (Int64.add (Int64.mul s 6364136223846793005L) 1442695040888963407L))

  let rec mask b i =
    if i > 0 then (
      let i = i - 1 in
      Bytes.set b i (Char.unsafe_chr (Char.code (Bytes.get b i) lxor (i land 255)));
      mask b i)

  let rec hash b i h =
    if i < Bytes.length b then
      hash b (i + 1) (Int64.mul (Int64.logxor h (Int64.of_int (Char.code (Bytes.get b i)))) 1099511628211L)
    else h

  let run n =
    let b = Bytes.create n in
    fill b n 0 1L;
    mask b n;
    Printf.sprintf "%d %Lu" n (hash b 0 0xcbf29ce484222325L)
end

module Closures = struct
  let table k =
    List.init 16 (fun i ->
        let c = Int64.add (Int64.of_int i) k in
        match i mod 4 with
        | 0 -> fun x -> Int64.add x c
        | 1 -> fun x -> Int64.mul x (Int64.add (Int64.mul 2L c) 1L)
        | 2 -> fun x -> Int64.logxor x (Int64.shift_left c 7)
        | _ -> fun x -> Int64.add (Int64.shift_right_logical x 3) c)

  let compose fs = List.fold_left (fun f g x -> g (f x)) Fun.id fs
  let rec loop n x = if n = 0 then x else loop (n - 1) (compose (table (Int64.of_int (n - 1))) x)
  let run n = Printf.sprintf "%Lu" (loop n 1L)
end

module Json = struct
  type value =
    | Null
    | Bool of bool
    | Num of int
    | Str of string
    | Arr of value list
    | Obj of (string * value) list

  let record n =
    Obj
      [ ("id", Num n);
        ("delta", Num (500 - (n * 7919 mod 1000)));
        ("name", Str ("record \"" ^ string_of_int n ^ "\"\n"));
        ("live", Bool (n mod 2 = 0));
        ("tags", Arr [ Str "alpha"; Null; Num (n * n) ]) ]

  let rec document n acc = if n = 0 then Arr acc else document (n - 1) (record (n - 1) :: acc)

  let escape s b =
    Buffer.add_char b '"';
    String.iter
      (function
        | '"' -> Buffer.add_string b "\\\""
        | '\\' -> Buffer.add_string b "\\\\"
        | '\n' -> Buffer.add_string b "\\n"
        | c -> Buffer.add_char b c)
      s;
    Buffer.add_char b '"'

  let rec print v b =
    match v with
    | Null -> Buffer.add_string b "null"
    | Bool x -> Buffer.add_string b (if x then "true" else "false")
    | Num n -> Buffer.add_string b (string_of_int n)
    | Str s -> escape s b
    | Arr items ->
      Buffer.add_char b '[';
      List.iteri (fun i v -> if i > 0 then Buffer.add_char b ','; print v b) items;
      Buffer.add_char b ']'
    | Obj fields ->
      Buffer.add_char b '{';
      List.iteri
        (fun i (k, v) ->
          if i > 0 then Buffer.add_char b ',';
          escape k b;
          Buffer.add_char b ':';
          print v b)
        fields;
      Buffer.add_char b '}'

  let ( let* ) = Result.bind
  let at b i = if i < String.length b then String.unsafe_get b i else '\000'

  let rec number b i acc =
    match at b i with '0' .. '9' as c -> number b (i + 1) ((acc * 10) + Char.code c - 48) | _ -> (acc, i)

  let rec string b i acc =
    if i >= String.length b then Error "unterminated string"
    else
      match b.[i] with
      | '"' ->
        let s = Buffer.contents acc in
        if String.is_valid_utf_8 s then Ok (s, i + 1) else Error "invalid UTF-8"
      | '\\' -> (
        match at b (i + 1) with
        | 'n' -> Buffer.add_char acc '\n'; string b (i + 2) acc
        | ('"' | '\\') as e -> Buffer.add_char acc e; string b (i + 2) acc
        | _ -> Error "unknown escape")
      | c -> Buffer.add_char acc c; string b (i + 1) acc

  let word b i w v =
    let n = String.length w in
    let rec go k = k = n || (at b (i + k) = w.[k] && go (k + 1)) in
    if go 0 then Ok (v, i + n) else Error "unexpected byte"

  let rec value b i =
    match at b i with
    | '"' ->
      let* s, i = string b (i + 1) (Buffer.create 16) in
      Ok (Str s, i)
    | '[' -> if at b (i + 1) = ']' then Ok (Arr [], i + 2) else items b (i + 1) []
    | '{' -> if at b (i + 1) = '}' then Ok (Obj [], i + 2) else fields b (i + 1) []
    | '-' ->
      let n, j = number b (i + 1) 0 in
      Ok (Num (-n), j)
    | '0' .. '9' ->
      let n, j = number b i 0 in
      Ok (Num n, j)
    | 'n' -> word b i "null" Null
    | 't' -> word b i "true" (Bool true)
    | _ -> word b i "false" (Bool false)

  and items b i acc =
    match value b i with
    | Error e -> Error e
    | Ok (v, i) -> (
      match at b i with
      | ',' -> items b (i + 1) (v :: acc)
      | ']' -> Ok (Arr (List.rev (v :: acc)), i + 1)
      | _ -> Error "expected , or ]")

  and fields b i acc =
    if at b i <> '"' then Error "expected a key"
    else
      match string b (i + 1) (Buffer.create 16) with
      | Error e -> Error e
      | Ok (k, i) -> (
        if at b i <> ':' then Error "expected :"
        else
          match value b (i + 1) with
          | Error e -> Error e
          | Ok (v, i) -> (
            match at b i with
            | ',' -> fields b (i + 1) ((k, v) :: acc)
            | '}' -> Ok (Obj (List.rev ((k, v) :: acc)), i + 1)
            | _ -> Error "expected , or }"))

  let to_text v =
    let b = Buffer.create 16 in
    print v b;
    Buffer.contents b

  let run n =
    let text = to_text (document n []) in
    match value text 0 with
    | Error e -> "error: " ^ e
    | Ok (v, stop) ->
      let again = to_text v in
      Printf.sprintf "%d %d %b %Lu" (String.length text) stop (String.equal again text) (hash_chars again)
end

let () =
  match Sys.argv with
  | [| _; program; size |] ->
    let n = int_of_string size in
    let run =
      match program with
      | "empty" -> string_of_int
      | "binarytrees" -> Binarytrees.run
      | "rbmap" -> Rbmap.run
      | "rbmap_shared" -> Rbmap_shared.run
      | "deriv" -> Deriv.run
      | "const_fold" -> Const_fold.run
      | "qsort" -> Qsort.run
      | "array_shared" -> Array_shared.run
      | "nat_small" -> Nat_small.run
      | "nat_big" -> Nat_big.run
      | "uint64_loop" -> Uint64_loop.run
      | "nbody" -> Nbody.run
      | "strings" -> Strings.run
      | "bytearray" -> Bytearray.run
      | "closures" -> Closures.run
      | "json" -> Json.run
      | _ -> prerr_endline ("no program " ^ program); exit 2
    in
    print_endline (run n)
  | _ -> prerr_endline "usage: bench-ocaml PROGRAM SIZE"; exit 2
