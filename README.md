# stadium-planner

Plans and places walls, defenses and units in Heaven's Stadium.

This repository is private, so the loader needs a GitHub token. Use a fine-grained token
limited to this repository with **Contents: Read-only**, saved as `stadium_token.txt` in the
executor's workspace folder. Never commit the token.

```lua
local token = readfile("stadium_token.txt"):gsub("%s+", "")
local r = request({
    Url = "https://api.github.com/repos/hari2789/stadium-planner/contents/stadium_planner.lua",
    Method = "GET",
    Headers = {
        Authorization = "Bearer " .. token,
        Accept = "application/vnd.github.raw+json",
        ["User-Agent"] = "stadium-planner",
    },
})
assert(r.StatusCode == 200, "GitHub answered " .. tostring(r.StatusCode))
loadstring(r.Body)()
```

Settings are in the `CONFIG` table near the top of `stadium_planner.lua`.
Right Ctrl hides or shows the window.
