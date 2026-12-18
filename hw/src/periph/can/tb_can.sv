// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
// Mixed-language simulation: two protocol cores and wired dominant CAN line.
module tb_can;
    logic clk=0, rst=1;
    localparam int CLK_HZ = 60_000_000;
    localparam int BIT_CLOCKS = CLK_HZ / 500_000;
    localparam logic [16:0] BIT_TIMING = 17'h01809; // BRP 10, TSEG1 9, TSEG2 2, SJW 1
    always #(0.5s / CLK_HZ) clk=~clk;
    initial #10ms $fatal(1,"CAN test timeout");
    logic [3:0] wa=0, wb=0;
    logic [31:0] aa=0, ab=0, da=0, db=0, qa, qb;
    wire txa,txb,ia,ib;
    wire can_bus = txa & txb;
    askorv_can_top A(clk,rst,wa,aa,da,qa,can_bus,txa,ia);
    askorv_can_top B(clk,rst,wb,ab,db,qb,can_bus,txb,ib);

    task automatic wr(input bit nodeb,input int a,input logic [31:0] d);
        @(negedge clk);
        if (nodeb) begin wb=15;ab=32'(a);db=d;end
        else begin wa=15;aa=32'(a);da=d;end
        @(negedge clk); wa=0;wb=0;
    endtask
    task automatic chk(input bit nodeb,input int a,input logic [31:0] mask, expected);
        if(nodeb) ab=32'(a); else aa=32'(a);
        #2;
        if (((nodeb?qb:qa)&mask)!==expected)
            $fatal(1,"node %0d addr %h actual %h mask %h expected %h",nodeb,a,nodeb?qb:qa,mask,expected);
    endtask
    task automatic frame(input int slot,input logic [31:0] id,input logic [31:0] data);
        wr(0,'h20+16*slot,id);
        wr(0,'h24+16*slot,4);
        wr(0,'h28+16*slot,data);
        wr(0,'h24+16*slot,'h80);
    endtask
    initial begin
        repeat (8) @(negedge clk);
        rst=0;
        #2;
        if (txa!==1'b1 || txb!==1'b1) $fatal(1,"reset must be recessive");
        // B: standard 0x123 to FIFO1, extended 0x123 to FIFO0; discard others.
        wr(1,'h80,'h123);wr(1,'h84,'h5fffffff);wr(1,'h88,3);
        wr(1,'h90,'h40000123);wr(1,'h94,'h5fffffff);wr(1,'h98,1);
        wr(0,'h04,BIT_TIMING);wr(1,'h04,BIT_TIMING);
        wr(0,'h08,'h1c);wr(1,'h08,'h63);
        wr(0,0,1);wr(1,0,1);
        repeat(20*BIT_CLOCKS) @(negedge clk);
        fork
            begin
                frame(0,'h123,'h00112200);frame(1,'h40000123,'hfff00f00);
                frame(2,'h456,'haabbffff);
                chk(0,'h10,7,7);
            end
            begin
                // 0x123, DLC 4, bytes 00 22 11 00: CRC-15 0x6181, four stuff
                // bits. Sample all 80 bits from SOF through EOF at 500 kbit/s.
                localparam bit [79:0] EXPECTED =
                    80'b00010010_00110000_10000010_00001001_00010000_10001000_00100011_00001100_00010110_11111111;
                @(negedge txa);
                #1us;
                for (int i=79; i>=0; i--) begin
                    if (can_bus !== EXPECTED[i]) $fatal(1,"CAN wire bit %0d mismatch",79-i);
                    #2us;
                end
            end
            begin
                // RX is valid at EOF. TX is released one intermission bit later.
                realtime start_ns, rx_ns, tx_ns;
                @(negedge txa); start_ns=$realtime;
                @(posedge B.rx_valid); rx_ns=$realtime-start_ns;
                @(posedge A.tx_done); tx_ns=$realtime-start_ns;
                if (rx_ns < 159.9us || rx_ns > 160.1us || tx_ns < 161.9us || tx_ns > 162.1us)
                    $fatal(1,"CAN frame timing: RX %0t TX %0t",rx_ns,tx_ns);
                $display("PASS: 80 wire bits, SOF to RX %.3f us, SOF to TX done %.3f us",
                         rx_ns/1us,tx_ns/1us);
            end
        join
        repeat(450*BIT_CLOCKS) @(negedge clk);
        chk(0,'h10,7,0);chk(0,'h0c,'h1c,'h1c);
        if (!ia || !ib) $fatal(1,"both IRQs expected");
        chk(1,'h10,'h0f00,'h0500);
        chk(1,'h50,'hffffffff,'h40000123);
        chk(1,'h58,'hffffffff,'hfff00f00);
        chk(1,'h60,'hffffffff,'h123);
        chk(1,'h68,'hffffffff,'h00112200);
        wr(1,'h50,1);wr(1,'h60,1);wr(0,'h0c,'h1c);
        chk(1,'h10,'h0f00,0);
        if (ia || ib) $fatal(1,"IRQs must deassert after release/W1C");
        // Leave FIFO1 full and send a fourth frame. Retain the oldest and set overflow.
        frame(0,'h123,1);frame(1,'h123,2);frame(2,'h123,3);
        repeat (450*BIT_CLOCKS) @(negedge clk);
        frame(0,'h123,4);
        repeat (150*BIT_CLOCKS) @(negedge clk);
        chk(1,'h10,'h0c00,'h0c00);
        chk(1,'h0c,'h40,'h40);
        chk(1,'h68,'hffffffff,1);
        wr(1,'h60,1);chk(1,'h68,'hffffffff,2);
        wr(1,'h60,1);chk(1,'h68,'hffffffff,3);
        wr(1,'h60,1);wr(1,'h0c,'h40);
        if (ib) $fatal(1,"FIFO1 IRQ stuck");
        // Silence B; A must not complete an unacknowledged TX.
        wr(1,0,0);wr(1,0,3);
        wr(0,'h08,'h800);wr(0,'h0c,'h3ffc);
        frame(0,'h123,'h12345678);
        repeat(125*BIT_CLOCKS) @(negedge clk);
        chk(0,'h0c,'h804,'h800);
        chk(0,'h10,1,1);
        if (!ia) $fatal(1,"ACK error IRQ missing");
        // Start both normal controllers on the same slot. The higher CAN ID
        // loses arbitration, receives the lower ID, then retries automatically.
        wr(0,0,0); wr(1,0,0);
        wr(1,'h88,0); wr(1,'h98,0);
        wr(0,0,1); wr(1,0,1);
        repeat (20*BIT_CLOCKS) @(negedge clk);
        wr(0,'h20,'h300); wr(0,'h24,0);
        wr(1,'h20,'h080); wr(1,'h24,0);
        @(negedge clk); aa='h24; ab='h24; da='h80; db='h80; wa=15; wb=15;
        @(negedge clk); wa=0; wb=0;
        repeat (250*BIT_CLOCKS) @(negedge clk);
        chk(0,'h0c,'h1004,'h1004); chk(1,'h0c,'h1004,'h0004);
        chk(0,'h50,'hffffffff,'h080); chk(1,'h50,'hffffffff,'h300);

        // A's internal loopback receives its own TX with no external drive.
        wr(0,0,0); wr(1,0,0); wr(0,0,5);
        repeat (20*BIT_CLOCKS) @(negedge clk);
        frame(0,'h69a,'hcafebeef);
        repeat (180*BIT_CLOCKS) begin
            @(negedge clk);
            if (txa!==1'b1) $fatal(1,"loopback must not drive TX");
        end
        chk(0,'h0c,'h05,'h05);
        chk(0,'h50,'hffffffff,'h69a);
        chk(0,'h58,'hffffffff,'hcafebeef);
        $display("PASS: Two nodes, 60 MHz, 500 kbit/s, standard/extended ID, payload, three mailboxes, both FIFOs, overflow, listen-only no ACK, simultaneous arbitration/retry and internal loopback");
        $finish;
    end
endmodule
