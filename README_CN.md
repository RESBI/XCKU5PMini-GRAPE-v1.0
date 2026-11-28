# XCKU5PMini-GRAPE-v1.0

[English](README.md) | **简体中文**

![精能冠 XCKU5PMini 开发板](docs/images/IMG_20261121_165633.jpg)

面向 **精能冠 XCKU5PMini** 开发板（AMD/Xilinx Kintex UltraScale+ `xcku5p-ffvb676-1-e`，`-1` 速度等级，PCIe Gen3 x4，板载 1 GB DDR4）实现的无碰撞天体物理 $N$ 体直接求和引力加速器工程（v1.0）。

设计采用无乘法器 **17-bit 对数数制（LNS）** 计算流水线与 **64 条物理流水线 × 8 路虚拟多流水线（512 VMP）** 阵列，在 Vivado 2024.2 中于 **300 MHz** 时钟域实现零时序违例收敛（`WNS = +0.072 ns`）。实测在 $N=262{,}144$ 规模下硬件持续吞吐达 **18.76 Gpps**（等效 **713.0 GFLOPS**，峰值效率 97.7%），Plummer 球力 RMS 相对误差 **0.1440%**（满足 GRAPE-5 $\le 0.35\%$ 规范），并完成了 64K 粒子 60,000 步（3.94 小时）的连续满载运行验证。

> [!WARNING]
> **功耗与散热安全警告**
>
> 本工程默认配置（64 管 @ 300 MHz，CLB LUT 占用 82.27%）在长时间满载运行期间会产生较高的动态功耗与芯片发热量。上板测试及长时模拟时，请务必通过 Vivado Hardware Manager 的 SYSMON 持续观察 FPGA 结温，并确保机箱风道畅通。
>
> 如需进行数小时以上的连续满载计算，在有必要且具备动手条件的情况下，可考虑加强主动风冷或更换规格更高的散热器；但请务必注意：**无论是长期过热运行，还是更换散热器过程中的不当操作（如受力不均压损芯片、导热界面接触不良或短路周边元件），均有可能导致开发板永久损坏。** 若散热条件受限，建议优先选择降频/缩减管线档位（`BALANCED` 250 MHz 或 `SAFE` 200 MHz）。

---

## 1. 背景：东京大学 GRAPE 项目与本工程对标定位

