#!/bin/sh
# Tests the cluster image (shop/Dockerfile, target `cluster`), issues #126 and #129, ADR 0015 and 0016. First its
# content: size, no installer, no tests, no .env. Then its start, with the address, secrets and settings of another
# shop: does it apply them, without adding or losing data?
# CI runs it on the published image (job `verify` in publish.yml).
#
# With --content-only it checks only the content (section 0). That needs no running shop and starts no container. CI
# runs it so on pull requests, before anything is published (job `build`).
#
# Usage, from the repo root, with the local shop running:
#   docker build --platform linux/amd64 --target cluster -t ciocia-shop:cluster shop
#   sh deploy/test-cluster-image.sh [--content-only] [image]
#
# The data is a copy of the local shop's database in a temporary container. The local shop is only read and keeps
# running. Everything the test creates is called ciocia-cluster-test* and removed at the end. About 3 minutes.
set -eu

# Git Bash on Windows rewrites arguments that look like Unix paths. The paths below are container paths, so switch that
# off, as in backup.sh.
export MSYS_NO_PATHCONV=1

content_only=no
if [ "${1:-}" = --content-only ]; then
  content_only=yes
  shift
fi
case "${1:-}" in
  -*)
    echo "Unknown option: $1. Usage: sh deploy/test-cluster-image.sh [--content-only] [image]" >&2
    exit 2
    ;;
esac
image="${1:-ciocia-shop:cluster}"
test=ciocia-cluster-test
admin="admin-cluster-test"
admin_mail=admin@cluster.test
domain=cluster.test:9443
settings=/opt/ciocia/config/shop-settings.php
# The folders that are volumes on the cluster (ADR 0015)
volumes="img upload download modules/ps_imageslider/images"
secrets=$(mktemp -d)
# The same folder for Docker, which on Windows does not know the /tmp of Git Bash. Only for `docker run -v` and
# `docker cp`: tar would take the C: of a Windows path for the name of another computer.
docker_secrets=$secrets
if command -v cygpath > /dev/null; then
  docker_secrets=$(cygpath -m "$secrets")
fi
failed=0

compose() {
  docker compose -f deploy/compose.yaml "$@"
}

# Runs the SQL from standard input in the temporary database
sql() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  docker exec -i "$test-db" sh -c 'mariadb -N -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" "$MARIADB_DATABASE"'
}

query() {
  echo "$1" | sql
}

check() {
  if [ "$2" = "$3" ]; then
    echo "OK    $1: $2"
  else
    echo "FAIL  $1: got '$2', expected '$3'"
    failed=1
  fi
}

# 32 random characters, A-F and 0-9: a password, and also a valid API key
random() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F
}

# The volume for a folder: modules/ps_imageslider/images -> ciocia-cluster-test_modules_ps_imageslider_images
volume() {
  echo "${test}_$1" | tr / _
}

cleanup() {
  docker rm -f -v "$test" "$test-2" "$test-3" "$test-db" > /dev/null 2>&1 || true
  for dir in $volumes; do
    docker volume rm "$(volume "$dir")" > /dev/null 2>&1 || true
  done
  docker network rm "$test" > /dev/null 2>&1 || true
  rm -rf "$secrets"
}

# start_container NAME [docker options]: as on the cluster, with secrets as files and the four volumes, which Docker
# does not fill from the image (nocopy)
start_container() {
  name=$1
  shift
  docker rm -f -v "$name" > /dev/null 2>&1 || true
  for dir in $volumes; do
    set -- "$@" --mount "type=volume,source=$(volume "$dir"),target=/var/www/html/$dir,volume-nocopy=true"
  done
  docker run -d --name "$name" --network "$test" -v "$docker_secrets/run:/run/secrets:ro" "$@" \
    -e DB_SERVER="$test-db" -e DB_NAME=shop -e DB_USER=shop -e PS_FOLDER_ADMIN="$admin" -e PS_DOMAIN="$domain" \
    -e ADMIN_MAIL="$admin_mail" -e MAIL_SERVER=mail.test -e MAIL_PORT=2525 "$image" > /dev/null
}

# Waits until Apache starts in the container $1. Ends the test if the container stops before that.
wait_for_apache() {
  tries=0
  until docker logs "$1" 2>&1 | grep -q 'Starting Apache'; do
    tries=$((tries + 1))
    if [ "$(docker inspect -f '{{.State.Running}}' "$1")" != true ] || [ "$tries" -gt 90 ]; then
      echo "FAIL  The container $1 did not start:"
      docker logs "$1" 2>&1 | tail -30
      exit 1
    fi
    sleep 2
  done
}

