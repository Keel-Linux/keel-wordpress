#!/bin/bash
# Line coverage of the shell this project writes, measured with kcov over
# the bats suite (decision 0004). The measured files are the first boot
# library, the first boot hook itself, the two operator commands the overlay
# ships, the logic of the boot test and the two build time checks
# (the project packages and the image); the bar of
# decision 0003 applies to all of them. Exits 1 below the threshold, 2 when a
# tool is missing. tests/boot-test.sh is the thin main that runs keel and LXC
# as root and is exercised by the container run in test-appliance.yml, not
# measured here; conf.d/main needs a chroot, a network and half an hour.
#
#   tests/coverage.sh [THRESHOLD]
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
threshold="${1:-${COVERAGE_THRESHOLD:-95}}"

for tool in kcov bats python3; do
    if ! command -v "$tool" >/dev/null; then
        echo "$tool not found (apt-get install $tool)" >&2
        exit 2
    fi
done

report="${COVERAGE_DIR:-$(mktemp -d)}"
# The include pattern is the whitelist, so no exclude pattern is needed; an
# exclude of /tests/ would drop tests/lib/boot-test-lib.sh with it.
kcov --include-pattern=/lib/wordpress.sh,/firstboot.d/40wordpress,/packages/keel-wordpress/bin/keel-wp,/packages/keel-wordpress/sbin/keel-wordpress-update,/packages/keel-wordpress/lib/maintainer,/tests/lib/boot-test-lib.sh,/bin/keel-project-packages,/bin/keel-wordpress-image-check \
    "$report" bats "$here"

json="$(find "$report" -mindepth 2 -maxdepth 2 -name coverage.json -not -path "*/kcov-merged/*" | head -1)"
echo
echo "kcov line coverage (threshold $threshold percent):"
awk -F'"' -v threshold="$threshold" '
    /^ *\{"file":/ {
        n = split($4, parts, "/")
        printf "%7.2f  %s/%s  %s", $8, $12, $16, parts[n]
        if ($8 + 0 < threshold) { printf "  BELOW THRESHOLD"; below = 1 }
        printf "\n"
        seen = 1
    }
    END {
        if (!seen) { print "no file measured"; exit 1 }
        exit below
    }' "$json"
