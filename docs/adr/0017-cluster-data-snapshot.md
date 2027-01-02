# 0017. The data of the cluster: a prepared snapshot

- Status: Proposed
- Date: 2027-01-02
- Authors: Piotr Bortnowski

Supersedes the section "Import through the API or a database snapshot" of ADR 0010, for the cluster only. Replaces the
number of products' images given in ADR 0015 (V4).

## Context

The first start of the stack has to fill an empty database and empty volumes by itself in at most 20 minutes (S2-D1).
ADR 0015 decided that a one-shot service `init` does it, and left open what it loads. It also limited the products of
the cluster to about 1050, because the team has 500 MB for all its files, and our data may take 300 MB of it (#130).

Two things had to be decided: how the data gets into the shop, and which images the products keep.

## Options considered

### How the data gets into the shop

**A snapshot made in advance: a database dump and the folders with images (chosen)**

- Pro: `init` only unpacks files and loads SQL. That took about 30 seconds on a laptop, without the download (measured
  on 2027-01-02).
- Pro: every start from empty gives exactly the same shop, the one we tested.
- Con: a file made by hand. After a change of the products, or of a module with its own tables, somebody has to build
  and publish it again.
- Con: a database dump can carry private data and keys, and a Release is public. So the build has to remove them and
  check that nothing is left.

**The importer, as in the local start**

- Pro: no second way of loading the data.
- Con: needs an installed shop first, and S2-W1 forbids the installer in the image.
- Con: 5 minutes for the products of the cluster on a laptop with a local disk, and slower over NFS, where PrestaShop
  would write 5 thumbnails of every image one by one.

### Which images the products keep

**All of them, and products with few images chosen first (chosen)**

- Pro: every product still matches the source. The acceptance crawl compares the number of images, and so can the
  lecturer.
- Pro: the importer needs no rule for leaving images out.
- Con: 1370 images instead of the 1110 planned in ADR 0015. They fit: 249 MB with thumbnails, measured in the snapshot.
- Con: products with many images are rarely in the shop, and "Nowości" has 95 products instead of 454.

**One image for each product, two for 60 of them (ADR 0015)**

- Pro: the smallest number of images for any choice of products.
- Con: a product with three images on the source would have one here, and fail the comparison.

### Where PrestaShop's default files in the volumes come from

A mounted volume hides the files that the image has in the same folder, so somebody has to put them there.

**From the snapshot (chosen)**

- Pro: `init` unpacks one archive into four volumes. It needs neither the shop image nor two sources to merge.
- Con: a new version of PrestaShop needs a new snapshot. It needs one anyway, for the database.

**From the shop image, as in ADR 0015**

- Con: `init` would have to run from the shop image, or copy files between two containers.

## Decision

`deploy/snapshot/build.sh` builds the snapshot on a team member's computer:

1. It installs a clean shop in a Compose project of its own, with the database of the cluster, MySQL 5.7.41, and only
   the example passwords.
2. It imports the products of `deploy/importer/cluster-products.json` (1050 in the shop).
3. `deploy/snapshot/clean.sql` removes the demo customers and orders, visits, logs, the Webservice key, the password of
   the back office, two secret texts of the newsletter module, and the GDPR module's link to the anonymous customer
   deleted with the demo ones. Then the script looks through every table for columns that point to a customer or hold a
   secret, and through the settings for values that look random. It stops if it finds any.
4. It dumps the database and loads the dump again as a user with rights only to one database, as on the cluster. The
   number of rows in every table has to be the same.
5. It packs `manifest.txt`, `db.sql` and the four folders that are volumes into `shop-data.tar.gz`, and stops if they
   would take over 300 MB.

A team member uploads the archive to the Release `shop-data-v1`. A published archive is never replaced: a new one gets
the next number. `init` accepts only the archive whose sha256 is in the repository, as in ADR 0010.

The dump has no `DROP TABLE`, so loading it into a database with a shop in it fails at the first table and deletes
nothing.

## Consequences

- `init` (second pull request of #130) downloads the archive, checks it, fills the volumes, loads the dump, writes new
  values of `NW_SALT` and `PS_NEWSLETTER_RAND` into `ps_configuration` (the secret texts removed in step 3) and, as the
  last step, `CIOCIA_INIT_DONE`.
- The address in the dump is `snapshot.test:8443`, and its back office account has no valid password. The shop replaces
  both at its start, and makes its Webservice key (ADR 0016).
- The settings in the dump do not have to be current: the shop applies `shop-settings.php` at every start. A new
  snapshot is needed only when the products, the importer, or the tables of a module change.
- A new snapshot reaches only an empty database. A shop that is already running keeps its data (ADR 0015).
- The price history of the Omnibus module starts on the day of the build, since the import creates it.
- The local start still uses the importer (ADR 0008, ADR 0010). It is also how the snapshot is made, so D2 stays in use.
