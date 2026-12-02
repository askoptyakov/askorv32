`timescale 1ns/1ps
module tb_sifu_nsb #(parameter bit MATLAB_EN = 0);
    localparam string DEV = "sifu_nsb";
    `include "periph_tb.svh"

    localparam logic [31:0] SAW_DIVIDER     = 32'h1600_000C;
    localparam logic [31:0] ALPHA           = 32'h1600_0010;
    localparam logic [31:0] PULSE_LENGTH    = 32'h1600_0014;
    localparam logic [31:0] STATUS          = 32'h1600_0000;
    localparam logic [31:0] RC_COMPENSATION = 32'h1600_0018;
    localparam logic [31:0] CONTROL         = 32'h1600_0008;
    localparam logic [31:0] PERIOD          = 32'h1600_0004;
    localparam logic [31:0] WORK_EN         = 32'h1;
    localparam logic [31:0] SIM_SELECT      = 32'h2;
    localparam int MAX_PERIOD = 65535;
    localparam int SIM_PERIOD = 7944;

    logic [5:0] nsb = '1;
    wire [1:0][31:0] read_data;
    wire [1:0][6:1] vs;
    assign RData = read_data[1];

    for (genvar sim_en = 0; sim_en <= 1; sim_en++) begin : g_source
        sifu_top #(.MEMORY_TYPE(1'b1), .MATLAB_EN(MATLAB_EN), .GRID_SIM_EN(1'(sim_en))) dut (
            .clk(clk), .rst(rst), .Write(Write), .Addr(Addr), .WData(WData), .RData(read_data[sim_en]),
            .sync_ab(nsb[0]), .sync_ba(nsb[1]), .sync_bc(nsb[2]),
            .sync_cb(nsb[3]), .sync_ca(nsb[4]), .sync_ac(nsb[5]),
            .vs1(vs[sim_en][1]), .vs2(vs[sim_en][2]), .vs3(vs[sim_en][3]),
            .vs4(vs[sim_en][4]), .vs5(vs[sim_en][5]), .vs6(vs[sim_en][6])
        );
    end
    wire clk_saw = g_source[1].dut.clk_saw;

    task automatic tick_saw(input int n = 1);
        repeat (n) @(posedge clk_saw);
        @(negedge clk);
    endtask

    task automatic check_registers(
        input logic [31:0] address, with_sim, nsb_only,
        input string what
    );
        logic [31:0] value;
        bus_rd(address, value);
        check(value === with_sim, $sformatf("%s (GRID_SIM_EN=1)", what), value, with_sim);
        check(read_data[0] === nsb_only, $sformatf("%s (GRID_SIM_EN=0)", what), read_data[0], nsb_only);
    endtask

    task automatic check_status(input logic [5:0] snapshot, input bit grid_sim, grid_nsb, input string what);
        check_registers(STATUS, {23'd0, snapshot, 1'b1, 1'b0, grid_sim},
                        {23'd0, snapshot, 1'b0, 1'b0, grid_nsb}, what);
    endtask

    task automatic check_period(input logic [31:0] expected, input string what);
        check_registers(PERIOD, expected, expected, what);
    endtask

    event ab_rise;
    task automatic emit_ab_rise(input int gap, low_ticks);
        // Вызовы с общей стартовой точкой дают ровно gap тактов между фронтами.
        repeat (gap - low_ticks) @(negedge clk_saw);
        nsb[0] = 0;
        repeat (low_ticks) @(negedge clk_saw);
        nsb[0] = 1;
        -> ab_rise;
    endtask

    initial begin
        rst = 0;
        #1;
        reset_dut();

        // #1 Снимок физических входов с задержкой в два фронта clk_saw
        // Медленное clk_saw оставляет такты шины для чтения в пределах одного периода.
        bus_wr(SAW_DIVIDER, 7);
        tick_saw(2);
        check_status('1, 0, 0, "Неактивные входы NSB, FAULT=0 и признак имитатора");
        nsb = 6'b010110;
        tick_saw();
        check_status('1, 1, 1, "Первый фронт clk_saw ещё не меняет снимок NSB");
        tick_saw();
        check_status(nsb, 1, 1, "Второй фронт clk_saw передаёт уровни NSB");
        rst = 1;
        check_status('1, 0, 0, "Сброс возвращает снимок NSB в неактивное состояние");
        nsb = '1;
        reset_dut();

        // #2 Выбор источника с имитатором и в сборке без него
        bus_wr(CONTROL, SIM_SELECT);
        check_registers(CONTROL, SIM_SELECT, SIM_SELECT, "CONTROL[1] читается в обеих сборках");
        tick_saw(100);
        check_status('1, 1, 0, "GRID берётся от выбранного источника");
        bus_wr(ALPHA, 2);
        bus_wr(RC_COMPENSATION, 1);
        bus_wr(PULSE_LENGTH, 2);
        bus_wr(CONTROL, WORK_EN | SIM_SELECT);
        nsb[0] = 0;
        tick_saw(6);
        check(vs[0] === 6'b100001, "NSB_AB формирует VS1 и VS6 при GRID_SIM_EN=0 и CONTROL[1]=1",
              32'(vs[0]), 32'h21);
        check_status(nsb, 1, 1, "Снимок NSB остаётся физическим при выбранном имитаторе");
        nsb = '1;
        reset_dut();

        // #3 Период NSB_AB при выбранной NSB, предел и восстановление после тайм-аута
        bus_wr(CONTROL, 0);
        check_period(0, "PERIOD после сброса");
        bus_wr(PERIOD, 32'hFFFF_FFFF);
        check_period(0, "Запись в PERIOD игнорируется");
        fork
            begin
                emit_ab_rise(24, 7);
                emit_ab_rise(24, 7);
                emit_ab_rise(37, 13);
                emit_ab_rise(MAX_PERIOD, 5);
                emit_ab_rise(MAX_PERIOD + 32, 7);
                emit_ab_rise(29, 11);
            end
            begin
                @(ab_rise);
                tick_saw(4);
                check_period(0, "Один восходящий фронт ещё не даёт периода");

                @(ab_rise);
                tick_saw(4);
                check_period(24, "Полный период NSB_AB при выбранной NSB");
                bus_wr(PERIOD, 0);
                check_period(24, "Запись не меняет измеренный период");

                @(ab_rise);
                tick_saw(4);
                check_period(37, "Изменившийся период считывается целиком");
                nsb[3] = 0;
                tick_saw(4);
                nsb[3] = 1;
                tick_saw(4);
                check_period(37, "Фронты NSB_CB не меняют PERIOD");

                @(ab_rise);
                tick_saw(4);
                check_period(MAX_PERIOD, "Интервал 65535 с новым фронтом измеряется");
                tick_saw(MAX_PERIOD - 8);
                check_period(MAX_PERIOD, "До тайм-аута сохраняется последнее измерение");
                tick_saw(8);
                check_period(0, "PERIOD обнуляется при тайм-ауте");

                @(ab_rise);
                tick_saw(4);
                check_period(0, "После тайм-аута первый фронт начинает новый отсчёт");
                @(ab_rise);
                tick_saw(4);
                check_period(29, "Период обновляется после второго фронта");
            end
        join

        // #4 Период при выборе имитатора и неактивных физических входах NSB
        bus_wr(CONTROL, SIM_SELECT);
        tick_saw(3 * SIM_PERIOD);
        check_registers(PERIOD, SIM_PERIOD, 29, "Период имитатора или последнее измерение NSB");

        reset_dut();
        bus_wr(CONTROL, SIM_SELECT);
        tick_saw(3 * SIM_PERIOD);
        check_registers(PERIOD, SIM_PERIOD, 0, "Период имитатора или ноль при неактивной NSB после сброса");
        check_status('1, 1, 0, "Снимок источников при измерении периода имитатора");
        finish_tests();
    end
endmodule
