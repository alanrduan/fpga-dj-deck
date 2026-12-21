`default_nettype none

// The SD arbiter is responsible for serving requests from two song controllers.
// Since we have two songs that play at the same time, multiple concurrent read
// requests to the SD controller are made. The arbiter handles this concurrency
// and serves the least recently served song controller.
//
// In this implementation, each song controller asserts an individual request
// signal, which stays asserted until the arbiter grants the request, which is
// signaled by a one-cycle pulse of the respective grant wire, after which the
// song controller knows to de-assert request.

module sd_arbiter(
    input wire clk,
    input wire rst,

    input wire [31:0] song1_rd_addr,
    input wire [31:0] song2_rd_addr,
    output logic [31:0] song_addr,
    output logic trigger,

    input wire ready,

    input wire [7:0] din,
    input wire valid,

    input wire sd_request1,
    input wire sd_request2,
    output logic sd_grant1,
    output logic sd_grant2,
    output logic [7:0] dout1,
    output logic [7:0] dout2,
    output logic valid1,
    output logic valid2
);

    enum {WAITING, SENDING} sd_state;
    logic currentlyServing;

    always_ff @(posedge clk) begin
        if (rst) begin
            sd_state <= WAITING;
            currentlyServing <= 0;
            sd_grant1 <= 0;
            sd_grant2 <= 0;
            dout1 <= 0;
            dout2 <= 0;
            trigger <= 0;
            valid1 <= 0;
            valid2 <= 0;
        end else begin
            sd_grant1 <= 0;
            sd_grant2 <= 0;
            valid1 <= 0;
            valid2 <= 0;
            trigger <= 0;
            if (currentlyServing) begin
                dout2 <= din;
                valid2 <= valid;
            end else begin
                dout1 <= din;
                valid1 <= valid;
            end
            if (sd_state == WAITING && ready) begin
                case ({sd_request1, sd_request2})
                2'b10: begin
                    sd_state <= SENDING;
                    sd_grant1 <= 1;
                    song_addr <= song1_rd_addr;
                    currentlyServing <= 0;
                    trigger <= 1;
                end
                2'b01: begin
                    sd_state <= SENDING;
                    sd_grant2 <= 1;
                    song_addr <= song2_rd_addr;
                    currentlyServing <= 1;
                    trigger <= 1;
                end
                2'b11: begin
                    sd_state <= SENDING;
                    trigger <= 1;
                    if (currentlyServing) begin
                        sd_state <= SENDING;
                        sd_grant1 <= 1;
                        song_addr <= song1_rd_addr;
                        currentlyServing <= 0;
                    end else begin
                        sd_state <= SENDING;
                        sd_grant2 <= 1;
                        song_addr <= song2_rd_addr;
                        currentlyServing <= 1;
                    end
                end
                endcase
            end else begin
                if (!trigger & ready) begin
                    sd_state <= WAITING;
                end 
            end
        end
    end
endmodule // sd_arbiter

`default_nettype wire