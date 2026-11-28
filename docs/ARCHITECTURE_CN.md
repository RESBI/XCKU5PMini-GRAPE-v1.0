# XCKU5PMini-GRAPE-v1.0 硬件架构与数学原理设计文档

[English](ARCHITECTURE.md) | **简体中文**

本文档详细说明 **XCKU5PMini-GRAPE-v1.0**（目标板卡：**精能冠 XCKU5PMini**，`xcku5p-ffvb676-1-e`）的引力物理模型、17-bit 对数数制（LNS）数学推导、系统级片上数据通路、19 级 `II=1` 流水线微架构、8-Way VMP 零冒险机制以及面向 `-1` 速度等级器件的 300 MHz 时序收敛策略。

---

## 1. 物理模型与二次幂定点映射

### 1.1 软化牛顿引力方程

对于包含 $N$ 颗质点的无碰撞自引力系统，在 Plummer 软化长度 $\epsilon$ 下，第 $i$ 颗目标粒子（$i$-particle）受到其余所有源粒子（$j$-particle）的引力加速度 $\mathbf{a}_i$ 与引力势 $\phi_i$ 为：

```math
\mathbf{a}_i = -G \sum_{j=1,\, j\ne i}^{N} m_j \frac{\mathbf{r}_i - \mathbf{r}_j}{\left(\|\mathbf{r}_i - \mathbf{r}_j\|^2 + \epsilon^2\right)^{3/2}}, \qquad \phi_i = -G \sum_{j=1,\, j\ne i}^{N} \frac{m_j}{\left(\|\mathbf{r}_i - \mathbf{r}_j\|^2 + \epsilon^2\right)^{1/2}}
```

采用标准 Hénon 无量纲单位（$G=1$，总质量 $M=\sum m_j = 1$）。记相对位移 $\Delta\mathbf{r}_{ij} = (\Delta x, \Delta y, \Delta z) = \mathbf{r}_i - \mathbf{r}_j$，软化平方距离 $r_s^2 = \Delta x^2 + \Delta y^2 + \Delta z^2 + \epsilon^2$。

### 1.2 严格二次幂定点坐标与质量映射

为在最小位宽下兼顾高动态范围与无额外舍入的反量化，上位机采用严格二次幂缩放将双精度物理量映射到硬件定点数：

```math
X = \mathrm{round}\left(x \cdot 2^{p_x}\right) \in [-2^{31}, 2^{31}-1], \qquad M_j = \mathrm{round}\left(m_j \cdot 2^{p_m}\right)
```

在默认盒长 $L_{\text{box}} = 64.0$ 下，取 $p_x = 26$、$p_m = 2p_x = 52$。此时空间坐标分辨率为 $2^{-26} \approx 1.49 \times 10^{-8}$ Hénon 单位，且满足 $m_{\text{scale}} / x_{\text{scale}}^2 = 2^{52} / (2^{26})^2 = 1$，使加速度反量化因子精确化简为纯移位 $2^{-S_{\mathrm{shift}}}$，势能反量化因子为 $2^{-(S_{\mathrm{shift}}+p_x)}$。硬件在第一级直接执行 32-bit 模 $2^{32}$ 二进制补码减法，天然支持周期边界折返（当 $L_{\text{box}}$ 远大于星团尺度并居中质心时等价于开放边界）。

---

## 2. 17-bit 对数数制（LNS）算术原理

### 2.1 数制编码与无偏 Fix2Log（`rtl/grape_fix2log.v`）

经典 GRAPE-5 架构的核心在于将 $r_s^{-3/2}$ 所需的乘法、开方与除法转化为对数域的加减与移位。本工程在流水线内部使用 17-bit LNS 格式：

```math
\mathcal{L}(x) = \left\{\,\underbrace{s}_{1\text{b}},\; \underbrace{nz}_{1\text{b}},\; \underbrace{e[6:0]}_{7\text{b}},\; \underbrace{m[7:0]}_{8\text{b}}\,\right\}, \qquad |x| = \begin{cases} 0, & nz = 0, \\ 2^{\,e + m/256}, & nz = 1. \end{cases}
```

