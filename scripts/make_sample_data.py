"""Create small synthetic CSVs with the same files and columns as the Kaggle data.

    python3 scripts/make_sample_data.py            # writes data/sample/

3 stores x 5 families x 2 years (+ 16 test days). Standard library only, fixed seed.
Every value is invented: nothing is copied or sampled from the Kaggle files.

Problems planted on purpose, so sql/10_quality_checks.sql has something to find:
  * no rows on 25 December                   (check 2)
  * store 3 opens late, zeros before that    (check 3)
  * oil: no weekend rows, some NULL weekdays (check 4)
  * promotion outlier; promotion, no sales   (checks 5b, 5c)
  * BOOKS unrecorded everywhere for 45 days  (check 6)
Also: promotions missing for one store-day, a family one store never sells, several
holidays on one date, and a transferred holiday.
"""
import argparse
import csv
import math
import random
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
START, TRAIN_END, TEST_END = date(2015, 8, 16), date(2017, 8, 15), date(2017, 8, 31)
EARTHQUAKE = date(2016, 4, 16)
STORE3_OPENS = date(2016, 1, 15)
BOOKS_GAP = (date(2016, 9, 1), date(2016, 10, 15))
PROMO_GAP = (1, date(2017, 8, 1))        # (store, day) with promotions not recorded
PROMO_OUTLIER = (2, "GROCERY I", date(2016, 11, 25))
PROMO_ZERO_SALES = (2, "BOOKS", date(2017, 3, 7))
NEVER_SOLD = (3, "BOOKS")

# store_nbr: (city, state, type, cluster, size)
STORES = {1: ("Quito", "Pichincha", "A", 1, 1.5),
          2: ("Manta", "Manabi", "D", 2, 1.0),
          3: ("Guayaquil", "Guayas", "C", 3, 0.6)}
# family: (mean daily units, probability of promotion, typical promoted items)
FAMILIES = {"BEVERAGES": (1200, 0.70, 15), "BOOKS": (4, 0.02, 1),
            "GROCERY I": (2500, 0.80, 25), "PRODUCE": (900, 0.50, 6),
            "SCHOOL AND OFFICE SUPPLIES": (12, 0.10, 2)}
WEEKDAY = [0.95, 0.90, 0.93, 0.80, 0.95, 1.20, 1.30]      # Monday first


def make_holidays():
    rows = []
    for y in range(2015, 2018):
        rows += [
            (date(y, 1, 1), "Holiday", "National", "Ecuador", "Primer dia del ano", False),
            (date(y, 5, 1), "Holiday", "National", "Ecuador", "Dia del Trabajo", False),
            # 10 Aug is moved to 11 Aug: 10 Aug must count as a normal day
            (date(y, 8, 10), "Holiday", "National", "Ecuador", "Primer Grito", True),
            (date(y, 8, 11), "Transfer", "National", "Ecuador", "Traslado Primer Grito", False),
            # three events on the same date
            (date(y, 11, 3), "Holiday", "National", "Ecuador", "Independencia demo", False),
            (date(y, 11, 3), "Holiday", "Local", "Manta", "Fiesta local demo", False),
            (date(y, 11, 3), "Holiday", "Regional", "Guayas", "Fiesta regional demo", False),
            (date(y, 8, 5), "Holiday", "Local", "Quito", "Fundacion demo", False),
            (date(y, 12, 24), "Additional", "National", "Ecuador", "Navidad-1", False),
            (date(y, 12, 25), "Holiday", "National", "Ecuador", "Navidad", False),
        ]
        # the real calendar has 10+ national holiday days a year; too few and 1 Jan dominates
        for m, day in ((2, 8), (2, 9), (3, 25), (4, 14), (5, 24), (6, 12), (7, 10), (9, 9),
                       (10, 9), (11, 2), (12, 6), (12, 23), (12, 26), (12, 31)):
            rows.append((date(y, m, day), "Holiday", "National", "Ecuador",
                         f"Feriado demo {m:02d}-{day:02d}", False))
    rows.append((EARTHQUAKE, "Event", "National", "Ecuador", "Terremoto Manabi", False))
    return sorted(rows)


