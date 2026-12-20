`timescale 1ns/1ps
// SPDX-License-Identifier: Apache-2.0
// py hw/sim/run_periph_tests.py scope
module tb_scope #(parameter integer D = 16);
    localparam string DEV = "scope";
    `include "periph_tb.svh"
    localparam int CMD=0, STATUS=4, SEL=8, DIV=12, PRE=16, CFG=20, DEPTH=24,
                   START=28, IDX=32, LO=36, HI=40, TAP0=44, TAP1=48, FAULT_SW=52;
    logic fault = 0;
    logic [15:0] ramp, first;
    wire [31:0] t0, t1, comb;
    wire f;
    wire [127:0] probes = {t1, t0, 16'h8000, 16'h7fff, ~ramp, ramp};
    wire event_in = fault || f;
    always_ff @(posedge clk) begin
        if (rst) ramp <= 0;
        else if (Write[0] && Addr == CMD && WData == 1) ramp <= first;
        else ramp <= ramp + 1'b1;
    end
    scope #(.MEMORY_TYPE(1), .DEPTH(D)) dut (
        .clk(clk), .rst(rst), .Write(Write), .Read(Read), .Addr(Addr),
        .WData(WData), .RData(RData), .probes(probes), .fault(event_in),
        .tap0(t0), .tap1(t1), .fault_sw(f));
    scope #(.MEMORY_TYPE(0), .DEPTH(D)) lut (
        .clk(clk), .rst(rst), .Write(Write), .Read(Read), .Addr(Addr),
        .WData(WData), .RData(comb), .probes(probes), .fault(event_in),
        .tap0(), .tap1(), .fault_sw());
    logic [31:0] expected;
    always @(posedge clk) if (Read) begin
        expected = comb;
        #1;
        check(RData === expected, "registered vs combinational bus", RData, expected);
    end

    task automatic arm(input int threshold, mode, ch, pre, div, start_value);
        bus_wr(CMD, 2);
        bus_wr(SEL, 16'h3210);
        bus_wr(DIV, div);
        bus_wr(PRE, pre);
        bus_wr(CFG, (threshold << 16) | (ch << 4) | mode);
        first = start_value;
        bus_wr(CMD, 1);
    endtask

    // Validate every row through the bus, without reading internal RAM.
    task automatic record_check(input int first_sample, stride);
        logic [31:0] start;
        logic [15:0] v;
        check_rd(STATUS, 6, "frozen");
        bus_rd(START, start);
        check(start === (first_sample & (D-1)), "oldest row", start, first_sample & (D-1));
        for (int i = 0; i < D; ++i) begin
            bus_wr(IDX, (start + i) & (D-1));
            v = first + (first_sample+i)*stride;
            check_rd(LO, {~v, v}, "CH1:0 aligned");
            check_rd(HI, 32'h80007fff, "CH3:2 aligned");
        end
    endtask

    // Trigger expected at logical PRE. First sample is one cycle after ARM,
    // then one every stride clocks. The write pipeline adds two clocks.
    task automatic verify_timing(input int first_sample, stride);
        tick((D-1+first_sample)*stride+2);
        check(dut.done === 0, "not early", dut.done, 0);
        tick(1);
        check(dut.done === 1, "not late", dut.done, 1);
        record_check(first_sample, stride);
    endtask

    initial begin
        reset_dut();
        check_rd(DEPTH, D, "depth");
        check_rd(STATUS, 0, "idle");
        check_rd(SEL, 'h3210, "default inputs");
        check_rd(DIV, 1, "default divider");
        check_rd(LO, 0, "no uninitialised sample");
        bus_wrb(CMD, 1, 4'b1110);
        check_rd(STATUS, 0, "command byte masked");
        arm(0, 0, 0, 0, 1, -3);
        verify_timing(0, 1);
        arm(0, 0, 0, D-1, 2, 1);
        verify_timing(0, 2);

        // More than two wraps before rising through a negative threshold.
        arm(-5, 1, 0, 3, 1, -5 - (2*D+7));
        verify_timing(2*D+4, 1);
        // CH1 = ~ramp. At ramp=4 its value is -5. First eligible falling edge.
        arm(-5, 2, 1, 5, 3, 4 - 5*3);
        verify_timing(0, 3);
        arm(1, 3, 0, 0, 3, -5);
        verify_timing(2, 3);
        arm(-1, 4, 1, 1, 2, -8);
        verify_timing(3, 2);
        arm(32767, 3, 2, 0, 1, 10);
        verify_timing(0, 1);
        arm(-32768, 4, 3, 0, 1, -21);
        verify_timing(0, 1);

        // Single-cycle fault between ticks before history is full.
        arm(0, 5, 0, D-1, 4, 11);
        tick(2); fault = 1; tick(1); fault = 0;
        tick(4*D);
        record_check(0, 4);
        // Single-cycle fault between ticks 5 and 6 after filling history.
        arm(0, 5, 0, 2, 4, 20);
        tick(22); fault = 1; tick(1); fault = 0;
        tick(4*D+4);
        record_check(4, 4);
        arm(0, 5, 0, 0, 1, 21);
        tick(2*D);
        check_rd(STATUS, 1, "no stale fault");
        bus_wr(FAULT_SW, 1);
        bus_wr(FAULT_SW, 0);
        tick(D+2);
        record_check(2*D+4, 1);

        // No false edge on the first sample. Writes must not change a shot.
        arm(0, 1, 2, 0, 1, 30);
        bus_wr(SEL, 0);
        bus_wr(DIV, 42);
        check_rd(SEL, 'h3210, "active sources frozen");
        check_rd(DIV, 1, "active divider frozen");
        check_rd(STATUS, 1, "waiting for edge");
        bus_wr(CMD, 4);
        tick(1);
        check_rd(STATUS, 3, "post-trigger tail");
        tick(D);
        record_check(11, 1);

        // Software probes from a byte-merged CPU register pair.
        bus_wr(CMD, 2);
        bus_wr(TAP0, 32'h01234567);
        bus_wrb(TAP0, 32'h89abcdef, 4'b1010);
        bus_wr(TAP1, 32'h76543210);
        bus_wr(SEL, 16'h7654);
        bus_wr(CFG, 0);
        bus_wr(CMD, 1);
        tick(D+2);
        bus_wr(IDX, 0);
        check_rd(LO, 32'h8923cd67, "CPU TAP0");
        check_rd(HI, 32'h76543210, "CPU TAP1");
        bus_wr(CMD, 1);
        bus_wr(CMD, 2);
        tick(D+4);
        check_rd(STATUS, 0, "stop cancels pipeline");
        check_rd(HI, 0, "stop masks stale row");
        finish_tests();
    end
endmodule
