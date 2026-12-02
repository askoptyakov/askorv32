`timescale 1ns/1ps
module tb_grid_sim;
    localparam string DEV = "grid_sim";
    `include "periph_tb.svh"

    // #1 Такт имитатора для двух частот сети
    localparam int SECTOR_TICKS = 1324;
    localparam int PERIOD_TICKS = 6 * SECTOR_TICKS;
    localparam int DEAD_TICKS = 44;

    logic clk_saw = 1'b0;
    real saw_half_ns = 1.0e9 / (2.0 * 50 * PERIOD_TICKS);
    always #(saw_half_ns) clk_saw = ~clk_saw;

    wire [5:0] sync_n;
    grid_sim dut (.clk_saw(clk_saw), .rst(rst), .sync_n(sync_n));

    // #2 Эталонная последовательность начал полуволн AB, AC, BC, BA, CA, CB
    localparam logic [17:0] PHASE_BITS = {3'd3, 3'd4, 3'd1, 3'd2, 3'd5, 3'd0};
    localparam logic [5:0] INITIAL_SYNC = 6'b100111; // В начале периода активны CA и CB.

    function automatic int phase_bit(input int sector);
        return int'(PHASE_BITS[3 * sector +: 3]);
    endfunction

    // #3 Сверка всех отсчётов и измерение периода между спадами AB
    task automatic check_frequency(input int grid_hz);
        real expected_period_ns, first_edge_ns, measured_period_ns;
        logic [5:0] expected_sync, first_bad_actual, first_bad_expected;
        logic previous_ab;
        int first_bad_tick, ab_edges, first_edge_tick, measured_period_ticks;

        expected_period_ns = 1.0e9 / grid_hz;
        saw_half_ns = expected_period_ns / (2.0 * PERIOD_TICKS);
        rst = 1'b1;
        repeat (2) @(negedge clk_saw);
        check(sync_n === 6'b111111, "При сбросе все сигналы неактивны", 32'(sync_n), 63);

        rst = 1'b0;
        #1;
        expected_sync = INITIAL_SYNC;
        check(sync_n === expected_sync, "Начальная фаза после сброса", 32'(sync_n), 32'(expected_sync));
        previous_ab = sync_n[0];
        first_bad_tick = -1;
        first_bad_actual = '0;
        first_bad_expected = '0;
        ab_edges = 0;
        first_edge_ns = 0.0;
        first_edge_tick = 0;
        measured_period_ns = 0.0;
        measured_period_ticks = 0;

        for (int elapsed = 1; elapsed <= PERIOD_TICKS + DEAD_TICKS; elapsed++) begin
            int sector, tick_in_sector;
            @(negedge clk_saw);
            sector = (elapsed / SECTOR_TICKS) % 6;
            tick_in_sector = elapsed % SECTOR_TICKS;
            // В эталоне уровни изменяются только на границах мёртвой зоны.
            if (tick_in_sector == DEAD_TICKS)
                expected_sync[phase_bit(sector)] = 1'b0;
            if (tick_in_sector == SECTOR_TICKS - DEAD_TICKS)
                expected_sync[phase_bit((sector + 4) % 6)] = 1'b1;

            if (first_bad_tick == -1 && sync_n !== expected_sync) begin
                first_bad_tick = elapsed;
                first_bad_actual = sync_n;
                first_bad_expected = expected_sync;
            end

            if (previous_ab === 1'b1 && sync_n[0] === 1'b0) begin
                if (ab_edges == 0) begin
                    first_edge_tick = elapsed;
                    first_edge_ns = $realtime;
                end else if (ab_edges == 1) begin
                    measured_period_ticks = elapsed - first_edge_tick;
                    measured_period_ns = $realtime - first_edge_ns;
                end
                ab_edges++;
            end
            previous_ab = sync_n[0];
        end

        check(first_bad_tick == -1, $sformatf("%0d Гц, шесть полуволн, первое расхождение на такте %0d",
              grid_hz, first_bad_tick), 32'(first_bad_actual), 32'(first_bad_expected));
        check(ab_edges == 2, $sformatf("%0d Гц, два начала полуволны AB", grid_hz), 32'(ab_edges), 2);
        check(measured_period_ticks == PERIOD_TICKS, $sformatf("%0d Гц, длина периода в тактах", grid_hz),
              32'(measured_period_ticks), PERIOD_TICKS);
        // Округление каждого полупериода такта до 1 пс даёт до 1 пс ошибки на такт.
        check((measured_period_ns <= expected_period_ns + PERIOD_TICKS * 0.001) &&
              (measured_period_ns >= expected_period_ns - PERIOD_TICKS * 0.001),
              $sformatf("%0d Гц, длительность периода в нс", grid_hz),
              32'($rtoi(measured_period_ns)), 32'($rtoi(expected_period_ns)));

        rst = 1'b1;
        #1;
        check(sync_n === 6'b111111, "Сброс снимает активные сигналы без фронта такта", 32'(sync_n), 63);
        rst = 1'b0;
        #1;
        check(sync_n === INITIAL_SYNC, "Сброс возвращает общую фазу в начало периода",
              32'(sync_n), 32'(INITIAL_SYNC));
    endtask

    // #4 Проверка частот 50 и 60 Гц
    initial begin
        check_frequency(50);
        check_frequency(60);
        finish_tests();
    end
endmodule
