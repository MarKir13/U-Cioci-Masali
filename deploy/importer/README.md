# Product importer

Loads the scraped data from `scraper-results/` into the shop through the PrestaShop Webservice API (issue #70,
requirement D2): the category tree, brands, products with prices, VAT, promotions, weight and stock, and the product
images. It also joins a few families of source products into products with variants, from
[`variants.json`](variants.json) (issue #73, D3). A second run finds everything and changes nothing. Design and
reasons: [ADR 0008](../../docs/adr/0008-product-import-through-the-webservice-api.md),
[ADR 0009](../../docs/adr/0009-variants-as-combinations-of-source-families.md) for the variants.

## Running it

Usually through the data init, which gets the images first and waits for the shop (see [Data init](#data-init)):

```sh
docker compose -f deploy/compose.yaml --profile init run --rm --build init [--subset] [importer options]
```

Alone, the importer needs a running shop and the images unpacked into `scraper-results/images/` (see the scraper
README). Only the images of the selected products are needed: with `--categories 85,99`, the files of other
products may be missing. A product with variants needs the images of all its source products; without one of them
it is rejected whole. From the repository root:

```sh
docker compose -f deploy/compose.yaml --profile init run --rm --build importer
```

`--profile init` is needed because the `importer` service is not started by `up`. Compose waits until the shop is
healthy, builds the image the first time, runs one import and removes the container. The importer uses the API key
`PS_WEBSERVICE_KEY` and the shop's domain `<SHOP_HOST>:<HTTPS_PORT>` from `deploy/.env`.

| Option | Meaning |
|---|---|
| `--limit N` | only the first N products of `products.jsonl` (all categories are still imported) |
| `--categories 8,193` | only products in these source categories or their subcategories |
| `--products FILE` | the shop gets exactly the products listed in this file, such as `cluster-products.json` ([The products of the cluster](#the-products-of-the-cluster)) |
| `--dry-run` | read the data and the shop and count what would change, write nothing |
| `--variants FILE` | another definitions file instead of `variants.json` (in the image: `/app/variants.json`) |
| `--workers N` | products handled at the same time (default 8; fewer on a slow machine) |
| `--verbose` | DEBUG messages on the console too |

Options go after `importer`, for example `... run --rm importer --limit 20`. Only a full run (no `--limit` and no
`--categories`) deletes products, categories and manufacturers that are not in the data, such as the installer's
demo catalogue; a subset run never deletes anything. With `--products` the data is only the products of that file,
so a run without `--limit` and `--categories` deletes the others and their brands. A rejected record still counts as in the data: its copy from
an earlier run stays in the shop, and if a category or manufacturer was rejected, no category or manufacturer is
deleted in that run. If a line of `products.jsonl` cannot be read, no product is deleted either, since that line's
product is unknown. Specific prices made by a catalogue price rule are never touched.

## What it prints

A summary per resource, for example after a second run:

```
                         created    updated  unchanged    deleted   rejected
categories                     0          0        160          0          0
products                       0          0       2151          0          0
images                         0          0       4822          0          0
product_options                0          0          2          0          0
product_option_values          0          0          9          0          0
combinations                   0          0         15          0          0
```

- **created**, **updated**, **deleted**: written to the shop in this run.
- **unchanged**: already in the shop with the same values.
- **rejected**: not saved, with the reason in the log as a `REJECTED` line: a line of `products.jsonl` that is not
  valid JSON, a record that breaks `scraper-results/schema.json`, a missing image file, an entry of `variants.json`
  that cannot be used (under `combinations`), or an error message from the shop.

After the import the storefront shows the new data at once: the shop module `ciociamenu` updates the top menu and
clears the page cache whenever the API changes a category, product, price, stock row or image.

The full log is in `deploy/logs/importer.log` (gitignored). The exit code is 0 when nothing was rejected, 1 when
something was, and 2 when the import could not start (no key, shop not reachable, API off, `variants.json` is not
valid JSON).

## How it finds what is already there

| Record | Found by |
|---|---|
| Category | its name and its parent category in the shop |
| Manufacturer | the brand name (also its text, see [Brand pages](#brand-pages)) |
| Product | `reference` = the product's ID in the source shop |
| Stock, promotion, promotion end date | the product, or the combination |
| Images | the number of images the product has in the shop: the same number as in the data means done |
| Attribute group (`Pojemność`), value (`50 ml`) | the name; a value within its group |
| Product with variants | `reference` = the source ID of its default variant (the first value in `variants.json`) |
| Combination | its product and its attribute value |

A product's stock comes from its source ID (`mapping.stock_quantity`), so it is the same on every run. Rules for
prices, weight, barcodes and stock are in `importer/mapping.py`, each with its reason and unit tests.

## Category order

The row of subcategories on a category page lists them by their `position` (the menus have orders of their own in
the theme, see the table in the [main README](../../README.md#loading-the-data-into-the-shop)), so the importer sends
the one from `categories.json`: the place among its siblings on the source, from 1, minus 1 because PrestaShop
counts from 0. An update through the API stores it exactly as sent, but a new category is always put last among its
siblings, whatever position it is sent (`Category::add`), and the answer to the POST still shows the position sent,
so it cannot tell where the category went. So right after creating a category the importer always updates it with
the same fields: one extra PUT per new category, about 12 s for 160 on a clean install. The report counts it as
created only. If that update fails, the category is reported as rejected, but it is in the shop, so its
subcategories and products still go under it; only its order is wrong until the next run. A category in the shop
with another position
is updated like any other changed field, and a second run changes nothing. Data scraped before positions existed has
no `position`, so the importer sends none and the shop keeps its own order.

## Brand pages

The manufacturer of each brand also gets the text of its page on the source, read from `brands.json` (ADR 0014):

| Manufacturer field | From |
|---|---|
| `description` | `description` of the brand, then its FAQ as an `<h2>` (`faq_title`) and an `<h3>` with the answer for each question |
| `short_description` | the first paragraph of the description, as plain text (at most 400 characters, cut at a word) |
| `meta_title`, `meta_description` | the page's meta tags, cut to PrestaShop's limits (255 and 512 characters) |

Links in the text to a source category point to the same category in our shop (`/<shop id>-<link rewrite>`, mapped
by the source category ID); any other link to the source is replaced by its text, so no click leaves our shop.
A brand that is not in `brands.json`, or has no text, keeps only its name and empty text fields (the update replaces
the record). `brands.json` is optional: without it the manufacturers get only their names. An invalid record in it is
counted as a rejected manufacturer, with the reason in the log.

The report counts them in the `manufacturers` row (created, updated, unchanged, rejected). A second run finds each
manufacturer by its name and compares the visible text of the descriptions, so it updates nothing and creates no
duplicate. The theme shows the text (issue #107): the FAQ is the last `<h2>` and the `<h3>`/`<p>` pairs after it.

## Descriptions

Each product has two descriptions, as on the source: the short one above the "Add to cart" button
(`description_short`) and the long one in the product page's description tab (`description`). Both go to the shop
as the source wrote them, with one change: video players (`<video>`) are left out
(`mapping.without_videos`). The descriptions of 7 singing bowls play videos from the source shop's `/img/cms/`
through a relative address, so in our shop they would ask for a file that is not there and get a 404. The players
hold no text, so what a customer reads is the same as on the source.

Images from the source shop are kept on purpose: the descriptions of 92 products show pictures from
`https://www.magiczne-indie.pl/img/cms/`, and one embeds a YouTube video. They load in a customer's browser, so the
descriptions look as on the source. The acceptance crawl blocks them, because tests never touch the source shop, and
counts them apart (`DESCRIPTION_MEDIA` in `tests/support/acceptance.js`).

The importer compares descriptions by their visible text (`mapping.visible_text`), since PrestaShop's HTML cleaner
rewrites the markup on save. A description that only lost a video player would look unchanged that way, so a
description in the shop that still has one also counts as changed, and the next run updates it.

Some products have only a short description on the source. The scraper saves it as the long one too, because a
product needs a description (ADR 0007). The importer sends such a text once, as the short one, and leaves the long
one empty, so the product page shows it above the button and has no description tab, as on the source
(`mapping.descriptions`). A product without a short description gets an empty one. Data scraped before
`description_short` existed has no such field, so all its products get an empty one and a second run changes nothing.

## Promotion end dates

The source's product cards show when a promotion ends: "Cena przed: 23,94 zł · do 14.11.2026" (`promo_end` in
`products.jsonl`, issue #111). The importer does not write this date to the specific price's `to`. The source runs
short promotions (most of the scraped ones end on 14.11.2026), and PrestaShop stops applying a specific price after
its `to` date, so our promotions would all end within days and the shop would fall below the 20 promotions of D3.

The date goes to a table of our module `ciociaomnibus` instead, through its own API resource `ciocia_promo_ends`
(one record per product or combination, `mapping.promo_end_date`). The module shows it on product cards and on the
product page; the promotion itself keeps no end, and the Omnibus price ignores the table. A product whose promotion
has gone, or has no end any more, loses its record.

A shop installed before this resource existed has no table, hook or key permission for it, and the import stops at
the start with a message naming the fix: run `shop/scripts/post-install/30-configure-shop.sh` and then
`40-webservice.sh` once (commands in AGENTS.md).

## Products with variants

The source shop sells each size as a separate product. [`variants.json`](variants.json) names a few such families
and the importer makes one product with a combination per size instead (ADR 0009). An entry:

```json
{
  "name": "Krem oliwkowy Himalaya Herbals",
  "attribute_group": "Pojemność",
  "values": [
    {"value": "50 ml", "source_id": 5551},
    {"value": "150 ml", "source_id": 5723}
  ]
}
```

- `name`: the product's name in the shop (the source names without the quantity).
- `attribute_group`: the property that differs, shown above the buttons on the product page. A new name makes a new
  group.
- `values`: one per variant, with the source product it comes from (its `id` in `products.jsonl`, the number at the
  start of its source URL). The combination takes that product's price, weight, EAN, images and promotion, and its
  ID as `reference`. Its stock is that product's stock, scaled down when the variants together would have more
  than 10, because the product's stock is their sum and no product may have more than 10
  (`mapping.variant_quantities`; Bollywood: 2 + 7 + 9 becomes 1 + 3 + 5). A variant with stock 0 keeps 0.
- The first value is the default variant. Its source product gives the product its description, brand, VAT and its
  `reference`, which is how the next run finds the product again. Put a variant with stock first.

The source products listed here are not imported on their own: a full run deletes their separate copies.

### Adding a variant

1. Find the source product of the new variant in `scraper-results/products.jsonl` (search for its name), and check
   that it is the same product in another size: the same VAT rate, and listed in the default variant's `family`.
2. Add a line to `values` of the product, such as `{"value": "300 ml", "source_id": 1234}`. A source product can be
   in one entry only.
3. Run the import (no `--limit`, so that the separate copy of the new variant is deleted):

   ```sh
   docker compose -f deploy/compose.yaml --profile init run --rm --build importer
   ```

   `--build` puts the edited file into the image. The summary shows `combinations created 1`, and
   `product_option_values created 1` if the value is new in its group. The product page shows the new button.
   The other variants' stock may go down, if the sum would otherwise be above 10.
4. Write the list of the cluster's products again, so that it has the new variant too: `python -m
   importer.choose_products` from `deploy/importer/` ([The products of the cluster](#the-products-of-the-cluster)).

Replacing a variant's `source_id` with another source product that has the same number of images does not refresh
the images: the importer only compares how many images a product has, so the product keeps the old images and the
combinations keep the old image IDs. Delete the product's images in the admin panel (or the product itself) and run
the import again.

Adding a whole product with variants is the same: a new entry with at least two values. An entry that cannot be used
(a value or source product twice, a source product that is not in the data or already in another entry, different
VAT rates) is reported as `REJECTED combinations` with the reason, and its source products are imported on their own.
Taking a value out of the file deletes its combination; taking out an entry turns its default variant back into a
plain product, and the next full run imports the others on their own again.

The key needs the API resources `combinations`, `product_options` and `product_option_values`. A shop installed before
issue #73 gets them with
`docker compose -f deploy/compose.yaml exec shop sh /tmp/post-install-scripts/40-webservice.sh` (Git Bash: prefix
`MSYS_NO_PATHCONV=1`); without them the import stops before writing anything, with HTTP 401 and this hint in the log.

## The products of the cluster

The cluster gives us 500 MB for all files, and the images of the whole catalogue do not fit (ADR 0015). So the shop
there gets a fixed part of it: the 1058 source products listed in [`cluster-products.json`](cluster-products.json),
which make 1050 products in the shop after the variants are joined. To import exactly these into a running shop:

```sh
docker compose -f deploy/compose.yaml --profile init run --rm --build init --products cluster-products.json
```

Run on a shop that already has the full catalogue, this deletes its other products.

[`importer/choose_products.py`](importer/choose_products.py) wrote the list, in three steps:

1. Every source product of `variants.json`, and every product of categories 85 and 99, which the E2E tests use in CI.
2. At least 6 products for each of the 160 categories, or all of them where the source has fewer.
3. Other products, up to 1050 in the shop.

Steps 2 and 3 take the products with the fewest images first. Each product keeps all its images, so it still matches
the source (the acceptance crawl compares the number of images). `tests/test_product_set.py` checks the list against
the numbers the lecturer checks: products, categories, promotions, variants, stock and products with two images.

After a change in `products.jsonl` or `variants.json`, write the list again and commit it. The tests fail until then.
From `deploy/importer/`:

```sh
python -m importer.choose_products
```

## Data init

`importer/init.py` (issue #71, [ADR 0010](../../docs/adr/0010-one-command-data-init.md)) is the one command after
`up -d`. It runs in the same image as the importer, as the Compose service `init`, and does three things:

1. **Images.** It lists the image files of the products this run imports (all of them, or with `--subset` only
   those of categories 85 and 99 and their subcategories). If any is missing from `scraper-results/images/`, it
   downloads the archive from the GitHub Release `images-v1` (`product-images.tar.gz`, or `subset-images.tar.gz` with
   `--subset`), checks its sha256 against `FULL` or `SUBSET` in the code, and unpacks it. An archive that holds
   anything but files directly under `images/` is refused. Each file is written as `<name>.partial` and renamed when
   complete, so Ctrl+C never leaves a half-written image behind.
2. **Shop.** It checks that the shop container runs (its name resolves within 30 s), then waits up to 15 minutes
   until `http://shop/` answers without an error, the same test as the Compose healthcheck. The `init` service has
   no `depends_on`, so step 1 runs while the shop still installs.
3. **Import.** It calls the importer's `main()` with the same data folder and log file, plus `--categories 85,99`
   with `--subset`, and passes on every option it does not know itself, such as `--workers 4`.

| Situation | What init does | Exit code |
|---|---|---|
| Every needed image file is there | downloads nothing | importer's |
| The archive answers 404, the download fails or the hash differs | prints the command for the `scraper` service, which downloads the images from the source shop (about 1 h 40 min); with `CI` set, only "fix the Release" | 2 |
| The shop container is not running | says to run `up -d` | 2 |
| The shop does not answer within 15 minutes | points to `logs shop` and `[setup] FAILED` | 2 |

`IMAGES_URL` (in `deploy/.env`, see `.env.example`) replaces the Release address, for example to see the fallback
message. On Linux, files written by this root container get the owner of `scraper-results/`.

When a new archive is published (`python -m scraper archive`, see the scraper README), its hash changes even for
the same images, so change `FULL` or `SUBSET` in `init.py` too. To change the subset's categories, build the subset
archive with the same IDs as `SUBSET.categories`.

## Code

| File | Contents |
|---|---|
| `importer/__main__.py` | options, logging, and `run()`, which calls the steps in order |
| `importer/steps.py` | one function per step: read the shop, categories, brands, products with stock and promotion, then their images, the products with variants and their combinations, delete what is not in the data |
| `importer/variants.py` | reads and checks `variants.json`, checks the image files of a product with variants, and makes its product record |
| `importer/mapping.py` | pure conversion rules: net price, weight, stock, barcodes, slugs, visible text, long and short description without video players, combination price and weight, the text of a manufacturer (brand description, FAQ, links, meta tags) |
| `importer/api.py` | the only code that talks to the shop: JSON for reading, XML for writing |
| `importer/data.py` | reads the scraped files and validates them against the schema |
| `importer/report.py` | the counts and the `REJECTED` log lines, and the time spent per step and per kind of request |
| `importer/config.py` | settings from the environment |
| `importer/choose_products.py` | chooses the products of the cluster and writes `cluster-products.json`; run by hand |
| `importer/init.py` | the data init: images from the Release, waiting for the shop, then `run()` |

## Tests

They need no shop, only the files in `scraper-results/`. The tests of the variant steps (`tests/test_variants.py`)
run against `tests/fake_shop.py`, an in-memory stand-in for the API that also copies what PrestaShop does on its own
(stock rows for new combinations, the product's stock as their sum). The init tests (`tests/test_init.py`) use a small
web server on `127.0.0.1` in place of the GitHub Release and a fake clock for the waits, so they need no internet
and take no time. From `deploy/importer/`, with Python 3.12 and the
dependencies (`pip install -r requirements.txt pytest`):

```sh
python -m pytest
```

CI runs them in the `scraper` job, and `ruff check .` from the repository root covers this code too. The `smoke` job
also runs `init --subset` twice on a fresh shop: the second run must create and delete nothing.
