--[[
winsnap - windows that snap to each other, across addons.

The same file ships with mapnotes, xmacro, eventtracker and infomanager. Each addon tells it
where its windows are every frame; the spots are shared through Ashita's in-memory
configuration store (alias 'winsnap'), so every addon can see every other addon's windows.
While you drag a window, it snaps to the edges of the other windows (side by side, stacked,
or lined up) and to the edges of the screen once it gets within a few pixels.

Use:
    local winsnap = require('winsnap');

    -- A window that ImGui moves when you drag it:
    winsnap.Before('myaddon:main');                 -- right before imgui.Begin
    if (imgui.Begin('Main', open)) then
        winsnap.After('myaddon:main');              -- first thing inside the window
        ...

    -- A window or panel you move with your own drag code:
    x, y = winsnap.Snap('myaddon:panel', x, y, w, h);  -- while dragging
    winsnap.Publish('myaddon:panel', x, y, w, h);      -- every frame it is shown
]]--

local imgui = require('imgui');

local M = { };

local VERSION   = 1;
local ALIAS     = 'winsnap';
local RANGE     = 10;     -- pixels: how close an edge must be to snap
local STALE     = 1.0;    -- seconds: a window not reported for this long is gone (closed, addon unloaded)
local REFRESH   = 0.25;   -- seconds: report an unmoved window at least this often

local own_hash      = { };    -- key -> { x, y, w, h, t } for this addon's windows
local sent_hash     = { };    -- key -> { str, t } last value written to the shared store
local listed_hash   = { };    -- keys already in the shared index
local drag_hash     = { };    -- key -> drag state (Before / After)
local index_str     = nil;    -- last index string read

local function Now()
    return os.clock();
end

local function Pair(a, b)
    if (type(a) == 'table') then return tonumber(a.x or a[1]), tonumber(a.y or a[2]); end
    if (type(a) == 'userdata' or type(a) == 'cdata') then
        local ok, x, y = pcall(function () return a.x, a.y; end);
        if (ok) then return tonumber(x), tonumber(y); end
        return nil, nil;
    end
    return tonumber(a), tonumber(b);
end

local function Cfg()
    local ok, cfg = pcall(function () return AshitaCore:GetConfigurationManager(); end);
    if (ok) then return cfg; end
    return nil;
end

local function GetStr(cfg, section, key)
    local ok, v = pcall(function () return cfg:GetString(ALIAS, section, key); end);
    if (ok and type(v) == 'string') then return v; end
    return nil;
end

local function SetStr(cfg, section, key, value)
    pcall(function () cfg:SetValue(ALIAS, section, key, value); end);
end

-- Snapping can be turned off for every addon at once (see M.SetEnabled).
function M.IsEnabled()
    local cfg = Cfg();
    if (cfg == nil) then return true; end
    return GetStr(cfg, 'opt', 'off') ~= '1';
end

function M.SetEnabled(on)
    local cfg = Cfg();
    if (cfg ~= nil) then SetStr(cfg, 'opt', 'off', on and '0' or '1'); end
end

-- Report where a window is (screen pixels). Call it every frame the window is shown.
function M.Publish(key, x, y, w, h)
    if (key == nil or x == nil or y == nil or w == nil or h == nil) then return; end
    local t = Now();
    own_hash[key] = { x = x, y = y, w = w, h = h, t = t };
    local cfg = Cfg();
    if (cfg == nil) then return; end
    local str = ('%d,%d,%d,%d'):format(math.floor(x + 0.5), math.floor(y + 0.5), math.floor(w + 0.5), math.floor(h + 0.5));
    local sent = sent_hash[key];
    if (sent ~= nil and sent.str == str and (t - sent.t) < REFRESH) then return; end
    sent_hash[key] = { str = str, t = t };
    SetStr(cfg, 'rects', key, str .. ',' .. ('%.3f'):format(t));
    if (not listed_hash[key]) then
        local list = GetStr(cfg, 'index', 'names') or '';
        if (not list:find('|' .. key .. '|', 1, true)) then
            if (list == '') then list = '|'; end
            SetStr(cfg, 'index', 'names', list .. key .. '|');
        end
        listed_hash[key] = true;
    end
end

