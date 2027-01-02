#!/bin/sh
# Builds the data of the cluster shop (issue #130, ADR 0017): installs a clean shop on MySQL 5.7, imports the products of
# cluster-products.json and packs the result into deploy/snapshot/shop-data.tar.gz (gitignored):
#   manifest.txt                                           date, git commit, PrestaShop version, number of products
#   db.sql                                                 the database without customers, orders, keys and passwords
#   img/ upload/ download/ modules/ps_imageslider/images/  the folders that are volumes on the cluster (ADR 0015)
#
# Usage, from the repo root:  sh deploy/snapshot/build.sh
# About 8 minutes, if the product images are already in scraper-results/images/; otherwise init downloads them first.
# Publishing the archive: README, "The data of the cluster".
#
# Works in its own Compose project, ciocia-snapshot, which it removes at the end. The local shop is not touched and may
# be running. All passwords are the example ones from .env.example, so no real one can get into the archive.
set -eu

# Git Bash on Windows rewrites arguments that look like Unix paths. The paths below are container paths, so switch that
# off, as in backup.sh.
export MSYS_NO_PATHCONV=1

# The shared storage of the cluster has room for 500 MB; 300 MB of it may be our data (issue #130)
MAX_MB=300
folders="img upload download modules/ps_imageslider/images"
archive=deploy/snapshot/shop-data.tar.gz
# The address of the temporary shop. The shop on the cluster replaces it at its start (set-domain.php).
export SHOP_HOST=snapshot.test
# Names of their own, so the images of the local shop stay as they are
export SHOP_IMAGE=ciocia-shop:snapshot IMPORTER_IMAGE=ciocia-importer:snapshot

if [ ! -f deploy/snapshot/compose.yaml ]; then
  echo "Run this from the repository root" >&2
  exit 2
fi

compose() {
  docker compose -p ciocia-snapshot --env-file deploy/.env.example \
    -f deploy/compose.yaml -f deploy/snapshot/compose.yaml "$@"
}

# sql DATABASE: runs the SQL from standard input as root of the temporary database server. Fails if the SQL fails: the
# result is kept first, because a pipe returns only the status of its last command and would hide an error of mysql.
sql() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  result=$(compose exec -T db sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -N -B -uroot --default-character-set=utf8mb4 "$1"' sh "$1") || return 1
  printf '%s\n' "$result" | tr -d '\r'
}

# generated DATABASE QUERY: QUERY makes SQL statements, one per table or column, from information_schema; runs them all
generated() {
  statements=$(echo "$2" | sql "$1") || return 1
  printf '%s\n' "$statements" | sql "$1"
}

# The number of rows in every table of the database $1
row_counts() {
  generated "$1" "SELECT CONCAT('SELECT \"', table_name, '\", COUNT(*) FROM \`', table_name, '\`;')
    FROM information_schema.tables WHERE table_schema = DATABASE() ORDER BY table_name;"
}

stop() {
  echo "$1" >&2
  exit 1
}

