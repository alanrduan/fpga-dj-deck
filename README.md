# FPGA DJ Deck

Load, edit, mix, and play two songs at the same time on an FPGA. 

The DJ Deck reads raw PCM data from a microSD card and streams it through an
audio pipeline to be processed and eventually played physically through a DAC.
It supports simultaneously playback of up to two tracks with support for
controls such as pause/play, looping, and cue points. Audio effects include
volume control, filters, tempo control, scratching, and reverb.

## Hardware

RealDigital Urbana Board, I2S DAC, powered speakers, 64GB microSDXC card, rotary encoders. Pinout can be found from the constraints file in `xdc/top_level.xdc`.

## Loading Songs

You can convert mp3 files to 16-bit signed, little-endian 44.1kHz mono PCM with
the FFmpeg command
```sh
ffmpeg -i song.mp3 -f s16le -acodec pcm_s16le -ar 44100 -ac 1 song.pcm
```
To load a song to the SD, with the SD card connected to the computer, run 
```sh
diskutil list
```
and determine which `/dev/` your SD card is. For example, let's say our SD card
is `/dev/disk6`. Then, run 
```sh
python ctrl/load_song.py <song_file> <disk> <address>
```
which will unmount `disk`, write `song_file` to the SD at `address` (default
`0`), and then eject the disk. In our example, we would run `python
sw/load_song.py song.pcm /dev/disk6 0` to write `song.pcm` to address `0`.

For our project, we implement a simple filesystem based on loading songs in a
single contiguous block, with start, cue points, and end points loaded in a
table that gets interpreted at startup time. Cue points are given as offsets
relative to the start of the song. To load songs in this format, use
```sh
python ctrl/load_batch.py <song_folder> <disk> [--cues "song.pcm:offset0,offset1,offset2,offset3"]
```
which will load all `.pcm` files in `song_folder` onto `disk` in a contiguous block
starting at address `1`. The starting addresses of each individual song are stored
in a table at address `0`, and are returned so that the FPGA knows where all the
songs on the SD and can load them. As an example, a usage could look like:
```sh
python3 load_batch.py ./songs /dev/rdisk6 \
    --cues "home.pcm:0,1000,2000,3000" \
    --cues "sense.pcm:500,1000"
```
Cue points not given will default to `0` (the start of the song).

## Using the DJ board

The DJ board uses many rotary decoders, buttons, and switches to adjust the effects and control play back of the two tracks.

- `btn[0]`: sys_rst
- `btn[1]`: toggle echo/reverb on current selected track
- `btn[2]`: go to currently selected cue point
- `btn[3]`: clear current splice
- `sw[0]`: selects track to edit for audio effects, scratching through with the main rotary decoder, and cue point/looping. `1` for track 1, `0` for track 2
- `sw[3:1]`: selects song ID of track 1
- `sw[6:4]`: selects song ID of track 2
- `sw[7]`: pause/resume track 1
- `sw[8]`: pause/resume track 2
- `sw[10:9]`: selects cue point
- `sw[11]`: at the rising edge, captures current location in track to be the start of a splice
- `sw[12]`: at the rising edge, captures current location in track to be the end of a splice
- `sw[13]`: enable looping of the splice
- `sw[15]`: change audio to square wave (for debugging)

## Architecture

The DJ deck is implemented on the RealDigital Urbana FPGA board and supports two simultaneously playing tracks with independent playback controls and audio effects. Audio is stored as 44.1 kHz, 16-bit mono PCM on a 64 GB microSDXC card, streamed into BRAM, processed in hardware, mixed, and sent to an external DAC over I2S.

