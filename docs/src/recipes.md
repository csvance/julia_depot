# Recipes

The interface is the `julia` extension and the rules in `julia/image.bzl`. The rules run the
module's scripts for you, and those scripts are internal: their arguments and variables may
change in any release, so a build that calls one directly can break on an upgrade. Where a
recipe below needs something no rule does, it uses only what a depot repository provides,
`env.sh` and `stamp.txt`, and Julia taken by label so that no machine path enters an action key.

## A sysimage

```python
load("@julia_depot//julia:image.bzl", "julia_sysimage")

julia_sysimage(
    name = "app_sysimage",
    depot = "@my_depot",
    srcs = glob(["src/**"]),
    packages = ["MyApp"],
)
```

`bazel build //:app_sysimage` writes `app_sysimage.so`; start Julia with
`julia --sysimage <file>`. The depot brings the rest: the Julia it was fetched with, and the
`Project.toml` and Manifest it was instantiated for, so the sysimage cannot be built against a
Manifest the depot does not hold. The build only reads the depot, so it runs sandboxed and is
cached like any other action. `srcs` are the project's own files, staged at their paths relative
to the directory the Manifest is in; list everything the baked packages load, since a file left
out is invisible to the build and a change to it does not rebuild the sysimage.

A build may need a file outside the project, such as a configuration file a package reads
while it is compiled. Put it in `data` and pass its path through `env`: `$(execpath ...)`
expands for `data`, and `{execroot}` to the absolute execution root.

```python
    data = ["//:config.toml"],
    env = {"MY_APP_CONFIG": "{execroot}/$(execpath //:config.toml)"},
```

