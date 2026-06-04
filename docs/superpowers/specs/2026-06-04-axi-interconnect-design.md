# AXI 总线互联（4×4 Crossbar）设计规格

- 状态：已评审通过（架构 / 通道行为 / 验证+后端 三关确认）
- 日期：2026-06-04
- 顶层模块：`axi_interconnect`
- DUT 语言：Verilog-2001；测试平台：SystemVerilog
- 工具链：Synopsys VCS-MX O-2018.09 + Verdi + SpyGlass + Design Compiler + Formality（`source /home/public/eda.rc`）

---

## 1. 目标与范围

实现一个 4 主 × 4 从的 AXI 互联（full crossbar），支持 outstanding 与乱序传输，使用简化版 AXI4 协议。保证**功能正确性**与**边界情形**全覆盖，并走完前端（lint + 仿真 + 覆盖率）与后端（综合 + 形式验证）全流程。

### 1.1 非目标（明确不做）

- 不支持 `lock` / `cache` / `prot` / `qos` / `region` / `user` 信号。
- 不支持 `FIXED` 突发类型（仅 INCR / WRAP；互联对突发类型透传、不解析）。
- 不支持读数据交织（read data interleaving）：每笔读突发连续返回。
- 不支持单主同时向多个从铺写（写按从串行，见 §8.2）。
- 不做时钟域转换、不做数据位宽转换（主从同 `aclk`、同 128 位数据宽）。
- 不做地址重映射 / 安全隔离 / 性能 QoS 调度。

---

## 2. 需求规格（给定）

| 项目 | 取值 |
|---|---|
| 主端口数 `N_M` | 4 |
| 从端口数 `N_S` | 4 |
| 地址宽 `ADDR_W` | 32 |
| 数据宽 `DATA_W` | 128（`STRB_W` = 16）|
| 突发长度 | 最大 256 拍（`AxLEN` ≤ 8'd255，`LEN_W` = 8）|
| 突发类型 | INCR（2'b01）、WRAP（2'b10）|
| 突发大小 | 最大 16B（`AxSIZE` ≤ 3'b100，`SIZE_W` = 3）|
| outstanding | 支持，多笔未完成事务并存 |
| 乱序 | 读：不同 ID 跨从乱序；写：同主串行到单一活跃从（见 §8.2）|

### 2.1 地址映射

每个从设备 16MB（连续）：

| 从 | 基址 | 末址 |
|---|---|---|
| S0 | 0x0000_0000 | 0x00FF_FFFF |
| S1 | 0x0100_0000 | 0x01FF_FFFF |
| S2 | 0x0200_0000 | 0x02FF_FFFF |
| S3 | 0x0300_0000 | 0x03FF_FFFF |

`addr[31:24] ∉ {0x00,0x01,0x02,0x03}` 为非法地址，命中内部错误响应器（§7）。基址与段宽参数化（见 §6）。

### 2.2 输入合法性契约（假设主端 AXI 合法）

互联假设外部主发出的事务 AXI 合法，对非法输入不保证行为（不额外做合法性 DECERR）：

- 不使用 `FIXED`（仅 INCR/WRAP）；`AxSIZE ≤ 3'b100`(16B)；`WRAP` 拍数 ∈ {2,4,8,16}。
- `WLAST` 与 `AWLEN` 一致（写数据拍数 = `AWLEN`+1）。
- **突发不跨 4KB 边界**（AXI 规则）。由此自动保证不跨从段：最大突发 = 256×16B = 4KB，从段 16MB 为 4KB 对齐，故合法突发绝不跨从边界——互联只按起始地址选从即安全。验证侧加断言监控 4KB 跨越与上述合法性（针对激励）。

---

## 3. 架构

### 3.1 拓扑

Full crossbar：每个主端口到每个从端口都有独立通路，支持多对并发。请求侧在每个从端口做轮询仲裁（选主），响应侧在每个主端口做整突发 mux（选从）。读、写两套通道完全独立。

