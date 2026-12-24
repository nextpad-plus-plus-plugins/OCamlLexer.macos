(* sample.ml -- exercises the highlighter's tricky cases *)
(* nested (* comment *) still a comment *)

let rec map f = function
  | [] -> []
  | x :: xs -> f x :: map f xs

module Stack = struct
  type 'a t = { mutable items : 'a list }      (* 'a is a type variable *)
  let create () = { items = [] }
  let push s x = s.items <- x :: s.items
end

let pi = 3.14159
let hex = 0xFF_00
let ch = 'a'           (* a char literal, not a type var *)
let nl = '\n'
let s  = "a \"quoted\" string"
let raw = {|no escapes \n here|}
let tag = `Polymorphic

let () =
  Printf.printf "%d %c %s\n" hex ch (if pi > 3.0 then "big" else "small")
