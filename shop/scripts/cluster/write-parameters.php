<?php
// Writes app/config/parameters.php, which the installer creates in Stage 1: database access and encryption keys.
// Every container gets the same keys from the secret shop_keys, so customers stay logged in and keep their carts
// after an update, and with more than one replica. Make the keys once with generate-keys.php.

require __DIR__ . '/settings.php';

$keys = json_decode(setting('SHOP_KEYS'), true);
$keyNames = ['cookie_key', 'cookie_iv', 'new_cookie_key', 'secret', 'api_private_key', 'api_public_key'];
foreach ($keyNames as $name) {
    if (!is_array($keys) || !is_string($keys[$name] ?? null) || $keys[$name] === '') {
        // Never print the value
        stop("SHOP_KEYS has no '$name'. Make the keys with generate-keys.php");
    }
}

$parameters = [
    'database_host' => setting('DB_SERVER'),
    'database_port' => setting('DB_PORT', '3306'),
    'database_name' => setting('DB_NAME'),
    'database_user' => setting('DB_USER'),
    'database_password' => setting('DB_PASSWORD'),
    'database_prefix' => setting('DB_PREFIX', 'ps_'),
    'database_engine' => 'InnoDB',
    'locale' => 'pl-PL',
    // PrestaShop sends the browser to the installer without this date. It uses it for nothing else we need.
    'ps_creation_date' => '2026-11-24',
];
foreach ($keyNames as $name) {
    $parameters[$name] = $keys[$name];
}
// In this file % marks a reference to another parameter, so a real % is written as %%
$parameters = str_replace('%', '%%', $parameters);

// The rest are PrestaShop's defaults (app/config/parameters.yml.dist), only without the toolbar for developers.
// The e-mail server the shop really uses is in the database.
$parameters += [
    'mailer_transport' => 'smtp',
    'mailer_host' => '127.0.0.1',
    'mailer_user' => null,
    'mailer_password' => null,
    'ps_caching' => 'CacheMemcache',
    'ps_cache_enable' => false,
    'use_debug_toolbar' => false,
];

$file = ($argv[1] ?? '/var/www/html') . '/app/config/parameters.php';
// Created empty and closed to others first, so the passwords are never readable by everyone
if (!touch($file) || !chmod($file, 0640) || !chown($file, 'www-data') || !chgrp($file, 'www-data')
    || file_put_contents($file, '<?php return ' . var_export(['parameters' => $parameters], true) . ";\n") === false) {
    stop("Cannot write $file");
}
say('parameters.php written');