**GRAPE（GRAvity PipE）** 是由东京大学杉本大一郎（Daiichiro Sugimoto）、牧野淳一郎（Junichiro Makino）、伊藤智义（Tomoyoshi Ito）、戎崎俊一（Toshikazu Ebisuzaki）及后续加入的泰地真弘人、福重俊幸、川井敦等学者自 1989 年发起的专用天体物理 $N$ 体超级计算机项目（[Sugimoto et al. 1990](https://www.singulium.org/paper?doi=10.1038%2F345033a0)；[Makino & Saitoh 2012, PTEP](https://academic.oup.com/ptep/article/2012/1/01A303/1568935)）。其核心思想是将引力 $N$ 体模拟中占 99% 以上计算量的 $O(N^2)$ 成对引力求和固化为专用数字流水线协处理器，而将 $O(N)$ 轨道积分与控制留在通用宿主机中。

GRAPE 家族遵循经典的**奇偶世代分工**：
- **奇数代**（GRAPE-1 / 3 / 5 / 7 / 9-G5）：面向**无碰撞系统**（星系演化、暗物质晕、大尺度结构），采用紧凑的对数数制（LNS）流水线换取高管线密度与高性价比。
- **偶数代**（GRAPE-2 / 4 / 6 / 9-G6）：面向**强碰撞系统**（球状星团致密核心、双黑洞），采用高精度浮点/宽位宽定点硬件并支持四阶 Hermite 积分（同步计算加加速度 Jerk）。

**本工程（v1.0）的对标定位**：
- **架构与数值精度对标 GRAPE-5**：本工程采用与 [GRAPE-5（Kawai et al. 2000, PASJ）](https://academic.oup.com/pasj/article-abstract/52/4/659/2949247) 一致的奇数代无碰撞路线——32-bit 二进制补码定点坐标、17-bit LNS 内部算术（`1s + 1nz + 7e + 8m`）、64-bit 定点累加及虚拟多流水线（VMP），不含 Hermite Jerk 通路；借助无偏 `+0.5` 中点查找表，实测力 RMS 相对误差压低至 **0.1440%**（GRAPE-5 为约 **0.3%**）。
- **FPGA 形态与单卡算力对标 GRAPE-7**：在硬件实现载体上，本工程对应以商用 FPGA 替代定制 ASIC 的 [GRAPE-7（Kawai & Fukushige 2006）](https://www.semanticscholar.org/paper/%24158-GFLOPS-astrophysical-N-body-simulation-with-Kawai-Fukushige/fc22c47501458191f43a82ab9d27c37e9fa0860d)（默认运行 GRAPE-5 等效无碰撞流水线），以单颗入门级 Kintex UltraScale+ 芯片实现了介于 6 片 Cyclone II 的 GRAPE-7 Model 600 与 4 片 Cyclone III 的 GRAPE-7 Model 800 之间的算力水平。

---

## 2. 核心指标与对标代际性能对比

### 2.1 本工程实测指标（默认 `MAX` 档位）

| 指标项 | v1.0 实测值（默认 `MAX` 档位） | 说明 |
| :--- | :--- | :--- |
| **目标硬件** | 精能冠 XCKU5PMini（`xcku5p-ffvb676-1-e`） | PCIe Gen3 x4（XDMA）+ 1 GB DDR4 |
| **计算阵列** | 64 条物理流水线 × 8-Way VMP = 512 虚拟管线 | 计算主频 300 MHz，理论峰值 **19.20 Gpps / 729.6 GFLOPS** |
| **逻辑与存储占用** | LUT 82.27% · FF 38.69% · BRAM 55.73% · URAM 50.00% · DSP 0.16% | 仅使用 3 个 DSP48E2（无乘法器 LNS 架构） |
| **时序收敛** | `WNS = +0.072 ns`，`WHS = +0.010 ns` | Vivado 2024.2，550,633 个端点零违例 |
| **数值精度（Plummer $N=2{,}048, \epsilon=0.02$）** | Force RMS **0.1440%**，Pot RMS **0.0894%** | 对比主机 IEEE-754 FP64 参考值，DMA XOR-16 校验匹配 |
| **多规模持续吞吐** | 16K: 17.24 · 64K: 18.67 · 128K: 18.73 · 256K: **18.76 Gpps** | $N > 65{,}536$ 时上位机自动 J-分块，256K Wall 吞吐 18.51 Gpps |
| **长时稳定性（64K 60,000 步）** | 连续运行 3.94 小时，恒定 **18.67 Gpps**，`csum_fail = 0` | 末态能量漂移 $|\Delta E/E_0| = 4.49\times 10^{-5}$ |

### 2.2 与对标 GRAPE 世代（GRAPE-5 / GRAPE-7）性能对比

为避免不同文献采用 `30 ops/pair` 与 `38 ops/pair` 造成的口径偏差，下表统一按**有向粒子对吞吐（Gpps）**及**统一 `38 ops/pair` 等效 GFLOPS** 进行对比：

| 系统 | 年份与器件形态 | 流水线 × 主频 | 理论峰值 (Gpps) | 等效峰值 (@38 ops) | 力 RMS 误差 | 典型板卡功耗 | 主机接口 |
| :--- | :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| **[GRAPE-5](https://arxiv.org/pdf/astro-ph/9909116)**（整板） | 1999 · 8× G5 定制 ASIC（0.5 µm） | 16 物理（96 VMP）@ 80 MHz | 1.28 Gpps | 48.6 GFLOPS* | ~0.3% | ~70 W | PCI (PHIB+Hlink) |
| **[GRAPE-7 M600](http://www.kfcr.jp/grape7-e.html)** | 2006 · 6× Cyclone II (EP2C70) | 120 物理 @ 100 MHz | 12.00 Gpps | 456.0 GFLOPS | ~0.3% | 20–30 W | PCI-X / PCIe x4 |
| **[GRAPE-7 M800](http://www.kfcr.jp/grape7-e.html)** | 2006 · 4× Cyclone III (EP3C120) | 128 物理 @ 170 MHz | 21.76 Gpps | 827.0 GFLOPS | ~0.3% | ~30 W | PCIe x16 |
| **XCKU5PMini-GRAPE-v1.0** | **2026 · 1× XCKU5P（16 nm FPGA）** | **64 物理（512 VMP）@ 300 MHz** | **19.20 Gpps**（实测 **18.76**） | **729.6 GFLOPS**（实测 **713.0**） | **0.1440%** | **~15–20 W** | **PCIe Gen3 x4** |

*\*注：GRAPE-5 原论文按 `30 ops/pair` 计为 `38.4 GFLOPS`，按统一 `38 ops/pair` 折算为 `48.6 GFLOPS`。*

可以看到，单张精能冠 XCKU5PMini 在峰值粒子对吞吐上约为整块 8 芯片 **GRAPE-5** 的 **15 倍**（同时力 RMS 误差降低约一半、功耗降至约 1/4），超过 6 片 FPGA 构成的 **GRAPE-7 Model 600** 约 **1.6 倍**，并达到 4 片 FPGA 旗舰 **GRAPE-7 Model 800** 峰值算力的约 **88%**。

---

## 3. 架构概览

系统分为主机接口域（125 MHz XDMA）、片外存储域（DDR4 MIG）与计算核心域（300 MHz MMCM）三个时钟域。主机通过 PCIe BAR0 配置控制寄存器，通过 DMA 将粒子数据写入 DDR4；计算引擎将源粒子（$j$-particle）缓存在片上 1 MB UltraRAM（`JBUF`，单次可容纳 65,536 颗粒子）中，再经两级显式寄存器广播树送入 8 个 Cluster（共 64 条 19 级 `II=1` 17-bit LNS 流水线）并行求解加速度与引力势。

```mermaid
flowchart LR
    Host["主机上位机<br/>GrapeHost / GrapeSim"]
    subgraph FPGA["精能冠 XCKU5PMini (xcku5p-ffvb676-1-e)"]
        XDMA["XDMA PCIe Gen3 x4<br/>125 MHz<br/>BAR0 CSR + H2C/C2H"]
        SC["AXI SmartConnect"]
        DDR["MIG DDR4 1 GB<br/>(粒子与结果缓存)"]
        subgraph CORE["grape_top (300 MHz 计算域)"]
            DMA["128-bit AXI4 DMA<br/>+ 实时 XOR-16 校验"]
            JBUF["1 MB URAM JBUF<br/>32×URAM288 (65,536 粒子)"]
            ARR["64 × 17-bit LNS 流水线<br/>8-Way VMP (512 虚拟管线)<br/>19 级 II=1 · 零 RAW 冒险"]
        end
    end

    Host <-->|PCIe Gen3 x4| XDMA
    XDMA <--> SC
    SC <--> DDR
    XDMA -->|AXI4-Lite CSR| CORE
    SC <-->|128-bit AXI4| DMA
    DMA --> JBUF --> ARR --> DMA
```

*关于 17-bit LNS 数学推导、19 级流水线微架构、8-Way VMP 零冒险证明及 300 MHz 时序收敛细节，请参阅 [架构设计文档](docs/ARCHITECTURE_CN.md)。关于 BAR0 寄存器表、DDR4 内存布局、粒子二进制打包与校验协议，请参阅 [软件通讯协议文档](docs/PROTOCOL_CN.md)。*

---

## 4. 从建工程到上板运行的完整流程

### 4.1 环境准备

- **FPGA 工具链**：AMD/Xilinx **Vivado 2024.2**（建议宿主机内存 $\ge 16\text{ GB}$；构建脚本默认 `-jobs 2` 以控制峰值内存占用）。
- **主机系统与驱动**：Windows 10/11 x64，已安装 Xilinx XDMA Windows 驱动（已验证兼容 `XDMA.sys 2017.4` 及后续版本）。
- **上位机编译环境**：无需安装 Visual Studio，直接使用 Windows 自带 .NET Framework 4.x 编译器（`%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`）。
- **数据分析与离线验证（可选）**：Python 3.9+（`numpy`、`matplotlib`）以及 `g++`（用于运行 `verif/` 下的 C++ LNS 单元验证）。

---

### 4.2 创建 Vivado 工程与生成比特流

项目通过 `scripts/build.tcl` 一键创建工程、导入 RTL 与引脚约束、生成 Block Design（`bd/grape_bd.tcl`）并执行综合、实现与比特流导出。支持通过 `-tclargs` 切换四种性能/功耗档位：

| 档位 (`-tclargs`) | 物理管线 × VMP | 计算主频 | 理论峰值（38 ops/对） | 适用场景 |
| :--- | :--- | :--- | :--- | :--- |
| **`MAX`（默认）** | **64 × 8 = 512** | **300 MHz** | **19.20 Gpps / 729.6 GFLOPS** | 默认实测版（LUT 82.27%，需注意散热） |
| **`BALANCED`** | 48 × 8 = 384 | 250 MHz | 12.00 Gpps / 456.0 GFLOPS | 功耗与时序更宽松的一级回退档位 |
| **`SAFE`** | 32 × 8 = 256 | 200 MHz | 6.40 Gpps / 243.2 GFLOPS | 低温/弱风道验证档位 |
| **`EXTREME`** | 80 × 8 = 640 | 300 MHz | 24.00 Gpps / 912.0 GFLOPS | 实验性探索档位（LUT 极高，不保证收敛） |

在仓库根目录打开 PowerShell，执行以下命令（按实际 Vivado 安装路径调整 `vivado.bat`）：

```powershell
# 1. 创建工程并完整构建默认 MAX 档位（约 1.5 小时）
D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\build.tcl -tclargs MAX

# 如散热条件有限，可改用 BALANCED (250 MHz) 或 SAFE (200 MHz)：
# D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\build.tcl -tclargs BALANCED
```

构建完成后，比特流输出在 `bitstreams/grape_pcie_top.bit`，资源与时序报告输出在 `reports/` 目录下。

**常见构建辅助脚本**：
- **断点续跑**：若 Windows 宿主机在 MIG PHY 生成阶段偶发退出，清理 `%TEMP%` 后可直接运行：
  ```powershell
  D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\resume_impl.tcl
  ```
- **修改 RTL 后增量重建**（自动重置受影响的 OOC 运行并重新实现）：
  ```powershell
  D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\rebuild.tcl
  ```

---

### 4.3 烧录比特流与 PCIe 枚举

1. 将精能冠 XCKU5PMini 插入主板 PCIe 插槽，连接 JTAG 下载器并确保辅助供电可靠。
2. 运行烧录脚本通过 JTAG 下载比特流：
   ```powershell
   D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\program.tcl
   ```
3. **重枚举 PCIe 设备**：由于 JTAG 热加载比特流后 Windows 不会自动重新识别新出现的 PCIe 端点，请**热重启（Restart，勿断电关机）Windows**，或在管理员权限 PowerShell 中尝试运行 `pnputil /scan-devices`。重启后在设备管理器中应能看到 Xilinx XDMA 设备正常就绪。

---

### 4.4 离线验证与板级自检

#### （1）离线 RTL 静态检查与 C++ 精度验证（上板前可选）

```powershell
# RTL 规则与结构静态检查
python verif\lint_rtl.py

# 编译并运行 17-bit LNS 单元与内核周期精确参考验证
g++ -O2 -std=c++17 verif\verify_lns_units.cpp -o verif\verify_lns_units.exe
verif\verify_lns_units.exe
g++ -O2 -std=c++17 verif\verify_nba_core.cpp -o verif\verify_nba_core.exe
verif\verify_nba_core.exe
```

#### （2）轻量级板级自检（`GrapeHost.exe`）

`GrapeHost.cs` 用于快速读取板卡寄存器（`ID`、`VER`、`STATUS`、`CAP`），执行 $N=1{,}024$ 级 FP64 对拍验证与指定规模测速：

```powershell
powershell -ExecutionPolicy Bypass -File sw\GrapeHost\build_sw.ps1
sw\GrapeHost\GrapeHost.exe 16384
```

正常输出应包含 `ID=0x47525035`、`VER=0x00010000`、`DMA Checksum: EXACT MATCH` 以及 `PHYSICS CHECK: PASS`。

---

### 4.5 上位机模拟引擎（`GrapeSim.exe`）使用指南

`GrapeSim.cs` 是完整的无碰撞 $N$ 体科学模拟上位机，内置 DKD 蛙跳积分、Plummer 双质量初始条件、自动 65,536 粒子 J-分块、双 CRC32 校验二进制快照/断点续算与 CPU FP64 对拍后端。

#### （1）编译上位机

```powershell
powershell -ExecutionPolicy Bypass -File sw\GrapeHost\build_sim.ps1
```

#### （2）精度验证与多规模基准测试

```powershell
# Plummer N=2,048 FP64 精度对拍 + 16K 吞吐测试
sw\GrapeHost\GrapeSim.exe --verify --benchmark 16384

# 64K / 128K / 256K 吞吐扩展性测试（N > 65,536 自动 J-分块）
sw\GrapeHost\GrapeSim.exe --benchmark 65536
sw\GrapeHost\GrapeSim.exe --benchmark 131072
sw\GrapeHost\GrapeSim.exe --benchmark 262144
```

#### （3）运行 INI 配置模拟与断点续算

`configs/` 目录预置了四套从快速验证到超大规模的双质量冷坍塌配置（`collapse_4k_fast.ini`、`collapse_8k_long.ini`、`collapse_64k_ultra.ini`、`collapse_128k_mega.ini`）：

```powershell
# 运行 4K 快速验证（约 1 分钟）
sw\GrapeHost\GrapeSim.exe --config configs\collapse_4k_fast.ini

# 运行 64K 双质量冷坍塌实验（6,000 步约 23 分钟）
sw\GrapeHost\GrapeSim.exe --config configs\collapse_64k_ultra.ini

# 命令行动态覆盖参数（例如延长演化时间至 t_end=120）
sw\GrapeHost\GrapeSim.exe --config configs\collapse_64k_ultra.ini --override simulation.t_end=120.0

# 从二进制断点文件原子续算
sw\GrapeHost\GrapeSim.exe --restart out\collapse_64k_ultra\collapse64k_latest.bin

# 切换 CPU FP64 后端进行同初值对比（仅建议小 N 使用）
sw\GrapeHost\GrapeSim.exe --config configs\collapse_4k_fast.ini --backend cpu
```

#### （4）一键基准 + 模拟 + 绘图流水线

```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_pilot_production.ps1 -Config configs\collapse_64k_ultra.ini
```

脚本将依次完成编译、精度与多规模测速、完整冷坍塌模拟，并调用 `scripts/analyze_collapse.py` 生成诊断曲线图与汇总数据。

---

## 5. 目录结构与文档索引

```text
XCKU5PMini-GRAPE-v1.0/
├── README.md                     # 英文 README
├── README_CN.md                  # 中文 README（本文档）
├── LICENSE                       # MIT License
├── bd/                           # Vivado Block Design 脚本 (grape_bd.tcl)
├── configs/                      # GrapeSim INI 模拟配置文件 (4K / 8K / 64K / 128K)
├── constrs/                      # 精能冠 XCKU5PMini 引脚与时序约束 (grape.xdc)
├── docs/
│   ├── ARCHITECTURE.md           # 硬件架构与数学原理文档 (EN)
│   ├── ARCHITECTURE_CN.md        # 硬件架构与数学原理文档 (CN)
│   ├── PROTOCOL.md               # 主机-FPGA 通讯与二进制文件协议 (EN)
│   ├── PROTOCOL_CN.md            # 主机-FPGA 通讯与二进制文件协议 (CN)
│   ├── XCKU5PMini_GRAPE_v1.0_Technical_Report_EN.pdf  # 完整技术报告 (EN)
│   ├── XCKU5PMini_GRAPE_v1.0_Technical_Report_CN.pdf  # 完整技术报告 (CN)
│   └── images/
│       └── IMG_20261121_165633.jpg
├── rtl/                          # Verilog RTL 源码 (LNS 流水线、阵列、AXI DMA、顶层)
├── scripts/                      # Vivado 构建/烧录 TCL、批量实验与后处理脚本
├── sim/                          # Verilog Testbench (tb_grape_top.v)
├── sw/
│   ├── GrapeHost/                # C# 上位机 (GrapeHost.cs / GrapeSim.cs) 与编译脚本
│   └── grape_golden.py           # Python 参考模型
└── verif/                        # 静态检查、AXI 模糊测试与 C++ LNS 精度验证
```

---

## 6. 致谢与声明

本项目由 **Resbi** 策划监制，**Gemini Neon** 规划实施。

本项目基于 [MIT License](LICENSE) 开源。
