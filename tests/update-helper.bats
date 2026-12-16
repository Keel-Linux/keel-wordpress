#!/usr/bin/env bats
# overlay/usr/lib/keel-wordpress/update-helper.py, the JSON parts of
# keel-wordpress-update (decision 0107). Its unit tests are
# tests/test_update_helper.py (standard library unittest); this file runs
# them, so CI runs them, and runs the command line as the executor does.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    HELPER="$REPO/overlay/usr/lib/keel-wordpress/update-helper.py"
}

@test "the unit tests of the helper pass" {
    run python3 -m unittest discover -s "$REPO/tests" -p 'test_update_helper.py'
    [ "$status" -eq 0 ]
}

@test "the helper is executable and runs isolated" {
    [ -x "$HELPER" ]
    head -1 "$HELPER" | grep -qx '#!/usr/bin/python3 -I'
}

@test "a refusal exits 1 with the reason and no traceback" {
    run python3 -I "$HELPER" targets 7.1.4 <<< '{"7.1.4":"outdated"}'
    [ "$status" -eq 1 ]
    [ "$output" = "api.wordpress.org names no single latest release" ]
}

@test "an answer that is not JSON exits 2 with no traceback" {
    run python3 -I "$HELPER" targets 7.1.4 <<< 'not json'
    [ "$status" -eq 2 ]
    [[ "$output" != *Traceback* ]]
}

@test "an unknown command is refused" {
    run python3 -I "$HELPER" everything
    [ "$status" -eq 1 ]
    [ "$output" = "unknown command everything" ]
}
