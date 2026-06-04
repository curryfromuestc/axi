# AXI 4×4 Crossbar 互联：RTL、验证与后端流程实现计划

## Goal Description

在可综合的 Verilog-2001 中实现并完整验证一个 4 主 × 4 从的 AXI 全交叉（full crossbar）互联，配套 SystemVerilog 测试平台，并走完整条 EDA 流程：SpyGlass lint → VCS 仿真（定向 + 约束随机）→ 覆盖率收敛 → Design Compiler 综合（单 `aclk`，10ns）→ Formality 形式等价 → 基于波形的离线独立复核。互联实现草案所定义的简化版 AXI4 子集，支持 outstanding 与乱序传输，保证功能正确性与边界情形全覆盖，且**绝不挂总线**（未映射地址返回完整 DECERR）。顶层模块为 `axi_interconnect`；DUT 用 Verilog-2001，测试平台用 SystemVerilog。拓扑固定为 4×4（依据草案 §6）。

## Acceptance Criteria

遵循 TDD 思想，每条标准都给出正向与负向测试以便确定性验证。`AC-*` 是本 RLCR 回路的当前完成门禁，且必须在本回路内可完整验证。技术标记（`m_arready` 等信号名、文件路径、make 目标、Verilog 关键字、§ 章节号）保持原样，属于语言中立标识。

- AC-1: 按 §3.3/§4 实现 RTL 模块集合、层次与扁平向量接口，且为可综合、自含的 Verilog-2001。
  - 正向测试（期望通过）：
    - 8 个模块（`axi_interconnect`、`axi_addr_decoder`、`axi_rr_arbiter`、`axi_mst_rd`、`axi_mst_wr`、`axi_slv_rd`、`axi_slv_wr`、`axi_err_slave`）齐备；`axi_interconnect` 用默认参数可正常 elaborate。
    - 顶层端口符合 §4.3（`m_*` 用 MID_W 宽 ID）与 §4.4（`s_*` 用 SID_W 宽 ID），采用 `[i*W +: W]` 扁平布局；RTL 中无 `$clog2`、无 `\`include`、无全局 `\`define`。
  - 负向测试（期望失败）：
    - 任一模块使用 `$clog2`/`\`include`/全局 `\`define` 应被规则或 lint 拒绝。
    - `s_*id` 误声明为 MID_W（而非 SID_W）应判失败；缺失任一模块导致 elaborate 失败。
- AC-2: 地址译码与选从正确，含 Err 目标。
  - 正向测试（期望通过）：
    - `addr[31:24]` ∈ {00,01,02,03} → S0..S3 one-hot；其余 → Err 目标（内部索引 N_S）；基址/段宽经 `SLV_BASE`/`SLV_ADDR_BITS` 参数化；译码输出为对 N_S+1=5 个目标的 one-hot（不依赖 `$clog2`）。
    - 边界：0x00FF_FFFF→S0，0x0100_0000→S1。
  - 负向测试（期望失败）：
    - 0x0400_0000 被路由到真实从（S0–S3）应判失败；S2 段地址（如 0x0270_0000）被译码为 Err 应判失败。
- AC-3: 读通道——按 ID 联锁（跨从串行）、同 ID 同从按序推进、跨 ID 乱序、整突发不交织、面向主退休。
  - 正向测试（期望通过）：
    - 同 ID 发往**不同**从时串行化（`m_arready` 拉低直到该 id 排空）；同 ID 发往**同一**从时可并发且按序返回（依赖下游从的同 ID 保序假设）；不同 id 互不影响、自由乱序。
    - R 以整突发返回（首拍取后锁定该从直到 `RLAST`）；`rd[id].cnt--` 仅在 `m_rvalid&&m_rready&&m_rlast` 发生。
  - 负向测试（期望失败）：
    - 同 ID 跨从的 AR 在排空前被放行应判失败；同 ID 同从响应乱序返回应判失败；某主的 R 拍交织了两个从应判失败；将退休点提前到从侧接收（用“提前解联锁”变异注入检测）应判失败。
