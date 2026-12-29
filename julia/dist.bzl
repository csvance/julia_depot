"""An official Julia distribution for the host, pinned by sha256, as a repository rule.

The host decides the build. The platform is detected when the repository is fetched, not
when the extension is evaluated, so a host that cannot run Julia fails only when a Julia
target is needed, and the extension's result in MODULE.bazel.lock is the same on every host.

    Linux x86_64    linux-x86_64     https://julialang-s3.julialang.org/bin/linux/x64/...
    Linux aarch64   linux-aarch64    https://julialang-s3.julialang.org/bin/linux/aarch64/...

Linux x86_64 is supported. Linux aarch64 is mapped but untested and unsupported. macOS,
Windows and other architectures fail at fetch: the module's scripts need GNU tar, coreutils
and a Linux layout, so a downloaded distribution would fail later anyway.

`url` and `strip_prefix` are templates, so one declaration serves every supported platform,
a mirror included: {version} (1.12.7), {minor} (1.12), {platform} (linux-x86_64) and
{arch_dir} (x64, the directory julialang-s3 files the build under).
"""

# Official tarballs, by version and platform, from
# https://julialang-s3.julialang.org/bin/checksums/julia-<version>.sha256. Add a version
# here, or pass `sha256 = {"<platform>": ...}` on the tag for any version or mirror.
_KNOWN_SHA256 = {
    # The long-term support release.
    "1.10.12": {
        "linux-aarch64": "cc257b21967049642bfe17de1aff7dae17477eba4f423f98cb400c002080e5a2",
        "linux-x86_64": "b0c50dfe349d76ffc8580d24e0c0be623988a6d91ed57ad8b73c0137fd27bc0d",
    },
    "1.10.13": {
        "linux-aarch64": "f21192227b84236803e64e1fe2434c4c92975e3ce5a0cc28edfa50fbbcf1d748",
        "linux-x86_64": "f2bfa080db29b50a9bf250f69e9acdcfd8b7c49409dee5e55588f986706fb8bd",
    },
    "1.10.14": {
        "linux-aarch64": "7bdd277c5c4a6069a35f303b0944e374908ccc9ff4cfb5df1478a047120264a8",
        "linux-x86_64": "6fd79bad660a4e34205da931bdd3afc6d86613a8189b76acecb26e6f06a67386",
    },
    "1.11.9": {
        "linux-aarch64": "a2071f0654d1d6af4381cba650b9f790f5f8bb7a570e51e378de8bcf67ff623e",
        "linux-x86_64": "b36363356d7a05eaf8b7b9e7a91c710f6bd3d2940be4d4e6d14b9a9f2927de35",
    },
    "1.12.7": {
        "linux-aarch64": "9243c0b524c7f300883240a1ee5ea3916a30e070bff718acf8ccaee31a731ef2",
        "linux-x86_64": "4e7e9e776634d24835250de67cde39b0d4af15bc432eb20697e6be6c28ea69e8",
    },
    "1.13.0": {
        "linux-aarch64": "6cd4a3e4baa2dc5f55638c28e9835fc294f41c78ada4a740dc408436778ab8b4",
        "linux-x86_64": "8975da61c128a5e5ded3e719e868da8c8781deb7ad7913d37fb99be02a81904b",
    },
    "1.13.1": {
        "linux-aarch64": "78341862e24734ea1c2fa8795183c52627c23a99aba5aa1d0ec840edecec5ce0",
        "linux-x86_64": "0f2e18c8dea60a2c8711d089cd9612f7a8df394b89e5208096fe5867647e0908",
    },
    "1.13.2": {
        "linux-aarch64": "b366ac62162d42b272e82436397487dec719f0830d059cdd8a3f7a1810647128",
        "linux-x86_64": "2ecdfc9890ab0a565fdd92404c915ba2a04a933dbd5d292cc224d13819d17d07",
    },
    "1.13.3": {
        "linux-aarch64": "9ceb053bee6dfb8189bd40afd6925de3a9b7ff8fac8d01a5fcdd84af171ddf03",
        "linux-x86_64": "5c61cb4b40332cb5a3504e7779e2f5dac093caa4a1116ded19f01413f85c63e4",
    },
    "1.13.4": {
        "linux-aarch64": "d1814cb51e49a1ecd0c95ff0e4ac267ec5ddaba051f5eed2d866d55e40274de5",
        "linux-x86_64": "cf1658f13b91facccd57d41464d7125a0e48a1d24f49062d71532d04d4ec4130",
    },
    "1.13.5": {
        "linux-aarch64": "eba63bd364782ad96fe27444ca9ae2b04f5d09d0fb81dd750404c5176929a21d",
        "linux-x86_64": "3e43b510e4174d2cf711d181eeb6980f87116224eac9d8c9a0ec21d6ec8acad1",
    },
    "1.13.6": {
        "linux-aarch64": "f440d9e04dfce9d2126e0332009d91ea9ac7f079b8712b022a2e07b0cdb28e94",
        "linux-x86_64": "5c923112d17f34613af246c216112d613d57d089a0bf7d36675b2b0af18b794d",
    },
}

