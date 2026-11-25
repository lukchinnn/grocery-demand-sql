COPY stores          FROM '/data/raw/stores.csv'          WITH (FORMAT csv, HEADER true);
COPY sales           FROM '/data/raw/train.csv'           WITH (FORMAT csv, HEADER true);
COPY transactions    FROM '/data/raw/transactions.csv'    WITH (FORMAT csv, HEADER true);
COPY oil             FROM '/data/raw/oil.csv'             WITH (FORMAT csv, HEADER true);
COPY holidays_events FROM '/data/raw/holidays_events.csv' WITH (FORMAT csv, HEADER true);