"""The products of the shop on the cluster (issue #130): cluster-products.json and the option --products."""

import json
import shutil
from pathlib import Path

import pytest
from fake_shop import FakeApi

from importer import __main__ as importer
from importer import choose_products, data, mapping, variants
from importer.init import SUBSET

RESULTS = Path(__file__).resolve().parents[3] / "scraper-results"

# The brand tiles of the home page (shop/modules/ciociahome, BRANDS). A tile without its brand leads to the search.
HOME_PAGE_BRANDS = {"Dabur", "Organic India", "Himalaya", "Yogi Tea", "Sesa"}


# --- cluster-products.json: what the course and the E2E tests need ------------------------------------------


@pytest.fixture(scope="module")
def categories() -> list[dict]:
    return data.load_categories(RESULTS, data.load_schema(RESULTS))[0]


@pytest.fixture(scope="module")
def products() -> list[dict]:
    return data.load_products(RESULTS, data.load_schema(RESULTS))[0]


@pytest.fixture(scope="module")
def chosen(products) -> list[dict]:
    """The records of products.jsonl listed in cluster-products.json."""
    ids = data.load_product_set(choose_products.DEFAULT_PATH)
    chosen = [p for p in products if p["id"] in ids]
    assert len(chosen) == len(ids), "an ID is not in products.jsonl"
    return chosen


@pytest.fixture(scope="module")
def variant_products(chosen) -> list[variants.VariantProduct]:
    valid, rejected = variants.resolve(variants.load(variants.DEFAULT_PATH), chosen)
    assert rejected == [], "a source product of variants.json is missing: run python -m importer.choose_products"
    return valid


def test_the_shop_has_over_1000_products_after_variants_are_joined(chosen, variant_products):
    joined = sum(len(v.variants) - 1 for v in variant_products)
    assert len(chosen) - joined == choose_products.SHOP_PRODUCTS


def test_every_category_has_products_of_its_own(chosen, products, categories):
    for category in categories:
        on_source = sum(category["id"] in p["category_ids"] for p in products)
        in_shop = sum(category["id"] in p["category_ids"] for p in chosen)
        assert in_shop >= min(on_source, choose_products.MIN_PER_CATEGORY), category["name"]


def test_all_products_of_the_e2e_categories_are_there(chosen, products, categories):
    wanted = mapping.with_descendants(set(SUBSET.categories), categories)
    e2e = {p["id"] for p in products if wanted & set(p["category_ids"])}
    assert e2e <= {p["id"] for p in chosen}


def test_the_numbers_checked_by_the_lecturer_are_met(chosen, variant_products):
    in_variants = {i for v in variant_products for i in v.source_ids}
    alone = [p for p in chosen if p["id"] not in in_variants]
    assert len(variant_products) >= 5
    assert sum(p["has_discount"] for p in alone) >= 20
    assert sum(len(p["images"]) >= 2 for p in alone) >= 50
    out_of_stock = sum(mapping.stock_quantity(p["id"]) == 0 for p in alone)
    assert 0.05 <= out_of_stock / len(alone) <= 0.20


def test_the_brands_of_the_home_page_are_there(chosen):
    assert HOME_PAGE_BRANDS <= {p["brand"] for p in chosen}


def test_the_choice_is_the_same_every_time(products, categories):
    definitions = variants.load(variants.DEFAULT_PATH)
    first = choose_products.choose(products, categories, definitions)
    assert first == choose_products.choose(list(reversed(products)), list(reversed(categories)), definitions)
    # The file is what the script writes now: run `python -m importer.choose_products` if this fails
    assert choose_products.DEFAULT_PATH.read_text(encoding="utf-8") == choose_products.as_json(first)


@pytest.mark.parametrize("content", ["[1, 2]", "{}", '{"products": []}', '{"products": ["1"]}', "{"])
def test_a_file_that_is_not_a_product_set_is_refused(tmp_path, content):
    path = tmp_path / "set.json"
    path.write_text(content, encoding="utf-8")
    with pytest.raises(ValueError):
        data.load_product_set(path)


# --- The option --products: a whole import against the in-memory shop ---------------------------------------


