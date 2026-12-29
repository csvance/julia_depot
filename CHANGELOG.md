# Changelog

Each release has a section here, written before it is tagged. The section for a version
becomes its GitHub release notes and the body of its Bazel Central Registry pull request;
see `.github/workflows/release_notes.sh` and `bcr_notes.sh`.

## 0.3.2

### New

- `julia.dist` knows the checksums for Julia 1.13.6, so `sha256` can be omitted.

## 0.3.1

### New

- `julia.dist` knows the checksums for Julia 1.13.5, so `sha256` can be omitted.

## 0.3.0

A sysimage can be built in two steps, so that editing a project's own packages no longer
rebuilds its dependencies.

### New

- `julia_sysimage` takes `deps_of` in place of `packages`. It bakes the dependencies of the
  named packages that are pinned by a tree hash, from a registry or a git source, and leaves
  out path packages, the standard library and any package that depends on a path package.
- `julia_sysimage` takes `base`, another `julia_sysimage` to build on (PackageCompiler's
  `base_sysimage`). Analysis fails unless the base comes from the same depot and Julia and has
  the same `cpu_target`. The inputs file records the base's inputs file as `base/inputs.json`.
  The result is still one complete sysimage.
- `julia_sysimage` takes `threads` (2, 4, 8, 16, 32 or 64). It sets `JULIA_IMAGE_THREADS` and
  reserves that many CPUs with Bazel. Julia already uses half the logical cores by default
  while Bazel reserves 2, so this is for sharing a host fairly more than for speed.
- `JuliaSysimageInfo` has two new fields, `julia_dist` and `depot_stamp`.

Used together, a `deps_of` sysimage whose `srcs` are only the project and manifest files
becomes the `base` of the project's own sysimage. On a project of 16 path packages and 157
dependencies, rebuilding the sysimage after a source edit went from 454 s to 253 s. Most of
what remains is native code generation, which Julia repeats for the whole image, base included.

### Changed

- Existing sysimages rebuild once after the upgrade, since `sysimage.sh`, which changed, is one
  of their inputs. Nothing else about them changes.

## 0.2.2

### New

- `julia.dist` knows the checksums for Julia 1.10.14, so `sha256` can be omitted.

## 0.2.1

### Changed

- `julia_depot_layer` no longer downloads what the fetch already downloaded. It instantiates
  the Manifest into a clean depot, which used to fetch every package and artifact a second
  time: on a project with large JLLs, about a minute and gigabytes per cold build. It now copies
  them from the depot the fetch instantiated, checking each against its tree hash, and
  instantiate downloads only what is missing or fails the check. The selection is still Pkg's,
  and the layer is byte for byte the one a download produces. A package with a
  `deps/build.jl` and an artifact with an override are still left to instantiate.

### New

- A `julia.depot` fetched with an ambient `JULIA_DEPOT_PATH` that leaves out Julia's bundled
  depots, such as `--repo_env=JULIA_DEPOT_PATH=/some/depot` with no trailing `:`, prints a
  warning. Without them every fetch recompiles Pkg and the other stdlibs into the depot, which
  takes minutes on a CI runner. The path is still used as given; end it with `:` to keep them.
- `julia.dist` knows the checksums for Julia 1.10.13, 1.13.2, 1.13.3 and 1.13.4, so
  `sha256` can be omitted.

## 0.2.0

This release makes sysimages hermetic in what they link, and makes the Starlark rules the
module's whole interface.

- **Hermetic sysimage builds.** A sysimage used to be linked by whatever C compiler the host
  had, an input no cache key covered, so hosts sharing a remote cache could serve each other
  sysimages linked against a different compiler and glibc. It is now linked by a pinned
  compiler that is an input of the action: zig 0.16.0, fetched by sha256, linking against
  glibc 2.17, so a sysimage loads on any host with glibc 2.17 or later. The sysimage rules also
  run sandboxed: the depot is only read, and anything the build writes goes to a scratch depot.
  A sysimage is still not bit-reproducible, so each one now comes with an inputs file, its
  declared inputs by sha256, which is the same for every build of the same inputs on any host.
- **A Starlark interface.** Everything a build needs is a rule or a tag: `julia_sysimage`
  writes a sysimage as a file, so no build calls `sysimage.sh` or `image_depot.sh` any more.
  Both scripts are now internal, free to change in any release like the module's other
  scripts.

`compatibility_level` is now 2. Every module in a graph must agree on it, so a module and the
modules it depends on move to 0.2.0 together. A root `git_override` or `local_path_override` of
julia_depot applies to every module in the graph, so it carries a dependency that still asks
for 0.1.x through the transition.

### Breaking

- `sysimage.sh` and `image_depot.sh` are internal. Replace a genrule that calls one with the
  rule that runs it:
  - `sysimage.sh` → `julia_sysimage`, plus `julia_sysimage_layer` for an image. `srcs` are the
    project's files; a file outside the project goes in `data`, and `env` can name it as
    `"{execroot}/$(execpath <label>)"`. Drop the genrule's `no-sandbox` tag along with it.
  - `image_depot.sh` → `julia_depot_layer`, with `depot` for the registries and server
    credentials, and `contents`, `prefix`, `min_artifacts` and `overrides_build` /
    `overrides_image` in place of the script's `JULIA_DEPOT_*` variables.
