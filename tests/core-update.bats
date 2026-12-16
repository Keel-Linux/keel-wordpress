#!/usr/bin/env bats
# Unit tests of packages/keel-wordpress/sbin/keel-wordpress-update, the one root
# executor of every core update of this appliance (decision 0107 of the
# handbook): the operator over SSH, the request of the Update button of
# wp-admin, the daily timer of the maintenance releases, the replica that
# follows the primary, and --setup for an existing node.
#
# The script is executed for real against a scratch tree. What it hands to
# another program is a stub first in PATH that writes a line per call into a
# log the tests read: wp-cli (KEEL_TEST_WP_CLI), runuser, curl, mysql,
# mysqldump, chown, install, id, logger, sendmail and systemctl. tar, cp,
# sed, flock and python3 are the real ones. No test needs root, a web
# server, a database or a network.
#
# The web user is a sentinel that no account on the machine can be called,
# so an assertion on it cannot be satisfied by the test runner's own user.

bats_require_minimum_version 1.5.0

setup() {
    # the directories of root that --setup checks: no group write
    umask 022
    REPO="$BATS_TEST_DIRNAME/.."
    UPDATE="$REPO/packages/keel-wordpress/sbin/keel-wordpress-update"

    S="$BATS_TEST_TMPDIR"
    CALLS="$S/calls"
    : > "$CALLS"
    WEB_USER=keel-test-web-user

    WPROOT="$S/wordpress"
    mkdir -p "$WPROOT/wp-admin" "$WPROOT/wp-includes" "$WPROOT/wp-content/plugins/akismet"
    _version 7.1.4
    echo old > "$WPROOT/wp-admin/old-only.php"
    : > "$WPROOT/index.php"
    echo plugin > "$WPROOT/wp-content/plugins/akismet/akismet.php"
    cat > "$WPROOT/wp-config.php" <<'EOF'
<?php
define('DB_NAME', 'wordpress');
$table_prefix = 'wp_';
define('DISABLE_WP_CRON', true);
define('AUTOMATIC_UPDATER_DISABLED', true);
define('WP_AUTO_UPDATE_CORE', false);
EOF

    STATE="$S/state"
    mkdir -p "$STATE/requests"
    ROLE_FILE="$S/role"
    MU="$S/mu-plugins"
    mkdir -p "$MU"
    echo '<?php // a' > "$MU/keel-core-update.php"
    echo '<?php // b' > "$MU/keel-replica.php"

    # What api.wordpress.org/core/stable-check/1.0/ answers: 7.2 is the
    # latest, 7.1.5 the latest of the branch 7.1.
    RELEASES="$S/releases.json"
    echo '{"7.0.9":"insecure","7.1":"outdated","7.1.4":"outdated","7.1.5":"outdated","7.2":"latest"}' \
        > "$RELEASES"

    STUBS="$S/bin"
    mkdir -p "$STUBS"
    _stub logger
    # chown: logged; it sleeps when the status it is called for holds the
    # state of $S/chown-slow (a signal then lands inside that step).
    cat > "$STUBS/chown" <<EOF
#!/bin/bash
echo "chown \$*" >> "$CALLS"
slow=\$(cat "$S/chown-slow" 2>/dev/null || true)
if [ -n "\$slow" ] && [[ "\$*" == *status.json ]] && grep -q "\"state\": \"\$slow\"" "$STATE/status.json"; then
    touch "$S/slow-now"
    sleep 30
fi
exit 0
EOF
    cat > "$STUBS/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$CALLS"
exit \${KEEL_TEST_SYSTEMCTL_CODE:-0}
EOF
    cat > "$STUBS/id" <<EOF
#!/bin/bash
echo "\${KEEL_TEST_UID:-0}"
EOF
    # install: logged, and it really makes the directory or copies the file,
    # because the script then writes into them.
    cat > "$STUBS/install" <<EOF
#!/bin/bash
echo "install \$*" >> "$CALLS"
args=("\$@")
last=\${args[-1]}
if [[ " \$* " == *" -d "* ]]; then mkdir -p "\$last"; else cp "\${args[-2]}" "\$last"; fi
exit \${KEEL_TEST_INSTALL_CODE:-0}
EOF
    cat > "$STUBS/runuser" <<EOF
#!/bin/bash
echo "runuser \$*" >> "$CALLS"
while [ "\$1" != -- ]; do shift; done
shift
exec "\$@"
EOF
    cat > "$STUBS/curl" <<EOF
#!/bin/bash
echo "curl \$*" >> "$CALLS"
[ -n "\${KEEL_TEST_CURL_FAIL:-}" ] && exit 22
cat "$RELEASES"
EOF
    cat > "$STUBS/mysql" <<EOF
#!/bin/bash
if [[ "\$*" == *"SELECT option_value FROM \\\`wp_options\\\` WHERE option_name = 'keel_core_version' wordpress" ]]; then
    echo "mysql option \$*" >> "$CALLS"
    [ -n "\${KEEL_TEST_PRIMARY_VERSION:-}" ] && echo "\$KEEL_TEST_PRIMARY_VERSION"
    exit 0
fi
if [[ "\$*" == *"information_schema.tables"* ]]; then
    if [ -e "$S/tables" ]; then cat "$S/tables"; else printf 'wp_options\nwp_posts\n'; fi
    exit 0
fi
if [[ "\$*" == *"CHECKSUM TABLE"* ]]; then
    n=\$(( \$(cat "$S/ck-n" 2>/dev/null || echo 0) + 1 ))
    echo "\$n" > "$S/ck-n"
    echo "mysql checksum \$n \$*" >> "$CALLS"
    [ -e "$S/ck-fail" ] && [ "\$n" -ge "\$(cat "$S/ck-fail")" ] && exit 1
    if [ -e "$S/checksums" ] && [ "\$n" -le "\$(wc -l < "$S/checksums")" ]; then
        sed -n "\${n}p" "$S/checksums"
    else
        echo "wordpress.wp_options 1"
    fi
    exit 0
fi
if [[ "\$*" == *"@@global.read_only"* ]]; then
    [ -n "\${KEEL_TEST_NO_DB:-}" ] && exit 1
    echo "\${KEEL_TEST_READ_ONLY:-0}"
    exit 0
fi
echo "mysql \$*" >> "$CALLS"
if [ -e "$S/mysql-slow" ]; then
    touch "$S/slow-now"
    sleep 30
fi
cat > "$S/restored.sql"
exit \${KEEL_TEST_MYSQL_CODE:-0}
EOF
    cat > "$STUBS/mysqldump" <<EOF
#!/bin/bash
echo "mysqldump \$*" >> "$CALLS"
[ -e "$WPROOT/.maintenance" ] && echo "maintenance during the dump" >> "$CALLS"
[ -e "$STATE/cron-hold" ] && echo "cron held during the dump" >> "$CALLS"
flock -n "$STATE/cron.lock" true || echo "cron lock held during the dump" >> "$CALLS"
echo "-- the dump"
exit \${KEEL_TEST_MYSQLDUMP_CODE:-0}
EOF
    cat > "$STUBS/sendmail" <<EOF
#!/bin/bash
echo "sendmail \$*" >> "$CALLS"
cat >> "$S/mail"
if [ -e "$S/mail-slow" ] && grep -q "needs the administrator" "$S/mail"; then
    touch "$S/slow-now"
    sleep 30
fi
pattern=\$(cat "$S/mail-slow-pattern" 2>/dev/null || true)
if [ -n "\$pattern" ] && [[ "\$(cat "$S/mail")" == \$pattern ]]; then
    touch "$S/slow-now"
    sleep 30
fi
EOF
    # wp-cli: logs each call (and, for a root call, its configuration and
    # its directory), fails a call that matches the pattern of _fail, and acts
    # the few answers the script reads.
    cat > "$STUBS/wp" <<EOF
#!/bin/bash
echo "wp \$*" >> "$CALLS"
if [[ " \$* " == *" --allow-root "* ]]; then
    echo "wp-root config=\${WP_CLI_CONFIG_PATH-unset} cwd=\$PWD" >> "$CALLS"
fi
if [[ " \$* " != *" --allow-root "* ]]; then
    [ -e /proc/self/fd/9 ] && echo "web wp has the lock fd" >> "$CALLS"
    [ -n "\${KEEL_TEST_WPROOT:-}" ] && echo "web wp has root's environment" >> "$CALLS"
fi
if [[ " \$* " != *" --allow-root "* ]]; then
    [ -e /proc/self/fd/8 ] && echo "web wp has the cron lock fd" >> "$CALLS"
    [ -e /proc/self/fd/7 ] && echo "web wp has fd 7" >> "$CALLS"
    echo "web wp config=\${WP_CLI_CONFIG_PATH-unset} packages=\${WP_CLI_PACKAGES_DIR-unset} cwd=\$PWD" >> "$CALLS"
fi
slow=\$(cat "$S/wp-slow" 2>/dev/null || true)
if [[ -n "\$slow" && "\$*" == \$slow ]]; then
    touch "$S/slow-now"
    sleep 30
fi
if [[ "\$*" == *"core update-db"* ]]; then
    [ -e "$WPROOT/.maintenance" ] && echo "maintenance during update-db" >> "$CALLS"
    [ -e "$STATE/cron-hold" ] && echo "cron held during update-db" >> "$CALLS"
fi
# The pattern is a file: root's wp-cli runs with an empty environment.
fail=\$(cat "$S/wp-fail" 2>/dev/null || true)
[[ -n "\$fail" && "\$*" == \$fail ]] && exit 1
path= version=
for arg in "\$@"; do
    case "\$arg" in --path=*) path=\${arg#--path=} ;; --version=*) version=\${arg#--version=} ;; esac
done
case "\$*" in
*"core download"*)
    mkdir -p "\$path/wp-admin" "\$path/wp-includes" "\$path/wp-content/plugins"
    echo new > "\$path/wp-admin/admin.php"
    printf '<?php\n\$wp_version = %s;\n' "'\$version'" > "\$path/wp-includes/version.php"
    echo new > "\$path/index.php"
    echo new > "\$path/wp-new-only.php"
    echo stock > "\$path/wp-content/plugins/hello.php"
    ;;