# The number of rows in every table: first SQL that makes one SELECT per table, then those SELECTs
row_counts() {
  sql <<'SQL' | sql
SELECT CONCAT('SELECT "', table_name, '", COUNT(*) FROM `', table_name, '`;')
FROM information_schema.tables WHERE table_schema = DATABASE() ORDER BY table_name;
SQL
}

# A start updates settings in place, so afterwards every table has to have as many rows as in before.txt. Called before
# any page is opened: a visit adds statistics, as in any shop.
check_row_counts() {
  row_counts > "$secrets/after.txt"
  if [ -s "$secrets/after.txt" ] && cmp -s "$secrets/before.txt" "$secrets/after.txt"; then
    echo "OK    $1: no rows added or lost in $(wc -l < "$secrets/after.txt" | tr -d ' ') tables"
  else
    echo "FAIL  $1: the number of rows changed (before <, after >):"
    diff "$secrets/before.txt" "$secrets/after.txt" | head -20
    failed=1
  fi
}

# A request as the proxy sends it, for the host $2 (default: the new address). Prints the status and where it
# redirects, and leaves the page in /tmp/page inside the container.
request() {
  docker exec "$test" curl -s -o /tmp/page -w '%{http_code} %{redirect_url}' --max-time 180 \
    -H "Host: ${2:-$domain}" -H 'X-Forwarded-Proto: https' "http://localhost$1" | sed 's/ $//' || true
}

# The status of an API request with the key from the file $1, which goes through standard input and not the command
api() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  docker exec -i "$test" sh -c 'auth="$(cat):"; curl -s -o /dev/null -w "%{http_code}" -u "$auth" \
    -H "Host: $1" -H "X-Forwarded-Proto: https" http://localhost/api/products' sh "$domain" < "$1" || true
}

# Does the back office accept the password from the file $1? yes or no
login() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  docker exec -i "$test" sh -c 'curl -s -H "Host: $1" -H "X-Forwarded-Proto: https" --data-urlencode "passwd@-" \
    --data-urlencode "email=$3" -d "submitLogin=1&ajax=1&controller=AdminLogin" \
    "http://localhost/$2/index.php?controller=AdminLogin"' sh "$domain" "$admin" "$admin_mail" < "$1" \
    > "$secrets/login.txt" || true
  if grep -q '"hasErrors":false' "$secrets/login.txt"; then echo yes; elif grep -q '"hasErrors":true' "$secrets/login.txt"; then
    echo no
  else
    echo "no answer"
  fi
}

# Section 0. Reads only the image, so it works without the local shop.
check_content() {
  echo "0. What is in the image"
  check "Platform" "$(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$image")" linux/amd64
  # Every layer, not only the finished file system: a file deleted in a later layer would still be in the image
  mkdir "$secrets/layers"
  docker save "$image" | tar -C "$secrets/layers" -xf -
  find "$secrets/layers" -type f | while read -r layer; do
    tar -tf "$layer" 2> /dev/null || true # the other files in there are JSON, not layers
  done > "$secrets/files.txt"
  # The size as `docker image ls` shows it with the containerd store, which the limit is checked with (ADR 0016): the
  # unpacked files, in blocks of 4 KB as on a disk, plus the compressed layers. Not from `docker history`: on a Mac with
  # Apple Silicon it gave 0 MB for this image, so the check passed whatever the size was.
  # In the list of GNU tar the size is column 3, after owner/group; in the list of macOS's tar it is column 5.
  unpacked=$(find "$secrets/layers" -type f | while read -r layer; do
    tar -tvf "$layer" 2> /dev/null || true
  done | awk '/^d/ { blocks++ } /^-/ { size = $2 ~ "/" ? $3 : $5; blocks += int((size + 4095) / 4096) }
    END { printf "%d", blocks * 4096 / 1000000 }')
  # `docker save` gives the layers compressed or not, depending on the image store. gzip ends with 2 after a mere
  # warning, such as one about the date of a layer (1970).
  compressed=$(find "$secrets/layers" -type f | while read -r layer; do
    if gzip -t "$layer" 2> /dev/null; then cat "$layer"; else gzip -qc < "$layer" || [ $? -eq 2 ]; fi
  done | wc -c)
  compressed=$((compressed / 1000000))
  size=$((unpacked + compressed))
  rm -rf "$secrets/layers"
  check "Size at most 1200 MB ($size MB: $unpacked unpacked, $compressed compressed)" \
    "$([ "$size" -le 1200 ] && echo yes || echo no)" yes
  check "Layers contain the shop" "$(grep -c '^var/www/html/index.php$' "$secrets/files.txt")" 1
  # The official PrestaShop image keeps the installer in /tmp/data-ps/prestashop and copies it from there
  unwanted=$(grep -E \
    '^(var/www/html|tmp/data-ps/prestashop)/install/|^(var/www/html|opt)/.*/tests/|(^|/)\.env$' "$secrets/files.txt" |
    grep -v '/node_modules/' | head -5 || true)
  check "Installer, tests or .env in any layer" "${unwanted:-none}" none
}

