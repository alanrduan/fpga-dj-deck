`default_nettype none

// Wrapper module for BRAM that holds 1 SD block of PCM samples. Since each
// block is 512 bytes and each sample is 2 bytes, our addresses go from 0 to
// 255.

module pcm_buffer #(
    parameter SAMPLE_WIDTH = 16,
    parameter FIFO_DEPTH = 512
)(
    input wire clk,
    input wire rst,

    input wire write,
    input wire [$clog2(FIFO_DEPTH)-1:0] w_addr,
    input wire [SAMPLE_WIDTH-1:0] sample_in,

    input wire [$clog2(FIFO_DEPTH)-1:0] r_addr,
    output wire [SAMPLE_WIDTH-1:0] sample_out
);

    xilinx_true_dual_port_read_first_2_clock_ram #(
        .RAM_WIDTH(SAMPLE_WIDTH),
        .RAM_DEPTH(FIFO_DEPTH)
    ) pcm_bram(
        // PORT A: 
        .addra(r_addr),
        .dina(0),
        .clka(clk),
        .wea(1'b0),
        .ena(1'b1),
        .rsta(rst),
        .regcea(1'b1),
        .douta(sample_out),

        // PORT B: 
        .addrb(w_addr),
        .dinb(sample_in),
        .clkb(clk),
        .web(write),
        .enb(1'b1),
        .rstb(rst),
        .regceb(1'b1),
        .doutb()
    );
endmodule

`default_nettype wire