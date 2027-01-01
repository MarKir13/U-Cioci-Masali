<?php
// Applies the settings that are stored in the database, on every start of the cluster container (ADR 0015, "Settings
// stored in the database"). So a new variable, secret or shop-settings.php reaches a shop that already has data.
//
// Every step updates its records in place, so a start with the same values adds nothing. Only one container does this
// at a time: during an update two of them run side by side, and both would write the same records.

require __DIR__ . '/settings.php';

// In this order: the configuration installs the module whose API resource webservice.php gives rights to
const STEPS = ['set-domain.php', 'shop-content.php', 'configure-shop.php', 'webservice.php', 'set-admin-password.php'];
const LOCK_TIMEOUT_SECONDS = 120;
// The key from deploy/.env.example, which everyone can read. On the cluster other teams' containers can reach the API
// over the database network, and only the key protects it there.
const PUBLIC_KEY = 'CHANGEMECHANGEMECHANGEMECHANGEME';

// The steps read environment variables, also when the value is a secret. Only the steps get these: Apache is started by
// entrypoint.sh, which does not have them.
foreach (['PS_DOMAIN', 'PS_WEBSERVICE_KEY', 'ADMIN_MAIL', 'ADMIN_PASSWORD'] as $name) {
    putenv($name . '=' . setting($name));
}
if (setting('PS_WEBSERVICE_KEY') === PUBLIC_KEY) {
    stop('PS_WEBSERVICE_KEY is the public example from deploy/.env.example, make your own');
}

// The lock belongs to this connection: the database releases it when the script ends, also after a crash. Locks are
// shared by the whole server, and so by all teams, so its name starts with the name of our database.
try {
    $database = database();
    $lock = $database->prepare("SELECT GET_LOCK(CONCAT(DATABASE(), '.settings'), ?)");
    $lock->execute([LOCK_TIMEOUT_SECONDS]);
    $locked = (int) $lock->fetchColumn() === 1;
} catch (PDOException $exception) {
    // One line with the reason in the log, instead of PHP's stack trace
    stop('Database: ' . $exception->getMessage());
}
if (!$locked) {
    stop('Another container has been applying settings for ' . LOCK_TIMEOUT_SECONDS . ' s');
}

foreach (STEPS as $step) {
    // As www-data, or the cache files would belong to root and Apache could not change them
    passthru('runuser -u www-data -- php ' . escapeshellarg(dirname(__DIR__) . "/setup/$step"), $code);
    if ($code !== 0) {
        // Stop instead of serving a half-configured shop: Swarm starts the container again, or rolls an update back
        stop("$step failed with code $code");
    }
}
say('Settings applied');
