# sloc

A fast, standalone source-lines-of-code counter that splits counts into **code**,
**comment**, and **test** lines by default, with optional blank-line counting and
configurable test splitting. Zero runtime dependencies (not even `awk` or `git` at build time
— `git` is used opportunistically at run time when inside a repo).

Originally a fish function; rewritten in Zig as a single static binary.

## What it counts

For every file matching an allowed extension, each line is counted into one of
the enabled buckets:

- Whole file is classified as **test** if its path or filename matches a test
  convention (see below).
- Audited default extensions use per-language plugins for comment styles and
  test heuristics. Unknown `--add` extensions fall back to generic `//`, `--`,
  `#`, and `'` comment markers.
- Blank lines are counted only with `-b` / `--blanks`.
- Every nonblank line in a Markdown (`.md`) file counts as a comment, including
  fenced code and symbol-only lines.
- For source code, `-p` / `--count-symbols` includes symbol-only lines as
  **code** or **test** depending on context.
- For Rust and Zig files, inline test blocks are counted as **test**
  regardless of path.
- `-n` / `--no-split-tests` merges test lines into the main `LINES` column.

### Skipped lines

By default, the counter skips these lines:

- Blank or whitespace-only lines.
- Source code lines made up entirely of symbols or punctuation, such as `{ } [ ] ( )`.

### Test detection

- **Directory components:** `test/`, `tests/`, `spec/`, `specs/`, `__tests__/`,
  `e2e/`, `cypress/`, `playwright/`, `testing/`, `fixtures/`.
- **Filenames:** `*_test.*`, `*_tests.*`, `*_spec.*`, `*.test.*`, `*.spec.*`,
  `test_*.*`, `tests_*.*`, `conftest.py`, and `*Test.{java,kt,scala,groovy}`,
  `*Tests.*`, `*IT.*`, `*ITCase.*`; plus Zig `test.zig` and `tests.zig`.
- **Rust inline:** `#[cfg(test)] mod <ident> { … }` blocks (brace-tracked).
- **Zig inline:** `test ... { … }` blocks (brace-tracked).
- **`spec` markers** (`spec/`, `specs/`, `*_spec.*`, `*.spec.*`) count only
  for languages whose test frameworks use them: Ruby, JS/TS, CoffeeScript,
  Svelte/Vue, Crystal, Lua, PHP, Elixir, and Haskell. Elsewhere `spec/` usually
  holds specifications (TLA+ models, TLC configs, API contracts), which count as
  code.

## Build

Requires Zig 0.16.0+.

```sh
zig build -Doptimize=ReleaseFast
./zig-out/bin/sloc --help
```

Install to `~/.local`:

```sh
zig build -Doptimize=ReleaseFast --prefix ~/.local
~/.local/bin/sloc --version
```

This also installs:

- `share/licenses/sloc/LICENSE`
- `share/doc/sloc/README.md`
- `share/doc/sloc/CHANGELOG.md`
- `share/man/man1/sloc.1`

### Nix

Flake and non-flake Nix packaging are included:

```sh
nix build
./result/bin/sloc --help

nix run . -- --summary
```

## Usage

