<?php
// Prints new encryption keys for the shop, as the JSON that the secret shop_keys holds (see write-parameters.php).
// Run once per cluster, by a team member, never by an AI tool, and never commit the result:
//   docker run --rm <shop image> php /opt/ciocia/scripts/cluster/generate-keys.php | docker secret create <name> -
// New keys log all customers out and empty the carts of guests.
//
// The same kinds of keys as in PrestaShop's installer (src/PrestaShopBundle/Install/Install.php).

require ($argv[1] ?? '/var/www/html') . '/vendor/autoload.php';

$rsa = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
if (!$rsa || !openssl_pkey_export($rsa, $privateKey)) {
    fwrite(STDERR, 'Cannot create the RSA key: ' . openssl_error_string() . PHP_EOL);
    exit(1);
}

echo json_encode([
    'cookie_key' => bin2hex(random_bytes(32)),
    'cookie_iv' => bin2hex(random_bytes(16)),
    // Has its own format with a checksum, so it cannot be any random text
    'new_cookie_key' => Defuse\Crypto\Key::createNewRandomKey()->saveToAsciiSafeString(),
    'secret' => bin2hex(random_bytes(32)),
    'api_private_key' => $privateKey,
    'api_public_key' => openssl_pkey_get_details($rsa)['key'],
]) . PHP_EOL;