def source_product(source_id: int, brand: str) -> dict:
    image = f"{source_id}-1.jpg"
    return {
        "id": source_id,
        "url": f"https://www.magiczne-indie.pl/{source_id}-x.html",
        "name": f"Produkt {source_id}",
        "description": "<p>Opis</p>",
        "price": "10.00",
        "regular_price": "10.00",
        "has_discount": False,
        "vat_rate": 23.0,
        "brand": brand,
        "category_ids": [8],
        "images": [
            {"source_url": f"https://www.magiczne-indie.pl/1-product_main_2x/{image}", "local_path": f"images/{image}"}
        ],
    }


class Shop(FakeApi):
    """FakeApi with the one call that only a whole import makes, and with a demo product of the installer."""

    def __init__(self) -> None:
        super().__init__()
        self.add("products", {"reference": "demo_1", "name": "Koszulka"})

    def load_languages(self) -> None:
        pass

    def references(self) -> set[str]:
        return {p["reference"] for p in self.all("products")}

    def brands(self) -> set[str]:
        return {m["name"] for m in self.all("manufacturers")}


@pytest.fixture
def run(tmp_path: Path):
    """run(shop, *options): the importer on three products: 1 and 2 of brand A, 3 of brand B. Returns its exit code."""
    shutil.copy(RESULTS / "schema.json", tmp_path / "schema.json")
    category = {"id": 8, "name": "Kosmetyki", "url": "https://www.magiczne-indie.pl/8-kosmetyki", "parent_id": None}
    (tmp_path / "categories.json").write_text(json.dumps([category]), encoding="utf-8")
    products = [source_product(1, "A"), source_product(2, "A"), source_product(3, "B")]
    (tmp_path / "products.jsonl").write_text("".join(json.dumps(p) + "\n" for p in products), encoding="utf-8")
    (tmp_path / "images").mkdir()
    for product in products:
        (tmp_path / product["images"][0]["local_path"]).write_bytes(b"jpeg")

    def run(shop: Shop, *options: str) -> int:
        common = ["--data-dir", str(tmp_path), "--variants", str(tmp_path / "none.json"), "--workers", "1"]
        return importer.run(shop, importer.parse_args([*common, *options]))

    return run


def product_set(tmp_path: Path, *ids: int) -> str:
    path = tmp_path / "set.json"
    path.write_text(json.dumps({"products": ids}), encoding="utf-8")
    return str(path)


def test_only_the_products_of_the_set_are_imported_and_the_demo_ones_deleted(run, tmp_path):
    shop = Shop()
    assert run(shop, "--products", product_set(tmp_path, 1, 2)) == 0
    assert shop.references() == {"1", "2"}
    # No page of a brand without products
    assert shop.brands() == {"A"}


def test_a_second_run_with_the_set_writes_nothing(run, tmp_path):
    shop = Shop()
    options = ("--products", product_set(tmp_path, 1, 2))
    run(shop, *options)
    shop.writes.clear()
    assert run(shop, *options) == 0
    assert shop.writes == []


def test_the_set_removes_the_other_products_of_an_earlier_full_run(run, tmp_path):
    shop = Shop()
    run(shop)
    assert shop.references() == {"1", "2", "3"}
    assert run(shop, "--products", product_set(tmp_path, 3)) == 0
    assert shop.references() == {"3"}
    assert shop.brands() == {"B"}


def test_with_a_limit_the_set_deletes_nothing(run, tmp_path):
    shop = Shop()
    assert run(shop, "--products", product_set(tmp_path, 1, 2), "--limit", "1") == 0
    assert shop.references() == {"demo_1", "1"}


@pytest.mark.parametrize("ids", [(1, 999), ()])
def test_a_set_that_cannot_be_used_stops_before_writing(run, tmp_path, ids):
    shop = Shop()
    assert run(shop, "--products", product_set(tmp_path, *ids)) == 2
    assert shop.writes == []


def test_a_missing_set_file_stops_before_writing(run, tmp_path):
    shop = Shop()
    assert run(shop, "--products", str(tmp_path / "missing.json")) == 2
    assert shop.writes == []