*"core is-installed --network"*) [ -e "$S/multisite" ] && exit 0; exit 1 ;;
*"language core update"*) [ -e "$S/noisy" ] && printf 'plugin \033]0;evil\007 says\n' ;;
esac
exit 0
EOF
    # pgrep: the wp-cli processes of the web user. $S/pgrep-busy holds how
    # many looks still find one ("always": every look).
    cat > "$STUBS/pgrep" <<EOF
#!/bin/bash
echo "pgrep \$*" >> "$CALLS"
busy=\$(cat "$S/pgrep-busy" 2>/dev/null || echo 0)
[ "\$busy" = always ] && { touch "$S/slow-now"; echo 4242; exit 0; }
[ "\$busy" -gt 0 ] || exit 1
echo \$((busy - 1)) > "$S/pgrep-busy"
echo 4242
exit 0
EOF
    chmod +x "$STUBS"/*

    PATH="$STUBS:$PATH"
    export PATH
    export KEEL_TEST_WPROOT="$WPROOT" KEEL_TEST_WP_USER="$WEB_USER"
    export KEEL_TEST_WP_CLI="$STUBS/wp" KEEL_TEST_STATE="$STATE"
    export KEEL_TEST_ROLE_FILE="$ROLE_FILE" KEEL_TEST_MU_SOURCE="$MU" KEEL_TEST_ROOT_UID="$UID"
    export KEEL_TEST_HELPER="$REPO/packages/keel-wordpress/lib/update-helper.py"
    export KEEL_TEST_QUIET_WAIT=20
}

_stub() {
    cat > "$STUBS/$1" <<EOF
#!/bin/bash
echo "$1 \$*" >> "$CALLS"
exit 0
EOF
}

_version() {
    printf '<?php\n$wp_version = %s;\n' "'$1'" > "$WPROOT/wp-includes/version.php"
}

# _chowned_to_root PATH: the boundary gave PATH to root (chown -h, in one of
# the batches of find).
_chowned_to_root() {
    grep '^chown -h root:root ' "$CALLS" | tr ' ' '\n' | grep -qxF "$1"
}

_installed() {
    sed -n "s/^\$wp_version = '\(.*\)';\$/\1/p" "$WPROOT/wp-includes/version.php"
}

# _status FIELD: one field of the status wp-admin reads.
_status() {
    python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' \
        "$STATE/status.json" "$1"
}

_fail() {
    printf '%s' "$1" > "$S/wp-fail"
}

_request() {
    printf '%s' "$1" > "$STATE/requests/core-update.json"
}

# --- the guards ---------------------------------------------------------------

@test "keel-wordpress-update refuses a caller who is not root" {
    KEEL_TEST_UID=1000 run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"keel-wordpress-update: must run as root"* ]]
    run ! grep -q '^wp ' "$CALLS"
}

@test "keel-wordpress-update refuses a target that is not a WordPress" {
    rm -f "$WPROOT/wp-includes/version.php"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a WordPress installation"* ]]
    run ! grep -q '^wp ' "$CALLS"
    run ! grep -q '^chown ' "$CALLS"
}

@test "keel-wordpress-update refuses an option it does not know" {
    run "$UPDATE" --everything
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown option --everything"* ]]
    run ! grep -q 'core download' "$CALLS"
}

@test "keel-wordpress-update stops when api.wordpress.org cannot be read" {
    KEEL_TEST_CURL_FAIL=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read the releases of WordPress"* ]]
    run ! grep -q 'core download' "$CALLS"
}

@test "keel-wordpress-update stops when api.wordpress.org names no latest release" {
    echo '{"7.1.4":"outdated"}' > "$RELEASES"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "keel-wordpress-update stops when version.php names no version" {
    echo '<?php' > "$WPROOT/wp-includes/version.php"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read the version"* ]]
}

# --- the operator over SSH ----------------------------------------------------

@test "keel-wordpress-update with no argument updates to the latest release" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.2 ]
    [ "$(_status state)" = done ]
    [ "$(_status from)" = 7.1.4 ]
    [ "$(_status to)" = 7.2 ]
    [ "$(_status source)" = ssh ]
    # the operator sees the log
    [[ "$output" == *"updating WordPress from 7.1.4 to 7.2 (ssh)"* ]]
}

@test "the new core replaces the old one and wp-content is not touched" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ "$(cat "$WPROOT/wp-admin/admin.php")" = new ]
    # a file of the old core that the new release has not got is gone
    [ ! -e "$WPROOT/wp-admin/old-only.php" ]
    [ "$(cat "$WPROOT/wp-content/plugins/akismet/akismet.php")" = plugin ]
    [ ! -e "$WPROOT/wp-content/plugins/hello.php" ]
    grep -q "^define('DB_NAME', 'wordpress');" "$WPROOT/wp-config.php"
}

@test "the release is downloaded and verified by root in a directory only root writes" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^wp --allow-root --path=$STATE/work/stage core download --version=7.2 --locale=en_US --skip-content\$" "$CALLS"
    grep -q "^wp --allow-root --path=$STATE/work/stage core verify-checksums --version=7.2\$" "$CALLS"
    grep -q "^install -d -m 0700 $STATE/work/stage\$" "$CALLS"
}

@test "root runs wp-cli only before WordPress loads, with no configuration file" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    # the only two root commands of wp-cli: download and verify-checksums
    [ "$(grep '^wp --allow-root' "$CALLS" | grep -vc -e 'core download' -e 'core verify-checksums')" -eq 0 ]
    [ "$(grep -c '^wp --allow-root' "$CALLS")" -eq 2 ]
    [ "$(grep '^wp-root ' "$CALLS" | sort -u)" = "wp-root config=/dev/null cwd=$STATE/work" ]
}

@test "everything that loads WordPress runs as the web user" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^runuser -u $WEB_USER -- env -i -C / PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www WP_CLI_CONFIG_PATH=/dev/null WP_CLI_PACKAGES_DIR=/nonexistent/keel-wp-cli-packages $STUBS/wp --path=$WPROOT core update-db\$" "$CALLS"
    grep -q "^runuser -u $WEB_USER -- env -i -C / PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www WP_CLI_CONFIG_PATH=/dev/null WP_CLI_PACKAGES_DIR=/nonexistent/keel-wp-cli-packages $STUBS/wp --path=$WPROOT core verify-checksums\$" "$CALLS"
    grep -q "^runuser -u $WEB_USER -- env -i -C / PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www WP_CLI_CONFIG_PATH=/dev/null WP_CLI_PACKAGES_DIR=/nonexistent/keel-wp-cli-packages $STUBS/wp --path=$WPROOT language core update\$" "$CALLS"
    grep -q "^runuser -u $WEB_USER -- env -i -C / PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www WP_CLI_CONFIG_PATH=/dev/null WP_CLI_PACKAGES_DIR=/nonexistent/keel-wp-cli-packages $STUBS/wp --path=$WPROOT option update keel_core_version 7.2\$" "$CALLS"
    run ! grep -q "^wp --path=$WPROOT.*--allow-root" "$CALLS"
}

@test "the database of a multisite network is upgraded for the whole network" {
    touch "$S/multisite"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "core update-db --network\$" "$CALLS"
}

@test "PHP-FPM is reloaded after the swap, so no old compiled file is served" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^systemctl reload php\*-fpm.service\$" "$CALLS"
}

@test "a reload of PHP-FPM that fails is only a warning" {
    KEEL_TEST_SYSTEMCTL_CODE=1 run "$UPDATE"
    [ "$status" -eq 0 ]
    [[ "$(_status log)" == *"warning: PHP-FPM was not reloaded"* ]]
}

@test "the site is in maintenance during the update and not after it" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -qx "maintenance during update-db" "$CALLS"
    [ ! -e "$WPROOT/.maintenance" ]
}

@test "the database and the core files are saved before the update" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^mysqldump --single-transaction --default-character-set=utf8mb4 wordpress\$" "$CALLS"
    [ "$(cat "$STATE/work/saved/database.sql")" = "-- the dump" ]
    tar -tf "$STATE/work/saved/core.tar" | grep -qx './wp-admin/old-only.php'
    run ! grep -q 'wp-content' <(tar -tf "$STATE/work/saved/core.tar")
}

@test "keel-wordpress-update puts the ownership boundary back" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    _chowned_to_root "$WPROOT/index.php"
    _chowned_to_root "$WPROOT/wp-admin"
    _chowned_to_root "$WPROOT/wp-content"
    grep -q "^chown root:$WEB_USER $WPROOT/wp-config.php\$" "$CALLS"
    [ "$(stat -c %a "$WPROOT/wp-config.php")" = 640 ]
    [ "$(stat -c %a "$WPROOT/index.php")" = 644 ]
    [ "$(stat -c %a "$WPROOT")" = 755 ]
}

# chmod follows a link. The web user can swap a file of its own directories
# for a link to /etc/shadow between the walk of find and the chmod, so root
# never walks those directories with chmod or with chown to root.
@test "the boundary does not walk the directories the web user writes" {
    echo x > "$WPROOT/wp-content/plugins/akismet/secret.php"
    chmod 0600 "$WPROOT/wp-content/plugins/akismet/secret.php"
    mkdir -p "$WPROOT/wp-content/uploads/2026"
    chmod 0700 "$WPROOT/wp-content/uploads/2026"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ "$(stat -c %a "$WPROOT/wp-content/plugins/akismet/secret.php")" = 600 ]
    [ "$(stat -c %a "$WPROOT/wp-content/uploads/2026")" = 700 ]
    run ! _chowned_to_root "$WPROOT/wp-content/plugins"
    run ! _chowned_to_root "$WPROOT/wp-content/plugins/akismet/secret.php"
    # the core and the rest of wp-content are still made root's
    [ "$(stat -c %a "$WPROOT/index.php")" = 644 ]
}

@test "keel-wordpress-update leaves the runtime directories to the web server" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    for dir in uploads cache upgrade upgrade-temp-backup plugins themes languages; do
        grep -q "^install -d -o $WEB_USER -g $WEB_USER -m 0755 $WPROOT/wp-content/$dir\$" \
            "$CALLS"
    done
    # only the directories: a chown -R would follow a hard link in them
    run ! grep -q "^chown -R" "$CALLS"
}

@test "the status is readable by the web user and written by root only" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^chown root:$WEB_USER $STATE/status.json\$" "$CALLS"
    [ "$(stat -c %a "$STATE/status.json")" = 640 ]
    [[ "$(_status log)" == *"updating WordPress from 7.1.4 to 7.2"* ]]
    [ ! -e "$STATE/status.json.new" ]
}

@test "plugin code runs with no terminal, no environment of root, no lock and a time limit" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^runuser -u $WEB_USER -- env -i -C / PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www WP_CLI_CONFIG_PATH=/dev/null WP_CLI_PACKAGES_DIR=/nonexistent/keel-wp-cli-packages $STUBS/wp " "$CALLS"
    run ! grep -q "web wp has the lock fd" "$CALLS"
    run ! grep -q "web wp has root's environment" "$CALLS"
    run ! grep -q "^runuser -u $WEB_USER -- $STUBS/wp" "$CALLS"
    # a new session as root first: nothing of the web user holds a terminal
    grep -qF 'setsid -w timeout -k 30 900 runuser -u "$WP_USER" -- \' "$UPDATE"
    grep -qF '"$WP_CLI" --path="$WPROOT" "$@" < /dev/null 7>&- 8>&- 9>&-' "$UPDATE"
}

@test "the log shown to the operator has no control characters" {
    touch "$S/noisy"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q $'\033' "$STATE/update.log"
    [[ "$output" == *"plugin ]0;evil says"* ]]
    [[ "$output" != *$'\033'* ]]
    [[ "$output" != *$'\007'* ]]
}

@test "the update is told to syslog and to root's mailbox" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^logger -t keel-wordpress-update -- WordPress updated from 7.1.4 to 7.2 (ssh)\$" "$CALLS"
    grep -q "^sendmail root\$" "$CALLS"
    grep -q "^Subject: WordPress updated from 7.1.4 to 7.2 (ssh)\$" "$S/mail"
}

@test "keel-wordpress-update VERSION takes the latest release of the branch" {
    run "$UPDATE" 7.1.5
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.1.5 ]
}

@test "keel-wordpress-update VERSION refuses a version that is not the latest" {
    run "$UPDATE" 7.0.9
    [ "$status" -eq 1 ]
    [[ "$output" == *"WordPress 7.0.9 is not the latest release (7.2) or the latest release of the branch of 7.1.4 (7.1.5)"* ]]
    [ "$(_status state)" = refused ]
    [ "$(_installed)" = 7.1.4 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "keel-wordpress-update VERSION refuses an older version even when it is in the list" {
    _version 7.2
    echo '{"7.1.5":"latest","7.2":"outdated"}' > "$RELEASES"
    run "$UPDATE" 7.1.5
    [ "$status" -eq 1 ]
    [ "$(_status state)" = refused ]
    run ! grep -q 'core download' "$CALLS"
}

@test "keel-wordpress-update says so when the latest release is installed" {
    _version 7.2
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"WordPress 7.2 is the latest release"* ]]
    run ! grep -q 'core download' "$CALLS"
    run ! grep -q '^mysqldump' "$CALLS"
}

@test "keel-wordpress-update refuses to update a replica" {
    echo role=replica > "$ROLE_FILE"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"This node is the replica of a cloud pair"* ]]
    [ "$(_status state)" = refused ]
    run ! grep -q 'core download' "$CALLS"
}

@test "a node whose database is read only is a replica" {
    KEEL_TEST_READ_ONLY=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"replica"* ]]
}

@test "a node whose database cannot be asked is not updated" {
    KEEL_TEST_NO_DB=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    run ! grep -q 'core download' "$CALLS"
}

# --- a failure puts the saved copy back ---------------------------------------

# The release is downloaded and verified before the site goes into
# maintenance and before the dump: a failure there changes nothing, and no
# old dump is loaded over writes that came after it.
@test "a download that fails stops before anything changes" {
    _fail '*core download*'
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [[ "$(_status message)" == *"Nothing was changed."* ]]
    [ "$(_installed)" = 7.1.4 ]
    run ! grep -q '^mysqldump' "$CALLS"
    run ! grep -q "^mysql wordpress" "$CALLS"
    [ ! -e "$WPROOT/.maintenance" ]
    grep -q "stopped before it changed anything" "$S/mail"
}

@test "the database is saved with the site in maintenance" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -qx "maintenance during the dump" "$CALLS"
}

@test "a failure after the swap puts the saved database and core back" {
    _fail "*core update-db*"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    [ "$(_installed)" = 7.1.4 ]
    grep -q "^mysql wordpress\$" "$CALLS"
    [ "$(cat "$S/restored.sql")" = "-- the dump" ]
    [ ! -e "$WPROOT/.maintenance" ]
    grep -q "failed, the saved copy is back" "$S/mail"
}

@test "a release that does not verify is never installed" {
    _fail "--allow-root --path=$STATE/work/stage core verify-checksums --version=7.2"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [ "$(_installed)" = 7.1.4 ]
    [ -e "$WPROOT/wp-admin/old-only.php" ]
}

@test "checksums that fail after the swap put the old core back" {
    _fail "--path=$WPROOT core verify-checksums"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    [ "$(_installed)" = 7.1.4 ]
    [ -e "$WPROOT/wp-admin/old-only.php" ]
    [ ! -e "$WPROOT/wp-admin/admin.php" ]
    [ "$(cat "$WPROOT/wp-content/plugins/akismet/akismet.php")" = plugin ]
    [[ "$(_status message)" == *"WordPress 7.1.4 runs again"* ]]
}

@test "a database upgrade that fails puts the saved copy back" {
    _fail "*core update-db*"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    grep -q "^mysql wordpress\$" "$CALLS"
}

@test "translations that do not update do not undo the update" {
    _fail "*language core update*"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ "$(_status state)" = done ]
    [[ "$(_status log)" == *"warning: the core translations were not updated"* ]]
}

@test "a database that cannot be saved stops the update before anything changes" {
    KEEL_TEST_MYSQLDUMP_CODE=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [[ "$(_status message)" == *"Nothing was changed."* ]]
    [ -e "$WPROOT/wp-admin/old-only.php" ]
    [ "$(_installed)" = 7.1.4 ]
    [ ! -e "$WPROOT/.maintenance" ]
}

@test "a wp-config.php with no database name stops the update before anything changes" {
    sed -i '/DB_NAME/d' "$WPROOT/wp-config.php"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    run ! grep -q '^mysqldump' "$CALLS"
}

@test "a copy that cannot be put back is a failure, said as one" {
    _fail '*core update-db*'
    KEEL_TEST_MYSQL_CODE=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = failed ]
    [[ "$(_status message)" == *"update.log"* ]]
    grep -q "could not be put back" "$S/mail"
}

# --- the request of wp-admin ----------------------------------------------------

@test "--request does nothing when there is no request" {
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/status.json" ]
    run ! grep -q 'curl' "$CALLS"
}

# The request is removed when it is read: a failure after that must still
# leave an answer in wp-admin, or the button looks dead.
@test "--request says so in wp-admin when api.wordpress.org cannot be read" {
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    KEEL_TEST_CURL_FAIL=1 run "$UPDATE" --request
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [ "$(_status to)" = 7.2 ]
    [[ "$(_status message)" == *"cannot read the releases of WordPress"*"Nothing was changed."* ]]
    [ ! -e "$STATE/requests/core-update.json" ]
}

@test "--request updates to the version of a valid request and removes it" {
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.2 ]
    [ ! -e "$STATE/requests/core-update.json" ]
    [ "$(_status state)" = done ]
    [ "$(_status source)" = "panel, user 1" ]
}

@test "--request reinstalls the installed release when it is the latest" {
    _version 7.2
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    grep -q 'core download --version=7.2' "$CALLS"
    [ "$(_status state)" = done ]
}

@test "--request refuses a version that is not the latest, and says so" {
    _request '{"action":"core-update","version":"7.0.9","user":1,"time":1765800000}'
    run "$UPDATE" --request
    # an answer, not a failure of the service
    [ "$status" -eq 0 ]
    [ "$(_status state)" = refused ]
    [ "$(_installed)" = 7.1.4 ]
    [ ! -e "$STATE/requests/core-update.json" ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--request refuses a request that is not valid, without printing it" {
    local bad
    for bad in 'not json' \
        '["core-update"]' \
        '{"action":"core-update","version":"7.2","user":1}' \
        '{"action":"core-update","version":"7.2","user":1,"time":1,"file":"/etc/shadow"}' \
        '{"action":"plugin-update","version":"7.2","user":1,"time":1}' \
        '{"action":"core-update","version":"7.2; rm -rf /","user":1,"time":1}' \
        '{"action":"core-update","version":7.2,"user":1,"time":1}' \
        '{"action":"core-update","version":"7.2","user":"1","time":1}' \
        '{"action":"core-update","version":"7.2","user":true,"time":1}' \
        '{"action":"core-update","version":"7.2","user":0,"time":1}' \
        ''; do
        _request "$bad"
        run "$UPDATE" --request
        [ "$status" -eq 0 ]
        [ "$(_status state)" = refused ]
        [[ "$(_status message)" == "The request was not valid: "* ]]
        [ ! -e "$STATE/requests/core-update.json" ]
    done
    run ! grep -q 'core download' "$CALLS"
    run ! grep -q 'rm -rf /' "$STATE/status.json"
}

@test "--request refuses a request that is too large" {
    _request "$(head -c 2000 /dev/zero | tr '\0' x)"
    run "$UPDATE" --request
    [ "$(_status state)" = refused ]
    [[ "$(_status message)" == *"too large"* ]]
}

@test "--request does not follow a link the web user put in place of the request" {
    echo 'root:secret-hash:1:' > "$S/shadow"
    ln -s "$S/shadow" "$STATE/requests/core-update.json"
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = refused ]
    [ ! -L "$STATE/requests/core-update.json" ]
    # the link is gone, the file it named is not, and nothing of it is shown
    [ -e "$S/shadow" ]
    run ! grep -q 'secret-hash' "$STATE/status.json"
}

@test "--request refuses a directory in place of the request, and removes it" {
    # left in place, the path unit would start the service again and again
    mkdir -p "$STATE/requests/core-update.json/deep"
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = refused ]
    [ ! -e "$STATE/requests/core-update.json" ]
}

@test "--request takes one update in 10 minutes" {
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$(_status state)" = done ]
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800001}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = refused ]
    [[ "$(_status message)" == *"less than 10 minutes ago"* ]]
    [ "$(grep -c 'core download' "$CALLS")" -eq 1 ]
    # an update older than 10 minutes does not count
    touch -d '-11 minutes' "$STATE/work/last-run"
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800002}'
    run "$UPDATE" --request
    [ "$(_status state)" = done ]
}

@test "--request on a replica is refused with the reason, and removed" {
    echo role=replica > "$ROLE_FILE"
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = refused ]
    [ "$(_status to)" = 7.2 ]
    [[ "$(_status message)" == *"Update WordPress on the primary node"* ]]
    [ ! -e "$STATE/requests/core-update.json" ]
}

# --- the daily timer ------------------------------------------------------------

@test "--minor takes the latest release of the branch, never the new major" {
    run "$UPDATE" --minor
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.1.5 ]
    [ "$(_status source)" = automatic ]
    grep -q "WordPress updated from 7.1.4 to 7.1.5 (automatic)" "$S/mail"
}

@test "--minor does nothing when the branch is up to date" {
    _version 7.1.5
    run "$UPDATE" --minor
    [ "$status" -eq 0 ]
    run ! grep -q 'core download' "$CALLS"
    [ ! -e "$STATE/status.json" ]
}

@test "--minor does nothing on a replica, and says nothing" {
    echo role=replica > "$ROLE_FILE"
    run "$UPDATE" --minor
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$STATE/status.json" ]
}

# --- the replica follows the primary ----------------------------------------------

@test "--follow stops before anything changes when the release does not download" {
    _fail '*core download*'
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [ ! -e "$STATE/work/saved/core.tar" ]
}

@test "--follow does nothing on the primary" {
    KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow takes the version the primary recorded, and touches no database" {
    echo role=replica > "$ROLE_FILE"
    KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.2 ]
    [ "$(_status state)" = done ]
    [ "$(_status source)" = follow ]
    run ! grep -q '^mysqldump' "$CALLS"
    run ! grep -q 'update-db' "$CALLS"
    run ! grep -q 'option update' "$CALLS"
    _chowned_to_root "$WPROOT/wp-admin"
}

@test "--follow does nothing when the replica has the version of the primary" {
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.1.4 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow does nothing when the primary recorded no version" {
    KEEL_TEST_READ_ONLY=1 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow reads the recorded version as root from the database, not through WordPress" {
    echo role=replica > "$ROLE_FILE"
    KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    grep -q "^mysql option -N -B -e SELECT option_value FROM \`wp_options\` WHERE option_name = 'keel_core_version' wordpress\$" "$CALLS"
    run ! grep -q 'option get' "$CALLS"
}

@test "--follow refuses a recorded version that is not a release of WordPress" {
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.9 run "$UPDATE" --follow
    run ! grep -q 'core download' "$CALLS"
    grep -q "7.9 is not a release of WordPress" "$STATE/update.log"
}

# A plugin can write any value into the option on the primary, and it
# replicates: the replica must not go back to an old or insecure release.
@test "--follow refuses an older release and an insecure one" {
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.0.9 run "$UPDATE" --follow
    [ "$status" -eq 1 ]
    grep -q "7.0.9 is not newer than 7.1.4" "$STATE/update.log"
    echo '{"7.1.4":"outdated","7.1.5":"insecure","7.2":"latest"}' > "$RELEASES"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.1.5 run "$UPDATE" --follow
    [ "$status" -eq 1 ]
    grep -q "7.1.5 is insecure" "$STATE/update.log"
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow does nothing when wp-config.php names no table prefix" {
    sed -i '/table_prefix/d' "$WPROOT/wp-config.php"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    [ "$status" -eq 0 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow stops when api.wordpress.org cannot be read" {
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 KEEL_TEST_CURL_FAIL=1 run "$UPDATE" --follow
    [ "$status" -eq 1 ]
    run ! grep -q 'core download' "$CALLS"
}

@test "--follow refuses a recorded value that is not a version" {
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION='7.2/../x' run "$UPDATE" --follow
    run ! grep -q 'core download' "$CALLS"
    grep -q "which is not a WordPress version" "$STATE/update.log"
}

@test "--follow keeps the old core when the release does not verify" {
    _fail "--path=$WPROOT core verify-checksums"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 run "$UPDATE" --follow
    # a replica that keeps its old core works: a warning in the status and
    # the mail, not a failed unit
    [ "$status" -eq 0 ]
    [ "$(_installed)" = 7.1.4 ]
    [ -e "$WPROOT/wp-admin/old-only.php" ]
    [ "$(_status state)" = restored ]
}

# --- an existing node -----------------------------------------------------------

@test "--setup makes the request directory the web user can write and not read" {
    rm -rf "$STATE"
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    grep -q "^install -d -o root -g root -m 0755 $STATE\$" "$CALLS"
    grep -q "^install -d -o root -g $WEB_USER -m 0730 $STATE/requests\$" "$CALLS"
    grep -q "^install -d -o root -g root -m 0700 $STATE/work\$" "$CALLS"
}

@test "--setup links the must-use plugins of the package" {
    mkdir -p "$WPROOT/wp-content/mu-plugins"
    echo '<?php // an old copy' > "$WPROOT/wp-content/mu-plugins/keel-replica.php"
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    [ "$(readlink "$WPROOT/wp-content/mu-plugins/keel-core-update.php")" = "$MU/keel-core-update.php" ]
    [ "$(readlink "$WPROOT/wp-content/mu-plugins/keel-replica.php")" = "$MU/keel-replica.php" ]
    [ "$(cat "$WPROOT/wp-content/mu-plugins/keel-core-update.php")" = '<?php // a' ]
    [ "$(cat "$WPROOT/wp-content/mu-plugins/keel-replica.php")" = '<?php // b' ]
}

@test "--setup makes the mu-plugins directory when it is not there" {
    rm -rf "$WPROOT/wp-content/mu-plugins"
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    [ -L "$WPROOT/wp-content/mu-plugins/keel-replica.php" ]
}

@test "--setup makes no link in a wp-content that another user can write" {
    chmod 0777 "$WPROOT/wp-content"
    run "$UPDATE" --setup
    chmod 0755 "$WPROOT/wp-content"
    [ "$status" -eq 1 ]
    [[ "$output" == *"wp-content is not a directory of root that only root can write"* ]]
    [ ! -e "$WPROOT/wp-content/mu-plugins/keel-replica.php" ]
}

@test "--setup makes no link through a mu-plugins that is a link" {
    mkdir -p "$S/elsewhere"
    ln -s "$S/elsewhere" "$WPROOT/wp-content/mu-plugins"
    run "$UPDATE" --setup
    [ "$status" -eq 1 ]
    [[ "$output" == *"mu-plugins is not a directory of root that only root can write"* ]]
    [ -z "$(ls -A "$S/elsewhere")" ]
}

@test "--setup turns the plugin, theme and translation updates of WordPress back on" {
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    run ! grep -q AUTOMATIC_UPDATER_DISABLED "$WPROOT/wp-config.php"
    grep -qx "define('WP_AUTO_UPDATE_CORE', false);" "$WPROOT/wp-config.php"
    grep -qx "define('DISABLE_WP_CRON', true);" "$WPROOT/wp-config.php"
}

@test "--setup refuses a wp-config.php that would let WordPress update the core" {
    sed -i '/WP_AUTO_UPDATE_CORE/d' "$WPROOT/wp-config.php"
    run "$UPDATE" --setup
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not set WP_AUTO_UPDATE_CORE to false"* ]]
    run ! grep -q '^systemctl enable' "$CALLS"
}

# The keel-wordpress-update of 19.0-26 and older gave upgrade-temp-backup
# and all in it to root: WordPress then cannot move the old version of a
# plugin there, and every plugin update in wp-admin fails with
# fs_temp_backup_move. Seen on a real node. What is there is only the
# temporary copy of a plugin or a theme during its update.
@test "--setup removes what root owns in upgrade-temp-backup, so plugin updates work again" {
    local backup="$WPROOT/wp-content/upgrade-temp-backup"
    mkdir -p "$backup/plugins/old-plugin" "$backup/themes"
    echo old > "$backup/plugins/old-plugin/old.php"
    # id is a stub here: the owner of the test tree plays root.
    KEEL_TEST_ROOT_UID=$(stat -c %u "$backup") run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    [ ! -e "$backup/plugins" ]
    [ ! -e "$backup/themes" ]
    grep -q "^install -d -o $WEB_USER -g $WEB_USER -m 0755 $backup\$" "$CALLS"
}

@test "--setup keeps what the web user owns in upgrade-temp-backup" {
    local backup="$WPROOT/wp-content/upgrade-temp-backup"
    mkdir -p "$backup/plugins"
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    [ -d "$backup/plugins" ]
}

@test "--setup leaves a link in place of upgrade-temp-backup and what it names" {
    local outside="$BATS_TEST_TMPDIR/outside"
    mkdir -p "$outside/keep"
    rm -rf "$WPROOT/wp-content/upgrade-temp-backup"
    ln -s "$outside" "$WPROOT/wp-content/upgrade-temp-backup"
    KEEL_TEST_ROOT_UID=$(stat -c %u "$outside") run "$UPDATE" --setup
    [ -d "$outside/keep" ]
}

# The boundary of --setup must not run beside an update that swaps or puts
# back the core.
@test "--setup waits for an update that holds the lock" {
    mkdir -p "$STATE/work"
    flock "$STATE/work/lock" sleep 3 &
    sleep 0.5
    local start=$SECONDS elapsed
    run "$UPDATE" --setup
    elapsed=$((SECONDS - start))
    wait
    [ "$status" -eq 0 ]
    [ "$elapsed" -ge 2 ]
}

@test "--setup puts the ownership boundary back" {
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    _chowned_to_root "$WPROOT/index.php"
    grep -q "^install -d -o $WEB_USER -g $WEB_USER -m 0755 $WPROOT/wp-content/plugins\$" "$CALLS"
}

@test "--setup enables the path unit and the two timers" {
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    grep -q '^systemctl daemon-reload$' "$CALLS"
    grep -q '^systemctl enable --now keel-wordpress-update.path keel-wordpress-update-minor.timer keel-wordpress-update-follow.timer$' "$CALLS"
}

# --- the names that must not come from the caller's environment ----------------

@test "USER in the environment does not decide who owns wp-content" {
    # Reading `${USER:-www-data}` would take root's login environment, where
    # USER is root, and hand every runtime directory to root:root.
    USER=root run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^install -d -o $WEB_USER -g $WEB_USER -m 0755 $WPROOT/wp-content/uploads\$" "$CALLS"
    run ! _chowned_to_root "$WPROOT/wp-content/uploads"
}

@test "WPROOT in the environment does not decide what this script rewrites" {
    WPROOT=/ WP_USER=root WP_CLI=/bin/true run "$UPDATE"
    [ "$status" -eq 0 ]
    _chowned_to_root "$KEEL_TEST_WPROOT/index.php"
    run ! _chowned_to_root /etc
}


# --- no write is lost (2026-12-16, coordinator) ---------------------------------
# The cron job of WordPress runs as the web user and does not see the
# maintenance mode. So the executor holds it for the whole window, waits for
# the wp-cli processes of the web user to end, and only then copies the
# database. A copy is put back only when nothing else wrote after it.

_checksums() {
    printf '%s\n' "$@" > "$S/checksums"
}

@test "the cron job is held and quiet while the database is copied and upgraded" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -qx "cron held during the dump" "$CALLS"
    grep -qx "cron lock held during the dump" "$CALLS"
    grep -qx "cron held during update-db" "$CALLS"
    [ ! -e "$STATE/cron-hold" ]
    flock -n "$STATE/cron.lock" true
}

@test "the copy waits for the wp-cli processes of the web user to end" {
    echo 2 > "$S/pgrep-busy"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ "$(grep -c "^pgrep -u $WEB_USER -f $STUBS/wp\$" "$CALLS")" -ge 3 ]
    [ "$(_status state)" = done ]
}

@test "a wp-cli process that does not end stops the update before anything changes" {
    echo always > "$S/pgrep-busy"
    KEEL_TEST_QUIET_WAIT=1 run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    [[ "$(_status message)" == *"tasks of WordPress did not end"* ]]
    run ! grep -q '^mysqldump' "$CALLS"
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/cron-hold" ]
    [ "$(_installed)" = 7.1.4 ]
}

@test "the copy waits for a cron run that holds the cron lock" {
    install -m 0644 /dev/null "$STATE/cron.lock"
    flock -s "$STATE/cron.lock" sleep 3 &
    sleep 0.5
    local start=$SECONDS elapsed
    run "$UPDATE"
    elapsed=$((SECONDS - start))
    wait
    [ "$status" -eq 0 ]
    [ "$elapsed" -ge 2 ]
}

@test "the maintenance mode does not end by itself after 10 minutes" {
    # WordPress ignores a .maintenance whose time is 10 minutes old.
    cat > "$STUBS/mysqldump" <<EOF
#!/bin/bash
sed -n 's/.*= \([0-9]*\);.*/\1/p' "$WPROOT/.maintenance" > "$S/upgrading"
echo "-- the dump"
EOF
    run "$UPDATE"
    [ "$(cat "$S/upgrading")" -ge $(( $(date +%s) + 2400 )) ]
}