```mermaid
flowchart TD
    SD["microSDXC card<br/>PCM samples + track metadata"] <--> SPI["SPI SD controller"]
    SPI <--> ARB["SD read arbiter"]
    ARB <--> A["Song controller A<br/>BRAM block cache"]
    ARB <--> B["Song controller B<br/>BRAM block cache"]
    A --> FXA["Track A audio effects"]
    B --> FXB["Track B audio effects"]
    FXA --> MIX["Audio mixer"]
    FXB --> MIX
    MIX --> I2S["I2S controller"]
    I2S --> DAC["External DAC / audio output"]
    CTRL["Rotary encoders, buttons, switches"] -. playback and effects .-> A
    CTRL -. playback and effects .-> B
    CTRL -. effect settings .-> FXA
    CTRL -. effect settings .-> FXB
```

### SD Card Interface and Track Storage

Rather than implementing an exFAT filesystem, we use a simple raw block layout. Block 0 contains a track directory, and blocks starting at address 1 contain contiguous PCM audio data. Each track-directory entry occupies 200 bits:

```text
[song_id:8][start_addr:32][cue_point_arr:128][end_addr:32]
```

A Python script formats the card, and an address-table reader on the FPGA loads the track boundaries and four saved cue points for song selection and navigation.

The SD controller communicates with the card in SPI mode. A finite-state machine performs initialization (`CMD0`, `CMD8`, and repeated `CMD55`/`ACMD41`), then services single-block reads using `CMD17`. For each read, it waits for the `0xFE` data token and receives a 512-byte block. Two song controllers share this interface through an arbiter; when both request a block simultaneously, the arbiter prioritizes whichever controller was served least recently.

### Song Controllers and BRAM Caching

Each track has its own song controller, which translates playback position and scratching input into SD block requests and PCM sample addresses. Playback position is represented by a 40-bit address: 32 bits for the SD block and 8 bits for the sample index within that block (256 16-bit samples per block). A scratch offset is applied before selecting the block and sample.

SD reads have non-negligible latency (approximately 0.5 ms in our measurements), while playback consumes a new sample every 22.7 µs. To avoid gaps, each song controller caches the current, next, and previous blocks in BRAM and fetches missing blocks ahead of playback. The implementation uses four BRAM buffers, simplifying address-to-buffer selection without requiring a modulo-3 operation on the block address.

### Audio Processing Pipeline

The audio pipeline is built from independent processing modules with a shared streaming handshake: each stage asserts a valid output when its processed PCM sample is ready and sends a read-backward pulse when it consumes an input sample. This makes the stages composable without requiring all effects to finish in a single clock cycle.

The main processing blocks are:

- Playback-speed adjustment: A resampler connects an upsampler -> 63-tap FIR low-pass filter -> downsampler. Resampling factors and FIR coefficients are precomputed with SciPy and stored in BRAM, avoiding runtime coefficient generation.
- Three-band equalizer: Three 63-tap FIR filters split audio into bass (below ~482 Hz), midrange (~556–4016 Hz), and treble (above ~4589 Hz). Each band has an independently adjustable gain.
- Echo: A BRAM-backed feedback delay adds half the amplitude of a delayed sample to the current sample. The 200 ms delay stores 8,820 samples at 44.1 kHz.
- Two-track mixing: The independently processed track outputs are combined into the final PCM stream.

To meet timing, each 63-tap FIR computes its sum of products over multiple FPGA clock cycles rather than as one long combinational path.

### User Controls and Audio Output

Quadrature rotary decoders turn encoder movement into playback and effect adjustments. 600-pulse-per-revolution encoders provide fine-grained scratching control, while 20-pulse-per-revolution encoders control audio effects. Buttons and switches provide additional playback functions, including track navigation, cue points, and looping.

The mixed PCM stream is serialized by the I2S controller and sent to an external DAC, which produces the analog audio output.

### Hardware Testing

A separate UART test top level allows the audio modules to be tested without relying on live playback. It receives up to five seconds of PCM over UART, processes the samples in FPGA hardware, and returns the output over UART for comparison against software-generated reference audio.

## Authors

Created by Alan Duan and Eric Yee for our 6.2050 final project.