- `julia_sysimage_layer` no longer builds: it takes `sysimage`, a `julia_sysimage`, and ships
  it at `path`, so a build that needs the file and the layer compiles the sysimage once. Move
  its build attributes (`srcs`, `depot`, `packages`, `cpu_target`, `env`) to a
  `julia_sysimage` and pass that as `sysimage`.
- `julia_sysimage` and `julia_depot_layer` take Julia, the `Project.toml` and the Manifest
  from `depot`, which was fetched for exactly those, so they cannot disagree. Drop `julia`,
  `project` and `manifest` from both. `depot` is now required on `julia_depot_layer`; for the
  old behaviour without one, set `fresh_registry = True`. A julia.depot repository keeps its
  own copies of the two files, and cannot be named `env` or `project`.
- Sysimages are linked by the pinned compiler `@julia_depot_cc` unless the rule is given `cc`
  (another compiler) or `system_cc = True` (the host's, which prints a warning and tags the
  action `no-remote-cache`). Nothing to change for a build that wants the pinned compiler.
- The `RULES_JULIA_DEPOT_*` spellings are removed, as 0.1.1 announced: a hook is given only
  `JULIA_DEPOT_BIN`.

### Fixed

- On Julia 1.10, a `julia.depot` with `dir` exported `<dir>:` with a trailing separator, which
  1.10 expands to its whole default path, the user depot `~/.julia` included. Julia then read
  packages from `~/.julia` behind `dir`, and Pkg installed nothing into `dir` that `~/.julia`
  already held. The bundled depots are now named instead on 1.10; 1.11 and later, where a
  trailing separator means the bundled depots alone, are unchanged.
- `julia_depot_layer` failed for a project with no JLLs, even with `min_artifacts = 0`: it
  required an `artifacts/` directory before counting. It now ships an empty one, and the floor
  alone decides; with the default of 1 such a project still fails, naming the count.
- Running Julia no longer makes Bazel fetch its distribution again. Julia updates the timestamp
  of each precompile cache it loads, the distribution's bundled ones included, and Bazel took
  that for an external edit of the `julia.dist` repository, re-extracting about a gigabyte. The
  bundled caches, `share/julia/compiled`, are left out of `:dist`; Julia still finds them, and
  `julia_dist_layer` still ships them.

### New

- `julia.depot` takes `project`, for a lock kept apart from its `Project.toml`, and
  `project_srcs`, the workspace members' and path packages' `Project.toml`. With `project`, the
  fetch stages the project, the members and the lock in the repository and instantiates there.
  The depot carries `project_srcs` to the rules that build from it, so they need no `srcs` for
  them, and every file is watched. A workspace member or path package missing from the tree
  fails the fetch by name, where Pkg would instantiate without it.
- `julia.depot` takes `precompile` (default `True`), to skip precompiling at fetch time, and
  `env`, variables for the hook and the instantiate, such as what a package's platform
  augmentation reads to pick an artifact.
- `julia_sysimage`: a sysimage as a file, `<name>.so`, to start Julia with.
- `julia.cc` declares another pinned compiler, for a different zig version or glibc target:
  `julia.cc(name = "my_cc", glibc = "2.28")`, then `cc = "@my_cc"` on a sysimage rule.
- An inputs file for every sysimage, `<name>.inputs.json` in the `inputs` output group, shipped
  by `julia_sysimage_layer` beside the sysimage it packages: the Julia tarball, the compiler, the
  PackageCompiler environment, and each declared input by sha256, with no host paths.
  `bazel build --output_groups=inputs` writes it without building the sysimage, to check a
  rebuild against a release.
- A sysimage build declares its memory to Bazel (8 GiB), so the local scheduler no longer starts
  more PackageCompiler builds at once than the machine can hold.
- `data` on `julia_sysimage`, for build inputs outside the project, and `$(execpath ...)` and
  `{execroot}` expansion in its `env`.

## 0.1.1

### New

- `julia.depot` takes `read_only_depots`: depots searched after `dir` and never written to,
  such as a host's shared depot. Pkg installs into `dir` only what they lack. Requires `dir`;
  an entry that does not exist is skipped. Their contents are not watched, so if a shared
  depot loses something `dir` relied on, run `bazel fetch --force @<name>`.
- `image_depot.sh` copies registries from every entry of `JULIA_DEPOT_PATH`, not just the
  first, so a registry held only in a read-only depot still reaches the image.
- `julia.dist` knows the checksums for Julia 1.10.12 and 1.13.1, so `sha256` can be omitted
  for them.

### Deprecated

- The `RULES_JULIA_DEPOT_*` variables are renamed `JULIA_DEPOT_*`. This covers the inputs to
  `image_depot.sh` and `sysimage.sh` and the `RULES_JULIA_DEPOT_BIN` a depot hook receives.
  The old names still work: the scripts accept them with a warning, and hooks receive both
  names. They will be removed when `compatibility_level` is next raised.

### Changed

- A `dir` containing `:` is now an error. It used to be split silently into two depot path
  entries.
- Supported Julia versions are now the LTS and the two most recent releases. 1.10 (LTS) is
  tested in CI. It has no bundled PackageCompiler environment, so `sysimage.sh auto` does
  not work on 1.10.

## 0.1.0

Initial release.