@test "a failure before update-db puts the core files back and leaves the database alone" {
    # The new core files cannot be put in place (cp fails; the install
    # stub copies with cp, so the cron lock is made first).
    touch "$STATE/cron.lock"
    cat > "$STUBS/cp" <<EOF
#!/bin/bash
exit 1
EOF
    chmod +x "$STUBS/cp"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    [[ "$(_status message)" == *"The database was not changed."* ]]
    run ! grep -q "^mysql wordpress\$" "$CALLS"
    run ! grep -q "core update-db" "$CALLS"
    [ "$(_installed)" = 7.1.4 ]
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/cron-hold" ]
}

@test "a write after the copy and before update-db: no upgrade, the database is kept" {
    _checksums "wordpress.wp_options 1" "wordpress.wp_options 2"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    [[ "$(_status message)" == *"wrote to the database"* ]]
    run ! grep -q "core update-db" "$CALLS"
    run ! grep -q "^mysql wordpress\$" "$CALLS"
    [ "$(_installed)" = 7.1.4 ]
}

@test "a database that cannot be checked before update-db: no upgrade, the database is kept" {
    echo 2 > "$S/ck-fail"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    run ! grep -q "core update-db" "$CALLS"
    run ! grep -q "^mysql wordpress\$" "$CALLS"
}

