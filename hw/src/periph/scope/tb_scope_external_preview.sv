`timescale 1ns/1ps
// SPDX-License-Identifier: Apache-2.0
// External adapter model. Derive all extrema from the actual row bus.
module tb_scope_external_preview #(parameter integer D=2048, parameter bit DB=1);
    localparam string DEV="scope_external_preview";
    `include "periph_tb.svh"
    localparam integer W=D/512, PRE=7;
    logic stream_start=0, stream_stop=0, stream_force=0, stream_read=0, stream_pop=0;
    logic stream_update=0, stream_drop=0, stream_envelope=1;
    logic [15:0] stream_div=2, stream_pre=PRE, stream_sources=16'h3210, stream_index=0;
    logic [31:0] stream_trigger=5;
    logic [127:0] probes=0;
    logic fault=0, ext_pending=0, ext_valid=0;
    logic [63:0] ext_rdata;
    wire [7:0] stream_revision, stream_frame_revision, stream_offset;
    wire stream_running, stream_ready, stream_triggered, stream_both, mmio_busy;
    wire ext_write, ext_read, ext_flush, ext_bin_write;
    wire [16:0] ext_waddr, ext_raddr;
    wire [9:0] ext_bin_addr;
    wire [127:0] ext_bin_data;
    wire [63:0] ext_wdata, stream_data;
    scope #(.DIRECT(1),.DOUBLE_BUFFER(DB),.EXTERNAL_DIV(2),.DEPTH(D),
            .EXTERNAL_PREVIEW(1)) dut (
        .tap0(),.tap1(),.fault_sw(),.ext_error(1'b0),.ext_init(1'b1),.stream_sample(1'b1),.*);

    logic [63:0] rows [0:2*D-1], preview_rows [0:2047];
    logic [63:0] lo, hi;
    logic previous=0;
    integer last_row, pairs=0;
    // At most one pair per group, on the clock AFTER its final row.
    always @(posedge clk) begin
        if (!rst && ext_bin_write !== (previous && !stream_stop && !stream_drop &&
                                      (last_row%W==W-1 || ext_flush)))
            $fatal(1,"unexpected pair strobe, previous row %0d",last_row);
        if (ext_bin_write) begin
            if (ext_bin_addr !== last_row/W || ext_bin_data !== {hi,lo})
                $fatal(1,"bad extrema for physical row %0d",last_row);
            preview_rows[2*ext_bin_addr]=lo;
            preview_rows[2*ext_bin_addr+1]=hi;
            pairs++;
        end
        previous=ext_write && stream_running;
        if (ext_write) begin
            last_row=ext_waddr;
            rows[last_row]=ext_wdata;
            if (!(last_row%W)) begin
                lo={4{16'h7fff}};
                hi={4{16'h8000}};
            end
            for (int c=0;c<64;c+=16) begin
                if ($signed(ext_wdata[c +: 16])<$signed(lo[c +: 16])) lo[c +: 16]=ext_wdata[c +: 16];
                if ($signed(ext_wdata[c +: 16])>$signed(hi[c +: 16])) hi[c +: 16]=ext_wdata[c +: 16];
            end
        end
    end

    task automatic record(input integer seed,skip);
        integer before_count;
        logic was_ready;
        was_ready=stream_ready;
        before_count=pairs;
        ext_pending=1;
        for (int i=0;i<skip+D;i++) begin
            probes[63:0]=(seed+i)*64'h9e37_79b9_7f4a_7c15;
            fault=(i==skip+PRE);
            tick(2);
        end
        fault=0;
        tick();
        if (!ext_flush || !ext_bin_write) $fatal(1,"tail missing on first flush cycle");
        tick(5);
        if (stream_both || stream_ready!==was_ready || !stream_triggered || !ext_flush)
            $fatal(1,"pending tail released early");
        check(pairs-before_count==(D+skip+W-1)/W,"pair count",pairs-before_count,(D+skip+W-1)/W);
        ext_pending=0;
        tick();
        check(stream_ready===1,"bank ready",stream_ready,1);
    endtask

    task automatic fetch(input integer idx,addr,input bit env,pop);
        logic [63:0] expected;
        expected=env ? preview_rows[addr-65536] : rows[addr];
        stream_read=1;
        stream_index=idx;
        stream_envelope=env;
        stream_pop=pop;
        tick();
        stream_read=0;
        stream_pop=0;
        if (ext_read!==1'b1 || ext_raddr!==addr)
            $fatal(1,"read address %h expected %h",ext_raddr,addr);
        tick(2);
        ext_rdata=expected;
        ext_valid=1;
        tick();
        ext_valid=0;
        if (stream_data!==expected || ^expected===1'bx)
            $fatal(1,"external read data mismatch at %h",addr);
    endtask

    task automatic verify(input integer bank,skip);
        check(stream_offset===skip%W,"ring offset",stream_offset,skip%W);
        fetch(0,bank*D+skip%D,0,0);
        fetch(D-1,bank*D+(skip+D-1)%D,0,0);
        for (int i=0;i<1024;i++)
            fetch(i,65536+1024*bank+2*((skip/W+i/2)%512)+i%2,1,i==1023);
    endtask

    initial begin
        reset_dut();
        bus_wr(12,2);
        bus_wr(0,1);
        tick(2*D+10);
        if (!ext_flush || pairs) $fatal(1,"MMIO must not produce bins");
        bus_wr(0,2);
        stream_start=1;
        tick();
        stream_start=0;
        tick(2*W+1);
        stream_stop=1;
        tick();
        stream_stop=0;
        if (pairs) $fatal(1,"cancelled group after STOP");
        stream_start=1;
        tick();
        stream_start=0;
        tick(2*W+1);
        stream_update=1;
        stream_drop=1;
        tick();
        stream_update=0;
        stream_drop=0;
        if (pairs) $fatal(1,"cancelled group after DROP");
        record(47,0);
        if (DB) begin
            tick();
            record(164,D+5*W+1);
            check(stream_both===1,"both available",stream_both,1);
        end
        verify(0,0);
        if (DB) verify(1,D+5*W+1);
        stream_update=1;
        stream_drop=1;
        tick();
        stream_update=0;
        stream_drop=0;
        record(253,D-1);
        verify(0,D-1);
        finish_tests();
    end
endmodule
