#!/usr/bin/env bats
# The recipe of the wordpress layer (handbook decision 0059): a layer on
# lnmp, nginx and PHP-FPM, nothing of Apache. These read the files of the
# recipe; the build and the booted image prove the rest.

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

# the package lines of plan/main, comments removed
packages() {
    sed -e 's|/\*.*\*/||g' "$REPO/plan/main" | sed -e '/\/\*/,/\*\//d' \
        | grep -vE '^\s*(#|$)' | awk '{print $1}'
}

# a file without its comment lines
code() {
    grep -vE '^\s*(#|$)' "$1"
}

@test "recipe: the plan asks for nothing of Apache" {
    run packages
    for name in apache2 libapache2-mod-php libapache2-mod-security2 \
            libapache2-mod-evasive webmin-apache php adminer; do
        if printf '%s\n' "$output" | grep -qx "$name"; then
            echo "plan/main asks for $name"
            return 1
        fi
    done
}

@test "recipe: the plan has the WordPress modules of PHP and the tools" {
    for name in php-cli php-gd php-zip php-imagick php-curl php-xml php-mbstring \
            php-intl unzip curl inithooks confconsole keel; do
        packages | grep -qx "$name"
    done
}

@test "recipe: the plan does not repeat what lnmp carries" {
    run packages
    for name in php-fpm php-mysql mariadb-client nginx; do
        if printf '%s\n' "$output" | grep -qx "$name"; then
            echo "plan/main names $name, which the parent layer installs"
            return 1
        fi
    done
}

@test "recipe: the plan includes no TurnKey web stack" {
    run ! grep -E '^#include <turnkey/(lamp|apache|mysql|php)' "$REPO/plan/main"
    grep -qx '#include <turnkey/base>' "$REPO/plan/main"
}

@test "recipe: no Apache mk file, PHP-FPM's mk file instead" {
    run code "$REPO/Makefile"
    [ "$status" -eq 0 ]
    run ! grep -E 'apache|lamp|adminer|nginx-php-mysql|turnkey/mysql\.mk' <<< "$output"
    grep -qx 'include $(FAB_PATH)/common/mk/turnkey/php-fpm.mk' "$REPO/Makefile"
}

@test "recipe: the PHP limits of a media library are kept" {
    grep -qx 'PHP_MEMORY_LIMIT = 256M' "$REPO/Makefile"
    grep -qx 'PHP_UPLOAD_MAX_FILESIZE = 64M' "$REPO/Makefile"
    grep -qx 'PHP_POST_MAX_SIZE = 64M' "$REPO/Makefile"
    grep -qx 'PHP_MAX_EXECUTION_TIME = 120' "$REPO/Makefile"
}

@test "recipe: the panel opens SSH, HTTP, HTTPS and Webmin only" {
    grep -qx 'WEBMIN_FW_TCP_INCOMING = 22 80 443 12321' "$REPO/Makefile"
}

@test "recipe: the build tools are copied into the tree before the conf scripts" {
    grep -q 'bin/keel-wordpress-image-check' "$REPO/Makefile"
    grep -q 'bin/keel-project-packages' "$REPO/Makefile"
}

@test "recipe: the conf script asks nginx, not Apache, and PHP-FPM's php.ini" {
    run code "$REPO/conf.d/main"
    run ! grep -E 'apache|a2en|a2dis|apache2ctl' <<< "$output"
    code "$REPO/conf.d/main" | grep -qF 'nginx -t'
    code "$REPO/conf.d/main" | grep -qF '/etc/php/?.?/fpm/php.ini'
}

@test "recipe: the conf script does not create the WordPress schema" {
    run bash -c "grep -vE '^\s*#' '$REPO/conf.d/main' | grep 'CREATE DATABASE'"
    [ "$status" -ne 0 ]
}

@test "recipe: the conf script keeps the account of WordPress unable to log in" {
    code "$REPO/conf.d/main" | grep -qF "DB_INVALID_HASH='*THISISNOTAVALIDPASSWORDTHATCANBEUSEDHERE'"
    code "$REPO/conf.d/main" | grep -qF 'DB_HOSTS="localhost ::1 127.0.0.1"'
}

@test "recipe: the conf script validates the manifest and runs the image check" {
    code "$REPO/conf.d/main" | grep -qF 'keel manifest validate wordpress'
    code "$REPO/conf.d/main" | grep -qF 'keel-wordpress-image-check'
}

