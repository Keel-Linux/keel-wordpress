# Coverage

Standard: decisions 0003 (90 percent per repository, 95 for code the project
writes) and 0004 (bats plus kcov for shell; a build and a boot on LXC as the
acceptance test of a recipe, docs/org-plan.md section 1).

## Measured 2026-11-05, the core update and package rows 2026-12-17

| File | Test | Lines | Note |
| --- | --- | --- | --- |
| `overlay/usr/lib/inithooks/lib/wordpress.sh` | `tests/wordpress.bats` (59 tests) | 99.23 percent (129/130) under kcov | every function and every branch, and the role of the node, the schema statement, the statements of the database account and the replica rule |
| `overlay/usr/lib/inithooks/firstboot.d/40wordpress` | `tests/hook.bats` (65 tests) | 98.84 percent (85/86) under kcov | the hook itself, run for real, on a primary, a standalone node and a replica; the account it gives its password by standard input; the deferral of a headless boot through inithooks' `lib/console.sh` (a stand-in), with and without `console_deferred` |
| `packages/keel-wordpress/bin/keel-wp` | `tests/wrappers.bats` (15 tests) | 100 percent (11/11) under kcov | both cache branches, the quoting, the exit code it hands back, `DEBUG`, and the `turnkey-wp` link run for real |
| `packages/keel-wordpress/sbin/keel-wordpress-update` | `tests/core-update.bats` (123 tests) | 98.16 percent (373/380) under kcov | the root executor of decision 0107: the guards, the operator, the request of wp-admin (valid, refused, forged, a link, a directory, a replica), the daily timer, the replica that follows the primary, `--setup` (with the repair of an `upgrade-temp-backup` the old command gave to root), each step made to fail and the saved copy put back, the hold of the cron job, the checksums of the database that decide between a restore and a held update, --held-restore and --held-keep, a run stopped by a signal in each phase (an update, the put back of a failed update, a --follow of the replica, a --held-restore and a --held-keep; the signal goes to the process group, as systemd sends it), no fd 7 for the web user, the boundary, and the names it must not take from the environment. The lines not run: the branch where a replica cannot put its old core back either (it needs `tar` to fail after it succeeded), the empty case of the trap for a run that has no phase, and the line of the trap that kcov does not count after `exit` |
| `packages/keel-wordpress/lib/update-helper.py` | `tests/test_update_helper.py` (30 unittest tests), run by `tests/update-helper.bats` (5 tests) | 96 percent of statements and branches under coverage.py (`python3 -m coverage run --branch -m unittest`) | the JSON of the executor: the two targets from api.wordpress.org, the version order, the rule of the replica (newer, not insecure, newest of its branch), the request (link, FIFO, directory, size, fields, action, version, user), the status created 0640; the 5 lines not measured are the `__main__` block, which `update-helper.bats` runs |
| `packages/keel-wordpress/mu-plugins/keel-core-update.php` | `tests/recipe.bats` (4 tests) and the real test of 0107 | integration only | the button writes the request only for the core actions, with the capability and the nonce of WordPress, and runs no command; the notice escapes what it shows; `conf.d/main` has PHP lint every must-use plugin |
| `packages/keel-wordpress/lib/maintainer` | `tests/maintainer.bats` (43 tests) | 100 percent (116/116) under kcov | what the postinst and the prerm of the package keel-wordpress do as root on every node (decision 0109): the copies of an older image in `/usr/local` and `/etc/systemd/system` moved to `/var/backups/keel-wordpress` (owned ones left), the links of the must-use plugins (a copy, an old link, a directory, a link that cannot be made, a plugin the package does not ship any more), `--setup` only on a configured machine, `nginx -t` before the reload, the recheck of Coraza, the lock of the cron job, the first install against an upgrade, the checks of the plugin directories, every failure a warning (also in the system log) |
| `packages/keel-wordpress/debian/` | `tests/package.bats` (15 tests, job "packages / build") and lintian | not measured (built and read back) | the package built with `dpkg-buildpackage` and linted with `--fail-on error,warning`: the files, the links in `/etc`, no conffile, the units, the order of the maintainer scripts; the real install, upgrade and remove on nodes of 19.0-22 and 19.0-26 is the evidence of the pull request |
| `tests/lib/boot-test-lib.sh` | `tests/boot-test.bats` (65 tests) | 98.73 percent (234/237) under kcov | parsing, addresses, deadlines, the container marks, every verdict, the status of each route of the site, and the image carrying none of the build time files, nothing of the stack check of lnmp and a signed apt source |
| `bin/keel-project-packages` | `tests/project-packages.bats` (6 tests) | 100 percent (32/32) under kcov | shared with keel-lnmp: each project package is at the candidate of the Keel archive |
| `bin/keel-wordpress-image-check` | `tests/image-check.bats` (31 tests) | 98.63 percent (72/73) under kcov | the build time check of the image: no Apache, sockets masked, PHP-FPM enabled, no `wp-config.php`, no schema, no cron job through the web server, nothing of the stack check of lnmp; the package keel-wordpress installed, its links in `/etc` and in `mu-plugins`, its timers enabled, no copy of its commands in `/usr/local` |
| `overlay/usr/lib/inithooks/bin/wordpress.py` | `tests/dialog.bats` (8 tests) | not measured (kcov measures the shell) | dialog wrapper, run as the hook runs it inside a pseudo terminal: the answers reach the hook and the boxes are drawn on the terminal; with every open by path refused (`pct enter`), the terminal on standard input or standard error is duplicated |
| `packages/keel-wordpress/nginx/keel-default.conf` | `tests/nginx.bats` (24 tests) | not measured (nginx configuration) | the refusals, the order of the locations, the PHP handler and the catch-all; `conf.d/main` runs `nginx -t` on it at the build, and the boot test asks each route |
| `packages/keel-wordpress/coraza/keel-wordpress-before.conf` | `tests/waf.bats` (5 tests) | not measured (Core Rule Set configuration) | the one exclusion of the REST API, read by the rule set before its own rules; the cross-site test saves a post through it |
| `packages/keel-wordpress/wordpress.yaml` | `tests/manifest.bats` (16 tests) | not measured | keel validates it and the three example specs, and holds them against the `overlays.syncthing` rule of `keel spec apply`, when `KEEL_SRC` names a checkout of keel |
| `overlay/usr/lib/inithooks/lib/*.php` | the boot test | integration only | two PHP files `wp eval-file` runs; `conf.d/main` has PHP lint them |
| `conf.d/main` | the build | integration only | build time script, 0004 pragmatic limits |
| `tests/boot-test.sh` | itself | integration only | the thin main of the acceptance test: keel and LXC as root |

