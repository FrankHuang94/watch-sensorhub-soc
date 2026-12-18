// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// WSH-1 Phase 7: simulation-only models of the sg13cmos5l pad cells used by the
// routed chip (scripts/sim_routed.sh). Same function as the PDK models, but the
// pad pin of input-only and output-only pads has a direction, which Verilator
// needs to connect it to the chip's input and output ports. Supply, corner and
// filler pads carry no logic.

module sg13cmos5l_IOPadIn (inout iovdd, inout iovss, inout vdd, inout vss, input pad, output p2c);
  assign p2c = pad;
endmodule

module sg13cmos5l_IOPadOut16mA (inout iovdd, inout iovss, inout vdd, inout vss, output pad, input c2p);
  assign pad = c2p;
endmodule

module sg13cmos5l_IOPadInOut30mA (inout iovdd, inout iovss, inout vdd, inout vss, inout pad,
                                  input c2p, input c2p_en, output p2c);
  assign pad = c2p_en ? c2p : 1'bz;
  assign p2c = pad;
endmodule

module sg13cmos5l_IOPadIOVdd (inout iovdd, inout iovss, inout vdd, inout vss); endmodule
module sg13cmos5l_IOPadIOVss (inout iovdd, inout iovss, inout vdd, inout vss); endmodule
module sg13cmos5l_IOPadVdd   (inout iovdd, inout iovss, inout vdd, inout vss); endmodule
module sg13cmos5l_IOPadVss   (inout iovdd, inout iovss, inout vdd, inout vss); endmodule
