`default_nettype none

// The SD address table reader is responsible for reading block 0 of the SD card
// and interpreting it as a directory of start, end, and cue point addresses for
// each song. It does this after the SD card is initialized, and after block 0
// is read into a BRAM.

module sd_address_table_reader #(
    parameter NUM_TRACKS_SUPPORTED = 8,
    parameter NUM_BITS_PER_TRACK = 200
)(
    input wire clk,
    input wire rst,
    input wire table_valid,

    output logic [8:0] table_rd_addr,
    input wire [7:0] table_byte,

    output logic [31:0] cue_point_addr_arr [0:NUM_TRACKS_SUPPORTED-1][0:3],
    output logic [31:0] start_addr_arr [0:NUM_TRACKS_SUPPORTED-1],
    output logic [31:0] end_addr_arr [0:NUM_TRACKS_SUPPORTED-1],
    output logic addr_arr_ready
);

    localparam BYTES_PER_TRACK = NUM_BITS_PER_TRACK >> 3;

    enum {IDLE, WAIT1, WAIT2, PROCESS, DONE} state;

    logic [7:0] song_id;
    logic [4:0] byte_idx;
    logic [7:0] entry_idx;

    // Assemble each 32-bit address one byte at a time.
    logic [31:0] addr_shift;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            table_rd_addr <= 0;
            song_id <= 0;
            byte_idx <= 0;
            entry_idx <= 0;
            addr_shift <= 0;
            addr_arr_ready <= 0;
            for (int i = 0; i < NUM_TRACKS_SUPPORTED; i++) begin
                start_addr_arr[i] <= 0;
                end_addr_arr[i] <= 0;
                for (int j = 0; j < 4; j++)
                    cue_point_addr_arr[j][i] <= 0;
            end

        end else begin
            case (state)
                IDLE: begin
                    if (table_valid)
                        state <= WAIT1;
                end
                // Wait for the BRAM's registered output
                WAIT1: state <= WAIT2;
                WAIT2: state <= PROCESS;
                PROCESS: begin
                    if (byte_idx == 0) begin
                        song_id <= table_byte;
                    end else begin
                        // Shift in the next little-endian byte
                        addr_shift <= {table_byte, addr_shift[31:8]};
                        for (int i = 0; i < NUM_TRACKS_SUPPORTED; i++) begin
                            if (song_id == i) begin
                                case (byte_idx)
                                4: start_addr_arr[i] <= {table_byte, addr_shift[31:8]};
                                8: cue_point_addr_arr[0][i] <= {table_byte, addr_shift[31:8]};
                                12: cue_point_addr_arr[1][i] <= {table_byte, addr_shift[31:8]};
                                16: cue_point_addr_arr[2][i] <= {table_byte, addr_shift[31:8]};
                                20: cue_point_addr_arr[3][i] <= {table_byte, addr_shift[31:8]};
                                24: end_addr_arr[i] <= {table_byte, addr_shift[31:8]};
                                endcase
                            end
                        end
                    end
                    // Stop at unused entry or after the final supported song
                    if ((byte_idx == 0 && table_byte == 8'hFF) ||
                        (byte_idx == BYTES_PER_TRACK - 1 && entry_idx == NUM_TRACKS_SUPPORTED - 1)) begin
                        addr_arr_ready <= 1;
                        state <= DONE;
                    end else begin
                        table_rd_addr <= table_rd_addr + 1;
                        state <= WAIT1;
                        if (byte_idx == BYTES_PER_TRACK - 1) begin
                            byte_idx <= 0;
                            entry_idx <= entry_idx + 1;
                        end else
                            byte_idx <= byte_idx + 1;
                    end
                end

                DONE: begin end
            endcase
        end
    end

endmodule

`default_nettype wire