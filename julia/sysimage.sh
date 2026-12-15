#!/usr/bin/env bash
# Build a sysimage for a Manifest-pinned project with PackageCompiler.
#
# Run by julia_sysimage and julia_sysimage_layer. Internal: its arguments and variables are not
# part of the module's interface and may change in any release.
#
# Usage: JULIA_DEPOT_SYSIMAGE_PACKAGES="Pkg1 Pkg2" JULIA_DEPOT_SYSIMAGE_CC=<cc> \
#            sysimage.sh <project dir> <build project> <out.so>
#
#   <project dir>    the project whose packages are baked (a copy; see below)
#   <build project>  the PackageCompiler environment, or `auto` to use the one shipped
#                    beside this script for the running Julia's minor version
#                    (sysimage/v1.12, sysimage/v1.13, ...). Under Bazel, `auto` needs
#                    @julia_depot//julia:sysimage_envs among the action's srcs.
#   <out.so>         sysimage path to write
#
# Environment:
#   JULIA_DEPOT_BIN                  the julia to use (falls back to PATH for hand runs)
#   JULIA_DEPOT_SYSIMAGE_PACKAGES    space-separated package names to bake. This or
#                                    JULIA_DEPOT_SYSIMAGE_DEPS_OF is required, not both.
#   JULIA_DEPOT_SYSIMAGE_DEPS_OF     space-separated package names whose dependencies to bake
#                                    instead: every package in their closure in the Manifest
#                                    that is not a path package, not in the standard library,
#                                    and does not depend on a path package. A name may be the
#                                    project's own package. See deps_project below.
#   JULIA_DEPOT_SYSIMAGE_BASE        a sysimage to build on instead of the running Julia's own,
#                                    PackageCompiler's base_sysimage. It must come from the same
#                                    Julia, Manifest and CPU targets; image.bzl checks that.
#   JULIA_DEPOT_SYSIMAGE_CC          required, the C compiler that links the sysimage:
#                                    - the path to a julia.cc repository's bin/cc, such as
#                                      the module's own @julia_depot_cc//:bin/cc, which pins
#                                      the compiler and the glibc it links against
#                                    - the path to any other compiler, used as JULIA_CC
#                                    - `system`, PackageCompiler's own choice: JULIA_CC if
#                                      set, otherwise g++, clang++, gcc or clang from PATH.
#                                      The result then depends on the host, so it must not
#                                      reach a cache that other hosts read.
#                                    Under Bazel, a compiler given by path must be among the
#                                    action's inputs (all of @julia_depot_cc//:cc for the
#                                    pinned one), so that it is part of the action's key.
#   JULIA_DEPOT_SYSIMAGE_CPU_TARGET  default: the CPU targets of the official Julia build
#                                    for the running Julia's architecture, so the sysimage
#                                    runs on any host of that architecture and uses the
#                                    best clone for the CPU it lands on. Kept equal to
#                                    PORTABLE_X86_64_CPU_TARGET and
#                                    PORTABLE_AARCH64_CPU_TARGET in image.bzl.
#
# Cost: code baked into a sysimage cannot be revised. Use the sysimage when the baked
# packages do not change while you work, and an ordinary Revise loop when they do.
#
# No precompile trace is used. `create_sysimage` alone bakes the module code and type
# system, which is most of load time. Method specialisations from a --trace-compile run
# would help further but need a representative workload.
#
# Under Bazel, pass a copy of the project directory: srcs are staged as symlinks to the
# real files, so a write to the project would corrupt the real Manifest.toml.
set -euo pipefail

PROJECT_DIR="$1"
BUILD_PROJECT="$2"
OUT="$3"
if { [ -n "${JULIA_DEPOT_SYSIMAGE_PACKAGES:-}" ] && [ -n "${JULIA_DEPOT_SYSIMAGE_DEPS_OF:-}" ]; } ||
    { [ -z "${JULIA_DEPOT_SYSIMAGE_PACKAGES:-}" ] && [ -z "${JULIA_DEPOT_SYSIMAGE_DEPS_OF:-}" ]; }; then
    echo "set one of JULIA_DEPOT_SYSIMAGE_PACKAGES, the packages to bake, and JULIA_DEPOT_SYSIMAGE_DEPS_OF, the packages whose dependencies to bake" >&2
    exit 2
