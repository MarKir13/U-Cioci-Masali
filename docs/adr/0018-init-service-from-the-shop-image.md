# 0018. The init service: run from the shop image, with a list of snapshots

- Status: Accepted
- Date: 2027-01-02
- Authors: Piotr Bortnowski

Replaces two sentences of ADR 0015: that `init` has an image of its own in GHCR (#127), and that it takes PrestaShop's
default files from the image.

## Context

ADR 0015 decided that a one-shot service `init` fills an empty database and four empty volumes, and what it does in each
state it can find. ADR 0017 decided what it loads: one archive with a database dump and the files of the volumes. This
ADR decides what `init` is built from, how it knows which archive belongs to a shop, and what happens after an
interrupted run.

## Options considered

### The image of init

**The shop image with another command (chosen)**

`php /opt/ciocia/scripts/cluster/init-data.php`. The entrypoint already runs any command other than Apache as it is.

- Pro: no third image of ours to build, scan, publish and keep public (S2-W1, S2-D2).
- Pro: it reads secrets and connects to the database with the same code as the shop (`settings.php`).
- Pro: one PHP process holds the database connection, and with it the lock, from the start to the end.
- Con: the script splits the dump into statements by itself, since PHP has no command for loading a file. The format of
  `mysqldump` makes this simple: a line that ends with `;` ends a statement.

**An image of its own with the MySQL client and a shell script**

- Pro: `mysql < db.sql` loads the dump.
- Con: one more image with its own Dockerfile and its own vulnerabilities.
- Con: in a shell script every `mysql` command is a new connection, and a lock ends with its connection.

**The importer's image (Python)**

- Con: the same as above, and it would also bring the importer, which the cluster does not use.

### Which archive belongs to a shop

Files of products are named after IDs in the database: `img/p/1/2/3/123.jpg` is image 123. A new snapshot gives other
IDs to the same products. If a shop filled from the first snapshot got a lost volume back from the second one, its
products would show wrong photos.

**A list of all published snapshots in the code (chosen)**

`SNAPSHOTS` in `init-data.php` holds the Release and the sha256 of each one. The marker `CIOCIA_INIT_DONE` in the database
holds the name of the snapshot the shop was filled from. An empty database gets the last one, a lost volume comes from
the one in the marker.

- Con: published Releases must never be deleted or replaced.

**Only the current snapshot**

- Con: wrong photos, as described above, and nothing would report it.

### After an interrupted load of the database

**Stop, and let a person empty the database (chosen)**

- Pro: `init` has no code that deletes tables, so no mistake in it can delete a shop with orders.
- Con: a manual step. Loading takes about 15 seconds, so it is unlikely to be interrupted.

**Delete the tables and start again**

- Con: after a lost marker it would delete a working shop.

An interrupted download or unpacking needs nobody: the database is still empty, so the next run starts from the
beginning.

## Decision

`init` is a service with the shop image and the command above. In the database it takes a lock for the whole run, so a
second copy waits and then finds nothing to do. The order is: check the archive, fill the volumes, write
`.initialised` into each, load the database, and write two new secrets of the newsletter module and `CIOCIA_INIT_DONE`
in one statement.

`init` also stops if one of the four folders is not a volume, because the files would disappear with its container.

`deploy/test-init.sh` tests all of this on an empty MySQL 5.7. CI runs it on the published shop image.

## Consequences

- #127: no image for `init`. Only Mailpit has to be copied to our GHCR.
- #128: `init` uses the same image tag as `shop`, the same four volumes, the database network, and only the settings
  `DB_*` with the secret `db_password`. It needs access to the internet, to download the archive.
- A new snapshot is a new Release and a new line in `SNAPSHOTS`, in one pull request. The Release has to be published
  before that pull request is merged, or the test in `publish.yml` fails.
- `SNAPSHOT_URL` replaces the address of the archive, for example if GitHub cannot be reached from the cluster. The
  sha256 still has to match.
- The `.initialised` files can be read through the browser (`/img/.initialised`). They hold only the name of a public
  Release.
- A volume that is restored gets back only the files of the snapshot. Files added later come from a backup (#140).
- V8 of ADR 0015 is partly confirmed, in a local Swarm (Docker 28, 2027-01-02) with a small test image: every
  `docker stack deploy` runs a finished `replicated-job` again, also when nothing has changed, and a service that stops
  with an error is started again. It has to be repeated on the cluster (#128).
- From an empty database to a working shop took 35 s on a laptop, without the download. Not measured yet on the cluster,
  where the volumes are on NFS.
