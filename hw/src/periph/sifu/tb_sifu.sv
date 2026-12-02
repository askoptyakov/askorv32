`timescale 1ns/1ps
module tb_sifu #(parameter bit MATLAB_EN = 0);
    localparam string DEV = "sifu";
    `include "periph_tb.svh"

    localparam logic [31:0] SAW_DIVIDER      = 32'h1600_000C;
    localparam logic [31:0] ALPHA            = 32'h1600_0010;
    localparam logic [31:0] PULSE_LENGTH     = 32'h1600_0014;
    localparam logic [31:0] STATUS           = 32'h1600_0000;
    localparam logic [31:0] RC_COMPENSATION  = 32'h1600_0018;
    localparam logic [31:0] CONTROL          = 32'h1600_0008;
    localparam logic [31:0] WORK_EN          = 32'h0000_0001;
    localparam logic [31:0] SIM_SELECT       = 32'h0000_0002;
    localparam int PULSE_SAW_HALF_PERIOD = 51; //SAW_DIVIDER = 50 на Tang Nano 9K

    logic [5:0] sync_n = '1;
    wire [6:1] vs;
    sifu_top #(.MEMORY_TYPE(1'b1), .MATLAB_EN(MATLAB_EN)) dut
        (.clk(clk), .rst(rst), .Write(Write), .Addr(Addr), .WData(WData), .RData(RData),
         .sync_ab(sync_n[0]), .sync_ba(sync_n[1]), .sync_bc(sync_n[2]),
         .sync_cb(sync_n[3]), .sync_ca(sync_n[4]), .sync_ac(sync_n[5]),
         .vs1(vs[1]), .vs2(vs[2]), .vs3(vs[3]), .vs4(vs[4]), .vs5(vs[5]), .vs6(vs[6]));
    wire [5:0] sync_filtered;
    if (!MATLAB_EN) begin : g_standard_probes
        // Выходы фильтров в порядке входов NSB.
        assign sync_filtered = {dut.core.g_standard.generator.sync_cb_filter,
                                dut.core.g_standard.generator.sync_bc_filter,
                                dut.core.g_standard.generator.sync_ba_filter,
                                dut.core.g_standard.generator.sync_ab_filter,
                                dut.core.g_standard.generator.sync_ac_filter,
                                dut.core.g_standard.generator.sync_ca_filter};
    end

    function automatic logic [31:0] expected_status(input logic [5:0] nsb, input bit grid_on);
        // В этой конфигурации GRID_SIM_PRESENT = 1. AB находится в бите 3.
        return {23'd0, nsb, 1'b1, 1'b0, grid_on};
    endfunction

    task automatic tick_saw(input int n = 1);
        repeat (n) @(posedge dut.clk_saw);
        @(negedge clk);
    endtask

    task automatic check_direct_pulse(input int sync_input, input int thyristor);
        logic [6:1] expected_vs;
        int confirming_thyristor;
        confirming_thyristor = (thyristor == 1) ? 6 : thyristor - 1;
        expected_vs = '0;
        expected_vs[thyristor] = 1'b1;
        expected_vs[confirming_thyristor] = 1'b1;

        sync_n[sync_input] = 1'b0;
        // Три фронта переключают фильтр, следующие два доводят счётчик до 2.
        tick_saw(5);
        check(vs === 6'b0, $sformatf("VS%0d: до начала окна", thyristor), 32'(vs), 0);
        tick_saw();
        check(vs === expected_vs,
              $sformatf("Начало окна: прямой VS%0d и подтверждающий VS%0d", thyristor, confirming_thyristor),
              32'(vs), 32'(expected_vs));
        tick_saw(2);
        check(vs === expected_vs,
              $sformatf("Конец окна: прямой VS%0d и подтверждающий VS%0d", thyristor, confirming_thyristor),
              32'(vs), 32'(expected_vs));
        tick_saw();
        check(vs === 6'b0, $sformatf("VS%0d: после окончания окна", thyristor), 32'(vs), 0);

        sync_n = '1;
        tick_saw(4);
    endtask

    initial begin
        rst = 1'b0;
        #1;
        reset_dut();
        check_rd(SAW_DIVIDER, 0, "SAW_DIVIDER после сброса");
        check_rd(ALPHA, 0, "ALPHA после сброса");
        check_rd(PULSE_LENGTH, 0, "PULSE_LENGTH после сброса");
        check_rd(STATUS, expected_status(6'h3F, 0), "STATUS после сброса");
        check_rd(RC_COMPENSATION, 0, "RC_COMPENSATION после сброса");
        check_rd(CONTROL, 0, "CONTROL после сброса");
        check(dut.core.enable === 1'b0, "enable после начального сброса", 32'(dut.core.enable), 0);

        bus_wr(CONTROL, WORK_EN);
        check(dut.core.enable === 1'b0, "WORK_EN без настроек после сброса держит выходы закрытыми",
              32'(dut.core.enable), 0);

        bus_wr(SAW_DIVIDER, 32'hAABB_1234);
        bus_wr(ALPHA, 32'hCCDD_5678);
        bus_wr(PULSE_LENGTH, 32'hEEFF_9ABC);
        bus_wr(RC_COMPENSATION, 32'h1122_DEF0);
        bus_wr(CONTROL, 32'h3344_5AEA);
        check_rd(SAW_DIVIDER, 32'h1234, "SAW_DIVIDER, 16 бит");
        check_rd(ALPHA, 32'h5678, "ALPHA, 16 бит");
        check_rd(PULSE_LENGTH, 32'h9ABC, "PULSE_LENGTH, 16 бит");
        check_rd(STATUS, expected_status(6'h3F, 1), "STATUS.GRID при выбранном имитаторе");
        check_rd(RC_COMPENSATION, 32'hDEF0, "RC_COMPENSATION, 16 бит");
        check_rd(CONTROL, 32'h5AEA, "CONTROL, 16 бит");
        check(vs === 6'b000000, "VS1–VS6 без импульсов", 32'(vs), 0);

        bus_wrb(ALPHA, 32'h0000_00FF, 4'b0001);
        bus_wrb(PULSE_LENGTH, 32'h0000_3400, 4'b0010);
        bus_wrb(SAW_DIVIDER, 32'hFFFF_FFFF, 4'b1100);
        bus_wrb(RC_COMPENSATION, 32'h0000_0012, 4'b0001);
        bus_wrb(CONTROL, 32'h0000_003C, 4'b0001);
        check_rd(ALPHA, 32'h56FF, "Запись младшего байта ALPHA");
        check_rd(PULSE_LENGTH, 32'h34BC, "Запись старшего байта PULSE_LENGTH");
        check_rd(SAW_DIVIDER, 32'h1234, "Старшие 16 бит игнорируются");
        check_rd(RC_COMPENSATION, 32'hDE12, "Запись младшего байта RC_COMPENSATION");
        check_rd(CONTROL, 32'h5A3C, "Запись младшего байта CONTROL");

        bus_wr(SAW_DIVIDER, PULSE_SAW_HALF_PERIOD - 1);
        @(negedge dut.clk_saw);
        @(negedge clk);
        begin
            logic [11:0] previous_pulse_start;
            previous_pulse_start = dut.core.pulse_start;
            bus_wr(RC_COMPENSATION, 400);
            bus_wr(ALPHA, 1);
            tick(2);
            check(dut.core.pulse_start === previous_pulse_start, "Граница окна сохраняется между фронтами clk_saw",
                  32'(dut.core.pulse_start), 32'(previous_pulse_start));
            tick_saw();
            check(dut.core.pulse_start === 12'd401, "На фронте clk_saw применяется новая граница окна",
                  32'(dut.core.pulse_start), 401);
        end
        check(dut.core.enable === 1'b0, "Биты CONTROL без WORK_EN не разрешают работу", 32'(dut.core.enable), 0);
        bus_wr(CONTROL, 32'h0000_FFFE);
        check(dut.core.enable === 1'b0, "CONTROL[0] = 0 при установленных старших битах", 32'(dut.core.enable), 0);
        bus_wr(CONTROL, 32'h0000_FFFF);
        check(dut.core.enable === 1'b1, "CONTROL[0] = 1 при установленных старших битах", 32'(dut.core.enable), 1);
        bus_wr(CONTROL, WORK_EN);
        check(dut.core.enable === 1'b1, "WORK_EN = 1, ALPHA = 1", 32'(dut.core.enable), 1);

        bus_wr(ALPHA, 0);
        tick_saw();
        check(dut.core.enable === 1'b1, "WORK_EN = 1, ALPHA = 0 при настроенной длительности",
              32'(dut.core.enable), 1);
        bus_wr(ALPHA, 2670);
        tick_saw();
        check(dut.core.enable === 1'b0, "WORK_EN = 1, ALPHA = 2670", 32'(dut.core.enable), 0);
        bus_wr(ALPHA, 2669);
        tick_saw();
        check(dut.core.enable === 1'b1, "WORK_EN = 1, ALPHA = 2669", 32'(dut.core.enable), 1);
        bus_wr(CONTROL, 0);
        check(dut.core.enable === 1'b0, "WORK_EN = 0 при допустимом ALPHA", 32'(dut.core.enable), 0);
        bus_wr(CONTROL, WORK_EN);
        check(dut.core.enable === 1'b1, "Установка WORK_EN снова разрешает работу", 32'(dut.core.enable), 1);

        // Границы окна при сложении 16-битных настроек.
        bus_wr(ALPHA, 1);
        bus_wr(RC_COMPENSATION, 4094);
        bus_wr(PULSE_LENGTH, 1);
        tick_saw();
        check(dut.core.pulse_start === 12'hFFF && dut.core.enable === 1'b1,
              "Начало окна 4095 допустимо", 32'(dut.core.pulse_start), 4095);
        check(dut.core.pulse_end === 12'hFFF, "Конец окна 4096 ограничен 4095", 32'(dut.core.pulse_end), 4095);

        bus_wr(RC_COMPENSATION, 4095);
        tick_saw();
        check(dut.core.enable === 1'b0, "Начало окна 4096 запрещает импульсы", 32'(dut.core.enable), 0);
        bus_wr(RC_COMPENSATION, 4096);
        tick_saw();
        check(dut.core.enable === 1'b0, "Старшие биты RC_COMPENSATION запрещают импульсы", 32'(dut.core.enable), 0);

        bus_wr(RC_COMPENSATION, 0);
        bus_wr(PULSE_LENGTH, 4096);
        tick_saw();
        check(dut.core.enable === 1'b1, "Допустимое начало вновь разрешает импульсы", 32'(dut.core.enable), 1);
        check(dut.core.pulse_end === 12'hFFF, "Старшие биты PULSE_LENGTH ограничивают конец 4095",
              32'(dut.core.pulse_end), 4095);

        bus_wr(SAW_DIVIDER, 3);
        begin
            logic previous_clk_saw;
            bit rising_edge_seen, falling_edge_seen;
            int last_edge;
            previous_clk_saw = dut.clk_saw;
            rising_edge_seen = 0;
            falling_edge_seen = 0;
            last_edge = 0;
            // Первый фронт после записи может завершать неполный полупериод.
            for (int elapsed = 1; elapsed <= 16; elapsed++) begin
                tick();
                if (dut.clk_saw != previous_clk_saw) begin
                    if (last_edge != 0) begin
                        check(elapsed - last_edge == 4,
                              dut.clk_saw ? "clk_saw: 4 такта до переднего фронта" : "clk_saw: 4 такта до заднего фронта",
                              elapsed - last_edge, 4);
                        rising_edge_seen |= dut.clk_saw;
                        falling_edge_seen |= !dut.clk_saw;
                    end
                    previous_clk_saw = dut.clk_saw;
                    last_edge = elapsed;
                end
            end
            check(rising_edge_seen && falling_edge_seen, "clk_saw: оба фронта при SAW_DIVIDER = 3",
                  32'({rising_edge_seen, falling_edge_seen}), 3);
        end

        reset_dut();
        check(dut.core.enable === 1'b0, "Сброс снимает enable при ранее включённой работе", 32'(dut.core.enable), 0);
        check(dut.clk_saw === 1'b0, "Сброс устанавливает clk_saw в 0", 32'(dut.clk_saw), 0);
        if (!MATLAB_EN)
            check(sync_filtered === 6'h3F, "Сброс устанавливает выходы фильтров в 1", 32'(sync_filtered), 32'h3F);
        tick();
        check(dut.clk_saw === 1'b1, "clk_saw после одного такта при SAW_DIVIDER = 0", 32'(dut.clk_saw), 1);
        tick();
        check(dut.clk_saw === 1'b0, "clk_saw после двух тактов при SAW_DIVIDER = 0", 32'(dut.clk_saw), 0);
        check_rd(SAW_DIVIDER, 0, "Очистка SAW_DIVIDER");
        check_rd(ALPHA, 0, "Очистка ALPHA");
        check_rd(PULSE_LENGTH, 0, "Очистка PULSE_LENGTH");
        check_rd(RC_COMPENSATION, 0, "Очистка RC_COMPENSATION");
        check_rd(CONTROL, 0, "Очистка CONTROL");

        // #1 Выбор источника синхронизации и статус сети
        check(dut.selected_sync === sync_n, "После сброса выбрана NSB", 32'(dut.selected_sync), 32'(sync_n));
        bus_wr(STATUS, 32'hFFFF_FFFF);
        check_rd(STATUS, expected_status(6'h3F, 0), "Запись не меняет STATUS при неактивных входах NSB");
        for (int channel = 0; channel < 6; channel++) begin
            sync_n = ~(6'b000001 << channel);
            tick_saw(2);
            check_rd(STATUS, expected_status(sync_n, 1), $sformatf("STATUS при одном активном входе NSB %0d", channel));
        end
        bus_wr(STATUS, 0);
        check_rd(STATUS, expected_status(sync_n, 1), "Запись не снимает STATUS.GRID при активной NSB");
        sync_n = '1;
        bus_wr(CONTROL, SIM_SELECT);
        check(dut.selected_sync === dut.g_grid_sim.sim_sync, "СИФУ получает выходы grid_sim", 32'(dut.selected_sync), 32'(dut.g_grid_sim.sim_sync));
        tick_saw(2);
        check_rd(STATUS, expected_status(6'h3F, 1), "STATUS.GRID при работающем имитаторе и неактивной NSB");
        bus_wr(CONTROL, 0);
        check(dut.selected_sync === sync_n, "После снятия CONTROL[1] выбрана NSB", 32'(dut.selected_sync), 32'(sync_n));
        check_rd(STATUS, expected_status(6'h3F, 0), "STATUS.GRID снят при возврате к неактивной NSB");

        // #2 Фильтрация входов и импульсы штатного генератора
        if (!MATLAB_EN) begin
            bus_wr(SAW_DIVIDER, PULSE_SAW_HALF_PERIOD - 1);
            tick_saw(4);
            for (int channel = 0; channel < 6; channel++) begin
                logic [5:0] active_sync;
                active_sync = 6'h3F & ~(6'b000001 << channel);
                sync_n = active_sync;
                tick_saw(2);
                check(sync_filtered === 6'h3F, $sformatf("Фильтр входа %0d сохраняет 1 после двух нулей", channel),
                      32'(sync_filtered), 32'h3F);
                tick_saw();
                check(sync_filtered === active_sync, $sformatf("Три нуля переключают только фильтр входа %0d", channel),
                      32'(sync_filtered), 32'(active_sync));
                sync_n = '1;
                tick_saw(2);
                check(sync_filtered === active_sync, $sformatf("Фильтр входа %0d сохраняет 0 после двух единиц", channel),
                      32'(sync_filtered), 32'(active_sync));
                tick_saw();
                check(sync_filtered === 6'h3F, $sformatf("Три единицы восстанавливают фильтр входа %0d", channel),
                      32'(sync_filtered), 32'h3F);
            end

            sync_n[0] = 1'b0;
            tick_saw(2);
            check(sync_filtered === 6'h3F, "Двухтактовая помеха на AB подавлена", 32'(sync_filtered), 32'h3F);
            sync_n[0] = 1'b1;
            tick_saw();
            check(sync_filtered === 6'h3F, "После помехи на AB отложенного фронта нет", 32'(sync_filtered), 32'h3F);
            tick_saw(2);
            check(sync_filtered === 6'h3F, "После восстановления AB все выходы фильтров равны 1", 32'(sync_filtered), 32'h3F);

            bus_wr(ALPHA, 2);
            bus_wr(RC_COMPENSATION, 1);
            bus_wr(PULSE_LENGTH, 2);
            bus_wr(CONTROL, WORK_EN);
            // Окно по счётчику от 3 до 5 включительно.
            check_direct_pulse(0, 1); // AB
            check_direct_pulse(1, 4); // BA
            check_direct_pulse(2, 3); // BC
            check_direct_pulse(3, 6); // CB
            check_direct_pulse(4, 5); // CA
            check_direct_pulse(5, 2); // AC

            // При нулевом угле начало окна задаёт RC-компенсация.
            bus_wr(ALPHA, 0);
            bus_wr(RC_COMPENSATION, 3);
            check_direct_pulse(0, 1); // AB

            bus_wr(ALPHA, 2);
            bus_wr(RC_COMPENSATION, 1);
            bus_wr(PULSE_LENGTH, 10);
            bus_wr(CONTROL, WORK_EN | SIM_SELECT);
            sync_n[0] = 1'b0;
            tick_saw(4);
            check(dut.selected_sync === dut.g_grid_sim.sim_sync, "Входы NSB не меняют выбранные сигналы grid_sim",
                  32'(dut.selected_sync), 32'(dut.g_grid_sim.sim_sync));
            sync_n = '1;
            bus_wr(CONTROL, WORK_EN);
            tick_saw(4);

            sync_n[0] = 1'b0;
            tick_saw(6);
            check(vs === 6'b100001, "VS1 и VS6 активны до снятия WORK_EN", 32'(vs), 32'h21);
            bus_wr(CONTROL, 0);
            check(vs === 6'b0, "Снятие WORK_EN гасит импульсы при выбранной NSB", 32'(vs), 0);
            bus_wr(CONTROL, WORK_EN);
            check(vs === 6'b100001, "WORK_EN снова разрешает импульсы при выбранной NSB", 32'(vs), 32'h21);
            rst = 1'b1;
            #1;
            check(vs === 6'b0, "Сброс блокирует текущие импульсы", 32'(vs), 0);
            check(sync_filtered === 6'h3F, "Сброс возвращает фильтры в 1 без фронта clk_saw",
                  32'(sync_filtered), 32'h3F);
            check(dut.core.pulse_start === 12'd0, "Сброс обнуляет начало окна без фронта clk_saw",
                  32'(dut.core.pulse_start), 0);
            check(dut.core.pulse_end === 12'd0, "Сброс обнуляет конец окна без фронта clk_saw",
                  32'(dut.core.pulse_end), 0);
        end
        finish_tests();
    end
endmodule