其中无符号对数幅值 $L = e + m/256$ 采用 **Q7.8** 定点格式（7 位整数指数 $e$，8 位小数尾数 $m$）。对于非零 32-bit 补码差值 $\Delta x$，设 $|\Delta x|$ 的最高有效位（LOD）位置为 $k = \lfloor \log_2 |\Delta x| \rfloor \in [0, 30]$，经桶形移位器左对齐后取紧随前导 1 之后的 8 位作为索引 $u \in [0, 255]$，查询 256×8-bit 无偏对数表：

```math
\mathrm{LUT}_{\text{f2l}}[u] = \mathrm{round}\left(256 \cdot \log_2\left(1 + \frac{u + 0.5}{256}\right)\right)
```

引入 $+0.5$ 中点偏移可消除截断导致的系统性负偏置，使单次 Fix2Log 转换的均方根相对误差控制在 $\sigma_{\text{f2l}} \approx \frac{\ln 2}{\sqrt{12}\cdot 256} \approx 0.078\%$。

### 2.2 高斯对数加法器与 $d < 8.0$ 截断（`rtl/grape_log_add.v`）

坐标平方在对数域退化为左移 1 位：$L(\Delta x^2) = 2 L(|\Delta x|) = L(|\Delta x|) \ll 1$。计算平方和 $r_s^2 = (\Delta x^2 + \Delta y^2) + (\Delta z^2 + \epsilon^2)$ 时，对两个正数的对数 $A = \log_2 a$、$B = \log_2 b$，令 $M = \max(A, B)$、$d = |A - B| \ge 0$，利用高斯对数恒等式：

```math
\log_2(2^A + 2^B) = M + \Phi(d), \qquad \Phi(d) \triangleq \log_2\left(1 + 2^{-d}\right)
```

在 Q7.8 格式下（1 ULP $= 2^{-8}$），当 $d \ge 8.0$ 时有 $\Phi(d) \le 2^{-8}/\ln 2$，其对真实和值的相对贡献小于 $2^{-8} \approx 0.39\%$。因此硬件仅对 $d \in [0, 8.0)$（11 位地址 $d_{\text{idx}} \in [0, 2047]$）在 1 块 `RAMB18E2` 中构建 2048×8-bit 查找表；当高位 `w_diff[14:11] != 4'd0` 时直接掩码输出 $\Phi(d)=0$。两级二叉树（共 3 个 `grape_log_add` 实例）即可完成四项平方和。

### 2.3 无乘法器 $-3/2$ 次幂与动态 Log2Fix（`rtl/grape_log2fix.v`）

得到 $L(r_s^2)$ 后，引力标量因子与势能对数仅用移位与加减即可求得：

```math
L_c = L(m_j) - \left(L(r_s^2) + \left(L(r_s^2) \gg 1\right)\right), \qquad L_\phi = L(m_j) - \left(L(r_s^2) \gg 1\right)
```

各方向力对数通过一次加法与 SRL 延迟对齐的坐标对数相加得到：$L(|f_\alpha|) = L_c + L(|\Delta\alpha|)$（$\alpha = x, y, z$），同时对 $i=j$（$\Delta x = \Delta y = \Delta z = 0$）置位自作用掩码。

最后，Stage S6 将有符号 Q8.8 对数 $L_{\text{in}} = e_s + m/256$ 还原为 64-bit 补码定点数进行线性累加。结合主机下发的全局移位参数 $S_{\text{shift}} \in [0, 63]$：

```math
F_{\mathrm{mag}} = \left\lfloor \mathrm{LUT}_{\text{l2f}}[m] \cdot 2^{\,e_s + S_{\text{shift}} - 9} \right\rfloor, \qquad \mathrm{LUT}_{\text{l2f}}[m] = \mathrm{round}\left(512 \cdot 2^{m/256}\right) \in [512, 1023]
```

其中 $\mathrm{LUT}_{\text{l2f}}$ 为 Q1.9 格式 256×10-bit `RAMB18E2` 表，移位器内置下溢清零与上溢饱和钳位，再按符号位条件取反。

---

## 3. 系统级片上架构与数据流

