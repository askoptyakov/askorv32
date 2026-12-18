// SPDX-License-Identifier: Apache-2.0
// ASKORV32 Classical CAN peripheral: bxCAN-style data path, native register map.
module askorv_can_top #(parameter bit MEMORY_TYPE = 1'b0) (
    input logic clk, rst,
    input logic [3:0] Write,
    input logic [31:0] Addr, WData,
    output logic [31:0] RData,
    input logic rx,
    output logic tx, irq
);
    logic en, core_tx, tx_valid, tx_done, rx_valid;
    logic [1:0] mode;
    logic [16:0] timing;
    logic [31:0] tx_id, rx_id;
    logic [3:0] tx_dlc, rx_dlc;
    logic [63:0] tx_data, rx_data;
    logic [6:0] events;
    logic [18:0] error_status;
    assign tx = (rst || !en) ? 1'b1 : core_tx;
    askorv_can_phy phy (.clk(clk), .reset(rst || !en), .tx(core_tx), .rx(rx),
        .timing(timing), .mode(mode), .tx_id(tx_id), .tx_dlc(tx_dlc), .tx_data(tx_data),
        .tx_valid(tx_valid), .tx_done(tx_done), .rx_id(rx_id), .rx_dlc(rx_dlc),
        .rx_data(rx_data), .rx_valid(rx_valid), .events(events), .error_status(error_status));
    askorv_can_mmio #(.MEMORY_TYPE(MEMORY_TYPE)) mmio (
        .clk(clk), .rst(rst), .Write(Write), .Addr(Addr), .WData(WData), .RData(RData),
        .irq(irq), .en(en), .mode(mode), .timing(timing), .tx_id(tx_id), .tx_dlc(tx_dlc),
        .tx_data(tx_data), .tx_valid(tx_valid), .tx_done(tx_done),
        .rx_id(rx_id), .rx_dlc(rx_dlc), .rx_data(rx_data), .rx_valid(rx_valid),
        .events(events), .error_status(error_status));
endmodule