fi

# The compiler is chosen explicitly, never by falling back to the host's, which would be an
# input no cache key covers.
case "${JULIA_DEPOT_SYSIMAGE_CC:-}" in
    "")
        cat >&2 <<'EOF'
set JULIA_DEPOT_SYSIMAGE_CC to the C compiler that links the sysimage, one of:
  the pinned compiler  the path to @julia_depot_cc//:bin/cc, with @julia_depot_cc//:cc among the inputs
  your own compiler    the path to it, among the inputs
  the host's compiler  system, whose result depends on the host and must not reach a shared cache
EOF
        exit 2
        ;;
    system)
        cat >&2 <<'EOF'
################################################################################
WARNING: JULIA_DEPOT_SYSIMAGE_CC=system links this sysimage with the host's C
compiler and C library, which are not inputs of the build. Another host can
produce a different sysimage from the same inputs, or one that does not load
there. Do not write this result to a cache that other hosts read.
################################################################################
EOF
        ;;
    *)
        [ -f "$JULIA_DEPOT_SYSIMAGE_CC" ] && [ -x "$JULIA_DEPOT_SYSIMAGE_CC" ] || {
            echo "JULIA_DEPOT_SYSIMAGE_CC=$JULIA_DEPOT_SYSIMAGE_CC is not an executable file" >&2
            exit 2
        }
        # PackageCompiler splits JULIA_CC like a shell command line, hence the quoting.
        cc_abs="$(cd "$(dirname "$JULIA_DEPOT_SYSIMAGE_CC")" && pwd)/$(basename "$JULIA_DEPOT_SYSIMAGE_CC")"
        printf -v JULIA_CC '%q' "$cc_abs"
        export JULIA_CC
        ;;
esac
JULIA="${JULIA_DEPOT_BIN:-julia}"

# The PackageCompiler environment must have been resolved under the same Julia minor as
# the one building the sysimage, since PackageCompiler's compat and its precompile cache
# are both keyed on it. `auto` selects by the running Julia. An explicit project is checked
# the same way, so a stale pin fails here and not deep inside PackageCompiler.
minor="$("$JULIA" --startup-file=no -e 'print(VERSION.major, ".", VERSION.minor)')"
if [ "$BUILD_PROJECT" = "auto" ]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    BUILD_PROJECT="$here/sysimage/v$minor"
    if [ ! -f "$BUILD_PROJECT/Manifest.toml" ]; then
        echo "no PackageCompiler environment for Julia $minor in $here/sysimage/" >&2
        echo "available: $(ls -d "$here"/sysimage/v*/ 2>/dev/null | xargs -n1 basename | tr '\n' ' ')" >&2
        echo "add one: cp sysimage/v<other>/Project.toml sysimage/v$minor/ && julia --project=sysimage/v$minor -e 'using Pkg; Pkg.instantiate()'" >&2
        exit 2
    fi
fi
want="$(sed -n 's/^julia_version = "\([0-9]*\.[0-9]*\)\..*/\1/p' "$BUILD_PROJECT/Manifest.toml")"
if [ -n "$want" ] && [ "$want" != "$minor" ]; then
    echo "the PackageCompiler environment $BUILD_PROJECT was resolved under Julia $want but this is Julia $minor" >&2
    exit 2
fi

