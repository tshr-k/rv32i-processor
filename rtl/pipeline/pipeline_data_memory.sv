import rv32i_pkg::*;

// Simple dual-port data memory with a synchronous read, so that it can be inferred as block RAM
// Reads are addressed from EX, and writes from MEM
module pipeline_data_memory #(
    parameter int unsigned DEPTH      = 256,
    parameter              IMAGE_PATH = DEFAULT_DATA_MEM_IMAGE_PATH
) (
    input  logic       clk,

    input  word_addr_t read_word_addr,
    output word_t      read_data,  // Word at read_word_addr from the previous cycle

    input  word_addr_t write_word_addr,
    input  logic       write_en,
    input  word_t      write_data,
    input  logic [3:0] write_strobe  // One bit per byte of write_data
);
    logic [3:0][7:0] data [DEPTH-1:0];  // Byte-addressable words, to infer byte enables

    initial begin
        assert (DEPTH >= 2 && (DEPTH & (DEPTH - 1)) == 0)
            else $fatal(1, "DEPTH must be a power of 2 and at least 2.");

        $readmemh(IMAGE_PATH, data);
    end

    localparam int unsigned WORD_ADDR_WIDTH = $clog2(DEPTH);

    // Upper address bits are ignored, so out-of-range addresses wrap around
    logic [WORD_ADDR_WIDTH-1:0] read_index;
    logic [WORD_ADDR_WIDTH-1:0] write_index;

    assign read_index  = read_word_addr[(WORD_ADDR_WIDTH+2) - 1 : 2];
    assign write_index = write_word_addr[(WORD_ADDR_WIDTH+2) - 1 : 2];

    // Reading the word being written returns the old data
    // Not always_ff, since the initial block's $readmemh also writes to data
    word_t read_data_raw;

    always @(posedge clk) begin
        for (int b = 0; b < 4; b++)
            if (write_en && write_strobe[b])
                data[write_index][b] <= write_data[8*b +: 8];

        read_data_raw <= word_t'(data[read_index]);
    end

    // Store-to-load bypass, for a load in EX reading the word written by the store in MEM
    // The address comparison is registered to keep it off the MEM path
    logic       bypass_en;
    logic [3:0] bypass_strobe;
    word_t      bypass_data;

    always_ff @(posedge clk) begin
        bypass_en     <= write_en && (write_index == read_index);
        bypass_strobe <= write_strobe;
        bypass_data   <= write_data;
    end

    always_comb begin
        for (int b = 0; b < 4; b++)
            read_data[8*b +: 8] = (bypass_en && bypass_strobe[b]) ? bypass_data[8*b +: 8]
                                                                  : read_data_raw[8*b +: 8];
    end
endmodule
