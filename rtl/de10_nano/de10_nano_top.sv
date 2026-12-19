import rv32i_pkg::*;

// DE10-Nano top-level module, with reset on KEY[0] and status LEDs
module de10_nano_top (
    input  logic       FPGA_CLK1_50,
    input  logic [1:0] KEY,  // Active low
    output logic [7:0] LED
);
    logic clk;
    assign clk = FPGA_CLK1_50;

    // Synchronise and debounce KEY[0], holding reset until it has been released for a full count
    logic [1:0] key_sync;
    logic [3:0] reset_count;
    logic       reset;

    initial begin  // Power-up values, so that the core is also reset after configuration
        key_sync    = '0;
        reset_count = '0;
        reset       = 1'b1;
    end

    // Not always_ff, since the initial block also writes to these
    always @(posedge clk) begin
        key_sync <= {key_sync[0], KEY[0]};

        if (!key_sync[1])
            reset_count <= '0;
        else if (reset_count != '1)
            reset_count <= reset_count + 1'b1;

        reset <= (reset_count != '1);
    end

    word_t debug_instruction_addr;
    (* noprune *) word_t debug_instruction_addr_reg;  // Prevent the core from being optimised away

    always_ff @(posedge clk) begin
        debug_instruction_addr_reg <= debug_instruction_addr;
    end

    pipeline_top u_pipeline_top (
        .clk                   (clk),
        .reset                 (reset),
        .debug_instruction_addr(debug_instruction_addr)
    );

    // Heartbeat (~0.75 Hz)
    logic [25:0] heartbeat_count;

    always_ff @(posedge clk) begin
        if (reset)
            heartbeat_count <= '0;
        else
            heartbeat_count <= heartbeat_count + 1'b1;
    end

    assign LED[0]   = reset;
    assign LED[6:1] = '0;
    assign LED[7]   = heartbeat_count[25];
endmodule
