# WGF Loader (for Adore)
Adds support to TextureLoader for loading Weaver's v2025 sprites.

## Usage
Put `init.lua` somewhere in your project. You can also add this as a sub-module.

After requiring Adore, require this module.
```lua
-- 1.) Load Adore
local Adore = require "adore"
-- 2.) Require WgfLoader; it doesn't need to be put into a variable
require "path.to.wgfloader"
```

No other set-up is required. Get your assets like normal.
```lua
-- Somewhere else...
local TextureLoader = Loader.getCollection("TextureLoader")
local PLAYER_IMG = TextureLoader:get("assets/player.wgf")
```

## Platform Support
The importer only works on platforms with LuaJIT's `ffi` and `string.buffer` libraries.
You can work around this easily:
1. With a platform that has those libraries, run your project and load every `.wgf` file once.
2. Go to your save data directory and open the `.adore` folder.
3. Move the relevant items (or everything) into a `.adore` folder in your project folder.
4. Put the following code after requiring `WgfLoader` to avoid attempting to re-import:
```lua
local WgfLoaer = require "path.to.wgfloader"
WgfLoader.CACHE_OPTIONS.checkMode = "loadCacheWithoutCheck"
```

## License
This project is licensed under the terms of the [zlib license](./LICENSE).
A function (`normalizeParams`) was from the Love2D source code, which is
licensed under the zlib license.
