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

A sysimage rebuilds whenever any file it bakes changes, and the project's own packages change
far more often than its registered dependencies. `deps_of` bakes only the dependencies, and
`base` builds the project's packages on top of them:

```python
julia_sysimage(
    name = "app_deps",
    depot = "@my_depot",
    deps_of = ["MyApp"],
)

julia_sysimage(
    name = "app_sysimage",
    depot = "@my_depot",
    srcs = glob(["src/**"]),
    packages = ["MyApp"],
    base = ":app_deps",
)
```

`deps_of` bakes every package in the closure of the named packages in the Manifest except path
packages (workspace members and other `path` entries), the standard library, and any registered
package that depends on a path package. A name may be the project's own package, which is not in
its Manifest; its dependencies are then its `[deps]`. The build reads only the project's
`Project.toml`, Manifest and preferences, so give it no `srcs` of the path packages: with them,
an edit to one rebuilds the dependencies too.

The base must come from the same depot and have the same `cpu_target`; the rule fails at
analysis otherwise. `app_sysimage.so` is still one complete sysimage, and its inputs file
records the base's, so two sysimages on different bases never share one. Julia still generates
machine code for the whole image, the base's packages included, so the base saves the time to
precompile, load and infer those packages but not their code generation. On a project with
about 160 registered dependencies and 16 path packages, that took a sysimage build after an
edit to a path package from about 450 s to about 250 s.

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