- AC-4: 写通道——单活跃写从锁、按分配门控的 AW 受理、WSRC 序 W mux、有界无死锁、B 路由/保序（含同 ID 保序）。
  - 正向测试（期望通过）：
    - `m_awready` 仅当成功分配了主写命令缓存条目（每主在飞写 ≤ MAX_OT）且目标等于当前 `wr_active_slave`（或 `wr_cnt==0`）时拉高；`wr_cnt>0` 时发往其它从的 AW 被阻塞。
    - W 仅当其 AW 路由已入目标 `axi_slv_wr` 的 WSRC FIFO 时才被消费（`m_wready`）；WSRC FIFO 深度 ≥ 可达上限 `N_M*MAX_OT`，合法流量绝不溢出，并以“溢出前反压”为兜底；WSRC 顺序 = AW 受理序；`wr_cnt--` 在 `m_bvalid&&m_bready` 发生；B 按 `idx` 前缀回送原主并还原原始 `id`；同 ID 写（必为同一活跃从）B 按序返回。
  - 负向测试（期望失败）：
    - 某主的 W 在其 AW 路由建立前被消费应判失败；首个从写在飞期间放行发往第二个从的 AW 应判失败；未先反压即发生 WSRC 越过 `N_M*MAX_OT` 的压入应判失败；构造跨从写死锁（无进展看门狗触发）应判失败；同 ID B 乱序返回应判失败。
- AC-5: 错误响应器——DECERR 语义、吞完整笔写突发、有界活性（绝不挂死）、有界队列、作为目标 N_S 参与联锁/锁。
  - 正向测试（期望通过）：
    - 读未映射地址：返回 `ARLEN+1` 拍，`RDATA=0`/`RRESP=DECERR`，末拍 `RLAST`，`RID` 回原扩展 ID。
    - 写未映射地址：吞完整笔突发到 `WLAST`，再回单拍 `BRESP=DECERR`，`BID` 回原扩展 ID。
    - AR 队列存 `{扩展ID,LEN}`、AW 队列存 `{扩展ID,AWLEN}`，深度 ≥ `N_M*MAX_OT`；队列满则反压对应 `AxREADY`。
    - 在“环境进展假设”（主/从在有界 max-stall 内拉高 READY）下，每笔已受理的未映射访问在可测的看门狗界内完成（无进展看门狗绝不触发）。
  - 负向测试（期望失败）：
    - 对未映射地址回 OKAY 应判失败；Err 读拍数 ≠ `ARLEN+1` 应判失败；Err 写在 `WLAST` 被消费前回 B 应判失败；某笔未映射访问越过看门狗界仍保持 `*VALID`（挂死）应判失败。
- AC-6: 轮询仲裁器公平/有界无饿死，先独立验证再复用于四个仲裁点。
  - 正向测试（期望通过）：
    - 独立仲裁器测试表明：N 路持续请求下，每个请求方至多被其它 N-1 次授予“插队”后即获授予（有界轮转），last-grant 指针推进。
    - 同一仲裁器复用于从端口 AW 选主、AR 选主、主端口 R 选从、B 选从。
  - 负向测试（期望失败）：
    - 某持续请求方等待超过 N-1 次插队授予（饿死/固定优先级行为）应判失败。
- AC-7: 握手与复位合规（RTL 不变量）。
  - 正向测试（期望通过）：
    - 任一通道 `VALID` 保持至 `READY`，`VALID&&!READY` 期间 payload 稳定；`VALID` 高时控制信号非 X。
    - `aresetn` 异步断言/同步释放，清空所有 FIFO/计数并撤下所有 `*VALID`。复位契约：`aresetn` 为全局复位，同拍施加于所有 AXI 端点（§9.5/§14），在飞事务被一致清除。
  - 负向测试（期望失败）：
    - `VALID&&!READY` 期间 payload 改变应判失败；复位释放一拍后仍有计数/FIFO 未清应判失败。
