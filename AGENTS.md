# AGENTS.md

Instructions for every coding agent working in this repository (Codex reads this file directly, Claude Code
through `CLAUDE.md`). Task status lives in GitHub issues and PRs, not here.

## Project

**U Cioci Masali** is a team project for the *Biznes Elektroniczny* course at Gdansk University of Technology:
a reconstruction of the online shop **[magiczne-indie.pl](https://www.magiczne-indie.pl/)** (Indian cosmetics, food,
health products and gifts) on PrestaShop 8.

- **Stage 1 (handed in as `etap1` on 2026-11-24):** run the shop in containers, fill it with data scraped from the
  source shop, test it automatically. Its mandatory requirements still apply: the shop on the cluster must meet them.
- **Stage 2 (current):** deploy the shop on the student Docker Swarm cluster (`linux/amd64`), build and publish its
  images automatically, and connect it to Google Analytics 4. See [Requirements: Stage 2](#requirements-stage-2).
- **Legal limit:** data is scraped for teaching only. The shop with this data must **never** be publicly reachable
  on the internet. The only deploy target is the student cluster, reached over VPN. Do not add public hosting, tunnels
  or other deploy targets.
- **Team:** five people, listed in [README.md](README.md). Each one is individually questioned on the whole codebase
  and must modify it live, so prefer simple solutions that all of them can explain.

## Source shop

Full findings: `docs/scraper-recon.md` (on PR #4 until it merges). The essentials:

- PrestaShop with a custom theme and custom `ndx*` modules. 2167 products, 314 categories.
- Top-level categories: Kosmetyki (8), Żywność (193), Zdrowie (80), Różności (232), plus the special categories
  Na prezent (458) and Nowości (50). "Promocje" and "Himalaya" in its menu are not categories.
- Best data source on a product page: the JSON in `data-product` on `div.js-product-details`, plus the JSON-LD
  `Product` block. Standard Classic selectors do not exist there.
- Image size to download: `product_main_2x` (1440 px). A sampled file was 311 KB, over the 300 KB limit, so images
  must be recompressed.
- `price_amount` is the discounted price; keep `price_without_reduction` too.
- Weight units are unreliable: JSON-LD always says `g`, but values mix grams and kilograms. Store the raw value and
  convert on import.
- Variants are not PrestaShop combinations. They are separate products linked by the `ndx-family` module.
- `urllib.robotparser` ignores `*` in robots.txt paths; the scraper uses Protego.

## Stack and layout

| Component | Version |
|---|---|
| PrestaShop | 8.2.8, image `prestashop/prestashop:8.2.8-8.1-apache` |
| PHP | 8.1 (Apache) |
| Database | MariaDB 10.11.18 |
| Containers | Docker Engine, Compose v2 (`compose.yaml`, `docker compose`, no `version:` key) |
| Scraper | Python 3.12, `requests`, Protego, pytest |
| E2E tests | Playwright 1.64.1, headless Chromium, pinned in `tests/package.json` (Selenium is not allowed) |
| Test mail | Mailpit or MailHog in a container |
| Linters | hadolint 2.15.1, shellcheck 0.11.0, `php -l` (`php:8.1.34-cli`), all as Docker images; ESLint 10.13.0 on Node 24, pinned in the root `package.json` (development tools only) |
| Published images | `ghcr.io/markir13/u-cioci-masali/shop` (target `cluster`, without the installer) and `.../proxy`, `linux/amd64`, built by `publish.yml`; tags `sha-<7 characters>`, `main`, `etap*` |

| Path | Contents |
|---|---|
| `shop/` | Dockerfile, PHP config, child theme `ciocia`, own modules. PrestaShop itself is not stored here |
| `scraper/` | Scraper source, unit tests and its Dockerfile (the `scraper` service, init's fallback) |
| `scraper-results/` | Scraped data in UTF-8 with source image URLs, plus up to 20 sample images |
| `deploy/` | `compose.yaml`, `.env.example`, the importer and data init (`importer/`), scripts for install, backup and restore |
| `docs/` | `AI_LOG.md`, ADRs in `adr/`, [ci-cd-plan.md](docs/ci-cd-plan.md), other documentation |
| `tests/` | Playwright E2E tests: specs in `e2e/`, page helpers in `pages/`, shared code in `support/`; own `package.json` |

The structure is a graded requirement. Do not add new top-level directories, apart from tool config such as
`.github/`.

## Commands

Run from the repository root unless noted.

| Task | Command |
|---|---|
| First setup | `cp deploy/.env.example deploy/.env` |
| Build and start the shop | `docker compose -f deploy/compose.yaml up -d --build` |
| Apply changes from `shop/` | same command as above |
| Follow install logs (done at `Starting web server`) | `docker compose -f deploy/compose.yaml logs -f shop` |
| Re-apply `shop/config/shop-settings.php` and shop content to a running shop, after a rebuild (Git Bash: prefix `MSYS_NO_PATHCONV=1`) | `docker compose -f deploy/compose.yaml exec shop sh /tmp/post-install-scripts/20-shop-content.sh`, then the same with `30-configure-shop.sh` |
| Re-apply the Webservice API key and its permissions (`PS_WEBSERVICE_KEY`) to a running shop, after `up -d` (Git Bash: prefix `MSYS_NO_PATHCONV=1`) | `docker compose -f deploy/compose.yaml exec shop sh /tmp/post-install-scripts/40-webservice.sh` |
| Stop, keeping data | `docker compose -f deploy/compose.yaml down` |
| Data init, right after `up -d`: downloads the images if missing, waits for the shop, imports (`--subset`: 54 products, as in CI) | `docker compose -f deploy/compose.yaml --profile init run --rm --build init` |
| Only the import, with the images already in `scraper-results/images/` (`--limit N` for a quick run) | `docker compose -f deploy/compose.yaml --profile init run --rm --build importer` |
| Data init with the products of the cluster (1050); deletes the shop's other products | `docker compose -f deploy/compose.yaml --profile init run --rm --build init --products cluster-products.json` |
| Write `deploy/importer/cluster-products.json` again, after a change in `products.jsonl` or `variants.json` (from `deploy/importer/`) | `python -m importer.choose_products` |
| Download the images from the source shop (init's fallback; only when a person asks, rule 7) | `docker compose -f deploy/compose.yaml --profile init run --rm --build scraper images` |
| Set only the category order in the saved results from the source shop's parent pages, without the sitemap or products (only when a person asks, rule 7; from `scraper/`) | `python -m scraper positions` |
| Scraper unit tests (from `scraper/`) | `python -m pytest` |
| Importer unit tests (from `deploy/importer/`) | `python -m pytest` |
| Scraper lint | `ruff check .` and `ruff format --check .` |
| Secret scan, as on a PR (Git Bash on Windows: prefix `MSYS_NO_PATHCONV=1`) | `docker run --rm -v "$PWD:/repo:ro" zricethezav/gitleaks:v8.30.1 git /repo --no-banner --redact --ignore-gitleaks-allow --log-opts="HEAD"` |
| Repository limits (`--all` for every branch) | `sh .github/scripts/check-repo-limits.sh` |
| Dockerfile lint (Git Bash: prefix `MSYS_NO_PATHCONV=1`) | `docker run --rm -v "$PWD:/repo:ro" -w /repo hadolint/hadolint:v2.15.1 hadolint shop/Dockerfile deploy/proxy/Dockerfile deploy/importer/Dockerfile scraper/Dockerfile` |
| Shell lint (Git Bash: `MSYS_NO_PATHCONV=1` before `xargs`) | `git ls-files -z '*.sh' \| xargs -0 docker run --rm -v "$PWD:/repo:ro" -w /repo koalaman/shellcheck:v0.11.0` |
| Compose check, must print nothing. Never drop `--quiet` or use `deploy/.env` | `docker compose -f deploy/compose.yaml --env-file deploy/.env.example config --quiet` |
| PHP syntax (Git Bash: `MSYS_NO_PATHCONV=1` before `xargs`) | `git ls-files -z 'shop/*.php' \| xargs -0 -r -n1 docker run --rm -v "$PWD:/repo:ro" -w /repo php:8.1.34-cli php -l` |
| Omnibus rule test (Git Bash: prefix `MSYS_NO_PATHCONV=1`) | `docker run --rm -v "$PWD:/repo:ro" -w /repo php:8.1.34-cli php shop/modules/ciociaomnibus/tests/OmnibusRuleTest.php` |
| Family tiles rule test (Git Bash: prefix `MSYS_NO_PATHCONV=1`) | `docker run --rm -v "$PWD:/repo:ro" -w /repo php:8.1.34-cli php shop/modules/ciociafamily/tests/FamilyTilesTest.php` |
| Rebuild `families.json` from the page cache and copy it into `shop/modules/ciociafamily/data/` (from `scraper/`, no network) | `python -m scraper families` |
| Scrape the brand pages into `scraper-results/brands.json` (from `scraper/`; resumable, uses the network, only when a person asks, rule 7) | `python -m scraper brands` |
| JavaScript lint (after `npm ci` once) | `npx eslint` |
| E2E setup, once (from `tests/`) | `npm ci` and `npx playwright install chromium` |
| E2E tests (from `tests/`; another shop: `BASE_URL=https://host:port npm test`, and `MAILPIT_URL=http://localhost:port` for its Mailpit) | `npm test` |
| E2E stability, 3 runs in a row (from `tests/`; same seed, run `npm test` 3 times for different picks) | `npm test -- --repeat-each=3` |
| E2E stability as in CI: 3 runs, each with its own seed, reports in `tests/e2e-runs/run-<n>/` (from the root, after the E2E setup) | `sh .github/scripts/e2e-runs.sh 3` |
| Open the last E2E report (from `tests/`) | `npm run report` |
| Smoke test of the running shop (address from `SHOP_HOST`, `HTTP_PORT`, `HTTPS_PORT`) | `sh .github/scripts/smoke-test.sh` |
| Catalogue metrics of the running shop, with SQL (W3, D3; `--record` adds them to the acceptance table) | `sh .github/scripts/check-catalog.sh` |
| Acceptance crawl (200+ pages, 10 products against the source data) and console errors (from `tests/`, full data; `ACCEPTANCE_PAGES=30` for a quick try) | `npm run acceptance` |
| Lighthouse on desktop, reports in `tests/acceptance-report/lighthouse/` (after the E2E setup: uses its Chromium) | `sh .github/scripts/lighthouse.sh` |
| Print the acceptance table of the checks above (rows kept in `$ACCEPTANCE_RESULTS`, default in `/tmp`) | `sh .github/scripts/acceptance-results.sh report` |
| Review the open PRs that wait for your review (Claude Code; prints review comments to paste, posts nothing) | `/review-prs`, or `/review-prs 67` for chosen PRs |
| Build the cluster image | `docker build --platform linux/amd64 --target cluster -t ciocia-shop:cluster shop` |
| Test the cluster image on a copy of the database of the running local shop, which it only reads (about 3 min) | `sh deploy/test-cluster-image.sh` |
| Build the data of the cluster, `deploy/snapshot/shop-data.tar.gz` (gitignored), in a temporary shop of its own (about 8 min). Only a person publishes it (README, "The data of the cluster") | `sh deploy/snapshot/build.sh` |
| Test `init`, which fills an empty MySQL 5.7 and empty volumes from the published snapshot, with the cluster image (about 2 min and a 200 MB download; a local archive as the second argument) | `sh deploy/test-init.sh` |
| Back up the running shop into `deploy/backups/` (gitignored, holds customer data) | `sh deploy/backup.sh` |
| Restore a backup into the running shop: replaces its database and images, asks first (`--yes` skips the question) | `sh deploy/restore.sh deploy/backups/<archive>.tar.gz` |
| Preview the notes of a stage release (needs `gh` logged in; steps in README, "Handing in a stage") | `TAG=etap1 SHA=$(git rev-parse origin/main) sh .github/scripts/release-notes.sh` |

Storefront: `https://localhost:8443` (HTTP on 8080 redirects there). Admin: `https://localhost:8443/admin-ciocia`.
Shop e-mails: `http://localhost:8025` (Mailpit).

## Hard rules

Breaking a rule marked **[K]** scores 0 for that requirement, whatever else works.

1. **[K] Never commit or push to `main`, and never force-push it.** Work on a `feature/...` branch. Everything reaches
   `main` through a PR approved by another person. An agent does not approve or merge PRs, and only commits or pushes
   when asked.
2. **[K] No secrets in git, in any commit on any branch.** Configuration goes through `deploy/.env`; only `.env.example`
   is committed. The check is `gitleaks` over the full history, and what lands on `main` cannot be rewritten. CI runs
   it on every PR (all commits of `main` plus the PR) and nightly over every branch. A secret removed in a later
   commit still fails, so remove it by rewriting the feature branch, not with a new commit.
3. **Do not read or print `deploy/.env`,** and do not handle passwords, API keys or access data for the VPN, cluster,
   shared database, registry or Google account. Course rules forbid passing them to AI tools; use example values.
4. **Log AI use in the same PR.** Add a row to `docs/AI_LOG.md` (in Polish), give the PR the `ai-assisted` label, and
   explain in its description how the result was verified. Columns: date and author, tool and model, task (issue or
   PR), what was received, what was wrong, verification. List real mistakes in "what was wrong".
5. **No product images in git or Git LFS.** The full set is one archive (zip or tar.gz, up to 1 GB) in GitHub Releases.
   The init script downloads it, or re-downloads from source URLs if it is unavailable.
6. **Child theme only.** Change the look through `shop/themes/ciocia`, never through Classic files. Read the warning in
   its `theme.yml` before adding top-level keys.
7. **Keep the source shop safe from us.** Tests and CI never touch the network; they use saved pages in
   `scraper/tests/fixtures/`. Live scraper runs happen only when a person asks, stay at 2 requests per second or fewer,
   respect robots.txt and send the project User-Agent.
8. **Strip tokens from saved pages.** Every page of the source shop embeds `static_token` and `token`, which gitleaks
   flags. Replace the values before committing a fixture.
9. **No fixed sleeps in E2E tests.** Wait on conditions. The shop address comes from a parameter or environment
   variable, because Stage 2 runs the same tests on the cluster.
10. **Ask before destructive commands.** `docker compose ... down -v` deletes the local shop and its database.
11. **Do not assume paid modules.** Every requirement can be met without them.

## How to work on a task

1. Start from a GitHub issue. Issues use `## Goal`, `## Tasks`, `## Acceptance criteria`; each issue ends in a PR.
2. Branch from an up-to-date `main`. Commit in small steps using the existing style: `feat:`, `fix:`, `docs:`, `test:`,
   `chore:`, optionally scoped, as in `feat(theme): ...`.
3. Run the result, not only the build. Before calling shop work done, check it at desktop width and at 360 px on the
   home, category, product, cart **and checkout** pages, with no errors in the browser console. Checkout has its own
   header template in Classic, so theme changes there are easy to miss.
4. Add tests where the area has them. Parsers get tests on saved HTML pages.
5. Update whatever the change makes stale: `README.md`, this file, `.env.example`.
6. For a real choice between alternatives that is hard to reverse, add an ADR in `docs/adr/`. Accepted ADRs are not
   edited; a new one supersedes them.
7. Write the PR description for a human reviewer: what changed, why, how it was verified.

Documentation is in English, except `docs/AI_LOG.md`.

## Known pitfalls

- `/var/www/html` is a named volume that is filled from the image only once. `shop/scripts/sync-code.sh` copies the
  theme and modules from `/opt/ciocia` on every start. A file in the image will not reach the running shop unless it
  goes through that path. The same script deletes `var/cache/prod` and `var/cache/dev` on every start, so new module
  template overrides need no manual cache clear.
- Shop content and settings live in the database. Set them in `shop/scripts/setup/` (ADR 0005), never only in the
  back office. Scripts in `shop/scripts/post-install/` run once, in name order, right after the automatic install,
  and never on an existing install; the image keeps starting if one fails: look for `[setup] FAILED` in the shop log.
  Scripts in `shop/scripts/init/` run on every start of the local shop. On the cluster every setup script runs on every
  start (`shop/scripts/cluster/apply-settings.php`) and a failed one stops the container; add a new one to `STEPS` there.
- All values (store details, currency, carriers, payments, e-mail) live in `shop/config/shop-settings.php`. Both
  `shop-content.php` (CMS pages, footer links, store details) and `configure-shop.php` read it, so the pages match
  the checkout. Setup scripts must stay idempotent, because the cluster runs them on every start, and must not rely on
  fixed CMS page IDs. `deploy/test-cluster-image.sh` fails if a second run adds or deletes a row in any table.
- `PS_COUNTRY` must be lowercase (`pl`): the installer loads `localization/<value>.xml`, and with `PL` it silently
  falls back to EUR/USD and no VAT rates.
- The shop's address is `SHOP_HOST` and `HTTPS_PORT` from `deploy/.env`; `compose.yaml` passes them on as `PS_DOMAIN`
  (shop) and `SHOP_DOMAIN` (importer). Never write `localhost` into code that runs on the cluster. Every start writes
  `PS_DOMAIN` to the database (`set-domain.php`). `.htaccess`, `robots.txt` and the e-mail templates contain it too, so
  `generate-files.php` has to run after it, and after `configure-shop.php`, which clears the cache. The proxy makes a new
  certificate when `SHOP_HOST` changes, but never touches one from the secrets `tls_cert` and `tls_key`. Its
  `proxy_pass` takes the address from a variable on purpose: with the name written out, nginx would look the shop up
  only once, and a recreated shop would give 502.
- The Webservice API is reachable only inside the Compose network: the proxy answers 404 for `/api/` and
  `/webservice/`. Call `http://shop/api/...` with the key as the Basic auth user and the headers
  `Host: <SHOP_HOST>:<HTTPS_PORT>` (required, any other host gets 302) and `X-Forwarded-Proto: https` (as the proxy
  sends it); never put the key in the URL (`?ws_key=`), since
  URLs reach the access log. To try it by hand, run curl in the shop container with its own `$PS_WEBSERVICE_KEY`.
  In committed files write `auth="$KEY:"` and then `curl -u "$auth"`: gitleaks (rule `curl-auth-user`) reports
  `curl -u "...:..."` written out, even when the value is only a variable name.
  The key's permissions are `PERMISSIONS` in `shop/scripts/setup/webservice.php`; add a resource there, not in the
  back office.
- The importer (`deploy/importer`, ADR 0008) owns the catalogue: change products and categories in the data, not in
  the back office. Products with variants (combinations) come from `deploy/importer/variants.json` (ADR 0009): its
  source products are joined into one product, found by the source ID of the first value, and are not imported
  on their own. A full run deletes what is not in the data. Through the API, an update (PUT) empties every field it
  leaves out, so send the complete record; a new category (POST) goes last among its siblings whatever `position`
  it is sent, yet the POST answer still shows the position sent (the webservice renders its in-memory object), while
  an update stores the position as sent, so the importer always updates a new category right after creating it,
  without comparing; a fix checked only on a shop that already has the categories misses this, so try catalogue
  changes on a clean install (`down -v`, `up -d --build`, one `init`) too; two product saves at the same time deadlock in PrestaShop's search index,
  so the importer saves products one at a time; and the HTML cleaner needs `var/cache/prod/purifier`, which
  `sync-code.sh` recreates. The importer leaves `<video>` players out of descriptions (their files 404 in our shop),
  but keeps the images that 92 descriptions load from the source shop, and one YouTube video: the acceptance crawl
  blocks those and counts them apart (`DESCRIPTION_MEDIA` in `tests/support/acceptance.js`). The top menu follows `catalog.menu_categories` in `shop/config/shop-settings.php` through
  the module `ciociamenu`, which also clears the page cache after catalogue changes: PrestaShop's own cache hooks
  fire only in the back office, not for API writes. Category `position` orders only the row of subcategories on a
  category page from 576 px: the menus and the phone views use fixed lists of names in `ps_mainmenu.tpl` and
  `custom.js` (`ciociaPhoneOrder`), as the source re-sorts its menus in the browser. Check an order change on screen,
  not in the HTML (table in README, "Loading the data into the shop").
- The cluster gets only the products in `deploy/importer/cluster-products.json`, because its storage limit is 500 MB. The
  file is written by `importer/choose_products.py`; do not edit it by hand. Its products keep all their images, since
  the acceptance crawl compares the number of images with the source.
- Brand texts (manufacturer description, short description, meta tags and FAQ) come from
  `scraper-results/brands.json`, not from the back office (ADR 0014): the importer overwrites them. The manufacturer's
  meta title holds the source page's H1, because the theme prints it as the heading. `brands.json` must not contain
  query strings of the source's links (they can carry its admin token, rule 8); `scraper/sanitize.py` removes them.
- Data init (`deploy/importer/importer/init.py`, ADR 0010) puts the images into `scraper-results/images/` (gitignored),
  which survives `down -v`, so it downloads once per machine. It trusts only the archives whose sha256 is in `FULL`
  and `SUBSET`: a rebuilt archive has a new hash even with the same images, so change the hash there when you
  publish one. The `init` service has no `depends_on` on purpose: the download runs while the shop installs, and
  init waits for the shop itself. `--subset` means categories 85 and 99 (`SUBSET.categories`), which must match
  `subset-images.tar.gz` and have the products the E2E scenario needs. With `CI` set, init never suggests the
  source shop. On Docker Desktop, unpacking the full set into the bind mount takes about 3 minutes (10 s on Linux).
- Scripts run on Linux but are edited on Windows and macOS. `.gitattributes` forces LF for `*.sh`, `*.php`, Dockerfiles
  and YAML; keep new script types covered.
- `.gitignore` excludes `*.crt`, `*.key`, `*.pem`, `*.zip` and `*.tar.gz`, so certificates and archives must be
  generated or downloaded at runtime.
- `shop/Dockerfile` has two targets (ADR 0016): `local` with the installer, for `compose.yaml` and CI, and `cluster`,
  the published `shop` image. Keep `local` the last stage. In `cluster` the code is in the image: no `sync-code.sh`, no
  post-install scripts. Its start (`shop/scripts/cluster/`) changes only settings in the database, never products,
  customers or orders. A file that the installer creates in `local` has to be added to `cluster` too, in the Dockerfile
  or in `generate-files.php`.
- The cluster container starts only when `ps_configuration` has the row `CIOCIA_INIT_DONE`. The `init` service (#130)
  (`shop/scripts/cluster/init-data.php`, ADR 0018) writes it as its very last step, with the name of the snapshot as the
  value, after the data and PrestaShop's default files in the volumes: without the folder
  `img/c/` every page with the menu answers 500.
- The data of the cluster is a snapshot built by `deploy/snapshot/build.sh` (ADR 0017) and published in a public Release, so
  nothing private may get into it. A new module that stores customers, orders or keys in its own columns needs them
  added to the check in `build.sh`. One that keeps secrets or IDs of customers as settings in `ps_configuration` needs
  them in `clean.sql`: the check finds only values that look random. A change of products, of the importer or of a
  module's tables reaches the cluster only with a new snapshot and an empty database; settings from `shop-settings.php`
  do not need one.
- `init` never deletes tables, also after an interrupted load: keep it that way. `SNAPSHOTS` in `init-data.php` only
  grows: image files are named after IDs in the database, so a lost volume has to come from the snapshot named in the
  marker. Publish a Release before merging the line that names it, or `verify` in `publish.yml` fails.
- The cluster image allows 20 Apache workers (`shop/config/apache-workers.conf`), because the shared database server has
  151 connections for all teams. Do not raise it without measuring.
- Images for the Stage 2 cluster come only from `publish.yml`, built on `amd64` runners. A local build on Apple Silicon
  is `arm64`, which will not run there, so never push a locally built image. `compose.yaml` sets no `platform:`, so
  local builds stay native and fast.
- An `etap*` tag runs the `publish.yml` of the tagged commit, and `build` fails unless that commit is on `main`. So
  a change to the release flow can only be tried with a trial tag (`etap0-test`) after its PR is merged. Only a person
  pushes tags; delete a trial tag with its release (`gh release delete <tag> --cleanup-tag`) and its GHCR versions.
- GHCR image names must be lowercase, while the repository owner is `MarKir13`.
- Without `SHOP_IMAGE` and `PROXY_IMAGE`, every Compose project builds into the same tags `ciocia-shop:local` and
  `ciocia-proxy:local`, whatever `-p` says. Set both to your own names for a second local stack.
- Fix lint findings instead of silencing them. If a rule really does not fit, silence only that line and put the reason
  above it (as `# hadolint ignore=DL3018` in `deploy/proxy/Dockerfile`); never turn a rule off for the repository.
- E2E tests take the shop address from `BASE_URL`, and its host must be the shop's domain (`PS_DOMAIN`): PrestaShop
  redirects any other host there. Tests import `test` from `tests/support/fixtures.js`, keep selectors in
  `tests/pages/` and never call `waitForTimeout`; ESLint fails on it. A failed run is repeated with the `E2E_SEED`
  shown in the report.
- The Omnibus line comes from one hook call in the child theme's `catalog/_partials/product-prices.tpl` and
  `catalog/_partials/miniatures/product.tpl`. Keep it when rewriting those templates. The price history lives in the
  module's tables: a back-office "Reset" of `ciociaomnibus` deletes it. The importer updates promotions in place
  (`set_promotion`); keep it that way, since a deleted and re-added promotion gets a new start date (ADR 0011).
- Promotion end dates (`promo_end`, #111) are not the specific price's `to`: the source's promotions end within days
  and PrestaShop would stop applying ours (D3). They live in the `ciociaomnibus` table `ciocia_promo_end`, written by
  the importer through the module's API resource `ciocia_promo_ends`. A shop installed before #111 needs
  `30-configure-shop.sh` and then `40-webservice.sh` re-run once (table, hook, key permission); until then the import
  stops at the start and the cards show no date (ADR 0013).
- A backup holds the database, `img/` and the banner slides, but not `app/config/parameters.php` or `.htaccess`
  (ADR 0012). After a restore the back office login is the one from the backup. A new kind of file that lives
  only in the `shop-data` volume and is not rebuilt from the image must be added to both `deploy/backup.sh` and
  `deploy/restore.sh`.
  
## Requirements: Stage 1

Condensed from the course brief, which remains authoritative. `[K]` means critical: missing it gives 0 for the whole
requirement. W1–W4 must pass before D1–D6 are graded. Passing needs every `[K]` and at least half the points in each
of W1–W4. Total: 40 points.

### Mandatory (20 points)

**W1. Repository and process (3)**
- [K] GitHub repository accessible to the team and the lecturer.
- [K] Nothing reaches `main` directly: every change after the initial commit is a merged PR approved by someone else.
  No force pushes.
- [K] No secrets in the repository.
- `.gitignore` excludes cache, uploads, logs, `vendor/`, `node_modules/`.
- `README.md` covers the project, PrestaShop version, step-by-step start and the team.
- `main` holds the version presented at acceptance.
- Tasks are issues with an assignee, each ending in a PR. Reviews contain real comments, not only approval.
- Directory structure as listed above.

**W2. Scraper (4)**
- [K] Code and UTF-8 results are in the repository.
- [K] Results cover categories, subcategories and products: name, description, gross price, VAT rate (if available),
  attributes such as colour, material, size, weight (if available), and images: at least one per product and at least
  two for 50 chosen products, sharp when zoomed. Thumbnails are not accepted.
- Rate limit, robots.txt respected, identifying User-Agent.
- Can be interrupted and resumed without downloading saved data again.
- Data validated against a schema, errors written to a log.
- Parser unit tests run on locally saved HTML pages.
- Images: longer side 800–1600 px, JPEG or WebP, at most 300 KB per file.

**W3. Shop (8)**
- [K] Runs in containers managed by Compose v2.
- [K] Starts from a clean clone following the README, with one start command and one data init command
  (for example `docker compose up -d` and `make init`).
- [K] HTTPS only, with a self-generated certificate. HTTP answers 301 to HTTPS.
- Shop e-mail goes to Mailpit or MailHog: the customer gets mail after registering and after ordering.
- [K] Top menu, footer, search, registration, login, product list, product page, cart, purchase and order history work
  without errors.
- [K] Customer interface in Polish, with Polish characters displayed correctly.
- CMS pages: O sklepie, Regulamin, Polityka prywatności, Dostawa, Formy płatności. Content fits the shop, with no
  installer defaults and no lorem ipsum.
- Cookie notice.
- [K] At least 1000 products (unless the source has fewer) in at least 4 categories, each with at least 2 non-empty
  subcategories.
- [K] Names, descriptions, images, prices and VAT rates match the source shop.
- Stock is 0–10 for every product, and some products are unavailable.
- At least two payment methods used in Poland, including bank transfer and cash on delivery, with no payment operator
  integration. No methods that are not used in Poland.
- Two new carriers with different fees. Free delivery above 2000 PLN gross; delivery impossible above 50 kg.

**W4. E2E tests (5)**, Playwright, headless, whole run within 5 minutes:
1. Add 10 products in varying quantities from 2 categories to the cart.
2. Search by name and add a random result to the cart.
3. Remove 3 products from the cart.
4. Register a new account.
5. Order the cart contents.
6. Choose cash on delivery.
7. Choose one of the two new carriers.
8. Confirm the order.
9. Check the order status.
10. Download the VAT invoice.

- [K] One command, documented in the README. The shop address comes from a parameter or environment variable.
- Every step asserts its effect, not only the click.
- Produces a JUnit XML or HTML report, and a screenshot on failure.
- No fixed sleeps as the main synchronisation.

### Additional (20 points, partial credit possible)

**D1. Look (5).** Variant A: layout identical or close to the source shop (the colours need not match). Variant B:
original design. Issue #5 follows variant A by recreating the source header. In both: at least one working themed
banner on the home page, correct at 360 px, Lighthouse accessibility threshold met, child theme only.

**D2. API import (4).** A script creates categories, subcategories and products (with images, prices, VAT rates, stock
and weight) through the PrestaShop Webservice API from the scraped results. Idempotent: a second run updates and does
not duplicate. API key from an environment variable, limited to the resources needed. Reports created, updated and
rejected counts.

**D3. Promotions and variants (3).** At least 20 products with a price promotion. Every promotion shows the lowest
price from the 30 days before the discount (Omnibus directive). At least 5 products with at least 2 variants, each with
its own stock.

**D4. Backup and restore (3).** Scripts in `deploy/` back up the database, product images and config, and restore from
that backup. A settings export in the repository restores shop configuration, with no customer data or secrets. Demo of
a restore onto a clean environment at acceptance.

**D5. CI (2).** A pipeline on every PR runs a linter and the scraper unit tests. No PR merged with a failed pipeline.
See [docs/ci-cd-plan.md](docs/ci-cd-plan.md).

**D6. AI log and ADRs (3).** AI log in the required format, ending with a team reflection (up to one page). At least 3
ADRs in `docs/adr/`: context, options, decision, consequences.

### Metrics checked by the lecturer

| Req | Metric | Threshold |
|---|---|---|
| W1 | Changes on `main` through approved PRs | 100% after the initial commit |
| W1 | Each person's share | Author of ≥3 and reviewer of ≥3 merged PRs |
| W1 | Secrets | 0 findings from gitleaks on the full history |
| W1 | Repository size | ≤200 MB, no file >10 MB, no full image set |
| W2 | Scraper rate | ≤2 requests per second |
| W2 | Record completeness | 0 products without name, price, description or images |
| W2, W3 | Images | ≥1 per product, ≥2 for 50 products, longer side 800–1600 px, ≤300 KB |
| W3 | Clean clone to working shop with data | ≤15 min |
| W3 | Products | ≥1000 |
| W3 | Categories | ≥4, each with ≥2 subcategories, 0 empty |
| W3 | Out-of-stock products | 5–20% with stock 0 |
| W3 | Maximum stock | ≤10 for every product and variant |
| W3 | Match with source | 10 of 10 random products (name, price, images) |
| W3 | HTTP errors | 0 4xx/5xx, except deliberate 404s, over ≥200 pages |
| W3 | JavaScript errors | 0 in the console on home, category, product, cart |
| W3 | Home page performance | Lighthouse Performance ≥60 on desktop |
| W4 | Test duration | ≤5 min |
| W4 | Stability | 3 of 3 consecutive runs pass |
| D1 | Accessibility | Lighthouse Accessibility ≥85 |
| D2 | Idempotence | 0 duplicates after a second run |
| D2 | Import time | ≤30 min for 1000 products with images |
| D4 | Restore time | ≤10 min |
| D6 | AI log | ≥2 entries per person |

### Acceptance

At least 48 hours before the meeting, the version on `main` gets the tag `etap1` and a release; only that version is
graded. The lecturer clones it and starts it following the README, and if that fails, W3 fails. The team presents for
up to 10 minutes, including a live E2E run.

Each person then defends any part of the project, including parts written by someone else, and has 15 minutes for a
live change. Saying that AI wrote something is not a defence. Team points are multiplied by a personal factor from 0
to 1. Example live changes:

- Change the free delivery threshold to 1500 PLN and show it in the cart.
- Add a new product attribute to the scraper and its validation schema.
- Add an E2E step that checks the Regulamin page.
- Repair a deliberately broken container setting, such as an environment variable or port.
- Change the home page banner text or link.
- Add a variant to a product through the import script or admin panel.

Keep these changes easy: store thresholds, banners and shop settings where a person can find them quickly.

## Requirements: Stage 2

Condensed from the Stage 2 brief, which remains authoritative. The rules are those of Stage 1: missing a `[K]` gives 0
for the whole requirement, W1–W4 must pass before D1–D6 are graded, and passing needs every `[K]` and at least half
the points in each of W1–W4. Total: 40 points. Stage 1 must be passed before the Stage 2 acceptance.

The numbers repeat those of Stage 1. Write `S2-W1` for Stage 2 in issues, PRs and docs; a bare `W1` means Stage 1.

### Stage 2: cluster and tools

- **Cluster:** Docker Swarm, reached over VPN and SSH. The shop is exactly one stack, deployed with
  `docker stack deploy` from a compose file in the repository (Compose Specification format, with `deploy` sections for
  resources and replicas). The lecturer assigns the stack name, the port numbers and the database access in the
  cluster manual. Never commit the access data.
- **Shared resources:** a service that uses too much CPU or memory, or takes another team's port, can be stopped
  without warning.
- **Database:** the shared server of the cluster, with only the assigned database and user.
- **Images:** public, in GHCR, `linux/amd64`, tagged with a version or a commit hash. The nodes pull through one IP
  address and Docker Hub allows 100 anonymous pulls per 6 hours, so every image in the stack, helpers such as Mailpit
  or Redis included, is our own copy in GHCR. The pipeline logs in to Docker Hub with a free account before it pulls
  base images.
- **CI/CD:** GitHub Actions, secrets only in the repository settings. GitHub-hosted runners cannot reach the cluster
  behind the VPN.
- **Analytics:** Google Analytics 4 with events and key events (Universal Analytics and its goals no longer exist), and
  a cookie banner compatible with Consent Mode v2.
- **AI tools:** never give them access data for the VPN, cluster, database, registry or Google account; use example
  values. AI often writes outdated Swarm, pipeline and GA4 configuration (Universal Analytics syntax, deprecated
  actions, Compose options that Swarm ignores), so the AI log must say how it was checked against current
  documentation.
- Free accounts and free modules are enough for every requirement.

### Stage 2: mandatory (20 points)

**S2-W1. Images and compose file (6)**
- [K] The repository has the Dockerfiles of our own images and a compose file in `deploy/` that deploys the shop on the
  cluster.
- [K] The compose file uses only images already built and published in GHCR (helper images too) and has no `build`
  section.
- [K] Images are built for `linux/amd64` and tagged with a specific version or commit hash. `latest` must not be the
  only tag the compose file uses.
- [K] Exactly one stack of the team runs on the cluster, with the assigned name and ports.
- Images contain no secrets, no `install` directory and no development files. Passwords and keys come from Docker
  secrets or from environment variables kept outside the repository.
- The Dockerfile uses a multi-stage build or other ways to keep the image small (limit in the metrics below).

**S2-W2. Shop running on the cluster (5)**
- [K] Meets all mandatory Stage 1 requirements: functions, data, HTTPS, carriers, payments, Polish language.
- [K] Uses the database on the shared database server.
- Product images and files uploaded to the shop are in a volume and survive a container restart.
- Services have healthchecks and a restart policy.
- E-mail works on the cluster (the lecturer's SMTP server or our own Mailpit container).

**S2-W3. Google Analytics 4 (5)**
- [K] A GA4 property and data stream exist for the shop, and the lecturer has at least the Viewer role.
- [K] The shop sends GA4 e-commerce events, including `view_item`, `add_to_cart`, `begin_checkout` and `purchase`, with
  `value`, `currency` and `items`. The module, ready-made or our own, must support GA4.
- [K] Standard GA4 reports show visits and order value from at least 48 hours before acceptance. The realtime view is
  not enough.
- Cookie consent banner compatible with Consent Mode v2: before consent, analytics tags store no cookies.
- The team can show correct events in DebugView.
- Standard reports lag by 24–48 hours, so the integration has to work at least a week before acceptance.

**S2-W4. E2E tests on the cluster (4)**
- [K] The Stage 1 tests pass every step on the shop deployed on the cluster, within 5 minutes.
- Test orders are recognisable (for example by a test e-mail address) and do not distort the analytics of real orders:
  test traffic is excluded in GA4 or can be filtered out.

### Stage 2: additional (20 points, partial credit possible)

**S2-D1. Automatic database initialisation (4).** The first start of the stack fills the database by itself: schema,
configuration, categories, products, and images from the archive in the repository's Releases, with no manual steps in
the admin panel. The result meets the mandatory Stage 1 requirements. Starting the stack again neither overwrites data
nor creates duplicates. The shop's domain and SSL settings come from environment variables, not from a database dump.

**S2-D2. CI/CD pipeline (5).**
- Starts by itself after a push to `main` and builds the shop image (2).
- Runs tests, at least the scraper unit tests and a linter, before the image is published (1).
- Scans the image for vulnerabilities (for example with Trivy) and publishes the report; an image with critical
  vulnerabilities is not published (1).
- Publishes the image tagged with a version or commit hash and updates the service on the cluster: through a
  self-hosted runner in the cluster's network, if the cluster manual allows it, or with one deployment script run by
  the team (1).

**S2-D3. Resources and resilience (3).** Every service has upper CPU and memory limits in `deploy.resources`, chosen
from measured use. Passwords and keys are Docker secrets. A service update keeps the shop available, or interrupts it
for no longer than the limit below (for example with `update_config` and healthchecks).

**S2-D4. Performance and cache (3).** Cache is on during acceptance (for example Smarty cache, CCC, OPcache, optionally
Redis or Memcached). A load test (k6 or Locust) of the shop on the cluster, before and after turning the cache on, with
a comparison report in `docs/`. The results meet the limits below.

**S2-D5. Key events in GA4 (3).** A key event for a completed registration (from the `page_view` of the page shown
after it, or our own `sign_up`). Our own event, sent by the shop's code when a banner is clicked or a product on
promotion is added to the cart, marked as a key event. A funnel in GA4 Explorations: product view, add to cart, begin
checkout, purchase. The team shows the history of both key events in GA4.

**S2-D6. Security and observability (2).** One of two options. A: an OWASP ZAP baseline scan of the shop on the
cluster, with the report in `docs/` and every high-risk alert fixed or justified. B: monitoring of the stack's services
(for example cAdvisor with Prometheus and Grafana, or Uptime Kuma) with a dashboard of availability, CPU and memory.

### Stage 2: metrics checked by the lecturer

Measured on the shop deployed on the cluster. Performance limits assume a typical cluster load; if the cluster is
overloaded on the day, the lecturer may grade from the team's report.

| Req | Metric | Threshold | Measured with |
|---|---|---|---|
| S2-W1 | Shop image size | ≤1.2 GB, without product images | `docker image ls` or the registry |
| S2-W1 | Secrets in images and repository | 0 findings | gitleaks and inspection of image layers |
| S2-W1, S2-D1 | Stack deployment time | ≤10 min to a working shop; ≤20 min with automatic database initialisation | Lecturer's measurement |
| S2-W2 | HTTP errors | 0 4xx/5xx, except deliberate 404s, over ≥200 pages | Lecturer's crawler |
| S2-W2 | Home page performance | Lighthouse Performance ≥60 on desktop | Lighthouse |
| S2-W3 | GA4 data collection period | ≥48 h before acceptance, in standard reports | GA4 reports |
| S2-W3 | Recorded purchases | ≥20 `purchase` events with a value | GA4 Monetisation report |
| S2-W3 | Traffic | ≥50 sessions | GA4 Acquisition report |
| S2-W4 | E2E duration and stability | ≤5 min, 3 of 3 runs pass | Run by the lecturer |
| S2-D2 | Pipeline duration | ≤15 min from push to published image | Pipeline history |
| S2-D2 | Vulnerabilities in the published image | 0 critical with a fix available | Trivy report |
| S2-D3 | Memory use | Peak ≤80% of the limit, 0 out-of-memory restarts during the load test | `docker stats`, Swarm logs |
| S2-D3 | Interruption during a service update | ≤30 s of unavailability | During `docker service update` |
| S2-D4 | Response time under load | p95 ≤1.5 s for the home page and ≤2 s for a category page, 20 concurrent users for 2 min | k6 or Locust report |
| S2-D4 | Errors under load | <1% | k6 or Locust report |
| S2-D4 | Effect of the cache | p95 lower by ≥30% than without cache | Comparison of reports |
| Acceptance | Recovery in the failure scenario | ≤15 min | During acceptance |
| AI log | New entries | ≥2 per person, plus a team reflection on Stage 2 | `docs/AI_LOG.md` |

### Stage 2: acceptance

1. **Hand-in:** at least 48 hours before the meeting the version on `main` gets the tag `etap2`, and the stack built
   from that version runs on the cluster.
2. **Pre-check:** the lecturer checks the stack, the image registry, the pipeline history and the access to GA4, and
   measures the metrics.
3. **Presentation (up to 10 min):** the shop on the cluster, a run of the E2E tests, the pipeline and the GA4 reports.
4. **Failure scenario (up to 15 min, whole team):** the lecturer breaks something, for example removes a service, sets
   its image to a tag that does not exist, or limits memory below what the shop needs. The team finds the cause and
   restores the shop without losing data. Missing the time limit costs the team 2 points.
5. **Individual defence (about 5 min each):** the compose file, Dockerfile, pipeline, GA4 integration and AI log,
   including parts done by others.
6. **Live change (up to 15 min each):** a drawn task, changed so that it reaches the cluster, explained and shown
   working. Documentation and AI tools are allowed.

Team points are multiplied by a personal factor: 1.0 explains the deployment and the team's decisions and makes the
change alone; 0.75 explains their own part, has gaps in the others and needs small help with the change; 0.5
understands only fragments of their own work and does not finish the change; 0 can neither explain their own code or
configuration nor make the change. A person with 0 gets one more defence within 2 weeks, for at most 0.75. Grades: 3.0
from 20 points, 3.5 from 26, 4.0 from 30, 4.5 from 36, 5.0 for 40.

Example live changes:

- Change the memory limit of a service and deploy it without interrupting the shop.
- Add a parameter to our own GA4 event and show it in DebugView.
- Increase the replicas of a service and explain what happens to user sessions.
- Add a step to the pipeline (for example publishing one more image tag) and run it.
- Change the banner text, build a new image through the pipeline and update the service on the cluster.
- Read the logs of a service and find the cause of an error introduced on purpose.