### 3.2 时钟与复位

- 单时钟域 `aclk`；复位 `aresetn` 低有效。
- 所有时序逻辑：`always @(posedge aclk or negedge aresetn)`，异步断言、可综合。
- 复位后所有 `*VALID` 拉低，所有计数 / FIFO 清零（§9 第 5 条）。

### 3.3 模块层次

| 模块 | 职责 |
|---|---|
| `axi_interconnect` | 顶层：例化 N_M 主端口 + N_S 从端口 + Err 从 + crossbar 连线（generate）|
| `axi_addr_decoder` | 组合逻辑：`AxADDR` → 目标 one-hot（含 Err 目标）；地址映射参数化 |
| `axi_rr_arbiter` | 通用轮询仲裁器（N 路请求）；从端口 AW/AR、主端口 R/B 复用 |
| `axi_mst_rd` | 主端口读引擎：AR 译码 + 按 ID 联锁发起；R 整突发回送 mux；读 outstanding 表 |
| `axi_mst_wr` | 主端口写引擎：AW 译码 + 单活跃写从锁；W 路由；B 回送 mux；写 outstanding 计数 |
| `axi_slv_rd` | 从端口读仲裁：AR RR 仲裁选主、ID 扩展 `{idx,id}`、R 带前缀回送 |
| `axi_slv_wr` | 从端口写仲裁：AW RR 仲裁选主、ID 扩展、WSRC 序 FIFO + W mux、B 带前缀回送 |
| `axi_err_slave` | 非法地址 DECERR 响应器：吞完整笔突发后回错误响应 |

> 设计规则：每个 `.v` 模块自含（用 `parameter`/`localparam`），**不使用 `\`include` 与全局 `\`define`**，保证后端 `make dc_link` 的文件拼接安全（§12.1）。

---

## 4. 接口定义

### 4.1 命名约定

- `m_*`：4 个**主端口**（接外部主，互联在此做 AXI 从）。
- `s_*`：4 个**从端口**（接外部从，互联在此做 AXI 主）。
- 顶层使用**扁平向量**：第 `i` 个端口占 `[i*W +: W]`。

### 4.2 保留信号集（简化版 AXI4）

| 通道 | 信号 |
|---|---|
| AW | `AWID, AWADDR, AWLEN, AWSIZE, AWBURST, AWVALID, AWREADY` |
| W  | `WDATA, WSTRB, WLAST, WVALID, WREADY`（AXI4 无 WID）|
| B  | `BID, BRESP, BVALID, BREADY` |
| AR | `ARID, ARADDR, ARLEN, ARSIZE, ARBURST, ARVALID, ARREADY` |
| R  | `RID, RDATA, RRESP, RLAST, RVALID, RREADY` |

### 4.3 主端口（`m_*`，宽度按 `N_M` 扁平化）

| 方向 | 信号（位宽）|
|---|---|
| in  | `m_awid[N_M*MID_W]`, `m_awaddr[N_M*ADDR_W]`, `m_awlen[N_M*LEN_W]`, `m_awsize[N_M*SIZE_W]`, `m_awburst[N_M*BURST_W]`, `m_awvalid[N_M]` |
| out | `m_awready[N_M]` |
| in  | `m_wdata[N_M*DATA_W]`, `m_wstrb[N_M*STRB_W]`, `m_wlast[N_M]`, `m_wvalid[N_M]` |
| out | `m_wready[N_M]` |
| out | `m_bid[N_M*MID_W]`, `m_bresp[N_M*2]`, `m_bvalid[N_M]` |
| in  | `m_bready[N_M]` |
| in  | `m_arid[N_M*MID_W]`, `m_araddr[N_M*ADDR_W]`, `m_arlen[N_M*LEN_W]`, `m_arsize[N_M*SIZE_W]`, `m_arburst[N_M*BURST_W]`, `m_arvalid[N_M]` |
| out | `m_arready[N_M]` |
| out | `m_rid[N_M*MID_W]`, `m_rdata[N_M*DATA_W]`, `m_rresp[N_M*2]`, `m_rlast[N_M]`, `m_rvalid[N_M]` |
| in  | `m_rready[N_M]` |

