#!/bin/sh
# Tests the first start of the cluster shop (issue #130, ADR 0018): `init` fills an empty MySQL 5.7 and empty volumes from
# the snapshot, and the shop starts on them. Then the cases in which init must change nothing, or only one volume.
# CI runs it on the published image (job `verify` in publish.yml).
#
# Usage, from the repo root:
#   docker build --platform linux/amd64 --target cluster -t ciocia-shop:cluster shop
#   sh deploy/test-init.sh [image] [archive]
# Without an archive init downloads the published one from the GitHub Release. Give one to try it before it is published,
# such as deploy/snapshot/shop-data.tar.gz; its sha256 has to be in SNAPSHOTS in init-data.php.
#
# The local shop is not used and not touched. Everything the test creates is called ciocia-init-test* and removed at the
# end. About 2 minutes, without the download.
set -eu

# Git Bash on Windows rewrites arguments that look like Unix paths. The paths below are container paths, so switch that
# off, as in backup.sh.
export MSYS_NO_PATHCONV=1

image="${1:-ciocia-shop:cluster}"
archive="${2:-}"
test=ciocia-init-test
domain=cluster.test:9443
volumes="img upload download modules/ps_imageslider/images"
secrets=$(mktemp -d)
failed=0

# host_path PATH: for `docker run -v`, which on Windows does not know the paths of Git Bash
host_path() {
  if command -v cygpath > /dev/null; then cygpath -am "$1"; else realpath "$1"; fi
}

check() {
  if [ "$2" = "$3" ]; then
    echo "OK    $1: $2"
  else
    echo "FAIL  $1: got '$2', expected '$3'"
    failed=1
  fi
}

remove_all() {
  docker rm -f -v "$test-shop" "$test-init" "$test-init-2" "$test-db" > /dev/null 2>&1 || true
  for dir in $volumes; do
    docker volume rm "$(volume "$dir")" > /dev/null 2>&1 || true
  done
  docker network rm "$test" > /dev/null 2>&1 || true
}

cleanup() {
  remove_all
  rm -rf "$secrets"
}

# The volume for a folder: modules/ps_imageslider/images -> ciocia-init-test_modules_ps_imageslider_images
volume() {
  echo "${test}_$1" | tr / _
}

random() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F
}

# Runs the SQL in the test database, as the user of the shop
query() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  echo "$1" | docker exec -i "$test-db" sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" mysql -N -B -u"$MYSQL_USER" "$MYSQL_DATABASE"'
}

# start NAME COMMAND [docker options]: a container of the image as on the cluster, with the secrets as files and the four
# volumes, which Docker does not fill from the image (nocopy)
start() {
  name=$1
  command=$2
  shift 2
  docker rm -f -v "$name" > /dev/null 2>&1 || true
  for dir in $volumes; do
    set -- "$@" --mount "type=volume,source=$(volume "$dir"),target=/var/www/html/$dir,volume-nocopy=true"
  done
  # shellcheck disable=SC2086 # the command is a list of words
  docker run -d --name "$name" --network "$test" -v "$(host_path "$secrets"):/run/secrets:ro" "$@" \
    -e DB_SERVER="$test-db" -e DB_NAME=shop -e DB_USER=shop -e PS_FOLDER_ADMIN=admin-test -e PS_DOMAIN="$domain" \
    -e ADMIN_MAIL=admin@cluster.test "$image" $command > /dev/null
}

# start_init NAME [docker options]
start_init() {
  name=$1
  shift
  if [ -n "$archive" ]; then
    set -- -v "$(host_path "$archive"):/snapshot.tar.gz:ro" -e SNAPSHOT_URL=file:///snapshot.tar.gz "$@"
  fi
  start "$name" "php /opt/ciocia/scripts/cluster/init-data.php" "$@"
}

# The exit code of init, once it has ended, and its log if the code is not the expected one
expect_exit() {
  code=$(docker wait "$2")
  check "$1" "$code" "$3"
  if [ "$code" != "$3" ]; then
    docker logs "$2" 2>&1 | tail -20
  fi
}

has_log() {
  if docker logs "$1" 2>&1 | grep -q "$2"; then echo yes; else echo no; fi
}

# The status of a page, asked for as the proxy does
request() {
  docker exec "$test-shop" curl -s -o /dev/null -w '%{http_code}' --max-time 180 -H "Host: $domain" \
    -H 'X-Forwarded-Proto: https' "http://localhost$1" || true
}

# A command in a container with the four volumes, for example to look at their files
in_volumes() {
  set -- "$image" sh -c "cd /var/www/html && $1"
  for dir in $volumes; do
    set -- --mount "type=volume,source=$(volume "$dir"),target=/var/www/html/$dir,volume-nocopy=true" "$@"
  done
  docker run --rm "$@"
}

tables() {
  query 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE();'
}

trap cleanup EXIT
trap 'exit 1' INT TERM
# Left by a test that was killed
remove_all

for secret in db_password ps_webservice_key admin_password; do
  random > "$secrets/$secret"