Total over the eight measured shell files: all above **97 percent**, 556 bats
tests, none failing (2026-12-17). `tests/coverage.sh` fails below `COVERAGE_THRESHOLD`,
which the workflow sets to **97**, the lowest measured file. It is only ever
raised (decision 0006).

    $ COVERAGE_THRESHOLD=97 tests/coverage.sh
    kcov line coverage (threshold 97 percent):
     100.00  11/11  keel-wp
     100.00  32/32  keel-project-packages
     100.00  116/116  maintainer
      98.63  72/73  keel-wordpress-image-check
      99.04  103/104  wordpress.sh
      98.81  83/84  40wordpress
      98.16  373/380  keel-wordpress-update
      98.50  263/267  boot-test-lib.sh

The move to nginx removed four measured files of the old recipe: the archive
check, the two conf scripts that enabled the signed archive, and their tests.
The project packages come from the Keel archive that Core configures, as in
lnmp, so this recipe has no archive scaffolding of its own.

### The two operator commands, and the link beside each

`keel-wp` and `keel-wordpress-update` are the commands an operator types, and
they are written by this repository, so decision 0003's 95 percent applies to
them. They were at nothing until 2026-09-28 and are now at 100 percent of
their lines with every branch driven: the cache directory both present and
absent, a `chown` that fails, the exit code handed back, `DEBUG`, the root
guard and the is-this-a-WordPress guard each refused and satisfied, and each
of the two wp-cli calls made to fail so the script stops before it touches
ownership.

