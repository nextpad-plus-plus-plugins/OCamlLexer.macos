# OCaml Lexer (macOS)

macOS port of Zaneham's **OCaml Lexer** (Apache-2.0) for Nextpad++: real OCaml
language support as an **external lexer** — keyword/comment/string/char/
number/operator/type-variable/module styling with cross-line nested `(* *)`
comments, plus folding (`struct`/`sig`/`object`/`begin`…`end`), claiming
`.ml .mli .mll .mly` (ahead of the weak built-in Caml lexer, after UDLs).

Optional **olint** integration: with an `olint` binary next to the dylib or on
`$PATH`, the plugin lints on open/save (and via **Lint now**), draws severity
squiggles and shows the diagnostic under the mouse as a calltip. Without
olint, linting is silently off — the lexer works regardless. olint is a
separate project and is **not bundled**.

**Requires Nextpad++ 1.1.5 or newer** (external-lexer support; no degraded
mode). Styles: Settings → Style Configurator → OCaml.

## Port notes

- The lexer (`ocaml_ilexer.cpp` + pure-C `ocaml_core.h`) is upstream code
  compiled against the host's Scintilla/Lexilla headers.
- Squiggle indicators come from `NPPM_ALLOCATEINDICATOR` (upstream hardcoded
  20/21/22, kept only as the fallback); mouse dwell is tighten-only (400 ms)
  and the calltip is cancelled only when this plugin showed it.
- "Is this buffer OCaml?" is answered by the host
  (`NPPM_GETCURRENTLANGTYPE`/`NPPM_GETLANGUAGENAME`), not Scintilla state.
- `CreateProcess` capture → `NSTask` with a 5-second watchdog.
- The embedded config resource is a shipped file instead; it is re-copied
  only when missing (hand-edited colours survive).

## Install layout

```
OCamlLexer/OCamlLexer.dylib
OCamlLexer/resources/OCamlLexer.xml
Config/OCamlLexer.xml          ← load-bearing: the host refuses a lexer
                                  plugin whose Config XML is missing
```

## Build

```sh
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8
cmake --install build
```
