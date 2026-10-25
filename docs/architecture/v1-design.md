# V1 Architecture & Design Document

**Status:** Completed (Week 3, Day 7)  
**Objective:** Deliver simulated Order & Delivery DB (Source 1), Landing Raw Layer (`raw.orders`), and establish technical foundations for idempotent ingestion in Week 4.

---

## 1. Mục tiêu V1 & Bối cảnh kinh doanh (Business Context)

### 1.1 Mục tiêu phiên bản V1
- Xây dựng hệ thống cơ sở dữ liệu vận hành mô phỏng (OLTP - Source 1) đại diện cho hệ thống quản lý đơn hàng của doanh nghiệp giao hàng chặng cuối (last-mile delivery).
- Thiết lập tầng dữ liệu thô (**Raw Layer** - `raw.orders`) để hứng dữ liệu an toàn, trung thực, đóng vai trò làm vùng đệm cho các pipeline biến đổi tiếp theo.
- Chuẩn bị đầy đủ cơ chế đánh dấu dữ liệu (metadata auditing, watermark index, primary key) làm nền tảng cho pipeline trích xuất gia tăng (incremental load) và chống trùng (idempotency) ở Tuần 4.

### 1.2 Vì sao không phân tích trực tiếp trên Database vận hành (OLTP)?
Trong thực tế doanh nghiệp, việc chạy các truy vấn phân tích hoặc báo cáo BI trực tiếp trên cơ sở dữ liệu vận hành là điều cấm kỵ vì các lý do cốt lõi sau:
1. **Cạnh tranh tài nguyên & Nguy cơ Lock Contention:** Các truy vấn phân tích (OLAP) thường quét số lượng bản ghi lớn (`SCAN`, `GROUP BY`, `JOIN` nhiều bảng, tính toán aggregations) tiêu tốn rất nhiều CPU, RAM và I/O. Nếu chạy trực tiếp trên OLTP, chúng có thể gây nghẽn kết nối, lock bảng/dòng, làm chậm hoặc sập hệ thống nhận và xử lý đơn hàng của tài xế và khách hàng.
2. **Khác biệt về mô hình dữ liệu (3NF vs. Star Schema):** DB vận hành được chuẩn hóa cao (3NF) để tối ưu cho tốc độ ghi/cập nhật từng giao dịch đơn lẻ (`INSERT`, `UPDATE`). Cấu trúc này rất phức tạp và không hiệu quả khi phân tích các chỉ số tổng thể như OTIF (On-Time In-Full), chi phí trung bình trên đơn.
3. **Mất dấu lịch sử thay đổi (Current State vs. Historical Lineage):** OLTP chỉ quan tâm đến trạng thái hiện tại của đơn hàng (ví dụ: đơn đổi trạng thái từ `ASSIGNED` sang `DELIVERED`, tài xế đổi khu vực hoạt động thì dòng cũ bị ghi đè). Phân tích dữ liệu cần giữ nguyên lịch sử theo thời gian (point-in-time analysis, SCD Type 2) để trả lời các câu hỏi như: *"Vào thời điểm giao đơn, tài xế đang thuộc khu vực nào?"*.
4. **Thiếu dấu vết kiểm toán (Auditability) & Tái lập (Replayability):** Tầng Raw lưu trữ dữ liệu thô kèm metadata nạp (`_ingested_at`, `_batch_id`). Khi logic làm sạch hoặc công thức kinh doanh downstream có lỗi hoặc thay đổi, kỹ sư dữ liệu có thể chạy lại (replay) toàn bộ pipeline từ tầng Raw mà không cần làm phiền hay trích xuất lại từ hệ thống nguồn.

---

## 2. Mô hình dữ liệu Source & Raw

### 2.1 Entity Relationship Diagram (ERD) — Source OLTP

