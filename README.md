# prova-project-standards

The p6m project standards, as proofs.

A standard nobody can run is a wiki page. This [Prova](https://prova-rs.github.io) package turns
each standard into a test, so `prova` and CI enforce it with no new tooling. A violation reads like
any other failure. A deliberate exception is a waiver with a reason, committed to the repo.

It works alongside the quality surface `prova init rust-project` renders: that gives a project its
legs (clippy at `-D warnings`, the unwrap/expect census, duplication, file sizes, unit tests,
coverage); these standards hold every project to keeping those legs wired, and to the hygiene
around them.

## Adopt it

1. Retrofit the quality surface, if the project doesn't have one yet:

   ```bash
   prova init rust-project
   ```

2. Pin the package in the manifest (`.prova/prova.toml` after a retrofit, else `prova.toml`):

   ```toml
   [dependencies]
   project-standards = { git = "https://github.com/p6m-run/prova-project-standards", tag = "v1" }
   ```

3. Add one proof file:

   ```lua
   -- proofs/standards.prova.lua
   require("project-standards").check {}
   ```

4. Run it, then do the first-run ritual the retrofit asks for:

   ```bash
   prova                                  # standards run with the rest of the suite
   prova run quality --update-baseline    # record the quality floors once, then commit .prova/baselines/
   ```

A fresh retrofit passes every rule except `cargo/quality-baseline` (and `repo/readme`, if the
project has no README); the ritual turns the baseline green.

## The bar

Profiles are detected from what is on disk: `Cargo.toml` for `cargo`, a root `go.mod` for `go`,
any `*.sh` or extensionless file whose shebang runs sh, bash, dash or ksh for `shell`, and any `Chart.yaml` up to three directories down for `helm` (a chart's own
subcharts are judged with it). `profiles = { ... }` adds to the detected set; it never removes one.

Two options describe the project rather than the bar:

```lua
require("project-standards").check {
  goos        = "linux",                     -- vet a module that only builds there
  shell_files = { "hooks/*.bash" },          -- scripts detection misses, as paths or globs
}
```

`go vet` only reads the files that build for the platform it runs on, so on a module with
platform-specific code (`//go:build linux`) a run on a Mac passes without vetting them: set `goos`
to the platform the module builds for.

Shell scripts are found without help when they end in `.sh`, or have no extension and a shebang
that runs sh, bash, dash or ksh. `shell_files` is for the rest, such as a `.bash` file. An entry
that finds nothing fails `shell/syntax` and `shell/shellcheck`, so a renamed directory cannot
quietly shrink what is checked.

Scripts and charts are found by reading the tree, not by `git ls-files`: `check {}` runs while prova
collects tests, where no process may run. So the walk does not read `.gitignore`, and an untracked,
extensionless script with a shell shebang (an installer downloaded into a scratch directory, say) is
judged too. Only build output and vendored trees (`target/`, `node_modules/`, `vendor/`, `.git/`,
`.jj/`, `.prova/var/`) are left out.

**This package owns the generic checks.** A project that adopts the go, shell or helm profiles should
delete its own `go vet`, `go mod tidy`, `gofmt`, `bash -n`, `shellcheck` and `helm lint` proofs:
running them twice doubles the CI time, splits one failure across two names, and leaves two lists of
files to drift apart. Keep only what is the project's own: its test suites (adopted through
`junit.verify`), checks only it has, and its black-box proofs.

