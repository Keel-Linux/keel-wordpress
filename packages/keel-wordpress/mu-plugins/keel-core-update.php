<?php
/**
 * Plugin Name: Keel core update
 * Description: The core of WordPress on this server is owned by root, and
 * the web server cannot write it. So the "Update to" button of WordPress
 * failed with "some files could not be copied" (2026-12-16). This file
 * replaces the core upgrader of WordPress: the button writes a request, and
 * a root service of Keel (keel-wordpress-update) does the update. The
 * request holds only the action, the version and the user. The root service
 * accepts only the latest WordPress release or the latest release of the
 * installed branch, as api.wordpress.org gives them. The page shows the
 * status of the last update. Plugin, theme and translation updates are not
 * changed.
 * Version: 1
 * License: GPL-2.0-or-later
 */

defined('ABSPATH') || exit;

const KEEL_CORE_UPDATE_REQUEST = '/var/lib/keel-wordpress/requests/core-update.json';
const KEEL_CORE_UPDATE_STATUS = '/var/lib/keel-wordpress/status.json';
const KEEL_CORE_UPDATE_CRON_HOLD = '/var/lib/keel-wordpress/cron-hold';
const KEEL_CORE_UPDATE_VERSION = '/^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$/';
const KEEL_CORE_UPDATE_HOW = 'On this server, Keel updates the WordPress core as root. The Update button sends a request. Keel accepts only the latest official release, saves the database and the core files, updates, verifies the checksums and restores the file permissions. If a step fails, Keel puts the saved copy back. Maintenance and security releases install automatically once a day. Over SSH, the command is keel-wordpress-update (as root).';

// WordPress itself never updates the core in the background here. Keel's
// timer does that, as root (wp-config.php also sets WP_AUTO_UPDATE_CORE).
add_filter('auto_update_core', '__return_false');

// While Keel updates the core, the scheduled tasks of WordPress wait: the
// maintenance mode stops web requests only, and a task that writes after the
// copy of the database would be lost if Keel put the copy back. The cron job
// of the system checks the same file; this stops a cron run that started
// another way (wp-cron.php, or wp cron event run by hand).
if (file_exists(KEEL_CORE_UPDATE_CRON_HOLD)) {
    $keel_cron_wait = 'Keel updates the WordPress core now; the scheduled tasks wait.';
    $keel_wp_cli = defined('WP_CLI') && WP_CLI && class_exists('WP_CLI');
    if (defined('DOING_CRON') && DOING_CRON) {
        // wp cron event run sets DOING_CRON before WordPress loads.
        if ($keel_wp_cli) {
            WP_CLI::error($keel_cron_wait);
        }
        exit;
    }
    if ($keel_wp_cli) {
        WP_CLI::add_hook('before_invoke:cron event run', function () use ($keel_cron_wait) {
            WP_CLI::error($keel_cron_wait);
        });
    }
    unset($keel_wp_cli);
}

/**
 * keel_core_update_request VERSION USER: write the request. Returns
 * 'queued', 'busy' (a request waits already) or 'failed'.
 */
function keel_core_update_request($version, $user)
{
    $body = wp_json_encode(array(
        'action' => 'core-update',
        'version' => $version,
        'user' => (int) $user,
        'time' => time(),
    ));
    // 'x': create the file, and fail when it exists. The root service
    // removes it when it reads it.
    $handle = @fopen(KEEL_CORE_UPDATE_REQUEST, 'x');
    if ($handle === false) {
        return file_exists(KEEL_CORE_UPDATE_REQUEST) ? 'busy' : 'failed';
    }
    $written = fwrite($handle, $body);
    fclose($handle);
    return $written === strlen($body) ? 'queued' : 'failed';
}

/**
 * Before update-core.php runs: the core update and the reinstall become a
 * request. Every other action of the page (plugins, themes, translations,
 * dismiss) stays with WordPress.
 */
