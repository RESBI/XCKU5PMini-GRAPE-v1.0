// ==============================================================================
// rtl/grape_config.vh
//
// Performance profile selector & fallback configuration for XCKU5P-Mini GRAPE.
// Target part: xcku5p-ffvb676-1-e (speed grade -1)
//
// Select ONE profile below (or override via Vivado verilog_define):
//   GRAPE_PROFILE_MAX      : 64 pipes x 8-way VMP @ 300 MHz = 729.6 GFLOPS (Default)
//   GRAPE_PROFILE_EXTREME  : 80 pipes x 8-way VMP @ 300 MHz = 912.0 GFLOPS (High LUT)
//   GRAPE_PROFILE_BALANCED : 48 pipes x 8-way VMP @ 250 MHz = 456.0 GFLOPS (Fallback L1)
//   GRAPE_PROFILE_SAFE     : 32 pipes x 8-way VMP @ 200 MHz = 243.2 GFLOPS (Fallback L2)
// ==============================================================================
`ifndef GRAPE_CONFIG_VH
`define GRAPE_CONFIG_VH

`ifndef GRAPE_PROFILE_EXTREME
`ifndef GRAPE_PROFILE_BALANCED
`ifndef GRAPE_PROFILE_SAFE
    `define GRAPE_PROFILE_MAX
`endif
`endif
`endif

`ifdef GRAPE_PROFILE_EXTREME
    `define GRAPE_NUM_PIPES     80
    `define GRAPE_FREQ_MHZ      300
    `define GRAPE_PROFILE_ID    8'd3
`elsif GRAPE_PROFILE_MAX
    `define GRAPE_NUM_PIPES     64
    `define GRAPE_FREQ_MHZ      300
    `define GRAPE_PROFILE_ID    8'd2
`elsif GRAPE_PROFILE_BALANCED
    `define GRAPE_NUM_PIPES     48
    `define GRAPE_FREQ_MHZ      250
    `define GRAPE_PROFILE_ID    8'd1
`else
    `define GRAPE_NUM_PIPES     32
    `define GRAPE_FREQ_MHZ      200
    `define GRAPE_PROFILE_ID    8'd0
`endif

`define GRAPE_VMP_WAYS          8
`define GRAPE_VMP_LOG2          3
`define GRAPE_BATCH_I           (`GRAPE_NUM_PIPES * `GRAPE_VMP_WAYS)

// On-chip UltraRAM j-particle cache depth (power of 2; 65536 * 16B = 1 MB)
`define GRAPE_JBUF_DEPTH        65536
`define GRAPE_JBUF_AW           16

// Indirect tree index BRAM depth (GRAPE-9 style; 16384 * 4B = 64 KB)
`define GRAPE_IND_DEPTH         16384
`define GRAPE_IND_AW            14

// 17-bit LNS format constants: {s[1b], nz[1b], e[6:0], m[7:0]}
// Bias B_e = 32 for coordinates/distances (Q7.8 unsigned log magnitude)
`define GRAPE_LNS_BIAS          7'd32
`define GRAPE_AXI_DATA_W        128
`define GRAPE_AXI_ADDR_W        32

`endif