# Nothing else instantiates this environment, so a fresh depot may lack PackageCompiler
# and its dependencies. Probe for every pinned package without loading any, and instantiate
# only when one is missing, so a warm depot stays quiet and offline. Instantiate from a copy:
# under Bazel the environment is staged read-only from the external tree, and only the
# depot should change. It uses the registries the depot already has and adds none.
missing="$("$JULIA" --startup-file=no --project="$BUILD_PROJECT" -e '
manifest = Base.parsed_toml(joinpath(dirname(Base.active_project()), "Manifest.toml"))
for (name, entries) in manifest["deps"], entry in entries
    haskey(entry, "git-tree-sha1") || continue
    id = Base.PkgId(Base.UUID(entry["uuid"]), name)
    Base.locate_package(id) === nothing && print(name, " ")
end
')"
if [ -n "$missing" ]; then
    echo "installing the PackageCompiler environment for Julia $minor into the depot (missing: ${missing% })" >&2
    env_copy="$(mktemp -d)"
    trap 'rm -rf "$env_copy"' EXIT
    cp "$BUILD_PROJECT/Project.toml" "$BUILD_PROJECT/Manifest.toml" "$env_copy"/
    chmod u+w "$env_copy"/*.toml
    "$JULIA" --startup-file=no --project="$env_copy" -e 'using Pkg; Pkg.instantiate()'
fi

OUT_ABS="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
BASE_ABS=""
if [ -n "${JULIA_DEPOT_SYSIMAGE_BASE:-}" ]; then
    [ -f "$JULIA_DEPOT_SYSIMAGE_BASE" ] || {
        echo "JULIA_DEPOT_SYSIMAGE_BASE=$JULIA_DEPOT_SYSIMAGE_BASE is not a file" >&2
        exit 2
    }
    BASE_ABS="$(cd "$(dirname "$JULIA_DEPOT_SYSIMAGE_BASE")" && pwd)/$(basename "$JULIA_DEPOT_SYSIMAGE_BASE")"
fi
DEPS_DIR="$(mktemp -d)"
trap 'rm -rf "$DEPS_DIR" ${env_copy:+"$env_copy"}' EXIT

"$JULIA" --startup-file=no --project="$BUILD_PROJECT" -e '
using PackageCompiler
import TOML

project, out, base, deps_dir = ARGS[1], ARGS[2], ARGS[3], ARGS[4]

# deps_project(project, roots, dir): a project in `dir` whose [deps] are the dependencies of
# `roots` worth baking under the path packages, and the package names to bake.
#
# PackageCompiler bakes only packages the active project lists in [deps], and the closure of a
# workspace member is mostly transitive. So the build gets a project of its own: [deps] lists
# the closure, the Manifest is the one of the project with every entry the closure does not reach
# left out, path packages included, and the preferences are those of the project. Every entry kept
# is byte for byte the one the depot was instantiated from, so the same packages are baked.
#
# A root is the package of the project itself, whose dependencies are its [deps], or a Manifest entry,
# whose dependencies its entry lists. The closure is walked through path packages too, so a
# workspace member has its registered dependencies found. Kept are the packages that have a tree
# hash, which leaves out path packages and the standard library, and that reach no path package,
# since baking such a package would bake the path package with it.
function deps_project(project, roots, dir)
    proj = TOML.parsefile(joinpath(project, "Project.toml"))
    manifest = TOML.parsefile(joinpath(project, "Manifest.toml"))
    haskey(manifest, "deps") || error("deps_of needs a Manifest in format 2 or later, with a [deps] table")
    entries = Dict{String, Any}()
    for (name, es) in manifest["deps"]
        length(es) == 1 || error("deps_of: the Manifest has $(length(es)) packages named $name, which a project cannot list")
        entries[name] = only(es)
    end
    deps_of(e) = (d = get(e, "deps", String[]); d isa AbstractDict ? collect(keys(d)) : d)
    is_path(name) = haskey(entries[name], "path")
    is_registered(name) = !is_path(name) && haskey(entries[name], "git-tree-sha1")

    reaches = Dict{String, Bool}()
    function reaches_path(name)
        haskey(reaches, name) && return reaches[name]
        reaches[name] = false   # guards a cycle
        return reaches[name] = is_path(name) || any(reaches_path, deps_of(entries[name]))
    end

    seen = Set{String}()
    frontier = String[]
    for root in roots
        if get(proj, "name", nothing) == root
            append!(frontier, keys(get(proj, "deps", Dict())))
        elseif haskey(entries, root)
            append!(frontier, deps_of(entries[root]))
        else
            error("deps_of: $root is neither the project nor a package in its Manifest")
        end
    end
    while !isempty(frontier)
        name = pop!(frontier)
        name in seen && continue
        haskey(entries, name) || error("deps_of: $name is a dependency but not in the Manifest")
        push!(seen, name)
        append!(frontier, deps_of(entries[name]))
    end
    registered = sort!([n for n in seen if is_registered(n)])
    held_back = filter(reaches_path, registered)
    bake = setdiff(registered, held_back)
    isempty(held_back) || println(stderr, "deps_of: not baking $(join(held_back, ", ")), which depend on path packages")
    isempty(bake) && error("deps_of: $(join(roots, ", ")) depend on no registered package that could be baked")
    println(stderr, "deps_of: baking the $(length(bake)) registered dependencies of $(join(roots, ", "))")

    keep = Set{String}()
    stack = copy(bake)
    while !isempty(stack)
        name = pop!(stack)
        name in keep && continue
        push!(keep, name)
        append!(stack, deps_of(entries[name]))
    end
    built = Dict{String, Any}(k => v for (k, v) in manifest if k ∉ ("deps", "project_hash"))
    built["deps"] = Dict(n => [entries[n]] for n in keep)
    open(io -> TOML.print(io, built; sorted = true), joinpath(dir, "Manifest.toml"), "w")
    built_project = Dict{String, Any}("deps" => Dict(n => entries[n]["uuid"] for n in bake))
    haskey(proj, "preferences") && (built_project["preferences"] = proj["preferences"])
    open(io -> TOML.print(io, built_project; sorted = true), joinpath(dir, "Project.toml"), "w")
    for prefs in ("LocalPreferences.toml", "JuliaLocalPreferences.toml")
        isfile(joinpath(project, prefs)) && cp(joinpath(project, prefs), joinpath(dir, prefs))
    end
    return dir, Symbol.(bake)
end

if haskey(ENV, "JULIA_DEPOT_SYSIMAGE_DEPS_OF") && !isempty(ENV["JULIA_DEPOT_SYSIMAGE_DEPS_OF"])
    project, packages = deps_project(project, split(ENV["JULIA_DEPOT_SYSIMAGE_DEPS_OF"]), deps_dir)
else
    packages = Symbol.(split(ENV["JULIA_DEPOT_SYSIMAGE_PACKAGES"]))
end

# The portable list for this architecture unless one is given; see the header.
cpu_target = get(ENV, "JULIA_DEPOT_SYSIMAGE_CPU_TARGET", "")
if isempty(cpu_target)
    cpu_target = Sys.ARCH === :x86_64  ? "generic;sandybridge,-xsaveopt,clone_all;haswell,-rdrnd,base(1);x86-64-v4,-rdrnd,base(1)" :
                 Sys.ARCH === :aarch64 ? "generic;cortex-a57;thunderx2t99;carmel,clone_all;apple-m1,base(3);neoverse-512tvb,-rand,-fpac,base(3)" :
                 error("no portable CPU target list for $(Sys.ARCH); set JULIA_DEPOT_SYSIMAGE_CPU_TARGET")
end

# Bake the named packages and, transitively, everything they depend on, on top of the base
# when there is one and of the sysimage of the running Julia otherwise (`nothing`, the default of
# PackageCompiler).
create_sysimage(
    packages;
    project = project,
    sysimage_path = out,
    incremental = true,
    cpu_target = cpu_target,
    base_sysimage = isempty(base) ? nothing : base,
)
' "$PROJECT_DIR" "$OUT_ABS" "$BASE_ABS" "$DEPS_DIR"
