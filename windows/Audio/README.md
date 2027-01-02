# Music and cries of Alpha Sapphire

Two choices in the pause menu, **Music** and **Cries**, play the recordings of Pokémon Alpha Sapphire in place of the cartridge's own.
The recordings come from your own copy of the game:

    python windows/audio.py "Pokemon Alpha Sapphire.cci"

It needs a decrypted game file and writes about 190 MB to the folder `Audio` beside the saves. Without that folder nothing changes.
`SD_AUDIO` names another folder.

## How it works

[`GameSound.c`](GameSound.c) includes the cartridge core and wraps five of its functions, so nothing below `ios/` is changed. The
sound engine of the cartridge keeps running and keeps the time. In memory, one instruction of it is replaced by a breakpoint, where the
host silences the channels of replaced songs and cries and notes what the engine did. The audio thread follows these notes at the exact
sample. So fanfares, fades, the quiet moment during a cry, and the length and pitch of a cry are those of the original game. Recordings keep
their own speed during fast forward. A song without a recording plays as before.

The cry page of the Pokédex draws its wave from the engine's buffer. There the original cry stays in the buffer and only its output is off.

Emerald and Inclement Emerald 1.13 are known, by checksum. Any other game keeps its sound.

## Which piece replaces which

[`audio_songs.tsv`](../audio_songs.tsv) was made by measuring, not by ear. Every song was played by the cartridge and compared with every
piece of Alpha Sapphire: the strength of the twelve notes over time, for many speeds, keys and starting points. A pair counts when the
piece that fits best has the same key, starts at the same moment and keeps a steady speed. Less certain, though the names agree:
`UNDERWATER`, `CONTEST_LOBBY`, `CONTEST`, `CONTEST_RESULTS`, `ABNORMAL_WEATHER`, `EVOLUTION` and `MOVE_DELETED`.

Kept from the cartridge, because nothing fits: the Battle Frontier except its entrance and its leaders' battle, the Safari Zone, the Game
Corner, roulette, linked contests, contest winners, the awakening of a legend, `EVOLVED`, and the film before the title, which has other cuts.

[`audio_cries.tsv`](../audio_cries.tsv): the archive follows the National Dex with other forms in between. Length and sound of the cries fit
this order up to number 649, and no longer when it is moved by one. Later cries are not used.

Both tables hold a gain that makes a recording as loud as the original.

## Tests

`python windows/Audio/tests/build.py play.exe` builds a program that runs the cartridge without a picture, calls its sound functions from
a script and records the result. See the head of [`play.c`](tests/play.c). `SD_AUDIO_TEST=1`, `SD_AUDIO_RECORD=file.wav` and
`SD_AUDIO_LOG=file.txt` do the same in the program itself during a run with `--frames`.
