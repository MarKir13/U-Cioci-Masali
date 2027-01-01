<?php
// Waits until the database answers and `init` has filled it completely. Only reads.
//
// The sign that the data is complete is a row CIOCIA_INIT_DONE in the table ps_configuration. `init` (S2-07) must
// write it as its very last step. Without it the shop could start on a half-loaded database.

require __DIR__ . '/settings.php';

const MARKER = 'CIOCIA_INIT_DONE';
// Then stop with an error, and Swarm starts the container again. Long enough for a slow start of the database, short
// enough not to delay a rollback (ADR 0015, "Start-up order").
const TIMEOUT_SECONDS = 60;

$dsn = sprintf('mysql:host=%s;port=%s;dbname=%s', setting('DB_SERVER'), setting('DB_PORT', '3306'), setting('DB_NAME'));
$user = setting('DB_USER');
$password = setting('DB_PASSWORD');
$query = 'SELECT value FROM `' . setting('DB_PREFIX', 'ps_') . 'configuration` WHERE name = ' . "'" . MARKER . "'";

$deadline = time() + TIMEOUT_SECONDS;
$lastProblem = '';
do {
    try {
        $database = new PDO($dsn, $user, $password, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_TIMEOUT => 5,
        ]);
        if ($database->query($query)->fetchColumn()) {
            say('Database ready');
            exit(0);
        }
        $problem = 'the database has no ' . MARKER . ' yet, init has not finished';
    } catch (PDOException $exception) {
        // No connection, or no tables yet. The message never contains the password.
        $problem = $exception->getMessage();
    }
    if ($problem !== $lastProblem) {
        say("Waiting: $problem");
        $lastProblem = $problem;
    }
    sleep(2);
} while (time() < $deadline);

stop('Gave up after ' . TIMEOUT_SECONDS . " s: $lastProblem");
