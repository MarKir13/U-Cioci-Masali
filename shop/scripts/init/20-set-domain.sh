#!/bin/sh
# Runs on every start of the local shop, before Apache (image hook: /tmp/init-scripts/), after 10-sync-code.sh has
# deleted the cache. Applies the address from SHOP_HOST and HTTPS_PORT in deploy/.env, so it can be changed without a
# reinstall: see shop/scripts/setup/set-domain.php. The cluster image does this in scripts/cluster/apply-settings.php.
set -e
runuser -u www-data -- php /opt/ciocia/scripts/setup/set-domain.php

# .htaccess, robots.txt and the e-mail templates contain the domain. Make them again only when it has changed,
# because it takes a few seconds. PrestaShop writes this line into .htaccess.
if ! grep -qxF "#Domain: $PS_DOMAIN" /var/www/html/.htaccess; then
  runuser -u www-data -- php /opt/ciocia/scripts/setup/generate-files.php
fi