@test "a database that cannot be checked before the copy stops the update" {
    echo 1 > "$S/ck-fail"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    run ! grep -q '^mysqldump' "$CALLS"
    [ ! -e "$STATE/cron-hold" ]
}

@test "a failure after update-db with no other write puts the copy back" {
    _fail "--path=$WPROOT core verify-checksums"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
    grep -q "^mysql wordpress\$" "$CALLS"
    [ "$(_installed)" = 7.1.4 ]
}

@test "a write after update-db: no automatic restore, the site stays in maintenance" {
    _fail "--path=$WPROOT core verify-checksums"
    _checksums "c 1" "c 1" "c 2" "c 3"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = held ]
    [[ "$(_status message)" == *"--held-restore"*"--held-keep"* ]]
    run ! grep -q "^mysql wordpress\$" "$CALLS"
    [ -e "$WPROOT/.maintenance" ]
    [ -e "$STATE/cron-hold" ]
    [ -e "$STATE/work/held" ]
    [ -s "$STATE/work/saved/database.sql" ]
    grep -q "needs the administrator" "$S/mail"
}

@test "a database that cannot be checked after update-db: no automatic restore" {
    _fail "--path=$WPROOT core verify-checksums"
    echo 3 > "$S/ck-fail"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = held ]
    run ! grep -q "^mysql wordpress\$" "$CALLS"
}

