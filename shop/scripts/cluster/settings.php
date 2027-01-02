<?php
// Settings of the cluster container, read by the other scripts in this folder.

// The row of ps_configuration that says the data is complete. init-data.php writes it as its very last step, with the name
// of the snapshot as the value, and the shop does not start without it (wait-for-data.php).
const MARKER = 'CIOCIA_INIT_DONE';

/**
 * One setting: the Docker secret /run/secrets/<name in lowercase> if it exists, otherwise the environment variable.
 * So DB_PASSWORD is the secret `db_password` on the cluster and can be a plain variable in a local test.
 */
function setting(string $name, ?string $default = null): string
{
    $secret = '/run/secrets/' . strtolower($name);
    $value = is_file($secret) ? rtrim((string) file_get_contents($secret), "\r\n") : getenv($name);
    if ($value !== false && $value !== '') {
        return $value;
    }
    if ($default === null) {
        stop("$name is not set: give the variable $name or the secret " . strtolower($name));
    }

    return $default;
}

/** A new connection to the shop's database. Throws a PDOException whose message never contains the password. */
function database(): PDO
{
    $dsn = sprintf('mysql:host=%s;port=%s;dbname=%s', setting('DB_SERVER'), setting('DB_PORT', '3306'), setting('DB_NAME'));

    return new PDO($dsn, setting('DB_USER'), setting('DB_PASSWORD'), [
        PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_TIMEOUT => 5,
    ]);
}

function say(string $message): void
{
    echo '[entrypoint] ' . $message . PHP_EOL;
}

function stop(string $message): never
{
    fwrite(STDERR, '[entrypoint] ' . $message . PHP_EOL);
    exit(1);
}
