#!/usr/bin/env bats
# The package keel-wordpress of packages/keel-wordpress (handbook decision
# 0109): built for real with dpkg-buildpackage, then its fields, its files,
# its links and its maintainer scripts read back. Needs dpkg-dev and
# debhelper; no root, no network. The job "packages / build" runs it with
# KEEL_PACKAGE_TEST=1, and there a missing tool is a failure; elsewhere (the
# coverage job) the file is skipped when debhelper is not installed. What
# the maintainer scripts do is tested in tests/maintainer.bats, and on a
# real node in the evidence of the pull request.

bats_require_minimum_version 1.5.0

PACKAGE_DIR="$BATS_TEST_DIRNAME/../packages/keel-wordpress"
SHARE=usr/share/keel-wordpress

setup_file() {
    if ! command -v dh >/dev/null || ! command -v dpkg-buildpackage >/dev/null; then
        if [ "${KEEL_PACKAGE_TEST:-}" = 1 ]; then
            echo "dpkg-buildpackage or debhelper is missing" >&2
            return 1
        fi
        skip "debhelper is not installed"
    fi
    BUILD=$(mktemp -d)
    export BUILD
    cp -a "$PACKAGE_DIR" "$BUILD/src"
    (cd "$BUILD/src" && dpkg-buildpackage -us -uc -b >"$BUILD/build.log" 2>&1)
    DEB=$(ls "$BUILD"/keel-wordpress_*_all.deb)
    export DEB
    dpkg-deb -x "$DEB" "$BUILD/root"
    dpkg-deb -e "$DEB" "$BUILD/control"
}

teardown_file() {
    [ -z "${BUILD:-}" ] || rm -rf "$BUILD"
}

@test "one binary package, keel-wordpress, architecture all, version of debian/changelog" {
    run dpkg-deb -f "$DEB" Package Architecture
    [ "$output" = $'Package: keel-wordpress\nArchitecture: all' ]
    version=$(dpkg-parsechangelog -l "$PACKAGE_DIR/debian/changelog" -S Version)
    [ "$(dpkg-deb -f "$DEB" Version)" = "$version" ]
    [ "$(dpkg-deb -f "$DEB" Maintainer)" = 'KeelLinux maintainers <admin@keellinux.org>' ]
}

@test "it depends on keel-web 0.4.2 or later, which includes keel-static.d" {
    run dpkg-deb -f "$DEB" Depends
    [[ "$output" == *"keel-web (>= 0.4.2)"* ]]
    [[ "$output" == *"python3"* ]]
    # nothing that would pull or restart a database of a pair
    run ! grep -qE 'mariadb|mysql|etcd|syncthing' <<<"$output"
}

@test "the commands are in /usr/bin and /usr/sbin, and nothing is in /usr/local" {
    [ -x "$BUILD/root/usr/bin/keel-wp" ]
    [ -x "$BUILD/root/usr/sbin/keel-wordpress-update" ]
    [ -x "$BUILD/root/usr/lib/keel-wordpress/update-helper.py" ]
    [ -x "$BUILD/root/usr/lib/keel-wordpress/maintainer" ]
    [ ! -e "$BUILD/root/usr/local" ]
}

@test "the TurnKey names are links to the Keel names (decision 0015)" {
    [ "$(readlink "$BUILD/root/usr/bin/turnkey-wp")" = keel-wp ]
    [ "$(readlink "$BUILD/root/usr/sbin/turnkey-wordpress-update")" = keel-wordpress-update ]
    [ -f "$BUILD/root/usr/share/man/man1/keel-wp.1.gz" ]
    [ -f "$BUILD/root/usr/share/man/man8/keel-wordpress-update.8.gz" ]
    [ -L "$BUILD/root/usr/share/man/man1/turnkey-wp.1.gz" ]
    [ -L "$BUILD/root/usr/share/man/man8/turnkey-wordpress-update.8.gz" ]
}

@test "the routes, the Coraza rules and the cron job are links in /etc to /usr/share" {
    for name in default front static; do
        [ "$(readlink "$BUILD/root/etc/nginx/keel-$name.d/60-keel-wordpress.conf")" = "/$SHARE/nginx/keel-$name.conf" ]
        cmp "$PACKAGE_DIR/nginx/keel-$name.conf" "$BUILD/root/$SHARE/nginx/keel-$name.conf"
    done
    [ "$(readlink "$BUILD/root/etc/coreruleset/plugins/keel-wordpress-before.conf")" = "/$SHARE/coraza/keel-wordpress-before.conf" ]
    grep -q 'id:10105' "$BUILD/root/$SHARE/coraza/keel-wordpress-before.conf"
    [ "$(readlink "$BUILD/root/etc/cron.d/wordpress-cron")" = "/$SHARE/cron/wordpress-cron" ]
    [ "$(stat -c %a "$BUILD/root/$SHARE/cron/wordpress-cron")" = 644 ]
}

@test "the package has no conffile: a fix of a rule always arrives" {
    [ ! -s "$BUILD/control/conffiles" ]
}