```mermaid
flowchart TB
    subgraph PCIE_CLK["XDMA 时钟域 (125 MHz)"]
        XDMA["XDMA PCIe Gen3 x4<br/>M_AXI (128-bit) + M_AXI_LITE (32-bit)"]
        CW["clk_wiz_0 (MMCM)<br/>125 MHz → 300 MHz"]
    end

    subgraph DDR_CLK["MIG DDR4 时钟域 (100 MHz 参考晶振)"]
        SC["AXI SmartConnect<br/>跨时钟域异步桥"]
        MIG["MIG DDR4 1 GB<br/>MT40A512M16HA-075E"]
    end

    subgraph CMP_CLK["计算核心时钟域 (300 MHz · grape_top)"]
        CSR["BAR0 CSR 寄存器组<br/>0x00..0x50 + 2-FF CDC"]
        FSM["主控 FSM<br/>IDLE→LOAD_J→LOAD_I→RUN→DRAIN→WB"]
        DMA["grape_axi_dma<br/>128b 读写 · 4KB 拆包<br/>2-entry Skid · XOR-16"]
        JBUF["URAM JBUF<br/>32×URAM288 (1 MB)<br/>65,536 × 128-bit · 3 级流水读"]
        BCAST["2 级 dont_touch 广播树<br/>Root Reg → 8 Cluster Regs"]
        subgraph ARRAY["grape_pipe_array (8 Clusters × 8 Pipes = 64 Pipes)"]
            C0["Cluster 0 (Pipes 0..7)"]
            C1["Cluster 1..6 (Pipes 8..55)"]
            C7["Cluster 7 (Pipes 56..63)"]
        end
        RDTREE["4 周期流水读回树<br/>RAM32M → 8:1 Cluster Mux → Root Mux"]
    end

    XDMA -->|AXI4-Lite| CSR
    XDMA -->|M_AXI| SC
    XDMA -->|125 MHz| CW
    SC <--> MIG
    SC <-->|S01_AXI 128b| DMA
    CSR --> FSM
    FSM --> DMA
    DMA -->|j-particles| JBUF
    DMA -->|i-particles| BCAST
    JBUF --> BCAST
    BCAST --> C0 & C1 & C7
    C0 & C1 & C7 --> RDTREE --> DMA
```

### 主控状态机（`rtl/grape_top.v`）

单次硬件启动（写 `CTRL.START = 1`）执行如下批处理循环：
1. **参数合法性校验**：两级寄存校验 `N_I > 0`、`N_J \in [1, 65536]`、DDR4 校准完成（`calib_s1`）及 16B 地址对齐；非法则立即置 `err_code` 并返回 `DONE`。
2. **`LOAD_J`**：由 `grape_axi_dma` 从 `DDR_J_BASE` 一次性将 $N_J$ 颗源粒子（每颗 16 字节）读入片上 1 MB UltraRAM `JBUF`。
3. **目标粒子分批循环**（每批处理 `BATCH_I = NUM_PIPES × VMP_WAYS = 512` 颗 $i$-particle）：
   - **`LOAD_I`**：从 `DDR_I_BASE` 读取最多 512 颗 $i$-particle，写入各物理流水线的 8 路 `RAM32M` 上下文存储，并清零 64-bit 累加器。
   - **`RUN`**：对 `JBUF` 中全部 $N_J$ 颗 $j$-particle 顺序流式广播；每颗 $j$-particle 连续保持 8 拍，同时 `vmp_sel` 从 `0` 轮转至 `7`。
   - **`DRAIN`**：等待 19 级流水线及广播延迟完全排空。
   - **`WB`**：通过 4 周期流水读回树依次读出该批全部有效 $i$-particle 的 256-bit 结果（2 拍 128-bit：`{fy, fx}` 与 `{pot, fz}`），经 `grape_axi_dma` 写回 `DDR_OUT_BASE`，并由写通道对最后一批提交的 128-bit beat 计算实时 XOR-16 校验和。
4. 全部 $N_I$ 颗粒子完成后，置位 `STATUS.DONE`、锁存 64-bit 周期计数器 `CYCLES_LO/HI`，若 `IRQ.EN=1` 则触发 MSI-X 中断。

---

## 4. 19 级 II=1 流水线与 8-Way VMP 零冒险机制

### 4.1 流水线微架构（`rtl/grape_lns_pipe.v`）

