# Shop image: PrestaShop 8.2.8 on PHP 8.1 with Apache. Two targets (ADR 0016):
#   local    Stage 1 start and CI: installs PrestaShop by itself on the first start (compose.yaml)
#   cluster  Docker Swarm: the finished shop files, without the installer and build tools
# `local` is the last stage, so a build without --target still makes the Stage 1 image.

# ---- base: the official image with our PHP and Apache settings, shared by both targets ----
FROM prestashop/prestashop:8.2.8-8.1-apache AS base

# PHP settings for PrestaShop
COPY config/php.ini /usr/local/etc/php/conf.d/zz-shop.ini

# Behind the HTTPS proxy: treat X-Forwarded-Proto: https as a secure request
COPY config/apache-https-proxy.conf /etc/apache2/conf-available/https-proxy.conf
# Access log without the Basic auth user, which for the Webservice API is the key
COPY config/apache-access-log.conf /etc/apache2/conf-available/access-log.conf
RUN a2enconf https-proxy access-log

# ---- shop-files: prepares what `cluster` copies. This stage itself is never published ----
FROM base AS shop-files

# The official image keeps PrestaShop in /tmp/data-ps/prestashop. Remove the installer, and PHP's headers and
# tools for compiling extensions. `rm -r` without -f: if a new version moves the installer, the build fails here.
RUN rm -r /tmp/data-ps/prestashop/install \
    && rm -rf /usr/local/include /usr/local/lib/php/build /usr/local/lib/php/test /usr/local/lib/php/doc \
        /usr/local/bin/phpize /usr/local/bin/php-config /usr/local/bin/phpdbg \
        /usr/local/bin/pear* /usr/local/bin/pecl /usr/local/bin/docker-php-ext-* /usr/local/bin/docker-php-source

# PrestaShop's Polish translations. The release contains only English: in `local` the installer downloads this same
# file on the first start. Here it happens once, so every container has the same texts and needs no internet.
# PS_VERSION comes from the official image. The build fails if the file holds no Polish shop texts.
RUN curl -fsSL --retry 3 -o /tmp/pl-PL.zip \
        "https://i18n.prestashop-project.org/translations/${PS_VERSION}/pl-PL/pl-PL.zip" \
    && unzip -q -o /tmp/pl-PL.zip -d /tmp/data-ps/prestashop/translations \
    && rm /tmp/pl-PL.zip \
    && test -n "$(find /tmp/data-ps/prestashop/translations -name 'Shop*.pl-PL.xlf')"

# Our theme and modules straight in their place: on the cluster the code is in the image, not in a volume
COPY --chown=www-data:www-data themes/ /tmp/data-ps/prestashop/themes/
COPY --chown=www-data:www-data modules/ /tmp/data-ps/prestashop/modules/

# ---- cluster: a clean Debian with Apache, PHP and the shop. Build it with --target cluster ----
# The same Debian release as the official image, because PHP copied from there needs the same libraries.
FROM debian:bookworm-slim AS cluster

# The same values as in the official PHP image: COPY --from copies files, not variables
ENV APACHE_CONFDIR=/etc/apache2 \
    APACHE_ENVVARS=/etc/apache2/envvars \
    PHP_INI_DIR=/usr/local/etc/php

# Apache, curl for the healthcheck, and the libraries PHP and its extensions are linked with.
# Then drop Debian's Apache configuration and start page (ours are copied below), and send the logs to
# the container's output, as the official image does.
# Versions are not pinned: Debian keeps only the newest one, so a pinned build would soon stop working.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        apache2 \
        ca-certificates \
        curl \
        libargon2-1 \
        libcurl4 \
        libfreetype6 \
        libicu72 \
        libjpeg62-turbo \
        libonig5 \
        libpng16-16 \
        libreadline8 \
        libsodium23 \
        libsqlite3-0 \
        libssl3 \
        libwebp7 \
        libxml2 \
        libzip4 \
        zlib1g \
    && rm -rf /var/lib/apt/lists/* /etc/apache2 /var/www/html/* \
    && chown www-data:www-data /var/www/html \
    && ln -sfT /dev/stderr /var/log/apache2/error.log \
    && ln -sfT /dev/stdout /var/log/apache2/access.log \
    && ln -sfT /dev/stdout /var/log/apache2/other_vhosts_access.log

# PHP with its extensions, PHP's Apache module, and the Apache configuration
COPY --from=shop-files /usr/local/ /usr/local/
COPY --from=shop-files /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so
COPY --from=shop-files /etc/apache2/ /etc/apache2/
# At most 20 workers, to leave connections of the shared database server to the other teams
COPY config/apache-workers.conf /etc/apache2/conf-enabled/apache-workers.conf

# Stop the build, not the cluster, if PHP misses a library or Apache does not accept its configuration
RUN ldd /usr/local/bin/php /usr/lib/apache2/modules/libphp.so /usr/local/lib/php/extensions/*/*.so > /tmp/ldd.txt \
    && ! grep "not found" /tmp/ldd.txt \
    && rm /tmp/ldd.txt \
    && apache2ctl configtest

# The whole shop, one copy
COPY --from=shop-files --chown=www-data:www-data /tmp/data-ps/prestashop/ /var/www/html/

# Shop settings and the PHP scripts applying them, outside the web root (the same files as in `local`)
COPY --chown=www-data:www-data config/shop-settings.php /opt/ciocia/config/shop-settings.php
COPY --chown=www-data:www-data scripts/setup/ /opt/ciocia/scripts/setup/

# The start of the container: creates parameters.php and the other files the installer makes in `local`, and applies the
# settings stored in the database
COPY --chmod=755 scripts/cluster/ /opt/ciocia/scripts/cluster/

WORKDIR /var/www/html
EXPOSE 80
# Apache finishes the requests it is serving before it stops
STOPSIGNAL SIGWINCH
ENTRYPOINT ["/opt/ciocia/scripts/cluster/entrypoint.sh"]
CMD ["apache2-foreground"]

# ---- local: Stage 1 start and CI, with the automatic installer. Keep it last (see the top) ----
FROM base AS local

# Our theme and modules are kept in /opt/ciocia and copied into the shop files by sync-code.sh
# (before install and on every start), because /var/www/html lives in a volume.
COPY --chown=www-data:www-data themes/ /opt/ciocia/themes/
COPY --chown=www-data:www-data modules/ /opt/ciocia/modules/
COPY --chmod=755 scripts/sync-code.sh /tmp/pre-install-scripts/10-sync-code.sh
COPY --chmod=755 scripts/sync-code.sh /tmp/init-scripts/10-sync-code.sh
# Also on every start, after it: the shop's address from the variables (scripts/setup/set-domain.php)
COPY --chmod=755 scripts/init/ /tmp/init-scripts/

# Shop settings (store details, currency, carriers, payments, e-mail) and the PHP scripts applying them
# (content pages, footer links, configuration). Kept in /opt/ciocia, outside the web root, so the scripts
# can be run again by hand on a running shop.
COPY --chown=www-data:www-data config/shop-settings.php /opt/ciocia/config/shop-settings.php
COPY --chown=www-data:www-data scripts/setup/ /opt/ciocia/scripts/setup/

# Run once after the automatic install, in name order: 10 enables our child theme,
# 20 puts our content into the database (scripts/setup/shop-content.php),
# 30 configures the shop (scripts/setup/configure-shop.php),
# 40 turns on the Webservice API with the importer's key (scripts/setup/webservice.php)
COPY --chmod=755 scripts/post-install/ /tmp/post-install-scripts/
