`timescale 1ns/1ps
// SPDX-License-Identifier: Apache-2.0
// Direct stream, external rows accepted without back-pressure. Compare
// all 1024 preview words against the input sequence, without DUT internals.
module tb_scope_envelope #(parameter integer D=2048);
    localparam string DEV="scope_envelope";
    `include "periph_tb.svh"
    localparam integer W=D/512, PRE=7;
    logic stream_start=0, stream_stop=0, stream_force=0, stream_read=0, stream_pop=0;
    logic stream_update=0, stream_drop=0, stream_envelope=1;
    logic [15:0] stream_div=2, stream_pre=PRE, stream_sources=16'h3210, stream_index=0;
    logic [31:0] stream_trigger=5;
    logic [127:0] probes=0;
    logic fault=0;
    wire [7:0] stream_revision, stream_frame_revision, stream_offset;
    wire stream_running, stream_ready, stream_triggered, stream_both, mmio_busy, ext_read;
    wire [63:0] stream_data;
    wire ext_bin_write;
    wire [9:0] ext_bin_addr;
    wire [127:0] ext_bin_data;
    scope #(.DIRECT(1),.DOUBLE_BUFFER(1),.EXTERNAL_DIV(2),.DEPTH(D)) dut (
        .tap0(),.tap1(),.fault_sw(),.ext_write(),.ext_flush(),.ext_waddr(),.ext_raddr(),.ext_wdata(),
        .ext_rdata(64'b0),.ext_valid(1'b0),.ext_pending(1'b0),.ext_error(1'b0),.ext_init(1'b1),.stream_sample(1'b1),.*);
    always @(posedge clk) if (!rst && ext_read) $fatal(1,"preview used external bus");
    always @(posedge clk) if (!rst && {ext_bin_write,ext_bin_addr,ext_bin_data} !== 139'b0)
        $fatal(1,"internal preview drove external bin bus");

    function automatic [63:0] sample(input integer n);
        sample=n*64'h9e37_79b9_7f4a_7c15;
        if (n%127==1) sample=64'h8000_7fff_0000_ffff;
        if (n%127==2) sample=64'h7fff_8000_ffff_0000;
    endfunction

    // skip may exceed the ring size, so the oldest point may have been
    // overwritten more than once. Start each bank at a different seed.
    task automatic record(input integer seed,skip);
        for (int i=0;i<skip+D;i++) begin
            probes[63:0]=sample(seed+i);
            fault=(i==skip+PRE);
            tick(2);
        end
        fault=0;
        tick(2);
        check(stream_ready===1,"bank ready",stream_ready,1);
    endtask

    task automatic verify(input integer seed,skip);
        integer offset,base,len;
        logic [63:0] lo,hi,v,expected;
        offset=skip%W;
        check(stream_offset===offset,"ring offset",stream_offset,offset);
        // Back-to-back requests. POP with the last one must not change
        // the bank or min/max selector for either in-flight word.
        for (int i=0;i<1026;i++) begin
            stream_read=i<1024;
            stream_index=i;
            stream_pop=i==1023;
            tick();
            if (i>=2) begin
                if (!i[0]) begin
                    base=((i-2)/2)*W-offset;
                    len=W;
                    if (base<0) begin
                        base=D-offset;
                        len=offset;
                    end
                    lo={4{16'h7fff}};
                    hi={4{16'h8000}};
                    for (int j=0;j<len;j++) begin
                        v=sample(seed+skip+base+j);
                        for (int c=0;c<64;c+=16) begin
                            if ($signed(v[c +: 16])<$signed(lo[c +: 16])) lo[c +: 16]=v[c +: 16];
                            if ($signed(v[c +: 16])>$signed(hi[c +: 16])) hi[c +: 16]=v[c +: 16];
                        end
                    end
                end
                expected=i[0]?hi:lo;
                check(stream_data[31:0]===expected[31:0],"channels 0/1",stream_data[31:0],expected[31:0]);
                check(stream_data[63:32]===expected[63:32],"channels 2/3",stream_data[63:32],expected[63:32]);
            end
        end
    endtask

    initial begin
        reset_dut();
        stream_start=1;
        tick();
        stream_start=0;
        record(47,0);
        check(stream_both===0,"single ready",stream_both,0);
        tick(); // ARM bank 1
        record(164,D+5*W+1);
        check(stream_both===1,"both ready",stream_both,1);
        verify(47,0);
        check(stream_both===0 && stream_ready,"one left",stream_both,0);
        verify(164,D+5*W+1);
        check(stream_offset===0 && !stream_ready,"empty after POP",stream_offset,0);
        stream_update=1;
        stream_drop=1;
        tick();
        stream_update=0;
        stream_drop=0;
        check(stream_both===0 && !stream_ready,"empty after DROP",stream_both,0);
        record(253,D-1);
        tick();
        record(12,333*W+W/2+1);
        check(stream_frame_revision===1,"new version",stream_frame_revision,1);
        verify(253,D-1);
        verify(12,333*W+W/2+1);
        finish_tests();
    end
endmodule