### 4.4 从端口（`s_*`，宽度按 `N_S` 扁平化，ID 为扩展宽 `SID_W`）

| 方向 | 信号（位宽）|
|---|---|
| out | `s_awid[N_S*SID_W]`, `s_awaddr[N_S*ADDR_W]`, `s_awlen[N_S*LEN_W]`, `s_awsize[N_S*SIZE_W]`, `s_awburst[N_S*BURST_W]`, `s_awvalid[N_S]` |
| in  | `s_awready[N_S]` |
| out | `s_wdata[N_S*DATA_W]`, `s_wstrb[N_S*STRB_W]`, `s_wlast[N_S]`, `s_wvalid[N_S]` |
| in  | `s_wready[N_S]` |
| in  | `s_bid[N_S*SID_W]`, `s_bresp[N_S*2]`, `s_bvalid[N_S]` |
| out | `s_bready[N_S]` |
| out | `s_arid[N_S*SID_W]`, `s_araddr[N_S*ADDR_W]`, `s_arlen[N_S*LEN_W]`, `s_arsize[N_S*SIZE_W]`, `s_arburst[N_S*BURST_W]`, `s_arvalid[N_S]` |
| in  | `s_arready[N_S]` |
| in  | `s_rid[N_S*SID_W]`, `s_rdata[N_S*DATA_W]`, `s_rresp[N_S*2]`, `s_rlast[N_S]`, `s_rvalid[N_S]` |
| out | `s_rready[N_S]` |

时钟/复位：`input aclk, input aresetn`。

---

## 5. 编码约定

| 字段 | 编码 |
|---|---|
| `AxBURST` | INCR = 2'b01，WRAP = 2'b10（FIXED 2'b00 不支持、透传）|
| `AxSIZE` | log2(字节数)；16B = 3'b100（最大）|
| `AxLEN` | 拍数 − 1；256 拍 = 8'd255 |
| `xRESP` | OKAY=2'b00，SLVERR=2'b10，DECERR=2'b11（EXOKAY 不用）|

---

## 6. 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `ADDR_W` | 32 | 地址宽 |
| `DATA_W` | 128 | 数据宽 |
| `STRB_W` | DATA_W/8 = 16 | 写选通宽 |
| `N_M` | 4 | 主端口数（顶层端口固定 4，内部 generate 使用）|
| `N_S` | 4 | 从端口数（同上）|
| `MID_W` | 4 | 主侧 ID 宽 |
| `IDX_W` | clog2(N_M) = 2 | 主索引宽 |
| `SID_W` | MID_W + IDX_W = 6 | 从侧扩展 ID 宽 |
| `LEN_W` / `SIZE_W` / `BURST_W` | 8 / 3 / 2 | 突发参数宽 |
| `MAX_OT` | 16 | 每主每通道 outstanding 上限 |
| `SLV_BASE[i]` | 0x0i00_0000 | 第 i 从基址（参数化）|
| `SLV_ADDR_BITS` | 24 | 每从地址空间位数（16MB）|

> ID 扩展：从侧 `AxID = {master_idx[IDX_W-1:0], master_id[MID_W-1:0]}`。响应 `BID/RID` 按高 `IDX_W` 位解复用回主，剥前缀还原原始 `id`。

> Verilog-2001 参数化纪律：无 `$clog2`，用常量函数或对固定 4×4 直接取 `IDX_W=2`；`SLV_BASE` 以独立 `parameter` 或扁平向量表达（避免不可移植的“参数数组用于端口位宽”）；`N_M=1` 致 `IDX_W=0` 等退化配置不在目标范围。固定 4×4 下这些均可静态确定。

---

## 7. 地址译码与错误响应

### 7.1 译码

