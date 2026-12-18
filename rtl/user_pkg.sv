// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>

`include "obi/typedef.svh"

package user_pkg;

  //////////////////
  // User Manager //
  //////////////////

  // None


  ///////////////////////
  // User Subordinates //
  ///////////////////////

  // The base address of the user domain can be retrived from `croc_pkg::UserBaseAddr`
  // Recommended: place subordinates at 4KB boundaries (32'hXXXX_X000)

  /// Enum with user domain demultiplexer subordinate idxs (WSH-1 blocks, docs/regmap.md)
  typedef enum bit [3:0]  {   // 4 bits = croc_pkg::addr_map_rule_t idx width
    UserError  = 0,
    UserClkctl = 1,
    UserPinmux = 2,
    UserAon    = 3,
    UserSpi    = 4,
    UserI2s    = 5,
    UserSe     = 6,
    UserVad    = 7
  } user_demux_outputs_e;

  localparam int unsigned NumWshBlocks = 7;

  /// Address rules given to user domain demultiplexer: one 4 KiB window per WSH block
  localparam croc_pkg::addr_map_rule_t [NumWshBlocks-1:0] UserAddrMap = '{
    '{ idx: UserClkctl, start_addr: wsh_regs_pkg::CLKCTL_BASE, end_addr: wsh_regs_pkg::CLKCTL_BASE + 32'h1000 },
    '{ idx: UserPinmux, start_addr: wsh_regs_pkg::PINMUX_BASE, end_addr: wsh_regs_pkg::PINMUX_BASE + 32'h1000 },
    '{ idx: UserAon,    start_addr: wsh_regs_pkg::AON_BASE,    end_addr: wsh_regs_pkg::AON_BASE    + 32'h1000 },
    '{ idx: UserSpi,    start_addr: wsh_regs_pkg::SPI_BASE,    end_addr: wsh_regs_pkg::SPI_BASE    + 32'h1000 },
    '{ idx: UserI2s,    start_addr: wsh_regs_pkg::I2S_BASE,    end_addr: wsh_regs_pkg::I2S_BASE    + 32'h1000 },
    '{ idx: UserSe,     start_addr: wsh_regs_pkg::SE_BASE,     end_addr: wsh_regs_pkg::SE_BASE     + 32'h1000 },
    '{ idx: UserVad,    start_addr: wsh_regs_pkg::VAD_BASE,    end_addr: wsh_regs_pkg::VAD_BASE    + 32'h1000 }
  };
  // All addresses outside the defined address rules go to the error subordinate

  // +1 for additional OBI error
  localparam int unsigned NumDemuxSbr = $size(UserAddrMap) + 1;

endpackage