_held() {
    _fail "--path=$WPROOT core verify-checksums"
    _checksums "c 1" "c 1" "c 2" "c 3"
    run "$UPDATE"
    [ "$(_status state)" = held ]
    rm -f "$S/wp-fail" "$S/checksums" "$S/ck-n"
    : > "$CALLS"
}

@test "while an update is held, the timer and the panel do nothing and keep its status" {
    _held
    run "$UPDATE" --minor
    [ "$status" -eq 0 ]
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = held ]
    run ! grep -q "core download" "$CALLS"
    [ ! -e "$STATE/requests/core-update.json" ]
}

@test "while an update is held, the operator is told what to do" {
    _held
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--held-restore"* ]]
}

@test "--held-restore puts the saved copy back and ends the maintenance" {
    _held
    run "$UPDATE" --held-restore
    [ "$status" -eq 0 ]
    grep -q "^mysql wordpress\$" "$CALLS"
    [ "$(_installed)" = 7.1.4 ]
    [ "$(_status state)" = restored ]
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/cron-hold" ]
    [ ! -e "$STATE/work/held" ]
}

@test "--held-restore that cannot put the copy back keeps the hold" {
    _held
    KEEL_TEST_MYSQL_CODE=1 run "$UPDATE" --held-restore
    [ "$status" -eq 1 ]
    [ -e "$STATE/work/held" ]
    [ -e "$WPROOT/.maintenance" ]
    [ -e "$STATE/cron-hold" ]
    [ "$(_status state)" = held ]
    [[ "$(_status message)" == *"run keel-wordpress-update --held-restore again"* ]]
}