`axi_addr_decoder`（组合）：输入 `AxADDR`，对每个从比较 `AxADDR[ADDR_W-1 : SLV_ADDR_BITS]` 与 `SLV_BASE[i]` 对应高位；命中产生目标 one-hot；都不命中则置 Err 目标位。crossbar 内部目标空间为 `{S0..S(N_S-1), ERR}`，共 `N_S+1` 个。**Err 作为目标索引 `N_S`，与真实从同等参与 §8 的读按 ID 联锁与写单活跃从锁**（如同 ID 读“先 S0 后非法地址”也需串行化）。

### 7.2 错误响应器 `axi_err_slave`

非法地址命中 Err 目标，行为如一个返回 DECERR 的从：

- **读**：接受 AR 后，返回 `ARLEN+1` 拍，`RDATA=0`、`RRESP=DECERR`，末拍 `RLAST=1`；`RID` 回原扩展 ID。
- **写**：接受 AW 后，**吞完整笔 W 突发**（直到 `WLAST`），再回单拍 `BRESP=DECERR`，`BID` 回原扩展 ID。
- **容量**：Err 响应器为 AR 维护 `{扩展ID, LEN}` 队列、为 AW 维护 `{扩展ID}` 队列，深度按可达上限 `N_M*MAX_OT`，B/R 按受理序返回；队列满则反压对应 `AxREADY`。

> 约束：**绝不挂总线** —— 任何非法访问都必须有完整、合规的错误响应。

---

## 8. 通道行为

### 8.1 读通道

**主端口读引擎 `axi_mst_rd`（每主一个）**

- 读 outstanding 跟踪：以 `id` 为索引的小表 `rd[id] = {cnt, slave}`（表深 2^MID_W 或按 MAX_OT 实现）。
- **按 ID 联锁**：对 `AR(id → s)`：
  - 若 `rd[id].cnt > 0 && rd[id].slave != s` → 阻塞该 AR（拉低 `m_arready`），直到该 id 排空；
  - 否则放行：分配内部命令缓存条目（容量 ≤ `MAX_OT`）并更新 `rd[id]`（`slave=s`，`cnt++`）；`m_arready` 仅在条目成功分配时拉高（保证不丢请求、跟踪表与已转发事务一致）。AR 随后经从侧 RR 仲裁转发。
  - 不同 `id` 互不影响 → 跨从乱序自由。
- outstanding 上限：本主在飞读总数达 `MAX_OT` → 反压（拉低 `m_arready`）；`rd[id].cnt` 仅用于按 ID 联锁，不作为限流阈值。
- **R 整突发回送 mux**：在“有 R 待回本主”的从之间 RR 仲裁；一旦某突发首拍被取，锁定该从直到 `RLAST`（不交织）。**退休点：`rd[id].cnt--` 发生在面向主的 R 握手末拍（`m_rvalid && m_rready && m_rlast`），而非从侧接收**——确保同 ID 下一笔在数据对主可见后才解联锁。

**从端口读仲裁 `axi_slv_rd`（每从一个）**

- `axi_rr_arbiter` 在请求本从的各主之间轮询，授予后转发 AR，`ARID` 扩展为 `{idx,id}`。
- 真实从返回 R（带 `{idx,id}`）→ 按 `idx` 路由回主端口；主端口 mux 负责整突发合并。

### 8.2 写通道

**主端口写引擎 `axi_mst_wr`（每主一个）**

- 维护 `wr_active_slave`、`wr_cnt`（在面向主的 AW 受理时 `++`、面向主的 B 握手 `m_bvalid && m_bready` 时 `--`）。
- **单活跃写从锁**：对 `AW(→ s)`：
  - 若 `wr_cnt > 0 && wr_active_slave != s` → 阻塞（拉低 `m_awready`），直到 `wr_cnt == 0`；
  - 否则放行：分配内部命令缓存条目（容量 ≤ `MAX_OT`），`wr_active_slave = s`，`wr_cnt++`；`m_awready` 仅在条目成功分配时拉高（不丢请求）。