- AC-8: 绑定到 DUT 的 SVA 断言集通过，且对注入缺陷敏感。
  - 正向测试（期望通过）：
    - SVA 覆盖 §11.2 及补充不变量：握手稳定；`VALID` 高时非 X；`RLAST` 恰在第 ARLEN+1 拍 / `WLAST` 在写突发末拍被消费；无伪 B/R（响应须匹配该从某笔已转发在飞事务）；**未映射地址⇒DECERR、映射地址⇒非 DECERR**（从模型回 OKAY 前提）——协议非法输入**不要求**产生 DECERR（仅做激励监控，§2.2）；每主 outstanding ≤ MAX_OT；WSRC/Err/命令 FIFO 绝不上溢/下溢；AW 受理蕴含命令缓存已分配；W 受理蕴含路由已入队；同 ID 不跨两从在飞；R 突发锁定至 `RLAST`；复位后 `*VALID` 拉低；返回 `BID/RID` 的前缀 `idx` 合法且匹配某在飞事务；并含激励合法性监控（不跨 4KB、`AxSIZE≤16B`、WRAP 拍数合法）。
    - 回归运行时全部 SVA 通过。
  - 负向测试（期望失败）：
    - 每条负向用例注入一个具体缺陷（提前读退休；反压下 payload 被篡改；Err 读发 ARLEN 拍而非 ARLEN+1），对应断言必须触发；若某缺陷无任何断言捕获应判失败。
- AC-9: §9/§11.4 的定向边界用例全部通过，scoreboard 0 错。
  - 正向测试（期望通过）：
    - 覆盖：未映射地址读/写；LEN=0 与 LEN=255；WRAP 边界；窄传输 + 部分 strobe；4 主抢 1 从；同 ID 发两从（串行化）**且**同 ID 发单从（并发按序）；复位中途；outstanding 打满；背靠背突发；最大 stall 从。
    - 每个用例由参考模型 scoreboard 报 0 不匹配，且 DECERR/OKAY/数据/顺序均正确。
  - 负向测试（期望失败）：
    - 一个具体的已知错误 DUT 变异（如译码器在 S1/S2 边界 off-by-one）未被 scoreboard 捕获应判失败（scoreboard 必须敏感）。
- AC-10: 约束随机回归通过；功能覆盖率 = 已定义 bin 的 100%，代码覆盖率（line+cond+fsm）≥ 95%（§13.3，硬性门禁，见 DEC-1）。
  - 正向测试（期望通过）：
    - 多 seed CRR（`RADM=auto`，seed 列表记入 manifest 以保可复现）混合流量，scoreboard 0 错、SVA 全过。
    - 功能 covergroup（路由矩阵 16 对 + Err；突发长 {1,2,16,256}；AxSIZE {1,2,4,8,16B}；AxBURST {INCR,WRAP}；DECERR 读/写；并发 2/3/4；联锁与写切从事件；各通道反压；OT 打满；交叉）达到 100%。
    - `make cov` 的代码覆盖率（line+cond+fsm）≥ 95%，且所有排除项均有逐条书面理由。
  - 负向测试（期望失败）：
    - 某未覆盖的路由对/联锁事件被报告为已覆盖应判失败；用笼统/未审查的排除项粉饰代码覆盖率应判失败；代码覆盖率 < 95% 应判失败。
- AC-11: SpyGlass lint 干净（依据项目约定/§10、§13.1，硬性门禁）。
  - 正向测试（期望通过）：
    - `make spyglass`（goal lint/lint_rtl）→ 0 error；warning 经评估后清理或带书面理由豁免；无 latch、无组合环、无位宽截断。
    - `make dc_link` 拼接后的 rel_lint 同样干净。
  - 负向测试（期望失败）：
    - 存在任一 lint error 应判失败；推断出 latch 应判失败。
- AC-12: DC 综合干净且在单 `aclk` 10ns 收敛（§13.4，硬性门禁，见 DEC-2）。
  - 正向测试（期望通过）：
    - 将 `backend/sdc/topfile.func.sdc` 重写为单 `create_clock aclk -period 10`，I/O 延时挂到 `aclk`（去除 clk_s/clk_f）；`io.sdc` 沿用。
    - `make dc_link TOP=axi_interconnect` → `make update TOP=axi_interconnect` → `make dc TOP=axi_interconnect` 完成；check_design/check_timing 干净；无 latch/组合环；10ns 下 WNS ≥ 0。
  - 负向测试（期望失败）：
    - 网表中推断出 latch 应判失败；10ns 下负 slack 应判失败；残留 `clk_s`/`clk_f` 引用应判失败。
