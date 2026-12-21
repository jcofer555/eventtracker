--[[
winsnap: window snapping shared by jcofer555's Ashita v4 addons
(eventtracker, mapnotes, xmacro, infomanager).

Every addon has its own Lua state, so the windows' spots are shared through a small block of
named memory inside the game process. Each addon writes where its windows are every frame.
While you drag a window, its edges snap to the edges of any other window from any of these
addons (and to the screen edges) when they come within a few pixels.

Use: require('winsnap').install('addonname') once, after require('imgui'). It wraps
imgui.Begin, so every window of the addon takes part without other changes.
The same file is copied into each addon; keep the copies identical (VERSION below).
]]--

local ffi   = require('ffi');
local imgui = require('imgui');

local M = { VERSION = 1 };

local SNAP_PX  = 10;    -- how close an edge must come before it snaps
local LIVE_MS  = 300;   -- a window not drawn for this long is ignored (closed or hidden)
local STALE_MS = 10000; -- a slot not updated for this long can be reused
local SLOTS    = 128;

-- Own names (with __asm__ redirects) so these never clash with another module's ffi.cdef.
pcall(ffi.cdef, [[
    void*         winsnap_CreateFileMappingA(void* h, void* sa, unsigned long prot, unsigned long hi, unsigned long lo, const char* name) __asm__("CreateFileMappingA");
    void*         winsnap_MapViewOfFile(void* h, unsigned long access, unsigned long hi, unsigned long lo, size_t bytes) __asm__("MapViewOfFile");
    unsigned long winsnap_GetTickCount(void) __asm__("GetTickCount");
    unsigned long winsnap_GetCurrentProcessId(void) __asm__("GetCurrentProcessId");
    typedef struct { uint32_t stamp; uint32_t used; char key[64]; float x, y, w, h; } winsnap_slot_t;
    typedef struct { uint32_t magic; uint32_t count; winsnap_slot_t slot[128]; } winsnap_table_t;
]]);

local tbl       = nil;   -- the shared table (nil if it could not be opened)
local addon_key = 'addon';
local mine      = { };   -- key -> slot index (0-based)
local track     = { };   -- window name -> { x, y, w, h, drag }

local function Now()
    return tonumber(ffi.C.winsnap_GetTickCount());
end

local function Age(now, stamp)
    local d = now - stamp;
    if (d < 0) then d = d + 4294967296; end
    return d;
end

local function Open()
    local ok, res = pcall(function ()
        local name = string.format('Local\\AshitaWinSnap%d_%d', M.VERSION, tonumber(ffi.C.winsnap_GetCurrentProcessId()));
        local invalid = ffi.cast('void*', ffi.cast('intptr_t', -1));
        local size = ffi.sizeof('winsnap_table_t');
        local h = ffi.C.winsnap_CreateFileMappingA(invalid, nil, 0x04, 0, size, name); -- PAGE_READWRITE
        if (h == nil) then return nil; end
        local p = ffi.C.winsnap_MapViewOfFile(h, 0xF001F, 0, 0, size);                -- FILE_MAP_ALL_ACCESS
        if (p == nil) then return nil; end
        return ffi.cast('winsnap_table_t*', p);
    end);
    if (ok) then return res; end
    return nil;
end

local function Pair(a, b)
    if (type(a) == 'table') then return a.x or a[1], a.y or a[2]; end
    if (type(a) == 'userdata') then return a.x, a.y; end
    return a, b;
end

-- Finds (or claims) the shared slot for one of our windows.
local function Slot(key, now)
    local i = mine[key];
    if (i ~= nil) then
        local s = tbl.slot[i];
        if (s.used == 1 and ffi.string(s.key) == key) then return s; end
        mine[key] = nil;
    end
    local free = nil;
    for j = 0, SLOTS - 1 do
        local s = tbl.slot[j];
        if (s.used == 1 and ffi.string(s.key) == key) then mine[key] = j; return s; end
        if (free == nil and (s.used ~= 1 or Age(now, s.stamp) > STALE_MS)) then free = j; end
    end
    if (free == nil) then return nil; end
    local s = tbl.slot[free];
    ffi.fill(s.key, 64, 0);
    ffi.copy(s.key, key:sub(1, 63));
    s.used = 1;
    mine[key] = free;
    return s;
end

-- Distance to move one axis so an edge lines up, or nil when nothing is close enough.
-- a0/a1 = our edges on this axis, b0/b1 = our edges on the other axis.
local function Best(cur, delta)
    if (math.abs(delta) <= SNAP_PX and (cur == nil or math.abs(delta) < math.abs(cur))) then return delta; end
    return cur;
end

local function Near(a0, a1, b0, b1)
    return a0 <= b1 + SNAP_PX and b0 <= a1 + SNAP_PX;
end

