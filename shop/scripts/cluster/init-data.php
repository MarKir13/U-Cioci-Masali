<?php
// The `init` service of the cluster (issue #130, ADR 0018): fills an empty database and empty volumes with the snapshot
// made by deploy/snapshot/build.sh. Runs on every deployment, from the shop image, as root:
//   php /opt/ciocia/scripts/cluster/init-data.php
// Needs only the DB_* settings (settings.php). What it finds decides what it does (ADR 0015, "Start-up order"):
//   no tables in the database             fills the volumes, loads the database, writes the marker as the last step
//   the marker, every volume filled       nothing
//   the marker, a volume not filled       fills only that volume, the database stays as it is
//   tables but no marker                  stops with an error and deletes nothing (README, "The first start")

require __DIR__ . '/settings.php';

// Every published snapshot: its GitHub Release and the sha256 of its shop-data.tar.gz. An empty shop gets the last one.
// Never remove the older ones: the files of products are named after IDs in the database, so a shop filled from an older
// snapshot has to get a lost volume back from the same one.
const SNAPSHOTS = [
    'shop-data-v1' => '20aede78faafbf9e468a2d3bd148594692b29d13e8bfd2c93f14d1415639a6da',
];
const RELEASES = 'https://github.com/MarKir13/U-Cioci-Masali/releases/download';

const SHOP_DIR = '/var/www/html';
// The four volumes (ADR 0015), the same as in deploy/snapshot/build.sh
const VOLUMES = ['img', 'upload', 'download', 'modules/ps_imageslider/images'];
// Written into a volume when all its files are there. Holds the name of the snapshot.
const VOLUME_MARKER = '.initialised';
// Outside the shared storage, which has little room
const ARCHIVE = '/tmp/shop-data.tar.gz';
const DUMP = '/tmp/db.sql';

const CONNECT_TIMEOUT_SECONDS = 60;
// Longer than a whole run, so a second copy waits for the first one and then finds nothing to do
const LOCK_TIMEOUT_SECONDS = 900;

/** Connects, also when the database or its network is not ready yet. */
function connect(): PDO
{
    $deadline = time() + CONNECT_TIMEOUT_SECONDS;
    while (true) {
        try {
            return database();
        } catch (PDOException $exception) {
            if (time() >= $deadline) {
                throw $exception;
            }
            sleep(2);
        }
    }
}

/**
 * Lets only one copy of init work at a time. The lock belongs to this connection, so the database releases it when the
 * script ends, also after a crash. Its name starts with our database, because locks are shared by the whole server.
 */
function lock(PDO $database): void
{
    $lock = $database->prepare("SELECT GET_LOCK(CONCAT(DATABASE(), '.init'), ?)");
    $lock->execute([LOCK_TIMEOUT_SECONDS]);
    if ((int) $lock->fetchColumn() !== 1) {
        stop('Another init has been running for ' . LOCK_TIMEOUT_SECONDS . ' s');
    }
}

/** The snapshot this database was filled from, or null if it is empty. Stops if it is filled only partly. */
function snapshotOfDatabase(PDO $database): ?string
{
    $tables = $database->query('SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE()')
        ->fetchAll(PDO::FETCH_COLUMN);
    if (!$tables) {
        return null;
    }
    $marker = false;
    if (in_array('ps_configuration', $tables, true)) {
        $query = $database->prepare('SELECT value FROM ps_configuration WHERE name = ?');
        $query->execute([MARKER]);
        $marker = $query->fetchColumn();
    }
    if (!$marker) {
        stop('The database has ' . count($tables) . ' tables but no ' . MARKER . ', so an earlier init was interrupted or'
            . ' the data is not ours. Nothing was changed. What to do: README, "The first start"');
    }
    if (!isset(SNAPSHOTS[$marker])) {
        stop("The database was filled from '$marker', which is not in SNAPSHOTS");
    }

    return $marker;
}

/** Runs a program with its arguments and stops if it fails. */
function run(string ...$command): void
{
    passthru(implode(' ', array_map('escapeshellarg', $command)), $code);
    if ($code !== 0) {
        stop("$command[0] failed with code $code");
    }
}

