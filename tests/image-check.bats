#!/usr/bin/env bats
# bin/keel-wordpress-image-check, which conf.d/main runs at the end of the
# build on the image tree (handbook decision 0059): it changes nothing and
# fails the build when the image is not what a first boot of Keel WordPress
# starts from. Here it runs against a scratch tree named by KEEL_CONF_ROOT.

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    CHECK="$REPO/bin/keel-wordpress-image-check"
    T="$BATS_TEST_TMPDIR/tree"
    export KEEL_CONF_ROOT="$T"
    mkdir -p "$T/etc/systemd/system/multi-user.target.wants" "$T/var/lib/dpkg" \
        "$T/etc/nginx/keel-default.d" "$T/etc/nginx/keel-front.d" "$T/usr/share/keel/appliances" \
        "$T/etc/php/8.4/fpm" "$T/var/www/wordpress/wp-includes" \
        "$T/var/www/wordpress/wp-content/uploads" "$T/var/www/wordpress/wp-content/themes" \
        "$T/var/www/wordpress/wp-content/plugins" "$T/var/www/wordpress/wp-content/languages" \
        "$T/etc/cron.d" "$T/var/lib/mysql/mysql"
    ln -s /dev/null "$T/etc/systemd/system/mariadb.socket"
    ln -s /dev/null "$T/etc/systemd/system/mariadb-extra.socket"
    ln -s /usr/lib/systemd/system/php8.4-fpm.service \
        "$T/etc/systemd/system/multi-user.target.wants/php8.4-fpm.service"
    printf 'Package: nginx\nStatus: install ok installed\n\nPackage: php8.4-fpm\nStatus: install ok installed\n\nPackage: keel-wordpress\nStatus: install ok installed\n\n' \
        > "$T/var/lib/dpkg/status"
    # The files of the package keel-wordpress, laid out as its debian/rules
    # and debian/keel-wordpress.links lay them out, and the links of the
    # must-use plugins that conf.d/main makes (maintainer links).
    P="$REPO/packages/keel-wordpress"
    SHARE="$T/usr/share/keel-wordpress"
    mkdir -p "$SHARE/nginx" "$SHARE/coraza" "$SHARE/cron" "$SHARE/mu-plugins" \
        "$T/etc/nginx/keel-static.d" "$T/etc/coreruleset/plugins" \
        "$T/var/www/wordpress/wp-content/mu-plugins" \
        "$T/etc/systemd/system/paths.target.wants" "$T/etc/systemd/system/timers.target.wants"
    for name in default front static; do
        cp "$P/nginx/keel-$name.conf" "$SHARE/nginx/"
        ln -s "/usr/share/keel-wordpress/nginx/keel-$name.conf" \
            "$T/etc/nginx/keel-$name.d/60-keel-wordpress.conf"
    done
    cp "$P/coraza/keel-wordpress-before.conf" "$SHARE/coraza/"
    ln -s /usr/share/keel-wordpress/coraza/keel-wordpress-before.conf \
        "$T/etc/coreruleset/plugins/keel-wordpress-before.conf"
    cp "$P/cron/wordpress-cron" "$SHARE/cron/"
    ln -s /usr/share/keel-wordpress/cron/wordpress-cron "$T/etc/cron.d/wordpress-cron"
    for plugin in "$P"/mu-plugins/*.php; do
        cp "$plugin" "$SHARE/mu-plugins/"
        ln -s "/usr/share/keel-wordpress/mu-plugins/${plugin##*/}" \
            "$T/var/www/wordpress/wp-content/mu-plugins/${plugin##*/}"
    done
    ln -s /usr/lib/systemd/system/keel-wordpress-update.path \
        "$T/etc/systemd/system/paths.target.wants/keel-wordpress-update.path"
    for timer in minor follow; do
        ln -s "/usr/lib/systemd/system/keel-wordpress-update-$timer.timer" \
            "$T/etc/systemd/system/timers.target.wants/keel-wordpress-update-$timer.timer"
    done
    cp "$P/wordpress.yaml" "$T/usr/share/keel/appliances/"
    : > "$T/usr/share/keel/appliances/lnmp.yaml"
    : > "$T/var/www/wordpress/wp-includes/version.php"
    printf 'allow_url_fopen = On\n' > "$T/etc/php/8.4/fpm/php.ini"
}