@test "a put back that fails after it removed the core files writes the maintenance again" {
    _held
    rm -f "$STATE/work/saved/core.tar"
    run "$UPDATE" --held-restore
    [ "$status" -eq 1 ]
    [ -e "$WPROOT/.maintenance" ]
    [ "$(_status state)" = held ]
}

@test "a new update removes the marker of an old --held-restore" {
    mkdir -p "$STATE/work"
    touch "$STATE/work/held-restore"
    run "$UPDATE"
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/work/held-restore" ]
}

@test "--held-keep keeps the site as it is and ends the maintenance" {
    _held
    run "$UPDATE" --held-keep
    [ "$status" -eq 0 ]
    run ! grep -q "^mysql wordpress\$" "$CALLS"
    [ "$(_installed)" = 7.2 ]
    [ "$(_status state)" = kept ]
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/cron-hold" ]
    [ ! -e "$STATE/work/held" ]
}

@test "--held-restore and --held-keep refuse when no update is held" {
    run "$UPDATE" --held-restore
    [ "$status" -eq 1 ]
    run "$UPDATE" --held-keep
    [ "$status" -eq 1 ]
}

# A restored run is a warning, not a failed unit forever: the status and
# the mail say what happened.
@test "a restored run of the units ends with success for systemd" {
    _fail "--path=$WPROOT core verify-checksums"
    _request '{"action":"core-update","version":"7.2","user":1,"time":1765800000}'
    run "$UPDATE" --request
    [ "$status" -eq 0 ]
    [ "$(_status state)" = restored ]
    run "$UPDATE" --minor
    [ "$status" -eq 0 ]
    [ "$(_status state)" = restored ]
}

