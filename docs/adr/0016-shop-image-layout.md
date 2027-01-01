# 0016. Layout of the shop image

- Status: Proposed
- Date: 2027-01-01
- Authors: Jakub Bugnacki

Sizes marked *(estimate)* are replaced with measured ones before this ADR is accepted.

## Context

S2-W1 allows a shop image of at most 1.2 GB, without the `install` directory and development files. The Stage 1 image
has 2.14 GB and contains the installer. ADR 0015 already decided that on the cluster the code lives in the image and
that the image has two targets, one for the cluster and one for the local start. This ADR decides how they are built.

### What takes the space

Measured on 2027-01-01 with `docker history ciocia-shop:local`, on an `arm64` build of the Stage 1 `shop/Dockerfile`:

| Layer | Size | Needed on the cluster |
|---|---|---|
| PrestaShop unpacked twice: `/tmp/data-ps` and `/var/www/html` | 681 MB | One copy, about 340 MB *(estimate)* |
| `PHPIZE_DEPS` of the official PHP image (`gcc`, `autoconf` and others) | 314 MB | No |
| Configuring the `gd` extension, most likely the unpacked PHP sources | 209 MB | No |
| `-dev` libraries, MySQL client, `wget`, `unzip` | 151 MB | Only the runtime libraries |
| `prestashop.zip` | 83 MB | No |
| Debian, Apache, PHP and its compiled extensions | about 233 MB | Yes |
| Our theme, modules, settings and scripts | about 2 MB | Yes, without the tests |
| **All layers** | **about 1.67 GB** | |

- Almost all of it comes from the base image `prestashop/prestashop:8.2.8-8.1-apache`, not from our files.
- Deleting files in a later `RUN` does not help: the earlier layers still hold them, and `install` with them.
- `docker image ls` shows 2.14 GB because Docker's containerd image store adds the compressed layers (464 MB) to the
  unpacked ones. The older image store counts only the unpacked layers. We check the limit with the containerd store,
  the stricter of the two, on a `linux/amd64` image.

## Options considered

### Base of the cluster image

**`debian:bookworm-slim`, with PHP copied from the official PrestaShop image (proposed)**

- Pro: no compiler, sources or `-dev` packages in any layer, as S2-W1 asks.
- Pro: the same compiled PHP as in the local image, so nothing is compiled again and the versions cannot differ.
- Pro: 726 MB with the containerd store (144 MB of it compressed layers, which is what a node downloads), well below
  the limit. Measured on `linux/amd64` on 2027-01-01, before the Polish translations were added.
- Con: `COPY --from` brings files but not the image's settings, so the Apache variables and `STOPSIGNAL SIGWINCH` have
  to be set again, and the runtime libraries listed by hand. A missing library stops the build (`ldd`).

**`php:8.1-apache-bookworm`**

- Pro: a shorter Dockerfile; Apache and PHP are ready.
- Con: keeps the 314 MB layer with the compiler. About 1.2 GB with the containerd store *(estimate)*, so right at the
  limit.

**The official PrestaShop image with files deleted**

- Con: does not get smaller, and the installer stays in its layers.

## Decision

Proposed: a multi-stage `shop/Dockerfile` with these stages:

| Stage | Base | Task |
|---|---|---|
| `base` | `prestashop/prestashop:8.2.8-8.1-apache` | Our PHP and Apache settings, shared by both targets |
| `shop-files` | `base` | Removes `install` and the build tools of PHP, adds the Polish translations, our theme and modules. Never published |
| `cluster` | `debian:bookworm-slim` | Apache and runtime libraries, with PHP and the shop copied from `shop-files` |
| `local` | `base` | The Stage 1 image with the automatic installer |

`local` is the last stage, so a build without `--target` still gives the Stage 1 image. `shop/.dockerignore` keeps the
tests of our modules out of both.

## Consequences

- A new PrestaShop or PHP version is changed in one place, `base`. If it moves to another Debian release, the base of
  `cluster` and its list of libraries have to follow.
- The installer also creates files that the cluster image does not get from it:
  - The Polish translations are downloaded during the build, from the same address the installer uses. If that server
    does not answer, the build fails, not the start of the shop.
  - The e-mail templates in `mails/pl` contain the shop's address (links to icons), so they cannot be in the image. The
    entrypoint generates them from the translations, together with `.htaccess` and `parameters.php`.
- `compose.yaml` and `publish.yml` have to name the target they build.
