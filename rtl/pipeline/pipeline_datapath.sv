import rv32i_pkg::*;
import alu_pkg::*;
import controller_pkg::*;
import lsu_pkg::*;

module pipeline_datapath (
    input  logic               clk,
    input  logic               reset,

    output word_t              instruction_addr_IF,
    input  word_t              instruction_IF,

    // Instruction being decoded, to the controller
    output word_t              instruction_ID,

    // Control signals decoded from instruction_ID by the controller
    input  logic               rf_write_en_ID,
    input  rf_write_data_sel_t rf_write_data_sel_ID,
    input  alu_op_t            alu_op_ID,
    input  alu_a_sel_t         alu_a_sel_ID,
    input  alu_b_sel_t         alu_b_sel_ID,
    input  memory_op_t         memory_op_ID,
    input  instruction_fmt_t   instruction_fmt_ID,
    input  branch_condition_t  branch_condition_ID,
    input  pc_next_sel_t       pc_next_sel_ID,
    input  exception_t         controller_exception_ID,

    // Stall, flush and forwarding control signals for handling hazards
    input  logic               stall_IF,
    input  logic               stall_ID,

    input  logic               flush_ID,
    input  logic               flush_EX,
    input  logic               flush_MEM,
    input  logic               flush_WB,

    input  rs1_forward_sel_t   rs1_forward_sel_ID,
    input  rs2_forward_sel_t   rs2_forward_sel_ID,

    // For data hazard and load-use hazard detection
    output register_addr_t     rf_read_addr_1_ID,
    output register_addr_t     rf_read_addr_2_ID,
    output register_addr_t     rf_write_addr_EX,
    output logic               rf_write_en_EX,
    output register_addr_t     rf_write_addr_MEM,
    output logic               rf_write_en_MEM,
    output logic               is_load_EX,

    // For control hazard detection
    output logic               pc_redirect_en_EX,  // Asserted on a jump or taken-branch instruction

    // LSU <-> data memory
    output word_addr_t         memory_read_word_addr_EX,  // Sent from EX, as the read is synchronous
    input  word_t              memory_read_data_raw_MEM,
    output word_addr_t         memory_write_word_addr_MEM,
    output logic               memory_write_en_MEM,
    output word_t              memory_write_data_MEM,
    output logic [3:0]         memory_write_strobe_MEM,

    // For passing control to the exception handler
    input  logic               pc_next_override_en_IF,
    input  word_t              pc_next_override_IF,

    // Exceptions corresponding to the instruction in the MEM stage, from where all exceptions are taken
    output exception_t         controller_exception_MEM,  // controller_exception_ID pipelined down to MEM
    output exception_t         datapath_exception_MEM,
    output word_t              instruction_addr_MEM,  // Trap PC

    // To tell the exception unit to return from the exception handler by overriding the PC
    input  logic               mret_en_ID,
    output logic               mret_en_EX  // We must wait until the previous instruction's exceptions and branch decisions have been taken in MEM
);
    // =========================================================================
    // IF: Instruction fetch
    // =========================================================================

    // Forward declaration
    word_t pc_redirect_target_EX;

    // Program counter register
    word_t pc_IF;
    word_t pc_next_IF;
    word_t pc_plus_4_IF;

    assign instruction_addr_IF = pc_IF;
    assign pc_next_IF          = pc_redirect_en_EX ? pc_redirect_target_EX : pc_plus_4_IF;
    assign pc_plus_4_IF        = pc_IF + 4;

    always_ff @(posedge clk) begin
        if (reset)  // Global reset has top priority
            pc_IF <= INSTR_ADDR_RESET;
        else if (pc_next_override_en_IF)  // Exceptions and MRET have priority over a jump/taken-branch or a load-use stall
            pc_IF <= pc_next_override_IF;
        else if (!stall_IF)
            pc_IF <= pc_next_IF;
    end


    // =========================================================================
    // ID: Instruction decode
    // =========================================================================

    // IF->ID pipeline register
    word_t    pc_plus_4_ID;  // For eventually writing PC+4 to the register file in WB
    word_t    instruction_addr_ID;  // For computing the branch/jump target address in EX

    always_ff @(posedge clk) begin
        if (reset || flush_ID) begin
            instruction_ID <= INSTR_NOP;  // Decoded by the controller as a NOP
        end else if (!stall_ID) begin
            instruction_ID      <= instruction_IF;
            pc_plus_4_ID        <= pc_plus_4_IF;
            instruction_addr_ID <= instruction_addr_IF;
        end
    end

    // Control signals for the instruction being decoded
    control_t control_ID;

    assign control_ID = '{
        rf_write_en          : rf_write_en_ID,
        rf_write_data_sel    : rf_write_data_sel_ID,
        alu_op               : alu_op_ID,
        alu_a_sel            : alu_a_sel_ID,
        alu_b_sel            : alu_b_sel_ID,
        memory_op            : memory_op_ID,
        instruction_fmt      : instruction_fmt_ID,
        branch_condition     : branch_condition_ID,
        pc_next_sel          : pc_next_sel_ID,
        controller_exception : controller_exception_ID,
        mret_en              : mret_en_ID
    };

    // Forward declarations
    word_t          rf_write_data_WB;
    register_addr_t rf_write_addr_WB;
    logic           rf_write_en_WB;

    // Register file
    word_t          rf_read_data_1_ID;
    word_t          rf_read_data_2_ID;

    register_addr_t rf_write_addr_ID;  // For eventually writing to the register file in WB

    assign rf_read_addr_1_ID = instruction_ID[19:15];
    assign rf_read_addr_2_ID = instruction_ID[24:20];

    assign rf_write_addr_ID  = instruction_ID[11:7];

    register_file #(
        .WRITE_THROUGH(1'b1)  // WB writes and ID reads in the same cycle
    ) u_register_file (
        .clk        (clk),
        .read_addr_1(rf_read_addr_1_ID),
        .read_addr_2(rf_read_addr_2_ID),
        .read_data_1(rf_read_data_1_ID),
        .read_data_2(rf_read_data_2_ID),
        .write_addr (rf_write_addr_WB),
        .write_en   (rf_write_en_WB),
        .write_data (rf_write_data_WB)
    );

    // Immediate decoder
    word_t immediate_ID;

    immediate_decoder u_immediate_decoder (
        .instruction    (instruction_ID),
        .instruction_fmt(control_ID.instruction_fmt),
        .immediate      (immediate_ID)
    );


    // =========================================================================
    // EX: Execute
    // =========================================================================

    // ID->EX pipeline register
    control_t       control_EX;
    word_t          rf_read_data_1_EX;
    word_t          rf_read_data_2_EX;
    word_t          instruction_addr_EX;
    word_t          immediate_EX;

    word_t          pc_plus_4_EX;  // For eventually writing to the register file in WB

    // Forwarding selects decided by the hazard unit while this instruction was in ID
    rs1_forward_sel_t rs1_forward_sel_EX;
    rs2_forward_sel_t rs2_forward_sel_EX;

    always_ff @(posedge clk) begin
        if (reset || flush_EX) begin
            control_EX          <= CONTROL_NOP;
            rs1_forward_sel_EX  <= RS1_FWD_NONE;
            rs2_forward_sel_EX  <= RS2_FWD_NONE;
        end else begin
            control_EX          <= control_ID;
            rf_read_data_1_EX   <= rf_read_data_1_ID;
            rf_read_data_2_EX   <= rf_read_data_2_ID;
            instruction_addr_EX <= instruction_addr_ID;
            immediate_EX        <= immediate_ID;
            pc_plus_4_EX        <= pc_plus_4_ID;
            rf_write_addr_EX    <= rf_write_addr_ID;
            rs1_forward_sel_EX  <= rs1_forward_sel_ID;
            rs2_forward_sel_EX  <= rs2_forward_sel_ID;
        end
    end

    // Allow forwarding of the register file write data from WB or MEM to EX
    word_t rf_read_data_1_EX_eff;
    word_t rf_read_data_2_EX_eff;
    word_t forward_data_MEM;  // Data forwarded from MEM to EX

    always_comb begin
        rf_read_data_1_EX_eff = 'x;
        rf_read_data_2_EX_eff = 'x;

        unique case (rs1_forward_sel_EX)
            RS1_FWD_NONE: rf_read_data_1_EX_eff = rf_read_data_1_EX;
            RS1_FWD_MEM:  rf_read_data_1_EX_eff = forward_data_MEM;
            RS1_FWD_WB:   rf_read_data_1_EX_eff = rf_write_data_WB;
        endcase

        unique case (rs2_forward_sel_EX)
            RS2_FWD_NONE: rf_read_data_2_EX_eff = rf_read_data_2_EX;
            RS2_FWD_MEM:  rf_read_data_2_EX_eff = forward_data_MEM;
            RS2_FWD_WB:   rf_read_data_2_EX_eff = rf_write_data_WB;
        endcase
    end

    // ALU
    word_t alu_a_EX;
    word_t alu_b_EX;
    word_t alu_result_EX;

    always_comb begin
        alu_a_EX = 'x;
        alu_b_EX = 'x;

        unique case (control_EX.alu_a_sel)
            ALU_A_RS1: alu_a_EX = rf_read_data_1_EX_eff;
            ALU_A_PC:  alu_a_EX = instruction_addr_EX;
        endcase

        unique case (control_EX.alu_b_sel)
            ALU_B_RS2: alu_b_EX = rf_read_data_2_EX_eff;
            ALU_B_IMM: alu_b_EX = immediate_EX;
            ALU_B_4:   alu_b_EX = 4;
        endcase
    end

    alu u_alu (
        .a     (alu_a_EX),
        .b     (alu_b_EX),
        .op    (control_EX.alu_op),
        .result(alu_result_EX)
    );

    // Comparator
    logic comparator_eq_EX;
    logic comparator_lt_EX;
    logic comparator_ltu_EX;

    comparator u_comparator (
        .a  (rf_read_data_1_EX_eff),
        .b  (rf_read_data_2_EX_eff),
        .eq (comparator_eq_EX),
        .lt (comparator_lt_EX),
        .ltu(comparator_ltu_EX)
    );

    // Branch resolution
    logic take_branch_EX;

    always_comb begin
        take_branch_EX = 'x;

        unique case (control_EX.branch_condition)
            BRANCH_IF_EQ:  take_branch_EX = comparator_eq_EX;
            BRANCH_IF_NE:  take_branch_EX = !comparator_eq_EX;
            BRANCH_IF_LT:  take_branch_EX = comparator_lt_EX;
            BRANCH_IF_LTU: take_branch_EX = comparator_ltu_EX;
            BRANCH_IF_GE:  take_branch_EX = !comparator_lt_EX;
            BRANCH_IF_GEU: take_branch_EX = !comparator_ltu_EX;
        endcase
    end

    // Control flow redirection
    always_comb begin
        pc_redirect_en_EX     = 1'b0;
        pc_redirect_target_EX = alu_result_EX;

        unique case (control_EX.pc_next_sel)
            PC_NEXT_PLUS_4:
                pc_redirect_en_EX = 1'b0;
            PC_NEXT_BRANCH:
                pc_redirect_en_EX = take_branch_EX;
            PC_NEXT_JUMP: begin
                pc_redirect_en_EX        = 1'b1;
                pc_redirect_target_EX[0] = 1'b0;  // Jump offset is forced to be a multiple of 2 bytes
            end
        endcase
    end

    // For detecting data hazards and load-use hazards
    assign rf_write_en_EX = control_EX.rf_write_en;

    assign is_load_EX = (control_EX.rf_write_data_sel == RF_WRITE_MEM_RES)
                     && control_EX.rf_write_en;

    // Data memory read address, so the read data is ready in MEM
    // Reads have no side effects, so this needn't be a load, and may be flushed
    assign memory_read_word_addr_EX = alu_result_EX[31:2];

    // Can only be thrown on a jump or taken branch
    logic instr_addr_misaligned_EX;

    assign instr_addr_misaligned_EX = pc_redirect_en_EX && |pc_redirect_target_EX[1:0];

    // Tell the exception unit to return from the exception handler by overriding the PC
    assign mret_en_EX = control_EX.mret_en;


    // =========================================================================
    // MEM: Memory access
    // =========================================================================

    // EX->MEM pipeline register
    control_t       control_MEM;
    word_t          rf_read_data_2_MEM;
    word_t          alu_result_MEM;
    word_t          immediate_MEM;
    logic           instr_addr_misaligned_MEM;

    word_t          pc_plus_4_MEM;  // For eventually writing to the register file in WB

    always_ff @(posedge clk) begin
        if (reset || flush_MEM) begin
            control_MEM               <= CONTROL_NOP;
            instr_addr_misaligned_MEM <= 1'b0;
        end else begin
            control_MEM               <= control_EX;
            instr_addr_misaligned_MEM <= instr_addr_misaligned_EX;
            instruction_addr_MEM      <= instruction_addr_EX;
            rf_read_data_2_MEM        <= rf_read_data_2_EX_eff;
            rf_write_addr_MEM         <= rf_write_addr_EX;
            alu_result_MEM            <= alu_result_EX;
            immediate_MEM             <= immediate_EX;
            pc_plus_4_MEM             <= pc_plus_4_EX;
        end
    end

    assign rf_write_en_MEM = control_MEM.rf_write_en;

    // Data to forward to the EX stage
    always_comb begin
        forward_data_MEM = 'x;

        unique case (control_MEM.rf_write_data_sel)
            RF_WRITE_ALU_RES:   forward_data_MEM = alu_result_MEM;
            RF_WRITE_PC_PLUS_4: forward_data_MEM = pc_plus_4_MEM;
            RF_WRITE_IMM:       forward_data_MEM = immediate_MEM;

            // Forwarding of the memory result won't actually happen until the WB stage, so this value is a don't care
            RF_WRITE_MEM_RES:   forward_data_MEM = '0;
        endcase
    end

    // Data memory LSU
    word_t memory_addr_MEM;
    word_t store_data_MEM;
    word_t load_data_MEM;
    logic  load_addr_misaligned_MEM;
    logic  store_addr_misaligned_MEM;

    assign memory_addr_MEM = alu_result_MEM;
    assign store_data_MEM  = rf_read_data_2_MEM;

    lsu u_lsu (
        .addr                 (memory_addr_MEM),
        .memory_op            (control_MEM.memory_op),
        .word_addr            (memory_write_word_addr_MEM),
        .read_data_raw        (memory_read_data_raw_MEM),
        .read_data_aligned    (load_data_MEM),
        .write_data_in        (store_data_MEM),
        .write_data_out       (memory_write_data_MEM),
        .write_en             (memory_write_en_MEM),
        .write_strobe         (memory_write_strobe_MEM),
        .load_addr_misaligned (load_addr_misaligned_MEM),
        .store_addr_misaligned(store_addr_misaligned_MEM)
    );


    // =========================================================================
    // Exceptions
    // =========================================================================

    // Exceptions are carried down the pipeline with their instruction and only taken in MEM
    // This is to allow handling memory faults etc. in the future

    assign controller_exception_MEM = control_MEM.controller_exception;

    always_comb begin
        datapath_exception_MEM = EXCEPT_NONE;

        if (instr_addr_misaligned_MEM)
            datapath_exception_MEM = EXCEPT_INSTR_ADDR_MISALIGNED;
        else if (load_addr_misaligned_MEM)  // LSU must only ever assert if load operation
            datapath_exception_MEM = EXCEPT_LOAD_ADDR_MISALIGNED;
        else if (store_addr_misaligned_MEM)  // LSU must only ever assert if store operation
            datapath_exception_MEM = EXCEPT_STORE_ADDR_MISALIGNED;
    end


    // =========================================================================
    // WB: Write back
    // =========================================================================

    // MEM->WB pipeline register
    control_t control_WB;
    word_t    alu_result_WB;
    word_t    load_data_WB;
    word_t    immediate_WB;

    word_t    pc_plus_4_WB;

    always_ff @(posedge clk) begin
        if (reset || flush_WB) begin
            control_WB       <= CONTROL_NOP;
        end else begin
            control_WB       <= control_MEM;
            rf_write_addr_WB <= rf_write_addr_MEM;
            load_data_WB     <= load_data_MEM;
            immediate_WB     <= immediate_MEM;
            alu_result_WB    <= alu_result_MEM;
            pc_plus_4_WB     <= pc_plus_4_MEM;
        end
    end

    assign rf_write_en_WB = control_WB.rf_write_en;

    // Register file write data
    always_comb begin
        rf_write_data_WB = 'x;

        unique case (control_WB.rf_write_data_sel)
            RF_WRITE_ALU_RES:   rf_write_data_WB = alu_result_WB;
            RF_WRITE_MEM_RES:   rf_write_data_WB = load_data_WB;
            RF_WRITE_PC_PLUS_4: rf_write_data_WB = pc_plus_4_WB;
            RF_WRITE_IMM:       rf_write_data_WB = immediate_WB;
        endcase
    end
endmodule
