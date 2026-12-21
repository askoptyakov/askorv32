// Запуск: python hw/sim/test_imem64.py. Тот же адрес на SP и на модели с i.mem.
`timescale 1ns/1ps
module tb_mem64;
    logic clk = 0, reset = 1, re = 1;
    logic [3:0] wstrb = 0;
    logic [31:0] a = 0, wd = 0;
    wire [31:0] bram, init;

    mem #(.MEMORY_TYPE(1), .BSRAM_SIZE(64)) banks (.rd(bram), .*);
    mem #(.MEMORY_TYPE(0), .SYNTH_SIZE(16384), .INIT_FILE("i.mem")) image (.rd(init), .*);

    task automatic tick;
        #5 clk = 1;
        #5 clk = 0;
    endtask

    task automatic check_word(input logic [31:0] addr, expected);
        a = addr;
        tick();
        if (bram !== expected || init !== expected)
            $fatal(1, "addr=%h expected=%h SP=%h .mem=%h", a, expected, bram, init);
    endtask

    initial begin
        // Модель SP вычисляет разрешение банка при изменении BLKSEL.
        a = 32'hE000;
        tick();
        reset = 0;
        // Перемежаем банки, чтобы ошибки выбора битов [15:13] не
        // скрылись за предыдущими считанными данными другого банка.
        for (int i = 0; i < 16384; i++) begin
            a = {16'd0, i[2:0], i[13:3], 2'b00};
            wd = 32'hA50C0000 | a;
            #1;
            if (init !== wd) $fatal(1, "i.mem addr=%h expected=%h got=%h", a, wd, init);
            wstrb = 4'hF;
            tick();
        end
        wstrb = 0;
        for (int i = 0; i < 16384; i++) begin
            a = {16'd0, i[2:0], i[13:3], 2'b00};
            check_word(a, 32'hA50C0000 | a);
        end
        re = 0;
        a = 0;
        tick();
        if (bram !== 32'hA50CFFFC) $fatal(1, "SP did not hold the last bank when stalled");
        re = 1;
        // Частичная запись в верхнюю половину не должна затронуть нижнюю.
        a = 32'h8000;
        wstrb = 4'b0101;
        wd = 32'h11223344;
        tick();
        wstrb = 0;
        check_word(32'h0000, 32'hA50C0000);
        check_word(32'h7FFC, 32'hA50C7FFC);
        check_word(32'h8000, 32'hA5228044);
        check_word(32'hFFFC, 32'hA50CFFFC);
        $display("PASS IMEM64: 16384 words, 8 banks, init, stall, byte enables");
        $finish;
    end
endmodule
