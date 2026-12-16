#!/usr/bin/env bats
# tests/journey.d/wp_journey.py, the WordPress checks of the operator
# journey (handbook decision 0109, tests/journey.yaml). keel-commission
# --journey of Keel-Linux/.github runs them inside a node; here they run
# with stand-ins for keel-wp and wp, and with no WordPress, so each check
# that needs one says so in a fail line and none prints a traceback.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    J="$REPO/tests/journey.d/wp_journey.py"
    BIN="$(mktemp -d)"
    PATH="$BIN:$PATH"
}

teardown() {
    rm -rf "$BIN"
}

@test "the checks are a script that runs isolated, and a wrong usage exits 2" {
    head -1 "$J" | grep -qx '#!/usr/bin/python3 -I'
    run python3 -I "$J"
    [ "$status" -eq 2 ]
    [[ "$output" == *"operator journey"* ]]
    run python3 -I "$J" magic
    [ "$status" -eq 2 ]
}

@test "the journey names its checks and its scripts exist" {
    for check in editor plugins cli core; do
        grep -q "run: python3 -I journey.d/wp_journey.py $check\$" "$REPO/tests/journey.yaml"
    done
    grep -q 'reset: python3 -I journey.d/wp_journey.py reset$' "$REPO/tests/journey.yaml"
    [ -f "$REPO/tests/upgrade-checks.d/webcheck.py" ]
}

@test "cli: keel-wp with no arguments must print the help of wp-cli" {
    printf '#!/bin/bash\n[ "$#" -eq 0 ] && echo "usage: wp <command>"\n' > "$BIN/keel-wp"
    chmod +x "$BIN/keel-wp"
    run python3 -I "$J" cli
    [ "$output" = $'pass\tno-arguments\texit 0: usage: wp <command>' ]
    # the defect of keel-wp 19.0-22 to 19.0-26: an empty command
    printf '#!/bin/bash\necho "Error: '"''"' is not a registered wp command." >&2\nexit 1\n' > "$BIN/keel-wp"
    run python3 -I "$J" cli
    # kcov of the suite adds a line of its own to the stderr of a bash stand-in
    [[ "$output" == $'fail\tno-arguments\texit 1: '* ]]
}

@test "core: a node with no core update path is a named fail" {
    run python3 -I "$J" core
    [ "$output" = $'fail\tpath\tno core update path: wp-content/mu-plugins/keel-core-update.php is not there (decision 0107)' ]
}

@test "reset: an address that is not one is refused before WordPress" {
    JOURNEY_MAIL_TO='a b' run python3 -I "$J" reset
    [ "$output" = $'fail\taddress\tJOURNEY_MAIL_TO is not an address' ]
}

@test "plugins: the auto-update list is read as JSON, a / written as \\/ too" {
    run python3 -I -c 'import importlib.util as u, sys
s = u.spec_from_file_location("w", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
print(m.json_list("[\"a\\/b.php\"]"), m.json_list("{\"0\": \"c/d.php\"}"), m.json_list("no"), m.json_list("5"))' "$J"
    [ "$output" = "['a/b.php'] ['c/d.php'] [] []" ]
}
