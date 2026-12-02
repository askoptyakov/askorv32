`timescale 1ns/1ps
module tb_sifu_grid #(parameter bit MATLAB_EN = 0);
    localparam string DEV = "sifu_grid";
    `include "periph_tb.svh"

    // #1 Подключение СИФУ к шине и входам NSB
    localparam logic [31:0] ALPHA           = 32'h1600_0010;
    localparam logic [31:0] PULSE_LENGTH    = 32'h1600_0014;
    localparam logic [31:0] RC_COMPENSATION = 32'h1600_0018;
    localparam logic [31:0] CONTROL         = 32'h1600_0008;
    localparam logic [31:0] WORK_EN         = 32'h0000_0001;
    localparam logic [31:0] SIM_SELECT      = 32'h0000_0002;

    wire [6:1] vs;
    sifu_top #(.MEMORY_TYPE(1'b1), .MATLAB_EN(MATLAB_EN)) dut (
        .clk(clk), .rst(rst), .Write(Write), .Addr(Addr), .WData(WData), .RData(RData),
        .sync_ab(1'b1), .sync_ba(1'b1), .sync_bc(1'b1),
        .sync_cb(1'b1), .sync_ca(1'b1), .sync_ac(1'b1),
        .vs1(vs[1]), .vs2(vs[2]), .vs3(vs[3]), .vs4(vs[4]), .vs5(vs[5]), .vs6(vs[6])
    );

    // #2 Проверка всех выходов за период сети
    localparam int SECTOR_TICKS = 1324;
    localparam int PERIOD_TICKS = 6 * SECTOR_TICKS;
    localparam int FILTER_TICKS = 3;
    localparam int PULSE_TICKS = 119;

    task automatic check_grid_angle(input int angle_deg, input int rc_ticks = 0);
        int alpha_ticks, first_pulse, phase, direct_vs, confirming_vs;
        logic [6:1] expected_vs;
        alpha_ticks = (PERIOD_TICKS * angle_deg + 180) / 360;
        first_pulse = FILTER_TICKS + alpha_ticks + rc_ticks;

        bus_wr(CONTROL, SIM_SELECT);
        bus_wr(ALPHA, 32'(alpha_ticks));
        bus_wr(RC_COMPENSATION, 32'(rc_ticks));
        bus_wr(PULSE_LENGTH, PULSE_TICKS - 1);
        // Период до включения оставляет время фазовым каналам принять оба входных фронта.
        repeat (PERIOD_TICKS) @(posedge dut.clk_saw);
        bus_wr(CONTROL, SIM_SELECT | WORK_EN);

        // Начало отсчёта — активация необработанного AB от имитатора.
        @(negedge dut.g_grid_sim.sim_sync[0]);
        for (int elapsed = 0; elapsed < PERIOD_TICKS; elapsed++) begin
            @(negedge clk);
            // Импульсы идут каждые 60°. Остаток даёт отсчёт внутри очередного окна.
            phase = (elapsed + PERIOD_TICKS - first_pulse) % PERIOD_TICKS;
            expected_vs = '0;
            if (phase % SECTOR_TICKS < PULSE_TICKS) begin
                direct_vs = phase / SECTOR_TICKS + 1;
                confirming_vs = (direct_vs == 1) ? 6 : direct_vs - 1;
                expected_vs[direct_vs] = 1'b1;
                expected_vs[confirming_vs] = 1'b1;
            end
            check(vs === expected_vs,
                  $sformatf("ALPHA = %0d град., RC = %0d, отсчёт от AB = %0d", angle_deg, rc_ticks, elapsed),
                  32'(vs), 32'(expected_vs));
            @(posedge dut.clk_saw);
        end

        // На следующем импульсе AB снимаем разрешение между фронтами clk_saw.
        repeat (first_pulse + 1) @(posedge dut.clk_saw);
        tick();
        check(vs === 6'b100001, "VS1 и VS6 активны до снятия WORK_EN", 32'(vs), 32'h21);
        tick();
        bus_wr(CONTROL, SIM_SELECT);
        check(dut.clk_saw === 1'b0 && vs === 6'b0,
              "Снятие WORK_EN гасит выходы без ожидания фронта clk_saw", 32'(vs), 0);
        bus_wr(CONTROL, SIM_SELECT | WORK_EN);
        check(vs === 6'b100001, "WORK_EN снова разрешает VS1 и VS6", 32'(vs), 32'h21);
        bus_wr(CONTROL, SIM_SELECT);
    endtask

    // #3 Проверяем пять углов и добавление RC-компенсации
    initial begin
        rst = 1'b0;
        #1;
        reset_dut();
        // SAW_DIVIDER = 0 позволяет ускорить моделирование без изменения числа отсчётов.
        check_grid_angle(0);
        check_grid_angle(30);
        check_grid_angle(60);
        check_grid_angle(90);
        check_grid_angle(120);
        check_grid_angle(120, 318);
        finish_tests();
    end
endmodule
