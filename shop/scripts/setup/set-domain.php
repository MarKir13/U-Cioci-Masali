<?php
// Sets the shop's address in the database: the domain from PS_DOMAIN and HTTPS from PS_ENABLE_SSL. PrestaShop builds
// every link from it and redirects any other address to it.
//
// Runs on every start, before Apache (issue #129): locally from scripts/init/20-set-domain.sh, on the cluster from
// scripts/cluster/apply-settings.php. So a new address needs only new variables and a restart. The files that contain
// the domain are made again by generate-files.php, which has to run after this script.

require __DIR__ . '/bootstrap.php';

try {
    $domain = (string) getenv('PS_DOMAIN');
    if (!preg_match('/^[A-Za-z0-9.-]+(:[0-9]+)?$/', $domain)) {
        throw new RuntimeException("PS_DOMAIN must be the address in the browser without https://, such as localhost:8443, now: '$domain'");
    }
    // On, unless it is switched off with 0
    $ssl = getenv('PS_ENABLE_SSL') === '0' ? 0 : 1;

    $old = Configuration::get('PS_SHOP_DOMAIN_SSL');
    // The port is a part of both values, so plain HTTP and HTTPS have the same one
    Db::getInstance()->update('shop_url', ['domain' => pSQL($domain), 'domain_ssl' => pSQL($domain)], 'main = 1');
    Configuration::updateValue('PS_SHOP_DOMAIN', $domain);
    Configuration::updateValue('PS_SHOP_DOMAIN_SSL', $domain);
    Configuration::updateValue('PS_SSL_ENABLED', $ssl);
    Configuration::updateValue('PS_SSL_ENABLED_EVERYWHERE', $ssl);

    say("Domain: $domain" . ($old === $domain ? '' : " (was $old)") . ', HTTPS ' . ($ssl ? 'on' : 'off'));
} catch (Throwable $exception) {
    fwrite(STDERR, '[setup] FAILED: ' . $exception->getMessage() . PHP_EOL);
    exit(1);
}