Two of the tests assert a name the updater must **not** read. It runs as root
and rewrites the owner and mode of everything under its target, so it takes
that target from `KEEL_TEST_WPROOT` and not from `WPROOT`, which an operator
may already be exporting and which `conf.d/main` uses for the same path; and
it takes the web user from `KEEL_TEST_WP_USER` and never from `USER`, which
in root's login environment is `root`. The web user in these tests is the
sentinel `keel-test-web-user`, deliberately not `$(id -un)`: with the expected
value equal to `$USER`, neither assertion could tell the two apart.

The compatibility names `turnkey-wp` and `turnkey-wordpress-update` are
symlinks (decision 0015 of the handbook) and are **run**, not inspected.
`test -L` says a link exists; it does not say the appliance still answers to
the old name. Since the package keel-wordpress (decision 0109) ships them,
`tests/package.bats` reads the links back from the built package; until then
two tests copied the overlay with `cp -TdR`, as `fab-apply-overlay` does.

### The five lines that are not covered, and why

The hook's one uncovered line is `done < <("$INITHOOKS_PATH/bin/wordpress.py"
...)`, the process substitution of the dialog branch, which kcov attributes no
execution to; the branch itself is covered, by the cases where somebody can
answer the console (`INITHOOKS_UNATTENDED=no`). keel-mariadb records the same
line for its own hook.

It used to be nine lines, and eight of them were a measurement artefact worth
removing rather than explaining: the hook carried two PHP programs quoted
inside it, and a quoted PHP program is not shell, so nothing could lint it and
kcov could not say whether it ran. They are now
`lib/wordpress-set-password.php` and `lib/wordpress-verify-login.php`, called
with `wp eval-file`.

## What the hook tests cover

The hook is executed for real against scratch directories, with `systemctl`,
`mysqladmin`, `mysql`, `php`, `wp`, `chown` and `openssl` as `PATH` stubs that
log every call, and a scratch `INITHOOKS_PATH` whose `lib` holds a symlink to
each real file of the library, so kcov measures the file the appliance ships.
`lib/console.sh` is inithooks' file, so it is a stand-in that answers from
`INITHOOKS_UNATTENDED` alone, in two forms: with `console_deferred` and
without it. No test needs root, a database, a web server or a network.

What they are really about is the defect this recipe exists to remove. Upstream
installs WordPress at build time with `DB_PASS=turnkey` and
`ADMIN_PASS=turnkey`, so the tests assert that: the declared description
installs with no dialog at all; `wp-config.php` carries the declared
`secrets.db_password` and none of upstream's values; the administrator's
password never appears in any command the hook runs, and the one that does
carry a `--admin_password` carries a throwaway; the declared password is set
and then *authenticated against the site*, with a wrong one required to fail; a
headless boot with nothing declared defers, writes nothing, leaves the site
at 503 and names the two fields to declare, rather than installing something;
the database account gets the declared password from this hook, on standard
input and never on a command line, also on the keel-init path where the conf
is empty; a database that refuses the declared password is fatal; an already
installed site is left alone; and the log says how long each password was and
never what it was.

## The appliance gate

`appliance / boot-published-layer` runs through the organization's
`test-appliance.yml` on the self-hosted `keel-lxc` runner, which fetches the
published layer from `https://mirror.keellinux.org/layers`, verifies it,
assembles it, boots it in LXC and runs `tests/boot-test.sh`. Nothing is built
there, so what boots is the published layer and not this branch: a pull request
that changes the recipe is not exercised by this check, which is why the job is
`boot-published-layer` and not the old `build-and-boot`. A layer that has never
been published fails it rather than passing it (keel-linux/.github pull request
12).

### History: what the boot test proved on 2026-09-27, with the Apache recipe on the mariadb layer

Against the chain the mirror serves (`core` `7acf2c53`, `mariadb` `0adca434`,
`wordpress` `c9e33fa1`), in a container on `lxcbr0`, every first boot hook from
`01ipconfig` to `98finalize` completed, including `35mysqlpass` of the parent
layer and `40wordpress`:

