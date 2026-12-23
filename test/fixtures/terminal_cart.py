"""Apply a promotion to eligible items in a shopping cart."""

from dataclasses import dataclass
from decimal import Decimal


@dataclass(frozen=True)
class Product:
    name: str
    price: Decimal
    category: str


def subtotal(cart: list[Product], discounts: dict[str, Decimal]) -> Decimal:
    """计算购物车小计，只对符合条件的商品应用折扣。"""
    total = Decimal("0.00")
    for item in cart:
        if item.category in discounts:
            rate = discounts[item.category]
            if Decimal("0") < rate <= Decimal("1"):
                total += item.price * (1 - rate)
                continue

        total += item.price

    return total.quantize(Decimal("0.01"))


def test_book_discount():
    cart = [Product("The Little Prince", Decimal("25.00"), "books")]
    assert subtotal(cart, {"books": Decimal("0.20")}) == Decimal("20.00")


def test_full_price():
    cart = [Product("Tea", Decimal("12.50"), "food")]
    assert subtotal(cart, {}) == Decimal("12.50")
