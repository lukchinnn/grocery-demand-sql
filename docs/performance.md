# Performance: Index และ Materialized View

## สรุปสั้น (ตัวเลขสำหรับ resume)

| สิ่งที่ทำ | ก่อน | หลัง | เร็วขึ้น |
|---|---|---|---|
| Composite index `(store_nbr, family, date)` บน `sales` 3 ล้านแถว | 34.8 ms (Parallel Seq Scan) | **0.145 ms** (Bitmap Index Scan) | **~240 เท่า** |
| Materialized view ยอดขายรายวันต่อสาขา: query 22 (วันในสัปดาห์ × ประเภทสาขา) | 222 ms | **29 ms** | **~7.5 เท่า** |
| Materialized view: quality check 3 (หาวันที่สาขาเปิด) | 138 ms | **6.8 ms** | **~20 เท่า** |

> ตัวอย่างประโยคใน resume:
> *"Reduced point-lookup latency on a 3M-row sales table from 34.8 ms to 0.15 ms (~240×) by designing a
> composite B-tree index ordered by equality-then-range columns; cut analytical query time 7–20× with a
> materialized daily store-level aggregate (3.0M → 91K rows)."*

**สภาพแวดล้อมการวัด:** PostgreSQL 16.16 ใน Docker บนเครื่อง local (16 cores, RAM 14 GB, `shared_buffers = 128MB`)
ทุกตัวเลขคือ **median ของ 9 รอบ** (MV ใช้ 7 รอบ) หลังรัน warm-up 1 รอบ (cache อุ่นแล้ว) วัดด้วย `EXPLAIN ANALYZE`
ค่า Execution Time ก่อน `VACUUM ANALYZE sales` ทุกครั้ง แต่ละสถานการณ์ index รันใน `BEGIN ... ROLLBACK` จึงไม่กระทบ database จริง

---

## Query ที่ใช้วัด

"ยอดขายรายวันของสาขา 44 หมวด GROCERY I ปี 2016" คืนผล 365 แถว จากทั้งหมด 3,000,888 แถว (0.01%)

```sql
EXPLAIN ANALYZE
SELECT date, sales FROM sales
WHERE store_nbr = 44 AND family = 'GROCERY I'
  AND date BETWEEN '2016-01-01' AND '2016-12-31';
```

> หมายเหตุ: ตาราง `sales` มี `UNIQUE (date, store_nbr, family)` อยู่แล้วตั้งแต่ใน schema ซึ่ง PostgreSQL
> สร้าง index ลำดับ `(date, store_nbr, family)` ให้อัตโนมัติ ดังนั้นตอนวัด "ก่อนใส่ index" จึงต้อง
> `DROP CONSTRAINT` ชั่วคราวใน transaction แล้ว `ROLLBACK` ไม่อย่างนั้นจะไม่ได้ Seq Scan

---

## 1. ก่อนใส่ index → Seq Scan

```
Gather  (actual time=32.732..53.358 rows=365 loops=1)
  Workers Launched: 2
  Buffers: shared hit=224 read=27581
  ->  Parallel Seq Scan on sales  (actual time=31.404..50.605 rows=122 loops=3)
        Filter: ((date >= '2016-01-01') AND (date <= '2016-12-31') AND (store_nbr = 44) AND (family = 'GROCERY I'))
        Rows Removed by Filter: 1000174
Execution Time: 53.394 ms
```

**Median 34.8 ms** (รอบแรกที่ต้องอ่านจาก disk 53 ms)

- ไม่มี index ให้ใช้ PostgreSQL จึงต้องอ่าน**ทุกแถว** (27,805 pages ≈ 217 MB) แล้วกรองทิ้ง
- `Rows Removed by Filter: 1000174` × 3 workers = ทิ้งไปเกือบ 3 ล้านแถว เพื่อเก็บไว้แค่ 365 แถว
- ใช้ 2 worker ช่วยกันอ่าน (Parallel) ก็ยังช้า เพราะงานหลักคืออ่านทั้งตาราง

## 2–3. สร้าง index `(store_nbr, family, date)` → ใช้ index

```sql
CREATE INDEX idx_sales_store_family_date ON sales (store_nbr, family, date);
```

```
Bitmap Heap Scan on sales  (actual time=0.056..0.240 rows=365 loops=1)
  Recheck Cond: ((store_nbr = 44) AND (family = 'GROCERY I') AND (date >= '2016-01-01') AND (date <= '2016-12-31'))
  Heap Blocks: exact=365
  Buffers: shared hit=369
  ->  Bitmap Index Scan on idx_sales_store_family_date  (actual time=0.033..0.033 rows=365 loops=1)
        Index Cond: ((store_nbr = 44) AND (family = 'GROCERY I') AND (date >= '2016-01-01') AND (date <= '2016-12-31'))
        Buffers: shared hit=4
Execution Time: 0.258 ms
```

