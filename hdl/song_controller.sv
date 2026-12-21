`default_nettype none

// The song controller abstracts the logic used to make requests to the SD
// controller and outputs a stream of PCM samples to be fed into the audio
// processing pipeline. On a high level, it loads the current, past, and next
// playing block in the song over 4 PCM buffers to eliminate SD read latency
// between blocks. Samples are addressed using a 40-bit addressing scheme, with
// the top 32 bits being the SD block address, and the bottom 8 being the
// address of the sample within a block, as inspired by virtual memory paging
// addresses.

module song_controller (
    input wire clk,
    input wire rst,

    input wire [31:0] song_start_addr, // starting address of the current song
    input wire [31:0] song_end_addr, // ending address (exclusive)
    input wire [31:0] cue_point_addr_arr [0:3],
    input wire audio_processing_ready, // ready signal of a downstream module
    output logic sd_request, // request to read another block, stays high until sd_grant is asserted
    input wire sd_grant,
    input wire sd_valid,
    input wire [7:0] sd_dout,
    output logic [31:0] sd_rd_addr, // address to read from the SD card

    input wire signed [31:0] scratch_offset,
    input wire paused,
    input wire cue_trigger,
    input wire [1:0] cue_number,
    input wire loop,
    input wire start_splice_trigger,
    input wire end_splice_trigger,
    input wire clear_splice_trigger,

    output logic [15:0] pcm_out
);

    logic [39:0] combined_addr; // [7:0] is rd_ptr for the 256 bytes // [39:8]

    logic [41:0] afterOffset_addr;
    always_ff @(posedge clk) begin
        if (rst)
            afterOffset_addr <= 0;
        else
            afterOffset_addr <= $signed({2'b00, combined_addr}) + scratch_offset;
    end

    logic [31:0] addr_offset;
    assign addr_offset = afterOffset_addr[39:8];
    assign rd_ptr = afterOffset_addr[7:0];
    
    logic loading;
    logic [1:0] current_block;
    logic [1:0] next_block;
    logic [1:0] prev_block;

    logic [3:0] buffer_valid;

    logic current_loaded;
    logic prev_loaded;
    logic next_loaded;
    logic [31:0] loaded_addr [3:0];

    logic [1:0] write_buffer;
    logic [31:0] address_to_load;

    logic [31:0] song_blocks;
    logic [31:0] last_block_index;
    always_ff @(posedge clk) begin
        if (rst) begin
            song_blocks <= 0;
            last_block_index <= 0;
        end else begin
            song_blocks <= song_end_addr - song_start_addr;
            if (song_blocks > 0)
                last_block_index <= song_blocks - 1;
            else
                last_block_index <= 0;
        end
    end

    assign current_block = addr_offset[1:0];

    assign prev_block = current_block - 1;

    assign next_block = current_block + 1;

    assign current_loaded = (buffer_valid[current_block]) & (loaded_addr[current_block] == addr_offset);
    assign prev_loaded = buffer_valid[prev_block] & (loaded_addr[prev_block] == addr_offset-1);
    assign next_loaded = buffer_valid[next_block] & (loaded_addr[next_block] == addr_offset+1);

    always_ff @(posedge clk ) begin
        if (rst) begin
            sd_request <= 0;
            write_buffer <= 0;
            address_to_load <= 0;
        end else begin
            if (sd_grant) begin
                sd_request <= 0;
                
            end

            if (!loading & !sd_request) begin
                if (!current_loaded && addr_offset < song_blocks) begin
                    write_buffer <= current_block;
                    sd_request <= 1;
                    address_to_load <= addr_offset;
                end else if (!next_loaded && addr_offset < last_block_index) begin
                    write_buffer <= next_block;
                    sd_request <= 1;
                    address_to_load <= addr_offset+1;
                end else if (!prev_loaded && addr_offset > 0 && addr_offset <= song_blocks) begin
                    write_buffer <= prev_block;
                    sd_request <= 1;
                    address_to_load <= addr_offset-1;
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            buffer_valid <= 4'b0000;
            loading <= 0;

            for (int i = 0; i < 4; i++) begin
                loaded_addr[i] <= 0;
            end

        end else if (sd_request && sd_grant) begin
            loading <= 1;
            buffer_valid[write_buffer] <= 0;

        end else if (loading && sd_valid && second_byte && wr_ptr == 255) begin
            loading <= 0;
            buffer_valid[write_buffer] <= 1;
            loaded_addr[write_buffer] <= address_to_load;
        end
    end


    logic [15:0] sd_signal1, sd_signal2, sd_signal3, sd_signal4;

    // Store the last byte so that we can assemble two of them to form a complete sample
    logic [7:0] old_byte;
    logic second_byte;
    logic [7:0] wr_ptr;
    always_ff @(posedge clk) begin
        if (rst) begin
            old_byte <= 0;
            second_byte <= 0;
            wr_ptr <= 0;
        end else if (loading && sd_valid) begin
            second_byte <= ~second_byte;
            if (!second_byte)
                old_byte <= sd_dout;
            else begin
                wr_ptr <= wr_ptr + 1;
            end
        end
    end

    // read from bram when we need the next sample
    logic [7:0] rd_ptr;
    logic splice_done;
    logic splice_end_reached;
    logic cue_settling;
    assign splice_end_reached = splice_valid && afterOffset_addr[41:40] == 0 && 
                                afterOffset_addr[39:0] >= end_splice_addr;
    always_ff @(posedge clk) begin
        if (rst)
            cue_settling <= 0;
        else
            cue_settling <= cue_trigger;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            combined_addr <= 0;
            splice_done <= 0;
        end else if (cue_trigger) begin
            if (splice_valid && !clear_splice_trigger && !start_splice_trigger)
                combined_addr <= start_splice_addr;
            else if (cue_point_addr_arr[cue_number] >= song_start_addr &&
                     cue_point_addr_arr[cue_number] < song_end_addr)
                combined_addr <= cue_addr;
            else
                combined_addr <= 0;
            splice_done <= 0;
        end else if (audio_processing_ready && current_loaded && !paused && !splice_done && !cue_settling) begin
            if (splice_end_reached && !clear_splice_trigger &&
                !start_splice_trigger && !end_splice_trigger) begin
                if (loop) begin
                    if (loop_restart_addr[41:40] != 0)
                        combined_addr <= 0;
                    else
                        combined_addr <= loop_restart_addr[39:0];
                end else
                    splice_done <= 1;
            end else
                combined_addr <= combined_addr + 1;
        end
    end

    // Splicing logic
    logic [39:0] cue_addr;
    logic [39:0] start_splice_addr;
    logic [39:0] end_splice_addr;
    logic signed [41:0] loop_restart_addr;
    logic start_splice_valid;
    logic end_splice_valid;
    logic splice_valid;
    logic valid_position;
    assign valid_position = afterOffset_addr[41:40] == 0;

    assign cue_addr = {cue_point_addr_arr[cue_number] - song_start_addr, 8'b0};
    assign loop_restart_addr = $signed({2'b00, start_splice_addr}) - scratch_offset;
    assign splice_valid = start_splice_valid && end_splice_valid;

    always_ff @(posedge clk) begin
        if (rst) begin
            start_splice_addr <= 0;
            end_splice_addr <= 0;
            start_splice_valid <= 0;
            end_splice_valid <= 0;
        end else if (clear_splice_trigger) begin
            start_splice_valid <= 0;
            end_splice_valid <= 0;
        end else if (start_splice_trigger && valid_position) begin
            start_splice_addr <= afterOffset_addr[39:0];
            start_splice_valid <= 1;
            end_splice_valid <= 0;
        end else if (end_splice_trigger && start_splice_valid &&
                     valid_position && afterOffset_addr[39:0] > start_splice_addr) begin
            end_splice_addr <= afterOffset_addr[39:0];
            end_splice_valid <= 1;
        end
    end

    // We use two buffers here to enable seamless playback between memory blocks
    // of the SD card.
    // The SD controller will alternate between writing between pcm_buf1 and
    // pcm_buf2, and the I2S controller will alternate between them as well.

    pcm_buffer pcm_buf1(
        .clk(clk),
        .rst(rst),
        .write(loading & sd_valid & second_byte & write_buffer == 0),
        .w_addr(wr_ptr),
        .sample_in({sd_dout, old_byte}), // little endian
        .r_addr(rd_ptr),
        .sample_out(sd_signal1)
    );

    pcm_buffer pcm_buf2(
        .clk(clk),
        .rst(rst),
        .write(loading & sd_valid & second_byte & write_buffer == 1),
        .w_addr(wr_ptr),
        .sample_in({sd_dout, old_byte}), // little endian
        .r_addr(rd_ptr),
        .sample_out(sd_signal2)
    );

    pcm_buffer pcm_buf3(
        .clk(clk),
        .rst(rst),
        .write(loading & sd_valid & second_byte & write_buffer == 2),
        .w_addr(wr_ptr),
        .sample_in({sd_dout, old_byte}), // little endian
        .r_addr(rd_ptr),
        .sample_out(sd_signal3)
    );

    pcm_buffer pcm_buf4(
        .clk(clk),
        .rst(rst),
        .write(loading & sd_valid & second_byte & write_buffer == 3),
        .w_addr(wr_ptr),
        .sample_in({sd_dout, old_byte}), // little endian
        .r_addr(rd_ptr),
        .sample_out(sd_signal4)
    );

    always_comb begin
        sd_rd_addr = song_start_addr + address_to_load;
        if (current_loaded && !paused && addr_offset < song_blocks && !splice_done)
            case (current_block)
                2'b00: pcm_out = sd_signal1;
                2'b01: pcm_out = sd_signal2;
                2'b10: pcm_out = sd_signal3;
                2'b11: pcm_out = sd_signal4;
                default: pcm_out = 0;
            endcase
        else
            pcm_out = 0;
    end
endmodule // song_controller

`default_nettype wire