```mermaid
flowchart LR
    S1["S1 (T+1)<br/>32b 补码减法<br/>dx, dy, dz<br/>自作用检测"]
    S2["S2 (T+2..T+4)<br/>3× Fix2Log<br/>LOD+移位+RAMB18<br/>DOA_REG=1"]
    S3A["S3a (T+5..T+7)<br/>2× LogAdd<br/>L(dx²+dy²)<br/>L(dz²+ε²)"]
    S3B["S3b (T+8..T+10)<br/>1× LogAdd<br/>L(r_s²)"]
    S4["S4 (T+11)<br/>移位加减<br/>L_c = L(m)-1.5L(r²)<br/>L_φ = L(m)-0.5L(r²)"]
    S5["S5 (T+12)<br/>SRL 对齐坐标<br/>L(f_x,y,z) 合成<br/>自作用清零"]
    S6["S6 (T+13..T+16)<br/>4× Log2Fix<br/>BRAM→DOA_REG<br/>→移位→取反"]
    S7A["S7a (T+17)<br/>读 RAM32M<br/>低 32-bit"]
    S7B["S7b (T+18)<br/>低 32b 加法写回<br/>+ 读高 32-bit"]
    S7C["S7c (T+19)<br/>高 32b 带进位<br/>加法写回"]

    S1 --> S2 --> S3A --> S3B --> S4 --> S5 --> S6 --> S7A --> S7B --> S7C
```

| 流水段 | 周期偏移 | 模块 / 操作 | 关键资源与时序要点 |
| :--- | :--- | :--- | :--- |
| **S1** | `T+1` | 32-bit PBC 补码减法 `dx, dy, dz` + 自作用检测 | 3×32b CARRY8，读 `RAM32M` 中 `i_x, i_y, i_z` |
| **S2** | `T+2..T+4` | 3 路 `grape_fix2log`（绝对值+LOD $\to$ 移位 $\to$ BRAM） | 3 块 `RAMB18E2`，`DOA_REG=1` 吸收输出寄存 |
| **S3a** | `T+5..T+7` | 2 路 `grape_log_add` 并行求 $L(\Delta x^2+\Delta y^2)$ 与 $L(\Delta z^2+\epsilon^2)$ | 2 块 `RAMB18E2`，并行算 `a-b`/`b-a` 消串行进位 |
| **S3b** | `T+8..T+10` | 1 路 `grape_log_add` 合并得 $L(r_s^2)$ | 1 块 `RAMB18E2` |
| **S4** | `T+11` | 计算 $L_c$ 与 $L_\phi$（纯移位加减） | 零 DSP、零乘法器 |
| **S5** | `T+12` | 合并 SRL 延迟对齐的 $L(\Delta x,\Delta y,\Delta z)$ 与 $L_c$，施加自作用掩码 | SRL16E 延迟匹配，节省 FF |
| **S6** | `T+13..T+16` | 4 路 `grape_log2fix`（BRAM $\to$ `DOA_REG=1` $\to$ 64b 移位 $\to$ 补码取反） | 4 块 `RAMB18E2`（256×10b Q1.9） |
| **S7a** | `T+17` | 寄存读取 `RAM32M` 累加器低 32-bit | 无 CARRY8 |
| **S7b** | `T+18` | 低 32-bit 加法并写回 `RAM32M`，同步寄存读高 32-bit | 1 级 32b CARRY8，保留进位 `c_out` |
| **S7c** | `T+19` | 高 32-bit 带进位加法并写回 `RAM32M` | 1 级 32b CARRY8 |

### 4.2 8-Way VMP 零 RAW 冒险严格保证

在 300 MHz（周期 $3.333\text{ ns}$）下，单周期完成 64-bit `RAM32M` 读-改-写（8 级 CARRY8 + 分布式 RAM 路由）难以闭合时序。将 64-bit 累加拆分为 S7a $\to$ S7b $\to$ S7c 后，单拍关键路径缩短为 32-bit 加法，其读后写（RAW）冒险窗口为：

```math
L_{\text{RAW}} = 2\text{ cycles}
```

由于每条物理流水线按时间复用承载 $V = 8$ 颗虚拟目标粒子（`vmp_sel` $= 0,1,\dots,7$ 循环轮转，每颗 $j$-particle 连续保持 8 拍），同一 `vmp_id` 再次进入 S7a 的复现周期为：

