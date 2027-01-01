#!/bin/sh
# Prepares the certificate and key that nginx reads (default.conf.template), on every start of the proxy:
# - on the cluster they come from the Docker secrets tls_cert and tls_key (ADR 0015) and nothing is generated;
# - otherwise it generates a self-signed certificate for SHOP_HOST. /etc/nginx/certs is a named volume, so the same
#   certificate is kept across `down` / `up`. A new one is made after `down -v`, or when SHOP_HOST changes.
#   The private key never leaves the volume.
set -eu

# The address in the browser, without the port: a name (localhost) or an IPv4 address
HOST="${SHOP_HOST:-localhost}"
CERT_DIR=/etc/nginx/certs
CERT="$CERT_DIR/shop.crt"
KEY="$CERT_DIR/shop.key"
SECRET_CERT=/run/secrets/tls_cert
SECRET_KEY=/run/secrets/tls_key

say() {
  echo "15-generate-cert.sh: $*"
}

# A certificate lists names (DNS) and addresses (IP) separately, and browsers do not accept one as the other
case "$HOST" in
  *[!A-Za-z0-9.-]*)
    say "SHOP_HOST must be a name or an IPv4 address, without https:// and without a port, now: $HOST" >&2
    exit 1
    ;;
  *[!0-9.]*) san="DNS:$HOST" check=-checkhost ;;
  *) san="IP:$HOST" check=-checkip ;;
esac

# Is the certificate in the file $1 valid for $HOST? openssl ends with 1 if it is not.
matches_host() {
  openssl x509 -in "$1" -noout "$check" "$HOST" > /dev/null
}

mkdir -p "$CERT_DIR"

if [ -e "$SECRET_CERT" ] || [ -e "$SECRET_KEY" ]; then
  if [ ! -s "$SECRET_CERT" ] || [ ! -s "$SECRET_KEY" ]; then
    say "both secrets are needed, tls_cert and tls_key; one is missing or empty" >&2
    exit 1
  fi
  # Links, not copies: the key stays in the memory of the container and is never written to a disk
  ln -sf "$SECRET_CERT" "$CERT"
  ln -sf "$SECRET_KEY" "$KEY"
  say "using the certificate from the Docker secrets"
  # Only a warning: the shop still works, the browser just says that the certificate is for another address
  matches_host "$CERT" || say "WARNING: the certificate in tls_cert is not for $HOST, make a new one" >&2
  exit 0
fi

if [ -s "$CERT" ] && [ -s "$KEY" ] && matches_host "$CERT"; then
  say "using existing certificate $CERT for $HOST"
  exit 0
fi

# localhost stays in every certificate, so the proxy can also be tested from its own machine
if [ "$HOST" != localhost ]; then
  san="$san,DNS:localhost"
fi
say "generating self-signed certificate $CERT for $HOST"
# A link left from the secrets would send the new files to /run/secrets
rm -f "$CERT" "$KEY"
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 825 \
  -keyout "$KEY" -out "$CERT" \
  -subj "/CN=$HOST" \
  -addext "subjectAltName=$san,IP:127.0.0.1" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "extendedKeyUsage=serverAuth"
chmod 600 "$KEY"