**Median 0.145 ms** เร็วขึ้น **~240 เท่า** และอ่านแค่ 369 pages แทน 27,805 (น้อยกว่า ~75 เท่า)

**ทำไมได้ Bitmap Index Scan ไม่ใช่ Index Scan:** ทั้งสองแบบคือ "ใช้ index" เหมือนกัน ต่างกันที่วิธีไปอ่านตาราง
ข้อมูลถูกโหลดเรียงตามวันที่ ยอดขาย 365 วันของสาขา 44 จึงกระจายอยู่ใน 365 pages คนละที่ (`Heap Blocks: exact=365`)
Bitmap scan รวบรวมตำแหน่ง page ทั้งหมดจาก index ก่อน แล้วเรียงอ่านตามลำดับบน disk ซึ่งคุ้มกว่า
การกระโดดไปมาทีละแถวเมื่อต้องอ่านหลายร้อย pages planner จึงเลือกแบบนี้เอง

ขนาด index: 114 MB (ตาราง 217 MB) คือต้นทุนที่แลกมา และทำให้ `INSERT` ช้าลงเล็กน้อยเพราะต้องอัปเดต index เพิ่ม

## 4. สลับลำดับคอลัมน์เป็น `(date, store_nbr, family)`

```
Index Scan using idx_sales_date_store_family on sales  (actual time=0.012..9.278 rows=365 loops=1)
  Index Cond: ((date >= '2016-01-01') AND (date <= '2016-12-31') AND (store_nbr = 44) AND (family = 'GROCERY I'))
  Buffers: shared hit=3500
Execution Time: 9.297 ms
```

**Median 7.9 ms** ยังเร็วกว่าไม่มี index (~4.4 เท่า) แต่ช้ากว่าลำดับ `(store_nbr, family, date)` **~55 เท่า**
และอ่าน 3,500 pages แทน 4 pages ใน index

### ทำไมลำดับคอลัมน์มีผล

B-tree index เรียงข้อมูลตามคอลัมน์แรกก่อน ถ้าคอลัมน์แรกเท่ากันค่อยเรียงตามคอลัมน์ที่สอง และต่อไปเรื่อย ๆ
เหมือนสมุดโทรศัพท์ที่เรียงตาม "นามสกุล → ชื่อ"

**`(store_nbr, family, date)`** แถวที่ต้องการอยู่**ติดกันเป็นก้อนเดียว** ใน index:

```
... | 44, GROCERY I, 2015-12-31 | 44, GROCERY I, 2016-01-01 ... 44, GROCERY I, 2016-12-31 | 44, GROCERY I, 2017-01-01 | ...
                                 ^ กระโดดมาตรงนี้                    อ่านต่อกันจนจบ ^
```

PostgreSQL กระโดดไปที่ `(44, 'GROCERY I', '2016-01-01')` ทันที แล้วอ่านต่อกัน 365 รายการ จบ
ใช้ index แค่ 4 pages

**`(date, store_nbr, family)`** แถวที่ต้องการ**กระจาย**อยู่ทั่วทั้งปี:

```
2016-01-01, 1, AUTOMOTIVE | ... | 2016-01-01, 44, GROCERY I ✓ | ... 1,782 รายการ/วัน ... | 2016-01-02, 1, AUTOMOTIVE | ...
```

เงื่อนไข `date BETWEEN` เป็นช่วง (range) PostgreSQL จึงใช้ได้แค่จำกัดว่าเริ่มที่ 2016-01-01 และจบที่ 2016-12-31
แต่ต้อง**ไล่อ่านทุกรายการของปี 2016** (54 สาขา × 33 หมวด × 366 วัน ≈ 650,000 รายการ) แล้วเช็ก
`store_nbr` / `family` ทีละรายการ เก็บไว้แค่ 365 (1 ใน 1,782)

**กฎที่ได้:** คอลัมน์ที่กรองด้วย `=` ให้ไว้**หน้า** คอลัมน์ที่กรองด้วย**ช่วง** (`BETWEEN`, `<`, `>`) ให้ไว้**ท้าย**
เพราะหลังเจอคอลัมน์ที่เป็นช่วงแล้ว คอลัมน์ถัดไปใน index จะช่วยจำกัดขอบเขตการอ่านไม่ได้อีก

### ผลรวมทุกสถานการณ์

| Index | Plan | Buffers | Median |
|---|---|---|---|
| ไม่มี | Parallel Seq Scan | 27,805 | 34.8 ms |
| `(date, store_nbr, family)` | Index Scan | 3,500 | 7.9 ms |
| `(store_nbr, family, date)` | Bitmap Index Scan | 369 | **0.145 ms** |
| มีทั้งสองตัว (สภาพจริงหลังสร้าง) | planner เลือก `(store_nbr, family, date)` เอง | 369 | 0.155 ms |

