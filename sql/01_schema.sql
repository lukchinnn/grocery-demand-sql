CREATE TABLE stores (
    store_nbr  INTEGER PRIMARY KEY,
    city       TEXT NOT NULL,
    state      TEXT NOT NULL,
    type       TEXT NOT NULL,
    cluster    INTEGER NOT NULL
);

CREATE TABLE sales (
    id          BIGINT PRIMARY KEY,
    date        DATE NOT NULL,
    store_nbr   INTEGER NOT NULL REFERENCES stores(store_nbr),
    family      TEXT NOT NULL,
    sales       DOUBLE PRECISION NOT NULL,
    onpromotion INTEGER NOT NULL,
    UNIQUE (date, store_nbr, family)   -- 1 แถวต่อวัน ต่อสาขา ต่อหมวด
);

CREATE TABLE transactions (
    date         DATE NOT NULL,
    store_nbr    INTEGER NOT NULL REFERENCES stores(store_nbr),
    transactions INTEGER NOT NULL,
    PRIMARY KEY (date, store_nbr)
);

CREATE TABLE oil (
    date       DATE PRIMARY KEY,
    dcoilwtico DOUBLE PRECISION          -- อนุญาตให้เป็น NULL เพราะบางวันไม่มีราคา
);

CREATE TABLE holidays_events (
    date        DATE NOT NULL,
    type        TEXT NOT NULL,
    locale      TEXT NOT NULL,
    locale_name TEXT NOT NULL,
    description TEXT NOT NULL,
    transferred BOOLEAN NOT NULL,
    PRIMARY KEY (date, locale_name, description)  -- 1 วันมีได้หลายเทศกาล จึงใช้ date อย่างเดียวไม่ได้
);