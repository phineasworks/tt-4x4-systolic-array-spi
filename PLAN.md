# PLAN.md — 4×4 版本：與 2×2 設計的差異

本設計沿用 2×2 版本 [phineasworks/tt-systolic-array](https://github.com/phineasworks/tt-systolic-array) 的 [PLAN.md](https://github.com/phineasworks/tt-systolic-array/blob/main/PLAN.md) 的架構（SPI 協定、狀態機、精度可切換乘法器、放棄判斷、MISO 高阻抗等），
只把陣列大小改成 4×4。以下只列出不同之處；未提到的部分與 2×2 版本相同。

---

## 1. 參數化

RTL 以陣列大小 `N` 參數化（`frame_ctrl`、`input_stager`、`systolic_array`），頂層設定 `N = 4`。
K（共用維度）固定等於 N。限制：N 必須是偶數（INT4 一個 byte 裝 2 個 k），且 2N 是 2 的冪次（stager 索引自然回繞）。

`spi_slave`、`pe`、`mac_int8_int4`、`mul5s` 與 2×2 版本完全相同。

## 2. 規格對照

| 項目 | 2×2 | 4×4 | 公式 |
|---|---|---|---|
| 矩陣 | 2×2 × 2×2 | 4×4 × 4×4 | K = N |
| PE 數 | 4 | 16 | N² |
| 每步輸入 | 4 bytes | 8 bytes | 2N |
| INT8 資料／步數 | 8 bytes／2 步 | 32 bytes／4 步 | 2N²／N |
| INT4 資料／步數 | 4 bytes／1 步 | 16 bytes／2 步 | N²／(N/2) |
| FLUSH 步數 | 3 | 7 | 2N − 2 + PIPE |
| 累加器 ACC_W | 17 | **18** | 見 §3 |
| 讀取封包 | 1 + 12 bytes | 1 + 48 bytes | N² × 3 |
| mode shift chain | 4 級 | 16 級 | N² |
| skew 暫存器 | 第 1 條線 1 byte | 第 i 條線 i bytes（A、B 各 6 bytes） | i |
| 頂層模組 | `tt_um_sa_int8int4` | `tt_um_sa4x4_int8int4` | |

## 3. 累加器寬度

| 模式 | 單步乘積範圍 | 步數 | 結果範圍 | 位元數 |
|---|---|---|---|---|
| INT8 | [−16256, 16384] | 4 | [−65024, 65536] | 18（65536 = 2¹⁶ 超過 17-bit 有號上限 65535） |
| INT4 | [−112, 128] | 2 | [−224, 256] | 10 |

乘法器輸出 `prod` 仍是 17-bit，`pe` 以 generate 符號延伸到 18-bit。

## 4. 協定

每一步送「k = t 的切片」：A 的第 t 行、B 的第 t 列。

**INT8**：第 t 步（t = 0..3）送 `A[0][t] A[1][t] A[2][t] A[3][t] B[t][0] B[t][1] B[t][2] B[t][3]`。

**INT4**：第 s 步（s = 0, 1）送 8 個 byte，每個 byte 是 `{k = 2s+1 的元素, k = 2s 的元素}`：
`{A[i][2s+1], A[i][2s]}`（i = 0..3），再 `{B[2s+1][j], B[2s][j]}`（j = 0..3）。

**讀取**：`0x80` 後讀 48 bytes，依 C00, C01, …, C33（列優先）每個 3 bytes、little-endian。

## 5. 時序

- 標頭到第一步至少 8 個資料 byte（≥ 256 拍），mode shift chain 只需 16 拍穩定，自然滿足。
- 放棄判斷仍以 `byte_cnt < n_bytes` 為準，與管線深度無關。
- 一題 INT8 約：寫入 33 bytes × 32 拍 ≈ 1056 拍，運算收尾約 14 拍，讀取 49 bytes × 64 拍 ≈ 3136 拍。

## 6. 實作

- 頂層 `tiles: "6x2"`（Yosys 合成面積 90,842 µm²，約為 2×2 的 3.8 倍）。
- **清空訊號改成 shift chain**（與 2×2 版本的差異）：第一次硬化（6×2，使用率 71.4%）在最慢 corner
  setup slack −3.74 ns，324 條違規路徑的起點全部是 `arr_clr`：單一暫存器要清空 16 個 PE 約 800 個正反器，
  經過十幾級扇出 buffer 才到達。清空不趕時間（第一步資料在標頭後 ≥ 256 拍才到），所以 `systolic_array`
  把 `clr` 串成 16 級 shift chain `cl[k]`，PE k 在標頭後第 k+1 拍清空，每級只驅動一個 PE（約 50 個正反器）。
  skew 暫存器與 stager 負載小，仍直接使用 `arr_clr`。`step_en` 與資料路徑沒有違規，維持不變。