| Rule | Profile | Fails when |
|---|---|---|
| `repo/readme` | repo | no `README.md`, or an empty one |
| `repo/gitignore` | repo | no `.gitignore` |
| `prova-suite/manifest` | prova-suite | no prova manifest |
| `prova-suite/requires-floor` | prova-suite | `[requires] prova` missing, not a `>=` floor, or below the org floor (0.30) |
| `prova-suite/no-retired-surface` | prova-suite | `prova run --list` reports a deprecated key |
| `prova-suite/proof-naming` | prova-suite | a proof file named `*_test.lua` or `*.test.lua` |
| `prova-suite/dependencies-pinned` | prova-suite | a git dependency pinned to a branch or rev instead of a tag |
| `prova-suite/ci-profile` | prova-suite | no `[profiles.ci]` with `must_run` |
| `cargo/edition` | cargo | a crate below edition 2021, or with no edition (Rust 2015) |
| `cargo/resolver` | cargo | a virtual workspace with no resolver `"2"` or `"3"` |
| `cargo/ignores-target` | cargo | `.gitignore` does not cover `target/` |
| `cargo/quality-legs` | cargo | `[profiles.quality]`, `[profiles.ut]` or `[profiles.all]` missing |
| `cargo/clippy-gated` | cargo | no proof runs `cargo clippy ... -- -D warnings` |
| `cargo/no-blanket-allows` | cargo | `#![allow(warnings)]`, `allow(unused)`, `allow(clippy::all)` and similar in source |
| `cargo/quality-baseline` | cargo | no committed `.prova/baselines/quality.json` |
| `cargo/formatted` | cargo | `cargo fmt --all --check` fails (needs cargo) |
| `go/toolchain-floor` | go | `go.mod` has no `go` directive (Go reads it as 1.16), or names one below 1.22 |
| `go/quality-legs` | go | `[profiles.quality]`, `[profiles.ut]` or `[profiles.all]` missing |
| `go/lint-gated` | go | no proof runs `golangci-lint run` (without `--issues-exit-code=0`) or `staticcheck` |
| `go/no-blanket-nolint` | go | a bare `//nolint`, or one naming `all`, in Go source outside `vendor/` |
| `go/vet-clean` | go | `go vet ./...` fails, as `goos` when set (needs go) |
| `go/mod-tidy` | go | `go mod tidy -diff` reports a change (needs go) |
| `go/gofmt` | go | `gofmt -l` names a file outside `vendor/` and `testdata/` (needs gofmt) |
| `shell/syntax` | shell | a script fails `bash -n`, or a `shell_files` entry finds nothing (needs bash) |
| `shell/shellcheck` | shell | a script has a ShellCheck finding at `style`, or a `shell_files` entry finds nothing (needs shellcheck) |
| `helm/lint` | helm | `helm lint` fails on a chart (needs helm) |
| `helm/template-tests` | helm | a template other than a `_` partial or `NOTES.txt` has no `tests/<template>_test.yaml` |
| `helm/tests-not-packaged` | helm | a chart has `tests/` and its `.helmignore` does not name it |
| `helm/dependencies-locked` | helm | a chart declares dependencies and has no `Chart.lock` |
| `helm/ignores-packages` | helm | `.gitignore` has no `*.tgz` line (`/*.tgz` and `**/*.tgz` count) |

Every failure prints the rule's reason. `prova --tags standards` runs only these; `--tags static`
runs the ones that never compile.

## Waivers

```lua
require("project-standards").check {
  except = {
    ["cargo/formatted"] = { why = "one-time reformat lands with YP6M-1234", owner = "jdoe", ends = "2026-12-31" },
    ["cargo/edition"]   = "pinned to 2021 until the FFI crate drops its requirement",
  },
}
```

A waived rule reports as a skip with its reason on every run. A waiver whose `ends` has passed turns
red again, so debt carries a date instead of living forever.

## Raising the bar

Change a floor in `standards.defaults` or add a rule to `rules/<profile>.lua`, add a case to the self-test
that the new rule fails, release, and move the `v1` tag. Every adopting project answers on its next
run. Consumers that need to refresh a moved tag pass `-U` (tag pins are cached as immutable).

## Develop

`init.lua` is the public API: the defaults, profile detection, waivers and `check`. `project.lua`
reads the project once per check. Each profile's rules, and the helpers only they use, live in
`rules/<profile>.lua`.

```bash
prova                        # the self-test: hermetic, a second or two
prova package lint init.lua  # the namespacing grammar
```

The self-test runs every rule against a compliant synthetic project and against one broken in
exactly one way, and ends by holding this package to its own standards. The cases for rules that
run a tool (cargo, go, gofmt, bash, shellcheck, helm) skip, visibly, where it is not installed.

MIT licensed.