- AC-13: Formality RTL≡网表 等价通过（§13.5）。
  - 正向测试（期望通过）：
    - `make fm_dct TOP=axi_interconnect` → 所有比较点匹配且 verify 通过；`report_failing`/`report_aborted` 为空。
  - 负向测试（期望失败）：
    - 任一 failing 或 aborted 比较点应判失败。
- AC-14: 交付基于波形的离线独立复核，0 违例（§11.6/§13.6 意图）。
  - 正向测试（期望通过）：
    - 作为 in-sim scoreboard/SVA 之外的独立第二信源，离线读取仿真波形并复核关键接口：握手稳定、突发拍数（`RLAST` 恰在第 ARLEN+1 拍、`WLAST` 与数据拍数一致）、响应配对（每个 B/R 可追溯到一笔在飞请求；未映射⇒DECERR）、跨从不交织。
    - 随回归运行并输出违例报告，0 违例；复核脚本能标出被注入的违例。
    - 实现方法：优先用 Verdi 自带 FsdbReader（`libnffr`/`libnsys`，C/C++ 或其 Python 封装）读取 `fsdb/*.fsdb`（CLAUDE.md/§11.6 约定）；若采用 FsdbReader，须先做一次可行性 spike，证明能打开真实生成的 FSDB 并解析扁平 AXI 信号名。允许等效的良好替代方法（DEC-3，用户授权），但复核范围与 0 违例门禁不变。
  - 负向测试（期望失败）：
    - 复核脚本在含注入握手违例的波形上报 0 违例（不敏感）应判失败；（若用 FsdbReader）spike 无法打开 FSDB 或无法解析信号名，则该方法门禁阻塞——须改用等效方法或按 DEC-5 处理工具可用性。
- AC-15: 构建/流程管线修通且可复现。
  - 正向测试（期望通过）：
    - 将 `makefile` 环境（`LD_LIBRARY_PATH`/`NOVAS_HOME`）改为基于 `$VERDI_HOME`，使 novas PLI 正常加载、`make vcs SIMMODE=RTL` 能 dump `fsdb/RTL.fsdb`。
    - 复核 `.gitignore`（现有文件已覆盖产物，仅补真实缺口）。
    - RTL+TB 就绪后，`make fg` 重新生成 `rtl/frontend_file.list` 列出全部 `rtl/*.v`，`simfile/simfile_rtl.f` 列出 TB 顶层 + 全部 RTL，使编译/仿真可跑。
  - 负向测试（期望失败）：
    - 因硬编码 `/app/EDA` 路径导致 FSDB dump 失败应判失败；某 RTL 文件漏列于 `frontend_file.list` 导致 lint/仿真失败应判失败；`simfile_rtl.f` 为空导致 `make vcs` 失败应判失败。

## Path Boundaries

本设计为高度确定性设计（草案已细化架构、模块层次、信号集、编码、地址映射与算法）。按模板对确定性设计的约定，边界很窄，且所有量化门禁经用户确认为硬性（DEC-1/DEC-2），故上下界基本收敛。

### Upper Bound (Maximum Acceptable Scope)
严格等于草案范围：8 个 RTL 模块；完整 SV 测试平台（4 主 BFM、4 行为级从模型、参考模型 + scoreboard、被动 monitor、SVA bind、covergroup）；全部定向边界用例 + 多 seed CRR；覆盖率收敛（功能 100% / 代码 ≥95%）；全部后端门禁（lint 干净、DC 10ns、Formality 等价）；波形离线独立复核 0 违例。不引入草案之外的任何特性。

