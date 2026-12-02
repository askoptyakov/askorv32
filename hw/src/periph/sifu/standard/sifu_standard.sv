// Штатный генератор импульсов трёхфазного выпрямителя.
module sifu_standard
   (input  logic        clk_saw, rst,
    input  logic        enable,
    input  logic        sync_ab, sync_ba, sync_bc, sync_cb, sync_ca, sync_ac,
    input  logic [11:0] pulse_start,
    input  logic [11:0] pulse_end,
    output logic        VS1, VS2, VS3, VS4, VS5, VS6
);
    // #1 Фильтрация входных сигналов синхронизации на такте clk_saw.
    wire sync_ab_filter, sync_ba_filter, sync_bc_filter;
    wire sync_cb_filter, sync_ca_filter, sync_ac_filter;
    filter_2bit filter_2bit_ab (.in(sync_ab), .clock(clk_saw), .rst(rst), .out(sync_ab_filter));
    filter_2bit filter_2bit_ba (.in(sync_ba), .clock(clk_saw), .rst(rst), .out(sync_ba_filter));
    filter_2bit filter_2bit_bc (.in(sync_bc), .clock(clk_saw), .rst(rst), .out(sync_bc_filter));
    filter_2bit filter_2bit_cb (.in(sync_cb), .clock(clk_saw), .rst(rst), .out(sync_cb_filter));
    filter_2bit filter_2bit_ca (.in(sync_ca), .clock(clk_saw), .rst(rst), .out(sync_ca_filter));
    filter_2bit filter_2bit_ac (.in(sync_ac), .clock(clk_saw), .rst(rst), .out(sync_ac_filter));

    // #2 Фазные каналы
    // Прямые импульсы AB/BA — VS3/VS6, BC/CB — VS5/VS2, CA/AC — VS1/VS4.
    wire gate_thyr1, gate_thyr2, gate_thyr3;
    wire gate_thyr4, gate_thyr5, gate_thyr6;
    sifu_single_channel channel_ab (
        .clock(clk_saw), .rst(rst), .pulse_start(pulse_start), .pulse_end(pulse_end),
        .sync1(sync_ab_filter), .sync2(sync_ba_filter),
        .thyr_out1(gate_thyr3), .thyr_out2(gate_thyr6)
    );
    sifu_single_channel channel_bc (
        .clock(clk_saw), .rst(rst), .pulse_start(pulse_start), .pulse_end(pulse_end),
        .sync1(sync_bc_filter), .sync2(sync_cb_filter),
        .thyr_out1(gate_thyr5), .thyr_out2(gate_thyr2)
    );
    sifu_single_channel channel_ca (
        .clock(clk_saw), .rst(rst), .pulse_start(pulse_start), .pulse_end(pulse_end),
        .sync1(sync_ca_filter), .sync2(sync_ac_filter),
        .thyr_out1(gate_thyr1), .thyr_out2(gate_thyr4)
    );

    // #3 Прямые и подтверждающие импульсы с общим разрешением выходов.
    assign VS1 = enable & (gate_thyr1 | gate_thyr2);
    assign VS2 = enable & (gate_thyr2 | gate_thyr3);
    assign VS3 = enable & (gate_thyr3 | gate_thyr4);
    assign VS4 = enable & (gate_thyr4 | gate_thyr5);
    assign VS5 = enable & (gate_thyr5 | gate_thyr6);
    assign VS6 = enable & (gate_thyr6 | gate_thyr1);
endmodule

// Фазный канал на основе OnePulse_3. Границы окна включительные.
module sifu_single_channel
   (input  logic        clock, rst,
    input  logic [11:0] pulse_start,
    input  logic [11:0] pulse_end,
    input  logic        sync1, sync2,
    output logic        thyr_out1, thyr_out2
);
    // #1 Счётчик фазного канала.
    logic [11:0] cnt;
    // Сброс действует и при остановленном такте пилы. В мёртвой зоне счётчик стоит на нуле.
    always_ff @(posedge clock or posedge rst)
        if (rst)                cnt <= '0;
        else if (sync1 & sync2) cnt <= '0;
        else                    cnt <= cnt + 1'b1;

    // #2 Формирование импульсов в заданном окне по активному входу.
    wire cn_t = (cnt >= pulse_start);
    wire cn_p = (cnt <= pulse_end);
    assign {thyr_out1, thyr_out2} = (cn_t & cn_p) ? {~sync1, ~sync2} : 2'b00;
endmodule