local function SnapAxis(lo, hi, olo, ohi, other_lo, other_hi, olo2, ohi2, best)
    -- Side by side: our low edge to their high edge and the reverse, when the other axis overlaps.
    if (Near(other_lo, other_hi, olo2, ohi2)) then
        best = Best(best, ohi - lo);
        best = Best(best, olo - hi);
    end
    -- Stacked: line up the same edges, when the windows touch on the other axis.
    if (math.abs(other_lo - ohi2) <= SNAP_PX or math.abs(other_hi - olo2) <= SNAP_PX) then
        best = Best(best, olo - lo);
        best = Best(best, ohi - hi);
    end
    return best;
end

local function Snap(key, x, y, w, h, now)
    local others = { };
    for j = 0, SLOTS - 1 do
        local s = tbl.slot[j];
        if (s.used == 1 and s.w > 0 and s.h > 0 and Age(now, s.stamp) <= LIVE_MS and ffi.string(s.key) ~= key) then
            others[#others + 1] = { s.x, s.y, s.w, s.h };
        end
    end
    local ok, sw, sh = pcall(function () return Pair(imgui.GetIO().DisplaySize); end);

    local dx = nil;
    for _, o in ipairs(others) do
        dx = SnapAxis(x, x + w, o[1], o[1] + o[3], y, y + h, o[2], o[2] + o[4], dx);
    end
    if (ok and type(sw) == 'number' and sw > 0) then
        dx = Best(dx, 0 - x);
        dx = Best(dx, sw - (x + w));
    end
    x = x + (dx or 0);

    local dy = nil;
    for _, o in ipairs(others) do
        dy = SnapAxis(y, y + h, o[2], o[2] + o[4], x, x + w, o[1], o[1] + o[3], dy);
    end
    if (ok and type(sh) == 'number' and sh > 0) then
        dy = Best(dy, 0 - y);
        dy = Best(dy, sh - (y + h));
    end
    y = y + (dy or 0);

    return x, y, (dx ~= nil and dx ~= 0) or (dy ~= nil and dy ~= 0);
end

local function SetPos(name, x, y)
    local always = ImGuiCond_Always or 1;
    if (pcall(imgui.SetWindowPos, { x, y }, always)) then return; end
    pcall(imgui.SetWindowPos, name, { x, y }, always);
end

-- Called right after every imgui.Begin of this addon (the window is current).
local function AfterBegin(name)
    if (tbl == nil or type(name) ~= 'string') then return; end
    local x, y = Pair(imgui.GetWindowPos());
    local w, h = Pair(imgui.GetWindowSize());
    if (type(x) ~= 'number' or type(w) ~= 'number') then return; end
    local now = Now();
    local key = addon_key .. ':' .. name;

    local t = track[name];
    if (t == nil) then t = { x = x, y = y, w = w, h = h, drag = false }; track[name] = t; end
    local down = imgui.IsMouseDown(0);
    if (not down) then
        t.drag = false;
    elseif (imgui.IsMouseClicked ~= nil and imgui.IsMouseClicked(0) and imgui.IsWindowHovered(1)) then
        t.drag = true; -- pressed on this window (or one of its child areas): a move may start
    end

    if (t.drag and down and (x ~= t.x or y ~= t.y) and math.abs(w - t.w) < 0.5 and math.abs(h - t.h) < 0.5) then
        local nx, ny, moved = Snap(key, x, y, w, h, now);
        if (moved) then
            SetPos(name, nx, ny);
            x, y = nx, ny;
        end
    end
    t.x, t.y, t.w, t.h = x, y, w, h;

    local s = Slot(key, now);
    if (s ~= nil) then
        s.x, s.y, s.w, s.h = x, y, w, h;
        s.stamp = now;
    end
end

-- For a window an addon moves itself (by its own drag code): where (x, y) snaps to.
-- name is the window's Begin title; its size is the one seen on the last frame.
function M.snap(name, x, y)
    local t = track[name];
    if (tbl == nil or t == nil or type(x) ~= 'number' or type(y) ~= 'number') then return x, y; end
    local ok, nx, ny = pcall(Snap, addon_key .. ':' .. tostring(name), x, y, t.w, t.h, Now());
    if (ok and type(nx) == 'number') then return nx, ny; end
    return x, y;
end

-- Frees our slots (on unload), so other addons stop snapping to windows that are gone.
local function Release()
    if (tbl == nil) then return; end
    for key, i in pairs(mine) do
        local s = tbl.slot[i];
        if (s.used == 1 and ffi.string(s.key) == key) then s.used = 0; s.stamp = 0; end
    end
    mine = { };
end

function M.install(name)
    if (M.installed) then return M; end
    M.installed = true;
    addon_key = tostring(name or (addon and addon.name) or 'addon');
    tbl = Open();
    if (tbl == nil) then return M; end
    local orig = imgui.Begin;
    local ok = pcall(function ()
        imgui.Begin = function (title, ...)
            local a, b = orig(title, ...);
            pcall(AfterBegin, title);
            return a, b;
        end;
    end);
    if (not ok or imgui.Begin == orig) then tbl = nil; return M; end
    pcall(function ()
        ashita.events.register('unload', 'winsnap_unload_' .. addon_key, function ()
            Release();
            pcall(function () imgui.Begin = orig; end);
        end);
    end);
    return M;
end

return M;