```
sloc [-a ext1,ext2] [-e ext1,ext2] [-o ext1,ext2] [-d] [-s] [-n] [-c] [-b] [-p] [-l] [-r] [-x]
     [--line-authors] [--churn] [--complexity] [--p99-complexity]
     [--top-complexity[=N]] [--complexity-lang LANG[,LANG...]]
     [--top-lines[=N]] [--max-file-length] [--files-over N]
     [--no-length-tests] [--no-length-comments] [--no-type-groups] [-v|-V] [-h]

  -a, --add ext1,ext2     Include additional file extensions
  -e, --exclude ext1,ext2 Exclude specified file extensions
  -o, --only ext1,ext2    Include ONLY these extensions (overrides -a/-e)
  -d, --descending        Flat list sorted by total lines descending
  -s, --summary           Skip the file tree or flat file list
  -n, --no-split-tests    Merge test lines into the main code/lines column
  -c, --no-comments       Exclude comment lines from counts and output
  -b, --blanks            Show blank-line counts
  -p, --count-symbols     Count symbol-only lines as code/test
  -l, --line-authors      Use git blame to color summary bars by line author
  -r, --churn             Use git log to show added/deleted churn by file type
  -x, --complexity        Show average cyclomatic complexity per function
      --top-complexity[=N] List top files by average complexity (default: 5)
      --complexity-lang LANG[,LANG...]  Filter --top-complexity by language or extension
      --p99-complexity     Show the 99th percentile of file CX/FN in the summary
      --top-lines[=N]      List top files by total line count (default: 5)
      --max-file-length   Show the longest file by counted lines
      --files-over N      List files with more than N counted lines
      --[no-]length-tests     Include test lines in file length reports (default: on)
      --[no-]length-comments  Include counted comments in file length reports (default: on)
      --[no-]type-groups  Group the file-type summary by language or field (default: on)
  -v, -V, --version       Show version
  -h, --help              Show help
```

Short boolean flags can be combined, e.g. `-ncblrx`.

### File discovery

- Inside a git repo: `git ls-files` + untracked-but-not-ignored files.
- Otherwise: recursive walk of the current directory.

### Git reports

`--line-authors` changes the file-type summary bar into a stacked author bar
using `git blame --line-porcelain`. Each file type keeps one row, and the
`AUTHORS` column lists the largest current line authors with their share of that
file type. The report uses the same code, test, comment, blank, and symbol-only
settings as the main count.

`--churn` adds whole-history `git log --all --no-merges --numstat --no-renames
--format=` columns to the file-type summary. The commits are split between
several `git log` processes, so the totals are the same and arrive sooner.
`CHURN` is `deleted / added * 100`; binary numstat entries are skipped. File types with historical churn but
no current matching files are still shown.

### Complexity

`-x` / `--complexity` adds a `CX/FN` column: detected functions plus detected
branch decisions divided by detected functions for each file, directory, or
file type. Files with no detected functions show `n/a`.

Complexity is token-scanned outside comments using per-language keyword and
operator lists; it is intended as a relative signal, not parser-grade
per-function attribution.

`--top-complexity[=N]` prints the top files by `CX/FN` after the file-type
summary and implies `--complexity`. It defaults to 5 rows when `N` is omitted.
`--complexity-lang` filters this list by case-insensitive extensions or
language names such as `rust`, `python`, `javascript`, or `typescript`.
For example, `sloc -s --top-complexity=10 --complexity-lang rust,zig` ranks
Rust and Zig files together while summarizing all scanned file types.

`--p99-complexity` adds a `P99 CX/FN` column per file type and for the whole
scan. Each file with detected functions contributes one `CX/FN` value.
For `n` such files, p99 is the value at rank `ceil(0.99 × n)` in ascending
order, or `n/a` when there are no values.

### File length

`--max-file-length` shows the longest file's line count and path.
`--files-over N` lists every file with more than `N` counted lines, longest
first. `--top-lines[=N]` shows at most `N` files and defaults to 5.
For equal lengths, paths sort alphabetically.

These reports include test and comment lines by default and honor
`--no-comments`, `--blanks`, and `--count-symbols`. Use `--no-length-tests`
and `--no-length-comments` to omit those lines from the length reports.
Test lines include both test files and detected inline test blocks.
`--length-tests` and `--length-comments` reset the length options.

```sh
sloc -s --max-file-length --files-over 500 --no-length-tests --no-length-comments
```

### Summary groups

The file-type summary groups file types by language or by field. Each group
row shows the group's subtotal, and its file types are listed below it. A
group with only one file type is shown as a single row, such as `rust .rs`.
Single-type rows come first, then the groups with several file types. Each
block is alphabetical with `other` last, or sorted by size with `-d`.
All bars use the same scale, so the bars of a group's file types add up to
the group's bar.