# Prints the result. Ends the test with an error if a check failed.
finish() {
  if [ "$failed" -ne 0 ]; then
    echo "Some checks failed"
    exit 1
  fi
  echo "All checks passed"
}

if [ "$content_only" = yes ]; then
  # Not `cleanup`: it would remove the containers of a full test that runs at the same time
  trap 'rm -rf "$secrets"' EXIT
  trap 'exit 1' INT TERM
  check_content
  finish
  exit 0
fi

if [ -z "$(compose ps -q --status running shop)" ]; then
  echo "The local shop is not running. Start it: docker compose -f deploy/compose.yaml up -d --wait" >&2
  rm -rf "$secrets"
  exit 1
fi

# Before the passwords are written, so that they are removed even if a command below fails
trap cleanup EXIT
trap 'exit 1' INT TERM

mkdir "$secrets/run"
for secret in db_password ps_webservice_key admin_password; do
  random > "$secrets/run/$secret"
done
docker run --rm "$image" php /opt/ciocia/scripts/cluster/generate-keys.php > "$secrets/run/shop_keys"

echo "Copying the database of the local shop..."
docker network create "$test" > /dev/null
docker run -d --name "$test-db" --network "$test" -e MARIADB_DATABASE=shop -e MARIADB_USER=shop \
  -e MARIADB_PASSWORD="$(cat "$secrets/run/db_password")" -e MARIADB_RANDOM_ROOT_PASSWORD=1 \
  "$(docker inspect -f '{{.Config.Image}}' "$(compose ps -q db)")" > /dev/null
tries=0
until docker exec "$test-db" healthcheck.sh --connect --innodb_initialized > /dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -gt 60 ]; then
    echo "The temporary database did not start" >&2
    exit 1
  fi
  sleep 1
done
# shellcheck disable=SC2016 # the variables are expanded in the container
compose exec -T db sh -c \
  'mariadb-dump --single-transaction --no-tablespaces -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" "$MARIADB_DATABASE"' | sql
old_domain=$(query 'SELECT domain_ssl FROM ps_shop_url WHERE main = 1 LIMIT 1;')
orders=$(query 'SELECT COUNT(*) FROM ps_orders;')

# Checked in step 1. Started already now, because it waits a minute for the marker of `init`.
start_container "$test"

check_content

echo "1. Without the marker of init the shop must not start"
code=$(docker wait "$test")
check "Exit code without the marker" "$code" 1
# The container also ends with 1 when a setting is missing, so check that it was the marker
check "Reason in the log" \
  "$(docker logs "$test" 2>&1 | grep -q 'Gave up.*CIOCIA_INIT_DONE' && echo marker || echo other)" marker

echo "2. First start, with another address and new secrets"
# What `init` does on the cluster (ADR 0015): PrestaShop's default files into the volumes, then the marker. Without
# nocopy Docker fills an empty volume with the files that the image has in that folder.
set --
for dir in $volumes; do
  set -- "$@" --mount "type=volume,source=$(volume "$dir"),target=/var/www/html/$dir"
done
docker run --rm "$@" "$image" true
query "INSERT INTO ps_configuration (name, value, date_add, date_upd) VALUES ('CIOCIA_INIT_DONE', '1', NOW(), NOW());"
row_counts > "$secrets/before.txt"
start_container "$test"
wait_for_apache "$test"
docker logs "$test" 2>&1 | grep -E '^\[entrypoint\]|Domain:|account' || true
check_row_counts "First start"

missing=""
for module in $(query 'SELECT name FROM ps_module WHERE active = 1;'); do
  docker exec "$test" test -d "/var/www/html/modules/$module" || missing="$missing $module"
