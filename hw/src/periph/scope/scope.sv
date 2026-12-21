// SPDX-License-Identifier: Apache-2.0
// askoRV32 SCOPE. All inputs are synchronous to clk. Probes 0..7 occupy
// successive signed 16-bit slices (probe 0 in the low bits).
module scope #(
    parameter bit MEMORY_TYPE = 1,
    parameter integer DEPTH = 1024,  // power of two, 2..65536 rows per bank
    parameter bit DIRECT = 0,
    parameter bit DOUBLE_BUFFER = 0,
    // Nonzero selects a board-specific memory adapter. The producer
    // never stalls. The adapter must accept each row at this interval.
    parameter integer EXTERNAL_DIV = 0,
    // Store preview pairs outside the FPGA, at row 0x10000 and above.
    parameter bit EXTERNAL_PREVIEW = 0,
    // Optional direct-stream qualifier. DIV still enforces the minimum
    // spacing between accepted samples (also for external memory).
    parameter bit DIRECT_GATE = 0
) (
    input  logic clk, rst,
    input  logic [3:0] Write,
    input  logic Read,
    input  logic [31:0] Addr, WData,
    output logic [31:0] RData,
    input  logic [127:0] probes,
    input  logic fault,
    output logic [31:0] tap0, tap1,
    output logic fault_sw,
    input  logic stream_start, stream_stop, stream_force, stream_pop, stream_read, stream_update,
    input  logic stream_drop, stream_envelope,
    input  logic [15:0] stream_div, stream_pre, stream_sources, stream_index,
    input  logic [31:0] stream_trigger,
    output logic stream_running, stream_ready, stream_triggered, stream_both, mmio_busy,
    output logic [7:0] stream_revision, stream_frame_revision,
    output logic [7:0] stream_offset,
    output logic [63:0] stream_data,
    output wire ext_write, ext_read, ext_flush,
    output wire [16:0] ext_waddr, ext_raddr,
    output wire [63:0] ext_wdata,
    input wire [63:0] ext_rdata,
    input wire ext_valid, ext_pending, ext_error, ext_init,
    output wire ext_bin_write,
    output wire [9:0] ext_bin_addr,
    output wire [127:0] ext_bin_data,
    input wire stream_sample
);
    localparam bit EXT = EXTERNAL_DIV != 0;
    localparam bit PREVIEW = DIRECT && EXT && DEPTH >= 2048;
    if (EXTERNAL_PREVIEW && DEPTH > 32768) begin : invalid_preview_depth
        initial $fatal(1, "EXTERNAL_PREVIEW requires DEPTH <= 32768");
    end
    wire available = !EXT || (ext_init && !ext_error);
    localparam integer AW = $clog2(DEPTH);
    localparam bit TWO = DIRECT && DOUBLE_BUFFER;
    localparam integer RW = AW + (TWO ? 1 : 0);
    localparam integer N = 14;
    logic [N-1:0][3:0] we;
    logic [N-1:0][31:0] rd;
    logic [31:0] wd;
    periph_regs #(.N(N), .MEMORY_TYPE(MEMORY_TYPE)) regs (
        .clk(clk), .Write(Write), .Read(Read), .Addr(Addr), .WData(WData),
        .RData(RData), .we(we), .re(), .wdata(wd), .rdata(rd));

    logic active, triggered, done, read_valid;
    logic [15:0] sources, divider;
    logic [AW-1:0] pre, ptr;
    logic [31:0] trigger_cfg;
    logic [63:0] row;

    // Frozen MMIO configuration until STOP, including during readout. The two
    // CPU probe pairs and the software fault line remain live throughout.
    wire [3:0] cfg_we = {4{!active && !done && !stream_running}};
    periph_reg #(.W(16), .INIT(16'h3210)) channel_sel (
        .clk(clk), .rst(rst), .we(we[2] & cfg_we), .wdata(wd), .q(sources));
    periph_reg #(.W(16), .INIT(16'd1)) sample_div (
        .clk(clk), .rst(rst), .we(we[3] & cfg_we), .wdata(wd), .q(divider));
    periph_reg #(.W(AW)) history (
        .clk(clk), .rst(rst), .we(we[4] & cfg_we), .wdata(wd), .q(pre));
    periph_reg #(.W(32)) trigger_select (
        .clk(clk), .rst(rst), .we(we[5] & cfg_we), .wdata(wd), .q(trigger_cfg));
    periph_reg #(.W(32)) sw_pair0 (
        .clk(clk), .rst(rst), .we(we[11]), .wdata(wd), .q(tap0));
    periph_reg #(.W(32)) sw_pair1 (
        .clk(clk), .rst(rst), .we(we[12]), .wdata(wd), .q(tap1));
    periph_reg #(.W(1)) sw_event (
        .clk(clk), .rst(rst), .we(we[13]), .wdata(wd), .q(fault_sw));
    assign rd[0]  = 0;
    wire published = done && (!EXT || !ext_pending) && available;
    assign rd[1]  = {16'(EXTERNAL_DIV), 10'b0, !available, EXT && read_valid, EXT,
                     published && !stream_running, triggered, active || stream_running ||
                     (done && !published && available)};
    assign rd[2]  = {16'd0, sources};
    assign rd[3]  = {16'd0, divider};
    assign rd[4]  = 32'(pre);
    assign rd[5]  = trigger_cfg;
    assign rd[6]  = DEPTH;
    assign rd[7]  = 32'(ptr);
    assign rd[8]  = 0;
    assign rd[9]  = read_valid ? row[31:0] : 0;
    assign rd[10] = read_valid ? row[63:32] : 0;
    assign rd[11] = tap0;
    assign rd[12] = tap1;
    assign rd[13] = {31'd0, fault_sw};

    // A simultaneous CPU ARM wins. A stream can replace a completed CPU
    // frame, never a CPU capture still in progress.
    wire cpu_arm = !stream_running && we[0][0] && wd[7:0] == 1 && available && divider>=EXTERNAL_DIV;
    assign mmio_busy = active && !stream_running;
    wire start = DIRECT && stream_start && !stream_stop && !cpu_arm &&
                 !mmio_busy && !stream_running && available && stream_div>=EXTERNAL_DIV;
    wire stop_req = !available || (stream_running ? stream_stop : we[0][0] && wd[7:0] == 2);
    wire force_req = stream_running ? stream_force : we[0][0] && wd[7:0] == 4;
    wire update = DIRECT && stream_running && stream_update && !stop_req;
    wire drop = update && stream_drop;
    logic writer, reader;
    logic [1:0] full;
    logic [AW-1:0] head [0:1];
    logic [7:0] revision [0:1];
    assign stream_ready = stream_running && full[reader];
    assign stream_both = stream_running && (&full) && TWO;
    assign stream_frame_revision = stream_ready ? revision[reader] : 8'b0;
    assign stream_triggered = stream_running && triggered;
    wire pop = stream_ready && stream_pop;
    wire push = stream_running && published;
    wire repeat_arm = stream_running && !active && !done && !full[writer] && !stream_stop;
    wire arm = cpu_arm || start || repeat_arm || drop;

    // DONE persists until the memory adapter commits the final row. Publish the ring pointer
    // before allowing another ARM. Concurrent push/pop target different banks.
    always_ff @(posedge clk) begin
        if (rst || !DIRECT || stream_stop || !available) begin
            stream_running <= 0;
            writer <= 0;
            reader <= 0;
            full <= 0;
        end else if (drop) begin
            // Restart from physical row zero. An unsealed external tail
            // is overwritten in place, sealed bursts drain in FIFO order.
            writer <= 0;
            reader <= 0;
            full <= 0;
        end else begin
            if (start) stream_running <= 1;
            if (push) begin
                head[writer] <= ptr;
                full[writer] <= 1;
                writer <= TWO && !writer;
            end
            if (pop) begin
                full[reader] <= 0;
                reader <= TWO && !reader;
            end
        end
    end

    // Divider and sources stay fixed. UPDATE changes only the trigger and
    // history. A triggered frame has already frozen its revision and length.
    logic [15:0] capture_sources, capture_div;
    logic [AW-1:0] capture_pre;
    logic [2:0] mode;
    logic [1:0] channel;
    logic signed [15:0] level;
    always_ff @(posedge clk) begin
        if (rst || stop_req || !stream_running) stream_revision <= 0;
        else if (update) stream_revision <= stream_revision + 1'b1;
        if (start || cpu_arm) begin
            capture_sources <= start ? stream_sources : sources;
            capture_div <= start ? stream_div : divider;
        end
        if (start || cpu_arm || update) begin
            capture_pre <= cpu_arm ? pre : stream_pre[AW-1:0];
            mode <= cpu_arm ? trigger_cfg[2:0] : stream_trigger[2:0];
            channel <= cpu_arm ? trigger_cfg[5:4] : stream_trigger[5:4];
            level <= cpu_arm ? trigger_cfg[31:16] : stream_trigger[31:16];
        end
    end

    // Sample divider and event capture. Even one-clock fault pulses between
    // two samples survive decimation and the initial pretrigger fill.
    logic [15:0] phase;
    logic force_latch, fault_latch;
    wire tick = active && phase == 0 && (!DIRECT_GATE || !stream_running || stream_sample);
    always_ff @(posedge clk) begin
        if (rst || stop_req || arm) begin
            phase <= 0;
            force_latch <= !rst && (start || repeat_arm) && stream_force;
            fault_latch <= !rst && arm && fault;
        end else if (active) begin
            if (tick) phase <= capture_div == 0 ? 16'd0 : capture_div - 16'd1;
            else if (phase != 0) phase <= phase - 16'd1;
            if (force_req || update) force_latch <= force_req;
            if (fault || update) fault_latch <= fault;
        end
    end

    // Pipeline the source mux and signed comparison. The event flags travel
    // with their row, so pipeline latency never shifts the trigger point.
    logic [63:0] selected, sampled;
    logic [63:0] muxed;
    for (genvar i = 0; i < 4; i++) begin : g_source
        assign muxed[i*16 +: 16] = probes[{capture_sources[i*4 +: 3], 4'b0} +: 16];
    end
    logic valid0, valid1, fault0, fault1, force0, force1;
    logic ge, le, prev_ge, prev_le, prev_valid;
    wire signed [15:0] value = selected[{channel, 4'b0} +: 16];
    always_ff @(posedge clk) begin
        if (rst || stop_req || arm || !active) begin
            valid0 <= 0;
            valid1 <= 0;
        end else begin
            valid0 <= tick;
            valid1 <= valid0;
        end
        if (tick) begin
            selected <= muxed;
            force0 <= force_latch || force_req;
            fault0 <= fault_latch || fault;
        end
        if (valid0) begin
            sampled <= selected;
            ge <= value >= level;
            le <= value <= level;
            force1 <= force0;
            fault1 <= fault0;
        end
    end

    logic hit;
    always_comb begin
        case (mode)
            0: hit = 1;
            1: hit = prev_valid && !prev_ge && ge;
            2: hit = prev_valid && !prev_le && le;
            3: hit = ge;
            4: hit = le;
            5: hit = fault1;
            default: hit = 0;
        endcase
    end

    // ptr points to the next write, and hence to the oldest row once the
    // full ring is frozen. Exactly pre rows before and DEPTH-1-pre after.
    logic [AW-1:0] post_left;
    logic wrapped, update_q;
    // The sample pipeline never stalls. At UPDATE and one cycle later
    // the comparator still describes the old threshold. Ignore those hits
    // and require two comparisons under the new settings for edge modes.
    always_ff @(posedge clk) update_q <= !rst && update;
    wire compare_valid = !update && !update_q;
    wire history_ready = wrapped || ptr >= capture_pre;
    wire commit_row = active && valid1 && !arm && !stop_req && !rst;
    always_ff @(posedge clk) begin
        if (rst || stop_req || arm) begin
            ptr <= 0;
            wrapped <= 0;
            active <= arm && !rst && !stop_req;
            triggered <= 0;
            done <= 0;
            prev_valid <= 0;
        end else if (push) begin
            done <= 0;
        end else if (commit_row) begin
            ptr <= ptr + 1'b1;
            if (&ptr) wrapped <= 1;
            prev_valid <= compare_valid;
            prev_ge <= ge;
            prev_le <= le;
            if (!triggered) begin
                if (compare_valid && history_ready && (hit || force1)) begin
                    triggered <= 1;
                    if (stream_running) revision[writer] <= stream_revision;
                    post_left <= ~capture_pre;
                    if (&capture_pre) begin
                        active <= 0;
                        done <= 1;
                    end
                end
            end else begin
                post_left <= post_left - 1'b1;
                if (post_left == 1) begin
                    active <= 0;
                    done <= 1;
                end
            end
        end else if (update) prev_valid <= 0;
    end

    // MMIO uses a physical row. The stream requests logical rows, oldest
    // first. Latch bank and address together, even on a simultaneous POP.
    wire load_row = !stream_running && published && (&we[8]);
    wire request = stream_ready && stream_read && !stream_stop && !drop;
    wire preview_request = PREVIEW && request && stream_envelope;
    wire [16:0] preview_addr;
    wire preview_valid;
    wire [63:0] preview_data;
    logic [16:0] stream_addr;
    logic stream_load, stream_valid;
    always_ff @(posedge clk) begin
        stream_load <= request && (!preview_request || EXTERNAL_PREVIEW);
        stream_valid <= stream_load;
        if (rst || !DIRECT || stream_stop || drop) begin
            stream_load <= 0;
            stream_valid <= 0;
            stream_data <= 0;
        end else if (preview_valid) stream_data <= preview_data;
        else if (EXT ? ext_valid : stream_valid) stream_data <= EXT ? ext_rdata : row;
        if (request)
            stream_addr <= EXTERNAL_PREVIEW && preview_request ? preview_addr :
                           17'(RW'({reader, head[reader] + stream_index[AW-1:0]}));
    end

    // Exactly 512 physical groups per external bank. Reset at each group
    // boundary, including after ring wrap. On a partial last group the
    // corresponding RAM entry therefore describes ONLY the newest tail.
    // The host can recover the oldest prefix from raw rows [0, W-offset).
    if (PREVIEW) begin : envelope
        localparam integer SHIFT = AW-9;
        logic [63:0] lo, hi;
        wire first = ptr[SHIFT-1:0] == 0;
        wire [8:0] read_group = head[reader][AW-1:SHIFT] + stream_index[9:1];
        assign stream_offset = stream_ready ? 8'(head[reader][SHIFT-1:0]) : 8'd0;
        for (genvar n=0; n<4; n++) begin : extrema
            wire signed [15:0] v = sampled[n*16 +: 16];
            always_ff @(posedge clk) if (commit_row) begin
                if (first || v < $signed(lo[n*16 +: 16])) lo[n*16 +: 16] <= v;
                if (first || v > $signed(hi[n*16 +: 16])) hi[n*16 +: 16] <= v;
            end
        end
        if (EXTERNAL_PREVIEW) begin : external_bins
            // lo/hi include the row just accepted. DONE is visible in
            // this same cycle for a partial tail. Sample the old writer
            // and physical group before the ring pointer can advance.
            logic committed, last_in_group;
            logic [9:0] bin_addr;
            always_ff @(posedge clk) begin
                committed <= commit_row && stream_running;
                last_in_group <= &ptr[SHIFT-1:0];
                bin_addr <= {writer,ptr[AW-1:SHIFT]};
            end
            assign ext_bin_write = committed && (last_in_group || done) &&
                                   !rst && !stop_req && !drop;
            assign ext_bin_addr = bin_addr;
            assign ext_bin_data = {hi,lo};
            assign preview_addr = {1'b1,5'b0,reader,read_group,stream_index[0]};
            assign preview_valid = 0;
            assign preview_data = 0;
        end else begin : internal_bins
            localparam integer BW = TWO ? 10 : 9;
            (* syn_ramstyle = "block_ram" *) logic [127:0] extrema_ram [0:(1<<BW)-1];
            logic [BW-1:0] bin_wr, bin_rd;
            logic write_bin, read_bin, read_valid_q, select_hi, select_hi_q;
            logic [127:0] pair;
            // Registered extrema reach RAM on the next clock, no later than
            // publication. Reads use a separate synchronous RAM port.
            always_ff @(posedge clk) begin
                write_bin <= commit_row;
                bin_wr <= BW'({writer,ptr[AW-1:SHIFT]});
                if (write_bin) extrema_ram[bin_wr] <= {hi,lo};
                read_bin <= preview_request;
                read_valid_q <= read_bin && !rst && !drop && !stream_stop;
                bin_rd <= BW'({reader,read_group});
                select_hi <= stream_index[0];
                select_hi_q <= select_hi;
                if (read_bin) pair <= extrema_ram[bin_rd];
            end
            assign preview_valid = read_valid_q;
            assign preview_data = select_hi_q ? pair[127:64] : pair[63:0];
            assign preview_addr = 0;
        end
    end else begin : no_envelope
        assign stream_offset = 0;
        assign preview_valid = 0;
        assign preview_data = 0;
        assign preview_addr = 0;
    end
    if (!PREVIEW || !EXTERNAL_PREVIEW) begin : no_external_bins
        assign ext_bin_write = 0;
        assign ext_bin_addr = 0;
        assign ext_bin_data = 0;
    end

    // One simple dual-port RAM. Only a free bank can be written. The output
    // register delivers stream_data two clocks after accepting the request.
    wire [RW-1:0] wr_addr = RW'({writer, ptr});
    wire [16:0] rd_addr = stream_load ? stream_addr : 17'(wd[AW-1:0]);
    assign ext_write = EXT && commit_row;
    assign ext_flush = EXT && done;
    assign ext_waddr = 17'(wr_addr);
    assign ext_wdata = sampled;
    assign ext_read = EXT && (load_row || stream_load);
    assign ext_raddr = rd_addr;
    if (EXT) begin : external_rows
        always_ff @(posedge clk) if (ext_valid) row <= ext_rdata;
    end else begin : internal_rows
        (* syn_ramstyle = "block_ram" *) logic [63:0] ram [0:(1<<RW)-1];
        always_ff @(posedge clk) begin
            if (commit_row) ram[wr_addr] <= sampled;
            if (load_row || stream_load) row <= ram[rd_addr[RW-1:0]];
        end
    end
    always_ff @(posedge clk) begin
        if (rst || arm || stop_req || (EXT && load_row)) read_valid <= 0;
        else if (EXT ? ext_valid : load_row) read_valid <= 1;
    end
endmodule