def make_promo(rng, store, family, d):
    _, prob, items = FAMILIES[family]
    n = rng.randint(1, 2 * items) if rng.random() < prob else 0
    if (store == 3 and d < STORE3_OPENS) or (store, family) == NEVER_SOLD:
        return 0
    if family == "BOOKS" and BOOKS_GAP[0] <= d <= BOOKS_GAP[1]:
        return 0
    if (d.month, d.day) == (1, 1):
        return 0
    if (store, d) == PROMO_GAP:
        return 0
    if (store, family, d) == PROMO_OUTLIER:
        return 8 * items
    if (store, family, d) == PROMO_ZERO_SALES:
        return 1
    return n


def make_sales(rng, store, family, d, promo, holidays):
    city, state, _, _, size = STORES[store]
    base, _, items = FAMILIES[family]
    mu = base * size * WEEKDAY[d.weekday()] * (1 + 0.08 * (d - START).days / 365)
    noise = math.exp(rng.gauss(0, 0.12))
    closed = ((d.month, d.day) == (1, 1)
              or (store == 3 and d < STORE3_OPENS)
              or (store, family) == NEVER_SOLD
              or (store, family, d) == PROMO_ZERO_SALES
              or (family == "BOOKS" and BOOKS_GAP[0] <= d <= BOOKS_GAP[1]))
    if closed:
        return 0
    mu *= 1 + 0.3 * min(promo / (2 * items), 2)
    if (d, "National") in holidays:
        mu *= 1.3
    if (d, city) in holidays or (d, state) in holidays:
        mu *= 1.15
    if d.day in (1, 16):                                   # day after payday
        mu *= 1.12
    if EARTHQUAKE <= d < EARTHQUAKE + timedelta(days=28):
        mu *= 1.6 if state == "Manabi" else 1.12
    if family.startswith("SCHOOL") and d.month == 8:
        mu *= 6
    return max(0, round(mu * noise))


def main():
    ap = argparse.ArgumentParser(description="Generate synthetic demo CSVs")
    ap.add_argument("--out", type=Path, default=ROOT / "data" / "sample")
    out = ap.parse_args().out.resolve()
    if out == (ROOT / "data" / "raw").resolve():
        ap.error("refusing to write to data/raw: it holds the real Kaggle files")
    out.mkdir(parents=True, exist_ok=True)

    def write(name, header, rows):
        with open(out / name, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(header)
            w.writerows(rows)
        print(f"  {name:<24}{len(rows):>7,} rows")

    rng = random.Random(42)
    hol = make_holidays()
    active = {(d, "National" if loc == "National" else name)
              for d, kind, loc, name, _, moved in hol
              if kind != "Event" and not moved}
    train, test, trans, oil, price = [], [], [], [], 48.0
    d = START
    while d <= TEST_END:
        if d.weekday() < 5:                                # market closed on weekends
            price = min(65, max(30, price + rng.gauss(0, 0.8)))
            missing = (d.month, d.day) in ((1, 1), (7, 4), (12, 25)) or rng.random() < 0.03
            oil.append((d, "" if missing else f"{price:.2f}"))
        if (d.month, d.day) != (12, 25):
            for store in STORES:
                total = 0
                for family in FAMILIES:
                    promo = make_promo(rng, store, family, d)
                    if d <= TRAIN_END:
                        units = make_sales(rng, store, family, d, promo, active)
                        total += units
                        train.append((len(train), d, store, family, float(units), promo))
                    else:
                        test.append((len(train) + len(test), d, store, family, promo))
                if total:
                    trans.append((d, store, max(1, round(total / 4))))
        d += timedelta(days=1)

    print(f"Synthetic data -> {out}")
    write("stores.csv", ["store_nbr", "city", "state", "type", "cluster"],
          [(k, *v[:4]) for k, v in STORES.items()])
    write("train.csv", ["id", "date", "store_nbr", "family", "sales", "onpromotion"], train)
    write("test.csv", ["id", "date", "store_nbr", "family", "onpromotion"], test)
    write("transactions.csv", ["date", "store_nbr", "transactions"], trans)
    write("oil.csv", ["date", "dcoilwtico"], oil)
    write("holidays_events.csv",
          ["date", "type", "locale", "locale_name", "description", "transferred"], hol)
    write("sample_submission.csv", ["id", "sales"], [(r[0], 0.0) for r in test])


if __name__ == "__main__":
    main()
