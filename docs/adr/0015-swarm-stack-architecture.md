# 0015. Architecture of the Docker Swarm stack

- Status: Accepted
- Date: 2026-12-29
- Authors: Piotr Bortnowski

Points marked **[TO VERIFY Vn]** are working assumptions. The section
[Assumptions to verify](#assumptions-to-verify) says how to check each one and what changes if it is wrong.

## Context

Stage 2 runs the Stage 1 shop as exactly one stack on the student Docker Swarm cluster (S2-W1, S2-W2). Issues #126 to
#130, #137 and #140 depend on where data is stored, how secrets are passed and in what order services start (#125).

`deploy/compose.yaml` cannot be deployed there as it is:

- `docker stack deploy` ignores `build:` and `restart:`, and does not order services by `depends_on`.
- The whole shop, code included, lives in the volume `shop-data`. A named volume with default options exists only on
  its own node. If Swarm moved the shop to another node, it would start with an empty volume and run the PrestaShop
  installer against a database that already has data.
- It has its own MariaDB, while the cluster requires the shared database server.

What the cluster gives us, from its instructions and from tests on it on 2026-12-29:

| Topic | Finding | Checked by |
|---|---|---|
| Nodes | 4, each with 24 CPU cores and about 16.8 GB of memory in total, shared by all teams | `docker node inspect` |
| Shared storage | One NFS directory, visible from the nodes | A job on every node that wrote a file |
| Write access | root can write and change the owner, `www-data` (UID 33) can write | The same job, as root and as UID 33 |
| Storage limit | 500 MB per team for all volumes and files | Instructions |
| Placement | A service must not be tied to a node; any node may fail | Instructions |
| Database | MySQL 5.7, `max_allowed_packet` 4 MB, 151 connections for all teams together | SQL queries |
| Database account | We may create our own database and a user limited to it | Confirmed by the team |
| Database network | An overlay network we can join; the server answers by its service name | `nc` from a service |
| Secrets | We can create Docker secrets | `docker secret create` |
| Images | Nodes pull our public GHCR images without logging in | `docker pull` |
| Names | Everything we create has the prefix `BE_<team number>`; the team number is the lowest student number in the team | Instructions |
| Port | The lowest student number in the team without its last digit. If it is taken, the next person's number, and after all of them the same numbers plus 1. Ours is free | Instructions, `docker service ls` |

This file uses placeholders for names and addresses, because the repository is public.

## Options considered

### Where the shop's files live

**Code in the image, only changing files on the shared storage (chosen)**

- Pro: the shop starts on any node with the same files, and a new image is a complete update.
- Pro: fits the 500 MB limit, which then has to hold only images and uploads.
- Con: a module installed or a file edited in the back office is lost with the container. That is already our rule:
  code comes from the repository (ADR 0005).
- Con: `parameters.php` and `.htaccess`, which the installer writes once today, have to be created at every start.

**The whole `/var/www/html` on the shared storage**

- Pro: closest to Stage 1.
- Con: PrestaShop's code and cache are tens of thousands of small files, slow over NFS, and take most of the 500 MB.
- Con: two shop containers during an update would overwrite each other's code and cache.

**Local volumes, with the shop tied to one node by a placement constraint**

- Pro: the simplest setup and the fastest disk.
- Con: the cluster instructions forbid tying a service to a node. If that node fails, the shop and its images are gone.

### How the shared storage is mounted

**Named volumes that point to directories on the shared storage (chosen)**

The `local` driver with `type: none`, `o: bind` and `device: ${STORAGE_DIR}/...`.

- Pro: S2-W2 asks for a volume, and the path of the storage stays out of the repository.
- Pro: `nocopy` can be set, so Docker does not copy files from the image on first use and only `init` fills the storage.
- Con: Docker keeps the options a volume was created with on each node. After a change of `STORAGE_DIR` the volume needs
  a new name, because we cannot log in to every node to delete the old one.
- Con: Docker does not create the directory in `device`. If it is missing, the mount fails and neither `init` nor `shop`
  can start, so `deploy.sh` creates the directories first.

**Bind mounts in the service**

- Pro: shorter, and nothing is remembered on the nodes.
- Con: S2-W2 asks for a volume, and #128 rules out bind mounts.

### How the database is filled

**A one-shot `init` service inside the stack (chosen)**

- Pro: `deploy.sh` alone turns an empty database into a working shop (S2-D1), once the database, its user and the
  secrets exist.
- Con: `init` has to be safe to run again on every deployment.

**By hand after the deployment, as in Stage 1**

- Con: a manual step, so no points for S2-D1, and one more thing to do in the 15 minutes of the failure scenario.

What `init` loads (a snapshot or the API import) is decided in the ADR of #130.

### Where TLS keys come from

**Docker secrets, created once by the team (chosen)**

- Pro: the same certificate on every node and after every restart.
- Con: one more step before the first deployment.

**Generated in a volume at first start, as in ADR 0002**

- Con: with a local volume every node makes its own certificate, so the browser warns again whenever the proxy moves.

ADR 0002 stays valid for the local start.

### How the cluster is updated

**One script, `deploy/deploy.sh <tag>`, run by a team member (chosen)**

- Pro: gives the same point in S2-D2 as a runner and needs nothing installed on the cluster.
- Con: a person has to start it.

**A self-hosted runner in the cluster's network**

- Con: allowed only if the cluster instructions permit it, and they do not mention it.
- Con: our repository is public, so a pull request from a fork could try to run its code inside the faculty network.

## Decision

### Services

`deploy/stack.yaml`, separate from `compose.yaml`, defines four services:

| Service | Task | Networks | Replicas | First limits **[TO VERIFY V6]** |
|---|---|---|---|---|
| `proxy` | nginx: TLS, redirect to HTTPS, blocks the API paths | internal | 1 | 0.5 CPU, 128 MB |
| `shop` | PrestaShop with Apache | internal, database | 1, for a moment 2 during an update | 2 CPU, 2 GB |
| `mailpit` | Receives the shop's e-mail | internal | 1 | 0.25 CPU, 128 MB |
| `init` | Fills an empty database and storage, then exits | internal, database | job (`replicated-job`) | 1 CPU, 1 GB |

- All images come from our GHCR with a `sha-` or version tag, Mailpit as our own copy (#127).
- There is no database service. The shop uses its own database on the shared MySQL 5.7 server **[TO VERIFY V5]** and its
  own database user, which can access only that database. The team creates both once, before the first deployment.
- No service has a placement constraint.
- Long-running services have a healthcheck and are always restarted; `init` is restarted only on failure.

### Networks and ports

- Only `proxy` publishes a port, the one given by the rule in the instructions. It is set in the environment file and
  checked with `docker service ls` before the first deployment. One port serves both protocols:
  nginx answers plain HTTP on the HTTPS port with 301 (error 497) **[TO VERIFY V3]**.
- The shop is opened at `https://localhost:<port>` through an SSH tunnel, so `localhost:<port>` is the shop's domain.
  The local end of the tunnel must use the same port number, since PrestaShop redirects to its own domain. The domain
  is an environment variable (#129) **[TO VERIFY V2]**.
- Only `shop` and `init` join the database network. Other teams' services may be on it with names like `mailpit`, so the
  shop reaches our services by their full names, such as `<stack>_mailpit`.
- nginx looks up `shop` for each request and not only at its start, so it does not depend on the start order.
- The Mailpit UI is not published on its own port. It is reachable only through `proxy`, with a password
  **[TO VERIFY V7]**.

### Data

| Data | Place |
|---|---|
| PrestaShop, theme, modules | Image, without the `install` directory |
| `img/`, `upload/`, `download/`, `modules/ps_imageslider/images/` | Shared storage, one named volume each, `nocopy` **[TO VERIFY V10]** |
| Products, settings, customers, orders | Shared database server |
| `var/cache`, CSS and JS cache of the theme | Inside the container, new after every start |
| `parameters.php`, `.htaccess` | Created at every start from secrets and environment variables |
| E-mails in Mailpit | Inside the container, lost after a restart. They are test messages |

- The cluster gets a fixed set of about 1050 products with 1110 images (60 products have two). A trial selection gives
  about 224 MB with thumbnails, while all images take about 1.1 GB **[TO VERIFY V4]**.
- Each volume has its own directory on the shared storage. `deploy.sh` creates missing ones before it
  deploys the stack, and `init`, which runs as root, gives them to `www-data`.
- A mounted volume hides the files that the image has in the same place, so `init` fills all four volumes: PrestaShop's
  default files, including the `.htaccess` files in `img/`, `upload/` and `download/`, the product images, and our
  banner slides. Without the `.htaccess` files, Apache would serve customers' uploaded files to anyone with the address.
- `init` ends each volume with a marker file, `.initialised`. It shows that the volume was filled completely, separately
  from the marker in the database.
- Backups are never kept on the cluster (#140): they would use the 500 MB, and hold customer data.

### Secrets

External Docker secrets, created by a team member and never passed to AI tools:

- database password,
- admin password,
- PrestaShop's cookie and encryption keys,
- Webservice API key,
- TLS certificate and its key,
- password of the Mailpit UI.

A secret cannot be changed in place, so its name ends with a version: `<stack>_db_password_v1`. The entrypoint reads
`/run/secrets/*`. Values that are not secret (domain, port, storage path, image tag) are environment variables in a
gitignored file, with `deploy/stack.env.example` in the repository.

### Start-up order

Swarm starts everything at once, so each service waits for what it needs:

1. `init` runs on every deployment. It waits for the database, takes a lock in it and checks the markers:

   | Database | Volumes | What `init` does |
   |---|---|---|
   | No tables | Any | Fills the volumes, loads the data, writes the marker in the database last |
   | Tables, no marker | Any | Stops with an error and deletes nothing |
   | Marker | All have the marker file | Exits with 0 |
   | Marker | A marker file is missing | Restores the files of that volume only, and does not change the database |

2. `shop` waits for the database and the marker in it, creates its configuration files, applies the settings described
   below and starts Apache. It never installs PrestaShop or loads the data.
3. `proxy` and `mailpit` do not wait. Until the shop is ready, the proxy answers 502.

Files restored by `init` come from the image and the snapshot. Files added later, such as customers' uploads, come back
only from a backup (#140).

`shop` waits for the marker for about a minute and then exits with an error, so Swarm starts it again until `init` is
done. Failed `shop` tasks during the first deployment are therefore normal, and `deploy.sh` waits for the healthy shop
instead of stopping at them. The `start_period` of the healthcheck only has to cover this wait and the settings, a few
minutes. A `start_period` longer than the first run of `init` (limit: 20 minutes) would also apply to every later
update, and a broken image would be rolled back only after that time **[TO VERIFY V8]**.

### Settings stored in the database

Many settings are in the database, so a new variable, secret or image does not change them by itself. `shop` applies
them on every start, before Apache:

| Setting | Source | Applied by |
|---|---|---|
| Domain, port, SSL, mail server | Environment variables | The step planned in #129 |
| Webservice key | Secret | `webservice.php` |
| Admin password | Secret | A new script; it writes only if the password differs |
| Content, delivery, payments and the rest of `shop-settings.php` | Image | `shop-content.php`, `configure-shop.php` |

- To change one of them, change the variable, the image, or the version of the secret, and run `deploy.sh`. We cannot
  run the scripts by hand as in Stage 1, because the shop may be on a node that we cannot log in to.
- These scripts already update records in place (ADR 0005). They run under a database lock, so two containers never
  apply settings at the same time.
- With `start-first` the old container still serves customers at that moment and sees the new settings at once. A new
  image may therefore only change settings in a way that the previous one can still read. After a change of the domain,
  the old container redirects to the new one until it stops **[TO VERIFY V9]**.
- A rollback brings back the image and the variables, but not the settings in the database, because the old container
  was never restarted. After a rollback, `docker service update --force <stack>_shop` starts it again and applies its
  own settings. This belongs in the runbook (#140).
- A change made to these settings in the back office lasts only until the next start. That is already our rule
  (ADR 0005).

### Replicas and updates

- One replica of each service. The shop is updated with `order: start-first` and `failure_action: rollback`, so two
  shop containers run side by side for a moment **[TO VERIFY V9]**.
- Both have the same cookie keys, so customers stay logged in and keep their carts, which are in the database.
- `MaxRequestWorkers` in Apache is about 20 for each shop container. Apache's default of 150 workers could use all 151
  connections of the shared server and stop the shops of other teams.
- The database user has its own limit of about 80 connections: two containers with 20 workers each, and up to two
  connections per request **[TO VERIFY V6]**.

## Assumptions to verify

| No. | Assumption | How to verify | If it is wrong | Issue |
|---|---|---|---|---|
| V2 | The lecturer opens the shop at `localhost:<port>` through a tunnel | Ask the lecturer | Change the domain variable and create a new certificate | #125, #129 |
| V3 | One port is enough for HTTP and HTTPS | `curl` in a local Swarm: 301 on HTTP, 200 on HTTPS | Publish a second port, chosen by the rule in the instructions | #128, #129 |
| V4 | The product set and thumbnails take less than 300 MB | Build the set and measure `img/` | One image for every product except 50 that keep two (`check-catalog.sh` needs them), or fewer products (at least 1000 after variants are joined) | #130 |
| V5 | PrestaShop, our modules and the data work on MySQL 5.7 | Clean install and E2E tests on `mysql:5.7` locally; load the prepared data there | Build the data on MySQL 5.7 instead of MariaDB, fix the queries that fail | #126, #130 |
| V6 | The first limits are enough, and a request uses at most two database connections | `docker stats` and the number of our connections when idle, during E2E and during the load test | Change the limits and the number of Apache workers | #137, #138 |
| V7 | Mailpit works behind the proxy with a password, also for the E2E tests | E2E run against a local Swarm | Publish a second port with a password, or run E2E without Mailpit | #128, #136 |
| V8 | `replicated-job` runs again on every deployment, `nocopy` volumes work with `docker stack deploy`, and a `shop` that exits while waiting is started again until `init` is done | Deploy twice in a local Swarm, delete one volume's files and deploy again, then repeat on the cluster | `init` as a normal service with `restart_policy: on-failure`; a longer `start_period` for the first deployment only | #128, #130 |
| V9 | Two shop containers can run side by side with separate caches, including the combined CSS and JS files, while the new one applies its settings | Request the home page and a cart every second during an update that also changes `shop-settings.php`, with the cache on | `order: stop-first`, with an interruption of at most 30 s | #137, #138 |
| V10 | Images from NFS are fast enough | Lighthouse and the load test on the cluster | Let nginx cache the images | #138 |

V1 (our own database user) was confirmed and is no longer an assumption. V2 needs an answer from the lecturer. V6 and
V10 need the cluster. The rest can be checked on our own computers, where a local Swarm starts with `docker swarm init`.

## Consequences

- #126: the image has two targets, one for the cluster without the installer and one for the local start.
- #127: Mailpit and `init` are added to our images in GHCR. ADR 0006 expected Mailpit to come from Docker Hub.
- #128: the volumes are named volumes with bind options, not the bind mounts that the issue rules out.
- #128: `deploy.sh` also creates the directories of the volumes.
- #129: on the cluster the certificate comes from a secret, so `15-generate-cert.sh` must not replace it. The step that
  applies the domain on every start also applies the Webservice key, the admin password and `shop-settings.php`.
- #130: the archive has to fit in 500 MB, so it cannot be the current backup of about 0.96 GB. It needs the product set
  described above, and data that loads on MySQL 5.7. `init` fills four volumes, not only the product images, and marks
  each of them. The domain, the admin password and the Webservice key are set by `shop` on every start, not by `init`.
- #140: the volumes are on shared storage and not on a node, and the database is outside the stack, so `backup.sh` and
  `restore.sh` cannot use `docker compose exec` in a `db` container.
- The shop survives the failure of any single node, but not of the storage or the database server. We cannot change
  that, so a current backup outside the cluster is needed.
- The shop listens on plain HTTP on the shared database network, past the proxy and its block on `/api/`. Only the
  Webservice key protects the API there, so the key must be our own and never the placeholder from `.env.example`.
- More than one permanent shop replica is possible later, but doubles the database connections. The back office may ask
  the user to log in again after an update, since PHP sessions stay inside the container.
- `compose.yaml` stays the way to start the shop locally and in CI. A setting added to one file has to be checked in
  the other.