@test "a restored run over SSH still ends with an error for the operator" {
    _fail "--path=$WPROOT core verify-checksums"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = restored ]
}

@test "a table name with a backtick never reaches the checksum query" {
    printf 'wp_options\nevil`; DROP DATABASE wordpress; --\n' > "$S/tables"
    run "$UPDATE"
    [ "$(_status state)" = stopped ]
    run ! grep -q 'DROP DATABASE' "$CALLS"
}

@test "plugin code gets no fd 7, even when the caller has one open" {
    "$UPDATE" 7> "$S/fd7" > "$S/out" 2>&1
    grep -q "^wp .*core update-db" "$CALLS"
    run ! grep -q "web wp has fd 7" "$CALLS"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 "$UPDATE" --follow 7> "$S/fd7" > "$S/out" 2>&1
    run ! grep -q "web wp has fd 7" "$CALLS"
}

@test "--held-restore and --held-keep, which open fd 7, run no wp-cli of the web user" {
    _held
    run "$UPDATE" --held-restore
    [ "$status" -eq 0 ]
    _held
    run "$UPDATE" --held-keep
    [ "$status" -eq 0 ]
    run ! grep -q "^runuser" "$CALLS"
}

@test "plugin code gets no cron lock" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    run ! grep -q "web wp has the cron lock fd" "$CALLS"
}

@test "--setup makes the cron lock the web user can read" {
    run "$UPDATE" --setup
    [ "$status" -eq 0 ]
    grep -q "^install -m 0644 /dev/null $STATE/cron.lock\$" "$CALLS"
}


# --- a run that is stopped (the time limit of the unit, a signal) ------------------

