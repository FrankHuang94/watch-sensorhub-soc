// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>

`include "common_cells/registers.svh"

/// Bootrom containing WFI trampoline, register init, trap handlers, and EOC.
/// After reset the core fetches from here:
/// 1. Enables MSIE, executes WFI, waits until woken by CLINT msip
/// 2. Clears msip, disables interrupts, clears registers x1/x3-x15
/// 3. Sets mtvec to bootrom trap handler
/// 4. Reads boot address from soc_ctrl, jumps there with jalr zero (ra = &_eoc)
/// 5. On main() return: _eoc packs retval, writes CORESTATUS, halts
/// Trap handler dispatches to SRAM function pointer table at 0x1000_0000.
/// Source: bootrom.S
module bootrom #(
    /// The OBI configuration for all ports.
    parameter obi_pkg::obi_cfg_t ObiCfg = obi_pkg::ObiDefaultConfig,
    /// OBI request type
    parameter type obi_req_t = logic,
    /// OBI response type
    parameter type obi_rsp_t = logic
) (
    input  logic     clk_i,
    input  logic     rst_ni,
    input  obi_req_t obi_req_i,
    output obi_rsp_t obi_rsp_o
);

    //-----------------------------------------------------------------------------------
    // Bootrom divided into blocks per contiguous label
    //-----------------------------------------------------------------------------------
    // Contiguous block starting at 0x02000000: _start
    localparam int unsigned StartRomWords = 42;
    localparam logic [31:0] StartRom [StartRomWords] = '{
        // <_start>
        32'h03005437, // 0x02000000: lui s0,0x3005
        32'h800002B7, // 0x02000004: lui t0,0x80000
        32'h08542023, // 0x02000008: sw t0,128(s0) # 3005080 <__global_pointer$+0x10032b8>
        32'h00000013, // 0x0200000C: nop
        32'h00000013, // 0x02000010: nop
        32'h10042303, // 0x02000014: lw t1,256(s0)
        32'h08042023, // 0x02000018: sw zero,128(s0)
        32'h3E034263, // 0x0200001C: bltz t1,2000400 <_flash_boot>
        32'h30445073, // 0x02000020: csrwi mie,8
        32'h10500073, // 0x02000024: wfi
        32'h344022F3, // 0x02000028: csrr t0,mip
        32'h0082F293, // 0x0200002C: andi t0,t0,8
        32'hFE028AE3, // 0x02000030: beqz t0,2000024 <_jtag_wait+0x4>
        32'h020402B7, // 0x02000034: lui t0,0x2040
        32'h0002A023, // 0x02000038: sw zero,0(t0) # 2040000 <__global_pointer$+0x3e238>
        32'h30405073, // 0x0200003C: csrwi mie,0
        32'h030052B7, // 0x02000040: lui t0,0x3005
        32'h0802A023, // 0x02000044: sw zero,128(t0) # 3005080 <__global_pointer$+0x10032b8>
        32'h0002A023, // 0x02000048: sw zero,0(t0)
        32'h1802A023, // 0x0200004C: sw zero,384(t0)
        32'h030002B7, // 0x02000050: lui t0,0x3000
        32'h0002A423, // 0x02000054: sw zero,8(t0) # 3000008 <__global_pointer$+0xffe240>
        32'h00000193, // 0x02000058: li gp,0
        32'h00000213, // 0x0200005C: li tp,0
        32'h00000313, // 0x02000060: li t1,0
        32'h00000393, // 0x02000064: li t2,0
        32'h00000413, // 0x02000068: li s0,0
        32'h00000493, // 0x0200006C: li s1,0
        32'h00000513, // 0x02000070: li a0,0
        32'h00000593, // 0x02000074: li a1,0
        32'h00000613, // 0x02000078: li a2,0
        32'h00000693, // 0x0200007C: li a3,0
        32'h00000713, // 0x02000080: li a4,0
        32'h00000793, // 0x02000084: li a5,0
        32'h00000297, // 0x02000088: auipc t0,0x0
        32'h17828293, // 0x0200008C: addi t0,t0,376 # 2000200 <_trap_handler_wrapper>
        32'h30529073, // 0x02000090: csrw mtvec,t0
        32'h030002B7, // 0x02000094: lui t0,0x3000
        32'h0002A283, // 0x02000098: lw t0,0(t0) # 3000000 <__global_pointer$+0xffe238>
        32'h00000097, // 0x0200009C: auipc ra,0x0
        32'h06408093, // 0x020000A0: addi ra,ra,100 # 2000100 <_eoc>
        32'h00028067 // 0x020000A4: jr t0
    };

    // Contiguous block starting at 0x02000100: _eoc
    localparam int unsigned EocRomWords = 5;
    localparam logic [31:0] EocRom [EocRomWords] = '{
        // <_eoc>
        32'h00151293, // 0x02000100: slli t0,a0,0x1
        32'h0012E293, // 0x02000104: ori t0,t0,1
        32'h03000337, // 0x02000108: lui t1,0x3000
        32'h00532423, // 0x0200010C: sw t0,8(t1) # 3000008 <__global_pointer$+0xffe240>
        32'h10500073 // 0x02000110: wfi
    };

    // Contiguous block starting at 0x02000200: _trap_handler_wrapper
    localparam int unsigned TrapHandlerRomWords = 22;
    localparam logic [31:0] TrapHandlerRom [TrapHandlerRomWords] = '{
        // <_trap_handler_wrapper>
        32'hFB010113, // 0x02000200: addi sp,sp,-80
        32'h04112423, // 0x02000204: sw ra,72(sp)
        32'h04512023, // 0x02000208: sw t0,64(sp)
        32'h02612C23, // 0x0200020C: sw t1,56(sp)
        32'h02712823, // 0x02000210: sw t2,48(sp)
        32'h02A12423, // 0x02000214: sw a0,40(sp)
        32'h02B12023, // 0x02000218: sw a1,32(sp)
        32'h00C12C23, // 0x0200021C: sw a2,24(sp)
        32'h00D12823, // 0x02000220: sw a3,16(sp)
        32'h00E12423, // 0x02000224: sw a4,8(sp)
        32'h00F12023, // 0x02000228: sw a5,0(sp)
        32'h100002B7, // 0x0200022C: lui t0,0x10000
        32'h34202573, // 0x02000230: csrr a0,mcause
        32'h00054863, // 0x02000234: bltz a0,2000244 <_handle_interrupt>
        32'h0042A303, // 0x02000238: lw t1,4(t0) # 10000004 <__global_pointer$+0xdffe23c>
        32'h000300E7, // 0x0200023C: jalr t1
        32'h0C00006F, // 0x02000240: j 2000300 <_trap_exit>
        32'h00151513, // 0x02000244: slli a0,a0,0x1
        32'h00155513, // 0x02000248: srli a0,a0,0x1
        32'h0082A303, // 0x0200024C: lw t1,8(t0)
        32'h000300E7, // 0x02000250: jalr t1
        32'h0AC0006F // 0x02000254: j 2000300 <_trap_exit>
    };

    // Contiguous block starting at 0x02000300: _trap_exit
    localparam int unsigned TrapExitRomWords = 12;
    localparam logic [31:0] TrapExitRom [TrapExitRomWords] = '{
        // <_trap_exit>
        32'h04812083, // 0x02000300: lw ra,72(sp)
        32'h04012283, // 0x02000304: lw t0,64(sp)
        32'h03812303, // 0x02000308: lw t1,56(sp)
        32'h03012383, // 0x0200030C: lw t2,48(sp)
        32'h02812503, // 0x02000310: lw a0,40(sp)
        32'h02012583, // 0x02000314: lw a1,32(sp)
        32'h01812603, // 0x02000318: lw a2,24(sp)
        32'h01012683, // 0x0200031C: lw a3,16(sp)
        32'h00812703, // 0x02000320: lw a4,8(sp)
        32'h00012783, // 0x02000324: lw a5,0(sp)
        32'h05010113, // 0x02000328: addi sp,sp,80
        32'h30200073 // 0x0200032C: mret
    };

    // Contiguous block starting at 0x02000400: _flash_boot (WSH-1)
    localparam int unsigned FlashRomWords = 114;
    localparam logic [31:0] FlashRom [FlashRomWords] = '{
        // <_flash_boot>
        32'h001004B7, // 0x02000400: lui s1,0x100
        32'h018003B7, // 0x02000404: lui t2,0x1800
        32'h04C126B7, // 0x02000408: lui a3,0x4c12
        32'hDB768693, // 0x0200040C: addi a3,a3,-585 # 4c11db7 <__global_pointer$+0x2c0ffef>
        32'h00300213, // 0x02000410: li tp,3
        32'h018802B7, // 0x02000414: lui t0,0x1880
        32'h18542023, // 0x02000418: sw t0,384(s0)
        32'h01B802B7, // 0x0200041C: lui t0,0x1b80
        32'h00542023, // 0x02000420: sw t0,0(s0)
        32'h01F802B7, // 0x02000424: lui t0,0x1f80
        32'h08542023, // 0x02000428: sw t0,128(s0)
        32'hAB000537, // 0x0200042C: lui a0,0xab000
        32'h00800593, // 0x02000430: li a1,8
        32'h128000EF, // 0x02000434: jal 200055c <_flash_send>
        32'h018802B7, // 0x02000438: lui t0,0x1880
        32'h18542023, // 0x0200043C: sw t0,384(s0)
        32'h000082B7, // 0x02000440: lui t0,0x8
        32'hFFF28293, // 0x02000444: addi t0,t0,-1 # 7fff <_start-0x1ff8001>
        32'hFE029EE3, // 0x02000448: bnez t0,2000444 <_flash_try+0x18>
        32'h9F000537, // 0x0200044C: lui a0,0x9f000
        32'h00800593, // 0x02000450: li a1,8
        32'h108000EF, // 0x02000454: jal 200055c <_flash_send>
        32'h00000513, // 0x02000458: li a0,0
        32'h01800593, // 0x0200045C: li a1,24
        32'h130000EF, // 0x02000460: jal 2000590 <_flash_recv>
        32'h018802B7, // 0x02000464: lui t0,0x1880
        32'h18542023, // 0x02000468: sw t0,384(s0)
        32'h01000313, // 0x0200046C: li t1,16
        32'h00851513, // 0x02000470: slli a0,a0,0x8
        32'h40855513, // 0x02000474: srai a0,a0,0x8
        32'h00150513, // 0x02000478: addi a0,a0,1 # 9f000001 <__global_pointer$+0x9cffe239>
        32'h00253513, // 0x0200047C: sltiu a0,a0,2
        32'h08051C63, // 0x02000480: bnez a0,2000518 <_flash_fail>
        32'h03000537, // 0x02000484: lui a0,0x3000
        32'h02000593, // 0x02000488: li a1,32
        32'h0D0000EF, // 0x0200048C: jal 200055c <_flash_send>
        32'hFFF00613, // 0x02000490: li a2,-1
        32'h0F8000EF, // 0x02000494: jal 200058c <_flash_recv32>
        32'h02000313, // 0x02000498: li t1,32
        32'h00150293, // 0x0200049C: addi t0,a0,1 # 3000001 <__global_pointer$+0xffe239>
        32'h06028C63, // 0x020004A0: beqz t0,2000518 <_flash_fail>
        32'h03000313, // 0x020004A4: li t1,48
        32'h575352B7, // 0x020004A8: lui t0,0x57535
        32'h83128293, // 0x020004AC: addi t0,t0,-1999 # 57534831 <__global_pointer$+0x55532a69>
        32'h06551463, // 0x020004B0: bne a0,t0,2000518 <_flash_fail>
        32'h0D8000EF, // 0x020004B4: jal 200058c <_flash_recv32>
        32'h00050793, // 0x020004B8: mv a5,a0
        32'h04000313, // 0x020004BC: li t1,64
        32'h0037F293, // 0x020004C0: andi t0,a5,3
        32'h04029A63, // 0x020004C4: bnez t0,2000518 <_flash_fail>
        32'hFFC78513, // 0x020004C8: addi a0,a5,-4
        32'h000042B7, // 0x020004CC: lui t0,0x4
        32'h04557463, // 0x020004D0: bgeu a0,t0,2000518 <_flash_fail>
        32'h0B8000EF, // 0x020004D4: jal 200058c <_flash_recv32>
        32'h00050193, // 0x020004D8: mv gp,a0
        32'h10000737, // 0x020004DC: lui a4,0x10000
        32'h0AC000EF, // 0x020004E0: jal 200058c <_flash_recv32>
        32'h00A72023, // 0x020004E4: sw a0,0(a4) # 10000000 <__global_pointer$+0xdffe238>
        32'h00470713, // 0x020004E8: addi a4,a4,4
        32'hFFC78793, // 0x020004EC: addi a5,a5,-4
        32'hFE0798E3, // 0x020004F0: bnez a5,20004e0 <_flash_try+0xb4>
        32'h098000EF, // 0x020004F4: jal 200058c <_flash_recv32>
        32'h05000313, // 0x020004F8: li t1,80
        32'h00061E63, // 0x020004FC: bnez a2,2000518 <_flash_fail>
        32'h030002B7, // 0x02000500: lui t0,0x3000
        32'h0032A023, // 0x02000504: sw gp,0(t0) # 3000000 <__global_pointer$+0xffe238>
        32'h00000193, // 0x02000508: li gp,0
        32'h020000B7, // 0x0200050C: lui ra,0x2000
        32'h05808093, // 0x02000510: addi ra,ra,88 # 2000058 <_start_program>
        32'h0300006F, // 0x02000514: j 2000544 <_flash_release>
        32'h018802B7, // 0x02000518: lui t0,0x1880
        32'h18542023, // 0x0200051C: sw t0,384(s0)
        32'hFFF20213, // 0x02000520: addi tp,tp,-1 # ffffffff <__global_pointer$+0xfdffe237>
        32'hF00214E3, // 0x02000524: bnez tp,200042c <_flash_try>
        32'hB00702B7, // 0x02000528: lui t0,0xb0070
        32'h006282B3, // 0x0200052C: add t0,t0,t1
        32'h03000337, // 0x02000530: lui t1,0x3000
        32'h00532423, // 0x02000534: sw t0,8(t1) # 3000008 <__global_pointer$+0xffe240>
        32'h100001B7, // 0x02000538: lui gp,0x10000
        32'h020000B7, // 0x0200053C: lui ra,0x2000
        32'h02008093, // 0x02000540: addi ra,ra,32 # 2000020 <_jtag_wait>
        32'h018802B7, // 0x02000544: lui t0,0x1880
        32'h18542023, // 0x02000548: sw t0,384(s0)
        32'h08342023, // 0x0200054C: sw gp,128(s0)
        32'h00342023, // 0x02000550: sw gp,0(s0)
        32'h18342023, // 0x02000554: sw gp,384(s0)
        32'h00008067, // 0x02000558: ret
        32'h01F55293, // 0x0200055C: srli t0,a0,0x1f
        32'h01529293, // 0x02000560: slli t0,t0,0x15
        32'h0072E2B3, // 0x02000564: or t0,t0,t2
        32'h18542023, // 0x02000568: sw t0,384(s0)
        32'h00151513, // 0x0200056C: slli a0,a0,0x1
        32'hFFF58593, // 0x02000570: addi a1,a1,-1
        32'h20942023, // 0x02000574: sw s1,512(s0)
        32'h00000013, // 0x02000578: nop
        32'h00000013, // 0x0200057C: nop
        32'h20942023, // 0x02000580: sw s1,512(s0)
        32'hFC059CE3, // 0x02000584: bnez a1,200055c <_flash_send>
        32'h00008067, // 0x02000588: ret
        32'h02000593, // 0x0200058C: li a1,32
        32'hFFF58593, // 0x02000590: addi a1,a1,-1
        32'h20942023, // 0x02000594: sw s1,512(s0)
        32'h10042283, // 0x02000598: lw t0,256(s0)
        32'h20942023, // 0x0200059C: sw s1,512(s0)
        32'h00929293, // 0x020005A0: slli t0,t0,0x9
        32'h01F2D313, // 0x020005A4: srli t1,t0,0x1f
        32'h00151513, // 0x020005A8: slli a0,a0,0x1
        32'h00656533, // 0x020005AC: or a0,a0,t1
        32'h00C2C2B3, // 0x020005B0: xor t0,t0,a2
        32'h00161613, // 0x020005B4: slli a2,a2,0x1
        32'h0002D463, // 0x020005B8: bgez t0,20005c0 <_flash_recv+0x30>
        32'h00D64633, // 0x020005BC: xor a2,a2,a3
        32'hFC0598E3, // 0x020005C0: bnez a1,2000590 <_flash_recv>
        32'h00008067 // 0x020005C4: ret
    };

    // --------------------------------------------------------------------------
    // Handle OBI requests
    // --------------------------------------------------------------------------
    localparam int unsigned WordAddressWidth = 10; // 12-bit byte address

    logic                        we_d, we_q;
    logic                        req_d, req_q;
    logic [ObiCfg.IdWidth-1:0]   id_d, id_q;
    logic [WordAddressWidth-1:0] word_addr_d, word_addr_q;

    assign req_d       = obi_req_i.req;
    assign we_d        = obi_req_i.a.we;
    assign id_d        = obi_req_i.a.aid;
    assign word_addr_d = obi_req_i.a.addr[WordAddressWidth+2-1:2];

    // Latch request for one-cycle response
    `FF(req_q, req_d, '0, clk_i, rst_ni)
    `FF(we_q, we_d, '0, clk_i, rst_ni)
    `FF(id_q, id_d, '0, clk_i, rst_ni)
    `FF(word_addr_q, word_addr_d, '0, clk_i, rst_ni)

    // --------------------------------------------------------------------------
    // Mask-based ROM decode:
    // - upper 4 bits of the *word address* select the ROM block
    // - lower 6 bits index the word within that block
    // - the flash loader spans two blocks (WSH-1)
    // --------------------------------------------------------------------------
    logic        rom_req;
    logic [ 3:0] rom_select;
    logic [ 5:0] rom_idx;
    logic [ 7:0] rom_size, rom_pos;
    logic        rom_error;
    logic [31:0] rom_rdata;

    assign rom_req    = req_q && !we_q;
    assign rom_select = word_addr_q[WordAddressWidth-1 -: 4];
    assign rom_idx    = word_addr_q[5:0];
    assign rom_pos    = {1'b0, (rom_select == 4'b0101), rom_idx};

    always_comb begin
        rom_rdata = 32'h0000_0000;
        rom_error = 1'b1;

        case (rom_select)
            4'b0000: rom_size  = StartRomWords;
            4'b0001: rom_size  = EocRomWords;
            4'b0010: rom_size  = TrapHandlerRomWords;
            4'b0011: rom_size  = TrapExitRomWords;
            4'b0100, 4'b0101: rom_size = FlashRomWords;
            default: rom_size = 8'h00;
        endcase

        rom_error = (rom_pos >= rom_size);

        if (!rom_error && rom_req) begin
            case (rom_select)
                4'b0000: rom_rdata = StartRom[rom_idx];
                4'b0001: rom_rdata = EocRom[rom_idx];
                4'b0010: rom_rdata = TrapHandlerRom[rom_idx];
                4'b0011: rom_rdata = TrapExitRom[rom_idx];
                4'b0100, 4'b0101: rom_rdata = FlashRom[rom_pos];
                default: rom_rdata = 32'h0000_0000;
            endcase
        end
    end

    always_comb begin
        obi_rsp_o         = '0;
        obi_rsp_o.gnt     = 1'b1; // always grant
        obi_rsp_o.rvalid  = req_q;
        obi_rsp_o.r.rid   = id_q;
        if (we_q) begin
            // write request
            obi_rsp_o.r.rdata = 32'hBADCAB1E;
            obi_rsp_o.r.err   = 1'b1;
        end else begin
            obi_rsp_o.r.rdata = rom_rdata;
            obi_rsp_o.r.err   = rom_error;
        end
    end

endmodule