started=$(date +%s)
work=$(mktemp -d)
cleanup() {
  rm -rf "$work"
  compose --profile init down -v --remove-orphans > /dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 1' INT TERM

echo "1/6 Installing a clean shop on MySQL 5.7..."
# A build that was killed may have left its shop behind, and an old database would end up in the snapshot
compose --profile init down -v --remove-orphans > /dev/null
compose up -d --build shop

echo "2/6 Importing the products of cluster-products.json..."
compose --profile init run --rm --build init --products cluster-products.json
# From here on nothing may write to the database: even the healthcheck of the shop is a visit
compose stop shop

echo "3/6 Removing customers, orders, logs, keys and passwords..."
sql prestashop < deploy/snapshot/clean.sql
# Every column that points to a customer or a visit, or holds a secret, has to be empty in every table. 0 means
# "nobody" (specific_price, cart_rule), and '!' is the password that clean.sql sets.
left=$(generated prestashop "SELECT CONCAT('SELECT \"', table_name, '.', column_name, '\", COUNT(*) FROM \`', table_name,
    '\` WHERE \`', column_name, '\` NOT IN (\"\", \"0\", \"!\") HAVING COUNT(*) > 0;')
  FROM information_schema.columns WHERE table_schema = DATABASE() AND column_name IN ('id_customer', 'id_guest',
    'id_cart', 'id_order', 'ip_address', 'http_referer', 'passwd', 'secure_key', 'token', 'reset_password_token',
    'client_secret');")
[ -z "$left" ] || stop "These columns still have data, add their tables to deploy/snapshot/clean.sql:
$left"
# Modules also keep secrets as settings. 12 or more letters and digits in one piece are most likely a random text.
left=$(echo "SELECT name FROM ps_configuration
  WHERE value REGEXP '^[A-Za-z0-9]{12,}\$' AND value REGEXP '[0-9]';" | sql prestashop)
[ -z "$left" ] || stop "These settings look like secrets, add them to deploy/snapshot/clean.sql:
$left"

echo "4/6 Dumping the database..."
# No DROP TABLE in the dump: loaded by mistake into a shop that has data, it stops at the first table instead of
# deleting them. No tablespaces and no GTID: they need rights that our database user on the cluster does not have.
# shellcheck disable=SC2016 # the variables are expanded in the container
compose exec -T db sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqldump --single-transaction --skip-add-drop-table \
  --no-tablespaces --set-gtid-purged=OFF --default-character-set=utf8mb4 -uroot prestashop' > "$work/db.sql"
tail -n 1 "$work/db.sql" | grep -q 'Dump completed' || stop "The database dump is incomplete, see the error above."
# The address may be only where set-domain.php replaces it
with_domain=$(grep -F "$SHOP_HOST" "$work/db.sql" | cut -d '`' -f 2 | sort -u | tr '\n' ' ')
[ "$with_domain" = "ps_configuration ps_shop_url " ] || stop "Tables with the address $SHOP_HOST: $with_domain"

echo "5/6 Loading the dump as a user with rights only to its own database, as on the cluster..."
echo "CREATE DATABASE snapshot_check; CREATE USER snapshot_check IDENTIFIED BY 'snapshot_check';
  GRANT ALL ON snapshot_check.* TO snapshot_check;" | sql mysql
compose exec -T -e MYSQL_PWD=snapshot_check db mysql -usnapshot_check --default-character-set=utf8mb4 snapshot_check \
  < "$work/db.sql"
row_counts prestashop > "$work/before.txt"
row_counts snapshot_check > "$work/after.txt"
if [ ! -s "$work/before.txt" ] || ! cmp -s "$work/before.txt" "$work/after.txt"; then
  diff "$work/before.txt" "$work/after.txt" | head -20 >&2
  stop "The loaded database differs from the original."
fi

echo "6/6 Packing the database and the images..."
products=$(echo "SELECT COUNT(*) FROM ps_product WHERE active = 1;" | sql prestashop)
version=$(echo "SELECT value FROM ps_configuration WHERE name = 'PS_VERSION_DB';" | sql prestashop)
commit=$(git describe --always --dirty --exclude '*')
printf 'date=%s\ncommit=%s\nprestashop=%s\nproducts=%s\n' \
  "$(date '+%Y-%m-%d %H:%M:%S')" "$commit" "$version" "$products" > "$work/manifest.txt"
# A new container with the files of the stopped shop. The dump comes in through standard input and the archive goes out
# through standard output, so no folder of this computer has to be mounted.
# shellcheck disable=SC2016,SC2086 # $1 and $@ are expanded in the container; $folders is a list
compose run --rm --no-deps -T --entrypoint sh shop -c '
  mkdir /tmp/snapshot && cat > /tmp/snapshot/db.sql && printf "%s\n" "$1" > /tmp/snapshot/manifest.txt && shift &&
  tar -cz -C /tmp/snapshot manifest.txt db.sql -C /var/www/html "$@"' \
  sh "$(cat "$work/manifest.txt")" $folders < "$work/db.sql" > "$work/shop-data.tar.gz"

# The size on the shared storage, in blocks of 4 KB as on most file systems: the many small thumbnails take more there
# than their length. Listed by the tar of the container: the one of macOS prints other columns.
size=$(compose run --rm --no-deps -T --entrypoint tar shop -tvzf - < "$work/shop-data.tar.gz" |
  awk '$NF != "db.sql" { kb += 4 * int(($3 + 4095) / 4096) } END { printf "%d", kb / 1000 }')
[ "$size" -gt 0 ] || stop "Could not measure the files in the archive, see the error above."
[ "$size" -le "$MAX_MB" ] || stop "The files take $size MB, the limit is $MAX_MB MB."
mv "$work/shop-data.tar.gz" "$archive"

echo "Snapshot written in $(($(date +%s) - started)) s: $archive"
echo "  $products products, PrestaShop $version, commit $commit"
echo "  archive $(($(wc -c < "$archive") / 1000000)) MB, files on the shared storage $size MB (limit $MAX_MB MB)"
echo "  sha256 $(sha256sum "$archive" | cut -d ' ' -f 1)"
