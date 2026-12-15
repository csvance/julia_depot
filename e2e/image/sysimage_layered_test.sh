#!/usr/bin/env bash
# A sysimage built in two steps: `deps_of` bakes a path package's registered dependencies and not
# the package, and a sysimage with that one as its `base` holds both and starts Julia. Its inputs
# file records the base's, and ignores `threads`.
#
# Usage: sysimage_layered_test.sh <deps .so> <app .so> <julia> <stamp.txt> <deps inputs.json>
#            <app inputs.json> <app without threads inputs.json> <app on another base inputs.json>
#            <app without a base inputs.json>
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../tests/common.sh"

deps="$(abspath "$1")"
app="$(abspath "$2")"
julia_bin="$(abspath "$3")"
stamp="$(abspath "$4")"
deps_inputs="$(abspath "$5")"
app_inputs="$(abspath "$6")"
twin_inputs="$(abspath "$7")"
other_base_inputs="$(abspath "$8")"
no_base_inputs="$(abspath "$9")"

depot_path="$(overlay_depot "$(stamp_value "$stamp" depot)" "$julia_bin")"

# The names among `want` that are loaded when Julia starts on the sysimage, space-separated.
baked() {
    env JULIA_DEPOT_PATH="$depot_path" "$julia_bin" --startup-file=no --sysimage "$1" -e '
        loaded = Set(id.name for id in keys(Base.loaded_modules))
        print(join(filter(in(loaded), ARGS), " "))
    ' Bzip2_jll Crayons JLLWrappers Preferences WsMember
}

got="$(baked "$deps")" || fail "julia could not start on $(basename "$deps")"
[ "$got" = "Bzip2_jll Crayons JLLWrappers Preferences" ] ||
    fail "$(basename "$deps") should hold the member's registered dependencies and not the member; it holds: $got"

got="$(baked "$app")" || fail "julia could not start on $(basename "$app")"
[ "$got" = "Bzip2_jll Crayons JLLWrappers Preferences WsMember" ] ||
    fail "$(basename "$app") should hold its base's packages and the member; it holds: $got"
assert_pinned_link "$app" 2.17

# The inputs files.
want="$(sha256sum "$deps_inputs" | cut -c1-64)"
grep -q "\"base/inputs.json\": \"$want\"" "$app_inputs" ||
    fail "the app's inputs file does not record its base's inputs file, sha256 $want:
$(cat "$app_inputs")"
grep -q '"deps_of":\["WsMember"\]' "$deps_inputs" ||
    fail "the base's inputs file does not record deps_of:
$(head -3 "$deps_inputs")"
cmp -s "$app_inputs" "$twin_inputs" ||
    fail "setting threads changed the inputs file:
$(diff "$app_inputs" "$twin_inputs")"
changed="$(diff "$app_inputs" "$other_base_inputs" | grep '^[<>]' | sed 's/^[<>] *//; s/": .*//; s/^"//' | sort -u || true)"
[ "$changed" = "base/inputs.json" ] ||
    fail "building on another base changed other entries than base/inputs.json:
$(diff "$app_inputs" "$other_base_inputs")"
! grep -q '"base/' "$no_base_inputs" ||
    fail "a sysimage without a base records one:
$(cat "$no_base_inputs")"

echo "PASS: deps_of bakes the dependencies without the path package, the sysimage on that base holds both and starts, and its inputs file records the base's and not threads"
