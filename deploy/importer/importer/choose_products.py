"""Chooses the products of the shop on the cluster and writes cluster-products.json (issue #130).

The cluster gives a team 500 MB for all its files (ADR 0015), and the images of all products need about twice as
much. So the cluster gets a fixed part of the catalogue. Run from deploy/importer/, only when the scraped data or
variants.json changes:

    python -m importer.choose_products

Uses only the files in the repository (no images, no network, no random numbers), so it always gives the same list.
"""

import argparse
import json
import sys
from pathlib import Path

from . import data, mapping, variants
from .init import SUBSET

DEFAULT_PATH = Path(__file__).resolve().parent.parent / "cluster-products.json"
RESULTS = Path(__file__).resolve().parents[3] / "scraper-results"

# Products in the shop, after the source products of variants.json are joined. The course asks for at least 1000;
# the rest is a margin for products deleted or switched off by hand.
SHOP_PRODUCTS = 1050
# Every category gets this many products, or all it has on the source if that is fewer
MIN_PER_CATEGORY = 6

COMMENT = [
    "Source IDs of the products of the shop on the cluster (issue #130, docs/adr/0015-swarm-stack-architecture.md).",
    "Written by `python -m importer.choose_products`, which explains the choice: do not edit by hand.",
    "Used by the importer's option --products.",
]


def choose(products: list[dict], categories: list[dict], definitions: list) -> list[int]:
    """The source IDs to import, in three steps:

    1. what must be there: every source product of variants.json, and the products of the small CI data set
       (SUBSET), which are known to be enough for the E2E tests;
    2. more products for every category with fewer than MIN_PER_CATEGORY;
    3. any products, until the shop has SHOP_PRODUCTS.

    Steps 2 and 3 take the products with the fewest images first. Each product keeps all its images, as on the
    source, so this is what makes the images fit in the storage limit.
    """
    variant_products, rejected = variants.resolve(definitions, products)
    if rejected:
        raise ValueError(f"variants.json: {rejected[0][0]}: {rejected[0][1]}")
    in_variants = {i for v in variant_products for i in v.source_ids}
    # The source products of one entry become one product in the shop
    total = SHOP_PRODUCTS + len(in_variants) - len(variant_products)

    e2e_categories = mapping.with_descendants(set(SUBSET.categories), categories)
    chosen = in_variants | {p["id"] for p in products if e2e_categories & set(p["category_ids"])}

    fewest_images_first = sorted(products, key=lambda p: (len(p["images"]), p["id"]))
    for category in sorted(categories, key=lambda c: c["id"]):
        members = [p["id"] for p in fewest_images_first if category["id"] in p["category_ids"]]
        missing = MIN_PER_CATEGORY - len(chosen.intersection(members))
        others = [i for i in members if i not in chosen]
        chosen.update(others[: max(missing, 0)])

    others = [p["id"] for p in fewest_images_first if p["id"] not in chosen]
    chosen.update(others[: max(total - len(chosen), 0)])
    return sorted(chosen)


def as_json(ids: list[int]) -> str:
    """The file's content, with 15 IDs in a line, so that it stays short and a change is easy to see."""
    lines = [", ".join(map(str, ids[i : i + 15])) for i in range(0, len(ids), 15)]
    comment = json.dumps(COMMENT, ensure_ascii=False, indent=4).replace("\n]", "\n  ]")
    return f'{{\n  "$comment": {comment},\n  "products": [\n    ' + ",\n    ".join(lines) + "\n  ]\n}\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="choose_products", description="Choose the products for the cluster")
    parser.add_argument("--data-dir", type=Path, default=RESULTS, help="scraper-results folder")
    parser.add_argument("--variants", type=Path, default=variants.DEFAULT_PATH)
    parser.add_argument("--output", type=Path, default=DEFAULT_PATH)
    args = parser.parse_args(argv)

    schema = data.load_schema(args.data_dir)
    categories, _ = data.load_categories(args.data_dir, schema)
    products, _, _ = data.load_products(args.data_dir, schema)
    ids = choose(products, categories, variants.load(args.variants))
    args.output.write_text(as_json(ids), encoding="utf-8", newline="\n")

    images = sum(len(p["images"]) for p in products if p["id"] in set(ids))
    print(f"{args.output.name}: {len(ids)} of {len(products)} source products, {images} images")
    return 0


if __name__ == "__main__":
    sys.exit(main())