| Group | Extensions |
| --- | --- |
| `web` | JS/TS, Vue, Svelte, Astro, CSS and preprocessors, HTML, SVG, templates (Handlebars, Mustache, Pug), CoffeeScript, LiveScript, PHP |
| `python` | `py pyi pyw pyx ipynb`, Ren'Py |
| `rust`, `go`, `zig` | `rs`, `go`, `zig` |
| `c/c++` | C, C++, Objective-C |
| `jvm` | Java, Kotlin, Scala, Groovy, Gradle |
| `dotnet` | C#, F#, VB.NET |
| `mobile` | Swift, Dart |
| `functional` | Haskell, Futhark, OCaml, Clojure, Hy, Racket, Erlang, Elixir, Elm |
| `formal` | TLA+, Lean, Agda, and TLC `.cfg` files |
| `contracts` | Solidity, Move, Motoko |
| `scripting` | shells, Lua, Perl, Ruby, Crystal, Nim |
| `scientific` | R, Julia, Fortran |
| `hardware` | Verilog, SystemVerilog, VHDL |
| `systems` | assembly |
| `build` | CMake, Make, Bazel, Nix, Terraform |
| `data` | JSON, YAML, TOML, XML, protobuf, GraphQL, SQL, PRQL, `cfg`, INI, CSV |
| `docs` | Markdown, TeX, POD, reStructuredText, AsciiDoc, text |
| `other` | everything else, including `--add` extensions |

A `.cfg` file in the same directory as a `.tla` file is a TLC model config and
is grouped under `formal`. Any other `.cfg` file is grouped under `data`, so
`.cfg` can appear in both groups. Churn is recorded per extension. It goes to
the extension's largest row. Use `--no-type-groups` for the flat
list of file types.

### Default extensions

`c cpp h hpp cmake mk bzl py ipynb js jsx ts svelte css htm html htmx xhtml go
java hs fut sol move mo rs zig sh nix tf lua yml json proto gql sql agda asm s
brs cc cxx hh hxx cs clj cljs cljc coffee litcoffee iced cr scss sass less styl
dart ex exs erl hrl fs fsi fsx f for f90 f95 f03 f08 groovy gradle hbs
handlebars hx hy jade jl kt kts tex ly ls mjs mochi monkey mustache nim nims m
mm ml mli pl pm php prql pug r rkt rpy rb scala nut svg swift tsx vb xml yaml
vhd vhdl v vh sv svh lagda bs csx liticed stylus escript xrl yrl fsscript gvy
gy gsh lhs cjs ily lyi mll mly t pod phtml php3 php4 php5 phps pyi pyw rktd
rktl rpym rpymc sc bas cls frm shtml app.src tla cfg md lean`

Extension matching is case-insensitive and supports multi-dot suffixes such as
`.app.src`.

## Example

```
$ sloc
CODE  TEST  COMMENT  PATH
─────────────────────────────────────────────────────
   9     6        5  .
   5     3        2  ├── src/
   2     0        1  │   ├── app.py
   3     3        1  │   └── lib.rs
   0     3        1  ├── tests/
   0     3        1  │   └── test_app.py
   4     0        2  └── web/
   2     0        1      ├── app.css
   2     0        1      └── app.ts

CODE  TEST  COMMENT  TYPE
────────────────────────────────────────────────────
   2     3        2  python .py ████████████████████
   3     3        1  rust .rs   ████████████████████
   4     0        2  web        █████████████████▏
   2     0        1    .css     ████████▌
   2     0        1    .ts      ████████▌
───────────────────
   9     6        5  TOTAL
```

## Tests

```sh
zig build test
```

## Distribution

The repository now includes:

- `flake.nix`, `default.nix`, and [`nix/package.nix`](nix/package.nix) for Nix.
- GitHub Actions CI plus tagged Linux/macOS release builds in `.github/workflows/`.
- Package templates for Homebrew, Arch, Alpine, and Debian under `packaging/templates/`.
- [`scripts/render-packaging.sh`](scripts/render-packaging.sh) to render release-ready package files after a tagged source tarball exists.

Publishing notes live in [docs/PUBLISHING.md](docs/PUBLISHING.md).

## License

MIT — see [LICENSE](LICENSE).
