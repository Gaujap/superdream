# Models of the player's own 3DS games

Nothing here holds data of a game. These scripts read decrypted dumps (`.cci`) that the player made, and write folders that stay on the
player's PC, next to the saves. The title uses a folder when it is there, and its own models otherwise. Each has a choice in the pause menu.

| Folder in `%LOCALAPPDATA%\SuperdreamPort` | Made by | From |
|---|---|---|
| `Pokemon` | `pokemon.py --content CONTENT --out FOLDER [--hack LIST.species]` | Ultra Sun |
| `People` | `people.py` | Alpha Sapphire |
| `Audio` | `../audio.py GAME.cci` | Alpha Sapphire |

`CONTENT` is the generation named in `Packs/*/active.json`. The games are looked up in `SD_3DS` (`~/Games/3DS/Jeux` by default). Python
needs numpy, Pillow and numba. `gf.py` reads the formats of generation 7, `bch.py` those of generation 6, `rom3ds.py` the file system.

On the side of the title: `windows/Emerald/RealPokemon.swift`, `Companion.swift`, `RealPeople.swift`, `RealOpponent.swift`, `Sound.swift`.