done
docker run --rm "$image" php /opt/ciocia/scripts/cluster/generate-keys.php > "$secrets/shop_keys"

echo "Starting an empty MySQL 5.7..."
docker network create "$test" > /dev/null
# The image gives MYSQL_USER rights only to MYSQL_DATABASE, as our user has on the cluster
docker run -d --name "$test-db" --network "$test" -e MYSQL_DATABASE=shop -e MYSQL_USER=shop \
  -e MYSQL_PASSWORD="$(cat "$secrets/db_password")" -e MYSQL_RANDOM_ROOT_PASSWORD=1 --platform linux/amd64 \
  mysql:5.7.41 > /dev/null
tries=0
# Over TCP: while MySQL prepares its data directory, it listens only on a socket
until docker exec "$test-db" mysqladmin ping -h 127.0.0.1 --silent > /dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -gt 60 ]; then
    echo "MySQL did not start" >&2
    exit 1
  fi
  sleep 1
done

echo "1. A file that is not the published archive"
start_init "$test-init" -e SNAPSHOT_URL=file:///etc/hostname
expect_exit "Exit code" "$test-init" 1
check "Reason in the log" "$(has_log "$test-init" 'This is not the archive')" yes
check "Tables in the database" "$(tables)" 0

echo "2. First start: the shop and two copies of init at once, as Swarm starts them, in no order"
started=$(date +%s)
start "$test-shop" apache2-foreground --restart on-failure
start_init "$test-init"
start_init "$test-init-2"
expect_exit "Exit code of the first init" "$test-init" 0
expect_exit "Exit code of the second init" "$test-init-2" 0
loaded=$({ docker logs "$test-init"; docker logs "$test-init-2"; } 2>&1 | grep -c 'Database loaded' || true)
check "How many of them loaded the database" "$loaded" 1
tries=0
until [ "$(has_log "$test-shop" 'Starting Apache')" = yes ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 90 ]; then
    echo "FAIL  The shop did not start:"
    docker logs "$test-shop" 2>&1 | tail -30
    exit 1
  fi
  sleep 2
done
check "Home page" "$(request /)" 200
echo "      From nothing to a working shop in $(($(date +%s) - started)) s"
products=$(query 'SELECT COUNT(*) FROM ps_product WHERE active = 1;')
check "At least 1000 products ($products)" "$([ "$products" -ge 1000 ] && echo yes || echo no)" yes
# The first product with an image, in every size: 123 is the file img/p/1/2/3/123.jpg
id_image=$(query 'SELECT MIN(id_image) FROM ps_image;')
file="img/p/$(echo "$id_image" | sed 's/./&\//g')$id_image"
check "Sizes of a product image" "$(in_volumes "ls $file.jpg $file-*.jpg | wc -l")" 6
check "A file in /upload/" "$(request /upload/index.php)" 403
check "A file in /download/" "$(request /download/index.php)" 403
check "Lengths of the newsletter secrets of this shop" "$(query "SELECT GROUP_CONCAT(LENGTH(value) ORDER BY name)
  FROM ps_configuration WHERE name IN ('NW_SALT', 'PS_NEWSLETTER_RAND');")" 16,32
docker stop "$test-shop" > /dev/null

echo "3. Another deployment, after an order and an uploaded file"
query "SET sql_mode = ''; INSERT INTO ps_orders (reference) VALUES ('INITTEST');"
in_volumes 'echo customer > upload/customer.txt'
count_files='find img upload download modules/ps_imageslider/images -type f | wc -l'
files=$(in_volumes "$count_files")
start_init "$test-init"
expect_exit "Exit code" "$test-init" 0
check "Nothing to do" "$(has_log "$test-init" 'nothing to do')" yes
check "Products" "$(query 'SELECT COUNT(*) FROM ps_product WHERE active = 1;')" "$products"
check "Files" "$(in_volumes "$count_files")" "$files"

echo "4. One volume was lost"
in_volumes 'find img -mindepth 1 -delete'
start_init "$test-init"
expect_exit "Exit code" "$test-init" 0
check "Files" "$(in_volumes "$count_files")" "$files"
check "The uploaded file" "$(in_volumes 'cat upload/customer.txt')" customer
check "The order" "$(query "SELECT COUNT(*) FROM ps_orders WHERE reference = 'INITTEST';")" 1
check "Database loaded again" "$(has_log "$test-init" 'Database loaded')" no

echo "5. An interrupted load: tables, but no marker"
query "DELETE FROM ps_configuration WHERE name = 'CIOCIA_INIT_DONE';"
before=$(tables)
start_init "$test-init"
expect_exit "Exit code" "$test-init" 1
check "Reason in the log" "$(has_log "$test-init" 'tables but no CIOCIA_INIT_DONE')" yes
check "Tables" "$(tables)" "$before"
check "The order" "$(query "SELECT COUNT(*) FROM ps_orders WHERE reference = 'INITTEST';")" 1

if [ "$failed" -ne 0 ]; then
  echo "Some checks failed"
  exit 1
fi
echo "All checks passed"
