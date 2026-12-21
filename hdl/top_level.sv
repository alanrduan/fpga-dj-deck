`default_nettype none

module top_level(
    input wire clk_100mhz,
    input wire [15:0] sw,
    input wire [3:0] btn,
    output logic [15:0] led,
    output logic [2:0] rgb0,
    output logic [2:0] rgb1,

    //USE PMOD for rotary decoders (rename in top_level.xdc)
    input wire turn_A,
    input wire turn_B,
    input wire mid_A,
    input wire mid_B,
    input wire high_A,
    input wire high_B,
    input wire speed1_A,
    input wire speed1_B,
    input wire speed2_A,
    input wire speed2_B,
    input wire track1_A,
    input wire track1_B,
    input wire track2_A,
    input wire track2_B,

    output logic sd_clk,
    output logic sd_copi, 
    input wire sd_cipo,
    output logic sd_cs,
    input wire sd_cd_in,

    output logic i2s_ws,
    output logic i2s_sd,
    output logic i2s_bclk,

    output logic [3:0] ss0_an,//anode control for upper four digits of seven-seg display
    output logic [3:0] ss1_an,//anode control for lower four digits of seven-seg display
    output logic [6:0] ss0_c, //cathode controls for the segments of upper four digits
    output logic [6:0] ss1_c //cathode controls for the segments of upper four digits
    );

    // Peripherals for controlling the DJ deck

    //have btnd control system reset
    logic sys_rst;
    assign sys_rst = btn[0];

    assign rgb0 = 0;
    assign rgb1 = 0;
    assign led[0] = !sd_cd_in; // sd_cd_in is active low
    assign led[14:9] = sd_rd_addr[5:0];
    assign led[8] = table_valid;
    assign led[15] = addr_arr_ready;

    logic [2:0] track1_id;
    logic [2:0] track2_id;
    assign track1_id = sw[3:1];
    assign track2_id = sw[6:4];

    logic [2:0] old_track1_id;
    logic [2:0] old_track2_id;
    logic track1_changed;
    logic track2_changed;

    assign track1_changed = track1_id != old_track1_id;
    assign track2_changed = track2_id != old_track2_id;

    always_ff @(posedge clk_100mhz) begin
        old_track1_id <= track1_id;
        old_track2_id <= track2_id;
    end

    logic [6:0] ss_c;
    assign ss0_c = ss_c;
    assign ss1_c = ss_c;

    seven_segment_controller mssc(
      .clk(clk_100mhz),
      .rst(sys_rst),
      .val({highBand, midBand, track1Offset }),
      .cat(ss_c),
      .an({ss0_an, ss1_an})
      );

    // Use btn[1] as a toggle for echo
    logic echo_clean;
    logic echo_old_clean;
    logic echo_pulse;
    logic echo1;
    logic echo2;

    debouncer echo_debouncer (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .dirty(btn[1]),
        .clean(echo_clean)
    );

    assign echo_pulse = echo_clean && !echo_old_clean;

    always_ff @(posedge clk_100mhz) begin
        if (sys_rst) begin
            echo_old_clean <= 0;
            echo1 <= 0;
            echo2 <= 0;
        end else begin
            echo_old_clean <= echo_clean;
            if (echo_pulse) begin
                if (sw[0])
                    echo1 <= ~echo1;
                else
                    echo2 <= ~echo2;
            end
        end
    end 

    // Cue point controls
    logic cue_trigger_clean;
    logic old_cue_trigger_clean;
    logic cue_trigger_rising_edge;
    debouncer cue_trigger_debouncer (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .dirty(btn[2]),
        .clean(cue_trigger_clean)
    );
    
    assign cue_trigger_rising_edge = cue_trigger_clean && !old_cue_trigger_clean;

    logic clear_splice_clean;
    logic old_clear_splice_clean;
    logic clear_splice_trigger;
    debouncer clear_splice_debouncer (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .dirty(btn[3]),
        .clean(clear_splice_clean)
    );

    assign clear_splice_trigger = clear_splice_clean && !old_clear_splice_clean;

    logic start_splice_clean;
    logic old_start_splice_clean;
    logic start_splice_trigger;
    debouncer start_splice_debouncer (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .dirty(sw[11]),
        .clean(start_splice_clean)
    );

    assign start_splice_trigger = start_splice_clean && !old_start_splice_clean;

    logic end_splice_clean;
    logic old_end_splice_clean;
    logic end_splice_trigger;
    debouncer end_splice_debouncer (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .dirty(sw[12]),
        .clean(end_splice_clean)
    );

    assign end_splice_trigger = end_splice_clean && !old_end_splice_clean;

    logic song1_cue_trigger;
    logic song2_cue_trigger;
    assign song1_cue_trigger = cue_trigger_rising_edge && sw[0];
    assign song2_cue_trigger = cue_trigger_rising_edge && !sw[0];

    always_ff @(posedge clk_100mhz) begin
        if (sys_rst) begin
            old_cue_trigger_clean <= 0;
            old_clear_splice_clean <= 0;
            old_start_splice_clean <= 0;
            old_end_splice_clean <= 0;
        end else begin
            old_cue_trigger_clean <= cue_trigger_clean;
            old_clear_splice_clean <= clear_splice_clean;
            old_start_splice_clean <= start_splice_clean;
            old_end_splice_clean <= end_splice_clean;
        end
    end

    logic [1:0] cue_number;
    assign cue_number = sw[10:9];

    // SD Controller

    logic [7:0] sd_dout;
    logic sd_valid;
    logic sd_ready;
    logic sd_read_trigger;
    logic [31:0] sd_rd_addr;
    logic arbiter_trigger;
    logic [31:0] arbiter_addr;
    logic playback_rst;

    assign playback_rst = sys_rst || !addr_arr_ready;

    always_comb begin
        if (addr_arr_ready) begin
            sd_read_trigger = arbiter_trigger;
            sd_rd_addr = arbiter_addr;
        end else begin
            sd_read_trigger = table_start_read;
            sd_rd_addr = 32'd0;
        end
    end

    sd_controller sd_con(
        .clk(clk_100mhz),
        .rst(sys_rst),

        .copi(sd_copi),
        .cipo(sd_cipo),
        .dclk(sd_clk),
        .cs(sd_cs),

        .address(sd_rd_addr),
        .start_read(sd_read_trigger),
        .dout(sd_dout),
        .valid(sd_valid),
        .ready(sd_ready)
    );

    // Filesystem parsing

    // We use BRAM to store block 0, the raw bytes of the address table
    logic [8:0] table_rd_addr;
    logic [7:0] table_byte;
    logic table_valid;
    logic addr_arr_ready;
    logic [31:0] cue_point_addr_arr [0:7][0:3];
    logic [31:0] start_addr_arr [0:7];
    logic [31:0] end_addr_arr [0:7];

    logic [8:0] table_wr_addr;
    logic [7:0] table_wr_data;
    logic table_we;
    logic [8:0] table_bram_addr;
    logic table_start_read;

    enum {WAIT_SD_READY, LOAD_TABLE, READ_TABLE, PLAY_SONGS} table_state;

    assign table_wr_data = sd_dout;
    assign table_we = (table_state == LOAD_TABLE) && sd_valid;

    always_comb begin
        if (table_valid)
            table_bram_addr = table_rd_addr;
        else
            table_bram_addr = table_wr_addr;
    end

    always_ff @(posedge clk_100mhz) begin
        if (sys_rst) begin
            table_state <= WAIT_SD_READY;
            table_wr_addr <= 0;
            table_start_read <= 0;
            table_valid <= 0;
        end else begin
            table_start_read <= 0;
            case (table_state)
                WAIT_SD_READY: begin
                    if (sd_ready) begin
                        table_start_read <= 1;
                        table_state <= LOAD_TABLE;
                    end
                end
                LOAD_TABLE: begin
                    if (sd_valid) begin
                        if (table_wr_addr == 511) begin
                            table_valid <= 1;
                            table_state <= READ_TABLE;
                        end
                        table_wr_addr <= table_wr_addr + 1;
                    end
                end
                READ_TABLE: begin
                    if (addr_arr_ready)
                        table_state <= PLAY_SONGS;
                end
                PLAY_SONGS: begin
                end
            endcase
        end
    end

    xilinx_single_port_ram_read_first #(
        .RAM_WIDTH(8), // 8 bits/byte
        .RAM_DEPTH(512), // 512 bytes/block
        .RAM_PERFORMANCE("HIGH_PERFORMANCE"),
        .INIT_FILE("")          // Specify name/location of RAM initialization file if using one (leave blank if not)
    ) sd_addr_table (
        .addra(table_bram_addr),     // Address bus, width determined from RAM_DEPTH
        .dina(table_wr_data),       // RAM input data, width determined from RAM_WIDTH
        .clka(clk_100mhz),       // Clock
        .wea(table_we),         // Write enable
        .ena(1'b1),         // RAM Enable, for additional power savings, disable port when not in use
        .rsta(sys_rst),       // Output reset (does not affect memory contents)
        .regcea(1'b1),   // Output register enable
        .douta(table_byte)      // RAM output data, width determined from RAM_WIDTH
    );

    sd_address_table_reader table_reader (
        .clk(clk_100mhz),
        .rst(sys_rst),
        .table_valid(table_valid),

        .table_rd_addr(table_rd_addr),
        .table_byte(table_byte),

        .cue_point_addr_arr(cue_point_addr_arr),
        .start_addr_arr(start_addr_arr),
        .end_addr_arr(end_addr_arr),
        .addr_arr_ready(addr_arr_ready)
    );
    /////////////////// Assign Audio Controls /////////////////////

    logic [4:0] speed1;
    logic [4:0] speed2;
    logic [7:0] highBand;
    logic [7:0] midBand;
    logic [7:0] lowBand;
    logic [7:0] track1Weight;
    logic [7:0] track2Weight;

    logic signed [31:0] track1Offset;
    logic signed [31:0] track2Offset;
    logic signed [31:0] scratch_offset1;
    logic signed [31:0] scratch_offset2;

    always_ff @(posedge clk_100mhz) begin
        if (sys_rst || song1_cue_trigger || track1_changed)
            scratch_offset1 <= 0;
        else
            scratch_offset1 <= track1Offset <<< 9;

        if (sys_rst || song2_cue_trigger || track2_changed)
            scratch_offset2 <= 0;
        else
            scratch_offset2 <= track2Offset <<< 9;
    end

    logic turn1A;
    logic turn1B;

    logic turn2A;
    logic turn2B;

    always_ff @(posedge clk_100mhz) begin
        if (sw[0]) begin
            turn1A <= turn_A;
            turn1B <= turn_B;
        end else begin
            turn2A <= turn_A;
            turn2B <= turn_B;
        end
    end

    rotary_decoder #(
        .MAX_VAL(32767), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .MIN_VAL(-32767)
    ) scratch1Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst || song1_cue_trigger || track1_changed),
        .a(turn1A),
        .b(turn1B),
        .counter(track1Offset)
    );

    rotary_decoder #(
        .MAX_VAL(32767), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .MIN_VAL(-32767)
    ) scratch2Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst || song2_cue_trigger || track2_changed),
        .a(turn2A),
        .b(turn2B),
        .counter(track2Offset)
    );

    rotary_decoder #(
        .MAX_VAL(31), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .RESET_VALUE(8)
    ) speed1Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(speed1_A),
        .b(speed1_B),
        .counter(speed1)
    );

    rotary_decoder #(
        .MAX_VAL(31),
        .RESET_VALUE(8) // TODO determine th enubmer of cyclces to calculate speed appropriately
    ) speed2Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(speed2_A),
        .b(speed2_B),
        .counter(speed2)
    );

    rotary_decoder #(
        .MAX_VAL(255), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .RESET_VALUE(255)
    ) highRotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(high_A),
        .b(high_B),
        .counter(highBand)
    );

    rotary_decoder #(
        .MAX_VAL(255), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .RESET_VALUE(255)
    ) midRotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(mid_A),
        .b(mid_B),
        .counter(midBand)
    );

    //TODO not enough rotary decoders for lowBand
    assign lowBand = 8'b11_111_111;

    rotary_decoder #(
        .MAX_VAL(255), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .RESET_VALUE(128)
    ) Vol1Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(track1_A),
        .b(track1_B),
        .counter(track1Weight)
    );

    rotary_decoder #(
        .MAX_VAL(255), // TODO determine th enubmer of cyclces to calculate speed appropriately
        .RESET_VALUE(128)
    ) Vol2Rotary(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .a(track2_A),
        .b(track2_B),
        .counter(track2Weight)
    );

    /////////////////////// Assigning FIR Coeffecients ///////////////////
    logic signed [15:0] coef_dout1;
    logic [8:0] speed_dout1;
    logic signed [15:0] coef1 [62:0];
    logic [5:0] coefNum1;
    logic [3:0] wait_bram1;
    logic [11:0] coef_addr1;
    
    assign coef_addr1 = {speed1, coefNum1};

    logic signed [15:0] coef_dout2;
    logic [8:0] speed_dout2;
    logic signed [15:0] coef2 [62:0];
    logic [5:0] coefNum2;
    logic [3:0] wait_bram2;
    logic [11:0] coef_addr2;
    
    assign coef_addr2 = {speed2, coefNum2};


    always_ff @(posedge clk_100mhz ) begin
        if (sys_rst) begin
            coefNum1 <= 0;
            wait_bram1 <= 0;
            coefNum2 <= 0;
            wait_bram2 <= 0;
        end else begin
            
            if (wait_bram1 == 4) begin
                wait_bram1 <= 0;
                coef1[coefNum1] <= coef_dout1;
                if (coefNum1 == 62) begin
                    coefNum1 <= 0;
                end else begin
                    coefNum1 <= coefNum1 + 1;
                end
            end else begin
                wait_bram1 <= wait_bram1 + 1;
            end


            if (wait_bram2 == 4) begin
                wait_bram2 <= 0;
                coef2[coefNum2] <= coef_dout2;
                if (coefNum2 == 62) begin
                    coefNum2 <= 0;
                end else begin
                    coefNum2 <= coefNum2 + 1;
                end
            end else begin
                wait_bram2 <= wait_bram2 + 1;
            end
        end
    end

    localparam FIR_SETTINGS_FILE = "coefficients.mem";
    localparam RESAMPLING_SETTINGS_FILE = "ratios.mem";


    xilinx_single_port_ram_read_first
    #(
        .RAM_WIDTH(16),
        .RAM_DEPTH(2048),
        .RAM_PERFORMANCE("HIGH_PERFORMANCE"),
        .INIT_FILE(FIR_SETTINGS_FILE)
    ) coef_register1
    (
        .addra(coef_addr1),     // Address bus, width determined from RAM_DEPTH
        .dina(16'b0),          // RAM input data, width determined from RAM_WIDTH
        .clka(clk_100mhz),     // Clock
        .wea(1'b0),            // Write enable
        .ena(1'b1),            // RAM Enable, for additional power savings, disable port when not in use
        .rsta(sys_rst), // Output reset (does not affect memory contents)
        .regcea(1'b1),         // Output register enable
        .douta(coef_dout1)      // RAM output data, width determined from RAM_WIDTH
    );


    xilinx_single_port_ram_read_first
    #(
        .RAM_WIDTH(9),
        .RAM_DEPTH(32),
        .RAM_PERFORMANCE("HIGH_PERFORMANCE"),
        .INIT_FILE(RESAMPLING_SETTINGS_FILE)
    ) speed_register1
    (
        .addra(speed1),     // Address bus, width determined from RAM_DEPTH
        .dina(16'b0),          // RAM input data, width determined from RAM_WIDTH
        .clka(clk_100mhz),     // Clock
        .wea(1'b0),            // Write enable
        .ena(1'b1),            // RAM Enable, for additional power savings, disable port when not in use
        .rsta(sys_rst), // Output reset (does not affect memory contents)
        .regcea(1'b1),         // Output register enable
        .douta(speed_dout1)      // RAM output data, width determined from RAM_WIDTH
    );


    xilinx_single_port_ram_read_first
    #(
        .RAM_WIDTH(16),
        .RAM_DEPTH(2048),
        .RAM_PERFORMANCE("HIGH_PERFORMANCE"),
        .INIT_FILE(FIR_SETTINGS_FILE)
    ) coef_register2
    (
        .addra(coef_addr2),     // Address bus, width determined from RAM_DEPTH
        .dina(16'b0),          // RAM input data, width determined from RAM_WIDTH
        .clka(clk_100mhz),     // Clock
        .wea(1'b0),            // Write enable
        .ena(1'b1),            // RAM Enable, for additional power savings, disable port when not in use
        .rsta(sys_rst), // Output reset (does not affect memory contents)
        .regcea(1'b1),         // Output register enable
        .douta(coef_dout2)      // RAM output data, width determined from RAM_WIDTH
    );


    xilinx_single_port_ram_read_first
    #(
        .RAM_WIDTH(9),
        .RAM_DEPTH(32),
        .RAM_PERFORMANCE("HIGH_PERFORMANCE"),
        .INIT_FILE(RESAMPLING_SETTINGS_FILE)
    ) speed_register2
    (
        .addra(speed2),     // Address bus, width determined from RAM_DEPTH
        .dina(16'b0),          // RAM input data, width determined from RAM_WIDTH
        .clka(clk_100mhz),     // Clock
        .wea(1'b0),            // Write enable
        .ena(1'b1),            // RAM Enable, for additional power savings, disable port when not in use
        .rsta(sys_rst), // Output reset (does not affect memory contents)
        .regcea(1'b1),         // Output register enable
        .douta(speed_dout2)      // RAM output data, width determined from RAM_WIDTH
    );



    logic signed [15:0] processedAudio;
    logic audio_process_ready1;
    logic audio_process_ready2;
    logic signed [15:0] signed_pcm1;
    logic signed [15:0] signed_pcm2;

    assign signed_pcm1 = $signed(song1_pcm);
    assign signed_pcm2 = $signed(song2_pcm);

    //Audio Pipeline

    twoTrack two_track_pipe (
        .clk(clk_100mhz),
        .rst(playback_rst),

        .data_valid_in1(1'b1),
        .pcm_data1(signed_pcm1),

        .data_valid_in2(1'b1),
        .pcm_data2(signed_pcm2),

        .data_read_forward(i2s_ready),

        .factors1(coef1),
        .speed_up1(speed_dout1[4:0]),
        .slow_down1(speed_dout1[8:5]),
        .factors2(coef2),
        .speed_up2(speed_dout2[4:0]),
        .slow_down2(speed_dout2[8:5]),

        .lowScale1(lowBand),
        .midScale1(midBand),
        .highScale1(highBand),
        .lowScale2(lowBand),
        .midScale2(midBand),
        .highScale2(highBand),
        
        .echo1(echo1),
        .echo2(echo2),

        .track1Weight(track1Weight),
        .track2Weight(track2Weight),

        .pcm_out(processedAudio),
        .data_valid_out(),
        .data_read_backward1(audio_process_ready1),
        .data_read_backward2(audio_process_ready2)
    );



    

    // We use two buffers here to enable seamless playback between memory blocks
    // of the SD card.
    // The SD controller will alternate between writing between pcm_buf1 and
    // pcm_buf2, and the I2S controller will alternate between them as well. 

    logic [15:0] song1_pcm;
    logic [31:0] sd_rd_addr1;
    logic sd_req1;
    logic sd_grant1;
    logic [7:0] sd_dout1;
    logic sd_valid1;
    logic [15:0] song2_pcm;
    logic [31:0] sd_rd_addr2;
    logic sd_req2;
    logic sd_grant2;
    logic [7:0] sd_dout2;
    logic sd_valid2;
    logic song1_paused;
    logic song2_paused;
    assign song1_paused = sw[7];
    assign song2_paused = sw[8];

    sd_arbiter arbiter(
        .clk(clk_100mhz),
        .rst(playback_rst),
        .song1_rd_addr(sd_rd_addr1),
        .song2_rd_addr(sd_rd_addr2),
        .song_addr(arbiter_addr),
        .trigger(arbiter_trigger),
        .ready(sd_ready),
        .din(sd_dout),
        .valid(sd_valid),
        .sd_request1(sd_req1),
        .sd_request2(sd_req2),
        .sd_grant1(sd_grant1),
        .sd_grant2(sd_grant2),
        .dout1(sd_dout1),
        .dout2(sd_dout2),
        .valid1(sd_valid1),
        .valid2(sd_valid2)
    );

    song_controller song1_controller(
        .clk(clk_100mhz),
        .rst(playback_rst || track1_changed),

        .song_start_addr(start_addr_arr[track1_id]),
        .song_end_addr(end_addr_arr[track1_id]),
        .cue_point_addr_arr(cue_point_addr_arr[track1_id]),
        .audio_processing_ready(audio_process_ready1),
        .scratch_offset(scratch_offset1),
        .sd_request(sd_req1),
        .sd_grant(sd_grant1),
        .sd_valid(sd_valid1),
        .sd_dout(sd_dout1),
        .sd_rd_addr(sd_rd_addr1),
        .paused(song1_paused),

        .cue_trigger(song1_cue_trigger),
        .cue_number(cue_number),
        .loop(sw[13] && sw[0]),
        .start_splice_trigger(start_splice_trigger && sw[0]),
        .end_splice_trigger(end_splice_trigger && sw[0]),
        .clear_splice_trigger(clear_splice_trigger && sw[0]),

        .pcm_out(song1_pcm)
    );

    song_controller song2_controller(
        .clk(clk_100mhz),
        .rst(playback_rst || track2_changed),

        .song_start_addr(start_addr_arr[track2_id]),
        .song_end_addr(end_addr_arr[track2_id]),
        .cue_point_addr_arr(cue_point_addr_arr[track2_id]),
        .audio_processing_ready(audio_process_ready2),
        .scratch_offset(scratch_offset2),
        .sd_request(sd_req2),
        .sd_grant(sd_grant2),
        .sd_valid(sd_valid2),
        .sd_dout(sd_dout2),
        .sd_rd_addr(sd_rd_addr2),
        .paused(song2_paused),

        .cue_trigger(song2_cue_trigger),
        .cue_number(cue_number),
        .loop(sw[13] && !sw[0]),
        .start_splice_trigger(start_splice_trigger && !sw[0]),
        .end_splice_trigger(end_splice_trigger && !sw[0]),
        .clear_splice_trigger(clear_splice_trigger && !sw[0]),

        .pcm_out(song2_pcm)
    );

    // switch between square_wave and song1
    logic [15:0] pcm_signal;
    logic [15:0] square_wave;
    always_comb begin
        if (sw[15])
            pcm_signal = $signed(square_wave) >>> 4;
        else
            pcm_signal = processedAudio;
    end

    // I2S Controller

    square_wave_gen signal(
        .clk(clk_100mhz),
        .rst(sys_rst),
        .pcm_out(square_wave)
    );

    logic i2s_ready;
    i2s_controller i2s_con(
        .clk(clk_100mhz),
        .rst(playback_rst),
        .sample(pcm_signal),
        .ready(i2s_ready),
        .bclk(i2s_bclk),
        .ws(i2s_ws),
        .sd(i2s_sd)
    );

endmodule // top_level

`default_nettype wire