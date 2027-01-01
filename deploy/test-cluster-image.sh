#!/bin/sh
# Tests the cluster image (shop/Dockerfile, target `cluster`), issue #126, ADR 0016. First its content: size, no
# installer, no tests, no .env. Then a start against the database of the running local shop: does it start with empty
# volumes and a filled database, without changing the data?
# CI runs it on the published image (job `verify` in publish.yml).
#
# Usage, from the repo root, with the local shop running:
#   docker build --platform linux/amd64 --target cluster -t ciocia-shop:cluster shop
#   sh deploy/test-cluster-image.sh [image]
#
# The local shop is stopped during the test, so nothing else writes to the database, and started again at the end.
# The only thing written to the database is the marker of `init`, removed at the end. About 3 minutes.
set -eu

# Git Bash on Windows rewrites arguments that look like Unix paths. The paths below are container paths, so switch that
# off, as in backup.sh.
export MSYS_NO_PATHCONV=1

image="${1:-ciocia-shop:cluster}"
container=ciocia-cluster-test
admin="admin-cluster-test"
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

# Runs a client program in the database container, with the user and database from its own environment
sql() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  compose exec -T db sh -c 'mariadb -N -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" "$MARIADB_DATABASE" -e "$1"' sh "$1"
}

dump() {
  # shellcheck disable=SC2016 # the variables are expanded in the container
  compose exec -T db sh -c 'mariadb-dump --skip-comments --no-tablespaces -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" "$MARIADB_DATABASE"'
}

check() {
  if [ "$2" = "$3" ]; then
    echo "OK    $1: $2"
  else
    echo "FAIL  $1: got '$2', expected '$3'"
    failed=1
  fi
}

remove_marker() {
  sql "DELETE FROM ps_configuration WHERE name = 'CIOCIA_INIT_DONE'"
}

cleanup() {
  echo "Cleaning up and starting the local shop again..."
  docker rm -f -v "$container" > /dev/null 2>&1 || true
  remove_marker || true
  rm -rf "$secrets"
  compose start shop > /dev/null 2>&1 || true
  # The proxy looks up the shop's address only at its start
  compose restart proxy > /dev/null 2>&1 || true
}

# As on the cluster: secrets as files, and the four volumes empty (nocopy: not filled from the image)
start_container() {
  docker rm -f -v "$container" > /dev/null 2>&1 || true
  set --
  for dir in img upload download modules/ps_imageslider/images; do
    set -- "$@" --mount "type=volume,target=/var/www/html/$dir,volume-nocopy=true"
  done
  docker run -d --name "$container" --network "$network" -v "$docker_secrets:/run/secrets:ro" "$@" \
    -e DB_SERVER=db -e DB_NAME="$db_name" -e DB_USER="$db_user" -e PS_FOLDER_ADMIN="$admin" "$image" > /dev/null
}

# A request as the proxy sends it. Prints the status, leaves the page in /tmp/page inside the container.
request() {
  docker exec "$container" curl -s -o /tmp/page -w '%{http_code}' --max-time 180 \
    -H "Host: $domain" -H 'X-Forwarded-Proto: https' "http://localhost$1" || true
}

if [ -z "$(compose ps -q --status running shop)" ]; then
  echo "The local shop is not running. Start it: docker compose -f deploy/compose.yaml up -d --wait" >&2
  rm -rf "$secrets"
  exit 1
fi

network=$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' "$(compose ps -q db)")
db_name=$(compose exec -T db printenv MARIADB_DATABASE)
db_user=$(compose exec -T db printenv MARIADB_USER)
domain=$(sql 'SELECT domain_ssl FROM ps_shop_url WHERE main = 1 LIMIT 1')
shop=$(compose ps -q shop)

# Before the password is written, so that it is removed even if a command below fails
trap cleanup EXIT
trap 'exit 1' INT TERM

compose exec -T db printenv MARIADB_PASSWORD > "$secrets/db_password"
docker run --rm "$image" php /opt/ciocia/scripts/cluster/generate-keys.php > "$secrets/shop_keys"

echo "0. What is in the image"
check "Platform" "$(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$image")" linux/amd64
size=$(docker history --human=false --format '{{.Size}}' "$image" | awk '{ sum += $1 } END { printf "%d", sum / 1000000 }')
check "Unpacked layers at most 1200 MB ($size MB)" "$([ "$size" -le 1200 ] && echo yes || echo no)" yes
# Every layer, not only the finished file system: a file deleted in a later layer would still be in the image
mkdir "$secrets/layers"
docker save "$image" | tar -C "$secrets/layers" -xf -
find "$secrets/layers" -type f | while read -r layer; do
  tar -tf "$layer" 2> /dev/null || true # the other files in there are JSON, not layers
