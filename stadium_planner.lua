--!nocheck
--[[ HEAVEN'S STADIUM AUTO-PLANNER (Anime Adventures, Heavens Arena)
     Execute it, then use the switches in the window.
     Auto defense   places walls and defenses, then rebuilds broken walls between waves
     Auto units     places your equipped units in one tight group in front of the base,
                    beside the enemy path. This spends Yen. It never sells.
     Auto upgrade   upgrades the units you have placed, best damage per Yen first. Spends Yen.
     Anti AFK       always on from the moment you execute, no switch.
     Switching off stops; whatever is already placed stays.
     The window starts hidden: Left Alt or the shield icon on screen shows and hides it. ]]

local CONFIG = {
    WINDOW_KEY = Enum.KeyCode.LeftAlt, -- hide / show the window
    ICON_SCALE = 1.3,             -- size of the on-screen icon (1 = WindUI's normal size)
    START_HIDDEN = true,          -- keep the window hidden until you open it
    LOAD_WAIT = 120,              -- seconds to wait for the match to finish loading
    PLACE_WALLS = true,
    PLACE_DEFENSES = true,
    LONGER_ROUTE = true,          -- use spare walls inside the funnel to make enemies walk further
    OUTER_FUNNEL = true,          -- use spare walls outside the entrance to make all lanes meet further out
    KEEP_FOR_REPAIRS = 1,         -- free walls held back from the outer funnel
    KEEP_SPARE_WALLS = 2,         -- walls held back from that, for repairs
    MIN_GAIN = 8,                 -- an extra wall must add at least this many studs of walking
    MINE_WORTH = 8,               -- studs of walking one already placed mine on the route is worth
    ENTRANCES_TO_TRY = 8,         -- entrances compared by how long their route can get
    BEAM = 8,                     -- wall combinations kept while searching (higher = slower, better)
    REBUILD_WALLS = true,         -- keep running and replace broken walls between waves
    BUY_WALLS = true,             -- pay for walls with Yen once the free ones run out (also a switch in the window)
    WALL_KEEP_YEN = 0,            -- never go below this much Yen when paying for walls
    WALL_MAX_PRICE = math.huge,   -- never pay more than this for one wall (each one costs more than the last)
    TEAM_USES_SCRIPT = false,     -- true if teammates run this too: splits the walls between you
    TEAM_WAIT = 6,                -- seconds to wait for teammates to fill walls you can't afford
    SERVER_WAIT = 6,              -- seconds to wait for an answer from the server
    PLAN_TIME = 15,               -- seconds of planning before it goes with the best found so far
    REPAIR_WAIT = 8,              -- seconds a broken wall waits for the field to clear before it's replaced anyway
    WALL_PATIENCE = 4,            -- seconds to keep asking for a refused wall before trying another way
    ACTION_DELAY = 0.35,          -- pause between placements
    RING_MIN = 28,                -- closest / furthest a wall may be from the base (studs)
    RING_MAX = 72,
    RING_IDEAL = 48,
    KILL_RADIUS = 50,             -- how far from the base your units can roughly shoot
    OCCUPIED_COST = 0,
    MIN_GAP_CELLS = 4,            -- entrance is at least this many 2-stud cells wide
    RINGS_TO_SCORE = 6,
    GUM_SPACING = 24,             -- studs of walking to keep between gumballs along the enemy path
    FALLBACK_SPOTS = 25,          -- next-best spots kept per defense
    UNIT_COPIES = 99,             -- most copies of each unit to place (the game's own limit still applies)
    UNIT_RING = 15.4,             -- units stay within this many studs of the base (the "UNIT PLACEMENT" ring)
    UNIT_PATH_GAP = 3,            -- studs units keep away from the enemy path
    UNIT_KEEP_YEN = 0,            -- never go below this much Yen when placing units
    UPGRADE_KEEP_YEN = 0,         -- never go below this much Yen when upgrading units
    UPGRADE_WALL_RESERVE = 20000, -- with no free walls left, upgrades leave the next wall's price alone, up to this much
    FARM_WAVES = 8,               -- farm upgrades that pay for themselves within this many waves go first
    -- Placement order. Decoys first: mines like to sit where decoys hold a crowd,
    -- and cannons push best over mines.
    ORDER = { "arena_barricade", "arena_mine", "arena_gum_cannon", "arena_air_cannon", "arena_lighthouse" },
}

-- ===================== PLANNER (pure maths, no Roblox calls) =====================
-- Cells are 2 studs, relative to the base centre. Cell (cx,cz) covers [cx*2,cx*2+2].
local Core = {}
Core.late = function() return false end -- true once planning has taken long enough: use the best so far
Core.yield = function() end -- replaced by the live part so long planning doesn't freeze the game
local H = 100 -- half size in cells (+-200 studs, reaches every spawn door)
local N = H * 2
local floor, abs, sqrt, huge = math.floor, math.abs, math.sqrt, math.huge
Core.H, Core.N = H, N

local function idx(cx, cz) return (cx + H) * N + cz + H + 1 end
local function uncell(i) i -= 1; return i // N - H, i % N - H end
local function inside(cx, cz) return cx >= -H and cx < H and cz >= -H and cz < H end
Core.idx, Core.uncell = idx, uncell
local function pause() Core.yield() end

function Core.parseRects(text)
    local out = {}
    for a, b, c, d in string.gmatch(text or "", "([^,;]+),([^,;]+),([^,;]+),([^,;]+)") do
        table.insert(out, { tonumber(a), tonumber(b), tonumber(c), tonumber(d) })
    end
    return out
end

function Core.newBlocked(ox, oz, ...)
    local blocked = table.create(N * N, false)
    for _, rects in ipairs({ ... }) do
        for _, r in ipairs(rects) do
            for cx = floor((r[1] - ox) / 2 + 0.05), math.ceil((r[3] - ox) / 2 - 0.05) - 1 do
                for cz = floor((r[2] - oz) / 2 + 0.05), math.ceil((r[4] - oz) / 2 - 0.05) - 1 do
                    if inside(cx, cz) then blocked[idx(cx, cz)] = true end
                end
            end
        end
    end
    return blocked
end

-- Walking distance to the base from every cell (diagonals may not cut corners).
function Core.distances(blocked)
    local dist = table.create(N * N, huge)
    -- 15 lists, one per distance still within reach (a step costs 10 or 14), reused in turn.
    local lists, sizes = {}, {}
    for b = 1, 15 do lists[b], sizes[b] = {}, 0 end
    local pending = 0
    for cx = -4, 3 do
        for cz = -4, 3 do
            local i = idx(cx, cz)
            if not blocked[i] then
                dist[i] = 0
                pending += 1
                lists[1][pending] = i
            end
        end
    end
    sizes[1] = pending
    local d = 0
    while pending > 0 do
        local slot = d % 15 + 1
        local q, near, far = lists[slot], (d + 10) % 15 + 1, (d + 14) % 15 + 1
        local nearList, farList, nearSize, farSize = lists[near], lists[far], sizes[near], sizes[far]
        local before = nearSize + farSize
        local d10, d14 = d + 10, d + 14
        for k = 1, sizes[slot] do
            local i = q[k]
            if dist[i] == d then
                local row = (i - 1) % N
                if i > N and i <= N * N - N and row > 0 and row < N - 1 then
                    local jw, je = i - N, i + N
                    local w, e, s, n = not blocked[jw], not blocked[je], not blocked[i - 1], not blocked[i + 1]
                    if w and d10 < dist[jw] then dist[jw] = d10; nearSize += 1; nearList[nearSize] = jw end
                    if e and d10 < dist[je] then dist[je] = d10; nearSize += 1; nearList[nearSize] = je end
                    if s then
                        if d10 < dist[i - 1] then dist[i - 1] = d10; nearSize += 1; nearList[nearSize] = i - 1 end
                        if w and d14 < dist[jw - 1] and not blocked[jw - 1] then dist[jw - 1] = d14; farSize += 1; farList[farSize] = jw - 1 end
                        if e and d14 < dist[je - 1] and not blocked[je - 1] then dist[je - 1] = d14; farSize += 1; farList[farSize] = je - 1 end
                    end
                    if n then
                        if d10 < dist[i + 1] then dist[i + 1] = d10; nearSize += 1; nearList[nearSize] = i + 1 end
                        if w and d14 < dist[jw + 1] and not blocked[jw + 1] then dist[jw + 1] = d14; farSize += 1; farList[farSize] = jw + 1 end
                        if e and d14 < dist[je + 1] and not blocked[je + 1] then dist[je + 1] = d14; farSize += 1; farList[farSize] = je + 1 end
                    end
                end
            end
        end
        pending += nearSize + farSize - before - sizes[slot]
        sizes[near], sizes[far], sizes[slot] = nearSize, farSize, 0
        d += 1
    end
    return dist
end

local function freeCellNear(blocked, dist, cx, cz)
    for r = 0, 6 do
        for dx = -r, r do
            for dz = -r, r do
                local x, z = cx + dx, cz + dz
                if inside(x, z) and not blocked[idx(x, z)] and (not dist or dist[idx(x, z)] < huge) then
                    return idx(x, z)
                end
            end
        end
    end
    return nil
end

-- Follow one enemy from a door to the base; returns the list of cells.
function Core.trace(blocked, dist, start)
    local path, i = { start }, start
    while dist[i] > 0 do
        local best, bestScore = nil, huge
        for dx = -1, 1 do
            for dz = -1, 1 do
                if dx ~= 0 or dz ~= 0 then
                    local cx, cz = uncell(i)
                    if inside(cx + dx, cz + dz) then
                        local j = i + dx * N + dz
                        local diagonal = dx ~= 0 and dz ~= 0
                        if not blocked[j] and not (diagonal and (blocked[i + dx * N] or blocked[i + dz])) then
                            local s = dist[j] + (diagonal and 14 or 10)
                            if s < bestScore then best, bestScore = j, s end
                        end
                    end
                end
            end
        end
        if not best or dist[best] >= dist[i] then return nil end
        i = best
        table.insert(path, i)
    end
    return path
end

function Core.doorCells(blocked, dist, doors, ox, oz)
    local out, unreachable = {}, 0
    for _, d in ipairs(doors) do
        local i = freeCellNear(blocked, nil, floor((d[1] - ox) / 2), floor((d[2] - oz) / 2))
        if i and dist[i] < huge then table.insert(out, i) else unreachable += 1 end
    end
    return out, unreachable
end

-- ---- cheapest ring of walls ----
-- A barrier encloses the base when it crosses a line running out from the base an
-- odd number of times. So: cheapest closed loop through walls (cost 1) and existing
-- cover / team walls (free) with odd crossings. Leaving one wall of it out is the entrance.
local function crosses(ax, az, bx, bz)
    if (ax == -1 and bx == 0) or (ax == 0 and bx == -1) then
        return math.min(az, bz) >= 0 and 1 or 0
    end
    return 0
end

function Core.findRings(blocked, cands, cfg)
    local R = 54
    local compOf, compLab, comps = {}, {}, {}
    for cx = -R, R do
        for cz = -R, R do
            local i = idx(cx, cz)
            if blocked[i] and not compOf[i] then
                local id = #comps + 1
                local comp = { cells = { { cx, cz } } }
                comps[id] = comp
                compOf[i], compLab[i] = id, 0
                local k = 1
                while k <= #comp.cells do
                    local c = comp.cells[k]
                    k += 1
                    local lab = compLab[idx(c[1], c[2])]
                    for dx = -1, 1 do
                        for dz = -1, 1 do
                            local x, z = c[1] + dx, c[2] + dz
                            if abs(x) <= R and abs(z) <= R then
                                local j = idx(x, z)
                                if blocked[j] then
                                    local l = bit32.bxor(lab, crosses(c[1], c[2], x, z))
                                    if not compOf[j] then
                                        compOf[j], compLab[j] = id, l
                                        table.insert(comp.cells, { x, z })
                                    elseif compLab[j] ~= l then
                                        comp.closed = true
                                    end
                                end
                            end
                        end
                    end
                end
                if comp.closed then return {}, "closed" end
            end
        end
    end
    pause()

    local C = #comps
    local nodes, cellCands = {}, {}
    for c = 1, C do nodes[c] = { cost = 0, cells = comps[c].cells, edges = {} } end
    for _, cand in ipairs(cands) do
        local mx, mz = 0, 0
        for _, c in ipairs(cand.cells) do mx += c[1] * 2 + 1; mz += c[2] * 2 + 1 end
        mx /= #cand.cells; mz /= #cand.cells
        local r = sqrt(mx * mx + mz * mz)
        if r >= cfg.RING_MIN and r <= cfg.RING_MAX then
            local id = #nodes + 1
            nodes[id] = { cost = 1 + 0.004 * abs(r - cfg.RING_IDEAL) / 8 + (cand.gapOnly and cfg.OCCUPIED_COST or 0), cells = cand.cells, cand = cand, edges = {} }
            local lab, prev = 0, nil
            for _, c in ipairs(cand.cells) do
                if prev then lab = bit32.bxor(lab, crosses(prev[1], prev[2], c[1], c[2])) end
                prev = c
                local i = idx(c[1], c[2])
                cellCands[i] = cellCands[i] or {}
                table.insert(cellCands[i], { id, lab })
            end
        end
    end
    local starts = {}
    for id, node in ipairs(nodes) do
        local onLine = false
        for _, c in ipairs(node.cells) do
            if (c[1] == 0 or c[1] == -1) and c[2] >= 0 then onLine = true; break end
        end
        if onLine then table.insert(starts, id) end
        if node.cand then
            for _, c in ipairs(node.cells) do
                local myLab = 0
                for _, e in ipairs(cellCands[idx(c[1], c[2])]) do if e[1] == id then myLab = e[2] end end
                for dx = -1, 1 do
                    for dz = -1, 1 do
                        local x, z = c[1] + dx, c[2] + dz
                        local j = idx(x, z)
                        local p = bit32.bxor(myLab, crosses(c[1], c[2], x, z))
                        if compOf[j] then
                            local q = bit32.bxor(p, compLab[j])
                            node.edges[compOf[j] * 2 + q] = true
                            nodes[compOf[j]].edges[id * 2 + q] = true
                        end
                        if cellCands[j] then
                            for _, e in ipairs(cellCands[j]) do
                                if e[1] ~= id then node.edges[e[1] * 2 + bit32.bxor(p, e[2])] = true end
                            end
                        end
                    end
                end
            end
        end
        if id % 60 == 0 then pause() end
    end

    local best, rings = huge, {}
    for _, s in ipairs(starts) do
        -- Binary-heap Dijkstra from (s, even) to (s, odd).
        local dist, prev = { [s * 2] = 0 }, {}
        local heap = { { 0, s * 2 } }
        local goal = s * 2 + 1
        while #heap > 0 do
            local top = heap[1]
            local last = table.remove(heap)
            if #heap > 0 then
                local k, n = 1, #heap
                while true do
                    local c = k * 2
                    if c > n then break end
                    if c < n and heap[c + 1][1] < heap[c][1] then c += 1 end
                    if heap[c][1] >= last[1] then break end
                    heap[k] = heap[c]
                    k = c
                end
                heap[k] = last
            end
            local d, st = top[1], top[2]
            if d > best + 1.05 then break end
            if d <= dist[st] then
                if st == goal then break end
                local par = st % 2
                for e in pairs(nodes[st // 2].edges) do
                    local to = e // 2
                    local ns = to * 2 + bit32.bxor(par, e % 2)
                    local nd = d + nodes[to].cost
                    if nd < (dist[ns] or huge) then
                        dist[ns], prev[ns] = nd, st
                        local k = #heap + 1
                        local item = { nd, ns }
                        while k > 1 and heap[k // 2][1] > nd do
                            heap[k] = heap[k // 2]
                            k //= 2
                        end
                        heap[k] = item
                    end
                end
            end
        end
        if dist[goal] and dist[goal] <= best + 1.05 then
            best = math.min(best, dist[goal])
            local ring, st, names = { cost = dist[goal], walls = {} }, goal, {}
            local seen = {}
            while st do
                local node = nodes[st // 2]
                if node.cand and not seen[node] then
                    seen[node] = true
                    table.insert(ring.walls, node.cand)
                    table.insert(names, node.cand.key)
                end
                st = prev[st]
            end
            table.sort(names)
            ring.key = table.concat(names, "|")
            rings[ring.key] = ring
        end
        pause()
    end
    local list = {}
    for _, r in pairs(rings) do if r.cost <= best + 1.05 then table.insert(list, r) end end
    table.sort(list, function(a, b) return a.cost == b.cost and a.key < b.key or a.cost < b.cost end)
    return list
end

local function withWalls(blocked, walls, skip)
    local b = table.clone(blocked)
    for _, w in ipairs(walls) do
        if w ~= skip then for _, c in ipairs(w.cells) do b[idx(c[1], c[2])] = true end end
    end
    return b
end
Core.withWalls = withWalls

-- state: blocked, cands{key,along,gx,gz,cells}, doors, ox, oz, units{x,z,dps,range} (relative)
function Core.planWalls(state, cfg)
    local rings, why = Core.findRings(state.blocked, state.cands, cfg)
    if why then return nil, why end
    local totalDps = 0
    for _, u in ipairs(state.units) do totalDps += u.dps end
    local best
    local options = {}
    -- A finished funnel only lacks its entrance: never spend walls moving it.
    local fewest = rings[1] and #rings[1].walls or 0
    local complete = fewest == 1
    -- Rebuilding: look at rings that keep the current entrance first, because the
    -- mines and cannons are already aimed at it.
    if state.keepGap then
        local with, without = {}, {}
        for _, ring in ipairs(rings) do
            local has = false
            for _, w in ipairs(ring.walls) do if w.key == state.keepGap then has = true end end
            table.insert(has and with or without, ring)
        end
        for _, ring in ipairs(without) do table.insert(with, ring) end
        rings = with
    end
    for r = 1, math.min(#rings, cfg.RINGS_TO_SCORE) do
        if best and Core.late() then break end
        local ring = rings[r]
        -- Gap-only spots have a unit in the way: fine as the entrance, not as a wall.
        local gapOnly = 0
        for _, w in ipairs(ring.walls) do if w.gapOnly then gapOnly += 1 end end
        -- With every wall in place nobody may get through, or the ring leaks.
        local sealedBlocked = withWalls(state.blocked, ring.walls)
        local reach = Core.doorCells(sealedBlocked, Core.distances(sealedBlocked), state.doors, state.ox, state.oz)
        pause()
        if #reach == 0 and (gapOnly <= 1 or cfg.PARTIAL) and not (complete and #ring.walls > 1) then
            for _, gap in ipairs(ring.walls) do
                if #gap.cells >= cfg.MIN_GAP_CELLS and (gapOnly == 0 or gap.gapOnly) then
                    local b = withWalls(state.blocked, ring.walls, gap)
                    local dist = Core.distances(b)
                    local starts, lost = Core.doorCells(b, dist, state.doors, state.ox, state.oz)
                    if lost == 0 then
                        local kill = 0
                        for _, s in ipairs(starts) do
                            for _, i in ipairs(Core.trace(b, dist, s) or {}) do
                                local cx, cz = uncell(i)
                                if cx * cx + cz * cz <= (cfg.KILL_RADIUS / 2) ^ 2 then kill += 2 end
                            end
                        end
                        kill /= #starts
                        local gx, gz = 0, 0
                        for _, c in ipairs(gap.cells) do gx += c[1] * 2 + 1; gz += c[2] * 2 + 1 end
                        gx /= #gap.cells; gz /= #gap.cells
                        local near = 0
                        for _, u in ipairs(state.units) do
                            if (u.x - gx) ^ 2 + (u.z - gz) ^ 2 <= u.range ^ 2 then near += u.dps end
                        end
                        local score = kill + (totalDps > 0 and 40 * near / totalDps or 0) - 30 * (#ring.walls - fewest)
                        if gap.key == state.keepGap then score += 1000 end
                        do
                            local walls = {}
                            for _, w in ipairs(ring.walls) do if w ~= gap then table.insert(walls, w) end end
                            local option = { score = score, gap = gap, walls = walls, blocked = b, dist = dist, killPath = kill, gapX = gx, gapZ = gz }
                            table.insert(options, option)
                            if not best or score > best.score then best = option end
                        end
                    end
                    pause()
                end
            end
        end
    end
    if not best then
        local solid = {}
        for _, c in ipairs(state.cands) do if not c.gapOnly then table.insert(solid, c) end end
        if #solid < #state.cands then
            local again = table.clone(state)
            again.cands = solid
            local plan, reason = Core.planWalls(again, cfg)
            if plan or cfg.RELAXED then
                if plan or cfg.PARTIAL then return plan, reason end
            end
        end
        -- Nothing fits the usual limits: look wider, then accept a ring with some spots still occupied.
        if (not cfg.RELAXED or not cfg.PARTIAL) and not Core.late() then
            local looser = table.clone(cfg)
            looser.PARTIAL = cfg.RELAXED
            looser.RELAXED = true
            looser.RING_MIN, looser.RING_MAX = math.min(cfg.RING_MIN, 18), math.max(cfg.RING_MAX, 92)
            looser.RINGS_TO_SCORE, looser.OCCUPIED_COST = 24, 2
            return Core.planWalls(state, looser)
        end
        return nil, "none"
    end
    -- Spare walls left over? Then prefer the entrance whose route can be made longest.
    if (state.stock or 0) > 0 and not state.keepGap then
        table.sort(options, function(a, b)
            return a.score == b.score and a.gap.key < b.gap.key or a.score > b.score
        end)
        local quick = table.clone(cfg)
        quick.BEAM = 3
        for k = 1, math.min(#options, cfg.ENTRANCES_TO_TRY) do
            if Core.late() then break end
            local o = options[k]
            local extra, before, after = Core.planMaze(o.blocked, o.gap, state.cands, {}, math.min(state.stock - #o.walls, 4), quick)
            if #extra > 0 then o.score += after.value - before.value end
            if o.score > best.score then best = o end
            pause()
        end
    end
    return best
end

-- Open cells of a wall spot, ignoring units standing on it.
function Core.openRun(blocked, along, gx, gz)
    local best, run = {}, {}
    for k = 0, 7 do
        local cx, cz = gx * 4 + (along == "x" and k or 0), gz * 4 + (along == "z" and k or 0)
        if inside(cx, cz) and not blocked[idx(cx, cz)] then
            table.insert(run, { cx, cz })
        else
            if #run > #best then best = run end
            run = {}
        end
    end
    return #run > #best and run or best
end

-- Does everything still come through the gap and nowhere else?
function Core.checkFunnel(blocked, gap, doors, ox, oz)
    local open = #(Core.doorCells(blocked, Core.distances(blocked), doors, ox, oz))
    local b = withWalls(blocked, { gap })
    local leaking = #(Core.doorCells(b, Core.distances(b), doors, ox, oz))
    return open, leaking
end

-- ---- longer route ----
-- Uses spare walls inside the funnel to make enemies walk further, without ever
-- closing the way in. Only walls standing on the current route can change it, so
-- those are the ones tried; several combinations are kept, because one wall alone
-- is often just sidestepped while two force a real detour.
function Core.innerRoute(blocked, gap, placed, cfg)
    local b = withWalls(blocked, { gap })
    local dist = Core.distances(b)
    local start = nil
    for _, c in ipairs(gap.cells) do
        for _, j in ipairs({ idx(c[1] - 1, c[2]), idx(c[1] + 1, c[2]), idx(c[1], c[2] - 1), idx(c[1], c[2] + 1) }) do
            if dist[j] < huge and (not start or dist[j] < dist[start]) then start = j end
        end
    end
    local path = start and Core.trace(b, dist, start)
    if not path then return nil end
    local route = { path = path, length = dist[start] / 5, value = 0 }
    local met = {}
    local px, pz = uncell(path[1])
    for _, i in ipairs(path) do
        local cx, cz = uncell(i)
        local step = 2 * sqrt((cx - px) ^ 2 + (cz - pz) ^ 2)
        px, pz = cx, cz
        local x, z = cx * 2 + 1, cz * 2 + 1
        -- Walking out of your units' reach is worth less.
        route.value += step * (x * x + z * z <= cfg.KILL_RADIUS ^ 2 and 1 or 0.4)
        for n, d in ipairs(placed) do
            if d.kind == "arena_mine" and not met[n] and (d.x - x) ^ 2 + (d.z - z) ^ 2 <= 25 then
                met[n] = true
                route.value += cfg.MINE_WORTH -- don't lead enemies away from mines already down
            end
        end
    end
    return route
end

-- Can something two cells wide (brutes, bosses) still get from the gap to the base?
function Core.roomy(blocked, gap)
    local fat = table.clone(blocked)
    for cx = -60, 59 do
        for cz = -60, 59 do
            local i = idx(cx, cz)
            fat[i] = blocked[i] or blocked[i + 1] or blocked[i + N] or blocked[i + N + 1]
        end
    end
    local dist = Core.distances(fat)
    for _, c in ipairs(gap.cells) do if dist[idx(c[1], c[2])] < huge then return true end end
    return false
end

function Core.planMaze(blocked, gap, cands, placed, budget, cfg)
    local base = Core.innerRoute(blocked, gap, placed, cfg)
    if not base or budget <= 0 then return {}, base, base end
    local gapCell, at = {}, {}
    for _, c in ipairs(gap.cells) do gapCell[idx(c[1], c[2])] = true end
    for _, cand in ipairs(cands) do
        local ok = not cand.gapOnly
        for _, c in ipairs(cand.cells) do if gapCell[idx(c[1], c[2])] then ok = false end end
        if ok then
            for _, c in ipairs(cand.cells) do
                local i = idx(c[1], c[2])
                at[i] = at[i] or {}
                table.insert(at[i], cand)
            end
        end
    end
    local beam, all, seen = { { walls = {}, key = "", blocked = blocked, route = base } }, {}, {}
    for _ = 1, budget do
        if Core.late() then break end
        local nextBeam = {}
        for _, state in ipairs(beam) do
            local tried = {}
            for _, i in ipairs(state.route.path) do
                for _, cand in ipairs(at[i] or {}) do
                    if not tried[cand.key] then
                        tried[cand.key] = true
                        local keys, walls = { cand.key }, { cand }
                        for _, w in ipairs(state.walls) do table.insert(keys, w.key); table.insert(walls, w) end
                        table.sort(keys)
                        local key = table.concat(keys, "|")
                        if not seen[key] then
                            seen[key] = true
                            local b = withWalls(state.blocked, { cand })
                            local route = Core.innerRoute(b, gap, placed, cfg)
                            if route then
                                local new = { walls = walls, key = key, blocked = b, route = route,
                                    score = route.value - cfg.MIN_GAIN * #walls }
                                table.insert(nextBeam, new)
                            end
                            pause()
                        end
                    end
                end
            end
        end
        table.sort(nextBeam, function(a, b) return a.score == b.score and a.key < b.key or a.score > b.score end)
        beam = {}
        for k = 1, math.min(#nextBeam, cfg.BEAM) do
            beam[k] = nextBeam[k]
            table.insert(all, nextBeam[k])
        end
        if #beam == 0 then break end
    end
    table.sort(all, function(a, b) return a.score == b.score and a.key < b.key or a.score > b.score end)
    local mustFit = Core.roomy(blocked, gap)
    for _, state in ipairs(all) do
        if state.score <= base.value then break end
        if not mustFit or Core.roomy(state.blocked, gap) then return state.walls, base, state.route end
        pause()
    end
    return {}, base, base
end

-- ---- outer funnel ----
-- Walls outside the entrance that make every enemy lane join up further out, so they all
-- walk the last stretch together. It's a second ring that has to pass outside the entrance;
-- leaving one wall of it out is where the lanes now meet.

-- How far out from the base do all lanes walk together (never more than 8 studs apart)?
function Core.joined(blocked, dist, placed, doors, ox, oz, cfg)
    local starts, lost = Core.doorCells(blocked, dist, doors, ox, oz)
    if lost > 0 or #starts == 0 then return nil end
    local paths, at, known = {}, {}, {}
    for _, s in ipairs(starts) do
        if not known[s] then
            known[s] = true
            local path = Core.trace(blocked, dist, s)
            if not path then return nil end
            table.insert(paths, path)
            table.insert(at, #path)
        end
    end
    local out, met, far = { length = 0, value = 0 }, {}, 0
    while true do
        local x1, z1, x2, z2 = huge, huge, -huge, -huge
        for n, path in ipairs(paths) do
            while at[n] > 1 and dist[path[at[n]]] < far do at[n] -= 1 end
            local cx, cz = uncell(path[at[n]])
            x1, z1, x2, z2 = math.min(x1, cx), math.min(z1, cz), math.max(x2, cx), math.max(z2, cz)
            if at[n] == 1 then return out end
        end
        if math.max(x2 - x1, z2 - z1) > 4 then return out end
        local x, z = x1 + x2 + 1, z1 + z2 + 1
        out.length = far / 5
        out.value += 2 * (x * x + z * z <= (cfg.KILL_RADIUS + 10) ^ 2 and 1 or 0.3)
        for n, d in ipairs(placed) do
            if d.kind == "arena_mine" and not met[n] and (d.x - x) ^ 2 + (d.z - z) ^ 2 <= 25 then
                met[n] = true
                out.value += cfg.MINE_WORTH
            end
        end
        far += 10
    end
end

function Core.planOuter(blocked, gap, cands, placed, doors, ox, oz, budget, cfg)
    local start = Core.joined(blocked, Core.distances(blocked), placed, doors, ox, oz, cfg)
    if not start or budget <= 0 then return {}, start, start end
    local indoors = Core.distances(withWalls(blocked, { gap }))
    local gapCell, gx, gz = {}, 0, 0
    for _, c in ipairs(gap.cells) do
        gapCell[idx(c[1], c[2])] = true
        gx += (c[1] * 2 + 1) / #gap.cells
        gz += (c[2] * 2 + 1) / #gap.cells
    end
    local usable = {}
    for _, cand in ipairs(cands) do
        local ok, near = not cand.gapOnly, huge
        for _, c in ipairs(cand.cells) do
            local i = idx(c[1], c[2])
            if gapCell[i] or indoors[i] < huge then ok = false end
            near = math.min(near, sqrt((c[1] * 2 + 1 - gx) ^ 2 + (c[2] * 2 + 1 - gz) ^ 2))
        end
        if ok then table.insert(usable, { near = near, cand = cand }) end
    end
    local wide = table.clone(cfg)
    wide.RING_MIN, wide.RING_MAX, wide.OCCUPIED_COST = 16, 90, 0
    local mustFit = Core.roomy(blocked, gap)
    local seen, options = {}, {}
    for _, away in ipairs({ 6, 12, 18, 24, 32, 40 }) do
        if Core.late() then break end
        local list = {}
        for _, u in ipairs(usable) do if u.near >= away then table.insert(list, u.cand) end end
        local rings = Core.findRings(blocked, list, wide)
        pause()
        for r = 1, math.min(#rings, 8) do
            local ring = rings[r]
            if not seen[ring.key] and #ring.walls - 1 <= budget then
                seen[ring.key] = true
                for _, meet in ipairs(ring.walls) do
                    if #meet.cells >= cfg.MIN_GAP_CELLS then
                        local b = withWalls(blocked, ring.walls, meet)
                        local shut = withWalls(b, { meet })
                        local route = #ring.walls > 1 and Core.joined(b, Core.distances(b), placed, doors, ox, oz, cfg)
                        if route and route.value - cfg.MIN_GAIN * (#ring.walls - 1) > start.value
                            and #(Core.doorCells(shut, Core.distances(shut), doors, ox, oz)) == 0 then
                            local walls = {}
                            for _, w in ipairs(ring.walls) do if w ~= meet then table.insert(walls, w) end end
                            table.insert(options, { walls = walls, route = route, blocked = b, meet = meet,
                                key = ring.key .. ">" .. meet.key, score = route.value - cfg.MIN_GAIN * #walls })
                        end
                        pause()
                    end
                end
            end
        end
    end
    table.sort(options, function(a, b) return a.score == b.score and a.key < b.key or a.score > b.score end)
    for _, o in ipairs(options) do
        if o.score <= start.value then break end
        if not mustFit or Core.roomy(o.blocked, o.meet) then return o.walls, start, o.route end
        pause()
    end
    return {}, start, start
end

-- Enemy traffic per cell plus walking direction, from the game's own routes or our trace.
function Core.traffic(blocked, dist, doors, ox, oz, routesText)
    local T, FX, FZ, n = {}, {}, {}, 0
    local function add(cx, cz, dx, dz, w)
        if not inside(cx, cz) then return end
        local i = idx(cx, cz)
        T[i] = (T[i] or 0) + w
        local m = sqrt(dx * dx + dz * dz)
        if m > 0 then FX[i] = (FX[i] or 0) + dx / m * w; FZ[i] = (FZ[i] or 0) + dz / m * w end
        n += 1
    end
    if routesText then
        for a, b, c, d, w in string.gmatch(routesText, "([^,;]+),([^,;]+),([^,;]+),([^,;]+),([^,;]+)") do
            a, b, c, d, w = tonumber(a), tonumber(b), tonumber(c), tonumber(d), tonumber(w)
            if a and b and c and d and w then
                add(floor((a - ox) / 2), floor((b - oz) / 2), c - a, d - b, w)
            end
        end
    end
    if n == 0 then
        for _, s in ipairs((Core.doorCells(blocked, dist, doors, ox, oz))) do
            local path = Core.trace(blocked, dist, s) or {}
            for k = 1, #path - 1 do
                local x, z = uncell(path[k])
                local x2, z2 = uncell(path[k + 1])
                add(x, z, x2 - x, z2 - z, 1)
            end
        end
    end
    local list = {}
    for i, w in pairs(T) do
        local cx, cz = uncell(i)
        local x, z = cx * 2 + 1, cz * 2 + 1
        if x * x + z * z <= 90 * 90 then
            table.insert(list, { x = x, z = z, w = w, fx = (FX[i] or 0) / w, fz = (FZ[i] or 0) / w, cx = cx, cz = cz })
        end
    end
    table.sort(list, function(a, b) return a.x == b.x and a.z < b.z or a.x < b.x end)
    return list, T
end

local function clear(blocked, x1, z1, x2, z2)
    local steps = math.ceil(math.max(abs(x2 - x1), abs(z2 - z1)))
    for s = 1, steps - 1 do
        local t = s / steps
        local cx, cz = floor((x1 + (x2 - x1) * t) / 2), floor((z1 + (z2 - z1) * t) / 2)
        if inside(cx, cz) and blocked[idx(cx, cz)] then return false end
    end
    return true
end

local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

-- What the lanes look like seen from the base: for every lane point its walking distance (D),
-- the share of all enemies using it and how much of your fire reaches it (k).
-- env.ahead(D) = how much fire an enemy still walks through in the 40 studs after point D.
local function laneProfile(env, dpsMax)
    if env.ahead then return end
    local top = 0
    for _, p in ipairs(env.lane) do top = math.max(top, p.w) end
    local sum, weight = {}, {}
    for _, p in ipairs(env.lane) do
        local r = sqrt(p.x * p.x + p.z * p.z)
        local d = env.dist[idx(floor(p.x / 2), floor(p.z / 2))] or huge
        p.D = d < huge and d / 5 or 999
        p.share = p.w / math.max(top, 1e-6)
        p.k = r <= 50 and 1 or (r <= 65 and 0.5 or 0.1)
        if dpsMax > 0 then
            local s = 0
            for _, u in ipairs(env.units) do
                if (u.x - p.x) ^ 2 + (u.z - p.z) ^ 2 <= u.range ^ 2 then s += u.dps end
            end
            p.k = 0.4 * p.k + 0.6 * s / dpsMax
        end
        local b = floor(p.D / 4)
        sum[b] = (sum[b] or 0) + p.w * p.k
        weight[b] = (weight[b] or 0) + p.w
    end
    env.ahead = function(D)
        local b, total = floor(D / 4), 0
        for n = math.max(0, b - 9), b do total += weight[n] and sum[n] / weight[n] or 0 end
        return total / 10
    end
end

-- How far a gumball rolls before it bounces, and whether it bounces at all.
local function roll(blocked, x, z, dx, dz, half)
    local t = 1
    while t < 60 do
        for _, side in ipairs({ -half, 0, half }) do
            local cx, cz = floor((x + dx * t + dz * side) / 2), floor((z + dz * t + dx * side) / 2)
            if not inside(cx, cz) then return t, false end
            if blocked[idx(cx, cz)] then return t, true end
        end
        t += 1
    end
    return t, false
end

-- What a gumball rolling along d from here is worth, where on the route it hits (walking
-- distance to the base) and how far it rolls between bounces.
local function gumLine(env, stats, x, z, d)
    local half = (stats.width or 4) / 2
    local ahead, okA = roll(env.blocked, x, z, d[1], d[2], half * 0.75)
    local behind, okB = roll(env.blocked, x, z, -d[1], -d[2], half * 0.75)
    local span = math.max(ahead + behind, 8)
    -- Hordes walk about 14 studs wide. A ball crossing the path meets all of them,
    -- one rolling along it only those in its own narrow strip.
    local passes = (stats.speed or 22) / span * (2 / 14) -- per 2-stud lane point
    local strip = math.min((2 * half + 2) / 14, 1)
    local hits, worth, common, far = 0, 0, 0, 0
    for _, p in ipairs(env.lane) do
        local dx, dz = p.x - x, p.z - z
        local along, side = dx * d[1] + dz * d[2], abs(dx * d[2] - dz * d[1])
        if side <= half + 1 and along <= ahead and along >= -behind then
            local with = math.min(abs(p.fx * d[1] + p.fz * d[2]), 1)
            local h = p.share * (strip * with + (1 - with)) * passes
            hits += h
            worth += h * env.ahead(p.D) -- the debuff lasts for the walk after the hit
            common += h * p.share
            far += h * p.D
        end
    end
    if hits <= 0 then return 0, 0, span end
    local s = worth * math.min(1, 3 / hits) * ((okA and okB) and 1 or ((okA or okB) and 0.35 or 0.1))
    s *= common / hits -- where all enemies pass, not just one lane
    if span > 32 then s *= (32 / span) ^ 2 end
    -- Rolling through the base itself is too late to help.
    local offset, t0 = abs(x * d[2] - z * d[1]), -(x * d[1] + z * d[2])
    if offset < 10 and t0 <= ahead and t0 >= -behind then s *= 0.25 end
    return s, far / hits, span
end

-- env: blocked, dist, lane, T, units, placed{kind,x,z}, gapX, gapZ, reserved{cell}
-- valid(kind,x,z) says whether the spot is legal and unoccupied right now.
function Core.rank(kind, stats, env, valid, cfg)
    local dpsMax = 0
    for _, u in ipairs(env.units) do dpsMax += u.dps end
    local function cover(x, z) -- how much friendly fire lands here, 0.25..1.25
        local c = sqrt(x * x + z * z) <= 45 and 0.5 or 0.25
        if dpsMax > 0 then
            local s = 0
            for _, u in ipairs(env.units) do
                if (u.x - x) ^ 2 + (u.z - z) ^ 2 <= u.range ^ 2 then s += u.dps end
            end
            c += 0.75 * s / dpsMax
        else
            c += 0.5
        end
        return c
    end
    for _, p in ipairs(env.lane) do p.c = p.c or cover(p.x, p.z) end
    local gums = {} -- everyone's gumballs already down
    if kind == "arena_gum_cannon" or kind == "arena_air_cannon" then
        laneProfile(env, dpsMax)
        for _, g in ipairs(kind == "arena_gum_cannon" and env.placed or {}) do
            if g.kind == kind then
                -- Its direction isn't published, so assume the better of the two.
                local s1, D1 = gumLine(env, stats, g.x, g.z, DIRS[1])
                local s2, D2 = gumLine(env, stats, g.x, g.z, DIRS[3])
                table.insert(gums, { x = g.x, z = g.z, D = math.max(s1, s2) > 0 and (s1 >= s2 and D1 or D2) or nil })
            end
        end
        for _, p in ipairs(env.lane) do
            p.mines = 0
            for _, d in ipairs(env.placed) do
                if d.kind == "arena_mine" and (d.x - p.x) ^ 2 + (d.z - p.z) ^ 2 <= 64 then p.mines = math.min(p.mines + 1, 2) end
            end
        end
    end

    local out = {}
    local count = 0
    for i = -18, 17 do
        for j = -18, 17 do
            local x, z = (i + 0.5) * 4, (j + 0.5) * 4
            local r = sqrt(x * x + z * z)
            local reserved = env.reserved[idx(2 * i, 2 * j)] or env.reserved[idx(2 * i + 1, 2 * j)]
                or env.reserved[idx(2 * i, 2 * j + 1)] or env.reserved[idx(2 * i + 1, 2 * j + 1)]
            local solid = env.blocked[idx(2 * i, 2 * j)] or env.blocked[idx(2 * i + 1, 2 * j)]
                or env.blocked[idx(2 * i, 2 * j + 1)] or env.blocked[idx(2 * i + 1, 2 * j + 1)]
            if r <= 72 and not reserved and not solid then
                local onLane = 0
                for dx = 0, 1 do for dz = 0, 1 do onLane += env.T[idx(2 * i + dx, 2 * j + dz)] or 0 end end
                local score, dir = 0, DIRS[1]
                if kind == "arena_mine" then
                    for _, p in ipairs(env.lane) do
                        if abs(p.x - x) <= 5 and abs(p.z - z) <= 5 and (p.x - x) ^ 2 + (p.z - z) ^ 2 <= 25 then
                            score += p.w * p.c
                        end
                    end
                    for _, d in ipairs(env.placed) do
                        local q = sqrt((d.x - x) ^ 2 + (d.z - z) ^ 2)
                        if d.kind == "arena_mine" and q < 12 then score *= 0.2 + 0.05 * q end
                        if d.kind == "arena_barricade" and q <= 12 then score *= 1.3 end -- crowds gather at decoys
                    end
                elseif kind == "arena_barricade" then
                    local half = (stats.lure_cells or 1) * 4 + 2
                    for _, p in ipairs(env.lane) do
                        if abs(p.x - x) <= half and abs(p.z - z) <= half then score += p.w * p.c end
                    end
                    if onLane > 0 then score *= 0.6 end -- keep the lane itself clear
                    for _, d in ipairs(env.placed) do
                        if d.kind == "arena_barricade" and abs(d.x - x) < half * 2 and abs(d.z - z) < half * 2 then
                            score *= 0.45
                        end
                    end
                elseif kind == "arena_air_cannon" then
                    local len, half = stats.length or 28, (stats.width or 16) / 2
                    local where = 0
                    for _, d in ipairs(DIRS) do
                        local s, far, seen = 0, 0, 0
                        for _, p in ipairs(env.lane) do
                            local dx, dz = p.x - x, p.z - z
                            local along, side = dx * d[1] + dz * d[2], abs(dx * d[2] - dz * d[1])
                            if along > 0 and along <= len and side <= half then
                                local against = -(p.fx * d[1] + p.fz * d[2]) -- pushing them back, not forward
                                if against ~= 0 and clear(env.blocked, x, z, p.x, p.z) then
                                    -- Right at the base a push comes too late; over mines it pays twice.
                                    local value = p.share * p.share * against * p.k * math.clamp((p.D - 12) / 25, 0.15, 1)
                                    s += value * (1 + 0.25 * (p.mines or 0))
                                    if against > 0 then far += p.D * p.share; seen += p.share end
                                end
                            end
                        end
                        if s > score then score, dir, where = s, d, far / math.max(seen, 1e-6) end
                    end
                    for _, d in ipairs(env.placed) do
                        if d.kind == kind then
                            if (d.x - x) ^ 2 + (d.z - z) ^ 2 < 256 then score *= 0.5 end
                            local D = env.dist[idx(floor(d.x / 2), floor(d.z / 2))] or huge
                            if abs(D / 5 - where) < 20 then score *= 0.6 end
                        end
                    end
                    if onLane > 0 then score *= 0.5 end -- beside the path, not in it
                elseif kind == "arena_lighthouse" then
                    local range = 52 + (stats.range_bonus or 0)
                    for _, p in ipairs(env.lane) do
                        if (p.x - x) ^ 2 + (p.z - z) ^ 2 <= range * range then score += p.w * p.c end
                    end
                    score *= 1 - 0.002 * r
                    if onLane > 0 then score *= 0.5 end
                elseif kind == "arena_gum_cannon" then
                    for _, d in ipairs({ DIRS[1], DIRS[3] }) do
                        local s, D, span = gumLine(env, stats, x, z, d)
                        local nearest = cfg.GUM_SPACING -- walking distance to the closest other ball
                        for _, g in ipairs(s > 0 and gums or {}) do
                            -- Spread them along the route. The debuff outlasts the walk from one ball to
                            -- the next, so the hits still add up, and more of the route is covered.
                            if g.D then nearest = math.min(nearest, abs(g.D - D)) end
                            if abs((g.x - x) * d[2] - (g.z - z) * d[1]) < 6
                                and abs((g.x - x) * d[1] + (g.z - z) * d[2]) < span then s *= 0.5 end
                        end
                        s *= 0.3 + 0.7 * nearest / cfg.GUM_SPACING
                        if s > score then score, dir = s, d end
                    end
                    if onLane > 0 then score *= 0.8 end
                end
                if score > 0 then table.insert(out, { x = x, z = z, dir = dir, score = score }) end
            end
            count += 1
            if count % 40 == 0 then pause() end
        end
    end
    table.sort(out, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.x == b.x and a.z < b.z or a.x < b.x
    end)
    local legal = {}
    for _, s in ipairs(out) do
        if valid(kind, s.x, s.z) then
            table.insert(legal, s)
            if #legal >= cfg.FALLBACK_SPOTS then break end
        end
    end
    return legal
end
-- ---- units ----
-- Share of the enemy route (weighted by how many doors use it) a circle covers.
function Core.coverage(lane, x, z, range)
    local hit, total, r2 = 0, 0, range * range
    for _, p in ipairs(lane) do
        total += p.w
        if (p.x - x) ^ 2 + (p.z - z) ^ 2 <= r2 then hit += p.w end
    end
    return total > 0 and hit / total or 0
end

local function unitCover(lane, u, x, z)
    -- Mostly the fully upgraded range, partly the range it starts with.
    return 0.7 * Core.coverage(lane, x, z, u.range) + 0.3 * Core.coverage(lane, x, z, u.early)
end
Core.unitCover = unitCover

-- Where should the group stand? Best spot for everyone's range with room for all of them.
-- zone(x,z) limits where to look; needs = how many units must fit, tried in order.
function Core.unitAnchors(lane, group, count, legal, near, zone, needs)
    local spots, weights = {}, 0
    for _, u in ipairs(group) do weights += u.weight end
    for x = -64, 64 do
        for z = -64, 64 do
            if x * x + z * z <= 64 * 64 and (not zone or zone(x, z)) then
                local s = 0
                for _, u in ipairs(group) do s += u.weight / weights * unitCover(lane, u, x, z) end
                s -= 0.0005 * sqrt(x * x + z * z)
                if near then s -= 0.01 * sqrt((near.x - x) ^ 2 + (near.z - z) ^ 2) end
                table.insert(spots, { x = x, z = z, score = s })
            end
        end
        pause()
    end
    table.sort(spots, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.x == b.x and a.z < b.z or a.x < b.x
    end)
    local u = group[1]
    local gap = 2 * u.r + 0.01
    local ring = {}
    for a = -7, 7 do
        for b = -7, 7 do table.insert(ring, { (a + b / 2) * gap, b * gap * 0.8660254 }) end
    end
    table.sort(ring, function(a, b) return a[1] ^ 2 + a[2] ^ 2 < b[1] ^ 2 + b[2] ^ 2 end)
    for _, need in ipairs(needs or { count, math.ceil(count / 2), 1 }) do
        local out = {}
        for k, p in ipairs(spots) do
            if legal(u, p.x, p.z) then
                local room = 0
                for n = 1, math.min(#ring, math.ceil(need * 1.35)) do
                    if legal(u, p.x + ring[n][1], p.z + ring[n][2]) then room += 1 end
                end
                if room >= need then
                    table.insert(out, p)
                    if #out >= 5 then break end
                end
            end
            if k % 20 == 0 then pause() end
        end
        if #out > 0 then return out end
    end
    return {}
end

-- Direction (from the base) the enemies arrive from, judged on the last stretch of their route.
function Core.front(lane, from, to)
    local fx, fz = 0, 0
    for _, p in ipairs(lane) do
        local d = sqrt(p.x * p.x + p.z * p.z)
        if d >= from and d <= to then fx += p.x / d * p.w; fz += p.z / d * p.w end
    end
    local m = sqrt(fx * fx + fz * fz)
    if m < 1e-6 then return nil end
    return fx / m, fz / m
end

-- Next unit of a group: touching the others, as tight as possible, then by coverage.
function Core.packUnit(lane, u, group, legal, extra, square)
    if #group == 0 then return {} end
    local mx, mz = 0, 0
    for _, g in ipairs(group) do mx += g.x; mz += g.z end
    mx /= #group; mz /= #group
    local raw = {}
    local function reach(g) return u.r + g.r + 0.01 + (extra or 0) end
    for a, g in ipairs(group) do
        local d1 = reach(g)
        for t = 0, 23 do
            local angle = t * math.pi / 12
            table.insert(raw, { g.x + d1 * math.cos(angle), g.z + d1 * math.sin(angle) })
        end
        for b = a + 1, #group do -- the pocket between two units
            local h = group[b]
            local dx, dz, d2 = h.x - g.x, h.z - g.z, reach(h)
            local d = sqrt(dx * dx + dz * dz)
            if d > 0.01 and d < d1 + d2 then
                local along = (d * d + d1 * d1 - d2 * d2) / (2 * d)
                local up = d1 * d1 - along * along
                if up > 0 then
                    up = sqrt(up)
                    for _, sign in ipairs({ 1, -1 }) do
                        table.insert(raw, { g.x + dx / d * along - sign * dz / d * up, g.z + dz / d * along + sign * dx / d * up })
                    end
                end
            end
        end
    end
    local out = {}
    for _, p in ipairs(raw) do
        local free = true
        for _, g in ipairs(group) do
            local dx, dz = abs(g.x - p[1]), abs(g.z - p[2])
            local apart = square and math.max(dx, dz) or sqrt(dx * dx + dz * dz)
            if apart < reach(g) - 0.005 then free = false; break end
        end
        if free then table.insert(out, { x = p[1], z = p[2], far = sqrt((p[1] - mx) ^ 2 + (p[2] - mz) ^ 2) }) end
    end
    table.sort(out, function(a, b) return a.far < b.far end)
    local good = {}
    for _, p in ipairs(out) do
        if good[1] and p.far > good[1].far + 0.5 then break end
        if legal(u, p.x, p.z) then
            p.score = unitCover(lane, u, p.x, p.z)
            table.insert(good, p)
        end
    end
    table.sort(good, function(a, b) return a.score > b.score end)
    pause()
    return good
end
-- ===================== END PLANNER =====================

-- ===================== LIVE GAME =====================
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local LP = Players.LocalPlayer
local NAMES = { arena_barricade = "Decoy", arena_air_cannon = "Air Cannon", arena_gum_cannon = "Gummy Ball",
    arena_lighthouse = "Sniper Tower", arena_mine = "Mine" }
local shared_env = getgenv and getgenv() or _G
if shared_env.__StadiumPlanner then pcall(shared_env.__StadiumPlanner) end

-- Anti AFK: always on, no switch. Roblox kicks after 20 idle minutes, but reports idling after 2,
-- so a right click at that moment resets the clock. Stays on after the window is closed.
do
    if shared_env.__StadiumAfk then pcall(function() shared_env.__StadiumAfk:Disconnect() end) end -- never two at once
    local warned = false
    local ok, err = pcall(function()
        local vu = game:GetService("VirtualUser")
        shared_env.__StadiumAfk = LP.Idled:Connect(function()
            local clicked, why = pcall(function()
                vu:Button2Down(Vector2.new(0, 0), workspace.CurrentCamera.CFrame)
                task.wait(1)
                vu:Button2Up(Vector2.new(0, 0), workspace.CurrentCamera.CFrame)
            end)
            if not clicked and not warned then warned = true; warn("[Planner] Anti AFK click failed: " .. tostring(why)) end
        end)
    end)
    if ok then print("[Planner] Anti AFK is on.") else warn("[Planner] Anti AFK couldn't start: " .. tostring(err)) end
end

-- Every switch runs in its own thread with its own stop signal and status line.
local closed = false
local window
local runs = setmetatable({}, { __mode = "k" })
local function halted()
    local run = runs[coroutine.running()]
    return closed or (run ~= nil and run.cancelled)
end
local function show(feature, text)
    print("[Planner] " .. feature.name .. ": " .. text)
    if feature.status and not closed then pcall(function() feature.status:SetDesc(text) end) end
end
local function say(text)
    local run = runs[coroutine.running()]
    if run then show(run.feature, text) end
end
local listeners -- the game's messages; empty means refusals can't be explained
local iconListeners = {}
local function shutDown()
    for _, c in ipairs(listeners or {}) do pcall(function() c:Disconnect() end) end
    for _, c in ipairs(iconListeners) do pcall(function() c:Disconnect() end) end
    if closed then return end
    closed = true
    if shared_env.__StadiumPlanner == shutDown then shared_env.__StadiumPlanner = nil end
    if window then pcall(function() window:Destroy() end) end
end
shared_env.__StadiumPlanner = shutDown

-- Planning runs in slices between frames: at least 8 ms, or a third of the frame when the
-- game itself is slow, so a busy horde doesn't stretch it to minutes.
local lastYield, slice, deadline = os.clock(), 0.008, math.huge
Core.yield = function()
    if os.clock() - lastYield > slice then
        local frame = task.wait()
        slice = math.clamp((tonumber(frame) or 0) * 0.35, 0.008, 0.04)
        lastYield = os.clock()
        if halted() then error("stopped", 0) end
    end
end
Core.late = function() return os.clock() > deadline end
local step, stepSince = "idle", os.clock() -- what the building thread is doing right now
local function doing(text) step, stepSince = text, os.clock() end

-- The game's own modules, taken from the scripts that already loaded them.
local G
local function findGame()
    if G then return G end
    assert(getgc, "executor has no getgc")
    local isC = iscclosure or function() return false end
    local found = {}
    for i, f in ipairs(getgc()) do
        if i % 4000 == 0 then task.wait() end
        if type(f) == "function" and not isC(f) then
            local ok, env = pcall(getfenv, f)
            if ok and type(env) == "table" then
                for _, n in ipairs({ "PlacementCore", "EndpointsClient", "GUIService", "HeavensArenaCore", "Util" }) do
                    local v = rawget(env, n)
                    if found[n] == nil and type(v) == "table" then found[n] = v end
                end
                if type(rawget(env, "PlacementCore")) == "table" then
                    for _, n in ipairs({ "Units", "UnitServiceCore", "TraitServiceCore" }) do
                        local v = rawget(env, n)
                        if found[n] == nil and type(v) == "table" then found[n] = v end
                    end
                end
                if found.Units and found.UnitServiceCore and found.PlacementCore and found.EndpointsClient and found.GUIService and found.HeavensArenaCore and found.Util then break end
            end
        end
    end
    for _, n in ipairs({ "PlacementCore", "EndpointsClient", "GUIService", "Util" }) do
        assert(found[n], "couldn't find the game's " .. n .. " module (are you in a match?)")
    end
    G = found
    return G
end

local function stock()
    local session = G.GUIService.session
    return session and session.defense_units or {}
end
local function wallStock()
    for _, d in pairs(stock()) do
        if d.free_wall then return d.count or 0, d.wall_price end
    end
    return 0, nil
end
local function yen()
    local st = LP:FindFirstChild("_stats")
    local r = st and st:FindFirstChild("resource")
    return r and r.Value or 0
end

-- Can I place one more wall right now? Free ones first, then Yen. Otherwise says why not.
local function canGetWall()
    local count, price = wallStock()
    if count > 0 then return true end
    if not CONFIG.BUY_WALLS then return false, "out of free walls" end
    if not price then return false, "out of walls, and none are for sale in this mode" end
    if price > CONFIG.WALL_MAX_PRICE then return false, ("the next wall costs %d Yen, over your limit"):format(price) end
    if yen() - price < CONFIG.WALL_KEEP_YEN then return false, ("waiting for %d Yen for the next wall"):format(price + CONFIG.WALL_KEEP_YEN) end
    return true
end
-- Ring walls that only Yen can bring back. Auto units leaves enough Yen alone for all of them.
local ringNeedsYen = 0
local ringOpen = false -- true while the last plan still has walls missing
local function wallFund()
    local count, price = wallStock()
    if ringNeedsYen == 0 or not CONFIG.BUY_WALLS or count > 0 or not price or price > CONFIG.WALL_MAX_PRICE then return 0 end
    -- Each wall costs more than the last: follow the game's price list from the current price.
    local function listed(k)
        local ok, p = pcall(function() return G.HeavensArenaCore.extra_wall_price(k) end)
        return ok and type(p) == "number" and p or nil
    end
    local at = nil
    for k = 0, 40 do if listed(k) == price then at = k; break end end
    local total, step = price, price
    for n = 1, ringNeedsYen - 1 do
        step = at and listed(at + n) or step * 2
        if step > CONFIG.WALL_MAX_PRICE then break end
        total += step
    end
    return total + CONFIG.WALL_KEEP_YEN
end
local defenseOn = function() return false end -- set once the switches exist
local wallPending = false -- a wall of any kind broke and isn't back yet
local unitFund = 0 -- price of the unit Auto units wants next; upgrades leave it alone
local paidWalls, paidYen = 0, 0
-- Places one wall and waits until both the wall and your stock have updated.
local requestWall
-- How many of this defense I may still place, and the entry to place it with.
local function defenseStock(kind)
    local total, entry = 0, nil
    for _, d in pairs(stock()) do
        if d.item_id == kind and d.unit_uuid and not d.arena_locked and not d.free_wall and not d.placed then
            local left
            if d.training_free then
                left = d.count or 0
            else
                left = huge
                local cap = d.item_cap or d.cap
                if cap then left = math.min(left, cap - (d.item_cap and d.item_used or d.used or 0)) end
                if d.cap then left = math.min(left, d.cap - (d.used or 0)) end
                if d.team_cap then left = math.min(left, d.team_cap - (d.team_used or 0)) end
                if d.count ~= nil then left = math.min(left, d.count) end
                if left == huge then left = 1 end
            end
            if left > 0 then
                total += left
                entry = entry or d
            end
        end
    end
    return total, entry
end
local function statsOf(kind, d)
    local ok, s = pcall(function() return G.HeavensArenaCore.defense_stats(kind, d and d.def_level or 1) end)
    return ok and type(s) == "table" and s or {}
end

local lastDoors, entrance, entranceSeed = nil, nil, nil

-- Fresh snapshot: cover, everyone's walls, everyone's units.
local function snapshot()
    local arena = assert(workspace:FindFirstChild("_arena"), "no arena found (are you in a Heaven's Stadium match?)")
    local origin = G.PlacementCore.grid_origin()
    local s = { arena = arena, ox = origin.X, oz = origin.Z, y = arena:GetAttribute("_floor_y") or origin.Y,
        doors = {}, units = {}, placed = {}, bodies = {} }
    s.blocked = Core.newBlocked(s.ox, s.oz, Core.parseRects(arena:GetAttribute("_cover")), Core.parseRects(arena:GetAttribute("_walls")))
    for a, b in string.gmatch(arena:GetAttribute("_open_doors") or "", "([^,;]+),([^,;]+)") do
        table.insert(s.doors, { tonumber(a), tonumber(b) })
    end
    if #s.doors == 0 and arena:FindFirstChild("spawns") then
        for _, p in ipairs(arena.spawns:GetChildren()) do table.insert(s.doors, { p.Position.X, p.Position.Z }) end
    end
    s.seed = arena:GetAttribute("_layout_seed")
    if #s.doors > 0 then
        lastDoors = { seed = s.seed, doors = s.doors }
    elseif lastDoors and lastDoors.seed == s.seed then
        s.doors = lastDoors.doors -- doors may be shut between waves
    end
    assert(#s.doors > 0, "the arena hasn't published its spawn doors yet, try again in a moment")
    for _, u in ipairs(workspace._UNITS:GetChildren()) do
        if CollectionService:HasTag(u, "player_units") then
            local hit, root, st = u:FindFirstChild("_hitbox"), u:FindFirstChild("HumanoidRootPart"), u:FindFirstChild("_stats")
            local part = hit or root
            if part then
                local x, z = part.Position.X - s.ox, part.Position.Z - s.oz
                table.insert(s.bodies, { x = x, z = z, r = hit and math.max(hit.Size.X, hit.Size.Z) / 2 or 2 })
                local function val(n) local v = st and st:FindFirstChild(n); return v and v.Value end
                local id = val("id")
                if NAMES[id] then
                    table.insert(s.placed, { kind = id, x = x, z = z })
                elseif (val("damage") or 0) > 0 then
                    table.insert(s.units, { x = x, z = z, range = val("range") or 0,
                        dps = val("damage") / math.max(val("attack_cooldown") or 1, 0.2) })
                end
            end
        end
    end
    return s
end

-- Is a player's unit or defense (which won't walk away) on these cells?
local function standsIn(s, cells)
    for _, b in ipairs(s.bodies) do
        for _, c in ipairs(cells) do
            if abs(b.x - c[1] * 2 - 1) < b.r + 2 and abs(b.z - c[2] * 2 - 1) < b.r + 2 then return true end
        end
    end
    return false
end

local function addCandidates(s, banned)
    s.cands = {}
    local spent, slow = 0, false
    for _, along in ipairs({ "x", "z" }) do
        for gx = -12, 12 do
            for gz = -12, 12 do
                local key = along .. gx .. "," .. gz
                local run = Core.openRun(s.blocked, along, gx, gz)
                if banned[key] then
                    -- No wall can go here, so it may as well be the entrance.
                    if banned[key] == "entrance" and #run >= CONFIG.MIN_GAP_CELLS then
                        table.insert(s.cands, { key = key, along = along, gx = gx, gz = gz, cells = run, gapOnly = true })
                    end
                elseif #run >= 2 then
                    local ok, cells, reason
                    if not slow then
                        local t = os.clock()
                        ok, cells, reason = G.PlacementCore.arena_wall_spot_ok(along, gx, gz)
                        spent += os.clock() - t
                        slow = spent > 2
                        if slow then print("[Planner] the game's wall check is slow right now, using my own for the rest") end
                    else
                        -- Same rules as far as I know them; the game still checks each wall as it's placed.
                        ok, cells = true, run
                        for _, c in ipairs(run) do if abs(c[1] * 2 + 1) < 16 and abs(c[2] * 2 + 1) < 16 then ok = false end end
                        if ok and standsIn(s, run) then ok, reason = false, "overlap_unit" end
                    end
                    if ok and cells and #cells >= 2 then
                        table.insert(s.cands, { key = key, along = along, gx = gx, gz = gz, cells = cells })
                    elseif not ok and reason == "overlap_unit" then
                        if not standsIn(s, run) then
                            -- Only enemies passing through: the spot frees up by itself.
                            table.insert(s.cands, { key = key, along = along, gx = gx, gz = gz, cells = run })
                        elseif #run >= CONFIG.MIN_GAP_CELLS then
                            table.insert(s.cands, { key = key, along = along, gx = gx, gz = gz, cells = run, gapOnly = true })
                        end
                    end
                end
                Core.yield()
            end
        end
    end
    return s
end

local function occupied(s, x, z)
    for _, b in ipairs(s.bodies) do
        local reach = 2 + b.r - 0.25
        if abs(b.x - x) < reach and abs(b.z - z) < reach then return true end
    end
    return false
end
local function legalSpot(s, kind, x, z)
    if occupied(s, x, z) then return false end
    local p = Vector3.new(s.ox + x, s.y, s.oz + z)
    return G.PlacementCore.decoy_spot_ok(p, 4, kind ~= "arena_barricade") and G.PlacementCore.arena_spot_ok(p) and true or false
end

local function routesAreFresh(s, text)
    if not text or text == "" then return false end
    for a, b in string.gmatch(text, "([^,;]+),([^,;]+),[^,;]+,[^,;]+,[^,;]+") do
        local cx, cz = floor((tonumber(a) - s.ox) / 2), floor((tonumber(b) - s.oz) / 2)
        if inside(cx, cz) and s.blocked[idx(cx, cz)] then return false end
    end
    return true
end

-- Everything rank() needs. `plan` = pretend the planned walls are up already.
local function battlefield(s, plan)
    local blocked = plan and plan.blocked or s.blocked
    local text = nil
    if not plan or #plan.walls == 0 then
        local r = s.arena:GetAttribute("_routes")
        if routesAreFresh(s, r) then text = r end
    end
    local dist = Core.distances(blocked)
    local lane, T = Core.traffic(blocked, dist, s.doors, s.ox, s.oz, text)
    return { blocked = blocked, dist = dist, lane = lane, T = T, units = s.units, placed = s.placed, reserved = {} }
end
local function reserveWalls(env, walls)
    for _, w in ipairs(walls) do for _, c in ipairs(w.cells) do env.reserved[idx(c[1], c[2])] = true end end
end
-- Keep defenses one cell away from walls, or they could block a rebuild later.
local function reserveBeside(env, s, walls)
    local function ring(cx, cz)
        for dx = -1, 1 do
            for dz = -1, 1 do
                if inside(cx + dx, cz + dz) then env.reserved[idx(cx + dx, cz + dz)] = true end
            end
        end
    end
    for _, w in ipairs(walls) do for _, c in ipairs(w.cells) do ring(c[1], c[2]) end end
    for i, up in ipairs(Core.newBlocked(s.ox, s.oz, Core.parseRects(s.arena:GetAttribute("_walls")))) do
        if up then ring(uncell(i)) end
    end
end

-- Route-lengthening walls we placed. The ring is planned as if they weren't there,
-- so they can never stand in for a broken ring wall. Survives re-executing.
local function mazeWalls(s)
    local memory = shared_env.__StadiumMaze
    if not memory or memory.seed ~= s.seed then
        memory = { seed = s.seed, walls = {}, built = {} }
        shared_env.__StadiumMaze = memory
    end
    for key, w in pairs(memory.walls) do
        for _, c in ipairs(w.cells) do
            if not s.blocked[idx(c[1], c[2])] then memory.walls[key] = nil; break end
        end
    end
    return memory.walls
end

local function makePlan(banned)
    doing("checking wall spots")
    local s = addCandidates(snapshot(), banned or {})
    doing("planning the ring")
    deadline = os.clock() + CONFIG.PLAN_TIME
    if entrance and entranceSeed == s.seed then s.keepGap = entrance end
    if CONFIG.LONGER_ROUTE then s.stock = wallStock() - CONFIG.KEEP_SPARE_WALLS end
    for _, w in pairs(mazeWalls(s)) do
        for _, c in ipairs(w.cells) do s.blocked[idx(c[1], c[2])] = false end
    end
    local plan, why = Core.planWalls(s, CONFIG)
    if plan then
        -- Busiest lanes first, so a short wall budget still does the most good.
        local _, T = Core.traffic(s.blocked, Core.distances(s.blocked), s.doors, s.ox, s.oz, nil)
        for _, w in ipairs(plan.walls) do
            w.traffic = 0
            for _, c in ipairs(w.cells) do w.traffic += T[idx(c[1], c[2])] or 0 end
        end
        table.sort(plan.walls, function(a, b) return a.traffic == b.traffic and a.key < b.key or a.traffic > b.traffic end)
        if CONFIG.TEAM_USES_SCRIPT and #plan.walls > 1 then
            local ids = {}
            for _, p in ipairs(Players:GetPlayers()) do table.insert(ids, p.UserId) end
            table.sort(ids)
            local shift = floor(((table.find(ids, LP.UserId) or 1) - 1) * #plan.walls / #ids)
            local rotated = {}
            for k = 1, #plan.walls do rotated[k] = plan.walls[(k - 1 + shift) % #plan.walls + 1] end
            plan.walls = rotated
        end
    end
    return s, plan, why
end

local function invoke(name, ...)
    -- The server sometimes never answers. Don't let that hang the whole script.
    local r, args = nil, table.pack(...)
    task.spawn(function() r = table.pack(pcall(G.EndpointsClient.invoke_server, name, table.unpack(args, 1, args.n))) end)
    local asked = os.clock()
    while not r do
        if os.clock() - asked > CONFIG.SERVER_WAIT then
            warn(("[Planner] the server didn't answer %s within %d seconds, carrying on"):format(name, CONFIG.SERVER_WAIT))
            return false
        end
        task.wait()
    end
    if not r[1] then warn("[Planner] " .. name .. " errored: " .. tostring(r[2])); return false end
    return table.unpack(r, 2, r.n)
end
local function waitFor(seconds, done)
    local t = os.clock()
    while os.clock() - t < seconds do
        if halted() then error("stopped", 0) end
        if done() then return true end
        task.wait(0.1)
    end
    return done()
end
-- The game explains a refusal with an on-screen message; this only listens to it.
local heard = {}
listeners = {}
pcall(function()
    local folder = game:GetService("ReplicatedStorage"):FindFirstChild("endpoints")
    folder = folder and folder:FindFirstChild("server_to_client")
    for _, name in ipairs({ "show_message", "show_quick_message" }) do
        local remote = folder and folder:FindFirstChild(name)
        if remote then
            table.insert(listeners, remote.OnClientEvent:Connect(function(text)
                if type(text) == "string" then table.insert(heard, text:lower()) end
            end))
        end
    end
end)
requestWall = function(w, updated)
    local count, price = wallStock()
    table.clear(heard)
    if not invoke("request_place_arena_wall", w.along, w.gx, w.gz) then return false end
    if count <= 0 and price then paidWalls += 1; paidYen += price end
    waitFor(2, function()
        local c, p = wallStock()
        return updated() and (c ~= count or p ~= price)
    end)
    task.wait(CONFIG.ACTION_DELAY)
    return true
end
local function paidText()
    local n, y = paidWalls, paidYen
    paidWalls, paidYen = 0, 0
    return n > 0 and (" Paid %d Yen for %d wall(s)."):format(y, n) or ""
end
local function isUp(blocked, w)
    for _, c in ipairs(w.cells) do if not blocked[idx(c[1], c[2])] then return false end end
    return true
end

-- Walls still missing from the ring, judged on what is standing right now.
local function missing(plan)
    local s, left = snapshot(), {}
    for _, w in ipairs(plan.walls) do if not isUp(s.blocked, w) then table.insert(left, w) end end
    return left, s
end

-- Asks for one wall. Returns: is it up, did we place it, why not.
local function buildWall(w)
    if halted() then error("stopped", 0) end
    local s = snapshot()
    if isUp(s.blocked, w) then return true, false end -- a teammate may have just built it
    if not canGetWall() then return false, false, "stock" end
    local before = s.arena:GetAttribute("_walls")
    doing("asking for wall " .. w.key)
    local ok, _, why = G.PlacementCore.arena_wall_spot_ok(w.along, w.gx, w.gz)
    if ok and requestWall(w, function() return s.arena:GetAttribute("_walls") ~= before end) then return true, true end
    local reason = tostring(why or heard[1] or "the server said no")
    if ok then task.wait(CONFIG.ACTION_DELAY) end
    if isUp(snapshot().blocked, w) then return true, false end
    return false, false, reason
end

-- The game often refuses only because something is walking through. So put up every wall
-- that can go up right away, and meanwhile keep asking for the refused ones.
local function buildAll(walls)
    local placed, left, why = 0, walls, {}
    local giveUp = os.clock() + CONFIG.WALL_PATIENCE
    while true do
        local refused = {}
        for _, w in ipairs(left) do
            local up, mine, reason = buildWall(w)
            if mine then placed += 1 end
            if reason == "stock" then return placed, {}, true end
            if not up then
                table.insert(refused, w)
                why[w] = reason
            end
        end
        left = refused
        if #left == 0 or os.clock() > giveUp then break end
        task.wait(0.25)
    end
    for _, w in ipairs(left) do print(("[Planner] wall %s refused (%s)"):format(w.key, why[w])) end
    return placed, left, false
end

local strikes = {} -- how often a repair was refused lately, per wall
local strikeAt = {}

local function placeWalls(progress)
    local banned, placed, plan = {}, 0, nil
    for round = 1, 12 do
        local _, option, why = makePlan(banned)
        if option and plan then
            -- Moving to another ring is only worth it if it hardly costs extra walls.
            local count = wallStock()
            local need, now = #missing(option), #missing(plan)
            if need > now + (count >= need and 2 or 0) then option = nil end
        end
        if not option and not plan then ringNeedsYen = 0; ringOpen = why ~= "closed"; return nil, placed, why end
        if not option then break end -- no better ring: keepRebuilding() comes back for the rest
        plan = option
        if progress then progress(#missing(plan)) end
        local mine, refused, noStock = buildAll(plan.walls)
        placed += mine
        if noStock or #refused == 0 then break end
        -- First build: the entrance may go wherever a wall is refused. Repairs: the defenses are
        -- aimed at the entrance, so wait for passing enemies and only move it if nothing else helps.
        local settled = entrance ~= nil and entranceSeed == workspace._arena:GetAttribute("_layout_seed")
        local s, change = snapshot(), false
        for _, w in ipairs(refused) do
            -- Refusals from long ago say nothing about now.
            if os.clock() - (strikeAt[w.key] or 0) > 60 then strikes[w.key] = 0 end
            strikes[w.key], strikeAt[w.key] = (strikes[w.key] or 0) + 1, os.clock()
            if not settled or standsIn(s, w.cells) or strikes[w.key] >= 3 then
                banned[w.key], change = (settled and not standsIn(s, w.cells)) and "no" or "entrance", true
            end
        end
        if not change then break end
    end
    entrance, entranceSeed = plan.gap.key, workspace._arena:GetAttribute("_layout_seed")
    if #missing(plan) > 0 then
        ringNeedsYen = canGetWall() and 0 or #missing(plan)
        if not canGetWall() then waitFor(CONFIG.TEAM_WAIT, function() return #missing(plan) == 0 end) end
    end
    ringNeedsYen = canGetWall() and 0 or #missing(plan)
    ringOpen = #missing(plan) > 0
    return plan, placed
end

-- mazeWalls forgets a wall once it's gone; this list remembers it so it can be put back.
local function rememberRoute(w)
    local memory = shared_env.__StadiumMaze
    if memory then
        memory.built = memory.built or {}
        memory.built[w.key] = w
    end
end

-- Could enemies still walk in with this wall standing as well?
local function staysOpen(s, w)
    local b = withWalls(s.blocked, { w })
    return #(Core.doorCells(b, Core.distances(b), s.doors, s.ox, s.oz)) > 0
end

-- Spend spare free walls outside the entrance, so all lanes meet further out.
local function extendFunnel(plan)
    if not CONFIG.OUTER_FUNNEL or not plan or #missing(plan) > 0 then return 0, 0, 0 end
    local spare = wallStock() - CONFIG.KEEP_FOR_REPAIRS
    if spare <= 0 then return 0, 0, 0 end
    doing("planning the outer funnel")
    deadline = os.clock() + CONFIG.PLAN_TIME
    local s = snapshot()
    local open, leaks = Core.checkFunnel(s.blocked, plan.gap, s.doors, s.ox, s.oz)
    if open == 0 or leaks > 0 then return 0, 0, 0 end
    addCandidates(s, {})
    local walls, before, after = Core.planOuter(s.blocked, plan.gap, s.cands, s.placed, s.doors, s.ox, s.oz, math.min(spare, 6), CONFIG)
    local placed, left, giveUp = 0, walls, os.clock() + CONFIG.WALL_PATIENCE * 2
    while #left > 0 and wallStock() > 0 do
        local refused = {}
        for _, w in ipairs(left) do
            if wallStock() <= 0 then break end -- never paid for with Yen
            if staysOpen(snapshot(), w) then
                local up, mine = buildWall(w)
                if mine then
                    placed += 1
                    mazeWalls(snapshot())[w.key] = w
                    rememberRoute(w)
                elseif not up then
                    table.insert(refused, w)
                end
            end
        end
        left = refused
        if os.clock() > giveUp then break end
        if #left > 0 then task.wait(0.25) end
    end
    if #walls == 0 then return 0, 0, 0 end
    return placed, before.length, #left == 0 and after.length or before.length
end

-- Spend spare walls on a longer walk between the entrance and the base.
local function lengthenRoute(plan)
    if not CONFIG.LONGER_ROUTE or not plan or #missing(plan) > 0 then return 0, 0, 0 end
    local s = snapshot()
    local open, leaks = Core.checkFunnel(s.blocked, plan.gap, s.doors, s.ox, s.oz)
    local first = Core.innerRoute(s.blocked, plan.gap, {}, CONFIG)
    if open == 0 or leaks > 0 or not first then return 0, 0, 0 end
    local banned, placed = {}, 0
    doing("planning a longer route")
    deadline = os.clock() + CONFIG.PLAN_TIME
    for _ = 1, 4 do
        local spare = wallStock() - CONFIG.KEEP_SPARE_WALLS
        if spare <= 0 then break end
        s = addCandidates(snapshot(), banned)
        local again = false
        for _, w in ipairs((Core.planMaze(s.blocked, plan.gap, s.cands, s.placed, math.min(spare, 6), CONFIG))) do
            if halted() then error("stopped", 0) end
            local now = snapshot()
            if not isUp(now.blocked, w) then
                -- Teammates build too: check again that this wall can't shut the way in.
                local safe = Core.innerRoute(withWalls(now.blocked, { w }), plan.gap, {}, CONFIG) ~= nil
                local before = now.arena:GetAttribute("_walls")
                if safe and G.PlacementCore.arena_wall_spot_ok(w.along, w.gx, w.gz)
                    and requestWall(w, function() return now.arena:GetAttribute("_walls") ~= before end) then
                    placed += 1
                    mazeWalls(snapshot())[w.key] = w
                    rememberRoute(w)
                else
                    banned[w.key] = true
                    again = true
                    task.wait(CONFIG.ACTION_DELAY)
                    break
                end
            end
        end
        if not again then break end
    end
    local last = Core.innerRoute(snapshot().blocked, plan.gap, {}, CONFIG)
    return placed, first.length, last and last.length or first.length
end

-- A kind the game refused everywhere rests for a while before it's tried again.
local restUntil, restFor = {}, {}
local function defenseWaiting()
    if not CONFIG.PLACE_DEFENSES then return false end
    for _, kind in ipairs(CONFIG.ORDER) do
        if os.clock() >= (restUntil[kind] or 0) and defenseStock(kind) > 0 then return true end
    end
    return false
end

local function placeDefenses(plan)
    local tally = {}
    for _, kind in ipairs(CONFIG.ORDER) do
        local refused, done = {}, 0
        for _ = 1, os.clock() >= (restUntil[kind] or 0) and 20 or 0 do
            local left, d = defenseStock(kind)
            if left <= 0 or not d then break end
            -- Re-read the map every time: teammates are placing too.
            local s = snapshot()
            local env = battlefield(s, nil)
            reserveBeside(env, s, plan and plan.walls or {})
            if plan then reserveWalls(env, { plan.gap }) end
            local function valid(k, x, z) return not refused[x .. "," .. z] and legalSpot(s, k, x, z) end
            local ranked = Core.rank(kind, statsOf(kind, d), env, valid, CONFIG)
            local success, tries = false, 0
            for _, spot in ipairs(ranked) do
                if halted() then error("stopped", 0) end
                tries += 1
                if tries > 6 then break end
                if legalSpot(snapshot(), kind, spot.x, spot.z) then
                    local pos = Vector3.new(s.ox + spot.x, s.y, s.oz + spot.z)
                    local uuid, used, teamUsed = d.unit_uuid, d.item_used, d.count
                    if invoke("spawn_unit", uuid, G.Util.CFramePLV(pos, Vector3.new(spot.dir[1], 0, spot.dir[2]))) then
                        success = true
                        waitFor(2.5, function()
                            local _, e = defenseStock(kind)
                            return not e or e.unit_uuid ~= uuid or e.item_used ~= used or e.count ~= teamUsed
                        end)
                        task.wait(CONFIG.ACTION_DELAY)
                        break
                    end
                    refused[spot.x .. "," .. spot.z] = true
                    task.wait(CONFIG.ACTION_DELAY)
                end
            end
            if not success then
                restFor[kind] = math.min((restFor[kind] or 5) * 2, 60)
                restUntil[kind] = os.clock() + restFor[kind]
                print(("[Planner] no accepted spot for %s, trying again in %d s"):format(NAMES[kind], restFor[kind]))
                break
            end
            done += 1
            restFor[kind] = nil
        end
        if done > 0 then table.insert(tally, done .. " " .. NAMES[kind]) end
    end
    return tally
end

-- True once the arena, the game's modules and your defense bar are all there.
local function matchReady()
    local arena = workspace:FindFirstChild("_arena")
    if not arena or not arena:GetAttribute("_cover") or not workspace:FindFirstChild("_UNITS") then return false end
    if (arena:GetAttribute("_open_doors") or "") == "" and not arena:FindFirstChild("spawns") then return false end
    return pcall(findGame) and next(stock()) ~= nil
end
local function waitForMatch()
    if matchReady() then return end
    say("Waiting for the match to load...")
    local t = os.clock()
    repeat
        task.wait(2)
        if halted() then error("stopped", 0) end
        if matchReady() then return end
    until os.clock() - t > CONFIG.LOAD_WAIT
    findGame() -- gives the specific reason if a game module is what's missing
    error("the match didn't finish loading. Join a Heaven's Stadium match and switch it on again.", 0)
end

local function outerText(n, before, after)
    if after <= before then return (" %d outer wall(s) placed, the rest is still blocked."):format(n) end
    return (" %d outer wall(s): enemies now walk the last %d studs together instead of %d."):format(n, after, before)
end

local lastPlan = nil -- the ring in use, so later defenses keep clear of its walls and entrance
local function placeAll()
    restUntil, restFor = {}, {}
    say("Planning and placing...")
    local plan, walls, why = nil, 0, nil
    if CONFIG.PLACE_WALLS then
        plan, walls, why = placeWalls(function(n) if n > 0 then say(("Building the ring: %d wall(s) to go..."):format(n)) end end)
    end
    local extra, before, after = 0, 0, 0
    local outer, joined, joins = 0, 0, 0
    if plan then
        say("Planning the outer funnel...")
        outer, joined, joins = extendFunnel(plan)
        say("Looking for a longer route...")
        extra, before, after = lengthenRoute(plan)
    end
    lastPlan = plan
    say("Placing defenses...")
    doing("placing defenses")
    local tally = CONFIG.PLACE_DEFENSES and placeDefenses(plan) or {}
    local result
    if plan then
        local left, s = missing(plan)
        if #left > 0 then
            result = ("%d wall(s) placed, %d still missing (%s), so there is more than one way in."):format(walls, #left,
                canGetWall() and "something is in the way, still trying" or select(2, canGetWall()))
        else
            local open, leaks = Core.checkFunnel(s.blocked, plan.gap, s.doors, s.ox, s.oz)
            result = (leaks == 0 and open > 0) and ("%d wall(s) placed. Checked: every door leads to the one entrance."):format(walls)
                or ("%d wall(s) placed, but %d door(s) can still get around. Switch off and on to retry."):format(walls, leaks)
        end
    else
        result = why == "closed" and "Base already walled in." or (CONFIG.PLACE_WALLS and "No single-entrance ring found." or "Walls skipped.")
    end
    if outer > 0 then
        result ..= outerText(outer, joined, joins)
    end
    if after > before then
        result ..= (" %d extra wall(s): the walk from the entrance went from %d to %d studs."):format(extra, before, after)
    end
    say(result .. paidText() .. (#tally > 0 and " Placed " .. table.concat(tally, ", ") .. "." or " No defenses placed."))
end

local function value(name)
    local v = workspace:FindFirstChild(name)
    return v and v.Value
end
local function gameFinished()
    local data = workspace:FindFirstChild("_DATA")
    local v = data and data:FindFirstChild("GameFinished")
    return v ~= nil and v.Value == true
end
local function fieldClear()
    for _, e in ipairs(CollectionService:GetTagged("pve_units")) do
        if e.Parent == workspace._UNITS then
            local st = e:FindFirstChild("_stats")
            local hp = st and st:FindFirstChild("health")
            if not hp or hp.Value > 0 then return false end
        end
    end
    return true
end

-- Only one switch builds at a time, so they never plan around each other's half-done work.
local acting = false
local builder = nil -- the switch that is building right now
local function exclusive(fn)
    while acting do
        task.wait(0.1)
        if halted() then error("stopped", 0) end
    end
    acting = true
    builder = runs[coroutine.running()] and runs[coroutine.running()].feature
    doing("starting")
    -- If a step takes long, show what it's busy with instead of looking frozen.
    local finished = false
    task.spawn(function()
        while not finished and not closed do
            local quiet = floor(os.clock() - stepSince)
            if quiet > 8 and builder and builder.status then show(builder, ("Still %s (%d s)..."):format(step, quiet)) end
            for _ = 1, 10 do if not finished then task.wait(0.4) end end
        end
    end)
    local r = table.pack(pcall(fn))
    finished, acting, builder = true, false, nil
    if not r[1] then error(r[2], 0) end
    return table.unpack(r, 2, r.n)
end

-- Route walls we placed earlier that have been destroyed: put them back where they were.
local function restoreRoute(plan)
    local done = 0
    local broken = {}
    local s = snapshot()
    mazeWalls(s) -- starts a fresh memory on a new map
    for _, w in pairs(shared_env.__StadiumMaze.built or {}) do if not isUp(s.blocked, w) then table.insert(broken, w) end end
    table.sort(broken, function(a, b) return a.key < b.key end)
    local quiet = fieldClear()
    for _, w in ipairs(broken) do
        if halted() then error("stopped", 0) end
        if not canGetWall() or quiet and not fieldClear() then break end -- the next wave has begun
        local now = snapshot()
        local before = now.arena:GetAttribute("_walls")
        if not isUp(now.blocked, w) and staysOpen(now, w) and Core.innerRoute(withWalls(now.blocked, { w }), plan.gap, {}, CONFIG)
            and G.PlacementCore.arena_wall_spot_ok(w.along, w.gx, w.gz)
            and requestWall(w, function() return now.arena:GetAttribute("_walls") ~= before end) then
            mazeWalls(snapshot())[w.key] = w
            done += 1
        end
    end
    return done
end

-- Route walls still down after a repair (refused, or something was standing there).
local function routeBroken()
    local s = snapshot()
    for _, w in pairs(shared_env.__StadiumMaze and shared_env.__StadiumMaze.built or {}) do
        if not isUp(s.blocked, w) then return true end
    end
    return false
end

local function rebuild()
    local plan, walls, why = placeWalls()
    if not plan then
        return walls, why == "closed" and "The base is fully walled in, so there's no entrance. Remove a wall to reopen it."
            or "No walls can close the funnel right now. Trying again shortly."
    end
    local left = #missing(plan)
    if left > 0 then
        return walls, ("%d wall(s) rebuilt, %d still missing (%s)."):format(walls, left,
            canGetWall() and "something is in the way, trying again shortly" or select(2, canGetWall())) .. paidText()
    end
    walls += restoreRoute(plan)
    local outer, joined, joins = extendFunnel(plan)
    local extra, _, after = lengthenRoute(plan)
    local text = walls > 0 and ("%d wall(s) rebuilt. Back to one entrance."):format(walls) or nil
    if extra > 0 then
        text = (text and text .. " " or "") .. ("%d route wall(s) added; the walk is now %d studs."):format(extra, after)
    end
    if outer > 0 then text = (text or "") .. outerText(outer, joined, joins) end
    return walls + outer + extra, text and text .. paidText(), plan
end

local function standingWalls()
    local set = {}
    for _, w in ipairs(tostring(workspace._arena:GetAttribute("_walls") or ""):split(";")) do if w ~= "" then set[w] = true end end
    return set
end

-- The defense bar can fill up after the first round: it may still show last match's numbers when a
-- new one starts, a spot may have been blocked, or a defense was used up. Place those as they come.
local function topUpDefenses()
    if not defenseWaiting() then return end
    local tally = exclusive(function()
        doing("placing defenses")
        return placeDefenses(lastPlan)
    end)
    if #tally > 0 then say("Placed " .. table.concat(tally, ", ") .. ".") end
end

-- Best between waves: no enemies left, or the wave number just changed. With Auto Hordes the field
-- may never clear, so a wall that breaks is replaced after REPAIR_WAIT seconds in any case.
local function keepRebuilding()
    local wave, waveChanged, checked, lastSaid, wasClear = value("_wave_num"), false, nil, nil, false
    local unfinished, retryAt, freshUntil = ringOpen, 0, os.clock() + 30
    local known, brokenAt = standingWalls(), nil
    local routeTries = 0 -- a route wall may no longer fit, so only ask again a few times
    while not halted() do
        task.wait(1)
        if halted() then return end
        local now = value("_wave_num")
        if gameFinished() or (now or 0) < (wave or 0) then return end -- over, or already restarted
        if now ~= wave then wave, waveChanged = now, true end
        local placed, problem = pcall(topUpDefenses)
        if not placed and not halted() then print("[Planner] placing defenses failed, will try again: " .. tostring(problem)); task.wait(4) end
        local ok, err = pcall(function()
            local clear = fieldClear()
            if clear and not wasClear then waveChanged = true end -- the field just emptied: check the walls
            wasClear = clear
            if waveChanged then freshUntil = os.clock() + 30 end
            local up = standingWalls()
            for w in pairs(known) do if not up[w] then brokenAt, routeTries = brokenAt or os.clock(), 0 end end
            known = up
            if brokenAt then wallPending = true end
            local overdue = brokenAt ~= nil and os.clock() - brokenAt >= CONFIG.REPAIR_WAIT
            -- An unfinished ring gets another go every few seconds, a bit less often deep into a wave.
            local pause = (clear or os.clock() < freshUntil) and 0 or 6
            local again = unfinished and os.clock() > retryAt + pause and canGetWall()
            if not waveChanged and not clear and not again and not overdue then return end
            -- Only plan again if the walls or your stock changed, or a new wave began.
            local function state() return tostring(workspace._arena:GetAttribute("_walls")) .. "#" .. wallStock() .. tostring(canGetWall()) end
            if not waveChanged and not again and not overdue and state() == checked then return end
            waveChanged, brokenAt = false, nil
            local walls, text, plan = exclusive(rebuild)
            lastPlan = plan or lastPlan
            checked = state()
            unfinished, retryAt = ringOpen, os.clock() + 6
            if not unfinished and routeTries < 5 and routeBroken() then unfinished, routeTries = true, routeTries + 1 end
            wallPending = unfinished
            if text and (walls > 0 or text ~= lastSaid) then say(text) end
            lastSaid = text
        end)
        if not ok and not halted() then
            if err ~= lastSaid then print("[Planner] wall check failed, will try again: " .. tostring(err)) end
            lastSaid = err
            brokenAt = brokenAt or os.clock() -- look again soon, not only when the next wave starts
        end
    end
end

-- ===================== UNITS =====================
local radiusOf = {}
-- How many copies the game really allows, learned from its refusals. Keyed by unit type.
local learnedCap, guessedCap, suspected = {}, {}, {}

local function refusalReason(upgrading)
    for _, text in ipairs(heard) do
        if upgrading or not text:find("upgrade", 1, true) then
            for _, word in ipairs({ "unique", "of its kind", "limit", "maximum", "max ", "only place", "only have", "only be", "already placed" }) do
                if text:find(word, 1, true) then return "limit" end
            end
            if text:find("enough", 1, true) or text:find("afford", 1, true) then return "yen" end
            for _, word in ipairs({ "here", "space", "position", "overlap", "close", "spot" }) do
                if text:find("%f[%a]" .. word .. "%f[%A]") then return "spot" end
            end
            return text -- wording I don't know
        end
    end
    return nil
end

-- The Unique trait: "There can only be one..."
local function isUnique(owned)
    for _, t in pairs(type(owned.traits) == "table" and owned.traits or {}) do
        local id = type(t) == "table" and t.trait or t
        if type(id) == "string" then
            local name = id
            pcall(function() name = id .. " " .. tostring(G.TraitServiceCore.get_trait_name(id, type(t) == "table" and t.tier or nil)) end)
            if name:lower():find("unique", 1, true) then return true end
        end
    end
    return false
end

-- Your equipped units in slot order, with price, limit, range and hitbox.
local unitPriceFix = {} -- raised when the server wants more for a unit than the game's data says
local function loadout()
    local collection = G.GUIService.session and G.GUIService.session.collection
    local equipped = collection and collection.collection_profile_data and collection.collection_profile_data.equipped_units
    assert(type(equipped) == "table", "couldn't read your equipped units")
    local slots = {}
    for slot, uuid in pairs(equipped) do table.insert(slots, { n = tonumber(slot) or 99, uuid = uuid }) end
    table.sort(slots, function(a, b) return a.n == b.n and tostring(a.uuid) < tostring(b.uuid) or a.n < b.n end)
    local priceMul = 1
    pcall(function() priceMul = G.UnitServiceCore.calculate_spawn_cost_multiplier(G.GUIService.session) end)
    local list = {}
    for _, slot in ipairs(slots) do
        local owned = collection:get_unit_by_uuid(slot.uuid)
        local data = owned and G.Units[owned.unit_id]
        if data and not NAMES[owned.unit_id] then
            local range, dmg, cd = data.range or 0, data.damage or 0, data.attack_cooldown or 1
            for _, up in pairs(type(data.upgrade) == "table" and data.upgrade or {}) do
                if type(up) == "table" then
                    range = math.max(range, up.range or 0)
                    if (up.damage or 0) > dmg then dmg, cd = up.damage, up.attack_cooldown or cd end
                end
            end
            local mul = 1
            pcall(function()
                mul = G.UnitServiceCore.calculate_static_stat_multiplier(owned, owned.xp, "range", G.GUIService.session)
            end)
            if type(mul) ~= "number" or mul <= 0 then mul = 1 end
            table.insert(list, { uuid = slot.uuid, id = owned.unit_id, name = data.name or owned.unit_id, data = data,
                cost = (data.cost or 0) * priceMul * (unitPriceFix[owned.unit_id] or 1), cap = math.min(data.spawn_cap or huge, CONFIG.UNIT_COPIES, learnedCap[owned.unit_id] or huge, guessedCap[owned.unit_id] or huge),
                unique = isUnique(owned),
                range = range * mul, early = (data.range or 0) * mul, dps = dmg / math.max(cd, 0.2),
                r = radiusOf[owned.unit_id] or data.override_hitbox_radius or 1 })
        end
    end
    -- A Unique unit can't stand with any other of its kind, so it limits the whole type to one.
    local only = {}
    for _, u in ipairs(list) do if u.unique then only[u.id] = true end end
    for _, u in ipairs(list) do if only[u.id] then u.cap = math.min(u.cap, 1) end end
    local best = 0
    for _, u in ipairs(list) do best += u.dps end
    for _, u in ipairs(list) do u.weight = u.dps > 0 and 0.5 / #list + 0.5 * u.dps / best or 0 end
    return list
end

-- What stands where: my group (units I'm placing), how many of each type, and everything in the way.
local function standing(s, list)
    local mine, count, inWay = {}, {}, {}
    local wanted = {}
    for _, u in ipairs(list) do wanted[u.id] = wanted[u.id] or u end
    for _, m in ipairs(workspace._UNITS:GetChildren()) do
        if CollectionService:HasTag(m, "player_units") then
            local hit, st = m:FindFirstChild("_hitbox"), m:FindFirstChild("_stats")
            local root = hit or m:FindFirstChild("HumanoidRootPart")
            if root and st then
                local function val(n) local v = st:FindFirstChild(n); return v and v.Value end
                local e = { x = root.Position.X - s.ox, z = root.Position.Z - s.oz, r = hit and hit.Size.Z / 2 or 1,
                    square = NAMES[val("id")] ~= nil, summon = CollectionService:HasTag(m, "minion_units") or CollectionService:HasTag(m, "player_drone_unit") }
                table.insert(inWay, e)
                local u = wanted[val("id") or ""] -- by type, like the game; summons share their owner's uuid
                if u and not e.summon and val("player") == LP and not CollectionService:HasTag(m, "dying_units") then
                    count[u.id] = (count[u.id] or 0) + 1
                    radiusOf[u.id], u.r = e.r, e.r
                    e.hill = m:GetAttribute("_on_hill") == true
                    table.insert(mine, e)
                end
            end
        end
    end
    return mine, count, inWay
end

-- Asks the game itself whether this ground is allowed for this unit.
local function unitLegal(s, inWay, reserved, routeCells)
    local ground = {}
    return function(u, x, z, avoidSummons)
        for _, o in ipairs({ { 0, 0 }, { u.r, 0 }, { -u.r, 0 }, { 0, u.r }, { 0, -u.r } }) do
            local cx, cz = floor((x + o[1]) / 2), floor((z + o[2]) / 2)
            if not inside(cx, cz) or reserved[idx(cx, cz)] or routeCells[idx(cx, cz)] then return false end
        end
        for _, e in ipairs(inWay) do
            local dx, dz = abs(e.x - x), abs(e.z - z)
            if e.summon and not avoidSummons then
                -- summons wander off, so they only count once the game refuses a spot
            elseif e.square then
                if dx < u.r + e.r and dz < u.r + e.r then return false end
            elseif dx * dx + dz * dz < (u.r + e.r) ^ 2 then
                return false
            end
        end
        local key = u.id .. floor(x * 20 + 0.5) .. "," .. floor(z * 20 + 0.5)
        if ground[key] == nil then
            local spot = false
            local hit = G.PlacementCore.raycast(Vector3.new(s.ox + x, s.y + 40, s.oz + z), Vector3.new(0, -60, 0))
            if hit and G.PlacementCore.is_valid_raycast_hit(hit.Instance, u.data) and G.PlacementCore.arena_spot_ok(hit.Position) then
                spot = hit.Position
            end
            ground[key] = spot
        end
        return ground[key]
    end
end

-- The ring units belong in: the "UNIT PLACEMENT" marker when it's on screen, else around the base.
local function unitRing(s)
    local x, z, r, n = 0, 0, 0, 0
    local folder = workspace:FindFirstChild("HinaHolo")
    local parts = {}
    for _, p in ipairs(folder and folder:GetChildren() or {}) do
        if p.Name == "Seg" and p:IsA("BasePart") and p.Size.X > 1 then
            table.insert(parts, p.Position)
            x += p.Position.X - s.ox; z += p.Position.Z - s.oz; n += 1
        end
    end
    if n >= 12 then
        x /= n; z /= n
        local low, high = huge, 0
        for _, p in ipairs(parts) do
            local d = sqrt((p.X - s.ox - x) ^ 2 + (p.Z - s.oz - z) ^ 2)
            low, high = math.min(low, d), math.max(high, d)
            r += d / n
        end
        -- Only trust a clean circle near the base.
        if high - low < 1.5 and r >= 10 and r <= 30 and x * x + z * z < 20 * 20 then return x, z, r end
    end
    return 0, 0, CONFIG.UNIT_RING
end

-- Returns true and the coverage, or false and why: "limit", "maybe limit", "yen" or "no room".
local function placeUnit(u, list)
    local s = snapshot()
    local env = battlefield(s, nil)
    reserveBeside(env, s, {})
    if entrance and entranceSeed == s.seed then
        -- keep the entrance itself clear
        local along, gx, gz = entrance:match("^(%a)(%-?%d+),(%-?%d+)$")
        for _, c in ipairs(Core.openRun(s.blocked, along, tonumber(gx), tonumber(gz))) do env.reserved[idx(c[1], c[2])] = true end
    end
    local mine, _, inWay = standing(s, list)
    local allowed = unitLegal(s, inWay, env.reserved, env.T)
    local highGround = u.data.hill_unit and true or false
    local ringX, ringZ, ringR = unitRing(s)
    local frontX, frontZ = Core.front(env.lane, 10, 26)
    -- turn: how far from straight ahead (cosine), more: studs past the ring, gap: distance to the path
    local function zoneOf(turn, more, gap)
        local reach = ringR + more
        return function(x, z)
            local dx, dz = x - ringX, z - ringZ
            if dx * dx + dz * dz > (reach - u.r) ^ 2 then return false end
            if frontX and turn > -1 and x * frontX + z * frontZ < turn * sqrt(x * x + z * z) then return false end
            local span = math.ceil((gap + u.r) / 2) + 1
            local cx, cz = floor(x / 2), floor(z / 2)
            for i = cx - span, cx + span do
                for j = cz - span, cz + span do
                    if inside(i, j) and env.T[idx(i, j)] then
                        -- distance to the nearest edge of that path cell
                        local ex, ez = math.max(i * 2 - x, x - i * 2 - 2, 0), math.max(j * 2 - z, z - j * 2 - 2, 0)
                        if ex * ex + ez * ez < (gap + u.r) ^ 2 then return false end
                    end
                end
            end
            return true
        end
    end
    local gap = CONFIG.UNIT_PATH_GAP
    -- Best first: straight ahead, then the whole front half, then beside the base, then just past the ring.
    local zones = { zoneOf(0.5, 0, gap), zoneOf(0, 0, gap), zoneOf(-0.5, 0, gap), zoneOf(-1, 0, gap), zoneOf(0, 8, gap), zoneOf(-1, 8, 1) }
    if highGround then table.insert(zones, zoneOf(-1, 48, gap)) end -- there may be no high ground in the ring

    -- Units standing elsewhere (placed earlier or by hand) don't pull the group away from the base.
    local group = {}
    for _, e in ipairs(mine) do
        local near = (e.x - ringX) ^ 2 + (e.z - ringZ) ^ 2 <= (ringR + 8) ^ 2
        if (near or highGround) and (u.data.hybrid_placement or e.hill == highGround) then table.insert(group, e) end
    end

    local tries = {}
    local function legal(v, x, z) return allowed(v, x, z) end
    local function clear(v, x, z) return allowed(v, x, z, true) end
    -- Tightest first. If the game refuses: clear of summons, then side by side as if hitboxes
    -- were square, and only then looser.
    for _, way in ipairs({ { 0, false, legal }, { 0, false, clear }, { 0, true, clear }, { 0.5, false, clear }, { 1, true, clear } }) do
        for _, zone in ipairs({ zones[2], zones[4], highGround and zones[#zones] or zones[5] }) do
            local added = 0
            local function ok(v, x, z) return zone(x, z) and way[3](v, x, z) end
            for _, p in ipairs(Core.packUnit(env.lane, u, group, ok, way[1], way[2])) do
                local seen = false
                for _, q in ipairs(tries) do if abs(q.x - p.x) < 0.05 and abs(q.z - p.z) < 0.05 then seen = true; break end end
                if not seen then
                    table.insert(tries, p)
                    added += 1
                    if added == 2 then break end
                end
            end
            if added > 0 then break end
        end
    end
    if #tries == 0 then
        -- First unit, or no room left beside the group: find ground for everyone still to come.
        local fighters, left = {}, 0
        for _, o in ipairs(list) do
            if (o.data.hill_unit and true or false) == highGround then
                left += math.min(o.cap, 6)
                if o.weight > 0 then table.insert(fighters, o) end
            end
        end
        if #fighters == 0 then fighters = { { r = u.r, id = u.id, data = u.data, range = 40, early = 40, weight = 1 } } end
        left = math.clamp(left - #group, 1, 24)
        -- Room for the whole group matters most, then how far in front it stands, then coverage.
        for _, need in ipairs({ left, math.ceil(left / 2), 1 }) do
            for _, zone in ipairs(zones) do
                local function here(_, x, z) return zone(x, z) and allowed(u, x, z) end
                for k, p in ipairs(Core.unitAnchors(env.lane, fighters, left, here, group[1] or (highGround and { x = 0, z = 0 }) or nil, zone, { need })) do
                    if k > 4 then break end
                    table.insert(tries, p)
                end
                if #tries > 0 then break end
            end
            if #tries > 0 then break end
        end
    end
    local refused, copies, lastWhy = 0, 0, nil
    for _, p in ipairs(tries) do
        if halted() then error("stopped", 0) end
        local pos = allowed(u, p.x, p.z)
        if pos then
            local face, best = Vector3.new(0, 0, -1), huge
            for _, l in ipairs(env.lane) do
                local d = (l.x - p.x) ^ 2 + (l.z - p.z) ^ 2
                if d < best and d > 1 then best, face = d, Vector3.new((l.x - p.x) / sqrt(d), 0, (l.z - p.z) / sqrt(d)) end
            end
            local _, before = standing(s, list)
            before = before[u.id] or 0
            copies = before
            table.clear(heard)
            if invoke("spawn_unit", u.uuid, G.Util.CFramePLV(pos, face)) then
                waitFor(2, function()
                    local _, now = standing(s, list)
                    return (now[u.id] or 0) > before
                end)
                task.wait(CONFIG.ACTION_DELAY)
                return true, Core.coverage(env.lane, p.x, p.z, u.range)
            end
            task.wait(CONFIG.ACTION_DELAY) -- the reason can arrive just after the refusal
            local why = refusalReason()
            if why == "limit" or why == "yen" then return false, why end
            -- The same unknown message at two different spots isn't about the spot.
            if why and why ~= "spot" and why == lastWhy and before > 0 then return false, "maybe limit" end
            lastWhy = why
            if why ~= "spot" then refused += 1 end
            if #listeners == 0 and before > 0 and refused >= 2 then return false, "maybe limit" end -- can't hear reasons
        end
    end
    if refused > 0 and refused >= #tries and copies > 0 then return false, "maybe limit" end
    return false, "no room"
end

local function autoUnits()
    guessedCap, suspected = {}, {} -- switching on again gives guesses another chance
    local placed, skip, wave, total, lastSaid = {}, {}, value("_wave_num"), 0, nil
    local function once(text) if text ~= lastSaid then lastSaid = text; say(text) end end
    while not halted() do
        if gameFinished() or (value("_wave_num") or 0) < (wave or 0) then return end -- over, or already restarted
        if value("_wave_num") ~= wave then wave, skip = value("_wave_num"), {} end
        local list = loadout()
        assert(#list > 0, "you have no units equipped")
        local _, count = standing(snapshot(), list)
        -- One of each first, then second copies, in slot order. Sold units stay sold.
        local nextUnit = nil
        for _, u in ipairs(list) do
            placed[u.id] = math.max(placed[u.id] or 0, count[u.id] or 0)
            if placed[u.id] < u.cap and not skip[u.id] and (not nextUnit or placed[u.id] < placed[nextUnit.id]
                or u.id == nextUnit.id and u.unique and not nextUnit.unique) then
                nextUnit = u
            end
        end
        unitFund = nextUnit and nextUnit.cost + CONFIG.UNIT_KEEP_YEN or 0
        if not nextUnit then
            once(("Done: %d unit(s) placed. Checking again each wave."):format(total))
            task.wait(1)
        elseif yen() - nextUnit.cost < CONFIG.UNIT_KEEP_YEN + wallFund() then
            once(wallFund() > 0 and ("%d placed. Saving Yen for a broken wall first."):format(total) or ("%d placed. Saving for %s (%d Yen)."):format(total, nextUnit.name, nextUnit.cost))
            task.wait(0.5)
        else
            local ok, cover = exclusive(function()
                -- Walls may have used the Yen while this waited its turn.
                if yen() - nextUnit.cost < CONFIG.UNIT_KEEP_YEN + wallFund() then return false, "yen" end
                return placeUnit(nextUnit, list)
            end)
            if ok then
                placed[nextUnit.id] += 1
                suspected[nextUnit.id] = nil
                total += 1
                once(("Placed %s by the base, its range covers %d%% of the enemy route."):format(nextUnit.name, floor(cover * 100 + 0.5)))
            else
                local why, id = cover, nextUnit.id
                local have = count[id] or 0
                skip[id] = why ~= "yen" or nil -- leave it alone for the rest of this wave, unless it's only a matter of Yen
                if why == "maybe limit" then
                    suspected[id] = (suspected[id] or 0) + 1
                else
                    suspected[id] = nil
                end
                local guessed = (suspected[id] or 0) >= 2
                if have > 0 and (why == "limit" or guessed) then
                    if guessed then guessedCap[id] = have else learnedCap[id] = have end
                    print(("[Planner] %s: the game allows %d, so no more of it."):format(nextUnit.name, have))
                elseif why == "yen" then
                    if yen() >= nextUnit.cost + CONFIG.UNIT_KEEP_YEN + wallFund() then unitPriceFix[id] = math.min((unitPriceFix[id] or 1) * 1.15, 4) end
                    task.wait(2)
                else
                    print(("[Planner] %s not placed (%s), trying again next wave"):format(nextUnit.name, tostring(why)))
                end
            end
        end
    end
end

-- ===================== UPGRADES =====================
-- Damage per second at an upgrade level, from the game's unit data. Levels only list what changes.
local function levelStats(data, level)
    local dmg, cd, farm = data.damage or 0, data.attack_cooldown or 1, data.farm_amount or 0
    for n = 1, level do
        local up = data.upgrade[n]
        if type(up) == "table" then dmg, cd, farm = up.damage or dmg, up.attack_cooldown or cd, up.farm_amount or farm end
    end
    return dmg / math.max(cd, 0.2), farm, dmg
end

-- My placed units that can still be upgraded, with what the next level costs and is worth.
local function upgradable(priceFix)
    local list = {}
    local collection = G.GUIService.session and G.GUIService.session.collection
    for _, m in ipairs(workspace._UNITS:GetChildren()) do
        local st = m:FindFirstChild("_stats")
        if st and CollectionService:HasTag(m, "player_units") and not CollectionService:HasTag(m, "minion_units")
            and not CollectionService:HasTag(m, "player_drone_unit") and not CollectionService:HasTag(m, "dying_units") then
            local function val(n) local v = st:FindFirstChild(n); return v and v.Value end
            local id = val("id")
            local data = id and not NAMES[id] and G.Units[id]
            -- Units on the game's own auto-upgrade are left to the game.
            if data and val("player") == LP and type(data.upgrade) == "table" and not data._defense and (m:GetAttribute("_auto_upgrade") == nil or LP:GetAttribute("_auto_upgrade_paused") == true) then
                local level = val("upgrade") or 0
                local info, isMax = data.upgrade[level + 1], data.upgrade[level + 1] == nil
                pcall(function()
                    local owned = collection:get_unit_by_uuid(val("uuid"))
                    if owned then info, isMax = G.GUIService.get_next_upgrade_info(m, owned) end
                end)
                if not isMax and type(info) == "table" then
                    local mul = 1
                    pcall(function() mul = G.UnitServiceCore.calculate_upgrade_cost_multiplier(m, G.GUIService.session) end)
                    if type(mul) ~= "number" then mul = 1 end
                    mul *= priceFix[id] or 1
                    local u = { m = m, id = id, name = data.name or id, level = level, cost = type(info.cost) == "number" and math.ceil(info.cost * mul) or nil,
                        worth = 0, payback = huge }
                    -- Traits and buffs scale every level alike: compare what it has now with the plain numbers.
                    local dps, farm, dmg = levelStats(data, level)
                    local boost = dmg > 0 and (val("damage") or 0) > 0 and val("damage") / dmg or 1
                    local farmBoost = farm > 0 and (val("farm_amount") or 0) > 0 and val("farm_amount") / farm or 1
                    local total = 0
                    -- A weak level can lead to a strong one, so look a few levels ahead.
                    for n = level + 1, math.min(#data.upgrade, level + 4) do
                        local price = n == level + 1 and u.cost or (data.upgrade[n].cost or 0) * mul
                        total += price or 0
                        local d2, f2 = levelStats(data, n)
                        if total > 0 then
                            u.worth = math.max(u.worth, (d2 - dps) * boost / total)
                            if f2 > farm then u.payback = math.min(u.payback, total / ((f2 - farm) * farmBoost)) end
                        end
                    end
                    table.insert(list, u)
                end
            end
        end
    end
    -- Farms that soon pay for themselves, then the most damage per Yen, then the cheapest.
    table.sort(list, function(a, b)
        local fa, fb = a.payback <= CONFIG.FARM_WAVES, b.payback <= CONFIG.FARM_WAVES
        if fa ~= fb then return fa end
        if fa and a.payback ~= b.payback then return a.payback < b.payback end
        if not fa and a.worth ~= b.worth then return a.worth > b.worth end
        return (a.cost or huge) < (b.cost or huge)
    end)
    return list
end

-- Yen that walls and new units need more than upgrades do.
local function upgradeReserve()
    local keep = wallFund()
    local count, price = wallStock()
    if defenseOn() and CONFIG.BUY_WALLS and count <= 0 and price and price <= CONFIG.WALL_MAX_PRICE then
        -- The full price while a wall is down, otherwise only a limited sum for the next one.
        keep = math.max(keep, (wallPending and price or math.min(price, CONFIG.UPGRADE_WALL_RESERVE)) + CONFIG.WALL_KEEP_YEN)
    end
    return CONFIG.UPGRADE_KEEP_YEN + keep + unitFund
end

local function autoUpgrade()
    local wave, total, lastSaid = value("_wave_num"), 0, nil
    local priceFix, waitUntil, refusals = {}, {}, {}
    local function once(text) if text ~= lastSaid then lastSaid = text; say(text) end end
    while not halted() do
        if gameFinished() or (value("_wave_num") or 0) < (wave or 0) then return end -- over, or already restarted
        wave = value("_wave_num")
        local pick, resting = nil, false
        for _, u in ipairs(upgradable(priceFix)) do
            if os.clock() < (waitUntil[u.m] or 0) then resting = true elseif not pick then pick = u end
        end
        if acting then
            task.wait(0.5) -- walls or units are being placed: don't spend their Yen meanwhile
        elseif not pick then
            once(resting and ("%d upgrade(s) bought. The game refused the rest for now, trying again soon."):format(total)
                or ("%d upgrade(s) bought. Nothing left to upgrade right now."):format(total))
            task.wait(1)
        elseif yen() - (pick.cost or 1) < upgradeReserve() then
            local keep = upgradeReserve() - CONFIG.UPGRADE_KEEP_YEN
            once(("%d upgrade(s) bought. Saving for %s level %d (%s Yen%s)."):format(total, pick.name, pick.level + 1, pick.cost and tostring(pick.cost) or "?",
                keep > 0 and (", after %d for walls or new units"):format(keep) or ""))
            task.wait(0.5)
        else
            local function level() local v = pick.m:FindFirstChild("_stats"); v = v and v:FindFirstChild("upgrade"); return v and v.Value or 0 end
            table.clear(heard)
            local ok = invoke("upgrade_unit_ingame", pick.m)
            -- Wait for the new level to arrive, so the same one isn't bought twice.
            local up = waitFor(ok and 2 or 0.5, function() return level() > pick.level end)
            if ok or up then
                total += 1
                refusals[pick.m] = nil
                once(("%d upgrade(s) bought. Last: %s to level %d."):format(total, pick.name, pick.level + 1))
            elseif pick.m.Parent then
                local n = (refusals[pick.m] or 0) + 1
                refusals[pick.m] = n
                -- It may cost more than the game's data says: ask again once there's clearly more Yen.
                if refusalReason(true) == "yen" then priceFix[pick.id] = math.min((priceFix[pick.id] or 1) * 1.15, 4) end
                waitUntil[pick.m] = os.clock() + math.min(2 ^ n, 60)
                if n == 1 then print(("[Planner] %s not upgraded (%s), trying again later"):format(pick.name, tostring(heard[1] or "the server said no"))) end
            end
            task.wait(CONFIG.ACTION_DELAY)
        end
    end
end

-- ===================== SWITCHES =====================
local function newFeature(name, body)
    local f = { name = name }
    local current = nil
    local function start()
        local run = { feature = f, cancelled = false }
        current = run
        task.spawn(function()
            runs[coroutine.running()] = run
            local ok, err = pcall(body)
            current = nil
            if closed then return end
            if run.cancelled then
                -- Switched off. If it was switched back on meanwhile, begin again now.
                if f.wanted then start() else show(f, "Off.") end
                return
            end
            if not ok then show(f, "Stopped: " .. tostring(err)) end
            f.wanted = false
            f.toggle:Set(false, false)
        end)
    end
    function f.set(on)
        f.wanted = on
        if not on then
            if current then
                current.cancelled = true
                show(f, "Stopping...")
            end
        elseif not current then
            start() -- if an old run is still stopping, it starts the new one itself
        end
    end
    return f
end
-- Runs play() for this match and again for every later one in the same server, so a switch
-- stays on when a match ends. The next match must look the same for `settle` seconds first.
local function eachMatch(settle, play, reset)
    waitForMatch()
    while true do
        if not gameFinished() then
            local ok, err = pcall(play)
            if halted() then return end
            -- A map being taken down can break anything halfway: that isn't a reason to switch off.
            if not ok and not gameFinished() and matchReady() then error(err, 0) end
        end
        say("Match over. Waiting for the next one...")
        local since, last = os.clock(), nil
        repeat
            task.wait(1)
            if halted() then return end
            local now = nil
            if not gameFinished() and matchReady() then
                local arena = workspace._arena
                now = tostring(arena:GetAttribute("_layout_seed")) .. tostring(arena:GetAttribute("_cover"))
            end
            if now == nil or now ~= last then since, last = os.clock(), now end
        until last and os.clock() - since >= settle
        reset()
    end
end

local defense = newFeature("Auto defense", function()
    eachMatch(3, function()
        local ok, err = pcall(function()
            exclusive(placeAll)
            if CONFIG.REBUILD_WALLS and CONFIG.PLACE_WALLS then
                keepRebuilding()
            else
                local wave = value("_wave_num") or 0
                while not halted() and not gameFinished() and (value("_wave_num") or 0) >= wave do task.wait(1); pcall(topUpDefenses) end
            end
        end)
        ringNeedsYen, wallPending = 0, false -- nobody is saving for walls any more
        if not ok then error(err, 0) end
    end, function()
        -- Last match's walls and entrance are gone: plan from scratch.
        shared_env.__StadiumMaze, lastDoors, entrance, entranceSeed = nil, nil, nil, nil
    end)
end)
-- Settles a little longer than the defense, so units are placed around the finished route.
local units = newFeature("Auto units", function()
    local ok, err = pcall(eachMatch, 6, function()
        local fine, why = pcall(autoUnits)
        unitFund = 0
        if not fine then error(why, 0) end
    end, function() learnedCap = {} end)
    unitFund = 0 -- nobody is saving for units any more
    if not ok then error(err, 0) end
end)

local upgrades = newFeature("Auto upgrade", function() eachMatch(6, autoUpgrade, function() end) end)
defenseOn = function() return defense.wanted == true end

-- Pinned to the exact WindUI version (1.6.66) this was written against.
local WINDUI = "https://raw.githubusercontent.com/Footagesus/WindUI/d2c9bac5f96f997418d680d19cb759892542e492/dist/main.lua"
local loaded, WindUI = pcall(function() return loadstring(game:HttpGet(WINDUI))() end)
if not loaded or type(WindUI) ~= "table" then
    warn("[Planner] couldn't download the WindUI menu, execute again in a moment: " .. tostring(WindUI))
    shutDown()
    return
end
local function menuVisible(on) pcall(function() WindUI.ScreenGui.Enabled = on end) end
if CONFIG.START_HIDDEN then menuVisible(false) end -- no flash while it's being built
window = WindUI:CreateWindow({
    Title = "Stadium Planner",
    Author = "Heaven's Stadium",
    Icon = "shield",
    Folder = "StadiumPlanner",
    Theme = "Dark",
    Size = UDim2.fromOffset(480, 380),
    MinSize = Vector2.new(420, 260),
    SideBarWidth = 140,
    ToggleKey = CONFIG.WINDOW_KEY,
    -- The on-screen icon, for phones and tablets but shown on PC too.
    OpenButton = { Icon = "shield", OnlyIcon = true, OnlyMobile = false, Scale = CONFIG.ICON_SCALE,
        Position = UDim2.new(0, 60, 0.35, 0) },
})
-- WindUI's icon only opens the window and hides meanwhile. Make it stay and close the window too.
local dragged = false -- the icon's latest press moved it, so the click that comes with it isn't a tap
pcall(function()
    local open = window.Open
    window.Open = function(self, ...)
        if dragged then return end -- only the icon's click gets here, the key uses Toggle below
        if self.Closed == false then return self:Close() end
        return open(self, ...)
    end
    window.Toggle = function(self)
        if self.Closed == false then return self:Close() end
        return open(self)
    end
    window:OnOpen(function()
        task.wait(0.2) -- WindUI hides the icon just after this
        if not window.Destroyed then window.OpenButtonMain:Visible(true) end
    end)
end)
-- Only the shield: hide WindUI's drag handle and divider, the only plain frames in the button.
-- (Its own Draggable = false setting is ignored in this version.)
local onlyShield, shieldError = pcall(function()
    for _, part in ipairs(window.OpenButtonMain.Button:GetChildren()) do
        if part:IsA("Frame") then part.Visible = false end
    end
end)
if not onlyShield then warn("[Planner] couldn't hide the icon's drag handle: " .. tostring(shieldError)) end
-- The whole icon can be dragged instead.
local canDrag, dragError = pcall(function()
    local input = game:GetService("UserInputService")
    local button = window.OpenButtonMain.Button
    local holder = button.Parent
    local held, from, x0, y0 = nil, nil, 0, 0
    -- Its place is remembered as a share of the screen, so it also fits another window size or device.
    local ICON_FILE = "StadiumPlanner_icon.txt"
    pcall(function()
        if isfile and not isfile(ICON_FILE) then return end
        local x, y = string.match(readfile(ICON_FILE), "^([%d%.]+) ([%d%.]+)")
        x, y = tonumber(x), tonumber(y)
        if x and y then holder.Position = UDim2.new(math.clamp(x, 0.03, 0.97), 0, math.clamp(y, 0.06, 0.94), 0) end
    end)
    local function rememberPlace()
        local screen, p = workspace.CurrentCamera.ViewportSize, holder.Position
        local ok, err = pcall(function()
            writefile(ICON_FILE, ("%.4f %.4f"):format(p.X.Scale + p.X.Offset / screen.X, p.Y.Scale + p.Y.Offset / screen.Y))
        end)
        if not ok then warn("[Planner] couldn't save the icon's place: " .. tostring(err)) end
    end
    table.insert(iconListeners, button.TextButton.InputBegan:Connect(function(i)
        if i.UserInputType ~= Enum.UserInputType.MouseButton1 and i.UserInputType ~= Enum.UserInputType.Touch then return end
        local screen, p = workspace.CurrentCamera.ViewportSize, holder.Position
        held, from, dragged = i, i.Position, false
        x0, y0 = p.X.Scale * screen.X + p.X.Offset, p.Y.Scale * screen.Y + p.Y.Offset
    end))
    table.insert(iconListeners, input.InputChanged:Connect(function(i)
        if not held then return end
        -- A finger is followed by its own touch, so a second finger moving the camera doesn't matter.
        if held.UserInputType == Enum.UserInputType.Touch and i ~= held then return end
        if held.UserInputType ~= Enum.UserInputType.Touch and i.UserInputType ~= Enum.UserInputType.MouseMovement then return end
        local dx, dy = i.Position.X - from.X, i.Position.Y - from.Y
        if not dragged and dx * dx + dy * dy < 64 then return end -- a tap is never perfectly still
        dragged = true
        local screen, half = workspace.CurrentCamera.ViewportSize, holder.AbsoluteSize
        local mx, my = math.max(half.X / 2, 10), math.max(half.Y / 2, 10)
        holder.Position = UDim2.new(0, math.clamp(x0 + dx, mx, math.max(screen.X - mx, mx)), 0, math.clamp(y0 + dy, my, math.max(screen.Y - my, my)))
    end))
    table.insert(iconListeners, input.InputEnded:Connect(function(i)
        if not held or i ~= held and i.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
        held = nil
        if dragged then rememberPlace() end
    end))
end)
if not canDrag then warn("[Planner] the icon can't be dragged: " .. tostring(dragError)) end
window:OnDestroy(shutDown)
local tab = window:Tab({ Title = "Defense", Icon = "shield" })
-- Switch positions are remembered in the executor's workspace folder, one "name=on" line each.
-- Only the user's own clicks are saved: a switch turning itself off after an error stays on next time.
local SAVE_FILE = "StadiumPlanner_switches.txt"
local saved = {}
pcall(function()
    if isfile and not isfile(SAVE_FILE) then return end
    for name, state in string.gmatch(readfile(SAVE_FILE), "([^\r\n=]+)=(%a+)") do
        if state == "on" or state == "off" then saved[name] = state == "on" end
    end
end)
local function remember(name, on)
    saved[name] = on
    local lines = {}
    for n, v in pairs(saved) do table.insert(lines, n .. "=" .. (v and "on" or "off")) end
    table.sort(lines)
    local ok, err = pcall(function() writefile(SAVE_FILE, table.concat(lines, "\n")) end)
    if not ok then warn("[Planner] couldn't save the switches: " .. tostring(err)) end
end
if saved["Pay for walls"] ~= nil then CONFIG.BUY_WALLS = saved["Pay for walls"] end

local function addSwitch(feature, desc)
    feature.toggle = tab:Toggle({ Title = feature.name, Desc = desc, Value = saved[feature.name] == true, Callback = function(on)
        remember(feature.name, on)
        feature.set(on)
    end })
    feature.status = tab:Paragraph({ Title = feature.name .. " status", Desc = "Off." })
end
addSwitch(defense, "Places walls and defenses, then rebuilds broken walls between waves")
tab:Toggle({ Title = "Pay for walls", Value = CONFIG.BUY_WALLS, Callback = function(on)
        CONFIG.BUY_WALLS = on
        remember("Pay for walls", on)
    end,
    Desc = "When your free walls run out, Auto defense spends Yen to replace destroyed walls. Each one costs more than the last." })
addSwitch(units, "Places your equipped units in a tight group in front of the base, off the enemy path. Spends Yen.")
addSwitch(upgrades, "Upgrades your placed units, best damage per Yen first. Broken walls and new units come before it.")
window:SelectTab(1)
-- Carry on where the user left off. Defense goes first so the units are placed around its route.
for _, feature in ipairs({ defense, units, upgrades }) do
    if saved[feature.name] then feature.set(true) end
end
-- Last, so the switches above don't wait for it. WindUI opens the window by itself first.
task.spawn(function()
    task.wait(0.3)
    if closed then return end
    if CONFIG.START_HIDDEN then
        pcall(function() if not window.Closed then window:Close() end end)
        task.wait(0.6)
        menuVisible(true)
        print("[Planner] The menu is hidden. Press Left Alt or tap the shield icon to open it.")
    else
        pcall(function() window.OpenButtonMain:Visible(true) end)
    end
end)