The default CPU target is the portable list for the target platform, which runs on any CPU of
that architecture and makes the build slower; `cpu_target = "generic"` builds once, for a
baseline CPU. The sysimage is linked by the module's pinned C compiler; see
[the compiler that links it](contract.md#The-compiler-that-links-it) for `cc` and `system_cc`.
For an image, `julia_sysimage_layer(name = "app_sysimage_layer", sysimage = ":app_sysimage")`
ships that same file as a layer, so the sysimage is compiled once; see [Images](images.md).

Beside the sysimage the rule writes `app_sysimage.inputs.json`, its declared inputs by sha256.
The sysimage's own bytes differ between builds, so compare this file instead to check that
two sysimages were built from the same inputs; `--output_groups=inputs` builds it alone. See
[the inputs file](contract.md#The-inputs-file).

### A sysimage in two steps

A sysimage is rebuilt whenever one of its inputs changes. A project's own packages change far
more often than the packages it depends on, but a single sysimage holds both, so every edit
to the project rebuilds all of its dependencies too. Two sysimages split that work:

- `deps_of` makes a sysimage of the dependencies alone, which rebuilds only when the
  dependencies themselves change.
- `base` builds the project's sysimage on top of it, so an edit to the project rebuilds only
  the project's own packages.

The second one is what you start Julia with. It is still one complete sysimage, holding
everything the base holds plus the project's packages.

#### An example project

```
my_app/
├── MODULE.bazel           the julia.depot named my_depot, for this Manifest
├── BUILD.bazel
├── Project.toml           name = "MyApp"; [deps] HTTP, DataFrames, Geometry, Render
├── Manifest.toml
├── src/
│   ├── MyApp.jl
│   └── server.jl
├── lib/
│   ├── Geometry/          a path package: [sources] Geometry = {path = "lib/Geometry"}
│   │   ├── Project.toml   [deps] StaticArrays
│   │   ├── src/Geometry.jl
│   │   └── test/runtests.jl
│   └── Render/            a path package
│       ├── Project.toml   [deps] Geometry, Colors, FastText
│       └── src/Render.jl
└── test/
    └── runtests.jl
```

HTTP, DataFrames, StaticArrays and Colors come from a registry. FastText comes from a git
source (`[sources] FastText = {url = "https://github.com/...", rev = "..."}`). The Manifest
pins each of them, and everything they depend on, by a tree hash.

#### Which sysimage bakes which package

The rule sorts packages by their entries in the Manifest, not by where they came from:

| Package | Comes from | Its Manifest entry has | Baked into |
|:--- |:--- |:--- |:--- |
| MyApp | the project itself | no entry: it is the project | the app sysimage |
| Geometry, Render | `lib/` | `path` | the app sysimage |
| HTTP, DataFrames, StaticArrays, Colors and their dependencies | a registry | `git-tree-sha1` | the base |
| FastText and its dependencies | a git source | `git-tree-sha1` | the base |
| LinearAlgebra, Dates and the rest of the standard library | Julia | neither | neither: Julia's own sysimage has them |

`deps_of = ["MyApp"]` starts from MyApp's `[deps]` and follows every dependency through the
Manifest, through Geometry and Render too, so their dependencies are found (StaticArrays
through Geometry; Colors and FastText through Render). Everything pinned by a tree hash goes
into the base; the path packages and MyApp do not.

One exception keeps the base free of the project's code. A pinned package that depends on a
path package cannot be baked without that path package, so it is left to the app sysimage, and
the build log names it (`deps_of: not baking ..., which depend on path packages`). In this
example, that would happen if FastText depended on Geometry.

#### The BUILD file

```python
load("@julia_depot//julia:image.bzl", "julia_sysimage")

# The dependencies: no srcs.
julia_sysimage(
    name = "app_deps",
    depot = "@my_depot",
    deps_of = ["MyApp"],
)

# The project, on top of them: srcs are the files of MyApp and of the path packages.
julia_sysimage(
    name = "app_sysimage",
    depot = "@my_depot",
    srcs = glob([
        "src/**",
        "lib/*/Project.toml",
        "lib/*/src/**",
    ]),
    packages = ["MyApp"],
    base = ":app_deps",
)
```

#### What each build reads

A build sees only its inputs, and an input that changes rebuilds it. Some inputs come with
every sysimage; `srcs` and `base` are the ones you choose.

| Input | `app_deps` | `app_sysimage` |
|:--- |:--- |:--- |
| `Project.toml` and `Manifest.toml`, from the depot | yes | yes |
| Julia, the C compiler, `cpu_target`, the module's build scripts | yes | yes |
| `src/**`: MyApp's code | | yes, from `srcs` |
| `lib/*/Project.toml` and `lib/*/src/**`: the path packages | | yes, from `srcs` |
| `app_deps.so` and its inputs file | | yes, from `base` |

The two rows from `srcs` and the row from `base` are what the app sysimage reads beyond the
base:

- **`Project.toml` and `Manifest.toml` are never listed in `srcs`.** Every sysimage gets the
  depot's copies, the files the depot was instantiated from, so the two builds always agree on
  versions. A copy listed in `srcs` is skipped.
- **`app_deps` has no `srcs` because it needs none.** It bakes only pinned packages, whose code
  the depot holds by tree hash. The Manifest already records every package, path packages and
  their dependencies included, so the closure is found without reading `lib/`. Giving it the
  project's files would only add them to its key, and every edit would rebuild the
  dependencies again.
- **`app_sysimage` lists every file its own packages load.** A file left out of `srcs` is
  missing from the build, and editing it does not rebuild the sysimage. Each path package's
  `Project.toml` is needed to load it; when the `julia.depot` lists them in `project_srcs`, the
  depot's copies stand in and those in `srcs` are skipped. Tests, documentation and other files
  `using` never reads stay out, so editing them rebuilds nothing.
- **`base` makes `app_deps` an input of `app_sysimage`.** A new dependencies sysimage rebuilds
  the app sysimage too, and the app's inputs file records the base's, so two app sysimages on
  different bases never share one.

So the dependencies sysimage depends only on the manifests and the toolchain, and the app
sysimage depends on those, the base, and the project's own source.

#### What rebuilds what

| You change | `app_deps` | `app_sysimage` |
|:--- |:--- |:--- |
| `src/server.jl` or `lib/Geometry/src/Geometry.jl` | cached | rebuilt |
| `test/runtests.jl`, `lib/Geometry/test/`, a README | cached | cached |
| the Manifest: a package added, removed or updated | rebuilt | rebuilt |
| Julia, `cpu_target` or the C compiler | rebuilt | rebuilt |

The first row is the common one, and the reason for two sysimages: an edit to the project
leaves the dependencies cached.

#### Files that change how a dependency compiles

A `LocalPreferences.toml` beside the project can change how a dependency compiles. It is not one
of the depot's files, so list it in the `srcs` of both sysimages:
`srcs = ["LocalPreferences.toml"]` for `app_deps`, and added to the glob for `app_sysimage`.
Preferences in the `[preferences]` table of `Project.toml` need nothing: the depot's
`Project.toml` carries them. A file that a dependency reads while it compiles goes in `data`
and `env` of the target that bakes that dependency, as for a single sysimage.

#### What it saves

The base must come from the same depot and have the same `cpu_target`; the rule fails at
analysis otherwise. Julia still generates machine code for the whole image when it writes a
sysimage, the base's packages included. What the base saves is precompiling, loading and
inferring the dependencies again. On a project with about 160 dependencies and 16 path
packages, a sysimage build after an edit to a path package went from about 450 s to about
250 s.

### Threads

```python
    threads = 16,
```

sets `JULIA_IMAGE_THREADS`, the number of threads Julia generates the sysimage's machine code
with, and reserves as many CPUs with Bazel's scheduler, so parallel builds do not oversubscribe
the host. It takes 2, 4, 8, 16, 32 or 64. Unset, Julia uses half the host's logical cores while
Bazel reserves 2, so on a large host the default is already highly parallel and a small
`threads` makes the build slower; set it to bound what one build takes from a shared host, or to
let Bazel run several builds side by side without oversubscribing it. It does not change what
the sysimage holds, so the inputs file does not record it.

## A depot layer for an image

```python
load("@julia_depot//julia:image.bzl", "julia_depot_layer")

julia_depot_layer(
    name = "depot_layer",
    depot = "@my_depot",
)
```

The tar unpacks at `/opt/julia-depot` (`prefix` to change it) and holds `artifacts/` only,
which suffices when a sysimage carries the code. For an image that loads packages from
source, set `contents = "full"` to ship `packages/` too. The depot's registries and package
server credentials are copied into the clean depot for the instantiate only, and never reach
the layer; `fresh_registry = True` fetches the registry instead. The packages and artifacts the
fetch downloaded are copied too, after a tree-hash check, so a cold build downloads them once;
with `fresh_registry = True` there is nothing to copy from, and they are downloaded again. Set `JULIA_PKG_SERVER` with `--action_env` if your packages
come from a private server. See [Images](images.md) for the rest of the image.

### Substituting a locally built artifact

When a JLL's registry artifact must be replaced, for instance by a library built from a
patched source, ship the replacement in its own layer at a fixed path and give the depot layer
two override files:

```python
    overrides_build = "build.toml",  # names the directory on the build host
    overrides_image = "image.toml",  # names the path inside the image; this one ships
```

Both are `artifacts/Overrides.toml` files keyed by the artifact's git tree hash. Pkg skips
downloading an artifact whose hash is overridden to an existing directory, so the registry
copy is neither fetched nor shipped, and the build fails if it was downloaded anyway. The
image file is required whenever the build file is set. UUID-keyed overrides are honoured
at load time but do not stop the download, so key by hash.

## A lock kept apart from its project

A project may keep the lock its image is built from apart from its `Project.toml`: a workspace
whose development tree resolves fresh, say, with a production `deploy/Manifest.toml` committed
beside it. Name the `Project.toml` with `project`, and list every workspace member's and path
package's `Project.toml` in `project_srcs`, at their paths relative to it:

```python
julia.depot(
    name = "app_depot",
    julia = "@julia_dist",
    manifest = "//deploy:Manifest.toml",
    project = "//:Project.toml",
    project_srcs = ["//:packages/AppCore/Project.toml"],
    precompile = False,
    env = {"MY_GPU_BACKEND": "cuda"},
)
```

The fetch stages the project, the members and the lock (as `Manifest.toml`) inside the
repository and instantiates there; every one of those files is watched, so an edit refetches.
A member left off `project_srcs` fails the fetch by name, since Pkg would otherwise instantiate
without it and say nothing. The staged tree has no sources, so a project with path packages
needs `precompile = False`, which an image wants anyway: its caches come from
`julia_compiled_layer`. `env` reaches the hook and the instantiate, such as what a package's
platform augmentation reads to pick an artifact, so the fetch downloads the one the image uses.

The rules that build from the depot stage the members themselves, so a depot layer needs no
`srcs`: `julia_depot_layer(name = "depot_layer", depot = "@app_depot", contents = "full")`.

## A REPL or a server on the pinned environment

An `sh_binary` with `@my_depot//:env.sh` and `@julia_dist//:bin/julia` in `data`, whose
script sources the one and execs the other with `--project` pointing at the real tree
(`BUILD_WORKSPACE_DIRECTORY` under `bazel run`). The depot fetch has already guaranteed
the environment matches the manifest by the time the script runs.

## A private registry

Give the depot a `hook`: an executable run before instantiate with `JULIA_DEPOT_BIN` and
`JULIA_DEPOT_PATH` set, plus any variables named in `hook_environ`, which also become
inputs so a change refetches. The hook adds the registry and writes the package server
credential into the depot. You write the hook; the module knows nothing about what it does.

```python
julia.depot(
    name = "my_depot",
    manifest = "//:Manifest.toml",
    julia = "@julia_dist",
    hook = "//tools:enable_registry.sh",
    hook_environ = ["MY_REGISTRY_TOKEN"],
)
```

## A declared depot instead of the ambient one

By default the depot rule instantiates into whatever `JULIA_DEPOT_PATH` names at fetch time, or
Julia's default. When the environment should live somewhere specific, say per user on a local
disk rather than in an NFS home, declare it:

```python
julia.depot(
    name = "app_depot",
    manifest = "//app:Manifest.toml",
    julia = "@julia_dist",
    dir = "/cache/{USER}/myproject/julia",
)
```

`{HOME}` and `{USER}` expand from the fetch environment and are registered as inputs, so another
user refetches rather than reusing a depot conformed for someone else. The directory is created
before the hook runs, and `env.sh` exports it with a trailing separator so Julia's bundled
depots stay on the path (on Julia 1.10, the bundled depots by name, since a trailing separator
there would also add `~/.julia`). Consumers that want a writable depot in front of it (a per-sandbox
scratch depot, say) prepend to `JULIA_DEPOT_PATH` after sourcing `env.sh`; Julia writes to the
first entry and reads packages, artifacts and compiled caches from all of them. Pkg reads
package-server credentials (`servers/<host>/auth.toml`) from the first depot only, so a front
depot needs its own copy when the environment resolves through a private server.

## A shared depot behind a declared one

When the host already has a depot that holds most of what the manifest needs, such as a
host-wide one maintained by someone else, stack it behind `dir` so that each user does not
download and precompile it all again:

```python
julia.depot(
    name = "app_depot",
    manifest = "//app:Manifest.toml",
    julia = "@julia_dist",
    dir = "/cache/{USER}/myproject/julia",
    read_only_depots = ["/opt/julia-depot-shared"],
)
```

`env.sh` then exports `/cache/<user>/myproject/julia:/opt/julia-depot-shared:`. Entries
expand like `dir` and need it. Julia reads from every entry and writes only to the first, and
Pkg installs nothing a later entry already has, so the per-user depot holds only what the
shared one lacks. A host without the shared depot fetches into `dir` alone. Whether each
read-only depot exists is an input; its contents are not. If the shared depot is pruned of
something the environment used, refetch with `bazel fetch --force @app_depot`. A refetch
cannot repair a file damaged in place in the shared depot; it must be repaired there.

This is not hermetic. Julia loads what the shared depot holds without checking it against the
Manifest's hashes, so the shared depot is trusted code, and an `artifacts/Overrides.toml` in it
redirects artifacts for every user; see [what is not
hermetic](contract.md#What-is-not-hermetic).

## Loading an image with podman on a host that also has docker

This is not Julia-specific. `rules_oci`'s `oci_load` probes `command -v docker` first and
falls back to podman only when that fails, so on a host where a docker CLI is installed but
its socket is not reachable, the load fails with "permission denied while trying to connect
to the docker API". Name the loader explicitly with a one-line script, exported as a file,
because `loader` must be a single file and an `sh_binary` brings runfiles with it.

```bash
#!/usr/bin/env bash
exec podman "$@"
```

```python
exports_files(["podman.sh"])

oci_load(
    name = "image_load",
    image = ":image",
    loader = ":podman.sh",
    repo_tags = ["my-app:bazel"],
)
```