- W 数据按序路由到 `wr_active_slave`，`WLAST` 推进。**退休点：`wr_cnt--` 在面向主的 B 握手发生**；`wr_cnt==0` 后方可切从——保证同 ID 的 B 在前序 B 对主可见后才放行下一活跃从。
- outstanding 上限：`wr_cnt` 达 `MAX_OT` → 反压。

**从端口写仲裁 `axi_slv_wr`（每从一个）**

- `axi_rr_arbiter` 在请求本从 AW 的各主间轮询，授予后转发 AW（ID 扩展），并把被授予的主**压入 WSRC 序 FIFO**（深度按可达上限 `N_M*MAX_OT`，满则反压 AW 仲裁，绝不溢出）。
- **W mux**：按 WSRC FIFO 顺序、整突发（到 `WLAST`）从队头主取 W 数据转发给真实从 → 从侧 W 序 = AW 受理序。
- `B`（带 `{idx,id}`）→ 按 `idx` 回送对应主。

**为什么不死锁（正确性论证）**

“单活跃写从锁”保证任一时刻某主的在飞写只指向一个从。于是当某从的 WSRC FIFO 队头为主 m 时，m 的当前 W 突发必然发往该从（m 的活跃从就是它），W mux 可立即前进，不会出现“从 A 等 m、而 m 的 W 要去从 B”的循环等待。详见 §9 第 2 条。

**附带：B 保序**。某主在飞写都在同一从 → 同 ID 的 B 由该从天然按序返回；不同 ID 的 B 任意序也合规。

### 8.3 仲裁

- `axi_rr_arbiter`：带 last-grant 指针的轮询，保证公平、无饿死。
- 复用点：从端口 AW 选主、AR 选主；主端口 R 选从、B 选从。

---

## 9. 边界与错误处理（逐条必测）

1. **非法地址** → `axi_err_slave` 回 DECERR 并吞完整笔突发（§7.2），不挂总线。
2. **写跨从死锁** → 单活跃写从锁 + WSRC 序 FIFO 防止（§8.2 论证）。
3. **读交织** → R mux 整突发原子化，不交织。
4. **握手反压** → 任一通道 `VALID` 拉高后、握手前保持，且 payload 不变（AXI 握手稳定性，DUT 输出与接受两侧都守）。
5. **复位中途** → `aresetn` 拉低即清空所有 FIFO / 计数、`*VALID` 立即撤。**前提：`aresetn` 为全局系统复位，同拍施加于所有 AXI 端点**；否则真实从已受理事务会产生孤立 B/R（见 §14）。
6. **突发极值** → `LEN=0`(1 拍) 与 `LEN=255`(256 拍)；WRAP 边界（透传，真实从算地址）。
7. **窄传输** → `AxSIZE` < 全宽 + 部分 `WSTRB` 透传，互联不改数据。
8. **同从满争用** → 4 主同拍抢 1 从，RR 公平、无饿死。
9. **同 ID 联锁** → 同 ID 同从（放行、按序）；同 ID 不同从（串行化保序）。
10. **ID 路由唯一性** → 返回 `BID/RID` 必属该主某在飞请求，原始 `id` 准确还原。
11. **outstanding 上限** → 达 `MAX_OT` 反压，FIFO/计数不溢出。
12. **背靠背** → 连续突发无气泡时正确流水；末拍计数（`RLAST`/`WLAST`）精确。

---

## 10. 设计约束（RTL 规则）

- 纯可综合 Verilog-2001 子集；单 `aclk` 域；异步低有效复位。
- 无 latch、无组合环、无位宽截断隐患；**RTL 须写得规范、充分 lint（项目约定）**，以 SpyGlass `lint/lint_rtl` 干净为硬性门禁。
- 模块自含、不使用 `\`include` / 全局 `\`define`（后端拼接安全）。
- 复位值明确；未使用位不悬空。

---

