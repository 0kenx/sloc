# Changelog

## 1.3.0 - 2026-12-09

- Count lines several times faster: classify files 64 bytes at a time, search for comment delimiters once per file, and scan complexity keywords in a single pass.
- List untracked files while the tracked files are already being counted, and count with up to 16 threads.
- Split `--churn` history between parallel `git log` processes and run up to 16 `git blame` processes for `--line-authors`.
- Fix files with non-ASCII or special characters in their names being skipped inside Git repositories.
- Fix Lua, Julia, Handlebars, and LilyPond block comments being counted as code after their first line.

## 1.2.0 - 2026-12-09

- Count files in parallel, speed up directory tree reports, and scan for complexity only when requested.
- Include `.tla`, `.cfg`, and `.md` files by default. Count nonblank Markdown lines as comments.
- Accept `-v` for version output and report invalid options on stderr with exit status 2.
- Build Apple Silicon release archives on the macOS 15 runner.

## 1.1.0 - 2026-06-14

- Added complexity reporting with `--complexity`, `--top-complexity`, and `--top-lines`.
- Added per-language complexity scanning for common C-like, Zig, Rust, Go, and Python code.
- Upgraded the project to Zig 0.16.0 and updated build, process, filesystem, and IO API usage.
- Updated CI, release, Nix, and Debian packaging metadata to require Zig 0.16.0+.

## 1.0.0 - 2026-04-23

- Initial public release.
- Added embedded version reporting with `sloc --version`.
- Installed man page, license, and project docs through `zig build --prefix`.
- Added Nix flake and non-flake packaging.
- Added Linux/macOS release automation and distro package templates.