@test "an image as the recipe leaves it passes" {
    run "$CHECK"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "a replicated path that the image does not ship fails the build (keel-wordpress#30)" {
    rmdir "$T/var/www/wordpress/wp-content/languages"
    run "$CHECK"
    [ "$status" -ne 0 ]
    [[ "$output" == *"/var/www/wordpress/wp-content/languages"* ]]
}

@test "every path the manifest replicates is checked, not only languages" {
    rmdir "$T/var/www/wordpress/wp-content/plugins"
    run "$CHECK"
    [ "$status" -ne 0 ]
    [[ "$output" == *"/var/www/wordpress/wp-content/plugins"* ]]
}

@test "a manifest that replicates nothing fails the build, so the check cannot pass on nothing" {
    sed -i '/^state:/,/^options:/d' "$T/usr/share/keel/appliances/wordpress.yaml"
    run "$CHECK"
    [ "$status" -ne 0 ]
    [[ "$output" == *"declares no state.replicate path"* ]]
}

@test "apache2 in the image fails the build" {
    printf 'Package: apache2\nStatus: install ok installed\n\n' >> "$T/var/lib/dpkg/status"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"apache2 is installed"* ]]
}

@test "mod_php and mod_security2 in the image fail the build, each said" {
    printf 'Package: libapache2-mod-php8.4\nStatus: install ok installed\n\n' >> "$T/var/lib/dpkg/status"
    printf 'Package: libapache2-mod-security2\nStatus: install ok installed\n\n' >> "$T/var/lib/dpkg/status"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"libapache2-mod-php8.4 is installed"* ]]
    [[ "$output" == *"libapache2-mod-security2 is installed"* ]]
}

@test "a package that was removed is not installed" {
    printf 'Package: apache2\nStatus: deinstall ok config-files\n\n' >> "$T/var/lib/dpkg/status"
    run "$CHECK"
    [ "$status" -eq 0 ]
}

@test "a socket unit of MariaDB that is not masked fails the build" {
    rm "$T/etc/systemd/system/mariadb-extra.socket"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"mariadb-extra.socket is not masked"* ]]
}

@test "PHP-FPM not enabled fails the build" {
    rm "$T/etc/systemd/system/multi-user.target.wants/php8.4-fpm.service"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"php8.4-fpm.service is not enabled"* ]]
}

@test "a missing route, manifest or WordPress tree fails the build, each said" {
    rm "$T/etc/nginx/keel-default.d/60-keel-wordpress.conf" \
        "$T/usr/share/keel/appliances/wordpress.yaml" \
        "$T/var/www/wordpress/wp-includes/version.php"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"60-keel-wordpress.conf"* ]]
    [[ "$output" == *"wordpress.yaml"* ]]
    [[ "$output" == *"version.php"* ]]
}

@test "a missing front limit fails the build: an upload of more than 1 MB would answer 413" {
    rm "$T/etc/nginx/keel-front.d/60-keel-wordpress.conf"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"keel-front.d/60-keel-wordpress.conf is not a link to /usr/share/keel-wordpress/nginx/keel-front.conf"* ]]
}

# --- the package keel-wordpress (handbook decision 0109) ----------------------

@test "keel-wordpress not installed fails the build" {
    sed -i '/^Package: keel-wordpress$/,/^$/d' "$T/var/lib/dpkg/status"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"keel-wordpress is not installed"* ]]
}

@test "a route that is a copy and not a link to the package fails the build" {
    rm "$T/etc/nginx/keel-static.d/60-keel-wordpress.conf"
    cp "$REPO/packages/keel-wordpress/nginx/keel-static.conf" \
        "$T/etc/nginx/keel-static.d/60-keel-wordpress.conf"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/etc/nginx/keel-static.d/60-keel-wordpress.conf is not a link to /usr/share/keel-wordpress/nginx/keel-static.conf"* ]]
}

@test "a link whose target is not in the image fails the build" {
    rm "$T/usr/share/keel-wordpress/coraza/keel-wordpress-before.conf"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/etc/coreruleset/plugins/keel-wordpress-before.conf is a link to /usr/share/keel-wordpress/coraza/keel-wordpress-before.conf, which is not in the image"* ]]
}

