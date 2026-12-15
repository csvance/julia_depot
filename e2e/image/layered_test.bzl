"""Analysis tests: what julia_sysimage's `base`, `threads` and `deps_of` do to its action.

A sysimage build takes minutes, so the wiring is checked at analysis time: the variables the
action is given, that a base sysimage is among its inputs, which puts its bytes in the action's
key, and the combinations the rule refuses. The builds are covered by sysimage_layered_test.sh.
Starlark cannot read an action's resource set, so the CPUs `threads` reserves are not checked
here.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _sysimage_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "JuliaSysimage"]
    asserts.equals(env, 1, len(actions), "JuliaSysimage actions")
    return actions[0] if actions else None

def _threads_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _sysimage_action(env)
    if action:
        got = action.env.get("JULIA_IMAGE_THREADS", "")
        asserts.equals(env, ctx.attr.threads, got, "JULIA_IMAGE_THREADS (empty: unset)")
    return analysistest.end(env)

# `threads` sets JULIA_IMAGE_THREADS for the build, and the default leaves it unset.
sysimage_threads_test = analysistest.make(
    _threads_test_impl,
    attrs = {"threads": attr.string(doc = "The JULIA_IMAGE_THREADS expected, or empty for unset.")},
)

def _base_input_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _sysimage_action(env)
    if action:
        base = action.env.get("JULIA_DEPOT_SYSIMAGE_BASE", "")
        asserts.true(env, base.endswith(".so"), "JULIA_DEPOT_SYSIMAGE_BASE is {}, not a sysimage".format(base))
        asserts.true(env, base in [f.path for f in action.inputs.to_list()], "the base {} is not among the action's inputs".format(base))
    return analysistest.end(env)

# A sysimage built on `base` hands the base to the build as an input.
sysimage_base_input_test = analysistest.make(_base_input_test_impl)

def _refused_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

# The target fails analysis with `message` in its error.
sysimage_refused_test = analysistest.make(
    _refused_test_impl,
    expect_failure = True,
    attrs = {"message": attr.string(doc = "A part of the error the rule must fail with.")},
)
