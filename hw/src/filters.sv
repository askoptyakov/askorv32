// Двухбитный фильтр с гистерезисом. После сброса вход считается неактивным (1).
module filter_2bit
   (input  logic in, clock, rst,
    output logic out
);
    logic [1:0] cnt;

    // Счётчик насыщается на 0 и 3. Выход меняется при достижении границы.
    always_ff @(posedge clock or posedge rst)
        if (rst) begin
            cnt <= 2'd3;
            out <= 1'b1;
        end else if (in && cnt != 2'd3) begin
            cnt <= cnt + 1'b1;
            if (cnt == 2'd2) out <= 1'b1;
        end else if (!in && cnt != 2'd0) begin
            cnt <= cnt - 1'b1;
            if (cnt == 2'd1) out <= 1'b0;
        end
endmodule