```math
T_{\text{revisit}} = 8\text{ cycles} > L_{\text{RAW}} = 2\text{ cycles}
```

因此在无需任何前递旁路（forwarding）或停顿气泡的条件下，硬件严格保证 **零 RAW 数据冒险**，同时将单批处理容量扩大 8 倍（$64 \times 8 = 512$），把 DDR4 读回延迟摊薄 8 倍。

---

## 5. 300 MHz 时序收敛与工程加固要点

在 `-1` 速度等级 `xcku5p-ffvb676-1-e` 上实现 82.27% LUT 占用与 300 MHz 零违例收敛，依赖以下关键设计：

1. **`RAMB18E2` 输出寄存器吸收（`DOA_REG=1`）**：所有 LNS 查找表 ROM 均移除异步复位与输出多路选择，确保 Vivado 自动开启硬核 `DOA_REG=1`，将 BRAM 输出延迟 $T_{\text{cko}}$ 降至约 $0.24\text{ ns}$。
2. **并行差值减法**：`grape_log_add.v` 在 Stage 1 同时计算 $a-b$ 与 $b-a$，直接以符号位选择正差值 $|a-b|$ 寻址 BRAM，消除“比较后再求差”的双级进位链。
3. **显式两级 `dont_touch` 广播树与 4 周期读回树**：64 条流水线均分为 8 个 Cluster，顶层广播信号（`j_valid`、`vmp_sel`、`j_x/y/z/mass`、`acc_clr`、`eps2_log`、`scale_shift` 及读地址）经顶层寄存 $\to$ 8 个 Cluster 寄存 $\to$ 局部 8 条 Pipe，避免高扇出网络拥塞。
4. **3 级流水 UltraRAM 读出**：`JBUF`（32×URAM288）配置 3 级流水输出寄存器吸收 `OREG_A` 与级联延迟，主控提前 3 拍预取以保持无缝流式供给。
5. **AXI4 DMA 防挂死机制**：`grape_axi_dma.v` 写通道内置 2-entry skid buffer 消除 50% 吞吐气泡，所有突发严格按 4 KB 边界拆分（最大 16 beats = 256 B），并支持异常中止时的安全排空（read drain）与零填充（write zero-fill），防止 AXI SmartConnect 死锁。
6. **跨时钟域（CDC）与约束规范**：125 MHz XDMA 域与 300 MHz 计算域间的准静态控制/状态信号全部采用标量 2-FF 同步器（`calib_s0/s1`、`lnk_s0/s1`、`irq_ack_s0/s1`、`ext_s0/s1`、`lock_s0/s1`）并在 `constrs/grape.xdc` 中逐行展开约束（严禁 `foreach` 展开，确保与 Vivado 工具链兼容）。

---

## 6. Vivado 2024.2 物理实现汇总

| 资源 / 时序项 | 实测使用量 | 器件总量 / 约束 | 利用率 / 状态 |
| :--- | ---: | ---: | :--- |
| **CLB LUTs**（含 20,649 LUTRAM/SRL） | 178,497 | 216,960 | **82.27%** |
| **CLB Registers (FF)** | 167,876 | 433,920 | 38.69% |
| **Block RAM Tile**（75 R36 + 385 R18） | 267.5 | 480 | 55.73% |
| **UltraRAM (URAM288)** | 32 | 64 | 50.00% |
| **DSP48E2** | 3 | 1,824 | 0.16% |
| **CARRY8** | 9,026 | 27,120 | 33.28% |
| **可布线网络（Routable Nets）** | 322,482 | 322,482 | **0 Routing Errors** |
| **Setup / Hold 裕量（300 MHz）** | +0.072 ns / +0.010 ns | 3.333 ns | **MET（550,633 端点零违例）** |

全片最差建立时间路径（`WNS = +0.072 ns`）位于 Cluster 7 读回多路选择路径，仅含 2 级组合逻辑（逻辑延迟 `0.362 ns`，占 10.94%；布线延迟 `2.946 ns`，占 89.06%），表明 64 条流水线 @ 300 MHz 已接近该器件在 82%+ LUT 利用率下的布线拥塞拐点。更多跨平台对比与 64K 60,000 步实测物理分析，请参阅 `docs/` 目录下的完整技术报告 PDF。
