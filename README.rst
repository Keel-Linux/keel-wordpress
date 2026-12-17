WordPress - Blog Publishing Platform
====================================

`WordPress`_ is a state-of-the-art publishing platform with a focus on
aesthetics, web standards, and usability. It is one of the worlds most
popular blog publishing applications, includes tons of powerful core
functionality, extendable via literally thousands of plugins, and
supports full theming.

This appliance includes all the standard features in `TurnKey Core`_,
and on top of that:

- WordPress configurations:
   
   - Installed from upstream source code to /var/www/wordpress
   - Integrated upgrade mechanism: the Update button of wp-admin updates
     the WordPress core through a root service of Keel (see "WordPress
     core updates" below).
   - Uploading of media such as images, videos, etc.
   - Permalinks configuration supported through admin console
     (convenience)
   - Plugin and theme management remains available through WordPress. These
     directories intentionally contain web-writable executable code; install
     only updates and extensions you trust.
   - WordPress core is root-owned. Keel updates it as ``root``: from the
     Update button of wp-admin, once a day for the maintenance and
     security releases, or with ``keel-wordpress-update`` over SSH. Each
     update verifies the official checksums, restores the ownership
     boundary, and puts the saved database and core back if a step fails.
   - Plugin, theme and translation updates, and their automatic updates,
     work as in WordPress itself.
               
- Landing page provides links to `WordPress plugin search`_, plus a number of
  useful and popular Wordpress plugins (none pre-installed):
   
   - `Yost SEO`_: Optimizes your WordPress blog for search engines and XML
     sitemaps.
   - `NextGEN Gallery`_: Easy to use image gallery with thumbnail & slideshow
     options.
   - `JetPack by WordPress.com`_: Jetpack adds powerful features previously
     only available to WordPress.com users including customization,
     traffic, mobile, content, and performance tools.
   - `WP Super Cache`_: Accelerates your blog by serving 99% of your
     visitors via static HTML files.
   - `Social Media Share Buttons & Icons`_: Promote your content by adding
     links to social sharing and bookmarking sites.
   - `Simple Tags`_: automatically adds tags and related posts to your
     content.
   - `BackupWordPress`_: easily backup your core WordPress tables.
   - `Google Analytics Dashboard for WordPress`_: track visitors, AdSense
     clicks, outgoing links, and search queries.
   - `WP-Polls`_: Adds an easily customizable AJAX poll system to your
     blog.
   - `WP-PageNavi`_: Adds more advanced paging navigation.
   - `Ozh admin dropdown menu`_: Creates a drop down menu with all admin
     links.
   - `Contact Form 7`_: Customizable contact forms supporting AJAX,
     CAPTCHA and Akismet integration.
   - `Seriously Simple Podcasting`_: Simple Podcasting from your WordPress
     site.

- SSL support out of the box.
- Postfix MTA (bound to localhost) to allow sending of email (e.g.,
  password recovery).
- Webmin modules for configuring PHP, MySQL (MariaDB) and Postfix.

See the `WordPress docs`_ for further details (including multisite
howto).

Keel Linux: the layer, the first boot and the update path
---------------------------------------------------------

This appliance is built as a Keel layer, not as a whole root filesystem::

    bt-layer wordpress --parent lnmp

**The parent is the ``lnmp`` layer** (handbook decision 0059: nginx is the only
web server in Keel, and Apache is retired). The chain is Core, Web, LNMP and
WordPress. Web brings nginx; LNMP brings PHP-FPM 8.4 and MariaDB 11.8 and the
first boot hooks of the database. What this recipe adds is the PHP modules
that WordPress wants, WordPress and wp-cli, its route, its first boot hook and
its manifest, and nothing else.

LNMP also brings a stack check: the first boot hook ``40lnmp-check``, which
makes a test database ``keel_check``, and the page ``/keel-check/`` that reads
it. A WordPress product ships no test database and no page that shows the
stack, so ``conf.d/main`` removes the hook, the route
``50-keel-lnmp.conf`` and the page. The build records each removal in the
layer, and ``keel assemble`` removes the path from the image. The build check
of the image and the boot test prove that none is left; ``/keel-check/`` is a
URL of WordPress here and answers its 404.

The site is ``/etc/nginx/keel-default.d/60-keel-wordpress.conf``, in the include
directory of Keel Web, so it answers in the simple mode and behind Anubis. The
default site of Keel Web already has a ``location /``, so the site is made of
regular expressions, which nginx tries after the prefixes and in file order,
and the last one is the catch-all (``try_files`` with a fallback to
``index.php``, which is what pretty permalinks need). It refuses
``wp-config.php``, PHP in ``uploads`` and the other directories the web user
writes, the PHP files of ``wp-includes``, hidden files except ``.well-known``,
and log and dump files. ``xmlrpc.php`` is reachable, as it was under Apache.

The appliance has a manifest, ``wordpress.yaml`` (base ``lnmp``), so an
instance description names it with ``appliance.name: wordpress``. The database
account is lnmp's option ``db_user``: set it to ``wordpress``.

Behind Anubis and Coraza (the cloud modes) two files of this layer make the
site work. ``/etc/nginx/keel-front.d/60-keel-wordpress.conf`` sets the body
limit of the front site of Keel Web to 64 MB, as PHP has it (the front site
has 1 MB without it, and answers 413 to a media upload). It needs keel-web
0.3.2. The files of an upload are no argument for Coraza (keel-overlay-coraza
0.1.4), so a worker keeps its memory: an upload of 32 MiB costs about 10 MiB.
And ``/etc/coreruleset/plugins/keel-wordpress-before.conf`` keeps the Core
Rule Set from reading the content fields of a JSON write to ``/wp-json/``,
because the rules take the HTML of the blocks of the editor as an attack.

A replica gets ``wp-config.php`` and nothing in the database. The WordPress
schema is made by the first boot of a primary or a standalone node and not by
the image, because keel replaces a replica's databases with a copy of the
primary and refuses to do it without ``--destroy-local-database`` when the
server holds a schema that is not its own.

Nothing is decided at build time
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Upstream's ``conf.d/main`` installs WordPress while the image is being built,
with ``DB_PASS=turnkey`` and ``ADMIN_PASS=turnkey`` written in the recipe. A
layer is published once and reused by every machine built on it, so those are
the same two passwords on every one of them. This recipe leaves the layer with
no credential at all: no ``wp-config.php``, and a database account created with
a password hash that no input produces.

The installation happens on the first boot, from
``/etc/keel/instance.yaml``, and the WordPress installer is never offered to a
visitor. ``firstboot.d/40wordpress`` reads:

===========================  ==================================================
``app.options.site_title``   the site title
``app.options.admin_user``   the WordPress administrator's login
``secrets.app_password``     that administrator's password
``secrets.db_password``      the MariaDB password of lnmp's account (35mysqlpass);
                             the site itself logs in over the socket as
                             www-data, with no password
``app.options.db_user``      the database account (the same field the parent
                             layer reads, so one declaration serves both);
                             ``wordpress``
``app.options.db_name``      the database
``app.email``                the administrator's address
``app.domain``              the site URL recorded at install time
===========================  ==================================================

Every secret is a file reference in the instance description, never a literal.
Neither password is ever an argument of another process: ``wp-config.php`` is
written by a shell function, and the administrator's password is set through
the environment of one ``wp-cli`` call, and the statements that give the
database account its password reach ``mysql`` on its standard input. The hook
finishes by asking the site to authenticate that account, and to refuse a
wrong password, before it lets the site serve anything.

The hook owns its database account. Under ``keel-init`` the inithooks conf is
empty, so the parent layer's ``35mysqlpass`` sets its own account ``admin``,
and ``40wordpress`` sets ``wordpress`` with the password that it asks.

A headless first boot that does not declare the two passwords asks nothing:
nobody can answer tty1 of a container (inithooks' ``lib/console.sh``). The
hook records that it is deferred and finishes, the site answers 503, and the
first login starts ``keel-init``, which asks the passwords and completes the
installation.

``wp-config.php`` derives ``WP_HOME`` and ``WP_SITEURL`` from the ``Host``
header of each request rather than reading them from the database, so the site
answers on whatever address or name reaches it. A WordPress whose recorded site
URL is not the one it is reached by answers a permanent redirect to the
recorded one, which for an appliance reached by its IPv6 literal means sending
the visitor to a name that does not resolve. The recorded URL is the fallback
for WP-CLI and ``wp-cron``, which carry no ``Host`` header.

``wp-config.php`` holds no password and no salt. The site logs in to MariaDB
over the socket as www-data (``unix_socket``), and wp-cli as root logs in as
root over the same socket. The salts are options of the database: the first
boot stores them (``lib/wordpress-set-salts.php``), and ``wp_salt()`` reads them
when ``wp-config.php`` defines none. On a cloud pair keel seeds the database to
the replica and replicates it, so both nodes have one account and one set of
salts, and a login stays a login after a failover. No salt is fetched from
WordPress's API, because a first boot must not need the internet.

What our archive updates, and what it does not
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The appliance ships ``/etc/apt/sources.list.d/keel.sources`` **enabled** for
the signed ``trixie`` distribution of ``https://archive.keellinux.org``, with
``Signed-By`` naming ``/usr/share/keyrings/keel-archive-keyring.gpg`` from the
``keel-archive-keyring`` package, and ``/etc/apt/preferences.d/keel`` pins that
origin at 1001. So on a booted appliance::

    apt-get update      # reads our archive and verifies its signature
    apt-get upgrade     # takes newer Debian and newer project packages
    apt-get install keel-transition   # a project package, from our archive

covers two things:

- **the system**, from Debian and Debian security, as any Debian machine does;
- **the project's own packages**: ``inithooks``, ``confconsole``, ``keel``,
  ``keel-archive-keyring``, ``keel-transition``, ``fab``.

The boot test proves that path rather than proving that a newer version
happens to exist on the day it runs. It asserts that ``apt-get update``
verifies our archive's signature; that ``apt-cache policy`` shows a project
package the image carries with our archive as the source of its candidate at
that pin priority; that ``keel-transition``, which the image does not carry,
comes down from our archive against the digest the signed index holds; and
that a project package the image does carry is downloaded again and put
through dpkg. apt refuses an archive it cannot verify before it asks for a
single byte, so those last two are the signature reaching real files and not
only an index.

All of it stays inside our own archive on purpose. Installing
``keel-transition`` on a real appliance also pulls ``gpgv`` from Debian, which
a Debian 13 image does not carry because apt verifies with ``sqv``; that is
fine on a machine with a route to Debian, and the CI runner has no IPv4 route
out, so a test step that needed it would be measuring the runner's network
instead of this appliance.

It does **not** cover WordPress core. Nobody packages WordPress for Debian
and we do not package it either: it is unpacked from a release archive
pinned by digest in ``conf.d/main`` and verified a second time against
WordPress's own per file checksums.

WordPress core updates
~~~~~~~~~~~~~~~~~~~~~~

The core (everything but ``wp-content``) and ``wp-config.php`` are owned by
root, and the web server cannot write them. Only ``wp-content/uploads``,
``cache``, ``upgrade``, ``upgrade-temp-backup``, ``plugins``, ``themes`` and
``languages`` are the web server's. So WordPress's own core upgrader cannot
work, and Keel updates the core as root (decision 0107 of the handbook):

- **The Update button of wp-admin** (Dashboard > Updates). The must-use
  plugin ``keel-core-update.php`` turns the button into a request: a file
  in ``/var/lib/keel-wordpress/requests`` with the version and the user,
  nothing else. ``keel-wordpress-update.path`` starts the root service,
  which accepts only the latest release or the latest release of the
  installed branch, as ``api.wordpress.org`` gives them. The Dashboard and
  the Updates page show the state of the last update and its log.
- **Once a day**, ``keel-wordpress-update-minor.timer`` installs the latest
  maintenance and security release of the installed branch. A new major
  version is never automatic.
- **Over SSH**, as root::

      keel-wordpress-update           # the latest release
      keel-wordpress-update 7.1.5     # the latest release of the branch

Each update first downloads the release as root into a directory only
root can write and verifies it against the checksums of WordPress, while
the site runs. Then it puts the site in maintenance mode, holds the cron
job of WordPress and waits until no wp-cli process of the web server runs
(the maintenance mode stops web requests only). Then it saves the database
and the core files, puts the release in place, restores the ownership
boundary, upgrades the database (``wp core update-db``), updates the core
translations (``wp language core update``) and verifies the checksums
again. Root runs no code that the web server can write: everything that
loads WordPress, and so the plugins, runs as the web user.

No write is lost without a word. A checksum of the database is taken
before the copy, before the upgrade of the database and after it:

- If the download, the wait or the save fails, nothing was changed (state
  "stopped").
- If a step before the upgrade of the database fails, or something wrote
  to the database since the copy, only the core files are put back and the
  database is not touched (state "restored").
- If a step after the upgrade fails and nothing else wrote, the saved
  database and core files are put back (state "restored").
- If a step after the upgrade fails and something else wrote (or the
  database could not be checked), Keel does not put the saved database
  back: that would lose the write. The site stays in maintenance and the
  cron job stays held (state "held"), and the timers and the button do
  nothing until the administrator decides over SSH::

      keel-wordpress-update --held-restore   # put the saved copy back
      keel-wordpress-update --held-keep      # keep the site as it is

A run that is stopped (the time limit of the unit, or a signal) after
the copy of the database is held the same way; before the copy it changes
nothing. A stopped ``--held-restore`` or ``--held-keep`` keeps the hold.
After a put back of the saved copy that did not end (a ``--held-restore``,
or the put back of a failed update), the database and the core files can
be only partly put back: Keel refuses ``--held-keep``, and you run
``--held-restore`` again. A stopped ``--follow`` on the replica puts its
saved core files back.

A restored run ends with success for systemd: the status, wp-admin and the
mail to root say what happened. Over SSH it ends with an error.

On a cloud pair, update the primary. The replica refuses the request, and
``keel-wordpress-update-follow.timer`` gives it the core version of the
primary within ten minutes: the database and ``wp-content`` replicate, the
core files do not.

WordPress keeps the automatic updates of plugins, themes and translations:
``wp-config.php`` sets ``WP_AUTO_UPDATE_CORE`` to false and no longer sets
``AUTOMATIC_UPDATER_DISABLED``. The automatic update of each plugin and
theme is off until the administrator turns it on in wp-admin.

A node made from an image older than 19.0-28 gets all of this from the
package ``keel-wordpress`` (see "The package keel-wordpress" below)::

    apt-get update && apt-get install keel-wordpress

Its postinst runs ``keel-wordpress-update --setup``, which makes the request
directory and the lock of the cron job, links the must-use plugins, removes
``AUTOMATIC_UPDATER_DISABLED`` from ``wp-config.php``, puts the ownership
boundary back and enables the units. The cron job of the package waits while
an update holds it. The old ``keel-wordpress-update`` gave
``wp-content/upgrade-temp-backup`` and all in it to root, and then every
plugin update of wp-admin fails ("Could not move the old version to the
upgrade-temp-backup directory"); ``--setup`` removes what root owns there
(only temporary copies of an update).

The package keel-wordpress
~~~~~~~~~~~~~~~~~~~~~~~~~~

The files that the appliance runs with after its first boot come from the
Debian package ``keel-wordpress`` (handbook decision 0109), built from
``packages/keel-wordpress`` of this repository and published in the Keel
archive. So ``apt upgrade`` brings a fix to a running node; before, only a new
image did. The package ships:

- ``keel-wp`` in ``/usr/bin`` and ``keel-wordpress-update`` in ``/usr/sbin``,
  with the links ``turnkey-wp`` and ``turnkey-wordpress-update``;
- ``/usr/lib/keel-wordpress/update-helper.py`` and the units
  ``keel-wordpress-update.*`` in ``/usr/lib/systemd/system``;
- the must-use plugins in ``/usr/share/keel-wordpress/mu-plugins``;
- the nginx routes, the Coraza rules and the cron job in
  ``/usr/share/keel-wordpress``, with links to them in
  ``/etc/nginx/keel-{default,front,static}.d/60-keel-wordpress.conf``,
  ``/etc/coreruleset/plugins/keel-wordpress-before.conf`` and
  ``/etc/cron.d/wordpress-cron``;
- the appliance manifest ``/usr/share/keel/appliances/wordpress.yaml``.

The files in ``/etc`` are links, not conffiles: an upgrade always replaces
them, so a fix of a rule always arrives. Do not edit them. To change a route,
add your own file beside it, for example
``/etc/nginx/keel-default.d/70-local.conf``.

On an install (not an upgrade), the preinst copies the files of an older image at
these ``/etc`` paths to ``/var/backups/keel-wordpress`` before dpkg replaces
them with links, so a local change is not lost. To change a rule or a route
permanently, add a file of your own or use ``dpkg-divert``.

The postinst (``/usr/lib/keel-wordpress/maintainer configure``):

- moves the copies that an older image put in ``/usr/local/bin`` and
  ``/usr/local/sbin`` (each time) and in ``/etc/systemd/system`` (on the
  first install only; a mask stays) to ``/var/backups/keel-wordpress`` when
  no package owns them, because they come first in ``PATH`` and in the unit
  search path;
- makes each file of ``wp-content/mu-plugins`` that the package ships a link
  to the file of the package, but only when ``/var/www/wordpress``,
  ``wp-content`` and ``mu-plugins`` are directories of root that no other
  user can write (after a ``chown -R www-data`` of the site, the web user
  could otherwise make root follow a link);
- on the first install on a configured node, runs
  ``keel-wordpress-update --setup``. An upgrade does not run it, so a unit
  that the operator disabled or masked stays so;
- makes ``/var/lib/keel-wordpress/cron.lock`` when it is not there: the cron
  job runs as the web user under a shared lock on it, and the web user cannot
  make it;
- when nginx runs, runs ``nginx -t``, reloads nginx and runs the recheck of
  the Coraza overlay.

It restarts no database and no other service of a pair. A step that fails is
a warning, on the terminal and in the system log, and the package is
configured all the same.

``apt-get remove keel-wordpress`` removes the routes, the rules, the cron job,
the commands and the units, and the links of the must-use plugins; nginx is
reloaded. Then ``/`` shows the placeholder page of Keel Web and the pages of
WordPress answer 404. WordPress, ``wp-config.php``, the database and
``/var/backups/keel-wordpress`` stay. Install the package again to bring the
site back. The image never removes the package.

One consequence of the pin worth knowing, because it is a priority that
downgrades as well as upgrades: an image must not carry a project package that
the signed archive has not got. If it does, ``apt-get upgrade`` replaces the
newer installed package with the archive's older one. The boot test's policy
check is where that shows up.

Plugins and themes are WordPress's business and are installed through
WordPress. Those two directories are deliberately web writable, which means
they hold executable code the web server can change: install only what you
trust.

Ports, and what listens
~~~~~~~~~~~~~~~~~~~~~~~~

80 and 443 are the site, on both address families, and 12321 is Webmin from
Core. 3306 is **closed** to the network: this appliance reaches its own
database over the loopback, and ``wp-config.php`` names ``[::1]``. On a pair
the manifest of lnmp makes 3306 a mesh port, open on the WireGuard interface
only. ``/etc/cron.d/wordpress-cron`` runs the due events with ``wp cron event
run`` as the web user, not through a request to ``wp-cron.php``. Port 80 serves
the site as 443 does while the certificate is the self-signed one of the first
boot, and redirects to HTTPS when a certificate authority's is in place
(keel-web 0.4.0, handbook decision 0079). The loopback addresses of port 80
always serve the site, so ``http://127.0.0.1/`` reaches WordPress on the
machine; ``/keel-health`` there is Keel Web's probe.

Adminer and the rest of ``turnkey/lamp`` are left out. The database is
administered through ``webmin-mysql`` in the panel Core already carries. The
parent layer's own ``admin`` database account is left unable to authenticate
unless an instance declares it, which is the state that layer publishes it in.

Running one
~~~~~~~~~~~~

``keel/instance.example.yaml`` is the description to start from, and
``tests/README.md`` is how to boot and check one by hand. The appliance's own
view of itself, on the machine::

    keel diff --spec /etc/keel/instance.yaml


Credentials *(passwords set at first boot)*
-------------------------------------------

Every password comes from the instance description; none is set here and none
is typed at a console on a headless first boot.

-  Webmin and SSH: username **root**, from ``secrets.root_password``
-  the MariaDB account of lnmp (``app.options.db_user``), from
   ``secrets.db_password``; the site logs in as **www-data** over the socket,
   with no password
-  WordPress: username **admin** (``app.options.admin_user``), from
   ``secrets.app_password``

Adminer is not installed, so it has no account here.


.. _WordPress: https://wordpress.org
.. _TurnKey Core: https://www.turnkeylinux.org/core
.. _WordPress plugin search: https://wordpress.org/plugins/
.. _Yost SEO: https://wordpress.org/plugins/wordpress-seo/
.. _NextGEN Gallery: https://wordpress.org/plugins/nextgen-gallery/
.. _JetPack by WordPress.com: https://wordpress.org/plugins/jetpack/
.. _WP Super Cache: https://wordpress.org/plugins/wp-super-cache/
.. _Social Media Share Buttons & Icons: https://wordpress.org/plugins/ultimate-social-media-icons/
.. _Simple Tags: https://wordpress.org/plugins/simple-tags/
.. _BackupWordPress: https://wordpress.org/plugins/backupwordpress/
.. _Google Analytics Dashboard for WordPress: https://wordpress.org/plugins/google-analytics-for-wordpress/
.. _WP-Polls: https://wordpress.org/plugins/wp-polls/
.. _WP-PageNavi: http://wordpress.org/plugins/wp-pagenavi/
.. _Ozh admin dropdown menu: https://wordpress.org/plugins/ozh-admin-drop-down-menu/
.. _Contact Form 7: https://wordpress.org/plugins/contact-form-7/
.. _Seriously Simple Podcasting: https://wordpress.org/plugins/seriously-simple-podcasting/
.. _Adminer: https://www.adminer.org/
.. _WordPress docs: https://www.turnkeylinux.org/docs/wordpress