@test "recipe: PHP runs as the web user of nginx and the cron job does not use the web" {
    run code "$REPO/packages/keel-wordpress/cron/wordpress-cron"
    run ! grep -E 'curl|wp-cron.php' <<< "$output"
    code "$REPO/packages/keel-wordpress/cron/wordpress-cron" \
        | grep -qF '/usr/local/bin/wp --path=/var/www/wordpress cron event run --due-now'
}

# The maintenance mode of WordPress stops only web requests. The update of
# the core holds the job, so nothing writes to the database after its copy
# (decision 0107).
@test "recipe: the cron job does not start while the core update holds it, and runs under its lock" {
    job=$(code "$REPO/packages/keel-wordpress/cron/wordpress-cron" | grep -E '^\*/5')
    [[ "$job" == *"&& [ ! -e /var/lib/keel-wordpress/cron-hold ] &&"* ]]
    [[ "$job" == *"&& flock -n -s /var/lib/keel-wordpress/cron.lock /usr/local/bin/wp --path=/var/www/wordpress cron event run --due-now"* ]]
    grep -qx 'CRON_HOLD="$STATE/cron-hold"' "$REPO/packages/keel-wordpress/sbin/keel-wordpress-update"
    grep -qx 'CRON_LOCK="$STATE/cron.lock"' "$REPO/packages/keel-wordpress/sbin/keel-wordpress-update"
    code "$REPO/conf.d/main" | grep -qF 'install -o root -g root -m 0644 /dev/null /var/lib/keel-wordpress/cron.lock'
}

@test "recipe: the must-use plugin stops the cron of WordPress while the core update holds it" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-core-update.php"
    grep -qF "const KEEL_CORE_UPDATE_CRON_HOLD = '/var/lib/keel-wordpress/cron-hold';" "$f"
    grep -qF "defined('DOING_CRON') && DOING_CRON" "$f"
    grep -qF "WP_CLI::add_hook('before_invoke:cron event run'" "$f"
    for state in held kept; do
        grep -qF "case '$state':" "$f"
    done
    grep -qF "array('stopped', 'restored', 'failed', 'refused', 'held', 'kept')" "$f"
}

@test "recipe: the cron job waits for the mark of a ready site" {
    job=$(code "$REPO/packages/keel-wordpress/cron/wordpress-cron" | grep -E '^\*/5')
    [[ "$job" == *"www-data [ -e /var/www/.keel-wordpress-ready ] && "* ]]
    grep -qx 'WORDPRESS_READY="${WORDPRESS_READY:-/var/www/.keel-wordpress-ready}"' \
        "$REPO/overlay/usr/lib/inithooks/lib/wordpress.sh"
}

# The replica of a cloud advanced pair mailed root the errors of a run at
# its first pairing (BR2, 2026-11-06, keel 0.23.89): the job ran at 23:25:01,
# keel set read_only at 23:24:47 and replaced the schema with the copy of the
# primary at 23:25:03. The job now runs only when keel does not say that the
# node is a replica and the server answers that it takes writes (0). A server
# that cannot be asked gets no run: its events would fail too.
@test "recipe: the cron job runs only on a node that keel does not call a replica and whose server takes writes" {
    job=$(code "$REPO/packages/keel-wordpress/cron/wordpress-cron" | grep -E '^\*/5')
    [[ "$job" == *"SELECT @@global.read_only"* ]]
    [[ "$job" == *"! grep -qx role=replica /var/lib/keel/role"* ]]
    [[ "$job" == *'= 0 ] && flock -n -s /var/lib/keel-wordpress/cron.lock /usr/local/bin/wp'* ]]
    [[ "$job" != *'!= 1 ]'* ]]
    # asked with the account of wp-config.php (www-data over the socket)
    [[ "$job" == *"/usr/local/bin/wp --path=/var/www/wordpress eval 'echo (int) \$GLOBALS[\"wpdb\"]->get_var(\"SELECT @@global.read_only\");'"* ]]
    [[ "$job" != *"/usr/bin/mysql"* ]]
    # the schedule part of the line is run by sh: the test of the guard
    run sh -c '[ "$(echo 1)" = 0 ]'
    [ "$status" -ne 0 ]
    run sh -c '[ "$(echo 0)" = 0 ]'
    [ "$status" -eq 0 ]
    run sh -c '[ "$(false)" = 0 ]'
    [ "$status" -ne 0 ]
}