### Lower Bound (Minimum Acceptable Scope)
同一套功能正确的 RTL（8 个模块均实现 §7/§8/§9 行为）+ 足以通过每个定向边界用例（scoreboard 0 错、SVA 全过）的测试平台；lint 干净；DC 在 10ns 收敛；Formality 通过；波形离线独立复核（任一可接受方法）0 违例。不得舍弃任何正确性门禁：未映射绝不挂死（有界）、按 ID 读联锁 + 同 ID 保序、整突发不交织、单活跃写从的有界无死锁、有界 outstanding 均为固定最小项。所有量化门禁为硬性（DEC-1/DEC-2）；DEC-3 仅放宽波形复核的**实现方法**，不放宽复核本身或 0 违例要求。

### Allowed Choices
- Can use（允许）：任何能维持上述契约的内部微架构——RR 指针编码；响应缓冲采用直接反压或 skid/逐突发缓冲（前提是读退休点保持在面向主的 `RLAST`、且 W 在路由建立前绝不被消费）。每主 outstanding 跟踪必须支持到 `MAX_OT`（=16）；从侧 WSRC FIFO 与 Err 从 AR/AW 队列必须提供可达上限 `N_M*MAX_OT` 容量，或在溢出前反压，且不得静默削减对外宣称的 outstanding 能力。波形离线复核的实现方法可选（FsdbReader 首选，等效良好方法亦可，DEC-3）。
- Cannot use（禁止，按规格固定）：DUT 中使用 SystemVerilog 构造（DUT 为 Verilog-2001，SV 仅用于 TB）；RTL 中使用 `$clog2`；RTL 中使用 `\`include`/全局 `\`define`；读数据交织；解析 FIXED 突发；单主同时向多个从写；时钟域转换或数据位宽转换；地址重映射/安全隔离/QoS 调度。拓扑固定 4×4（顶层端口硬定为 4；generate 用 N_M=N_S=4 的 localparam；任意 N_M/N_S elaborate 不在范围内，见 FUT-3）。

## Feasibility Hints and Suggestions

> 本节仅供参考与理解，是概念性建议而非强制要求。

### Conceptual Approach
- 译码器：比较 `AxADDR[31:SLV_ADDR_BITS]` 与各 `SLV_BASE[i]` 高位 → one-hot[N_S]；miss 或归约 → Err 位（one-hot 宽 N_S+1，不需 `$clog2`）。
- 仲裁器：带 last-grant 指针的参数化 N 路 RR；先独立验证，再例化于四个仲裁点。
- 读：`axi_mst_rd` 维护 `rd[id]={cnt,slave}` + 命令缓存（≤MAX_OT）；按联锁 + 分配门控 `m_arready`；R mux 在有 R 待回本主的从间 RR 选择并锁定至 `RLAST`；在面向主的末拍递减。`axi_slv_rd` RR 选主、扩展 `ARID={idx,id}`、按 `idx` 回路 R。
- 写：`axi_mst_wr` 维护 `wr_active_slave`/`wr_cnt`；按单活跃锁 + 命令缓存分配门控 `m_awready`；W 路由到活跃从；B mux 按从选择；在面向主的 B 递减。`axi_slv_wr` RR 选 AW、扩展 id、把被授予主压入 WSRC FIFO（深度 `N_M*MAX_OT`），W mux 按 WSRC 序整突发取数；B 按 `idx` 回路。
- Err 从：AR/AW 入口队列按 `N_M*MAX_OT` 定深；R/B 生成器按受理序回放 DECERR；满则反压。
- Crossbar：顶层 `generate` 连接各端口引擎 + 各从仲裁 + Err 目标（索引 N_S）；扁平向量切片用 localparam 表达。

### Relevant References
- `makefile` —— 前后端目标：`make fg`、`make vcs`、`make cov`、`make verdi`、`make dc_link/update/dc`、`make fm_dct`。
- `backend/syn/dct/{makefile,script/dc.tcl,script/dc_lib.tcl}` —— DC 流程；`SCAN=0`（DFT 脚本不被 source）；SDC 以 `*.func.sdc` 通配；GSMC 0.13µm 库位于 `/home/zxt/GSMC13/...`。
- `backend/sdc/{topfile.func.sdc,io.sdc}` —— 待重写（单 aclk）/ 沿用。
- `backend/formality/script/fm_dct.tcl` —— golden RTL 与网表等价。
- `spyglass/script/my_slint.tcl` —— lint goal lint/lint_rtl。
- `simfile/simfile_rtl.f`、`rtl/frontend_file.list`、`tsk/timescale.v` —— 文件清单 / timescale。
- `CLAUDE.md` —— FsdbReader（libnffr/libnsys）约定；RTL 规范 + lint 要求。