done > "$secrets/files.txt"
rm -rf "$secrets/layers"
check "Layers contain the shop" "$(grep -c '^var/www/html/index.php$' "$secrets/files.txt")" 1
unwanted=$(grep -E '^var/www/html/install/|^(var/www/html|opt)/.*/tests/|(^|/)\.env$' "$secrets/files.txt" |
  grep -v '/node_modules/' | head -5 || true)
check "Installer, tests or .env in any layer" "${unwanted:-none}" none

compose stop shop > /dev/null 2>&1

echo "1. Without the marker of init the shop must not start (takes a minute)"
remove_marker
start_container
code=$(docker wait "$container")
check "Exit code without the marker" "$code" 1
# The container also ends with 1 when a setting is missing, so check that it was the marker
check "Reason in the log" \
  "$(docker logs "$container" 2>&1 | grep -q 'Gave up.*CIOCIA_INIT_DONE' && echo marker || echo other)" marker

echo "2. Start with empty volumes and a filled database"
sql "INSERT INTO ps_configuration (name, value, date_add, date_upd) VALUES ('CIOCIA_INIT_DONE', '1', NOW(), NOW())"
dump > "$secrets/before.sql"
start_container
tries=0
until docker logs "$container" 2>&1 | grep -q 'Starting Apache'; do
  tries=$((tries + 1))
  if [ "$(docker inspect -f '{{.State.Running}}' "$container")" != true ] || [ "$tries" -gt 90 ]; then
    echo "FAIL  The container did not start:"
    docker logs "$container" 2>&1 | tail -30
    exit 1
  fi
  sleep 2
done
docker logs "$container" 2>&1 | grep -E '^\[(entrypoint|setup)\]' || true

# Before any page is opened: a visit writes statistics to the database, as in any shop
dump > "$secrets/after.sql"
if cmp -s "$secrets/before.sql" "$secrets/after.sql"; then
  echo "OK    The database is unchanged after the start"
else
  echo "FAIL  The start changed the database:"
  diff "$secrets/before.sql" "$secrets/after.sql" | cut -c1-300 | head -20
  failed=1
fi

echo "3. The shop works once its volumes have PrestaShop's default files"
# On the cluster `init` puts them there, from the same image (ADR 0015). Without the folder img/c/ the menu module
# crashes, and every page with the menu answers 500. The container's own copy is hidden under the empty volumes.
docker run --rm "$image" tar -C /var/www/html -cf - img upload download modules/ps_imageslider/images |
  docker exec -i "$container" tar -C /var/www/html -xpf -
missing=""
for module in $(sql 'SELECT name FROM ps_module WHERE active = 1'); do
  docker exec "$container" test -d "/var/www/html/modules/$module" || missing="$missing $module"
done
check "Active modules missing in the image" "${missing:-none}" none
home=$(request /)
check "Home page" "$home" 200
if [ "$home" != 200 ]; then
  echo "      Last lines of the container log:"
  docker logs --tail 15 "$container" 2>&1 | cut -c1-1500
fi
check "Language of the home page" "$(docker exec "$container" grep -o -m1 'lang="pl[^"]*"' /tmp/page | head -1)" 'lang="pl-PL"'
check "API without a key (needs .htaccess)" "$(request /api/)" 401
check "Back office under its own name" "$(request "/$admin/" | sed 's/^30[12]$/200/')" 200
# The same domain and translations as in the local shop, so the templates have to be the same too
docker cp "$shop:/var/www/html/mails/pl/account.html" "$docker_secrets/mail-local.html" > /dev/null
docker cp "$container:/var/www/html/mails/pl/account.html" "$docker_secrets/mail-cluster.html" > /dev/null
check "Polish e-mail template, compared with the local shop" \
  "$(cmp -s "$secrets/mail-local.html" "$secrets/mail-cluster.html" && echo same || echo different)" same

# 40 connections that start a request and never finish it keep 40 workers busy, if there are that many. Apache adds
# workers gradually, so wait a little. The workers are the children of process 1.
# shellcheck disable=SC2016 # the variables are expanded in the container
workers=$(docker exec "$container" bash -c '
  for _ in $(seq 40); do
    exec {connection}<> /dev/tcp/127.0.0.1/80 && printf "GET / HTTP/1.1\r\n" >&"$connection"
  done
  sleep 10
  grep -lE "^PPid:[[:space:]]+1$" /proc/[0-9]*/status | wc -l')
check "Apache workers under 40 connections (limit 20)" "$workers" 20

echo "4. Stop: Apache gets the signal and ends by itself (137 means it was killed)"
docker stop -t 30 "$container" > /dev/null
check "Exit code after docker stop" "$(docker inspect -f '{{.State.ExitCode}}' "$container")" 0

if [ "$failed" -ne 0 ]; then
  echo "Some checks failed"
  exit 1
fi
echo "All checks passed"
