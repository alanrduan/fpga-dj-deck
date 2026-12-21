"""Load a batch of PCM songs to an SD card and write a cue-point table."""
import argparse
import os
import struct
import subprocess as sp

from load_song import BLOCK_SIZE, diskutil_device, load_song

# [song_id:8][start:32][cue0:32][cue1:32][cue2:32][cue3:32][end:32]
ENTRY_SIZE = 25  # bytes
MAX_SONGS = BLOCK_SIZE // ENTRY_SIZE  # 20 songs in one 512-byte block


def parse_cues(specs):
    """Parse repeated --cues 'filename.pcm:offset0,offset1,...' options."""
    cue_offsets = {}
    for spec in specs:
        if ":" not in spec:
            raise ValueError(f"Invalid --cues {spec!r}; expected SONG.pcm:OFFSET[,OFFSET...]")
        filename, offset_list = spec.split(":", 1)
        if not filename or not offset_list:
            raise ValueError(f"Invalid --cues {spec!r}")
        if filename in cue_offsets:
            raise ValueError(f"Cue points specified twice for {filename!r}")
        offsets = [int(x.strip()) for x in offset_list.split(",")]
        if not 1 <= len(offsets) <= 4 or any(x < 0 for x in offsets):
            raise ValueError(f"{filename}: provide 1–4 nonnegative block offsets")
        cue_offsets[filename] = offsets
    return cue_offsets


def load_batch(song_folder, disk, cue_offsets=None):
    """Write PCM files contiguously starting at SD block 1.

    cue_offsets maps filenames to up to four offsets, measured in 512-byte
    SD blocks from the beginning of that song. Missing offsets default to 0.
    """
    cue_offsets = cue_offsets or {}
    songs = sorted(
        name for name in os.listdir(song_folder)
        if name.lower().endswith(".pcm")
        and os.path.isfile(os.path.join(song_folder, name))
    )
    if len(songs) > MAX_SONGS:
        raise ValueError(f"At most {MAX_SONGS} songs fit in one mapping block")
    unknown = set(cue_offsets) - set(songs)
    if unknown:
        raise ValueError(f"Cue points supplied for unknown songs: {sorted(unknown)}")

    # Validate every cue before writing anything to the SD card.
    planned = []
    address_offset = 1
    for song_id, filename in enumerate(songs):
        path = os.path.join(song_folder, filename)
        size = os.path.getsize(path)
        num_blocks = (size + BLOCK_SIZE - 1) // BLOCK_SIZE
        if num_blocks == 0:
            raise ValueError(f"Cannot load empty PCM file: {filename}")

        offsets = cue_offsets.get(filename, [])
        if len(offsets) > 4 or any(not 0 <= x < num_blocks for x in offsets):
            raise ValueError(
                f"{filename}: cues must be at most four block offsets "
                f"in the range 0..{num_blocks - 1}"
            )

        start = address_offset
        end = start + num_blocks  # Exclusive end block
        if end > 0xFFFFFFFF:
            raise ValueError("Song addresses exceed the 32-bit field")

        # Store absolute SD block addresses, not the relative offsets.
        cues = [start + offset for offset in offsets + [0] * (4 - len(offsets))]
        planned.append((song_id, filename, start, cues, end))
        address_offset = end

    song_mapping = {}
    for song_id, filename, start, cues, end in planned:
        actual_start, actual_end = load_song(
            os.path.join(song_folder, filename), disk, start
        )
        if (actual_start, actual_end) != (start, end):
            raise RuntimeError(f"Unexpected block range returned for {filename}")
        song_mapping[filename] = (song_id, start, cues, end)
    return song_mapping


def save_song_mapping(song_mapping, output_file):
    """Save readable song IDs, SD block ranges, and absolute cue addresses."""
    with open(output_file, "w") as f:
        for filename, (song_id, start, cues, end) in song_mapping.items():
            f.write(
                f"{song_id}: {filename}: {start} - {end} (exclusive); "
                f"cues: {', '.join(map(str, cues))}\n"
            )


def save_song_mapping_bin(song_mapping, output_file):
    """Write a 512-byte table:

    [song_id:8][start:32][cue0:32][cue1:32][cue2:32][cue3:32][end:32]
    All 32-bit addresses are absolute SD block addresses, little-endian.
    Unspecified cue points default to the song start address.
    """
    table = bytearray()
    for song_id, start, cues, end in song_mapping.values():
        table.extend(struct.pack("<B6I", song_id, start, *cues, end))
    if len(table) > BLOCK_SIZE:
        raise ValueError("Song mapping exceeds one SD block")
    table.extend(b"\xFF" * (BLOCK_SIZE - len(table)))
    with open(output_file, "wb") as f:
        f.write(table)


def write_mapping_to_sd(mapping_file, disk):
    """Write song table to SD block 0 and verify readback."""
    sp.run([
        "sudo", "dd",
        f"if={mapping_file}", f"of={disk}", f"bs={BLOCK_SIZE}",
        "seek=0", "count=1", "conv=notrunc",
    ], check=True)
    actual = sp.run([
        "sudo", "dd", f"if={disk}", f"bs={BLOCK_SIZE}",
        "skip=0", "count=1",
    ], check=True, capture_output=True).stdout
    with open(mapping_file, "rb") as f:
        expected = f.read()
    if actual != expected:
        raise RuntimeError("Song table readback does not match song_mapping.bin")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Load PCM songs and a cue-point table to raw SD")
    parser.add_argument("song_folder")
    parser.add_argument("disk", help="Raw SD device, e.g. /dev/rdisk6")
    parser.add_argument(
        "--cues", action="append", default=[], metavar="SONG:O0,O1,O2,O3",
        help="Optional block offsets from the song start; repeat per song",
    )
    args = parser.parse_args()
    cue_offsets = parse_cues(args.cues)

    # load_batch validates filenames, cue offsets, and song sizes before writing.
    device = diskutil_device(args.disk)
    sp.run(["diskutil", "unmountDisk", device], check=True)
    try:
        song_mapping = load_batch(args.song_folder, args.disk, cue_offsets)
        save_song_mapping(song_mapping, "song_mapping.txt")
        save_song_mapping_bin(song_mapping, "song_mapping.bin")
        write_mapping_to_sd("song_mapping.bin", args.disk)
        print(f"Loaded {len(song_mapping)} songs; song table verified at SD block 0.")
    finally:
        sp.run(["diskutil", "eject", device], check=True)