## Dependencies and Sequence

### Milestones
1. M0 Preflight：`source /home/public/eda.rc`；探测 VCS/Verdi/SpyGlass/DC/FM 及 GSMC13 库、FsdbReader 库；记录可用性；在依赖任何受影响门禁前先暴露阻塞（DEC-5：硬性阻塞）。
2. M1 Flow bring-up：SDC 重写为单 aclk；修 makefile 环境；复核 .gitignore。（→ AC-12 的 SDC 部分、AC-15）
3. M2 Core RTL：仲裁器（独立验证）+ 译码器 → 读通路（mst_rd/slv_rd）→ 写通路（mst_wr/slv_wr）→ err_slave → 顶层 crossbar generate；随后 `make fg` + 填 simfile_rtl.f。（→ AC-1..AC-7、AC-15 清单）
4. M3 Verification env：BFM、从模型、参考模型 + scoreboard、monitor、SVA bind、covergroup。（→ AC-8、AC-9、AC-10 基建）
5. M4 定向边界用例 → scoreboard 0、SVA 通过。（→ AC-9、AC-8）
6. M5 CRR + 覆盖率收敛（功能 100% / 代码 ≥95%）。（→ AC-10）
7. M6 Backend：lint 干净 → DC（单 aclk 10ns）→ Formality。（→ AC-11、AC-12、AC-13）
8. M7 波形离线复核：首个 FSDB 出现后即做可行性 spike，再把完整复核纳入回归。（→ AC-14）

依赖关系：M1 依赖 M0；M2 依赖 M1；M3 依赖 M2 接口；M4 依赖 M3；M5 依赖 M4；M6 的 lint/DC 依赖 M2 的 RTL（+M1 的 SDC），FM 依赖 DC；M7 依赖一次能产生 FSDB 的通过仿真（M4+）。仅描述相对依赖，不含时间估计。

## Task Breakdown

每个任务恰含一个路由标签：`coding`（由 Claude 实现）或 `analyze`（经 Codex 执行，`/humanize:ask-codex`）。每个 `AC-*` 至少被一个任务覆盖；每个任务至少指向一个当前 `AC-*`；Target AC 列不得为空、`-`、`FUT-*` 或 `DEC-*`。

| Task ID | Description | Target AC | Tag (`coding`/`analyze`) | Depends On |
|---|---|---|---|---|
| task0 | Preflight：source eda.rc；探测并核验 VCS/Verdi/SpyGlass/DC/FM 工具、GSMC13 库、FsdbReader 库；记录可用性并暴露阻塞（DEC-5 硬性阻塞） | AC-15 | coding | - |
| task1 | 把 backend/sdc/topfile.func.sdc 重写为单 aclk 10ns；把 makefile 环境路径改基于 $VERDI_HOME；复核/补充 .gitignore | AC-12, AC-15 | coding | task0 |
| task2 | 实现 axi_rr_arbiter（含独立公平性验证）与 axi_addr_decoder（N_S+1 one-hot） | AC-6, AC-2 | coding | task1 |
| task3 | 实现读通路：axi_mst_rd（联锁、同 ID 保序、退休）+ axi_slv_rd（RR、ID 扩展、回路） | AC-3 | coding | task2 |
| task4 | 实现写通路：axi_mst_wr（单活跃锁、分配门控 AW）+ axi_slv_wr（WSRC FIFO、W mux、B 保序） | AC-4 | coding | task2 |
| task5 | 实现 axi_err_slave（DECERR、吞突发、有界队列、有界活性） | AC-5 | coding | task2 |
| task6 | 实现 axi_interconnect 顶层 crossbar（generate 连线 + Err 目标）与复位/握手纪律；运行 make fg + 填 simfile_rtl.f | AC-1, AC-7, AC-15 | coding | task3, task4, task5 |
| task7 | 对写有界无死锁、读联锁/同 ID 保序/退休、ID 路由、Err 宽度正确性做对抗式评审 | AC-3, AC-4, AC-5 | analyze | task6 |
| task8 | 搭建 SV TB：BFM、从模型、参考模型 + scoreboard、monitor | AC-9, AC-10 | coding | task6 |
| task9 | 编写 SVA 断言集（bind），覆盖 §11.2 + 补充不变量 | AC-8 | coding | task6 |
| task10 | 评审 SVA 完备性与覆盖率模型充分性 | AC-8, AC-10 | analyze | task9 |
| task11 | 实现定向边界用例，达成 scoreboard 0 / SVA 通过 | AC-9 | coding | task8, task9 |
| task12 | 实现 covergroup + 多 seed CRR（seed manifest）；以逐条理由的排除项把功能拉到 100% / 代码 ≥95% | AC-10 | coding | task11 |
| task13 | 跑 lint 至干净（frontend + rel_lint） | AC-11 | coding | task6 |
| task14 | 跑 DC 综合（单 aclk 10ns）至干净/收敛；再跑 Formality 等价 | AC-12, AC-13 | coding | task1, task13 |
| task15 | 波形离线复核：可行性 spike，再把完整复核脚本纳入回归（FsdbReader 首选，等效方法亦可） | AC-14 | coding | task11 |

