--[[
* eventtracker - auto-translate phrases (shared with the xmacro addon).
*
* The game stores an auto-translate phrase as 6 bytes: 0xFD, 4 bytes of code,
* 0xFD. Text boxes can't show or keep those bytes, so phrases are typed as
* readable tags like {Thank you.} and turned into the code when a chat line
* is sent.
*
* Every English phrase in the game is in atlist.lua, so {Thank you.} works
* right away. Any other code (items, key items...) is learned from "/et at"
* followed by a phrase picked with the game's Tab auto-translate. Learned
* codes are kept in addons\eventtracker\autotranslate.txt.
--]]

require('common');

local at = {};

local by_code = {};  -- 6-byte code -> name
local by_name = {};  -- lower-case name -> 6-byte code
local builtin = {};  -- codes from the bundled list (not saved to the learned file)
local list    = {};  -- bundled phrases in game order: { name, category number }
local cats    = {};  -- category number -> name
local dirty   = false;

local MARK = 0xFD;

local function path()
    return ('%s\\autotranslate.txt'):format(addon.path);
end

local function to_hex(s)
    return (s:gsub('.', function (c) return ('%02X'):format(c:byte()); end));
end

local function from_hex(h)
    return (h:gsub('%x%x', function (x) return string.char(tonumber(x, 16)); end));
end