สถานะ database ตอนนี้: เก็บ index ทั้งสองตัวไว้ `(date, store_nbr, family)` ต้องอยู่เพราะเป็นของ UNIQUE constraint
ที่กันข้อมูลซ้ำ ส่วน `idx_sales_store_family_date` สร้างจาก `sql/30_indexes.sql`

---

## เพิ่มเติม: Materialized View ยอดขายรายวันต่อสาขา

ไฟล์: `sql/31_mv_store_daily_sales.sql`

query วิเคราะห์หลายตัว (22, 25, 10 ข้อ 3) เริ่มด้วยการรวม 33 หมวดเป็น "1 แถวต่อสาขาต่อวัน" ซึ่งต้องอ่าน
และ `GROUP BY` ข้อมูล 3 ล้านแถวทุกครั้งที่รัน `mv_store_daily_sales` คำนวณผลนั้นเก็บเป็นตารางจริงไว้ครั้งเดียว

| | `sales` | `mv_store_daily_sales` |
|---|---|---|
| จำนวนแถว | 3,000,888 | 90,936 (เล็กกว่า 33 เท่า) |
| ขนาด | 423 MB (รวม index) | 8 MB |

คอลัมน์: `store_nbr, date, total_sales, items_on_promotion, families_with_sales, is_open`
(`is_open = FALSE` คือช่วงก่อนสาขาเปิด 6,729 แถว ตัดออกได้ด้วย `WHERE is_open` ไม่ต้องเขียน CTE หาวันเปิดเองทุกครั้ง)

| Query | อ่านจาก `sales` | อ่านจาก MV | เร็วขึ้น | ผลลัพธ์ |
|---|---|---|---|---|
| 22 วันในสัปดาห์ × ประเภทสาขา | 222 ms | 29 ms | ~7.5 เท่า | ตรงกันทุกแถว |
| 10 ข้อ 3 สาขาที่เปิดทีหลัง | 138 ms | 6.8 ms | ~20 เท่า | ตรงกันทุกแถว |

### ข้อแลกเปลี่ยน (จุดที่ควรพูดในสัมภาษณ์)

- **ข้อมูลไม่สดอัตโนมัติ** MV คือ snapshot ณ ตอนสร้าง ต้องสั่ง refresh หลังโหลดข้อมูลใหม่
  ```sql
  REFRESH MATERIALIZED VIEW CONCURRENTLY mv_store_daily_sales;
  ```
  `CONCURRENTLY` ทำให้ระหว่าง refresh ยังอ่าน MV ได้ แต่ต้องมี UNIQUE index (`store_nbr, date`) ซึ่งสร้างไว้แล้ว
  refresh ทั้งก้อนใช้เวลาประมาณ 1 วินาทีกับข้อมูลชุดนี้
- **เหมาะกับงานวิเคราะห์/รายงาน** ที่ข้อมูลเปลี่ยนเป็นรอบ (รายวัน) ไม่เหมาะกับข้อมูลที่ต้องเห็นทันทีที่ insert
- **ใช้ได้เฉพาะระดับที่สรุปไว้** ถ้าต้องการแยกหมวดสินค้าต้องกลับไปอ่าน `sales` หรือสร้าง MV อีกตัว
- เทียบกับ index: index ทำให้**หาแถวเจอเร็ว** แต่ยังต้องรวม (aggregate) เองทุกครั้ง ส่วน MV **คำนวณผลรวมไว้ล่วงหน้า**
  จึงช่วย query ที่ต้อง scan + GROUP BY ข้อมูลจำนวนมาก ซึ่ง index ช่วยได้น้อย

---

## วิธีรันซ้ำ

```bash
docker exec -i grocery-demand-sql-db-1 psql -U grocery -d grocery < sql/30_indexes.sql
docker exec -i grocery-demand-sql-db-1 psql -U grocery -d grocery < sql/31_mv_store_daily_sales.sql
```

วัดแบบไม่มี index โดยไม่กระทบข้อมูลจริง:

```sql
BEGIN;
ALTER TABLE sales DROP CONSTRAINT sales_date_store_nbr_family_key;
DROP INDEX IF EXISTS idx_sales_store_family_date;
EXPLAIN (ANALYZE, BUFFERS)
SELECT date, sales FROM sales
WHERE store_nbr = 44 AND family = 'GROCERY I'
  AND date BETWEEN '2016-01-01' AND '2016-12-31';
ROLLBACK;
```

ตัวเลขเวลาจะต่างไปตามเครื่อง สิ่งที่ควรคงที่คือ**ชนิดของ plan** และ**จำนวน buffers**