@test "every file under /etc is a link" {
    run find "$BUILD/root/etc" -type f
    [ -z "$output" ]
}

@test "the must-use plugins and the manifest are in /usr/share" {
    [ -f "$BUILD/root/$SHARE/mu-plugins/keel-replica.php" ]
    [ -f "$BUILD/root/$SHARE/mu-plugins/keel-core-update.php" ]
    cmp "$PACKAGE_DIR/wordpress.yaml" "$BUILD/root/usr/share/keel/appliances/wordpress.yaml"
}

@test "the units are in /usr/lib/systemd/system and run the command of /usr/sbin" {
    for unit in keel-wordpress-update.service keel-wordpress-update.path \
            keel-wordpress-update-minor.service keel-wordpress-update-minor.timer \
            keel-wordpress-update-follow.service keel-wordpress-update-follow.timer; do
        [ -f "$BUILD/root/usr/lib/systemd/system/$unit" ]
    done
    [ "$(grep -h '^ExecStart=' "$BUILD"/root/usr/lib/systemd/system/*.service | sort)" = "ExecStart=/usr/sbin/keel-wordpress-update --follow
ExecStart=/usr/sbin/keel-wordpress-update --minor
ExecStart=/usr/sbin/keel-wordpress-update --request" ]
    [ ! -e "$BUILD/root/etc/systemd" ]
}

@test "postinst runs the maintainer script before the units are started" {
    p="$BUILD/control/postinst"
    grep -qx '    /usr/lib/keel-wordpress/maintainer configure "$2" \\' "$p"
    mine=$(grep -n 'maintainer configure' "$p" | cut -d: -f1)
    first_dh=$(grep -n 'Automatically added by dh_installsystemd' "$p" | head -1 | cut -d: -f1)
    [ "$mine" -lt "$first_dh" ]
}

@test "the path unit and the timers are enabled and started; a service is never started" {
    p="$BUILD/control/postinst"
    for unit in keel-wordpress-update.path keel-wordpress-update-minor.timer keel-wordpress-update-follow.timer; do
        grep -qF "deb-systemd-helper enable '$unit'" "$p"
    done
    grep -qF "deb-systemd-invoke \$_dh_action 'keel-wordpress-update-follow.timer' 'keel-wordpress-update-minor.timer' 'keel-wordpress-update.path'" "$p"
    run ! grep -qE "(start|restart|_dh_action) .*'keel-wordpress-update(-minor|-follow)?\.service'" "$p"
}

@test "prerm removes the links of the must-use plugins, postrm reloads nginx only after nginx -t" {
    grep -qx '    /usr/lib/keel-wordpress/maintainer remove \\' "$BUILD/control/prerm"
    awk '/nginx -t -q/{t=NR} /deb-systemd-invoke reload nginx.service/{r=NR} END{exit !(t && r && t < r)}' \
        "$BUILD/control/postrm"
}

@test "preinst copies the unowned regular files of /etc to the backup on an install" {
    r="$BATS_TEST_TMPDIR/root"
    stubs="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$r/etc/nginx/keel-default.d" "$r/etc/nginx/keel-front.d" "$r/etc/cron.d" "$stubs"
    echo 'route of the image' > "$r/etc/nginx/keel-default.d/60-keel-wordpress.conf"
    echo 'owned' > "$r/etc/nginx/keel-front.d/60-keel-wordpress.conf"
    ln -s /usr/share/keel-wordpress/cron/wordpress-cron "$r/etc/cron.d/wordpress-cron"
    printf '#!/bin/sh\n[ "$2" = /etc/nginx/keel-front.d/60-keel-wordpress.conf ]\n' > "$stubs/dpkg-query"
    chmod 0755 "$stubs/dpkg-query"
    PATH="$stubs:$PATH" DPKG_ROOT="$r" run sh "$BUILD/control/preinst" install 0.1.0
    [ "$status" -eq 0 ]
    [ "$(cat "$r/var/backups/keel-wordpress/etc/nginx/keel-default.d/60-keel-wordpress.conf")" = 'route of the image' ]
    [ ! -e "$r/var/backups/keel-wordpress/etc/nginx/keel-front.d/60-keel-wordpress.conf" ]
    [ ! -e "$r/var/backups/keel-wordpress/etc/cron.d/wordpress-cron" ]
    [ "$(stat -c %a "$r/var/backups/keel-wordpress")" = 700 ]
    [[ "$output" == *"copied /etc/nginx/keel-default.d/60-keel-wordpress.conf of the image"* ]]
}

@test "preinst copies nothing on an upgrade, also when the files are there" {
    r="$BATS_TEST_TMPDIR/root"
    mkdir -p "$r/etc/nginx/keel-default.d"
    echo 'route' > "$r/etc/nginx/keel-default.d/60-keel-wordpress.conf"
    DPKG_ROOT="$r" run sh "$BUILD/control/preinst" upgrade 0.1.0
    [ "$status" -eq 0 ]
    [ ! -e "$r/var/backups" ]
}

@test "the maintainer scripts are valid sh" {
    for script in preinst postinst prerm postrm; do
        sh -n "$BUILD/control/$script"
    done
}