## 11. 验证计划（SystemVerilog @ VCS）

### 11.1 平台组件

- **主 BFM ×4**：定向 / 约束随机生成 AW/W/AR；遵守握手；可随机拉低 `B/R` 的 ready 注入反压。
- **从模型 ×4**：行为级 AXI 从（小存储）；支持 outstanding；可**乱序返回**不同 ID 的响应；随机 `AxREADY/xVALID` stall。
- **参考模型 + Scoreboard**：预测目标从（地址译码）、读数据（影子存储）、响应码（映射 OKAY / 非法 DECERR）、每主每 ID 保序；与 DUT 实际逐笔比对。
- **Monitor**：被动采样全部接口，喂 scoreboard 与覆盖率。

### 11.2 SVA 断言（bind 到 DUT，每拍检查）

- 握手稳定：`VALID` 保持至 `READY`；`VALID && !READY` 期间 payload 不变。
- `VALID` 高时控制信号非 X。
- `RLAST` 恰在第 `ARLEN+1` 拍；`WLAST` 恰在写突发末拍被消费。
- 无未对应的伪 `B/R`（响应必对应在飞请求）。
- 非法地址必回 DECERR；映射地址不返回 DECERR（从模型回 OKAY 前提下）。
- outstanding 计数不超 `MAX_OT`。
- 复位后所有 `*VALID` 拉低。
- 从侧响应合法性：返回 `BID/RID` 的前缀 `idx` 合法，且匹配某笔已转发到该从的在飞事务。
- 激励合法性（监控用）：突发不跨 4KB；`AxSIZE ≤ 16B`；`WRAP` 拍数合法（§2.2）。

### 11.3 功能覆盖率（covergroup）

- 路由矩阵：16 个主-从对（读 + 写）+ Err 目标。
- 突发长度 bin：{1, 2, 16, 256}；`AxSIZE` bin：{1,2,4,8,16B}；`AxBURST`：{INCR, WRAP}。
- DECERR（读 / 写）命中。
- 并发：同从 2 / 3 / 4 主争用。
- 同 ID 同从 / 同 ID 不同从 联锁事件；写切从事件。
- 各通道反压；outstanding 打满。
- 交叉：突发类型 × 长度 × 大小；路由 × 响应。

### 11.4 测试集

- **定向边界用例（必过）**：非法地址读/写；`LEN=0` 与 `LEN=255`；WRAP 边界；窄传输 + 部分 strobe；4 主抢 1 从；同 ID 发两从（串行化）；复位中途；outstanding 打满；背靠背突发；最大 stall 从。
- **约束随机回归**：多 seed（`RADM=auto`）混合流量，scoreboard 自检，跑到覆盖率收敛。

### 11.5 运行与波形分析

- `make vcs SIMMODE=RTL [FSDB_NUM=n]` 跑仿真；`make cov` 出 urg 覆盖率报告；`make verdi` 看波形（FSDB）。
- **波形统一 FSDB 格式**；读取一律用 Verdi 自带 FsdbReader 库（`libnffr` / `libnsys`）（项目约定）。人工调试用 `make verdi`；自动化检查见 §11.6。

### 11.6 自动化波形检查（FsdbReader，交付项）

- 用 FsdbReader（`libnffr` / `libnsys`，C/C++ 或其 Python 封装）编写**后处理脚本**，读取 `fsdb/*.fsdb`，对关键接口离线复核，作为 in-sim scoreboard / SVA 之外的独立第二信源：
  - 握手稳定：`VALID` 拉高至握手期间 payload 不变、`VALID` 不无故撤销。
  - 突发完整：每笔读 `RLAST` 恰在第 `ARLEN+1` 拍；每笔写 `WLAST` 与数据拍数一致。
  - 响应配对：每个 `B/R` 可追溯到一笔在飞请求；非法地址必现 DECERR。
  - 跨从不交织：同一主的 R 突发连续。
- 脚本随回归运行，输出违例报告；纳入验收（§13 第 6 条）。