## Future Work / Out of Scope

未来、延后、范围外、后续回路的目标列在此处，不放进 `## Acceptance Criteria`。

- FUT-1: FIXED 突发解析、读数据交织、单主同时多从写、时钟域转换、数据位宽转换、地址重映射/安全隔离/QoS（草案 §1.1 明确非目标）。
  - Promotion trigger: 后续要扩展所支持 AXI 子集的回路。
- FUT-2: 高于 10ns/100MHz 的更高频时序（在仲裁/mux 关键路径插 skid/流水寄存器，§14）。
  - Promotion trigger: 后续以更快时钟为目标的回路；届时需重跑全部 §13 门禁。
- FUT-3: 真正的任意 `N_M`/`N_S` elaborate（含 N_M=1 → IDX_W=0 等退化配置）。按草案 §6 当前不在范围。
  - Promotion trigger: 后续要求可配置端口数的回路。

## Claude-Codex Deliberation

### Agreements
- 固定 4×4 为实现目标（草案 §6）；保留 ADDR_W/DATA_W/MID_W/MAX_OT/SLV_BASE 参数；任意 N_M/N_S 归为 FUT-3，不作为待定决策。
- 写有界无死锁定为契约：`m_awready` 受命令缓存分配 + 单活跃从双重门控；W 在其 AW 路由入队前绝不被消费；WSRC 按可达上限定深并以溢出前反压兜底。
- 读退休点固定在面向主的 `R&&RREADY&&RLAST`。
- 区分“协议非法输入”契约（激励假设 + SVA 监控，不做 RTL DECERR）与“未映射地址”处理（Err 从 DECERR）；AC-8 的“illegal⇒DECERR”仅指未映射地址。
- 把“每个真实从按笔连续返回读突发 / 保持同 ID 顺序”提升为显式的下游从接口假设（支撑 AC-3 同 ID 同从保序）。
- Err 目标用内部 N_S+1 one-hot 表达（不需 `$clog2`）。
- `.gitignore` 已存在（仅复核/补充）；makefile 的 `-P` 已用 `$(VERDI_HOME)`，但仍有硬编码 `/app/EDA` 的 `LD_LIBRARY_PATH`/`NOVAS_HOME` 需修。
- 扩充 SVA（分配先于受理、路由先于 W、同 ID 不跨两从、突发锁定、响应配对、无溢出、复位清零）。
- 补充：同 ID 同从保序门禁（读 + 写 B）；有界公平/活性（仲裁器 ≤N-1 插队、无进展看门狗）；独立仲裁器验证；seed manifest；preflight 工具/库探测；每条负向用例的具体注入缺陷。
- 时序修正（针对 AC-15）：`make fg` + `simfile_rtl.f` 填充发生在 RTL/TB 就绪后（task6），在 lint/dc_link（task13/task14）之前。

