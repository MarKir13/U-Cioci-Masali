#!/bin/sh
# Start of the shop container on the cluster (target `cluster` of shop/Dockerfile, ADR 0016).
# Creates the files that the Stage 1 installer used to create, applies the settings stored in the database, then starts
# Apache. It never installs PrestaShop and never loads the data, which comes from the `init` service (ADR 0015).
set -eu

# Any other command (`php -m`, `sh`, generate-keys.php) runs as it is, without waiting for a database
if [ "${1:-}" != "apache2-foreground" ]; then
  exec "$@"
fi

scripts=/opt/ciocia/scripts/cluster
cd /var/www/html

say() {
  echo "[entrypoint] $*"
}

# 1. Database access and keys, from environment variables and Docker secrets
php "$scripts/write-parameters.php"

# 2. The name of the back office folder. In the image it is `admin`, which PrestaShop refuses to work with.
#    After a restart of the same container the folder already has its name.
admin="${PS_FOLDER_ADMIN:-}"
case "$admin" in
  '' | admin | *[!A-Za-z0-9_-]*)
    say "PS_FOLDER_ADMIN must be set, only letters, digits, - and _, and not 'admin'" >&2
    exit 1
    ;;
esac
if [ -d admin ]; then
  if [ -e "$admin" ]; then
    say "PS_FOLDER_ADMIN: '$admin' is already a part of PrestaShop, choose another name" >&2
    exit 1
  fi
  mv admin "$admin"
fi

# 3. The database is ready and `init` has finished. Otherwise stop: Swarm starts the container again.
php "$scripts/wait-for-data.php"

# 4. Domain, shop-settings.php, API key and admin password, from the variables, the image and the secrets
php "$scripts/apply-settings.php"

# 5. Files that contain the domain: .htaccess, robots.txt, e-mail templates.
#    As www-data, or the cache files would belong to root and Apache could not change them.
runuser -u www-data -- php /opt/ciocia/scripts/setup/generate-files.php

# 6. exec: Apache replaces this script as process 1, so it gets the stop signal from Docker
say "Starting Apache"
exec "$@"