---

## 12. 后端流程

### 12.1 文件 / 构建映射（贴用现有模板）

- RTL → `rtl/*.v`；TB → `testbench/*.sv`。
- `simfile/simfile_rtl.f` 列出 TB 顶层 + 全部 RTL（`make fg` 生成 rtl 清单后补 TB）。
- `tsk/timescale.v` = `\`timescale 1ns/1ps`（已有）。
- 新增 `.gitignore`：忽略 `csrc/ simv* *.fsdb fsdb/*.fsdb verdiLog/ novas* *.key *.vdb DVEfiles/ *.log log/**/*.log spyglass/project/* spyglass/reports/* backend 综合产物 .superpowers/ .humanize/`。

### 12.2 环境前置（必须先修）

- 跑任何 `make` 前 `source /home/public/eda.rc`（设置 `VCS_HOME`/`VERDI_HOME` 等）。
- `makefile` 第 2–3 行把 `NOVAS_HOME`/`LD_LIBRARY_PATH` 写死成 `/app/EDA/...`（本机不存在）→ 改为基于 `$VERDI_HOME`，否则 FSDB dump 的 novas PLI 加载会出问题。

### 12.3 Lint / 综合 / 形式验证

- **Lint**：`make spyglass`（goal `lint/lint_rtl`）须干净。
- **综合**：重写 `backend/sdc/topfile.func.sdc` 为单 `aclk` 约束（`create_clock aclk -period 10`，去掉 `clk_s/clk_f`，输入/输出延时挂 `aclk`）；`io.sdc` 沿用 GSMC 0.13µm 库设置。流程：`make dc_link TOP=axi_interconnect` → `make update TOP=axi_interconnect` → `make dc TOP=axi_interconnect`。要求无 latch、无组合环、10ns 周期收敛。
- **形式验证**：`make fm_dct TOP=axi_interconnect` 证明 RTL ≡ 综合网表。

---

## 13. 验收标准（Definition of Done）

1. `make spyglass` lint 干净（无 error；warning 评估清理）。
2. `make vcs` 全部定向用例 + 多 seed 随机回归通过，scoreboard 0 错，SVA 全过。
3. `make cov` 功能覆盖率定义 bin 100%，代码覆盖率（line+cond+fsm）≥ 95%。
4. `make dc TOP=axi_interconnect` 综合干净、10ns/100MHz 周期收敛、无 latch / 组合环。
5. `make fm_dct TOP=axi_interconnect` RTL 与网表等价通过。
6. FsdbReader 波形检查脚本对关键接口（握手稳定 / 突发拍数 / 响应配对 / 跨从不交织）离线复核，0 违例。

---

## 14. 假设与风险

- **不跨从段（由 AXI 4KB 规则保证）**：最大突发 = 4KB 且从段 4KB 对齐 → 合法突发不跨从，互联按起始地址选从即安全（§2.2）；wholly-unmapped 由 Err 从兜底。非法（跨 4KB）输入行为不保证，验证加断言监控。
- **从模型行为**：仿真用从模型返回 OKAY（除 Err 路径）；真实从的 SLVERR 透传但不在覆盖目标内。
- **读不交织（从端口硬约束）**：互联保证*跨从*不交织（R mux 整突发原子化）；并**要求**每个从端口在其 R 通道上不交织不同 ID 的读数据（每笔读突发连续返回）——列为从端口协议约束，验证用从模型据此构造。
- **写吞吐取舍**：单活跃写从锁会串行化“同主跨从写”，换取防死锁与实现/验证简洁；属正确性优先的有意取舍。
- **时序目标**：10ns/100MHz 为 0.13µm 保守起步；若后续要更高频，可能需对仲裁 / mux 关键路径插寄存器（skid buffer），届时需重跑 §13 各门。
- **环境**：依赖 `/home/public/eda.rc` 与 §12.2 的 makefile 修正；license 可用性影响 VCS/DC/FM/SpyGlass 运行。