# _slow PATTERN: the web wp-cli command that matches PATTERN sleeps 30 s.
_slow() {
    echo "$1" > "$S/wp-slow"
}

# _interrupt: start an update, send it TERM once $S/slow-now exists.
# The run is in its own process group, and TERM goes to the whole group,
# as systemd and a Ctrl-C send it: the slow child dies too.
_interrupt() {
    setsid "$UPDATE" "$@" > "$S/out" 2>&1 &
    local pid=$! i
    for i in $(seq 1 100); do
        [ -e "$S/slow-now" ] && break
        sleep 0.1
    done
    kill -TERM -- "-$pid" 2> /dev/null || kill -TERM "$pid"
    wait "$pid" || echo "$?" > "$S/rc"
}

@test "a run stopped after the copy of the database is held, not left half done" {
    _slow "*core update-db*"
    _interrupt
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = held ]
    [[ "$(_status message)" == *"was stopped"* ]]
    [ -e "$STATE/work/held" ]
    [ -e "$WPROOT/.maintenance" ]
    [ -e "$STATE/cron-hold" ]
    grep -q "needs the administrator" "$S/mail"
}

@test "a run stopped while it waits for the cron job changes nothing and holds nothing" {
    echo always > "$S/pgrep-busy"
    KEEL_TEST_QUIET_WAIT=60 _interrupt
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = stopped ]
    [ ! -e "$STATE/cron-hold" ]
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/work/held" ]
    [ "$(_installed)" = 7.1.4 ]
}

@test "the time limit of the units is longer than the longest run" {
    # quiet (600 s) + four steps of the web user (4 x 930 s) + download,
    # copy and restore
    for unit in keel-wordpress-update.service keel-wordpress-update-minor.service; do
        grep -qx 'TimeoutStartSec=90min' "$REPO/packages/keel-wordpress/systemd/$unit"
    done
}

# wp-cli as the web user reads no file the web user can write: no
# config.yml (its require: loads PHP), no packages, no wp-cli.yml of the
# current directory.
@test "wp-cli as the web user reads no configuration of the web user" {
    run "$UPDATE"
    [ "$status" -eq 0 ]
    grep -q "^web wp config=/dev/null packages=/nonexistent/keel-wp-cli-packages cwd=/\$" "$CALLS"
    run ! grep -q "^web wp config=[^/]" "$CALLS"
}

@test "a table name the checksum cannot quote makes the database unchecked" {
    printf 'wp_options\nodd\\\\name\n' > "$S/tables"
    run "$UPDATE"
    [ "$status" -eq 1 ]
    [ "$(_status state)" = stopped ]
    run ! grep -q '^mysqldump' "$CALLS"
}

@test "--held-restore says which update it put back" {
    _held
    run "$UPDATE" --held-restore
    [ "$status" -eq 0 ]
    [ "$(_status from)" = 7.1.4 ]
    [ "$(_status to)" = 7.2 ]
    [[ "$(_status message)" == *"WordPress 7.1.4 runs again."* ]]
}

@test "a run stopped while it downloads the release says so in wp-admin" {
    _slow "*core download*"
    _interrupt
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = stopped ]
    [ ! -e "$STATE/cron-hold" ]
    [ ! -e "$WPROOT/.maintenance" ]
}

@test "a run stopped while it holds an update stays held" {
    _fail "--path=$WPROOT core verify-checksums"
    _checksums "c 1" "c 1" "c 2" "c 3"
    touch "$S/mail-slow"
    _interrupt
    [ "$(_status state)" = held ]
    [ -e "$STATE/work/held" ]
    [ -e "$WPROOT/.maintenance" ]
}

# --- a stopped --follow, --held-restore or --held-keep ---------------------------

@test "a --follow stopped while it downloads the release changes nothing" {
    _slow "*core download*"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 _interrupt --follow
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = stopped ]
    [ "$(_installed)" = 7.1.4 ]
}

@test "a --follow stopped after the new core is in place puts the old core back" {
    _slow "--path=$WPROOT core verify-checksums"
    KEEL_TEST_READ_ONLY=1 KEEL_TEST_PRIMARY_VERSION=7.2 _interrupt --follow
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = restored ]
    [[ "$(_status message)" == *"was stopped"* ]]
    [ "$(_installed)" = 7.1.4 ]
    [ -e "$WPROOT/wp-admin/old-only.php" ]
    [ ! -e "$WPROOT/wp-new-only.php" ]
    grep -q "could not take WordPress 7.2" "$S/mail"
}

@test "a --held-restore stopped while it loads the database stays held" {
    _held
    touch "$S/mysql-slow"
    rm -f "$S/mail"
    _interrupt --held-restore
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = held ]
    [[ "$(_status message)" == *"was stopped"*"--held-restore"* ]]
    [ -e "$STATE/work/held" ]
    [ -e "$STATE/work/held-restore" ]
    # the operator sees the hold, and the log is not copied into itself
    grep -q "^held: " "$S/out"
    [ "$(grep -c "putting the saved database" "$STATE/update.log")" -eq 1 ]
    [ -e "$WPROOT/.maintenance" ]
    [ -e "$STATE/cron-hold" ]
    grep -q "needs the administrator" "$S/mail"
}

@test "a signal while --held-keep writes its result is ignored: the run ends kept" {
    _held
    echo kept > "$S/chown-slow"
    _interrupt --held-keep
    [ ! -e "$S/rc" ]
    [ "$(_status state)" = kept ]
    [ ! -e "$STATE/work/held" ]
    [ ! -e "$WPROOT/.maintenance" ]
    [ ! -e "$STATE/cron-hold" ]
}

@test "after a stopped --held-restore, --held-keep is refused and --held-restore ends it" {
    _held
    touch "$S/mysql-slow"
    _interrupt --held-restore
    [[ "$(_status message)" == *"run keel-wordpress-update --held-restore again"* ]]
    rm -f "$S/mysql-slow"
    run "$UPDATE" --held-keep
    [ "$status" -eq 1 ]
    [[ "$output" == *"--held-restore again"* ]]
    [ "$(_status state)" = held ]
    [ -e "$STATE/work/held" ]
    run "$UPDATE" --held-restore
    [ "$status" -eq 0 ]
    [ "$(_status state)" = restored ]
    [ ! -e "$STATE/work/held" ]
    [ ! -e "$STATE/work/held-restore" ]
}

@test "a signal while a failed update puts its saved copy back holds it for --held-restore only" {
    _fail "--path=$WPROOT core verify-checksums"
    touch "$S/mysql-slow"
    _interrupt
    [ "$(cat "$S/rc")" -ne 0 ]
    [ "$(_status state)" = held ]
    [[ "$(_status message)" == *"run keel-wordpress-update --held-restore again"* ]]
    [ -e "$STATE/work/held-restore" ]
    [ -e "$WPROOT/.maintenance" ]
    rm -f "$S/mysql-slow"
    run "$UPDATE" --held-keep
    [ "$status" -eq 1 ]
    run "$UPDATE" --held-restore
    [ "$status" -eq 0 ]
    [ "$(_status state)" = restored ]
    [ "$(_installed)" = 7.1.4 ]
}

@test "a failed update that puts its copy back leaves no marker" {
    _fail "--path=$WPROOT core verify-checksums"
    run "$UPDATE"
    [ "$(_status state)" = restored ]
    [ ! -e "$STATE/work/held-restore" ]
}
