`timescale 1ns/1ps
module tb_sifu_single_channel;
    localparam string DEV = "sifu_single_channel";
    `include "periph_tb.svh"

    logic saw_running = 1'b1;
    wire saw_clock = clk & saw_running;
    logic sync1 = 1'b0, sync2 = 1'b1;
    logic [11:0] pulse_start = 12'd1;
    logic [11:0] pulse_end = 12'd3;
    wire [1:0] gates;

    sifu_single_channel dut (
        .clock(saw_clock), .rst(rst), .pulse_start(pulse_start), .pulse_end(pulse_end),
        .sync1(sync1), .sync2(sync2), .thyr_out1(gates[1]), .thyr_out2(gates[0])
    );

    initial begin
        reset_dut();
        tick(2);
        check(dut.cnt === 12'd2, "Счётчик внутри окна импульса", 32'(dut.cnt), 2);
        check(gates === 2'b10, "Импульс на первом выходе", 32'(gates), 2);

        saw_running = 1'b0;
        tick();
        check(dut.cnt === 12'd2, "Остановка такта пилы сохраняет счётчик", 32'(dut.cnt), 2);
        pulse_end = 12'hFFF;
        tick();
        check(gates === 2'b10, "Максимальный конец окна включает текущий отсчёт", 32'(gates), 2);
        pulse_start = 12'hFFF;
        tick();
        check(gates === 2'b00, "Максимальное начало окна исключает текущий отсчёт", 32'(gates), 0);

        pulse_start = 12'd1;
        pulse_end = 12'd3;
        tick();
        check(gates === 2'b10, "Перед сбросом импульс активен, такт пилы остановлен", 32'(gates), 2);
        rst = 1'b1;
        tick();
        check(dut.cnt === 12'd0, "Асинхронный сброс счётчика без фронта такта пилы", 32'(dut.cnt), 0);
        check(gates === 2'b00, "Асинхронный сброс завершает импульс", 32'(gates), 0);
        rst = 1'b0;

        pulse_start = 12'd0;
        pulse_end = 12'd0;
        saw_running = 1'b1;
        tick(4095);
        check(dut.cnt === 12'hFFF, "Последнее значение 12-битного счётчика", 32'(dut.cnt), 4095);
        check(gates === 2'b00, "До переполнения счётчик вне окна [0, 0]", 32'(gates), 0);
        tick();
        check(dut.cnt === 12'd0, "Счётчик переполняется в 0", 32'(dut.cnt), 0);
        check(gates === 2'b10, "После переполнения импульс в окне [0, 0]", 32'(gates), 2);
        tick();
        check(gates === 2'b00, "Окно [0, 0] длится один такт пилы", 32'(gates), 0);

        sync1 = 1'b1;
        tick();
        check(dut.cnt === 12'd0, "Два закрытых оптрона сбрасывают счётчик", 32'(dut.cnt), 0);
        check(gates === 2'b00, "В мёртвой зоне оба выхода выключены", 32'(gates), 0);
        sync2 = 1'b0;
        pulse_start = 12'd1;
        pulse_end = 12'd1;
        tick();
        check(gates === 2'b01, "Следующая полярность начинает счёт с нуля", 32'(gates), 1);

        finish_tests();
    end
endmodule