```mermaid
erDiagram
    ZONES ||--o{ DRIVERS : "assigns (current_zone_id)"
    ZONES ||--o{ ORDERS : "located_in (zone_id)"
    CUSTOMERS ||--o{ ORDERS : "places (customer_id)"
    DRIVERS ||--o{ ORDERS : "delivers (driver_id)"

    ZONES {
        int zone_id PK
        text zone_name UK
        text city
        numeric area_km2
    }

    CUSTOMERS {
        int customer_id PK
        text customer_name
        text phone
        timestamp created_at
    }

    DRIVERS {
        int driver_id PK
        text driver_name
        date hire_date
        int current_zone_id FK
        boolean is_active
    }

    ORDERS {
        bigint order_id PK
        int customer_id FK
        int driver_id FK "nullable"
        int zone_id FK
        timestamp pickup_time "nullable"
        timestamp promised_time
        timestamp delivered_time "nullable"
        text status
        numeric delivery_fee
        timestamp created_at
        timestamp updated_at
    }
```

### 2.2 Chi tiết các bảng Source (`source`)
1. **`source.zones` (Reference Data):** 12 khu vực tại TP.HCM. Ràng buộc `zone_name UNIQUE`, `area_km2 > 0`.
2. **`source.customers` (Master Data):** 20,000 khách hàng với họ tên và số điện thoại.
3. **`source.drivers` (Master Data):** 80 tài xế; `current_zone_id` tham chiếu `source.zones(zone_id)`; `is_active` mặc định `TRUE`.
4. **`source.orders` (Transactional OLTP Data):** 100,000 đơn hàng. Ràng buộc toàn vẹn nghiêm ngặt:
   - Khóa ngoại tham chiếu `customers`, `zones`, `drivers`.
   - `CHECK (status IN ('CREATED', 'ASSIGNED', 'PICKED_UP', 'IN_TRANSIT', 'DELIVERED', 'FAILED', 'CANCELLED'))`.
   - `CHECK (delivery_fee >= 0)`.
   - B-Tree index trên `updated_at`, `customer_id`, `driver_id`, `zone_id`.
   - Trigger `trg_orders_updated_at` tự động cập nhật `updated_at = now()` khi có lệnh UPDATE.

### 2.3 Chi tiết bảng Raw (`raw.orders`)
Bảng `raw.orders` là vùng hạ cánh trung thực (high-fidelity landing table) với nguyên tắc **"dễ tính" (unconstrained)**:
- **Cấu trúc cột nghiệp vụ:** Giữ nguyên tên và kiểu dữ liệu tương ứng với `source.orders` (`order_id`, `customer_id`, `driver_id`, `zone_id`, `pickup_time`, `promised_time`, `delivered_time`, `status`, `delivery_fee`, `created_at`, `updated_at`).
- **Không có khóa ngoại (No Foreign Keys):** Không ràng buộc tham chiếu sang `zones`, `drivers` hay `customers`, cho phép nạp đơn hàng độc lập mà không bị chặn nếu bảng danh mục nạp chậm.
- **Không có CHECK constraint:** Cột `status` và `delivery_fee` nhận bất kỳ giá trị nào (kể cả âm hoặc giá trị sai chuẩn).
- **Cột nghiệp vụ cho phép NULL:** Chấp nhận các bản ghi thiếu dữ liệu hoặc bị lỗi từ nguồn.
- **Khóa chính & Chống trùng:** `order_id BIGINT PRIMARY KEY` phục vụ chiến lược **Upsert** ở tuần 4, bảo đảm không bị nhân bản dữ liệu khi chạy lại pipeline hoặc khi dùng cửa sổ overlap.
- **Index hỗ trợ:**
  - `idx_raw_orders_updated_at`: Hỗ trợ đọc gia tăng theo watermark khi transform sang Staging.
  - `idx_raw_orders_batch_id`: Hỗ trợ truy vấn và quản lý theo từng batch nạp.

