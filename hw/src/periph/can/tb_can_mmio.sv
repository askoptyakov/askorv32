// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
// Stress the RX datapath independently of serial frame spacing. Both read
// modes receive the same CPU writes and identical single-cycle PHY inputs.
module tb_can_mmio;
    logic clk=0, rst=1;
    always #(0.5s / 60_000_000) clk=~clk;
    logic [3:0] we=0;
    logic [31:0] addr=0, wdata=0, id=0;
    logic [3:0] dlc=0;
    logic [63:0] payload=0;
    logic valid=0, tx_done=0;
    wire [31:0] rd [0:1];
    wire [1:0] irq;
    wire [31:0] tx_id [0:1];
    wire [1:0] tx_valid;

    for (genvar n=0; n<2; n++) begin : cfg
        askorv_can_mmio #(.MEMORY_TYPE(n!=0)) dut(
            .clk(clk), .rst(rst), .Write(we), .Addr(addr), .WData(wdata),
            .RData(rd[n]), .irq(irq[n]), .en(), .mode(), .timing(),
            .tx_id(tx_id[n]), .tx_dlc(), .tx_data(), .tx_valid(tx_valid[n]), .tx_done(tx_done),
            .rx_id(id), .rx_dlc(dlc), .rx_data(payload), .rx_valid(valid),
            .events(7'b0), .error_status(19'b0));
    end

    // All tasks start and finish on a falling edge. Consecutive calls to
    // inject() deliver a new frame at every rising edge, without idle cycles.
    task automatic wr(input int a, input logic [31:0] v);
        addr=a; wdata=v; we=15;
        @(negedge clk); we=0;
    endtask
    task automatic check(input int a, input logic [31:0] expected);
        addr=a;
        #1;
        if (rd[0] !== expected) $fatal(1,"combinational [%h]: %h != %h",a,rd[0],expected);
        @(negedge clk);
        if (rd[1] !== expected) $fatal(1,"registered [%h]: %h != %h",a,rd[1],expected);
    endtask
    task automatic bank(input int i, input logic [31:0] key, input bit fifo,
                        input logic [31:0] mask=32'hdfff_ffff);
        int base;
        base='h80+16*i;
        wr(base,key); wr(base+4,mask); wr(base+8,{30'b0,fifo,1'b1});
        check(base,key); check(base+4,mask); check(base+8,{30'b0,fifo,1'b1});
        check(base+12,0);
    endtask
    task automatic inject(input logic [31:0] key, input int tag,
                          input int cpu_addr=-1, input int value=1);
        id=key; dlc=tag%9; payload={~tag,tag}; valid=1;
        addr=cpu_addr; wdata=value; we=cpu_addr<0 ? 0 : 15;
        @(negedge clk); valid=0; we=0;
    endtask
    task automatic head(input int base, input logic [31:0] key, input int tag);
        check(base,key); check(base+4,tag%9);
        check(base+8,tag); check(base+12,~tag);
    endtask
    task automatic levels(input int counts, input int flags);
        check('h10,counts); check('h0c,flags);
        if (irq !== {2{flags!=0}}) $fatal(1,"IRQ %b for flags %h",irq,flags);
    endtask
    task automatic mailbox(input int slot, input logic [31:0] key);
        int base;
        base='h20+16*slot;
        wr(base,key); wr(base+4,8); wr(base+8,~key); wr(base+12,slot);
        wr(base+4,'h80); wr(base,0); // Pending mailboxes must ignore writes.
        check(base,key); check(base+4,'h88); check(base+8,~key); check(base+12,slot);
    endtask
    task automatic complete_tx(input logic [31:0] key);
        if (tx_valid!==3 || tx_id[0]!==key || tx_id[1]!==key)
            $fatal(1,"TX priority: wanted %h, got %h/%h",key,tx_id[0],tx_id[1]);
        tx_done=1; @(negedge clk); tx_done=0;
    endtask

    localparam int F0='h50, F1='h60;
    initial begin
        repeat(4) @(negedge clk);
        rst=0;
        // The last bank overlaps several earlier banks. Priority must hold
        // for data, extended and remote IDs, with a different default route.
        bank(0,'h123,1);
        bank(1,'h40000123,0);
        bank(2,'h80000123,0);
        bank(3,'h51234567,1);
        bank(4,'h124,0);
        bank(5,'h125,1);
        bank(6,'h126,0);
        bank(7,'h120,1,'h5ffffff0);
        wr('h08,'h63); wr(0,1);
        // Enabled filters are immutable. Rejected frames must stay invisible.
        wr('hf8,0); check('hf8,3);
        inject('h321,91); levels(0,0);
        for (int a=F0; a<F1+16; a+=4) check(a,0);
        inject('h123,1); inject('h40000123,2);
        inject('h51234567,3); inject('h80000123,4);
        inject('h125,5); inject('h124,6);
        levels('hf00,3);

        // Both tails alias live heads. Rejection, a frame for the other
        // queue, and overflow must never overwrite either unconsumed entry.
        inject('h4000012f,92);
        levels('hf00,3);
        inject('h124,93,'h0c,'h20); // simultaneous overrun and W1C
        levels('hf00,'h23);
        inject('h125,94);
        levels('hf00,'h63);
        head(F0,'h40000123,2); head(F1,'h123,1);
        wr('h0c,'h60); levels('hf00,3);

        // Full pop + push reuses the released slot in the same cycle.
        inject('h126,7,F0); inject('h12f,8,F1);
        levels('hf00,3);
        head(F0,'h80000123,4); head(F1,'h51234567,3);
        // Pop F0 during a rejected frame, then during a frame for full F1.
        inject('h777,95,F0); levels('he00,3);
        head(F0,'h124,6); head(F1,'h51234567,3);
        inject('h123,96,F0); levels('hd00,'h43);
        head(F0,'h126,7); head(F1,'h51234567,3);
        wr('h0c,'h40);
        // With space now available, pop one queue and push the other.
        inject('h124,9,F1); levels('ha00,3);
        head(F0,'h126,7); head(F1,'h125,5);
        wr(F0,1); wr(F1,1);
        head(F0,'h124,9); head(F1,'h12f,8);
        wr(F0,1); wr(F1,1); levels(0,0);
        for (int a=F0; a<F1+16; a+=4) check(a,0);

        // Disable coincident with rx_valid must flush both queues. With
        // all filters off, an arbitrary extended ID must default to FIFO0.
        inject('h123,10); inject('h124,11); inject('h125,12,0,0);
        levels(0,0);
        for (int i=0; i<8; i++) wr('h88+16*i,0);
        wr(0,1); levels(0,0);
        inject('h5fffffff,13); levels('h100,1);
        head(F0,'h5fffffff,13); wr(F0,1); levels(0,0);

        // Make ID bit i the sole match condition for bank i. Sweep every
        // overlap pattern, alternating the destination of consecutive banks.
        wr(0,0);
        for (int i=0; i<8; i++) bank(i,1<<i,i[0],1<<i);
        wr(0,1);
        inject(0,14); levels(0,0);
        for (int hits=1; hits<256; hits++) begin
            int first;
            first=0;
            while (!hits[first]) ++first;
            inject(hits,hits);
            levels(first[0] ? 'h400 : 'h100, first[0] ? 2 : 1);
            head(first[0] ? F1 : F0,hits,hits);
            wr(first[0] ? F1 : F0,1);
        end
        levels(0,0);
        // Mailbox 0 is already active. With equal 11-bit prefixes a standard
        // remote frame (slot 2) must win over the extended data frame (slot 1).
        wr('h08,'h1c);
        mailbox(0,'h765); mailbox(1,'h448c0001); mailbox(2,'h80000123);
        levels(7,0);
        complete_tx('h765); levels(6,4);
        complete_tx('h80000123); levels(2,'h14);
        complete_tx('h448c0001); levels(0,'h1c);
        wr('h0c,'h1c); levels(0,0);
        $display("PASS: CAN MMIO, 256 filter combinations, IDE/RTR, both read modes, FIFO collisions, TX priority, overflow, IRQ and disable");
        $finish;
    end
endmodule