module askorv_can_mmio #(parameter bit MEMORY_TYPE = 1'b0) (
    input logic clk, rst,
    input logic [3:0] Write,
    input logic [31:0] Addr, WData,
    output logic [31:0] RData,
    output logic irq, en,
    output logic [1:0] mode,
    output logic [16:0] timing,
    output logic [31:0] tx_id,
    output logic [3:0] tx_dlc,
    output logic [63:0] tx_data,
    output logic tx_valid,
    input logic tx_done,
    input logic [31:0] rx_id,
    input logic [3:0] rx_dlc,
    input logic [63:0] rx_data,
    input logic rx_valid,
    input logic [6:0] events,
    input logic [18:0] error_status
);
    localparam logic [31:0] ID_ALLOWED = 32'hdfff_ffff;
    logic [31:0] tx_store_id [0:2];
    logic [3:0] tx_store_dlc [0:2];
    logic [63:0] tx_store_data [0:2];
    logic [2:0] tx_pending, done_sticky;
    logic active, choose_valid;
    logic [1:0] active_slot, choose_slot;
    logic [31:0] filter_id [0:7], filter_mask [0:7];
    logic [1:0] filter_cfg [0:7];
    logic accept_rx, rx_route, matched;
    logic [1:0] head [0:1], tail [0:1], count [0:1];
    logic [31:0] fifo_id [0:1][0:2];
    logic [3:0] fifo_dlc [0:1][0:2];
    logic [63:0] fifo_data [0:1][0:2];
    logic [1:0] overrun, pop_fifo, push_fifo, overrun_event, room;
    logic [6:0] sticky_events;
    logic [14:0] interrupt_enable, causes;
    logic qctrl, ctrl_write;
    logic [31:0] rd, mask;
    logic [5:0] idx;
    logic [2:0] clear_done;
    logic [1:0] clear_overrun;
    logic [6:0] clear_events;
    assign idx = Addr[7:2]; // 256 B register map per instance.
    assign mask = {{8{Write[3]}}, {8{Write[2]}}, {8{Write[1]}}, {8{Write[0]}}};
    assign ctrl_write = idx == 0 && Write[0];
    assign qctrl = !en || (ctrl_write && !WData[0]);
    assign causes = {(error_status[18:17] == 2'd2), sticky_events,
                     overrun, done_sticky, (count[1] != 0), (count[0] != 0)};
    assign irq = en && (|(interrupt_enable & causes));
    assign clear_done = idx == 3 && Write[0] ? WData[4:2] : 3'b0;
    assign clear_overrun = idx == 3 && Write[0] ? WData[6:5] : 2'b0;
    assign clear_events = idx == 3 ? (WData[13:7] & mask[13:7]) : 7'b0;
    assign tx_id = active ? tx_store_id[active_slot] : 32'd0;
    assign tx_dlc = active ? tx_store_dlc[active_slot] : 4'd0;
    assign tx_data = active ? tx_store_data[active_slot] : 64'd0;
    assign tx_valid = en && active && mode != 2'd1 && error_status[18:17] != 2'd2;

    function automatic logic [30:0] arbitration_key(input logic [31:0] id);
        // Same base ID: standard always wins against extended (RTR/SRR or IDE).
        if (id[30]) arbitration_key = {id[28:18], 1'b1, id[17:0], id[31]};
        else arbitration_key = {id[10:0], 1'b0, 18'b0, id[31]};
    endfunction
    function automatic logic [1:0] step3(input logic [1:0] val);
        step3 = val == 2'd2 ? 2'd0 : val + 2'd1;
    endfunction
    function automatic logic valid_header(input logic [31:0] id);
        valid_header = !id[29] && (id[30] || id[28:11] == 0);
    endfunction

    always_comb begin
        choose_valid = 1'b0;
        choose_slot = 2'd0;
        for (int i = 0; i < 3; i++)
            if (tx_pending[i] && (!choose_valid ||
                arbitration_key(tx_store_id[i]) < arbitration_key(tx_store_id[choose_slot]))) begin
                choose_valid = 1'b1;
                choose_slot = 2'(i);
            end
    end

    always_comb begin
        accept_rx = 1'b1;
        rx_route = 1'b0;
        matched = 1'b0;
        for (int i = 0; i < 8; i++) begin
            if (filter_cfg[i][0]) begin
                accept_rx = matched;
                if (!matched && ((rx_id ^ filter_id[i]) & filter_mask[i]) == 0) begin
                    matched = 1'b1;
                    accept_rx = 1'b1;
                    rx_route = filter_cfg[i][1];
                end
            end
        end
    end

    always_comb begin
        for (int i = 0; i < 2; i++) begin
            pop_fifo[i] = idx == 6'd20 + 6'(4*i) && Write[0] && WData[0] && count[i] != 0;
            room[i] = count[i] != 2'd3 || pop_fifo[i];
            push_fifo[i] = en && rx_valid && accept_rx && rx_route == 1'(i) && room[i];
            overrun_event[i] = en && rx_valid && accept_rx && rx_route == 1'(i) && !room[i];
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            en <= 1'b0;
            mode <= 2'b00;
            timing <= 17'h03405; // 60 MHz: BRP=6, TSEG1=5, TSEG2=4, total 10 TQ.
            interrupt_enable <= 15'b0;
            for (int i=0; i<8; i++) begin
                filter_id[i] <= 0;
                filter_mask[i] <= 0;
                filter_cfg[i] <= 0;
            end
        end else begin
            if (ctrl_write && (!en || !WData[0])) begin
                en <= WData[0] && WData[2:1] != 2'd3;
                mode <= WData[2:1];
            end
            if (!en && idx == 1) begin
                for (int b=0; b<17; b++)
                    if (mask[b]) timing[b] <= WData[b];
            end
            if (idx == 2) begin
                for (int b=0; b<15; b++)
                    if (mask[b]) interrupt_enable[b] <= WData[b];
            end
            for (int i=0; i<8; i++) begin
                if (!en && idx == 6'd32 + 6'(4*i))
                    filter_id[i] <= ((filter_id[i] & ~mask) | (WData & mask)) & ID_ALLOWED;
                if (!en && idx == 6'd33 + 6'(4*i))
                    filter_mask[i] <= ((filter_mask[i] & ~mask) | (WData & mask)) & ID_ALLOWED;
                if (!en && idx == 6'd34 + 6'(4*i) && Write[0])
                    filter_cfg[i] <= WData[1:0];
            end
        end
    end

    // The slot contents are valid only through the FIFO pointers and count.
    // Keep global reset, register writes and filter priority off the wide
    // data enables. A full tail equals head, so only a pop permits reuse.
    always_ff @(posedge clk) begin
        for (int i=0; i<2; i++) begin
            if (en && rx_valid && room[i]) begin
                fifo_id[i][tail[i]] <= rx_id;
                fifo_dlc[i][tail[i]] <= rx_dlc;
                fifo_data[i][tail[i]] <= rx_data;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst || qctrl) begin
            tx_pending <= 3'b0;
            done_sticky <= 3'b0;
            sticky_events <= 7'b0;
            overrun <= 2'b0;
            active <= 1'b0;
            active_slot <= 0;
            for (int i=0; i<3; i++) begin
                tx_store_id[i] <= 0;
                tx_store_dlc[i] <= 0;
                tx_store_data[i] <= 0;
            end
            for (int i=0; i<2; i++) begin
                head[i] <= 0;
                tail[i] <= 0;
                count[i] <= 0;
            end
        end else begin
            done_sticky <= done_sticky & ~clear_done;
            sticky_events <= (sticky_events & ~clear_events) | events;
            overrun <= (overrun & ~clear_overrun) | overrun_event;
            if (active && tx_done) begin
                tx_pending[active_slot] <= 1'b0;
                done_sticky[active_slot] <= 1'b1;
                active <= 1'b0;
            end else if (!active && choose_valid) begin
                active <= 1'b1;
                active_slot <= choose_slot;
            end
            for (int i=0; i<3; i++) begin
                if (!tx_pending[i]) begin
                    if (idx == 6'd8 + 6'(i*4))
                        tx_store_id[i] <= (tx_store_id[i] & ~mask) | (WData & mask);
                    if (idx == 6'd9 + 6'(i*4) && Write[0]) begin
                        if (!WData[7]) tx_store_dlc[i] <= WData[3:0];
                        if (WData[7] && mode != 2'd1 && tx_store_dlc[i] <= 8 &&
                            valid_header(tx_store_id[i]) && error_status[18:17] != 2'd2)
                            tx_pending[i] <= 1'b1;
                    end
                    if (idx == 6'd10 + 6'(i*4))
                        tx_store_data[i][31:0] <= (tx_store_data[i][31:0] & ~mask) | (WData & mask);
                    if (idx == 6'd11 + 6'(i*4))
                        tx_store_data[i][63:32] <= (tx_store_data[i][63:32] & ~mask) | (WData & mask);
                end
            end
            for (int i=0; i<2; i++) begin
                // Only publish the staged frame in the selected FIFO.
                if (push_fifo[i]) tail[i] <= step3(tail[i]);
                if (pop_fifo[i]) head[i] <= step3(head[i]);
                case ({push_fifo[i], pop_fifo[i]})
                    2'b10: count[i] <= count[i] + 2'd1;
                    2'b01: count[i] <= count[i] - 2'd1;
                    default: ;
                endcase
            end
        end
    end

    always_comb begin
        rd = 32'b0;
        case (idx)
            0: rd = {29'd0, mode, en};
            1: rd = {15'd0, timing};
            2: rd = {17'd0, interrupt_enable};
            3: rd = {17'd0, causes};
            4: rd = {20'd0, count[1], count[0], 5'd0, tx_pending};
            5: rd = {13'd0, error_status};
            default: ;
        endcase
        // The windows are disjoint. Decode each block in parallel instead
        // of passing a 32-bit read through a chain of priority multiplexers.
        for (int i=0; i<3; i++) begin
            rd |= {32{idx == 6'd8 + 6'(i*4)}} & tx_store_id[i];
            rd |= {32{idx == 6'd9 + 6'(i*4)}} & {24'd0, tx_pending[i], 3'd0, tx_store_dlc[i]};
            rd |= {32{idx == 6'd10 + 6'(i*4)}} & tx_store_data[i][31:0];
            rd |= {32{idx == 6'd11 + 6'(i*4)}} & tx_store_data[i][63:32];
        end
        for (int i=0; i<2; i++) begin
            rd |= {32{count[i] != 0 && idx == 6'd20 + 6'(i*4)}} & fifo_id[i][head[i]];
            rd |= {32{count[i] != 0 && idx == 6'd21 + 6'(i*4)}} & {28'd0, fifo_dlc[i][head[i]]};
            rd |= {32{count[i] != 0 && idx == 6'd22 + 6'(i*4)}} & fifo_data[i][head[i]][31:0];
            rd |= {32{count[i] != 0 && idx == 6'd23 + 6'(i*4)}} & fifo_data[i][head[i]][63:32];
        end
        for (int i=0; i<8; i++) begin
            rd |= {32{idx == 6'd32 + 6'(i*4)}} & filter_id[i];
            rd |= {32{idx == 6'd33 + 6'(i*4)}} & filter_mask[i];
            rd |= {32{idx == 6'd34 + 6'(i*4)}} & {30'd0, filter_cfg[i]};
        end
    end
    generate if (MEMORY_TYPE) begin : gen_read_reg
        always_ff @(posedge clk) RData <= rd;
    end else begin : gen_read_comb
        assign RData = rd;
    end endgenerate
endmodule