### 2.4 Ý nghĩa ba cột Metadata
Mỗi bản ghi trong `raw.orders` được bổ sung 3 trường kiểm toán kỹ thuật:
| Tên cột | Kiểu dữ liệu | Giá trị mặc định | Mục đích sử dụng |
|---|---|---|---|
| `_ingested_at` | `TIMESTAMP` | `now()` | Ghi nhận thời điểm chính xác bản ghi được đưa vào hệ sinh thái dữ liệu (độc lập với thời gian nghiệp vụ của đơn). Phục vụ SLA kiểm toán và debug trễ đường truyền. |
| `_batch_id` | `TEXT` | `NULL` | Định danh phiên chạy pipeline (ví dụ UUID hoặc `batch_YYYYMMDD_HHMMSS`). Cho phép truy vết từng dòng dữ liệu đến từ lần nạp nào của orchestrator, hỗ trợ cô lập hoặc rollback khi có sự cố. |
| `_source_system` | `TEXT` | `'orders_db'` | Định danh hệ thống nguồn phát sinh dữ liệu. Đảm bảo tính nhất quán khi nền tảng tích hợp thêm các nguồn khác (Weather API, GPS, Driver Schedule). |

---

## 3. Nguồn dữ liệu giả lập (Synthetic Source Data)

### 3.1 Quy mô dữ liệu (Scale)
- **12 khu vực (`source.zones`):** 9 quận nội thành (Quận 1, 3, 5, 7, 10, Bình Thạnh, Phú Nhuận, Gò Vấp, Tân Bình) và 3 quận/huyện ngoại thành diện tích rộng (Thủ Đức, Bình Tân, Quận 12).
- **80 tài xế (`source.drivers`):** ~90% trạng thái `is_active = TRUE`.
- **20,000 khách hàng (`source.customers`):** Họ tên tiếng Việt và số điện thoại chân thực.
- **100,000 đơn hàng (`source.orders`):** Trải dài trong 90 ngày (từ 2026-07-01 đến 2026-09-28).

### 3.2 Quy ước thời gian
- Mọi trường `TIMESTAMP` được quy ước là **giờ Việt Nam (UTC+7)**, dạng naive timestamp (không timezone offset).
- Dữ liệu lịch sử mang tính tất định (deterministic), không dùng `now()` động trong code sinh dữ liệu để đảm bảo tính tái lập 100% qua random seed = 42.

### 3.3 Các quy luật vận hành thực tế được mô phỏng
1. **Giờ cao điểm (Peak Hours):** Tập trung vào 11:00–12:59 (trưa) và 18:00–19:59 (tối). Tỷ lệ giao trễ tăng thêm **8%** so với giờ thấp điểm.
2. **Đặc thù khu vực (Zone Delays):** Các quận nội thành nhỏ có tỷ lệ trễ thấp (+0% đến +1%); các quận ngoại thành rộng (Thủ Đức, Bình Tân, Q12) có tỷ lệ trễ cao hơn (+6% đến +7%).
3. **Điều phối tài xế:** 90% đơn được giao bởi tài xế thuộc zone; 10% hỗ trợ chéo từ zone lân cận.
4. **Đơn hàng đang xử lý (In-flight Orders):** Khoảng 40% đơn hàng trong 24 giờ cuối cùng của chu kỳ 90 ngày ở trạng thái dở dang (`CREATED`, `ASSIGNED`, `PICKED_UP`, `IN_TRANSIT`), có `delivered_time = NULL` hoàn toàn hợp lệ theo nghiệp vụ.

### 3.4 Danh mục lỗi cài cắm có chủ đích (Intentional Defects)
Để kiểm thử năng lực phát hiện lỗi của tầng Data Quality (V6), dữ liệu được cài cắm 7 loại lỗi với tỷ lệ và số lượng cố định:

