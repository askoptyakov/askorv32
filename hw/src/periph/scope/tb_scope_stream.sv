`ifndef ASKORV32_TB_SCOPE_STREAM_SV
`define ASKORV32_TB_SCOPE_STREAM_SV
`timescale 1ns/1ps
// SPDX-License-Identifier: Apache-2.0
// Check the public stream interface independently of the internal pointers.
module tb_scope_stream #(parameter integer D = 16, parameter bit DB = 1);
    localparam string DEV = "scope_stream";
    `include "periph_tb.svh"
    localparam int CMD=0, STATUS=4, SEL=8, DIV=12, PRE=16, CFG=20, IDX=32, LO=36;
    logic stream_start=0, stream_stop=0, stream_force=0, stream_read=0, stream_pop=0;
    logic stream_update=0, stream_drop=0, stream_envelope=0;
    wire [7:0] stream_offset;
    wire [7:0] stream_revision, stream_frame_revision;
    logic [15:0] stream_div, stream_pre, stream_sources, stream_index;
    logic [31:0] stream_trigger;
    wire stream_running, stream_ready, stream_triggered, stream_both, mmio_busy;
    wire [63:0] stream_data;
    wire [31:0] tap0, tap1;
    wire fault_sw;
    logic fault = 0;
    logic [15:0] ramp;
    always_ff @(posedge clk) ramp <= rst ? 16'd0 : ramp + 1'b1;
    wire [127:0] probes = {16'hcafe, 16'hbeef, ramp, ~ramp, 64'hdeadc0de01234567};
    scope #(.DIRECT(1), .DOUBLE_BUFFER(DB), .DEPTH(D)) dut (
        .ext_write(),.ext_read(),.ext_flush(),.ext_waddr(),.ext_raddr(),.ext_wdata(),
        .ext_bin_write(),.ext_bin_addr(),.ext_bin_data(),
        .ext_rdata(64'b0),.ext_valid(1'b0),.ext_pending(1'b0),.ext_error(1'b0),.ext_init(1'b1),.stream_sample(1'b1),.*);

    task automatic begin_stream(input int stride, pre, trig);
        stream_div = stride;
        stream_pre = pre;
        stream_trigger = trig;
        stream_sources = 16'h7645;
        stream_start = 1;
        tick();
        stream_start = 0;
        check(stream_running && !stream_ready && !mmio_busy, "stream acquired", stream_running, 1);
        // Change every external parameter immediately. The next frame must
        // still use the parameters latched on the first START.
        stream_div = 42; stream_pre = 1; stream_trigger = 5; stream_sources = 0;
    endtask

    task automatic stop_stream();
        stream_stop = 1;
        tick();
        stream_stop = 0;
        check(!stream_running && !stream_ready && !stream_triggered, "STOP", stream_running, 0);
        check_rd(STATUS, 0, "back to idle");
        check({stream_revision,stream_frame_revision} === 0, "STOP clears revisions",
              {stream_revision,stream_frame_revision}, 0);
    endtask

    task automatic change_trigger(input int n, trig, input logic [7:0] expected);
        stream_pre = n;
        stream_trigger = trig;
        stream_update = 1;
        tick();
        stream_update = 0;
        check(stream_revision === expected, "UPDATE revision", stream_revision, expected);
        check(stream_running && !mmio_busy, "UPDATE keeps stream", stream_running, 1);
        stream_pre = 0;
        stream_trigger = 5;
    endtask

    task automatic row_check(input logic [15:0] value);
        check(stream_data[31:0] === {~value, value}, "ramp", stream_data[31:0], {~value, value});
        check(stream_data[63:32] === 32'hcafebeef, "high", stream_data[63:32], 32'hcafebeef);
    endtask

    task automatic frame_check(input int first, stride);
        // Request one row per clock and check a fixed two-cycle response.
        for (int i=0; i<D+2; ++i) begin
            check(stream_ready === 1, "frame frozen", stream_ready, 1);
            stream_index = i;
            stream_read = i < D;
            tick();
            if (i>=2) row_check(first + (i-2)*stride);
        end
        tick(3);
        row_check(first + (D-1)*stride);
    endtask

    task automatic consume(input bit ready_after);
        stream_pop = 1; tick(); stream_pop = 0;
        check(stream_ready === ready_after, "ready after POP", stream_ready, ready_after);
    endtask

    logic [15:0] a, b, c;
    logic [31:0] status;
    initial begin
        reset_dut();
        // MMIO ARM has priority and stream control cannot cancel it.
        Addr = CMD; WData = 1; Write = 15; stream_start = 1;
        tick(); Write = 0;
        check(mmio_busy && !stream_running, "MMIO priority", mmio_busy, 1);
        stream_stop = 1; tick(); stream_stop = 0;
        tick(); stream_start = 0;
        check(mmio_busy && !stream_running, "busy MMIO", mmio_busy, 1);
        tick(D+2);
        check(!mmio_busy, "MMIO finished", mmio_busy, 0);
        check_rd(STATUS, 6, "MMIO frame done");
        bus_wr(IDX, 0);
        check_rd(LO, 32'h01234567, "physical MMIO row");
        // A new stream may replace that completed MMIO frame without STOP.
        begin_stream(3, D-1, 0);
        a = ramp;
        b = a + 3*(D-1)+5;
        stream_start = 1; stream_pop = 1; tick(); stream_start = 0; stream_pop = 0;
        bus_wr(CMD, 2);
        bus_wr(CMD, 1);
        bus_wr(SEL, 0);
        check_rd(SEL, 16'h3210, "MMIO settings protected");
        tick(8*D); // consumer much slower than the producer
        bus_rd(STATUS, status);
        check((status & 5) === 1, "MMIO remains busy", status & 5, 1);
        frame_check(a, 3);
        frame_check(a, 3);
        stream_read = 1; stream_index = D-2;
        consume(DB);
        stream_read = 0;
        c = ramp + 1;
        tick(2);
        row_check(a + (D-2)*3);
        tick(4*D);
        if (DB) begin
            frame_check(b, 3);
            consume(1);
        end
        frame_check(c, 3);
        stop_stream();

        // Two full wraps before trigger. Logical row 3 must be the one
        // containing the event. An MMIO FORCE cannot trigger this frame.
        begin_stream(1, 3, 5);
        a = ramp;
        bus_wr(CMD, 4);
        tick(2*D+3);
        check(!stream_ready && !stream_triggered, "MMIO force ignored", stream_triggered, 0);
        fault = 1; tick(); fault = 0;
        tick(2);
        check(stream_triggered === 1, "fault triggered", stream_triggered, 1);
        tick(D);
        frame_check(a + 2*D + 2, 1);
        if (DB) begin
            // Write a different ring origin into bank 1 while the consumer
            // is still using the pointer and contents of bank 0.
            b = ramp - 3;
            stream_force = 1; tick(); stream_force = 0;
            tick(D+3);
            frame_check(a + 2*D + 2, 1);
            consume(1);
            frame_check(b, 1);
        end
        stop_stream();

        // Force during decimation, before pretrigger history is complete.
        begin_stream(4, D-1, 5);
        a = ramp;
        tick(2); stream_force = 1; tick(); stream_force = 0;
        tick(4*D);
        frame_check(a, 4);
        stop_stream();

        // More history requested before the first wrap. Preserve samples
        // already in the ring as well as the phase of a decimated clock.
        begin_stream(3, 0, 5);
        a = ramp;
        tick(5);
        change_trigger(D-1, 0, 1);
        tick(3*D);
        check(stream_frame_revision === 1, "extended history", stream_frame_revision, 1);
        frame_check(a, 3);
        stop_stream();

        // An always-high signal under the new threshold must not create
        // a rising edge from the old comparator's zero. Then detect a
        // genuine falling edge on CH1, a signed complement of the ramp.
        begin_stream(1, D-1, 32'h7fff0005);
        tick(D+5);
        change_trigger(1, 32'h80000021, 1);
        tick(2*D);
        check(!stream_triggered && !stream_ready, "no phantom edge", stream_triggered, 0);
        a = ramp + 4;
        change_trigger(3, {~a,16'h0012}, 2);
        tick(6);
        check(stream_triggered && !stream_ready, "new channel hit", stream_triggered, 1);
        // An update during the post-trigger tail must not shorten the frame.
        change_trigger(D-1, 0, 3);
        tick(2*D+8);
        check(stream_frame_revision === 2, "frozen trigger version", stream_frame_revision, 2);
        frame_check(a-3, 1);
        change_trigger(0, 5, 4);
        check(stream_frame_revision === 2, "reader bank unchanged", stream_frame_revision, 2);
        consume(DB);
        if (DB) begin
            check(stream_frame_revision === 3, "second bank version", stream_frame_revision, 3);
            consume(0);
        end
        tick(2*D);
        check(!stream_triggered && !stream_ready, "next arm uses latest trigger", stream_ready, 0);
        // 252 further updates take tag 4 through 255 and back to 0.
        for (int i=5; i<=256; ++i) change_trigger(0, 5, i[7:0]);
        a = ramp;
        change_trigger(3, 0, 1);
        tick(D+3);
        check(stream_frame_revision === 1, "version after wrap", stream_frame_revision, 1);
        frame_check(a-3, 1);
        stop_stream();

        // UPDATE_DROP releases every ready bank, discards any outstanding
        // read and restarts the sampling phase without changing the rate.
        begin_stream(2, 1, 0);
        tick(5*D+8);
        check(stream_both===DB,"both ready only in dual-bank mode",stream_both,DB);
        stream_read = 1;
        stream_index = 0;
        tick();
        stream_read = 0;
        stream_drop = 1;
        change_trigger(1, 5, 1);
        check(stream_both===0,"DROP clears both",stream_both,0);
        tick(D+2);
        check(!stream_triggered && !stream_ready && stream_data===0,
              "DROP releases banks and read pipeline", stream_data, 0);
        check(stream_offset === 0, "no internal preview", stream_offset, 0);
        // Abort a partial pre-trigger, then a triggered but incomplete frame.
        change_trigger(0, 0, 2);
        tick(3);
        check(stream_triggered === 1, "post-trigger in progress", stream_triggered, 1);
        change_trigger(D-1, 0, 3);
        stream_drop = 0;
        a = ramp;
        tick(2*D);
        check(!stream_ready && !stream_triggered, "DROP waits for full history", stream_ready, 0);
        tick(2);
        check(stream_frame_revision === 3, "DROP applied once", stream_frame_revision, 3);
        frame_check(a, 2);
        stop_stream();

        // Exchange banks on the exact publication edge of the second frame.
        begin_stream(1, 0, 0);
        a = ramp;
        tick(D+2);
        check(!stream_ready, "not early", stream_ready, 0);
        tick();
        check(stream_ready, "frame published", stream_ready, 1);
        tick(D+3);
        consume(DB);
        if (DB) frame_check(a + D + 4, 1);
        // STOP must cancel a read still in flight and release both banks.
        stream_read = 1;
        stream_index = 0;
        tick();
        stream_start = 1; stream_stop = 1; stream_pop = 1; stream_read = 1;
        tick();
        stream_start = 0; stream_stop = 0; stream_pop = 0; stream_read = 0;
        check(!stream_running && !stream_ready, "STOP wins", stream_running, 0);
        bus_wr(CMD, 1);
        check(stream_data === 0, "canceled read", stream_data, 0);
        tick(D+2);
        check_rd(STATUS, 6, "CPU can capture again");
        bus_wr(IDX, 0);
        check_rd(LO, 32'h01234567, "CPU owns RAM again");
        finish_tests();
    end
endmodule
`endif