### Resolved Disagreements
- AC 具体性 vs “按 DEC 决定硬度”的措辞：去除 AC 正文中的硬度悬置，AC 直接写成草案 §13 的具体门禁；DEC-1/DEC-2/DEC-3 改为对这些草案门禁的用户确认。用户已确认覆盖率（功能 100% / 代码 ≥95%）与时序（10ns 收敛）为**硬性门禁**。
- DEC-4 撤销：固定 4×4 由草案 §6 决定，仅保留为 FUT-3。
- 波形离线复核：保留为硬性交付项（§11.6/§13.6 意图 + 0 违例），由首轮可行性 spike 降风险；用户澄清 FsdbReader 只是首选方法，允许等效的良好替代方法（DEC-3）——复核范围与 0 违例门禁不变。
- 后端工具/库可用性：由 preflight 阻塞检查处理（task0/M0），不再以 AC 硬度含糊表达；用户选择**硬性阻塞**（DEC-5）：缺失工具/库时该门禁必须先获得工具方可完成本回路。

### Convergence Status
- Final Status: `converged`（2 轮 Claude↔Codex 收敛；Round 2 无 REQUIRED_CHANGES、无高影响分歧；DEC-1/2/3/5 已由用户决策解决）。

## Pending User Decisions

以下决策已在规划阶段由用户解决（保留记录以便追溯；Decision Status 非 PENDING）。

- DEC-1: 覆盖率门禁硬度（功能 100% / 代码 ≥95%）。
  - Claude Position: 默认按 §13.3 取硬性门禁。
  - Codex Position: 要求当前 AC 为具体门禁；硬度由用户确认。
  - Tradeoff Summary: 硬性=确定性验收但收敛成本高；方向性=灵活但削弱 DoD。草案为已评审规格。
  - Decision Status: 硬性门禁（依据 §13.3）。
- DEC-2: DC 时序 10ns/100MHz 硬度。
  - Claude Position: 默认按 §13.4 取硬性门禁。
  - Codex Position: 同上，硬度由用户确认；§14 提示 10ns 为保守起步。
  - Tradeoff Summary: 硬性=保证 0.13µm 收敛；方向性=允许关键路径留待未来 skid。
  - Decision Status: 硬性门禁（依据 §13.4）。
- DEC-3: 波形离线复核方法与硬度。
  - Claude Position: 复核为硬性交付（0 违例），方法以 FsdbReader 为首选并先做 spike。
  - Codex Position: FsdbReader 操作风险高（Verdi 2018 API/绑定/信号名冻结），建议先 spike。
  - Tradeoff Summary: 复核是 scoreboard/SVA 之外的独立第二信源，价值高；工具实现存在环境风险。
  - Decision Status: 波形级独立复核为硬性交付项（0 违例）；实现方法以 FsdbReader 为首选，允许等效的良好替代方法（用户决定）。
- DEC-5: 后端工具/库不可用时的策略。
  - Claude Position: 由 preflight 暴露阻塞；策略需用户定。
  - Codex Position: 应作为前置阻塞检查，而非 AC 硬度含糊项。
  - Tradeoff Summary: 硬性阻塞=保证门禁真正运行但依赖环境；条件延后=本回路可在可用门禁上完成。
  - Decision Status: 硬性阻塞——缺失工具/库时该门禁必须先获得工具方可完成本回路（不降级、不延后）。

## Implementation Notes

### Code Style Requirements
- 实现代码与注释**不得**包含计划/流程术语，如 “AC-”“Milestone”“Step”“Phase”“task”“DEC-” 等工作流标记；这些仅用于本计划文档。
- 代码中只用英文标识与注释，注释说明意图/约束/边界。
- 使用贴合领域的描述性命名（如 `wr_active_slave`、`rd_id_table`、`wsrc_fifo`、`err_slave`），不使用计划编号。

--- Original Design Draft Start ---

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

--- Original Design Draft End ---