| Mã lỗi | Mô tả nghiệp vụ | Tỷ lệ (%) | Số lượng dòng |
|---|---|---|---|
| `DELIVERED_NO_TIME` | Trạng thái `DELIVERED` nhưng `delivered_time` bị NULL | 2.0% | 2,000 |
| `DELIVERED_BEFORE_PICKUP` | `delivered_time` sớm hơn `pickup_time` (bất logic vật lý) | 1.0% | 1,000 |
| `STATUS_TIME_MISMATCH` | Trạng thái `FAILED`/`CANCELLED` nhưng lại có `delivered_time` | 0.5% | 500 |
| `DRIVER_MISSING` | Trạng thái `DELIVERED` nhưng `driver_id` bị NULL | 1.0% | 1,000 |
| `FEE_MISSING` | `delivery_fee` bị NULL | 2.0% | 2,000 |
| `LATE_UPDATED` | `updated_at` trễ từ 1–5 ngày so với `delivered_time` (mô phỏng cập nhật trễ) | 3.0% | 3,000 |
| `DUPLICATE_CUSTOMER` | Trùng lặp thông tin khách hàng (cùng tên, số điện thoại nhưng khác ID) | 1.0% | 200 |

*Quy tắc cô lập lỗi:* Mỗi đơn hàng chỉ nhận tối đa 1 lỗi; việc tiêm lỗi thực hiện trên RAM trước khi INSERT để không kích hoạt trigger `updated_at`.

---

## 4. Quy trình trích xuất và nạp (Source $\to$ Ingestion $\to$ Raw)

```mermaid
flowchart LR
    subgraph Source ["OLTP (source schema)"]
        S_ORD["source.orders<br/>• B-Tree index on updated_at<br/>• Strict Constraints & FKs"]
    end

    subgraph Ingestion ["Ingestion Pipeline (Tuần 4)"]
        EXT["Watermark Extractor<br/>WHERE updated_at >= :watermark - :overlap_window"]
        ENRICH["Metadata Enrichment<br/>Attach _ingested_at, _batch_id, _source_system"]
    end

    subgraph Raw ["Raw Layer (raw schema)"]
        R_ORD["raw.orders<br/>• PK: order_id (Upsert target)<br/>• Unconstrained: accepts dirty data<br/>• Index on updated_at & _batch_id"]
    end

    S_ORD -->|Batch / Micro-batch| EXT
    EXT --> ENRICH
    ENRICH -->|INSERT ... ON CONFLICT (order_id) DO UPDATE| R_ORD
```

### 4.1 Cơ chế chống trùng (Idempotency)
- Pipeline áp dụng cơ chế **Upsert** dựa trên khóa chính `order_id`.
- Khi chạy lại một batch hoặc khi trích xuất với cửa sổ trượt (overlap lookback window ví dụ 15 phút), bản ghi đã tồn tại sẽ được cập nhật lại trạng thái mới nhất và cập nhật `_ingested_at`, không sinh ra các dòng trùng lặp rác.

---

## 5. Các hạn chế đã biết (Known Limitations)

1. **Phạm vi V1 chỉ có `raw.orders`:** Các bảng danh mục (`zones`, `customers`, `drivers`) chưa được nạp vào Raw ở V1. Chúng sẽ được nạp ở V3 khi triển khai các chiều phân tích (Dimension tables).
2. **Phân bổ đơn hàng theo khách hàng:** Tạm thời phân bổ ngẫu nhiên đều, chưa mô phỏng quy luật Pareto (20% khách hàng VIP tạo ra 80% đơn hàng).
3. **Cơ chế CDC:** Hiện tại sử dụng Batch Incremental dựa trên watermark `updated_at`, chưa dùng Change Data Capture (CDC) thời gian thực qua PostgreSQL WAL (Debezium/Kafka).
4. **Phát hiện xóa cứng (Hard Deletes):** Nếu hệ thống nguồn thực hiện `DELETE` cứng một dòng dữ liệu, cơ chế incremental watermark sẽ không nhận diện được; cần full scan định kỳ hoặc soft delete (`is_deleted`) để khắc phục ở các phiên bản sau.
