#!/usr/bin/env bats
# Unit tests of packages/keel-wordpress/lib/maintainer, which the
# maintainer scripts of the package keel-wordpress run as root on every
# node (handbook decision 0109): it moves the copies of an older image,
# links the must-use plugins, runs keel-wordpress-update --setup and
# reloads nginx.
#
# The script runs for real against a scratch root (KEEL_TEST_ROOT). The
# commands it gives work to are stubs: dpkg-query, systemctl, nginx and
# deb-systemd-invoke first in PATH, keel-wordpress-update and the Coraza
# state script under the scratch root. Each stub writes one line per call
# into a log that the tests read. No test needs root.

bats_require_minimum_version 1.5.0

setup() {
    # the directories of root that the helper checks: no group write
    umask 022
    REPO="$BATS_TEST_DIRNAME/.."
    MAINT="$REPO/packages/keel-wordpress/lib/maintainer"
    S="$BATS_TEST_TMPDIR"
    R="$S/root"
    CALLS="$S/calls"
    OWNED="$S/owned"
    : > "$CALLS"
    : > "$OWNED"
    mkdir -p "$R/usr/share/keel-wordpress/mu-plugins" \
        "$R/var/www/wordpress/wp-content" "$R/usr/local/bin" \
        "$R/usr/local/sbin" "$R/etc/systemd/system" "$R/usr/sbin"
    chmod 0755 "$R/var/www/wordpress" "$R/var/www/wordpress/wp-content"
    echo '<?php // a' > "$R/usr/share/keel-wordpress/mu-plugins/keel-core-update.php"
    echo '<?php // b' > "$R/usr/share/keel-wordpress/mu-plugins/keel-replica.php"

    STUBS="$S/bin"
    mkdir -p "$STUBS"
    # dpkg-query -S PATH: owned when PATH is a line of $OWNED.
    cat > "$STUBS/dpkg-query" <<EOF
#!/bin/bash
echo "dpkg-query \$*" >> "$CALLS"
[ "\$1" = -S ] && grep -qxF "\$2" "$OWNED" && { echo "pkg: \$2"; exit 0; }
exit 1
EOF
    # systemctl: is-active answers from the file $S/nginx-active.
    cat > "$STUBS/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$CALLS"
[ "\$1" = is-active ] && { [ -e "$S/nginx-active" ]; exit; }
[ -e "$S/fail-systemctl" ] && exit 1
exit 0
EOF
    for name in nginx deb-systemd-invoke; do
        cat > "$STUBS/$name" <<EOF
#!/bin/bash
echo "$name \$*" >> "$CALLS"
[ -e "$S/fail-$name" ] && exit 1
exit 0
EOF
    done
    cat > "$R/usr/sbin/keel-wordpress-update" <<EOF
#!/bin/bash
echo "keel-wordpress-update \$*" >> "$CALLS"
[ -e "$S/fail-setup" ] && exit 1
exit 0
EOF
    chmod 0755 "$STUBS"/* "$R/usr/sbin/keel-wordpress-update"
    printf '#!/bin/bash\necho "logger $*" >> "%s"\n' "$CALLS" > "$STUBS/logger"
    chmod 0755 "$STUBS/logger"
    export PATH="$STUBS:$PATH" KEEL_TEST_ROOT="$R" KEEL_TEST_ROOT_UID="$UID"
}

# a booted machine: systemd runs, and nginx runs
_machine() {
    mkdir -p "$R/run/systemd/system"
    : > "$S/nginx-active"
}

_coraza() {
    mkdir -p "$R/usr/lib/keel/overlays/coraza"
    cat > "$R/usr/lib/keel/overlays/coraza/state" <<EOF
#!/bin/bash
echo "coraza-state \$*" >> "$CALLS"
[ -e "$S/fail-coraza" ] && exit 1
exit 0
EOF
    chmod 0755 "$R/usr/lib/keel/overlays/coraza/state"
}

MU=/var/www/wordpress/wp-content/mu-plugins

# --- usage --------------------------------------------------------------------

@test "no argument or an unknown one is a usage error (2)" {
    run "$MAINT"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: maintainer configure [OLD-VERSION]|links|remove"* ]]
    run "$MAINT" purge
    [ "$status" -eq 2 ]
}

# --- the copies of an older image ---------------------------------------------

@test "configure moves the unowned commands of /usr/local to the backup directory" {
    echo old > "$R/usr/local/bin/keel-wp"
    ln -s keel-wp "$R/usr/local/bin/turnkey-wp"
    echo old > "$R/usr/local/sbin/keel-wordpress-update"
    ln -s keel-wordpress-update "$R/usr/local/sbin/turnkey-wordpress-update"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"moved /usr/local/bin/keel-wp, a copy of an older image that no package owns, to /var/backups/keel-wordpress/usr/local/bin/keel-wp"* ]]
    [ ! -e "$R/usr/local/bin/keel-wp" ]
    [ ! -L "$R/usr/local/bin/turnkey-wp" ]
    [ ! -e "$R/usr/local/sbin/keel-wordpress-update" ]
    [ "$(cat "$R/var/backups/keel-wordpress/usr/local/bin/keel-wp")" = old ]
    [ -L "$R/var/backups/keel-wordpress/usr/local/bin/turnkey-wp" ]
    [ "$(cat "$R/var/backups/keel-wordpress/usr/local/sbin/keel-wordpress-update")" = old ]
    [ -L "$R/var/backups/keel-wordpress/usr/local/sbin/turnkey-wordpress-update" ]
    [ "$(stat -c %a "$R/var/backups/keel-wordpress")" = 700 ]
}

@test "configure leaves a command of /usr/local that a package owns, and says so" {
    echo pkg > "$R/usr/local/bin/keel-wp"
    echo /usr/local/bin/keel-wp > "$OWNED"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ "$(cat "$R/usr/local/bin/keel-wp")" = pkg ]
    [[ "$output" == *"/usr/local/bin/keel-wp belongs to a package; left as it is"* ]]
}

@test "a second move keeps the first backup with a number" {
    echo first > "$R/usr/local/bin/keel-wp"
    "$MAINT" configure
    echo second > "$R/usr/local/bin/keel-wp"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ "$(cat "$R/var/backups/keel-wordpress/usr/local/bin/keel-wp")" = second ]
    [ "$(cat "$R/var/backups/keel-wordpress/usr/local/bin/keel-wp.~1~")" = first ]
}

@test "a command that cannot be moved is a warning, not a failure" {
    echo old > "$R/usr/local/bin/keel-wp"
    mkdir -p "$R/var/backups"
    : > "$R/var/backups/keel-wordpress"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: could not move /usr/local/bin/keel-wp"* ]]
    [ -e "$R/usr/local/bin/keel-wp" ]
}

@test "configure moves the unowned units of /etc/systemd/system and their enable links" {
    mkdir -p "$R/etc/systemd/system/timers.target.wants" "$R/etc/systemd/system/paths.target.wants"
    echo old > "$R/etc/systemd/system/keel-wordpress-update-minor.timer"
    echo old > "$R/etc/systemd/system/keel-wordpress-update.path"
    ln -s /etc/systemd/system/keel-wordpress-update-minor.timer \
        "$R/etc/systemd/system/timers.target.wants/keel-wordpress-update-minor.timer"
    ln -s /etc/systemd/system/keel-wordpress-update.path \
        "$R/etc/systemd/system/paths.target.wants/keel-wordpress-update.path"
    # a link of the operator to another file is not ours to remove
    ln -s /usr/lib/systemd/system/keel-wordpress-update-follow.timer \
        "$R/etc/systemd/system/timers.target.wants/keel-wordpress-update-follow.timer"
    _machine
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ ! -e "$R/etc/systemd/system/keel-wordpress-update-minor.timer" ]
    [ ! -e "$R/etc/systemd/system/keel-wordpress-update.path" ]
    [ ! -L "$R/etc/systemd/system/timers.target.wants/keel-wordpress-update-minor.timer" ]
    [ ! -L "$R/etc/systemd/system/paths.target.wants/keel-wordpress-update.path" ]
    [ -L "$R/etc/systemd/system/timers.target.wants/keel-wordpress-update-follow.timer" ]
    [ -f "$R/var/backups/keel-wordpress/etc/systemd/system/keel-wordpress-update.path" ]
    grep -qx 'systemctl daemon-reload' "$CALLS"
}

@test "moved units in an image build: no daemon-reload without systemd" {
    echo old > "$R/etc/systemd/system/keel-wordpress-update.service"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ ! -e "$R/etc/systemd/system/keel-wordpress-update.service" ]
    run ! grep -q 'daemon-reload' "$CALLS"
}

@test "no unit moved: no daemon-reload" {
    _machine
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    run ! grep -q 'daemon-reload' "$CALLS"
}

@test "a unit that a package owns is left, and a failed daemon-reload is a warning" {
    echo pkg > "$R/etc/systemd/system/keel-wordpress-update.path"
    echo old > "$R/etc/systemd/system/keel-wordpress-update.service"
    echo /etc/systemd/system/keel-wordpress-update.path > "$OWNED"
    _machine
    : > "$S/fail-systemctl"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ "$(cat "$R/etc/systemd/system/keel-wordpress-update.path")" = pkg ]
    [[ "$output" == *"keel-wordpress-update.path belongs to a package; left as it is, and it hides the unit of keel-wordpress"* ]]
    [[ "$output" == *"warning: systemctl daemon-reload failed"* ]]
}

@test "a unit that cannot be moved is a warning" {
    echo old > "$R/etc/systemd/system/keel-wordpress-update.service"
    mkdir -p "$R/var/backups"
    : > "$R/var/backups/keel-wordpress"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: could not move /etc/systemd/system/keel-wordpress-update.service"* ]]
}

@test "a masked unit stays masked" {
    ln -s /dev/null "$R/etc/systemd/system/keel-wordpress-update-minor.timer"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"/etc/systemd/system/keel-wordpress-update-minor.timer is masked; left as it is"* ]]
    [ "$(readlink "$R/etc/systemd/system/keel-wordpress-update-minor.timer")" = /dev/null ]
}

@test "an upgrade keeps a unit file of the operator in /etc/systemd/system" {
    echo mine > "$R/etc/systemd/system/keel-wordpress-update-minor.timer"
    _machine
    : > "$R/var/www/wordpress/wp-config.php"
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ "$(cat "$R/etc/systemd/system/keel-wordpress-update-minor.timer")" = mine ]
    [ ! -e "$R/var/backups/keel-wordpress" ]
    # no --setup on an upgrade: a disabled unit stays disabled
    run ! grep -q 'keel-wordpress-update --setup' "$CALLS"
}

@test "every configure moves an unowned command of /usr/local: it would hide each fix" {
    echo old > "$R/usr/local/bin/keel-wp"
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ ! -e "$R/usr/local/bin/keel-wp" ]
    [ "$(cat "$R/var/backups/keel-wordpress/usr/local/bin/keel-wp")" = old ]
}

@test "an upgrade still links the must-use plugins and reloads nginx" {
    _machine
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ -L "$R$MU/keel-replica.php" ]
    grep -qx 'deb-systemd-invoke reload nginx.service' "$CALLS"
}

@test "a warning goes to the system log too" {
    echo old > "$R/usr/local/bin/keel-wp"
    mkdir -p "$R/var/backups"
    : > "$R/var/backups/keel-wordpress"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    grep -q '^logger -t keel-wordpress -p user.warning -- could not move /usr/local/bin/keel-wp' "$CALLS"
}

# --- the must-use plugins -----------------------------------------------------

@test "links replaces the copies of the image by links to the package" {
    mkdir -p "$R$MU"
    echo '<?php // old copy' > "$R$MU/keel-replica.php"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ "$(readlink "$R$MU/keel-replica.php")" = /usr/share/keel-wordpress/mu-plugins/keel-replica.php ]
    [ "$(readlink "$R$MU/keel-core-update.php")" = /usr/share/keel-wordpress/mu-plugins/keel-core-update.php ]
    [ "$(stat -c %a "$R$MU")" = 755 ]
    [[ "$output" == *"$MU/keel-replica.php is a link to /usr/share/keel-wordpress/mu-plugins/keel-replica.php"* ]]
    [ ! -e "$R$MU/keel-replica.php.keel-new" ]
}

@test "links makes the mu-plugins directory when it is not there" {
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ -L "$R$MU/keel-replica.php" ]
}

@test "links changes nothing on a second run" {
    "$MAINT" links
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "links does nothing before WordPress is unpacked" {
    rm -rf "$R/var/www/wordpress"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ ! -e "$R/var/www/wordpress" ]
}

@test "links leaves a plugin file that a package owns, and a directory" {
    mkdir -p "$R$MU/keel-replica.php"
    echo '<?php // pkg' > "$R$MU/keel-core-update.php"
    echo "$MU/keel-core-update.php" > "$OWNED"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ -d "$R$MU/keel-replica.php" ]
    [ "$(cat "$R$MU/keel-core-update.php")" = '<?php // pkg' ]
    [[ "$output" == *"$MU/keel-core-update.php belongs to a package; left as it is"* ]]
    [[ "$output" == *"$MU/keel-replica.php is a directory; left as it is"* ]]
}

@test "links replaces a link of an older place by the link to the package" {
    mkdir -p "$R$MU"
    ln -s /somewhere/else.php "$R$MU/keel-replica.php"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ "$(readlink "$R$MU/keel-replica.php")" = /usr/share/keel-wordpress/mu-plugins/keel-replica.php ]
}

@test "links removes a link to a plugin the package does not ship, and keeps other files" {
    mkdir -p "$R$MU"
    ln -s /usr/share/keel-wordpress/mu-plugins/keel-gone.php "$R$MU/keel-gone.php"
    echo '<?php // operator' > "$R$MU/operator.php"
    ln -s /opt/elsewhere.php "$R$MU/elsewhere.php"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ ! -L "$R$MU/keel-gone.php" ]
    [ -f "$R$MU/operator.php" ]
    [ -L "$R$MU/elsewhere.php" ]
}

@test "links refuses a mu-plugins that is a link" {
    ln -s /tmp "$R$MU"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [[ "$output" == *"$MU is not a directory of root that only root can write"* ]]
}

@test "links refuses a mu-plugins that another user can write" {
    mkdir -p "$R$MU"
    chmod 0775 "$R$MU"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [[ "$output" == *"$MU is not a directory of root that only root can write"* ]]
    [ ! -L "$R$MU/keel-replica.php" ]
}

@test "links refuses a wp-content of another owner: the web user could swap mu-plugins" {
    KEEL_TEST_ROOT_UID=0 run "$MAINT" links
    [ "$status" -eq 0 ]
    [[ "$output" == *"/var/www/wordpress or its wp-content is not a directory of root that only root can write"* ]]
    [ ! -e "$R$MU" ]
}

@test "links refuses a WordPress directory that is a link" {
    mv "$R/var/www/wordpress" "$R/var/www/real"
    ln -s real "$R/var/www/wordpress"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [[ "$output" == *"is not a directory of root that only root can write"* ]]
}

@test "links: a mu-plugins that cannot be made is a warning" {
    chmod 0555 "$R/var/www/wordpress/wp-content"
    run "$MAINT" links
    chmod 0755 "$R/var/www/wordpress/wp-content"
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: could not make $MU"* ]]
}

@test "links: a link that cannot be made is a warning" {
    # a directory in the place of the temporary link: ln -T does not make
    # the link inside it
    mkdir -p "$R$MU/keel-core-update.php.keel-new/x"
    run "$MAINT" links
    [ "$status" -eq 0 ]
    [ ! -e "$R$MU/keel-core-update.php.keel-new/keel-core-update.php" ]
    [[ "$output" == *"warning: could not link $MU/keel-core-update.php"* ]]
}

# --- the setup of a configured node ------------------------------------------

@test "configure runs keel-wordpress-update --setup on a configured machine" {
    _machine
    : > "$R/var/www/wordpress/wp-config.php"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    grep -qx 'keel-wordpress-update --setup' "$CALLS"
}

@test "configure does not run --setup without wp-config.php (the image before its first boot)" {
    _machine
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    run ! grep -q 'keel-wordpress-update' "$CALLS"
}

@test "configure does not run --setup in the chroot of an image build" {
    : > "$R/var/www/wordpress/wp-config.php"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    run ! grep -qE 'keel-wordpress-update|nginx|deb-systemd-invoke' "$CALLS"
}

@test "a failed --setup is a warning, and nginx is still reloaded" {
    _machine
    : > "$R/var/www/wordpress/wp-config.php"
    : > "$S/fail-setup"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: keel-wordpress-update --setup failed"* ]]
    grep -qx 'deb-systemd-invoke reload nginx.service' "$CALLS"
}

# --- nginx and Coraza ---------------------------------------------------------

@test "configure tests nginx, reloads it through deb-systemd-invoke and rechecks Coraza" {
    _machine
    _coraza
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [ "$(grep -E '^(nginx|deb-systemd-invoke|coraza-state)' "$CALLS")" = "nginx -t -q
deb-systemd-invoke reload nginx.service
coraza-state recheck" ]
}

@test "configure does not reload nginx when it does not run" {
    _machine
    rm -f "$S/nginx-active"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    run ! grep -qE '^(nginx|deb-systemd-invoke)' "$CALLS"
}

@test "nginx -t refuses: no reload, a warning, exit 0" {
    _machine
    _coraza
    : > "$S/fail-nginx"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"nginx -t refuses the configuration; nginx is not reloaded"* ]]
    run ! grep -qE '^(deb-systemd-invoke|coraza-state)' "$CALLS"
}

@test "a failed reload and a failed recheck are warnings" {
    _machine
    _coraza
    : > "$S/fail-deb-systemd-invoke"
    : > "$S/fail-coraza"
    run "$MAINT" configure
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: nginx was not reloaded"* ]]
    [[ "$output" == *"warning: the recheck of Coraza failed"* ]]
}

# --- remove -------------------------------------------------------------------

@test "remove takes away the links of the package and nothing else" {
    "$MAINT" links
    echo '<?php // operator' > "$R$MU/operator.php"
    ln -s /opt/elsewhere.php "$R$MU/elsewhere.php"
    run "$MAINT" remove
    [ "$status" -eq 0 ]
    [[ "$output" == *"removed the link $MU/keel-replica.php"* ]]
    [ ! -L "$R$MU/keel-replica.php" ]
    [ ! -L "$R$MU/keel-core-update.php" ]
    [ -f "$R$MU/operator.php" ]
    [ -L "$R$MU/elsewhere.php" ]
}

@test "remove leaves a mu-plugins that another user can write" {
    "$MAINT" links
    chmod 0777 "$R$MU"
    run "$MAINT" remove
    chmod 0755 "$R$MU"
    [ "$status" -eq 0 ]
    [ -L "$R$MU/keel-replica.php" ]
}

@test "remove with no WordPress does nothing" {
    rm -rf "$R/var/www/wordpress"
    run "$MAINT" remove
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# --- the lock of the cron job -------------------------------------------------

@test "configure makes the lock of the cron job, which the web user cannot make" {
    mkdir -p "$R/var/lib/keel-wordpress"
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ -f "$R/var/lib/keel-wordpress/cron.lock" ]
    [ "$(stat -c %a "$R/var/lib/keel-wordpress/cron.lock")" = 644 ]
}

@test "configure keeps a lock of the cron job that is there" {
    mkdir -p "$R/var/lib/keel-wordpress"
    echo held > "$R/var/lib/keel-wordpress/cron.lock"
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ "$(cat "$R/var/lib/keel-wordpress/cron.lock")" = held ]
}

@test "configure makes no lock when WordPress has no state directory" {
    run "$MAINT" configure 0.1.0
    [ "$status" -eq 0 ]
    [ ! -e "$R/var/lib/keel-wordpress" ]
}

@test "configure: a lock that cannot be made is a warning" {
    mkdir -p "$R/var/lib/keel-wordpress"
    chmod 0555 "$R/var/lib/keel-wordpress"
    run "$MAINT" configure 0.1.0
    chmod 0755 "$R/var/lib/keel-wordpress"
    [ "$status" -eq 0 ]
    [[ "$output" == *"could not make /var/lib/keel-wordpress/cron.lock; the cron job of WordPress does not run"* ]]
}