@test "recipe: no file of the overlay is an Apache file" {
    [ ! -e "$REPO/overlay/etc/apache2" ]
}

# a NAME=VALUE line of conf.d/main, the value
pin() {
    sed -n "s|^$1=||p" "$REPO/conf.d/main"
}

@test "recipe: the WordPress pin is a release and a SHA-256" {
    [[ "$(pin WP_VERSION)" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
    [[ "$(pin WP_ARCHIVE_SHA256)" =~ ^[0-9a-f]{64}$ ]]
}

@test "recipe: the WordPress pin is not older than the release of 2026-11-06" {
    # The dashboard of an image from 7.1 said "WordPress 7.1.4 is available!
    # Please update now" (commissioning test of the ISO on BR1, 2026-11-06).
    # A new image carries the release that was current when it was built.
    floor=7.1.4
    [ "$(printf '%s\n' "$floor" "$(pin WP_VERSION)" | sort -V | head -n 1)" = "$floor" ]
}

@test "recipe: the conf script checks the archive digest, then the per file checksums" {
    grep -qF 'echo "$WP_ARCHIVE_SHA256  $WP_ARCHIVE" | sha256sum --check --strict' \
        "$REPO/conf.d/main"
    grep -qF 'keel-wp core verify-checksums --version="$WP_VERSION"' \
        "$REPO/conf.d/main"
}

@test "recipe: the conf script asks for the whole release in version.php" {
    # a prefix match lets the tree of 7.1.4 pass for a pin of 7.1
    grep -qF "grep -q \"wp_version = '\${WP_VERSION}'\"" "$REPO/conf.d/main"
}

@test "recipe: the boot test and the notes name the pinned release and its digest" {
    version=$(pin WP_VERSION)
    digest=$(pin WP_ARCHIVE_SHA256)
    grep -qxF "package_source=official WordPress $version archive pinned by SHA-256" \
        "$REPO/tests/v19.sh"
    grep -qF "integrity_evidence=WordPress $version archive SHA-256 $digest plus" \
        "$REPO/tests/v19.sh"
    grep -qF "exact WordPress $version archive SHA-256" "$REPO/docs/v19.0-testing.md"
}

@test "recipe: the changelog names the layer and the version is a number" {
    head -1 "$REPO/changelog" | grep -qE '^keel-wordpress-19\.0 \([0-9]+\) keel;'
}

@test "recipe: the web service the hook starts is nginx" {
    grep -qF 'WORDPRESS_WEB_SERVICE="${WORDPRESS_WEB_SERVICE:-nginx}"' \
        "$REPO/overlay/usr/lib/inithooks/lib/wordpress.sh"
}

@test "recipe: the confconsole screen names no web shell the panel does not open" {
    run ! grep -E '12320|Web shell' "$REPO/overlay/etc/confconsole/services.txt"
}

@test "recipe: the confconsole screen names no check page: the product ships none" {
    run ! grep -iE 'check page|keel-check' "$REPO/overlay/etc/confconsole/services.txt"
}

@test "recipe: the conf script removes the stack check of lnmp, then the image check proves it" {
    local main="$REPO/conf.d/main" rm_line check_line path
    for path in /usr/lib/inithooks/firstboot.d/40lnmp-check \
            /etc/nginx/keel-default.d/50-keel-lnmp.conf \
            /usr/share/keel-lnmp/www; do
        grep -qF "$path" "$main"
    done
    rm_line=$(grep -n '^rm -rf .*40lnmp-check' "$main" | head -1 | cut -d: -f1)
    check_line=$(grep -n '^/usr/local/lib/keel-build/keel-wordpress-image-check' "$main" | head -1 | cut -d: -f1)
    [ -n "$rm_line" ]
    [ "$rm_line" -lt "$check_line" ]
}

@test "recipe: the overlay ships no file of the stack check" {
    [ ! -e "$REPO/overlay/usr/lib/inithooks/firstboot.d/40lnmp-check" ]
    [ ! -e "$REPO/overlay/etc/nginx/keel-default.d/50-keel-lnmp.conf" ]
    [ ! -e "$REPO/overlay/usr/share/keel-lnmp" ]
}

@test "recipe: the overlay ships no console.sh: it is inithooks' file" {
    [ ! -e "$REPO/overlay/usr/lib/inithooks/lib/console.sh" ]
}

@test "recipe: the boot test reads the manifest from the assembled rootfs" {
    # The spec names the appliance, and the host that runs the boot test
    # (the runner of the image gate) holds no manifest of it: the layer ships
    # it, so keel spec apply reads it under --root.
    run python3 - "$REPO/tests/boot-test.sh" <<'PY'
import re, sys
text = open(sys.argv[1]).read().replace("\\\n", " ")
text = re.sub(r"[ \t]+", " ", text)
assert re.search(r'keel spec apply --spec "[^"]+" --root "\$BT_ROOTFS" ', text), "spec apply has no --root"
assert re.search(r'keel diff --root "\$BT_ROOTFS" ', text), "diff has no --root"
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "recipe: the boot test does not ask the archive: the runner of the image gate has no route to it" {
    # The proofs of the update path need the network of the host, and the
    # runner of the gate has none that reaches archive.keellinux.org (image
    # gate run 15: "apt-get update could not fetch"). The apt files are
    # Core's, and its boot test owns the update path. This test keeps the
    # file checks: the sources are enabled and signed, and nothing of the
    # build is left in the image.
    run grep -nE 'apt-get (update|download|-y install)|apt-cache policy' "$REPO/tests/boot-test.sh"
    [ "$status" -ne 0 ]
    grep -q 'bt_sources_verdict' "$REPO/tests/boot-test.sh"
    grep -q 'bt_build_leftovers_verdict' "$REPO/tests/boot-test.sh"
}

# keel-web 0.4.0 (decision 0079) moved the include of keel-default.d and
# keel-front.d into snippets that the sites include; the build of the
# wordpress layer on 0.4.0 failed on the old check (2026-11-06).
@test "recipe: the routes are checked through the snippets of keel-web 0.4.0" {
    code "$REPO/conf.d/main" | grep -qF "grep -qxF 'include /etc/nginx/keel-default.d/*.conf;' \"\$SNIPPETS/keel-web-site.conf\""
    code "$REPO/conf.d/main" | grep -qF "grep -qxF 'include /etc/nginx/keel-front.d/*.conf;' \"\$SNIPPETS/keel-web-front.conf\""
    code "$REPO/conf.d/main" | grep -qF 'include $SNIPPETS/keel-web-site.conf;" /etc/nginx/sites-available/keel-default'
    code "$REPO/conf.d/main" | grep -qF 'include $SNIPPETS/keel-web-front.conf;" /etc/nginx/sites-available/default-anubis'
    [ "$(code "$REPO/conf.d/main" | grep -c 'keel-web 0.4.0 is the least')" -eq 2 ]
}

# On the read-only replica of a cloud pair a login cannot be recorded, and
# the login page came back empty after a good password (BR2, 2026-11-06).
@test "recipe: the replica notice is a must-use plugin of the image" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-replica.php"
    [ -f "$f" ]
    # a link to the file of the package keel-wordpress (decision 0109)
    code "$REPO/conf.d/main" | grep -qx '/usr/lib/keel-wordpress/maintainer links'
    # it asks the server, shows the notice and refuses a login only when read only
    grep -qF "get_var('SELECT @@global.read_only')" "$f"
    grep -qF "add_filter('login_message'" "$f"
    grep -qF "}, 100);" "$f"
    grep -qF 'This node is the replica of a cloud pair.' "$f"
    grep -qF "defined('ABSPATH') || exit;" "$f"
}

# keel-wordpress#52: an upload sent to the replica got HTTP 400 from its
# read-only database, but WordPress had already moved the file into
# wp-content/uploads, a replicated path: the replica held files that are
# not the primary's. The upload is now refused before the file is moved.
@test "recipe: the replica refuses an upload before the file is written" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-replica.php"
    grep -qF "add_filter('wp_handle_upload_prefilter', 'keel_replica_refuse_upload');" "$f"
    grep -qF "add_filter('wp_handle_sideload_prefilter', 'keel_replica_refuse_upload');" "$f"
    grep -qF "\$file['error'] = KEEL_REPLICA_UPLOAD_MESSAGE;" "$f"
    # the prefilter asks the same read-only question first
    awk '/^function keel_replica_refuse_upload/,/^}/' "$f" | grep -qF 'keel_replica_read_only()'
}


# --- the core update of wp-admin (decision 0107 of the handbook) ---------------
# The Update button of wp-admin failed with "some files could not be copied":
# the core is root owned (2026-12-16). The must-use plugin keel-core-update.php
# turns the button into a request that the root units of Keel carry out.

@test "recipe: the core update plugin is a must-use plugin of the image" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-core-update.php"
    [ -f "$f" ]
    code "$REPO/conf.d/main" | grep -qx '/usr/lib/keel-wordpress/maintainer links'
    grep -qF "defined('ABSPATH') || exit;" "$f"
    # the build lints every must-use plugin with php -l
    code "$REPO/conf.d/main" | grep -qF '/usr/share/keel-wordpress/mu-plugins/*.php; do'
}

