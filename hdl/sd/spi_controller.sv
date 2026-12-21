`default_nettype none

// As SD cards are able to be communicated with using the SPI protocol, this
// project uses a modified version of the SPI controller developed in class. The
// main differences are (1) the DCLK and CS signals are completely decoupled
// and are controlled independently by the SD controller and (2) there are two
// different periods that the DCLK can operate at, for initialization purposes.

module spi_con #(
        parameter CMD_WIDTH = 8,
        parameter DATA_WIDTH = 8,
        parameter DATA_INIT_PERIOD = 250,
        parameter DATA_CLK_PERIOD = 100
    ) (   
        input wire   clk, //system clock (100 MHz)
        input wire   rst, //reset in signal
        input wire   cs_in, // independent cs control signal
        input wire   dclk_en, // independent signal to control dclk
        input wire   syncing, // signal saying whether or not we're powering up
        input wire   [CMD_WIDTH-1:0] data_in, //data to send
        input wire   trigger, //start a transaction
        output logic [DATA_WIDTH-1:0] data_out, //data received!
        output logic data_valid, //high when output data is present.
 
        output logic copi, //(Controller-Out-Peripheral-In)
        input wire   cipo, //(Controller-In-Peripheral-Out)
        output logic dclk, //(Data Clock)
        output logic cs // (Chip Select)
);
    logic [CMD_WIDTH-1:0] data_to_send;
    logic [DATA_WIDTH-1:0] data_received;
    logic [31:0] bit_counter; 
    logic [5:0] cmd_bit_counter; // how many cmd bits we've sent
    logic [31:0] counter;
    logic [2:0] alignment_counter; // counter for measuring when we are at the start of a byte-aligned cycle, starting when dclk is enabled
    logic old_dclk;
    localparam HALF_INIT_PERIOD = DATA_INIT_PERIOD >> 1;
    localparam HALF_PERIOD = DATA_CLK_PERIOD >> 1;
    localparam REAL_PERIOD = HALF_PERIOD << 1;

    logic [31:0] current_period;
    logic [31:0] current_half_period;

    assign current_period = syncing ? DATA_INIT_PERIOD : DATA_CLK_PERIOD;
    assign current_half_period = syncing ? HALF_INIT_PERIOD : HALF_PERIOD;

    always_ff @(posedge clk) begin
        if (rst) begin
            copi <= 1;
            counter <= 0;
            data_out <= 0;
            bit_counter <= 0;
            cmd_bit_counter <= 0;
            alignment_counter <= 0;
            data_to_send <= 0;
            data_received <= 0;
            old_dclk <= 0;
        end else begin
            if (dclk_en) begin
                if (counter == current_period - 1) begin
                    counter <= 0;
                    if (alignment_counter == 7)
                        alignment_counter <= 0;
                    else
                        alignment_counter <= alignment_counter + 1;
                end else
                    counter <= counter + 1;
            end else begin
                counter <= 0;
                alignment_counter <= 0;
            end
            data_valid <= 0;
            if (trigger) begin // on trigger, read in data and set cs to low, start dclk
                data_to_send <= data_in;
                data_out <= 0;
                data_received <= 0;
                cmd_bit_counter <= 0;
                bit_counter <= 0;
                counter <= 0;
            end else if (syncing)
                copi <= 1; 
            else begin // when cs is low, start doing stuff
                old_dclk <= dclk;
                // send out the bit currently indexed by bit_counter on the falling edge or at the start
                if (counter == 0 && dclk_en) begin
                    if (cmd_bit_counter < CMD_WIDTH) begin
                        copi <= data_to_send[CMD_WIDTH-1];
                        data_to_send <= data_to_send << 1;
                        cmd_bit_counter <= cmd_bit_counter + 1;
                    end else begin
                        copi <= 1;
                    end
                end
                // read in the bit currently indexed by bit_counter on the rising edge
                if (!old_dclk && dclk) begin
                    data_received <= (data_received << 1) + cipo;
                    if (bit_counter == DATA_WIDTH - 1)
                        bit_counter <= 0;
                    else
                        bit_counter <= bit_counter + 1;
                end
                // done transferring data
                if (counter == current_period - 1 && bit_counter == 0) begin
                    data_valid <= 1;
                    data_out <= data_received;
                end
            end
        end
    end

    always_comb begin
        cs = cs_in;
        if (counter < current_half_period)
            dclk = 0;
        else
            dclk = 1;
    end
endmodule

`default_nettype wire