function download(string $snapshot): void
{
    $url = setting('SNAPSHOT_URL', RELEASES . "/$snapshot/shop-data.tar.gz");
    say("Downloading $url");
    run('curl', '-fsSL', '--retry', '5', '--connect-timeout', '30', '-o', ARCHIVE, $url);
    $sha256 = hash_file('sha256', ARCHIVE);
    if ($sha256 !== SNAPSHOTS[$snapshot]) {
        stop("This is not the archive of $snapshot: its sha256 is $sha256, expected " . SNAPSHOTS[$snapshot]);
    }
}

/** Unpacks the folders, with www-data as the owner, as in the archive. Files of the same name are replaced. */
function fillVolumes(array $volumes, string $snapshot): void
{
    foreach ($volumes as $volume) {
        // The files would go into this container and disappear with it
        exec('mountpoint -q ' . escapeshellarg(SHOP_DIR . "/$volume"), $output, $code);
        if ($code !== 0) {
            stop(SHOP_DIR . "/$volume is not a volume, check the stack file");
        }
        // First, so a volume filled only partly never has the marker
        @unlink(markerFile($volume));
    }
    run('tar', '-xzf', ARCHIVE, '-C', SHOP_DIR, ...$volumes);
    foreach ($volumes as $volume) {
        if (file_put_contents(markerFile($volume), $snapshot . "\n") === false) {
            stop('Cannot write ' . markerFile($volume));
        }
    }
    say('Volumes filled: ' . implode(', ', $volumes));
}

function markerFile(string $volume): string
{
    return SHOP_DIR . "/$volume/" . VOLUME_MARKER;
}

/**
 * Loads db.sql statement by statement: the whole file would be over the limit of one query (max_allowed_packet).
 * mysqldump writes line breaks inside texts as \n, so a line that ends with ; is always the end of a statement.
 */
function loadDatabase(PDO $database, string $snapshot): void
{
    run('tar', '-xzf', ARCHIVE, '-C', dirname(DUMP), basename(DUMP));
    $statement = '';
    foreach (new SplFileObject(DUMP) as $line) {
        if ($statement === '' && (trim($line) === '' || str_starts_with($line, '--'))) {
            continue;
        }
        $statement .= $line;
        if (str_ends_with(rtrim($line), ';')) {
            $database->exec($statement);
            $statement = '';
        }
    }
    // Two secrets of the newsletter module: NW_SALT signs links in its e-mails, PS_NEWSLETTER_RAND is a part of the address
    // of an exported list of subscribers. The snapshot is public and has neither, so every shop gets its own.
    // One INSERT: the marker appears only together with them, when everything else is in the database.
    $database->prepare('INSERT INTO ps_configuration (name, value, date_add, date_upd)'
        . " VALUES ('NW_SALT', ?, NOW(), NOW()), ('PS_NEWSLETTER_RAND', ?, NOW(), NOW()), (?, ?, NOW(), NOW())")
        ->execute([bin2hex(random_bytes(8)), bin2hex(random_bytes(16)), MARKER, $snapshot]);
    say('Database loaded');
}

// Swarm keeps stopped containers for a while, and they should not keep 200 MB each
register_shutdown_function(function (): void {
    @unlink(ARCHIVE);
    @unlink(DUMP);
});

try {
    $started = time();
    $database = connect();
    lock($database);
    $snapshot = snapshotOfDatabase($database);
    $empty = $snapshot === null;
    $snapshot ??= array_key_last(SNAPSHOTS);

    // An empty database gets all files again: the ones in the volumes may come from another snapshot
    $volumes = $empty ? VOLUMES : array_values(array_filter(VOLUMES, fn ($volume) => !is_file(markerFile($volume))));
    if (!$volumes) {
        say("The shop already has its data ($snapshot), nothing to do");
        exit(0);
    }

    say($empty ? "Empty database: loading $snapshot" : "Restoring from $snapshot: " . implode(', ', $volumes));
    download($snapshot);
    fillVolumes($volumes, $snapshot);
    if ($empty) {
        loadDatabase($database, $snapshot);
    }
    say('Init finished in ' . (time() - $started) . ' s');
} catch (PDOException $exception) {
    // One line with the reason in the log, instead of PHP's stack trace
    stop('Database: ' . $exception->getMessage());
}