@test "recipe: the button of wp-admin writes a request and runs nothing" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-core-update.php"
    # before update-core.php does anything, only for the core actions
    grep -qF "add_action('load-update-core.php', 'keel_core_update_intercept', 1);" "$f"
    grep -qF "array('do-core-upgrade', 'do-core-reinstall')" "$f"
    # the capability and the nonce of WordPress's own form
    grep -qF "current_user_can('update_core')" "$f"
    grep -qF "check_admin_referer('upgrade-core');" "$f"
    # the version has the form of a release, the file is made, never replaced
    grep -qF "const KEEL_CORE_UPDATE_VERSION = '/^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?\$/';" "$f"
    grep -qF "@fopen(KEEL_CORE_UPDATE_REQUEST, 'x')" "$f"
    grep -qF "'/var/lib/keel-wordpress/requests/core-update.json'" "$f"
    # the four fields the root executor accepts, and nothing that runs code
    grep -qF "'action' => 'core-update'," "$f"
    run grep -nE '\b(exec|shell_exec|system|passthru|proc_open|popen)\s*\(' "$f"
    [ "$status" -eq 1 ]
}

@test "recipe: WordPress never updates the core in the background" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-core-update.php"
    grep -qF "add_filter('auto_update_core', '__return_false');" "$f"
}