function keel_core_update_intercept()
{
    $action = isset($_GET['action']) ? sanitize_key(wp_unslash($_GET['action'])) : '';
    if (!in_array($action, array('do-core-upgrade', 'do-core-reinstall'), true)
        || !isset($_POST['upgrade'])) {
        return;
    }
    if (!current_user_can('update_core')) {
        wp_die(esc_html__('Sorry, you are not allowed to update this site.'), 403);
    }
    check_admin_referer('upgrade-core');
    $version = isset($_POST['version']) ? sanitize_text_field(wp_unslash($_POST['version'])) : '';
    if (!preg_match(KEEL_CORE_UPDATE_VERSION, $version)) {
        wp_die(esc_html('Keel: this is not a WordPress version.'), 400);
    }
    $result = keel_core_update_request($version, get_current_user_id());
    wp_safe_redirect(add_query_arg('keel-update', $result, self_admin_url('update-core.php')));
    exit;
}
add_action('load-update-core.php', 'keel_core_update_intercept', 1);

/** The status the root service wrote last, or null. */
function keel_core_update_status()
{
    if (!is_readable(KEEL_CORE_UPDATE_STATUS)) {
        return null;
    }
    $status = json_decode((string) file_get_contents(KEEL_CORE_UPDATE_STATUS), true);
    return is_array($status) && isset($status['state']) ? $status : null;
}

/** The sentence of a status, in words. */
function keel_core_update_sentence($status)
{
    $from = isset($status['from']) ? (string) $status['from'] : '';
    $to = isset($status['to']) ? (string) $status['to'] : '';
    $message = isset($status['message']) ? (string) $status['message'] : '';
    switch ($status['state']) {
        case 'running':
            return sprintf('Keel is updating WordPress from %s to %s now.', $from, $to);
        case 'done':
            return sprintf('Keel updated WordPress from %s to %s.', $from, $to);
        case 'restored':
            return sprintf('The update of WordPress from %s to %s failed. Keel put the saved database and core files back. %s', $from, $to, $message);
        case 'stopped':
            return sprintf('The update of WordPress from %s to %s stopped before it changed anything. %s', $from, $to, $message);
        case 'failed':
            return sprintf('The update of WordPress from %s to %s failed, and Keel could not put everything back. Ask the administrator of the server. %s', $from, $to, $message);
        case 'held':
            return sprintf('The update of WordPress from %s to %s failed after the upgrade of the database, and something else wrote to the database since. Keel kept that write and did not put the saved copy back. The site stays in maintenance until the administrator of the server decides. %s', $from, $to, $message);
        case 'kept':
            return 'The administrator of the server ended a held update and kept the site as it is. ' . $message;
        case 'refused':
            return 'Keel refused the update request. ' . $message;
        default:
            return $message;
    }
}

/** The notice, on the Dashboard and the Updates page, for administrators. */
function keel_core_update_notice()
{
    $screen = function_exists('get_current_screen') ? get_current_screen() : null;
    $screens = array('dashboard', 'dashboard-network', 'update-core', 'update-core-network');
    if (!$screen || !in_array($screen->id, $screens, true) || !current_user_can('update_core')) {
        return;
    }
    $class = 'notice-info';
    $lines = array();
    $queued = isset($_GET['keel-update']) ? sanitize_key(wp_unslash($_GET['keel-update'])) : '';
    if ($queued === 'failed') {
        $class = 'notice-error';
        $lines[] = 'Keel could not write the update request. Ask the administrator of the server.';
    } elseif (file_exists(KEEL_CORE_UPDATE_REQUEST)) {
        $lines[] = 'The update request waits for Keel. Load this page again in a minute.';
    }
    $status = keel_core_update_status();
    $log = '';
    if ($status !== null) {
        $lines[] = keel_core_update_sentence($status);
        if (in_array($status['state'], array('stopped', 'restored', 'failed', 'refused', 'held', 'kept'), true)) {
            $class = 'notice-error';
        } elseif ($status['state'] === 'done' && $class !== 'notice-error') {
            $class = 'notice-success';
        }
        if (!empty($status['log']) && is_string($status['log'])) {
            $log = $status['log'];
        }
    }
    $lines[] = KEEL_CORE_UPDATE_HOW;
    echo '<div id="keel-core-update" class="notice ' . esc_attr($class) . '">';
    foreach ($lines as $line) {
        echo '<p>' . esc_html($line) . '</p>';
    }
    if ($log !== '') {
        echo '<details><summary>Log of the last update</summary><pre>'
            . esc_html($log) . '</pre></details>';
    }
    echo '</div>';
}
add_action('admin_notices', 'keel_core_update_notice');
add_action('network_admin_notices', 'keel_core_update_notice');
