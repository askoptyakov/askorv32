// Регистровый интерфейс СИФУ и подключение к шине CPU.
module sifu_top
  #(parameter bit MEMORY_TYPE = 0,    //1 — данные чтения через регистр
    parameter bit MATLAB_EN   = 0,    //0 — штатный генератор, 1 — MATLAB
    parameter bit GRID_SIM_EN = 1)    //1 — сборка с имитатором сети
   (input  logic        clk, rst,
    // Интерфейс обмена
    input  logic [ 3:0] Write,
    input  logic [31:0] Addr, WData,
    output logic [31:0] RData,
    // Входы синхронизации с активным нулём.
    input  logic        sync_ab, sync_ba, sync_bc, sync_cb, sync_ca, sync_ac,
    // Импульсы управления тиристорами VS1–VS6, активная 1
    output logic        vs1, vs2, vs3, vs4, vs5, vs6
);
    // #1 Подключение регистров управления
    // Карта регистров
    // Только чтение
    //<<0x00 STATUS          — Статус работы выпрямителя
    //     [0] (grid_on)     — Наличие сети на выбранном источнике (1 - Есть, 0 - Нет)
    //     [1]              — Зарезервировано под FAULT, читается как 0
    //     [2] (grid_sim_present) — Наличие имитатора (1 - Есть, 0 - Нет)
    //     [8:3] (nsb_sync)  — Уровни NSB, активный 0 (AB, BA, BC, CB, CA, AC от младшего бита)
    //<<0x04 PERIOD          — Период выбранного источника в тактах clk_saw (0 - Нет результата)
    // Чтение и запись
    //<>0x08 CONTROL         — Управление выпрямителем
    //     [0] (work_en)     — Разрешение на включение (1 - Включено, 0 - Выключено)
    //     [1] (sinc_source) — Источник синхронизации (1 - Имитатор сети, 0 - Реальная сеть)
    //     При GRID_SIM_EN = 0 используется NSB при любом значении CONTROL[1].
    //<>0x0C SAW_DIVIDER     — длина полупериода такта пилы в тактах clk минус 1
    //<>0x10 ALPHA           — угол управления до RC-компенсации
    //<>0x14 PULSE_LENGTH    — длительность импульса
    //<>0x18 RC_COMPENSATION — поправка к углу для компенсации RC-цепи
    // Каждый регистр занимает младшие 16 бит слова. Старшие биты читаются как 0.

    localparam int N = 7;
    logic [N-1:0][3:0] we;
    logic [31:0] wdata;

    wire  [15:0] status, period;
    logic [15:0] control, saw_divider, alpha, pulse_length, rc_compensation;

    // Регистровый интерфейс по шаблону periph_regs. Строб чтения не используется.
    periph_regs #(.N(N), .MEMORY_TYPE(MEMORY_TYPE)) regs
        (.clk(clk), .Write(Write), .Read(1'b0), .Addr(Addr), .WData(WData), .RData(RData),
         .we(we), .re(), .wdata(wdata),
         .rdata({{16'd0, rc_compensation},   //0x18 RC_COMPENSATION
                 {16'd0, pulse_length},      //0x14 PULSE_LENGTH
                 {16'd0, alpha},             //0x10 ALPHA
                 {16'd0, saw_divider},       //0x0C SAW_DIVIDER
                 {16'd0, control},           //0x08 CONTROL
                 {16'd0, period},            //0x04 PERIOD (только чтение)
                 {16'd0, status}}));         //0x00 STATUS (только чтение)

    // Регистры настройки поддерживают запись по байтам и сбрасываются в 0.
    periph_reg #(.W(16)) r_control         (.clk(clk), .rst(rst), .we(we[2]), .wdata(wdata), .q(control));
    periph_reg #(.W(16)) r_saw_divider     (.clk(clk), .rst(rst), .we(we[3]), .wdata(wdata), .q(saw_divider));
    periph_reg #(.W(16)) r_alpha           (.clk(clk), .rst(rst), .we(we[4]), .wdata(wdata), .q(alpha));
    periph_reg #(.W(16)) r_pulse_length    (.clk(clk), .rst(rst), .we(we[5]), .wdata(wdata), .q(pulse_length));
    periph_reg #(.W(16)) r_rc_compensation (.clk(clk), .rst(rst), .we(we[6]), .wdata(wdata), .q(rc_compensation));

    // Биты регистра CONTROL
    wire work_en     = control[0];  // Разрешение на включение (1 - Включено, 0 - Выключено)
    wire sinc_source = control[1];  // Источник синхронизации (1 - Имитатор сети, 0 - Реальная сеть)

    // Биты регистра STATUS
    wire grid_on;
    wire grid_sim_present = GRID_SIM_EN;
    logic [5:0] nsb_sync;
    assign status[0]    = grid_on;          // Наличие сети на выбранном источнике
    assign status[1]    = 1'b0;             // Зарезервировано под FAULT
    assign status[2]    = grid_sim_present; // Наличие имитатора в сборке
    assign status[8:3]  = nsb_sync;         // Физические входы NSB, активный 0
    assign status[15:9] = '0;               // Остальные биты читаются как 0

    // #2 Источник тактирования модуля СИФУ
    wire clk_saw;
    my_divider #(.WIDTH(16)) saw_clock (.clock(clk), .rst(rst), .divisor(saw_divider), .out(clk_saw));

    // Параметры фиксируются на спаде clk между записью и фронтом clk_saw.
    logic [15:0] alpha_saw, pulse_length_saw, rc_compensation_saw;
    always_ff @(negedge clk)
        {alpha_saw, pulse_length_saw, rc_compensation_saw} <= {alpha, pulse_length, rc_compensation};

    // #3 Подключение имитатора сети
    wire [5:0] nsb_inputs = {sync_ac, sync_ca, sync_cb, sync_bc, sync_ba, sync_ab};
    wire [5:0] selected_sync;
    if (GRID_SIM_EN) begin : g_grid_sim
        wire [5:0] sim_sync;
        grid_sim simulator (.clk_saw(clk_saw), .rst(rst), .sync_n(sim_sync));
        assign selected_sync = sinc_source ? sim_sync : nsb_inputs;
    end else begin : g_nsb_only
        assign selected_sync = nsb_inputs;
    end

    // #4 Модуль управления выпрямителем
    // Порядок selected_sync соответствует NSB. Порты sifu названы по напряжениям модели.
    // Пары NSB AB/BA, BC/CB и CA/AC соответствуют входам СИФУ CA/AC, AB/BA и BC/CB.
    sifu #(.MATLAB_EN(MATLAB_EN)) core (
        .clk_saw(clk_saw), .rst(rst),
        .sync_ab(selected_sync[2]), .sync_ba(selected_sync[3]), .sync_bc(selected_sync[4]),
        .sync_cb(selected_sync[5]), .sync_ca(selected_sync[0]), .sync_ac(selected_sync[1]),
        .alpha(alpha_saw),
        .pulse_length(pulse_length_saw), .rc_compensation(rc_compensation_saw),
        .work_en(work_en),
        .grid_on(grid_on), .period(period),
        .vs1(vs1), .vs2(vs2), .vs3(vs3), .vs4(vs4), .vs5(vs5), .vs6(vs6)
    );

    // #5 Чтение физических входов NSB
    // Два триггера на clk_saw для асинхронных входов платы.
    logic [5:0] nsb_sample;
    always_ff @(posedge clk_saw or posedge rst)
        if (rst) begin
            nsb_sample <= '1;
            nsb_sync   <= '1;
        end else begin
            nsb_sample <= nsb_inputs;
            nsb_sync   <= nsb_sample;
        end
endmodule

// Общая подготовка параметров и выбор генератора импульсов.
module sifu
  #(parameter bit MATLAB_EN = 0)
   (input  logic        clk_saw, rst,
    input  logic        sync_ab, sync_ba, sync_bc, sync_cb, sync_ca, sync_ac,
    input  logic [15:0] alpha, pulse_length, rc_compensation,
    input  logic        work_en,
    output logic        grid_on,
    output logic [15:0] period,
    output logic        vs1, vs2, vs3, vs4, vs5, vs6
);
    // #1 Предварительная подготовка
    logic [11:0] pulse_start, pulse_end;
    logic        pulse_config_valid;

    // Границы сравниваются с 12-битным счётчиком. Бит 12 нужен для проверки переноса.
    wire [12:0] start_sum = {1'b0, alpha[11:0]} + {1'b0, rc_compensation[11:0]};
    wire [12:0] end_sum   = {1'b0, start_sum[11:0]} + {1'b0, pulse_length[11:0]};
    // При допустимом alpha его старшие биты равны нулю.
    wire start_overflow = |{rc_compensation[15:12], start_sum[12]};
    wire end_overflow   = |{pulse_length[15:12], end_sum[12]};

    always_ff @(posedge clk_saw or posedge rst)
        if (rst) begin
            pulse_start    <= '0;
            pulse_end      <= '0;
            pulse_config_valid <= 1'b0;
        end else begin
            pulse_start    <= start_sum[11:0];
            pulse_end      <= end_overflow ? 12'hFFF : end_sum[11:0];
            // Недостижимое начало блокирует импульсы. Для нулевого угла нужна длительность.
            pulse_config_valid <= (alpha < 16'd2670) && !start_overflow &&
                                 ((alpha != 16'd0) || (pulse_length != 16'd0));
        end

    // #2 Разрешение импульсов. Проверка угла записана на том же такте, что и границы.
    wire enable = !rst && work_en && pulse_config_valid;

    // #3 Выбор генератора при синтезе. Обе реализации получают одни и те же сигналы.
    if (MATLAB_EN) begin : g_matlab
        sifu_matlab generator (
            .clk_saw(clk_saw), .rst(rst), .enable(enable),
            .sync_ab(sync_ab), .sync_ba(sync_ba), .sync_bc(sync_bc),
            .sync_cb(sync_cb), .sync_ca(sync_ca), .sync_ac(sync_ac),
            .pulse_start(pulse_start), .pulse_end(pulse_end),
            .VS1(vs1), .VS2(vs2), .VS3(vs3), .VS4(vs4), .VS5(vs5), .VS6(vs6)
        );
    end else begin : g_standard
        sifu_standard generator (
            .clk_saw(clk_saw), .rst(rst), .enable(enable),
            .sync_ab(sync_ab), .sync_ba(sync_ba), .sync_bc(sync_bc),
            .sync_cb(sync_cb), .sync_ca(sync_ca), .sync_ac(sync_ac),
            .pulse_start(pulse_start), .pulse_end(pulse_end),
            .VS1(vs1), .VS2(vs2), .VS3(vs3), .VS4(vs4), .VS5(vs5), .VS6(vs6)
        );
    end

    // #4 Формирование статуса работы выпрямителя
    // Активный ноль хотя бы на одном входе синхронизации означает наличие сети.
    assign grid_on = !rst && !(&{sync_ac, sync_ca, sync_cb, sync_bc, sync_ba, sync_ab});

    // #5 Измерение периода сети
    // Вход sync_ca соответствует NSB_AB при выбранной плате NSB.
    logic        sync_ca_sample, sync_ca_sync, sync_ca_prev;
    logic [15:0] period_count;
    wire sync_ca_rise = sync_ca_sync && !sync_ca_prev;

    // Первый фронт запускает отсчёт. Второй сохраняет полный период, включая последний такт.
    // Ноль в счётчике означает ожидание первого фронта после сброса или тайм-аута.
    always_ff @(posedge clk_saw or posedge rst)
        if (rst) begin
            sync_ca_sample <= 1'b1;
            sync_ca_sync   <= 1'b1;
            sync_ca_prev   <= 1'b1;
            period_count   <= '0;
            period         <= '0;
        end else begin
            sync_ca_sample <= sync_ca;
            sync_ca_sync   <= sync_ca_sample;
            sync_ca_prev   <= sync_ca_sync;
            if (sync_ca_rise) begin
                period       <= period_count;
                period_count <= 16'd1;
            end else if (&period_count) begin
                period       <= '0;
                period_count <= '0;
            end else if (period_count != 16'd0) begin
                period_count <= period_count + 1'b1;
            end
        end
endmodule

// Модуль имитатора сети
module grid_sim
   (input  logic       clk_saw, rst,
    output logic [5:0] sync_n  // {AC, CA, CB, BC, BA, AB}, активный 0
);
    // #1 Таймер переходов
    localparam int SECTOR_TICKS = 1324;
    localparam int DEAD_TICKS   = 44;
    localparam int ACTIVE_TICKS = SECTOR_TICKS - 2 * DEAD_TICKS;
    localparam int TIMER_WIDTH  = $clog2(ACTIVE_TICKS);

    logic [TIMER_WIDTH-1:0] remaining;
    logic dead_zone;

    // #2 Автомат переключения полуволн
    // Порядок включения AB, AC, BC, BA, CA, CB соответствует разрядам от младшего к старшему.
    logic [5:0] active;
    wire [5:0] shifted_active = {active[4:0], active[5]};

    always_ff @(posedge clk_saw or posedge rst)
        if (rst) begin
            // Нулевая фаза лежит посередине мёртвой зоны AB.
            remaining <= TIMER_WIDTH'(DEAD_TICKS - 1);
            dead_zone <= 1'b1;
            active    <= 6'b110000; // В начале периода активны CA и CB.
        end else if (remaining == '0) begin
            dead_zone <= !dead_zone;
            remaining <= dead_zone ? TIMER_WIDTH'(ACTIVE_TICKS - 1)
                                   : TIMER_WIDTH'(2 * DEAD_TICKS - 1);
            // После мёртвой зоны добавляется новая полуволна. До следующей зоны завершается старая.
            active <= dead_zone ? (active | shifted_active) : (active & shifted_active);
        end else begin
            remaining <= remaining - 1'b1;
        end

    // #3 Выходы в порядке входов NSB
    assign sync_n = rst ? '1 : ~{active[1], active[4], active[5], active[2], active[3], active[0]};
endmodule