@test "recipe: the notice escapes what it shows and is for administrators only" {
    f="$REPO/packages/keel-wordpress/mu-plugins/keel-core-update.php"
    grep -qF "add_action('admin_notices', 'keel_core_update_notice');" "$f"
    grep -qF "add_action('network_admin_notices', 'keel_core_update_notice');" "$f"
    grep -qF "array('dashboard', 'dashboard-network', 'update-core', 'update-core-network')" "$f"
    grep -qF "echo '<p>' . esc_html(\$line) . '</p>';" "$f"
    grep -qF "esc_html(\$log)" "$f"
    grep -qF 'keel-wordpress-update (as root)' "$f"
    # every state the executor writes has its sentence
    for state in running done stopped restored failed refused; do
        grep -qF "case '$state':" "$f"
    done
}

@test "recipe: the request directory, the work directory and the units are made at build" {
    code "$REPO/conf.d/main" | grep -qF 'install -d -o root -g "$WEB_USER" -m 0730 /var/lib/keel-wordpress/requests'
    code "$REPO/conf.d/main" | grep -qF 'install -d -o root -g root -m 0700 /var/lib/keel-wordpress/work'
    code "$REPO/conf.d/main" | grep -qF 'systemctl enable keel-wordpress-update.path keel-wordpress-update-minor.timer \'
    code "$REPO/conf.d/main" | grep -qF '    keel-wordpress-update-follow.timer'
}

@test "recipe: the path unit starts the executor for the request file" {
    u="$REPO/packages/keel-wordpress/systemd"
    grep -qx 'PathExists=/var/lib/keel-wordpress/requests/core-update.json' "$u/keel-wordpress-update.path"
    grep -qx 'Unit=keel-wordpress-update.service' "$u/keel-wordpress-update.path"
    grep -qx 'ExecStart=/usr/sbin/keel-wordpress-update --request' "$u/keel-wordpress-update.service"
    grep -qx 'ExecStart=/usr/sbin/keel-wordpress-update --minor' "$u/keel-wordpress-update-minor.service"
    grep -qx 'ExecStart=/usr/sbin/keel-wordpress-update --follow' "$u/keel-wordpress-update-follow.service"
}