DEFAULT_URL = "https://julialang-s3.julialang.org/bin/linux/{arch_dir}/{minor}/julia-{version}-{platform}.tar.gz"
DEFAULT_STRIP_PREFIX = "julia-{version}"

# Bazel's spelling of the host CPU, which follows the JVM's os.arch, to Julia's.
_ARCHES = {
    "amd64": ("x86_64", "x64"),
    "x86_64": ("x86_64", "x64"),
    "aarch64": ("aarch64", "aarch64"),
    "arm64": ("aarch64", "aarch64"),
}

def host_platform(os_name, arch, what = "julia.dist"):
    """Maps a host to the Julia build for it: (platform, arch_dir). Fails on an unsupported host.

    Args:
      os_name: repository_ctx.os.name.
      arch: repository_ctx.os.arch.
      what: the rule or tag to name in the error.

    Returns:
      A tuple of the platform string (linux-x86_64) and the julialang-s3 directory (x64).
    """
    name = os_name.lower()
    if name.startswith("mac") or "darwin" in name:
        fail("{}: macOS is not supported; julia_depot supports Linux x86_64".format(what))
    if name.startswith("windows"):
        fail("{}: Windows is not supported; julia_depot supports Linux x86_64".format(what))
    if not name.startswith("linux"):
        fail("{}: {} is not supported; julia_depot supports Linux x86_64".format(what, os_name))
    if arch not in _ARCHES:
        fail("{}: Linux on {} is not supported; julia_depot supports Linux x86_64".format(what, arch))
    julia_arch, arch_dir = _ARCHES[arch]
    return "linux-" + julia_arch, arch_dir

# The whole distribution is exposed. Julia locates its bundled depots (share/julia, where
# the stdlib JLLs live) relative to Sys.BINDIR, so a consumer that took only bin/julia would
# start without a stdlib.
#
# Except the bundled precompile caches, share/julia/compiled. Julia updates the timestamp of
# every cache it loads, in whichever depot, and the bundled depot is on every path this module
# sets, so any Julia run would leave Bazel seeing its repository modified and fetching the whole
# distribution again. Julia still finds them through the distribution's real directory, as it
# finds the rest of its bundled depot, and julia_dist_layer copies that directory. They come
# from the tarball pinned by sha256, so leaving them out of the action key loses nothing.
#
# The version header is exported for julia_depot, which reads it so that a version change
# refetches the depot. bin/julia is a small launcher that need not change between releases,
# so it cannot be that key.
#
# julia_dist.txt records which tarball this is, for a sysimage's inputs file: the version, the
# platform and the sha256 the download was checked against. It is in :dist so the rules that
# take the distribution can read it; julia_dist_layer leaves it out of the image.
_BUILD = """
filegroup(
    name = "dist",
    srcs = glob(["**"], exclude = ["BUILD.bazel", "WORKSPACE", "REPO.bazel", "share/julia/compiled/**"]),
    visibility = ["//visibility:public"],
)

exports_files(["bin/julia", "include/julia/julia_version.h", "julia_dist.txt"])
"""

# The default target, so `@<name>` alone means the distribution.
_ALIAS = """
alias(
    name = "{name}",
    actual = ":dist",
    visibility = ["//visibility:public"],
)
"""

def _julia_dist_impl(rctx):
    platform, arch_dir = host_platform(rctx.os.name, rctx.os.arch)
    version = rctx.attr.version
    subs = {
        "{arch_dir}": arch_dir,
        "{minor}": ".".join(version.split(".")[:2]),
        "{platform}": platform,
        "{version}": version,
    }

    sha256 = rctx.attr.sha256.get(platform) or _KNOWN_SHA256.get(version, {}).get(platform)
    if not sha256:
        fail(("julia.dist: no known sha256 for Julia {} on {}; pass sha256 = {{\"{}\": ...}} from " +
              "https://julialang-s3.julialang.org/bin/checksums/julia-{}.sha256").format(version, platform, platform, version))

    rctx.download_and_extract(
        url = _expand(rctx.attr.url, subs),
        sha256 = sha256,
        strip_prefix = _expand(rctx.attr.strip_prefix, subs),
    )
    rctx.file("julia_dist.txt", "version={}\nplatform={}\nsha256={}\n".format(version, platform, sha256))
    name = rctx.original_name
    rctx.file("BUILD.bazel", _BUILD + ("" if name == "dist" else _ALIAS.format(name = name)))

def _expand(template, subs):
    out = template
    for k, v in subs.items():
        out = out.replace(k, v)
    return out

julia_dist = repository_rule(
    implementation = _julia_dist_impl,
    attrs = {
        "version": attr.string(mandatory = True, doc = "Julia version, e.g. 1.12.7."),
        "sha256": attr.string_dict(doc = "Tarball sha256 by platform (linux-x86_64, linux-aarch64). Optional for versions this module knows."),
        "url": attr.string(default = DEFAULT_URL, doc = "Tarball URL template; {version}, {minor}, {platform} and {arch_dir} expand."),
        "strip_prefix": attr.string(default = DEFAULT_STRIP_PREFIX, doc = "Archive prefix template, expanded like `url`."),
    },
    doc = "Downloads the official Julia distribution for the host platform, pinned by sha256.",
)