-- Calls fn(start, code) for every auto-translate code in s.
local function each_code(s, fn)
    local i = 1;
    while (i <= #s - 5) do
        if (s:byte(i) == MARK and s:byte(i + 5) == MARK) then
            fn(i, s:sub(i, i + 5));
            i = i + 6;
        else
            i = i + 1;
        end
    end
end

-- Asks Ashita for the phrase's text and tidies it into a tag name.
local function lookup_name(code)
    local ok, txt = pcall(function ()
        return AshitaCore:GetChatManager():ParseAutoTranslate(code, false);
    end);
    if (not ok or type(txt) ~= 'string') then return nil; end
    txt = txt:gsub('\239[\39\40]', '');      -- the game's green bracket marks
    txt = txt:gsub('[%c{}|]', '');
    txt = txt:gsub('^%s+', ''):gsub('%s+$', '');
    if (txt == '' or txt:find('\253', 1, true)) then return nil; end
    return txt;
end

local function add(name, code)
    local key = name:lower();
    if (by_name[key] ~= nil and by_name[key] ~= code) then
        -- Same text, different phrase: keep both apart.
        name = ('%s#%s'):format(name, to_hex(code:sub(2, 5)));
        key  = name:lower();
    end
    by_code[code] = name;
    by_name[key]  = code;
    dirty = true;
    return name;
end

-- A phrase code with the English language byte (FD 02 02 hi lo FD).
local function phrase_code(id)
    return string.char(MARK, 0x02, 0x02, math.floor(id / 256), id % 256, MARK);
end

-- Returns the tag name for a 6-byte code, learning it if it's new.
function at.learn(code)
    if (by_code[code] ~= nil) then return by_code[code]; end
    -- Same phrase saved with another language byte: use the list's name.
    if (code:byte(2) == 0x02) then
        local norm = string.char(MARK, 0x02, 0x02, code:byte(4), code:byte(5), MARK);
        if (by_code[norm] ~= nil) then
            by_code[code] = by_code[norm];
            return by_code[code];
        end
    end
    local name = lookup_name(code) or ('AT-' .. to_hex(code:sub(2, 5)));
    return add(name, code);
end

-- Learns every phrase in a string. Returns the list of names found.
function at.learn_all(s)
    local found = {};
    if (type(s) ~= 'string') then return found; end
    each_code(s, function (_, code) found[#found + 1] = at.learn(code); end);
    return found;
end

-- Game text -> editor text: each code becomes {Name}.
function at.to_tags(s)
    if (type(s) ~= 'string' or not s:find('\253', 1, true)) then return s; end
    local out, last = {}, 1;
    each_code(s, function (i, code)
        out[#out + 1] = s:sub(last, i - 1);
        out[#out + 1] = '{' .. at.learn(code) .. '}';
        last = i + 6;
    end);
    out[#out + 1] = s:sub(last);
    return table.concat(out);
end

-- Editor text -> game text: each known {Name} becomes its code.
-- Unknown tags are left as typed; their names are added to `unknown`.
function at.from_tags(s, unknown)
    if (type(s) ~= 'string' or not s:find('{', 1, true)) then return s; end
    return (s:gsub('{([^{}\r\n]+)}', function (n)
        local code = by_name[n:lower()];
        if (code == nil) then
            local h = n:match('^AT%-(%x%x%x%x%x%x%x%x)$');
            if (h ~= nil) then code = '\253' .. from_hex(h) .. '\253'; end
        end
        if (code ~= nil) then return code; end
        if (unknown ~= nil) then unknown[#unknown + 1] = n; end
        return nil;
    end));
end

-- Learns every phrase used in a macro file's books.
function at.learn_data(data)
    if (type(data) ~= 'table' or type(data.books) ~= 'table') then return; end
    for _, book in pairs(data.books) do
        if (type(book) == 'table') then
            for _, set in pairs(book) do
                if (type(set) == 'table') then
                    for _, row in pairs(set) do
                        if (type(row) == 'table') then
                            for _, m in pairs(row) do
                                if (type(m) == 'string') then
                                    at.learn_all(m);
                                elseif (type(m) == 'table') then
                                    at.learn_all(m.name);
                                    for _, l in ipairs(m.lines or m) do at.learn_all(l); end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function at.count()
    local n = 0;
    for _ in pairs(by_code) do n = n + 1; end
    return n;
end

-- Loads the bundled list of the game's phrases (atlist.lua).
local function load_builtin()
    local ok, data = pcall(require, 'atlist');
    if (not ok or type(data) ~= 'table') then return; end
    cats = data.categories or {};
    for _, e in ipairs(data.phrases or {}) do
        local code = phrase_code(e[1]);
        by_code[code] = e[2];
        by_name[e[2]:lower()] = code;
        builtin[code] = true;
        list[#list + 1] = { e[2], e[3] };
    end
end

-- Finds bundled phrases whose name contains `text` (any case), optionally
-- only in one category. Returns up to `limit` entries { name, category }.
function at.search(text, cat, limit)
    local out = {};
    text = (text or ''):lower();
    for _, e in ipairs(list) do
        if ((cat == nil or e[2] == cat) and (text == '' or e[1]:lower():find(text, 1, true))) then
            out[#out + 1] = e;
            if (#out >= (limit or 50)) then break; end
        end
    end
    return out;
end

-- Category names in order: { { number, name }, ... }.
function at.categories()
    local out = {};
    for k, v in pairs(cats) do out[#out + 1] = { k, v }; end
    table.sort(out, function (a, b) return a[1] < b[1]; end);
    return out;
end

function at.load()
    load_builtin();
    local f = io.open(path(), 'r');
    if (f == nil) then return; end
    for line in f:lines() do
        local name, h = line:match('^(.-)=(%x+)%s*$');
        if (name ~= nil and #h == 12) then
            local code = from_hex(h);
            if (not builtin[code]) then
                by_code[code] = name;
                if (by_name[name:lower()] == nil) then by_name[name:lower()] = code; end
            end
        end
    end
    f:close();
    dirty = false;
end

-- Saves the learned phrases if anything new was learned.
function at.save()
    if (not dirty) then return; end
    local names = {};
    for code, name in pairs(by_code) do
        if (not builtin[code]) then names[#names + 1] = { name, code }; end
    end
    table.sort(names, function (a, b) return a[1]:lower() < b[1]:lower(); end);
    local f = io.open(path(), 'w');
    if (f == nil) then return; end
    f:write('# eventtracker auto-translate phrases: Name=code. Learned automatically.\n');
    for _, e in ipairs(names) do f:write(('%s=%s\n'):format(e[1], to_hex(e[2]))); end
    f:close();
    dirty = false;
end

return at;