@test "recipe: the executor units are hardened and use no DynamicUser" {
    for s in "$REPO"/packages/keel-wordpress/systemd/keel-wordpress-update*.service; do
        run grep -q DynamicUser <(code "$s")
        [ "$status" -eq 1 ]
        grep -qx 'ProtectSystem=strict' "$s"
        grep -qx 'ReadWritePaths=/var/www/wordpress -/var/www/.wp-cli /var/lib/keel-wordpress -/run/mysqld -/var/spool/postfix' "$s"
        grep -qx 'NoNewPrivileges=yes' "$s"
        grep -qx 'SystemCallFilter=@system-service' "$s"
        # The update waits for the wp-cli processes of the web user (pgrep):
        # ProtectProc=invisible would hide them from root (decision 0107).
        run grep -q '^ProtectProc=' "$s"
        [ "$status" -ne 0 ]
        # timeout kills the wp-cli of the web user, another uid: CAP_KILL
        grep -q '^CapabilityBoundingSet=.* CAP_KILL' "$s"
        grep -qx 'PrivateTmp=yes' "$s"
        grep -qx 'ProtectHome=read-only' "$s"
        grep -qx 'ConditionPathExists=/var/www/.keel-wordpress-ready' "$s"
        grep -qx 'Type=oneshot' "$s"
    done
}

@test "recipe: the maintenance releases are daily at a random time, the replica checks often" {
    t="$REPO/packages/keel-wordpress/systemd"
    grep -qx 'OnCalendar=daily' "$t/keel-wordpress-update-minor.timer"
    grep -qx 'RandomizedDelaySec=6h' "$t/keel-wordpress-update-minor.timer"
    grep -qx 'Persistent=true' "$t/keel-wordpress-update-minor.timer"
    grep -qx 'OnUnitActiveSec=10min' "$t/keel-wordpress-update-follow.timer"
}

@test "recipe: the image installs the package keel-wordpress from the Keel archive (decision 0109)" {
    code "$REPO/plan/main" | grep -qx 'keel-wordpress'
    code "$REPO/conf.d/main" | grep -qF 'inithooks confconsole keel keel-wordpress'
    code "$REPO/conf.d/main" | grep -qF "grep -c '^install ok installed\$') -eq 4 ]]"
    code "$REPO/conf.d/main" | grep -qx '/usr/local/lib/keel-build/keel-project-packages inithooks confconsole keel keel-wordpress'
    # every must-use plugin is checked as a link after the links are made
    code "$REPO/conf.d/main" | grep -qF 'is not a link to $plugin'
}

@test "recipe: the overlay ships no file of the package keel-wordpress" {
    [ ! -e "$REPO/overlay/usr/local" ]
    [ ! -e "$REPO/overlay/usr/share/keel-wordpress" ]
    [ ! -e "$REPO/overlay/usr/share/keel/appliances/wordpress.yaml" ]
    [ ! -e "$REPO/overlay/usr/lib/keel-wordpress" ]
    [ ! -e "$REPO/overlay/etc/nginx" ]
    [ ! -e "$REPO/overlay/etc/coreruleset" ]
    [ ! -e "$REPO/overlay/etc/cron.d" ]
    [ ! -e "$REPO/overlay/etc/systemd" ]
}

@test "recipe: the executor and its helper are in the package" {
    [ -x "$REPO/packages/keel-wordpress/sbin/keel-wordpress-update" ]
    [ -x "$REPO/packages/keel-wordpress/lib/update-helper.py" ]
    grep -qF 'HELPER="${KEEL_TEST_HELPER:-/usr/lib/keel-wordpress/update-helper.py}"' \
        "$REPO/packages/keel-wordpress/sbin/keel-wordpress-update"
}

@test "the recipe links the must-use plugins after it gives the tree to root" {
    # The helper makes a link only in directories of root that no other
    # user can write; before the chown to root the tree is the web user's.
    owner=$(grep -n '^chown -R root:root "$WPROOT"$' "$REPO/conf.d/main" | cut -d: -f1)
    links=$(grep -n '^/usr/lib/keel-wordpress/maintainer links$' "$REPO/conf.d/main" | cut -d: -f1)
    [ -n "$owner" ]
    [ -n "$links" ]
    [ "$links" -gt "$owner" ]
}