@test "a must-use plugin that is a copy fails the build" {
    rm "$T/var/www/wordpress/wp-content/mu-plugins/keel-replica.php"
    cp "$REPO/packages/keel-wordpress/mu-plugins/keel-replica.php" \
        "$T/var/www/wordpress/wp-content/mu-plugins/"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"mu-plugins/keel-replica.php is not a link"* ]]
}

@test "a timer of the core updates that is not enabled fails the build" {
    rm "$T/etc/systemd/system/timers.target.wants/keel-wordpress-update-minor.timer"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"keel-wordpress-update-minor.timer is not enabled"* ]]
}

@test "a copy of a command in /usr/local fails the build" {
    mkdir -p "$T/usr/local/sbin"
    ln -s keel-wordpress-update "$T/usr/local/sbin/turnkey-wordpress-update"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/usr/local/sbin/turnkey-wordpress-update is in the image"* ]]
}

@test "a cron job that is a regular file is still read" {
    rm "$T/etc/cron.d/wordpress-cron"
    echo '*/5 * * * * www-data /usr/bin/curl http://[::1]/wp-cron.php' > "$T/etc/cron.d/wordpress-cron"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"wordpress-cron is not a link"* ]]
    [[ "$output" == *"goes through the web server"* ]]
}

@test "the manifest of lnmp must be there: the chain is not complete without it" {
    rm "$T/usr/share/keel/appliances/lnmp.yaml"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"lnmp.yaml"* ]]
}

@test "the manifest of a database layer beside wordpress.yaml fails the build" {
    : > "$T/usr/share/keel/appliances/mariadb.yaml"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"mariadb.yaml is in the image"* ]]
}

@test "a wp-config.php in the image fails the build: it holds a credential" {
    : > "$T/var/www/wordpress/wp-config.php"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"wp-config.php is in the image"* ]]
}

@test "a WordPress schema in the data directory fails the build: it would block a replica" {
    mkdir "$T/var/lib/mysql/wordpress"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/var/lib/mysql/wordpress is in the image"* ]]
}

@test "a cron job that goes through the web server fails the build" {
    echo '*/5 * * * * www-data /usr/bin/curl http://[::1]/wp-cron.php' > "$T/usr/share/keel-wordpress/cron/wordpress-cron"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"wordpress-cron"* ]]
}

@test "an allow_url_fopen that is off in PHP-FPM fails the build" {
    printf 'allow_url_fopen = Off\n' > "$T/etc/php/8.4/fpm/php.ini"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"allow_url_fopen"* ]]
}

@test "a credential file of MariaDB fails the build" {
    mkdir -p "$T/root"
    : > "$T/root/.my.cnf"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/root/.my.cnf is in the image"* ]]
}

@test "every problem is reported, not only the first" {
    printf 'Package: apache2\nStatus: install ok installed\n\n' >> "$T/var/lib/dpkg/status"
    rm "$T/etc/systemd/system/mariadb.socket"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"apache2 is installed"* ]]
    [[ "$output" == *"mariadb.socket is not masked"* ]]
}

# The stack check of lnmp: a hook that makes the database keel_check at the
# first boot, and the page /keel-check/ that reads it. A WordPress product
# ships no test database and no check page: conf.d/main removes them.

@test "the first boot hook of lnmp's check page in the image fails the build" {
    mkdir -p "$T/usr/lib/inithooks/firstboot.d"
    : > "$T/usr/lib/inithooks/firstboot.d/40lnmp-check"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/usr/lib/inithooks/firstboot.d/40lnmp-check is in the image"* ]]
}

@test "the route of lnmp's check page in the image fails the build" {
    : > "$T/etc/nginx/keel-default.d/50-keel-lnmp.conf"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/etc/nginx/keel-default.d/50-keel-lnmp.conf is in the image"* ]]
}

@test "the page of lnmp's check in the image fails the build" {
    mkdir -p "$T/usr/share/keel-lnmp/www/keel-check"
    : > "$T/usr/share/keel-lnmp/www/keel-check/index.php"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/usr/share/keel-lnmp/www is in the image"* ]]
}

@test "a database keel_check in the data directory fails the build" {
    mkdir -p "$T/var/lib/mysql/keel_check"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/var/lib/mysql/keel_check is in the image"* ]]
}

@test "a missing cron job fails the build" {
    rm "$T/etc/cron.d/wordpress-cron"
    run "$CHECK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"wordpress-cron is not in the image"* ]]
}