-- Every other window shown right now: this addon's own, plus every other addon's.
local function Others(self_key)
    local now, out, seen = Now(), { }, { };
    for k, r in pairs(own_hash) do
        if (k ~= self_key and (now - r.t) < STALE) then out[#out + 1] = r; end
        seen[k] = true;
    end
    local cfg = Cfg();
    if (cfg == nil) then return out; end
    local list = GetStr(cfg, 'index', 'names') or '';
    for k in list:gmatch('[^|]+') do
        if (not seen[k]) then
            local v = GetStr(cfg, 'rects', k);
            if (v ~= nil) then
                local x, y, w, h, t = v:match('^(-?[%d%.]+),(-?[%d%.]+),([%d%.]+),([%d%.]+),([%d%.]+)$');
                x, y, w, h, t = tonumber(x), tonumber(y), tonumber(w), tonumber(h), tonumber(t);
                -- os.clock is the same clock in every addon (one process), so ages compare.
                if (x ~= nil and t ~= nil and math.abs(now - t) < STALE and w > 0 and h > 0) then
                    out[#out + 1] = { x = x, y = y, w = w, h = h };
                end
            end
        end
    end
    return out;
end

local function ScreenSize()
    local ok, w, h = pcall(function () return Pair(imgui.GetIO().DisplaySize); end);
    if (ok and type(w) == 'number' and w > 0) then return w, h; end
    return nil, nil;
end

-- Where a w x h window at (x, y) should go: its edges pulled onto nearby window and screen
-- edges. Returns the new x, y (the same ones when nothing is close).
function M.Snap(key, x, y, w, h)
    if (x == nil or y == nil or w == nil or h == nil) then return x, y; end
    if (not M.IsEnabled()) then return x, y; end
    local best_dx, best_dy = RANGE + 1, RANGE + 1;
    local function TryX(target) local d = target - x; if (math.abs(d) < math.abs(best_dx)) then best_dx = d; end end
    local function TryY(target) local d = target - y; if (math.abs(d) < math.abs(best_dy)) then best_dy = d; end end

    for _, r in ipairs(Others(key)) do
        local rr, rb = r.x + r.w, r.y + r.h;
        -- Side by side: only when the two overlap (or nearly) top to bottom.
        if (y < rb + RANGE and y + h > r.y - RANGE) then
            TryX(rr);            -- our left edge on its right edge
            TryX(r.x - w);       -- our right edge on its left edge
        end
        -- Stacked: only when the two overlap (or nearly) left to right.
        if (x < rr + RANGE and x + w > r.x - RANGE) then
            TryY(rb);            -- our top edge on its bottom edge
            TryY(r.y - h);       -- our bottom edge on its top edge
        end
        -- Lined up: when one sits right above or below the other, line up the left or right
        -- edges; when side by side, line up the tops or bottoms.
        if (math.abs(y - rb) <= RANGE or math.abs(y + h - r.y) <= RANGE) then
            TryX(r.x);
            TryX(rr - w);
        end
        if (math.abs(x - rr) <= RANGE or math.abs(x + w - r.x) <= RANGE) then
            TryY(r.y);
            TryY(rb - h);
        end
    end

    local sw, sh = ScreenSize();
    if (sw ~= nil) then
        TryX(0); TryX(sw - w);
        TryY(0); TryY(sh - h);
    end

    if (math.abs(best_dx) <= RANGE) then x = x + best_dx; end
    if (math.abs(best_dy) <= RANGE) then y = y + best_dy; end
    return x, y;
end

-- For a window that ImGui moves itself. Call right before imgui.Begin: while you drag the
-- window it is placed at the snapped spot.
function M.Before(key)
    local d = drag_hash[key];
    if (d == nil or not d.moving or d.dead) then return; end
    local ok_down, down = pcall(imgui.IsMouseDown, 0);
    if (not ok_down or not down) then return; end
    local ok, mx, my = pcall(function () return Pair(imgui.GetMousePos()); end);
    if (not ok or mx == nil) then return; end
    local x, y = M.Snap(key, mx - d.off_x, my - d.off_y, d.w, d.h);
    pcall(imgui.SetNextWindowPos, { x, y }, ImGuiCond_Always);
end

-- Call inside the window right after imgui.Begin: reports the window and watches for a drag.
-- Returns its x, y, w, h.
function M.After(key)
    local ok, x, y, w, h = pcall(function ()
        local px, py = Pair(imgui.GetWindowPos());
        local sw, sh = Pair(imgui.GetWindowSize());
        return px, py, sw, sh;
    end);
    if (not ok or x == nil or w == nil) then return nil; end
    M.Publish(key, x, y, w, h);

    local down = false;
    pcall(function () down = imgui.IsMouseDown(0) == true; end);
    local d = drag_hash[key];
    if (not down) then
        drag_hash[key] = nil;
    elseif (d == nil) then
        -- A press on this window: it may be the start of a move.
        local clicked, hovered = false, false;
        pcall(function () clicked = imgui.IsMouseClicked(0) == true; end);
        if (clicked) then
            pcall(function () hovered = imgui.IsWindowHovered(ImGuiHoveredFlags_RootAndChildWindows or 3) == true; end);
        end
        if (clicked and hovered) then
            local okm, mx, my = pcall(function () return Pair(imgui.GetMousePos()); end);
            if (okm and mx ~= nil) then
                drag_hash[key] = { x = x, y = y, w = w, h = h, mx = mx, my = my, moving = false };
            end
        end
    elseif (not d.dead) then
        if (math.abs(w - d.w) > 1 or math.abs(h - d.h) > 1) then
            d.dead = true;                     -- being resized, not moved
        elseif (not d.moving and (math.abs(x - d.x) > 0.5 or math.abs(y - d.y) > 0.5)) then
            -- It moved while the button is held: ImGui is dragging it.
            d.moving = true;
            d.off_x, d.off_y = d.mx - d.x, d.my - d.y;
        end
    end
    return x, y, w, h;
end

M.version = VERSION;
return M;