done
check "Active modules missing in the image" "${missing:-none}" none
home=$(request /)
check "Home page" "$home" 200
if [ "$home" != 200 ]; then
  echo "      Last lines of the container log:"
  docker logs --tail 15 "$test" 2>&1 | cut -c1-1500
fi
check "Language of the home page" "$(docker exec "$test" grep -o -m1 'lang="pl[^"]*"' /tmp/page | head -1)" 'lang="pl-PL"'
check "Files with the old address (home page, .htaccess, robots.txt, e-mails)" "$(docker exec "$test" \
  grep -rlF "$old_domain" /tmp/page /var/www/html/.htaccess /var/www/html/robots.txt /var/www/html/mails/pl \
  /var/www/html/modules/ps_emailalerts/mails || echo none)" none
check "New address in .htaccess" "$(docker exec "$test" grep -cxF "#Domain: $domain" /var/www/html/.htaccess)" 1
check "The old address redirects to the new one" "$(request / "$old_domain")" "302 https://$domain/"
check "Mail server" "$(query "SELECT GROUP_CONCAT(value ORDER BY name SEPARATOR ':') FROM ps_configuration
  WHERE name IN ('PS_MAIL_SERVER', 'PS_MAIL_SMTP_PORT');")" mail.test:2525
check "API without a key (needs .htaccess)" "$(request /api/)" 401
check "API with the key from the secret" "$(api "$secrets/run/ps_webservice_key")" 200
check "Back office login with the password from the secret" "$(login "$secrets/run/admin_password")" yes
# The same translations as in the local shop, so a template without the address has to be the same too
docker cp "$(compose ps -q shop):/var/www/html/mails/pl/account.html" "$docker_secrets/mail-local.html" > /dev/null
docker cp "$test:/var/www/html/mails/pl/account.html" "$docker_secrets/mail-cluster.html" > /dev/null
check "Polish e-mail template, compared with the local shop" \
  "$(cmp -s "$secrets/mail-local.html" "$secrets/mail-cluster.html" && echo same || echo different)" same

echo "3. Two more containers at once, with the same values, while the first one runs"
row_counts > "$secrets/before.txt"
start_container "$test-2"
start_container "$test-3"
wait_for_apache "$test-2"
wait_for_apache "$test-3"
check_row_counts "The same values again, twice"
docker rm -f -v "$test-2" "$test-3" > /dev/null

echo "4. New secrets and a changed shop-settings.php, as after a deployment"
for secret in ps_webservice_key admin_password; do
  mv "$secrets/run/$secret" "$secrets/old_$secret"
  random > "$secrets/run/$secret"
done
docker exec "$test" sed "s/'free_shipping_from' => [0-9]*/'free_shipping_from' => 1234/" "$settings" \
  > "$secrets/settings.php"
row_counts > "$secrets/before.txt"
start_container "$test" -v "$docker_secrets/settings.php:$settings:ro"
wait_for_apache "$test"
check_row_counts "New values"
check "Home page" "$(request /)" 200
check "New free delivery threshold in the header" \
  "$(docker exec "$test" grep -o -m1 'Dostawa od [0-9]* zł gratis' /tmp/page | head -1)" "Dostawa od 1234 zł gratis"
check "Orders" "$(query 'SELECT COUNT(*) FROM ps_orders;')" "$orders"
check "API with the new key" "$(api "$secrets/run/ps_webservice_key")" 200
check "API with the old key" "$(api "$secrets/old_ps_webservice_key")" 401
check "Back office login with the new password" "$(login "$secrets/run/admin_password")" yes
check "Back office login with the old password" "$(login "$secrets/old_admin_password")" no

echo "5. Load and stop"
# 40 connections that start a request and never finish it keep 40 workers busy, if there are that many. Apache adds
# workers gradually, so wait a little. The workers are the children of process 1.
# shellcheck disable=SC2016 # the variables are expanded in the container
workers=$(docker exec "$test" bash -c '
  for _ in $(seq 40); do
    exec {connection}<> /dev/tcp/127.0.0.1/80 && printf "GET / HTTP/1.1\r\n" >&"$connection"
  done
  sleep 10
  grep -lE "^PPid:[[:space:]]+1$" /proc/[0-9]*/status | wc -l')
check "Apache workers under 40 connections (limit 20)" "$workers" 20

# Apache gets the signal and ends by itself; 137 means it was killed
docker stop -t 30 "$test" > /dev/null
check "Exit code after docker stop" "$(docker inspect -f '{{.State.ExitCode}}' "$test")" 0

finish
