# PLAN.md — 4×4 版本：與 2×2 設計的差異

本設計由作者先前的 2×2 版本擴充而來，沿用其架構（SPI 協定、狀態機、精度可切換乘法器、放棄判斷、MISO 高阻抗等），
把陣列大小改成 4×4。以下記錄與 2×2 版本不同之處；SPI 協定、時序與使用方式見 [docs/info.md](docs/info.md)。

---

## 1. 參數化

RTL 以陣列大小 `N` 參數化（`frame_ctrl`、`input_stager`、`systolic_array`），頂層設定 `N = 4`。
K（共用維度）固定等於 N。限制：N 必須是偶數（INT4 一個 byte 裝 2 個 k），且 2N 是 2 的冪次（stager 索引自然回繞）。

`pe`、`mac_int8_int4`、`mul5s` 與 2×2 版本完全相同；`spi_slave` 只多了 CS 結束判斷的 2 拍延遲（§7）。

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
- 一題 INT8 約：寫入 33 bytes × 32 拍 ≈ 1056 拍，最後一個 SCLK 上升緣到 `out_valid` 約 13 拍（同步器與邊緣偵測、送進 stager、進入 FLUSH，再清空 7 拍；模擬量測），讀取 49 bytes × 64 拍 ≈ 3136 拍。

## 6. 實作

- 頂層 `tiles: "6x2"`。送件版本的 Yosys 合成面積 141,125 µm²（`synthesis-stats.txt`），佈局後標準元件面積
  162,915 µm²，使用率 72%。
- **清空訊號改成 shift chain**（與 2×2 版本的差異）：第一次硬化（6×2，使用率 71.4%）在最慢 corner
  setup slack −3.74 ns，324 條違規路徑的起點全部是 `arr_clr`：單一暫存器要清空 16 個 PE 約 800 個正反器，
  經過十幾級扇出 buffer 才到達。清空不趕時間（第一步資料在標頭後 ≥ 256 拍才到），所以 `systolic_array`
  把 `clr` 串成 16 級 shift chain `cl[k]`，PE k 在標頭後第 k+1 拍清空，每級只驅動一個 PE（約 50 個正反器）。
  skew 暫存器與 stager 負載小，仍直接使用 `arr_clr`。`step_en` 與資料路徑沒有時序違規，維持不變。
- **送件版本的時序與電氣違規**（佈局後 STA，9 個 corner）：setup 與 hold 沒有違規，最差 setup slack +1.07 ns
  （ss、100°C、1.60 V；tt 為 +10.7 ns），最差 hold slack +0.08 ns（ff、−40°C、1.95 V）；DRC、LVS、antenna 皆為 0。
  但最慢 corner 有 4,222 個 max slew、32 個 max cap、82 個 max fanout 違規（tt 為 620 個 slew）。最差的兩個網路是
  `step_en`（陣列前進一步的致能，slew 2.5 ns）與同步後的 reset `rst_s`（1.7 ns），專案限制是 0.75 ns：兩者都驅動約
  1,000 個正反器，扇出 buffer 被選成最弱的 `clkdlybuf4s25_1`，與 `arr_clr` 的問題同一個原因。
  **這一版接受這些違規**：STA 已把慢轉態算進延遲，9 個 corner 都通過；不確定性只在最慢 corner（轉態超出元件特性化
  範圍，延遲是外插的），而常溫的 setup 餘裕有 +10.7 ns；TT 板上的系統時脈由主機提供，必要時可以降頻（SPI 的速度
  限制隨之放寬）。`step_en` 不能像 `clr` 那樣改成 shift chain，因為所有 PE 必須在同一拍前進；下一版應把
  `step_en` 與 reset 同步器按列複製（每份只驅動一列 PE），從源頭降低扇出。

## 7. CS 結束判斷的裕度（A1）

**問題**：晶片在 CS_n 拉高時（`frame_end`）檢查資料 byte 是否收齊，不齊就放棄這一題。最後一個 byte 由最後一個 SCLK 上升緣
計數，而 SCLK 與 CS_n 各自經過 2-FF 同步器，各自有 0～1 拍的取樣不確定性。原設計在主機於最後一個下降緣就拉高 CS_n 時，
「最後一個 byte 已被計數」與「檢查」之間沒有多餘的一拍：RTL 模擬剛好正確，但真實晶片上若 CS_n 比 SCLK 早被取樣一拍，
完整的題目會被誤判為放棄；只送標頭的封包則可能在進入 LOAD 之前就被檢查，停在 LOAD、讓下一題被默默丟掉。

**修改**：`spi_slave` 把同步後的 CS_n 再延遲 2 拍（`cs_d1`、`cs_d2`），`frame_end` 晚 2 拍才回報，留下 2 拍裕度。
`cs_active`（清除 bit 計數、預載 ID）不延遲。多 2 個正反器。

**驗證**：`test_cs_release_margin` 在寫入速度上限、t_CSH = 0、隨機相位下確認完整的題目完成、少一個 byte 與只有標頭的
封包都被放棄而不停在 LOAD；另外讓 CS_n 比最後一個下降緣**早 1 Tclk** 拉高（模擬 CS_n 早被同步一拍）。
拿掉這 2 拍延遲時，這個測試失敗（完整的題目被丟掉，`out_valid` 不會出現）；原有的 `test_fast_cs_release`（t_CSH ≥ 0）
則兩者都通過，說明只用規格內的時序做 RTL 模擬看不到這個問題。

**沒有採用的設計**：SCLK／CS_n 的雜訊濾波（連續 2 次取樣相同才算數）。它能容忍板上的振鈴，但 MISO 會晚 1 拍、每個電位
需要被取樣 2 次，寫入與讀取都必須放慢（f/6、f/10），而且振鈴的保證範圍很難定義清楚。這一版改為在 datasheet 要求
SCLK 乾淨（短接線或主機端串聯電阻）。