```
boot-test: port 443 answered 200, title 'Keel WordPress boot test'
boot-test: port 80 answered 200, title 'Keel WordPress boot test'
boot-test: the installer is not offered and the page is a WordPress site
boot-test: wp-config.php names 'wordpress' as 'wordpress' on the local database
boot-test: wp-config.php carries the declared secrets.db_password
boot-test: the database answered: wordpress@localhost	1	1
boot-test: the wordpress database, the wp_users table and the wordpress account all exist
boot-test: the login was accepted and set a wordpress_logged_in_ cookie
boot-test: /wp-admin/ answered 200 with the dashboard for the logged in admin
boot-test: a wrong password was refused
boot-test: https://archive.keellinux.org trixie is enabled and verified with /usr/share/keyrings/keel-archive-keyring.gpg
boot-test: apt-get update read https://archive.keellinux.org trixie and verified its signature
boot-test: apt takes inithooks from https://archive.keellinux.org at priority 1001, candidate 2.3.6+keel5
boot-test: keel-transition is not in the image, which is what makes the next step a proof
boot-test: the keel-transition archive is 13836 bytes
boot-test: apt fetched keel-transition from https://archive.keellinux.org, against the digest of the signed index
boot-test: apt fetched and reinstalled keel-archive-keyring 0.1.1 from https://archive.keellinux.org, dpkg configured
diff: 6 same, 0 drift, 1 unknown, 5 not declared, 4 not compared
boot-test: wordpress boot test passed
boot-test: wordpress boot test passed
```

The one `unknown` is `network.interfaces.eth0.ipv6.method`, declared `auto`:
`inet6 dhcp` is written for `auto` and for `dhcp` alike and there is no lease to
read offline, which is the documented limitation the other appliances record
too. Exit 13, which the shared verdict reads as no drift.

### How the update half is proved, and how it was proved wrong first

The first version of this test required the archive to offer a **newer**
version of a package the image carries. That is not a property of the
appliance. It is a property of what the archive holds on the day the test
runs, and the only two ways to keep it true are to invent a release or to ship
the image deliberately stale so the archive is always ahead. Both would be
lies told to make a test pass.

The second is also dangerous here, and measuring it is what settled the
argument. `/etc/apt/preferences.d/keel` pins our origin at **1001**, the
priority that downgrades as well as upgrades. With the image one release ahead
of the archive:

```
Installed: 0.1.1
Candidate: 0.1.0
The following packages will be DOWNGRADED:
  keel-archive-keyring
```

and `keel-archive-keyring 0.1.0` ships only the **revoked** signing subkey
`694DE5E8`, so the appliance would have lost the ability to verify the archive
at all. The rule that follows is the one the policy check now guards: **an
image must not carry a project package the signed archive has not got.**

So the test asserts the path instead of the increment, in four steps that are
all true today: `apt-get update` verifies the archive's signature;
`apt-cache policy` shows a project package the image carries with our archive
as the source of its candidate, at the appliance's own pin priority;
`apt-get download keel-transition`, a project package the image has not got,
brings it down from our archive against the digest the signed index carries;
and `apt-get install --reinstall` of a project package the image has
downloads it again and puts it through dpkg. apt refuses an archive it cannot
verify before it asks for a single byte, so the last two are the signature
reaching real files and not only an index.

They stay inside our archive because of where the gate runs. The first version
installed `keel-transition` outright, which passed on the build host and
failed on the CI runner: that host has no IPv4 route out, so a container there
reaches our archive, which is IPv6, and nothing of Debian's, and
`keel-transition` also wants `gpgv`, which a Debian 13 image does not carry
because apt verifies with `sqv`. A step that needs a package from Debian
measures the runner's network rather than the appliance.

Two packages were built and published along the way, both merged work that had
never reached a machine, which is the trap docs/traps.md records:
`keel-archive-keyring 0.1.1` with the rotated key, and `inithooks
2.3.6+keel5`, the fix for a log line killing the hook that renders the conf.

## Plan

- Require `tests / coverage`, `package / changelog` and
  `appliance / boot-published-layer` on `master`.
- Measure `conf.d/main`. A build time script that runs inside a chroot as root
  is the case decision 0003 splits: the decisions it makes are already in
  `lib/wordpress.sh` and measured, and what is left is the downloads, the SQL
  and the apt calls.
- Move `bin/wordpress.py` to the same pattern as `bin/setpass.py` in inithooks
  and test it with a Dialog stub when the inithooks fork gains one.
