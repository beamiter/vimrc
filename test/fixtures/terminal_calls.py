"""订单结算"""


def tax(price):
    return price * 0.06


def gross(price):
    return price + tax(price)


def checkout(items):
    return sum(gross(n) for n in items)


def compare(a, b):
    return gross(a) - gross(b)


def test_checkout():
    assert checkout([100]) == 106
