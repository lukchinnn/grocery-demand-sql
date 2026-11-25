# grocery-demand-sql

## หมายเหตุการออกแบบ schema

### PRIMARY KEY ของตาราง `holidays_events`

ตารางนี้ใช้ **`PRIMARY KEY (date, locale_name, description)`** (composite key)

ไม่มีคอลัมน์ใดคอลัมน์เดียวที่ระบุแถวได้ไม่ซ้ำ เพราะ **วันเดียวกันมีได้หลายเหตุการณ์** เช่น หลายเมืองฉลองวันก่อตั้งพร้อมกัน
หรือวันหยุดระดับประเทศที่มีทั้งวันหยุดชดเชย (Bridge) และวันหยุดเพิ่มเติม (Additional) ในวันเดียวกัน
ข้อมูลแบบนี้เป็นเรื่องปกติ ไม่ใช่ข้อมูลผิด จึงต้องใช้หลายคอลัมน์รวมกันเป็นคีย์

ทดสอบกับ `holidays_events.csv` แล้ว: โหลดได้ครบ 350 แถว ไม่มีคีย์ซ้ำ
ข้อดีอีกอย่างคือ ถ้าเผลอรัน `02_load.sql` ซ้ำ `COPY` จะ error แทนที่จะโหลดข้อมูลซ้ำเข้าไปเงียบ ๆ

### ทำไมใส่ `PRIMARY KEY (date)` ไม่ได้

PRIMARY KEY บังคับให้ค่า `date` ไม่ซ้ำกันเลย แต่ข้อมูลจริงมี **31 วัน (จากทั้งหมด 312 วัน) ที่มีมากกว่า 1 แถว** เช่น

```
2012-06-25,Holiday,Regional,Imbabura,Provincializacion de Imbabura,False
2012-06-25,Holiday,Local,Latacunga,Cantonizacion de Latacunga,False
2012-06-25,Holiday,Local,Machala,Fundacion de Machala,False
2012-12-24,Bridge,National,Ecuador,Puente Navidad,False
2012-12-24,Additional,National,Ecuador,Navidad-1,False
```

ถ้าใส่ `PRIMARY KEY (date)` คำสั่ง `COPY` ใน `sql/02_load.sql` จะหยุดทันทีด้วย error
`duplicate key value violates unique constraint` และตารางจะไม่มีข้อมูลเลย

`(date, locale_name)` ก็ใช้เป็นคีย์ไม่ได้เช่นกัน เพราะยังซ้ำอยู่ 7 คู่ เช่น `2012-12-24` + `Ecuador`

**คีย์ที่เลือกและทางเลือกอื่น**

- `PRIMARY KEY (date, locale_name, description)` ← ใช้แบบนี้ ไม่ซ้ำกันเลยในข้อมูลชุดปัจจุบัน
- หรือเพิ่ม surrogate key `id BIGSERIAL PRIMARY KEY` (ต้องแก้ `COPY` ให้ระบุรายชื่อคอลัมน์ด้วย)

**ข้อควรระวังตอน JOIN:** เมื่อ join `sales` กับ `holidays_events` ด้วย `date` อย่างเดียว แถวยอดขายอาจถูกนับซ้ำ
ในวันที่มีหลายเหตุการณ์ ควรกรองด้วย `locale` / `locale_name` ให้ตรงกับเมืองของสาขาก่อน หรือรวมเป็น 1 แถวต่อวันก่อน join
