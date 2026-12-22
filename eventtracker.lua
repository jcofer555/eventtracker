--[[
* EventTracker - Ashita v4 addon
*
* Tracks groups for events (for example Waking The Beast).
*   - Main window: add and remove events, Discord webhook setting.
*   - Click an event to open its view in the same window, with two tabs:
*       Players : search/add/remove players, split them into 1-3 parties (alliance),
*                 invite one, invite selected, invite all, random pick N players.
*       Points  : give or take points from selected players or everyone,
*                 with a -/+ amount box you can also click and type into.
*   - Known events from the HorizonXI wiki (knownevents.lua): pick one when adding an event (or
*     type its name) to get an Info tab, a Drops tab (who got which drop, also recorded from
*     "obtains" messages) and a key item / pop item tab (who has which, e.g. the six Eyes).
*   - Msg buttons next to names (/tell), party chat templates (Chat), chat ready check, and Sync
*     (send an event to another player who has EventTracker, through hidden /tell lines).
*   - Post an event's points list and dbox list to Discord through a webhook, to a regular
*     channel or a forum channel. Uploads go under a post title: if that post exists its
*     messages are edited in place, otherwise a new post is made. Optional pinning (bot token).
*
* Commands:
*   /et                 Toggle the window.
*   /et show | hide     Show or hide the window.
*   /et delay <sec>     Set the delay between queued invites (default 2).
*   /et upload [points|dbox|all]  Post the open event to Discord (default: points).
*   /et at <Tab phrase> Teach the addon an auto-translate item or key item, so it can be
*                       typed as {Name} in chat messages (all phrases are built in).
*   /et help            Show the command list.
--]]

addon.name    = 'eventtracker';
addon.author  = 'jcofer555';
addon.version = '1.19';
addon.desc    = 'Track event groups, invite players, hand out points and post them to Discord.';
addon.link    = '';

require('common');
local chat     = require('chat');
local imgui    = require('imgui');
local settings = require('settings');
local at       = require('at');   -- auto-translate {Phrase} tags (at.lua + atlist.lua)
-- The window snaps to other windows (and to those of mapnotes, xmacro and infomanager) while dragged.
local winsnap_ok, winsnap = pcall(require, 'winsnap');
if (not winsnap_ok or type(winsnap) ~= 'table') then
    winsnap = { Snap = function (_, x, y) return x, y; end, Publish = function () end, Before = function () end, After = function () end };
end
-- Known events with info, drops and key items from the HorizonXI wiki (knownevents.lua).
local known_ok, KNOWN = pcall(require, 'knownevents');
if (not known_ok or type(KNOWN) ~= 'table') then KNOWN = { }; end

----------------------------------------------------------------------------------------------------
-- Saved data
----------------------------------------------------------------------------------------------------
local default_settings = T{
    invite_delay = 2.0,
    webhook      = '',
    -- Discord: mode 'channel' or 'forum', bot token for pinning, optional forum tag id.
    discord      = T{ mode = 'channel', bot_token = '', tag_id = '', pin = false, posts = T{ } },
    events       = T{ },
    -- Delivery box pickups, shared by all events: dbox.senders[sender][lower item name] = { name = 'Item', count = n }
    dbox         = T{ senders = T{ } },
    -- Blacklisted players, shared by all events: [lower name] = { name = 'Name', reason = '', added = 'YYYY-MM-DD' }
    blacklist    = T{ },
    -- Window: keep in front of other addon windows (and hide XIUI-style overlays while open),
    -- and close it with B pressed three times quickly on an Xbox controller.
    on_top        = false,
    hide_overlays = true,
    pad_close     = true,
    esc_close     = true,
    -- Drops: "Name obtains a <item>." lines are recorded on the Drops tab for event players.
    auto_drops    = true,
    -- Party chat templates (Chat button in an event). %event% becomes the event name.
    templates     = T{
        'Gathering for %event% now. Please head to the meeting spot.',
        'Invites for %event% are going out now. Please accept.',
        'Starting in 5 minutes. Please be in position.',
        'Buffs up! Pulling in 30 seconds.',
        'Entering the battlefield now. Please follow.',
        'Please lot only on what you need and pass the rest.',
        'Please send your drops to the delivery box (dbox).',
        'Points have been updated. Thanks everyone!',
        'Need one more! Send a tell if you want to join.',
        'Thanks for coming everyone! Good job!',
        'Please leave the party when you are done.',
    },
    -- Party chat channel for templates and ready checks: index into the chat channel list.
    chat_mode     = 3,
    -- events = { { name = 'Waking The Beast', parties = 1,
    --              players = { { name = 'Foo', points = 0, party = 1, leader = false }, ... } }, ... }
};

local data = settings.load(default_settings);

----------------------------------------------------------------------------------------------------
-- Runtime state (not saved)
----------------------------------------------------------------------------------------------------
local ui = {
    is_open     = { false },   -- starts hidden; /et shows it
    new_event   = { '' },
    webhook     = { data.webhook or '' },
    bot_token   = { (data.discord or { }).bot_token or '' },
    tag_id      = { (data.discord or { }).tag_id or '' },
    current     = nil,      -- index of the open event, nil = event list
    confirm     = { },      -- confirm-to-remove timers keyed by a string id
    status      = '',
    status_time = 0,
    popup_seen  = false,    -- one of our popups or dropdowns was open last frame
};

-- Defined further down, used by earlier functions.
local open_tell, draw_ready_mark, draw_known_combo;

-- Per event runtime state, keyed by the event table itself.
local event_state = setmetatable({ }, { __mode = 'k' });

-- Chat lines are sent at least this many seconds apart (or the invite delay, if longer),
-- because FFXI drops chat messages that are sent too quickly one after another.
local CHAT_DELAY = 2.0;

local invite = {
    queue = { },   -- { cmd = '/pcmd add Name', name = 'Name' }
    next  = 0,
};

-- Screen-read capture of the game's /sea Search Results (see seacapture.ps1).
local capture = {
    running   = false,
    started   = 0,
    hidden    = false,   -- our window is hidden while the screenshot is taken
    last_poll = 0,
    entries   = { },     -- { name = { 'Text' }, check = { bool } }
};

local MAX_NAME_LEN  = 15;
local MAX_EVENT_LEN = 64;
local MAX_AMOUNT    = 99999;
local PARTY_SIZE    = 6;

local COLOR_GREEN = { 0.40, 1.00, 0.40, 1.0 };
local COLOR_GREY  = { 0.65, 0.65, 0.65, 1.0 };
local COLOR_GOLD  = { 1.00, 0.85, 0.30, 1.0 };
local COLOR_RED   = { 1.00, 0.45, 0.45, 1.0 };
local COLOR_BLUE  = { 0.55, 0.75, 1.00, 1.0 };

math.randomseed(os.time());

----------------------------------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------------------------------
local function msg(text)
    print(chat.header(addon.name):append(chat.message(text)));
end

local function set_status(text)
    ui.status = text;
    ui.status_time = os.clock();
end

local function save()
    settings.save();
end

local function trim(s)
    return (tostring(s or ''):gsub('%z', ''):gsub('^%s+', ''):gsub('%s+$', ''));
end

-- FFXI names: letters only, first letter upper case, rest lower case.
local function normalize_name(s)
    s = trim(s);
    if (#s < 3 or #s > MAX_NAME_LEN or s:find('[^%a]')) then
        return nil;
    end
    return s:sub(1, 1):upper() .. s:sub(2):lower();
end

-- Blacklist entry for a name, or nil.
local function blacklisted(name)
    if (name == nil) then return nil; end
    return (data.blacklist or { })[tostring(name):lower()];
end

-- Known event (knownevents.lua) with this name, or nil.
local function known_event(name)
    local l = trim(name):lower();
    if (l == '') then return nil; end
    for _, k in ipairs(KNOWN) do
        if (k.name:lower() == l) then return k; end
    end
    return nil;
end

-- Copies a known event's drop list and key item list into the event (once), so they can be
-- edited per event and synced to other players.
local function apply_known(ev, k)
    ev.known = k.name;
    ev.drops = { };
    for _, d in ipairs(k.drops or { }) do
        ev.drops[#ev.drops + 1] = { name = d[1], rate = d[2] or '' };
    end
    ev.kis = { };
    for _, n in ipairs(k.kis or { }) do ev.kis[#ev.kis + 1] = n; end
    ev.kis_label = k.kis_label;
end

-- Fills in fields that older saves do not have.
local function fix_event(ev)
    ev.players = ev.players or { };
    ev.removed = ev.removed or { };   -- players removed from the event, points kept: { { name, points } }
    ev.tracked = ev.tracked or { };   -- dbox items this event counts: [lower name] = 'Item Name' (empty = all)
    ev.parties = math.min(3, math.max(1, tonumber(ev.parties) or 1));
    -- Drops and key items: filled from knownevents.lua when the name matches a known event.
    if (ev.drops == nil) then
        local k = known_event(ev.name);
        if (k ~= nil) then
            apply_known(ev, k);
        else
            ev.drops, ev.kis = { }, { };
        end
    end
    ev.kis   = ev.kis or { };     -- key items / pop items tracked per player: { 'Eye of Flames', ... }
    ev.got   = ev.got or { };     -- drops handed out: { { item = 'Name', name = 'Player', date = 'YYYY-MM-DD' } }
    ev.notes = ev.notes or '';
    -- One leader per party, in any party (party 1 is not assumed to be yours).
    local has_lead = { };
    for _, p in ipairs(ev.players) do
        p.points = tonumber(p.points) or 0;
        p.party  = math.min(ev.parties, math.max(1, tonumber(p.party) or 1));
        p.leader = (p.leader == true) and not has_lead[p.party];
        if (p.leader) then has_lead[p.party] = true; end
        p.have   = p.have or { };   -- [key item name] = true
    end
end

local function get_state(ev)
    local st = event_state[ev];
    if (st == nil) then
        st = {
            new_player = { '' },
            amount     = { 1 },
            pick_n     = { 6 },
            sel_inv    = { },   -- [name] = { bool }
            sel_pts    = { },   -- [name] = { bool }
            invited    = { },   -- [name] = true
            sort_pts   = { false },
        };
        event_state[ev] = st;
    end
    return st;
end

local function sel_box(tbl, name)
    if (tbl[name] == nil) then
        tbl[name] = { false };
    end
    return tbl[name];
end

local function find_player(ev, name)
    local lname = name:lower();
    for i, p in ipairs(ev.players) do
        if (p.name:lower() == lname) then
            return i, p;
        end
    end
    return nil, nil;
end

-- Your own name (party slot 0), or nil when not logged in.
local function self_name()
    local n = normalize_name(AshitaCore:GetMemoryManager():GetParty():GetMemberName(0));
    return n;
end

-- People planned for party n.
local function party_size(ev, n)
    local c = 0;
    for _, p in ipairs(ev.players) do
        if (p.party == n) then c = c + 1; end
    end
    return c;
end

-- The party you are planned in: the one you are listed in, or party 1 when you are not on the list.
local function my_party(ev)
    local me = self_name();
    for _, p in ipairs(ev.players) do
        if (me ~= nil and p.name == me) then return p.party; end
    end
    return 1;
end

-- Name of the marked leader of party n, or nil.
local function party_leader(ev, n)
    for _, p in ipairs(ev.players) do
        if (p.party == n and p.leader) then return p.name; end
    end
    return nil;
end

-- Puts a new player in the first party that still has room.
local function first_open_party(ev)
    for n = 1, ev.parties do
        if (party_size(ev, n) < PARTY_SIZE) then
            return n;
        end
    end
    return ev.parties;
end

local function add_player(ev, raw)
    local name = normalize_name(raw);
    if (name == nil) then
        set_status(('"%s" is not a valid name (3-15 letters).'):fmt(trim(raw)));
        return false;
    end
    if (find_player(ev, name) ~= nil) then
        set_status(('%s is already in this event.'):fmt(name));
        return false;
    end
    local bl = blacklisted(name);
    if (bl ~= nil) then
        set_status(('%s is blacklisted%s. Remove them on the Blacklist tab first.'):fmt(name,
            (bl.reason or '') ~= '' and (' (' .. bl.reason .. ')') or ''));
        return false;
    end
    -- A player who was removed earlier gets their kept points back.
    local points, restored = 0, false;
    for i, r in ipairs(ev.removed or { }) do
        if (r.name:lower() == name:lower()) then
            points, restored = tonumber(r.points) or 0, true;
            table.remove(ev.removed, i);
            break;
        end
    end
    table.insert(ev.players, { name = name, points = points, party = first_open_party(ev), leader = false, have = { } });
    save();
    set_status(restored and ('Added %s back with %d point(s).'):fmt(name, points) or ('Added %s.'):fmt(name));
    return true;
end

-- Keeps a removed player's points in ev.removed so they show at the bottom of the Points tab.
local function keep_removed(ev, p)
    ev.removed = ev.removed or { };
    for _, r in ipairs(ev.removed) do
        if (r.name:lower() == p.name:lower()) then
            r.points = (tonumber(r.points) or 0) + (tonumber(p.points) or 0);
            return;
        end
    end
    table.insert(ev.removed, { name = p.name, points = tonumber(p.points) or 0 });
end

-- Returns a set of lower-case names in your party or alliance (all 18 slots).
local function alliance_names()
    local names = { };
    local party = AshitaCore:GetMemoryManager():GetParty();
    for i = 0, 17 do
        if (party:GetMemberIsActive(i) ~= 0) then
            local n = trim(party:GetMemberName(i));
            if (#n > 0) then
                names[n:lower()] = true;
            end
        end
    end
    return names;
end

-- Lower-case names in your own party (slots 0-5).
local function own_party_names()
    local names = { };
    local party = AshitaCore:GetMemoryManager():GetParty();
    for i = 0, 5 do
        if (party:GetMemberIsActive(i) ~= 0) then
            names[trim(party:GetMemberName(i)):lower()] = true;
        end
    end
    return names;
end

-- Number of people in your own party (slots 0-5).
local function own_party_count()
    local party = AshitaCore:GetMemoryManager():GetParty();
    local c = 0;
    for i = 0, 5 do
        if (party:GetMemberIsActive(i) ~= 0) then
            c = c + 1;
        end
    end
    return c;
end

local function target_player_name()
    local idx = AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0);
    if (idx == nil or idx == 0) then
        return nil;
    end
    local ent = GetEntity(idx);
    if (ent == nil or bit.band(ent.SpawnFlags, 0x0001) ~= 0x0001) then
        return nil;
    end
    return ent.Name;
end

-- Two-click confirm. First click arms it for 3 seconds, second click returns true.
local function confirm_button(label, id)
    local armed = ui.confirm[id] ~= nil and (os.clock() - ui.confirm[id]) < 3.0;
    local text = armed and ('Sure?##' .. id) or (label .. '##' .. id);
    if (armed) then
        imgui.PushStyleColor(ImGuiCol_Button, { 0.70, 0.15, 0.15, 1.0 });
    end
    local clicked = imgui.Button(text);
    if (armed) then
        imgui.PopStyleColor(1);
    end
    if (clicked) then
        if (armed) then
            ui.confirm[id] = nil;
            return true;
        end
        ui.confirm[id] = os.clock();
    end
    return false;
end

-- [-] [typed number] [+]   Edits tbl[1] in place.
local function amount_box(id, tbl, min, max)
    if (imgui.Button('-##' .. id, { 24, 0 })) then
        tbl[1] = tbl[1] - 1;
    end
    imgui.SameLine();
    imgui.PushItemWidth(60);
    imgui.InputInt('##' .. id, tbl, 0, 0);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('+##' .. id, { 24, 0 })) then
        tbl[1] = tbl[1] + 1;
    end
    if (tbl[1] < min) then tbl[1] = min; end
    if (tbl[1] > max) then tbl[1] = max; end
end

----------------------------------------------------------------------------------------------------
-- Invites. Every party works the same way, party 1 included; you are not assumed to lead any party.
--   Your party is the one you are listed in (party 1 if you are not on the list).
--   Members of your party, when it has no marked leader or you are its leader:  /pcmd add <name>
--   Marked leader of another party (alliance):                                   /acmd add <name>
--   Members of a party with a marked leader who is not you:  their leader invites them ("Tell Leaders").
----------------------------------------------------------------------------------------------------
-- Returns the invite command for a player (or nil) and a short reason when there is none.
local function invite_info(ev, p)
    local me = self_name();
    if (me ~= nil and p.name == me) then
        return nil, 'you';
    end
    local mine = my_party(ev);
    if (p.leader) then
        if (ev.parties > 1 and p.party ~= mine) then
            return ('/acmd add %s'):fmt(p.name), nil;
        end
        return nil, 'leads';
    end
    local lead = party_leader(ev, p.party);
    if (lead ~= nil and lead ~= me) then
        return nil, 'by lead';
    end
    if (p.party == mine) then
        return ('/pcmd add %s'):fmt(p.name), nil;
    end
    return nil, 'no lead';
end

local function invite_command(ev, p)
    return (invite_info(ev, p));
end

local function queue_invites(ev, players)
    local in_alliance = alliance_names();
    local st = get_state(ev);
    local added, own, skipped, blocked = 0, 0, 0, 0;
    for _, p in ipairs(players) do
        local cmd = invite_command(ev, p);
        local dup = false;
        for _, q in ipairs(invite.queue) do
            if (q.name == p.name) then dup = true; break; end
        end
        if (blacklisted(p.name) ~= nil) then
            blocked = blocked + 1;
        elseif (cmd == nil) then
            skipped = skipped + 1;
        elseif (not dup and not in_alliance[p.name:lower()]) then
            table.insert(invite.queue, { cmd = cmd, name = p.name });
            st.invited[p.name] = true;
            added = added + 1;
            if (cmd:sub(1, 5) == '/pcmd') then own = own + 1; end
        end
    end

    local free = PARTY_SIZE - own_party_count();
    local text;
    if (added == 0) then
        text = 'Nobody to invite (already in alliance or already queued).';
    elseif (own > free) then
        text = ('Queued %d invites, but your party only has %d open slots.'):fmt(added, free);
    else
        text = ('Queued %d invite(s).'):fmt(added);
    end
    if (skipped > 0) then
        text = text .. (' %d get invited by their party leader (or their party needs a leader).'):fmt(skipped);
    end
    if (blocked > 0) then
        text = text .. (' Skipped %d blacklisted.'):fmt(blocked);
    end
    set_status(text);
end

-- Invites that were sent and not answered yet, oldest first: { name = 'Bob', time = os.clock() }
invite.pending = { };
invite.last_check = 0;
local INVITE_TIMEOUT = 90;   -- seconds before an unanswered "(invited)" mark is dropped

-- Clears the "(invited)" mark for a player in every event.
local function clear_invited(name)
    for _, st in pairs(event_state) do
        st.invited[name] = nil;
    end
end

-- Called with the answer to the oldest unanswered invite.
local function invite_answered(text)
    local item = table.remove(invite.pending, 1);
    if (item ~= nil) then
        clear_invited(item.name);
        set_status(text:fmt(item.name));
    end
end

local function process_invites()
    local now = os.clock();

    -- Accepted invites: the player shows up in your party/alliance. Unanswered ones time out.
    if (#invite.pending > 0 and now - invite.last_check >= 0.5) then
        invite.last_check = now;
        local in_alliance = alliance_names();
        for i = #invite.pending, 1, -1 do
            local item = invite.pending[i];
            if (in_alliance[item.name:lower()] or now - item.time > INVITE_TIMEOUT) then
                table.remove(invite.pending, i);
                clear_invited(item.name);
            end
        end
    end

    if (#invite.queue == 0 or now < invite.next) then
        return;
    end
    local item = table.remove(invite.queue, 1);
    -- Chat lines: {Phrase} tags become real auto-translate phrases.
    AshitaCore:GetChatManager():QueueCommand(1, item.chat and at.from_tags(item.cmd) or item.cmd);
    if (item.name ~= '' and (item.cmd:find('^/pcmd add') or item.cmd:find('^/acmd add'))) then
        table.insert(invite.pending, { name = item.name, time = now });
    end
    local delay = math.max(0.5, tonumber(data.invite_delay) or 2.0);
    -- Chat lines wait at least CHAT_DELAY before the next queued command, so a second
    -- channel's message (or the next line) is not dropped by the game.
    if (item.chat or (invite.queue[1] ~= nil and invite.queue[1].chat)) then
        delay = math.max(delay, CHAT_DELAY);
    end
    invite.next = now + delay;
end

-- Queues one command for one player (used by the row buttons).
local function queue_player_command(ev, p, cmd, mark_invited)
    for _, q in ipairs(invite.queue) do
        if (q.cmd == cmd) then return; end
    end
    table.insert(invite.queue, { cmd = cmd, name = mark_invited and p.name or '' });
    if (mark_invited) then
        get_state(ev).invited[p.name] = true;
    end
end

-- Sends each party leader (other than you) a /tell with the names they should invite.
local function tell_leaders(ev)
    local sent = 0;
    local me = self_name();
    for n = 1, ev.parties do
        local leader, members = nil, { };
        for _, p in ipairs(ev.players) do
            if (p.party == n) then
                if (p.leader) then leader = p.name; else members[#members + 1] = p.name; end
            end
        end
        if (leader ~= nil and leader ~= me and #members > 0) then
            -- Keep each tell short enough for the chat line.
            local line = ('Party %d invites: '):fmt(n);
            local parts = { };
            for _, m in ipairs(members) do
                if (#line + #table.concat(parts, ', ') + #m > 100) then
                    table.insert(invite.queue, { cmd = ('/tell %s %s%s'):fmt(leader, line, table.concat(parts, ', ')), name = '', chat = true });
                    parts = { };
                end
                parts[#parts + 1] = m;
            end
            table.insert(invite.queue, { cmd = ('/tell %s %s%s'):fmt(leader, line, table.concat(parts, ', ')), name = '', chat = true });
            sent = sent + 1;
        end
    end
    if (sent == 0) then
        set_status('Mark a party leader (Lead box) other than you and give that party some members first.');
    else
        set_status(('Sending party lists to %d leader(s).'):fmt(sent));
    end
end

----------------------------------------------------------------------------------------------------
-- /sea capture (screen reading through Windows OCR)
----------------------------------------------------------------------------------------------------
local ffi = require('ffi');
pcall(ffi.cdef, [[
    unsigned long GetCurrentProcessId(void);
    void* ShellExecuteA(void* hwnd, const char* op, const char* file, const char* params, const char* dir, int show);
]]);
local shell32 = nil;

local function capture_dir()
    return ('%s\\capture'):fmt(addon.path);
end

local function read_lines(path)
    local f = io.open(path, 'r');
    if (f == nil) then return nil; end
    local out = { };
    for line in f:lines() do
        line = trim(line:gsub('^\239\187\191', ''));
        if (#line > 0) then out[#out + 1] = line; end
    end
    f:close();
    return out;
end

local function start_capture(hint)
    if (capture.running) then
        return;
    end
    local script = ('%s\\seacapture.ps1'):fmt(addon.path);
    if (not ashita.fs.exists(script)) then
        set_status('seacapture.ps1 is missing from the addon folder.');
        return;
    end
    local dir = capture_dir();
    for _, f in ipairs({ 'captured.txt', 'names.txt', 'error.txt' }) do
        os.remove(dir .. '\\' .. f);
    end

    if (shell32 == nil) then
        local ok, lib = pcall(ffi.load, 'shell32');
        if (not ok) then
            set_status('Could not load shell32 to start the capture helper.');
            return;
        end
        shell32 = lib;
    end
    hint = (hint or ''):gsub('[^%a]', '');
    local args = ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%s" -ProcessId %d -OutDir "%s" -Hint "%s"'):fmt(
        script, tonumber(ffi.C.GetCurrentProcessId()), dir, hint);
    capture.hint = hint:lower();
    -- FFXI is a 32-bit program, so plain powershell.exe would start the 32-bit PowerShell.
    -- Sysnative reaches the 64-bit one, which has the full Windows OCR support.
    local windir = os.getenv('WINDIR') or 'C:\\Windows';
    local exe = windir .. '\\Sysnative\\WindowsPowerShell\\v1.0\\powershell.exe';
    if (not ashita.fs.exists(exe)) then
        exe = 'powershell.exe';
    end
    local r = shell32.ShellExecuteA(nil, 'open', exe, args, nil, 0);
    if (tonumber(ffi.cast('intptr_t', r)) <= 32) then
        set_status('Could not start PowerShell for the capture.');
        return;
    end

    capture.running = true;
    capture.hidden  = true;
    capture.started = os.clock();
    set_status('Reading the screen...');
end

-- The game's /sea name search only returns names that start with what you typed, and the
-- game font's M reads as N to OCR. So when the start of a captured name differs from what
-- you typed in at most one letter, use your spelling. Typed "m", read "Nablung" -> "Mablung".
local function fix_with_hint(name, hint)
    if (name == nil or hint == nil or #hint < 1 or #name < #hint) then
        return name;
    end
    local head = name:sub(1, #hint):lower();
    if (head == hint) then
        return name;
    end
    local diff = 0;
    for i = 1, #hint do
        if (head:sub(i, i) ~= hint:sub(i, i)) then diff = diff + 1; end
    end
    if (diff == 1) then
        return normalize_name(hint .. name:sub(#hint + 1));
    end
    return name;
end

local function poll_capture(ev)
    if (not capture.running or os.clock() - capture.last_poll < 0.25) then
        return;
    end
    capture.last_poll = os.clock();
    local dir = capture_dir();

    -- Show our window again once the screenshot is taken (or after 5 seconds at most).
    if (capture.hidden and (ashita.fs.exists(dir .. '\\captured.txt') or os.clock() - capture.started > 5)) then
        capture.hidden = false;
    end

    local err = read_lines(dir .. '\\error.txt');
    if (err ~= nil) then
        capture.running, capture.hidden = false, false;
        set_status('Capture failed: ' .. (err[1] or 'unknown error'));
        return;
    end

    local names = read_lines(dir .. '\\names.txt');
    if (names == nil) then
        if (os.clock() - capture.started > 30) then
            capture.running, capture.hidden = false, false;
            set_status('Capture timed out.');
        end
        return;
    end

    capture.running, capture.hidden = false, false;
    -- Each capture replaces the list, so it only shows what is in the Search Results now.
    capture.entries = { };
    local have, added = { }, 0;
    for _, n in ipairs(names) do
        local nn = fix_with_hint(normalize_name(n), capture.hint);
        if (nn ~= nil and not have[nn:lower()]) then
            have[nn:lower()] = true;
            -- Players already in the event start unchecked.
            local in_event = ev ~= nil and find_player(ev, nn) ~= nil;
            capture.entries[#capture.entries + 1] = { name = { nn }, check = { not in_event and blacklisted(nn) == nil } };
            added = added + 1;
        end
    end
    set_status(added == 0 and 'No Search Results rows found. Make sure the game Search Results list is on screen.'
        or ('Capture found %d name(s). Check who to add, fix any misread names, then press Add Checked.'):fmt(added));
end

local function draw_capture(ev)
    if (capture.running) then
        imgui.TextColored(COLOR_GOLD, 'Reading the screen...');
    elseif (imgui.Button('Capture Search Results')) then
        start_capture(get_state(ev).new_player[1]);
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Open the game Search Results (/sea all ...) first. Reads the names on screen with Windows OCR. Each capture replaces the list. Type part of the name first (e.g. matt) to help with misread letters.');
    end
    if (#capture.entries == 0) then
        return;
    end
    imgui.SameLine();
    if (imgui.Button('Check All##cap')) then
        for _, e in ipairs(capture.entries) do e.check[1] = true; end
    end
    imgui.SameLine();
    if (imgui.Button('Check None##cap')) then
        for _, e in ipairs(capture.entries) do e.check[1] = false; end
    end
    imgui.SameLine();
    if (imgui.Button('Clear List##cap')) then
        capture.entries = { };
        return;
    end

    local n = 0;
    for _, e in ipairs(capture.entries) do if (e.check[1]) then n = n + 1; end end
    imgui.SameLine();
    if (imgui.Button(('Add Checked (%d)'):fmt(n))) then
        local keep, added = { }, 0;
        for _, e in ipairs(capture.entries) do
            local name = normalize_name(e.name[1]);
            if (e.check[1] and name ~= nil and find_player(ev, name) == nil and blacklisted(name) == nil) then
                table.insert(ev.players, { name = name, points = 0, party = first_open_party(ev), leader = false });
                added = added + 1;
            elseif (not e.check[1]) then
                keep[#keep + 1] = e;
            end
        end
        capture.entries = keep;
        save();
        set_status(('Added %d player(s) from the capture.'):fmt(added));
    end

    -- Captured names: checkbox + editable name, 3 per row.
    if (imgui.BeginTable('##capture', 3, ImGuiTableFlags_SizingStretchSame)) then
        for i, e in ipairs(capture.entries) do
            imgui.TableNextColumn();
            imgui.PushID('cap' .. i);
            imgui.Checkbox('##c', e.check);
            imgui.SameLine();
            local bl = blacklisted(normalize_name(e.name[1]));
            if (bl ~= nil) then
                imgui.TextColored(COLOR_RED, 'BL');
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip(('Blacklisted%s. Will not be added.'):fmt((bl.reason or '') ~= '' and (': ' .. bl.reason) or ''));
                end
                imgui.SameLine();
            end
            imgui.PushItemWidth(-1);
            imgui.InputText('##n', e.name, MAX_NAME_LEN + 1);
            imgui.PopItemWidth();
            imgui.PopID();
        end
        imgui.EndTable();
    end
end

----------------------------------------------------------------------------------------------------
-- Discord
--   The webhook can point at a regular text channel or a forum channel.
--   Forum posts: each event gets its own post by default (points and dbox updates are added to it),
--   or posts go into an existing post, or every upload starts a new post.
--   Pinning needs a bot token (a webhook cannot pin). The bot needs the Pin Messages permission.
----------------------------------------------------------------------------------------------------
local DISCORD_API = 'https://discord.com/api/v10';

local function valid_webhook(url)
    url = trim(url);
    return url:match('^https://discord%.com/api/webhooks/%d+/[%w_%-]+$') ~= nil
        or url:match('^https://discordapp%.com/api/webhooks/%d+/[%w_%-]+$') ~= nil
        or url:match('^https://ptb%.discord%.com/api/webhooks/%d+/[%w_%-]+$') ~= nil
        or url:match('^https://canary%.discord%.com/api/webhooks/%d+/[%w_%-]+$') ~= nil;
end

-- Global Discord settings (older saves do not have them).
local function discord_cfg()
    local c = data.discord;
    if (type(c) ~= 'table') then
        c = { };
        data.discord = c;
    end
    if (c.mode ~= 'forum') then c.mode = 'channel'; end
    c.bot_token = tostring(c.bot_token or '');
    c.tag_id    = tostring(c.tag_id or '');
    c.pin       = (c.pin == true);
    c.unpin_old = nil;
    -- Posts the addon made, by '<mode>:<lower title>':
    --   { webhook, title, thread (forum post id), channel, msgs = { points = { ids }, dbox = { ids } } }
    if (type(c.posts) ~= 'table') then c.posts = { }; end
    return c;
end

-- Per event Discord settings.
--   post  : false = this event is never posted
--   title : the post title its uploads go under (empty = event name)
local function event_discord(ev)
    local d = ev.discord;
    if (type(d) ~= 'table') then
        d = { };
        ev.discord = d;
    end
    d.post  = (d.post ~= false);
    d.title = tostring(d.title or '');
    d.target, d.thread_id, d.pins = nil, nil, nil;   -- settings from v1.8
    return d;
end

local function json_string(s)
    s = tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', ''):gsub('\t', ' ');
    s = s:gsub('[%z\1-\31]', '');
    return '"' .. s .. '"';
end

-- Small JSON reader, enough for Discord's replies. Returns nil on bad input.
local function json_decode(s)
    if (type(s) ~= 'string') then return nil; end
    local pos = 1;
    local value;
    local function ws() pos = s:find('[^ \t\r\n]', pos) or (#s + 1); end
    local function str()
        local out = { };
        pos = pos + 1;
        while (pos <= #s) do
            local c = s:sub(pos, pos);
            if (c == '"') then pos = pos + 1; return table.concat(out); end
            if (c == '\\') then
                local e = s:sub(pos + 1, pos + 1);
                local map = { n = '\n', t = '\t', r = '\r', b = '\b', f = '\f' };
                if (e == 'u') then
                    local code = tonumber(s:sub(pos + 2, pos + 5), 16) or 63;
                    out[#out + 1] = code < 128 and string.char(code) or '?';
                    pos = pos + 6;
                else
                    out[#out + 1] = map[e] or e;
                    pos = pos + 2;
                end
            else
                out[#out + 1] = c;
                pos = pos + 1;
            end
        end
        error('unterminated string');
    end
    value = function ()
        ws();
        local c = s:sub(pos, pos);
        if (c == '{') then
            local t = { };
            pos = pos + 1; ws();
            if (s:sub(pos, pos) == '}') then pos = pos + 1; return t; end
            while (true) do
                ws();
                if (s:sub(pos, pos) ~= '"') then error('key'); end
                local k = str(); ws();
                if (s:sub(pos, pos) ~= ':') then error('colon'); end
                pos = pos + 1;
                t[k] = value(); ws();
                local d = s:sub(pos, pos); pos = pos + 1;
                if (d == '}') then return t; end
                if (d ~= ',') then error('object'); end
            end
        elseif (c == '[') then
            local t = { };
            pos = pos + 1; ws();
            if (s:sub(pos, pos) == ']') then pos = pos + 1; return t; end
            while (true) do
                t[#t + 1] = value(); ws();
                local d = s:sub(pos, pos); pos = pos + 1;
                if (d == ']') then return t; end
                if (d ~= ',') then error('array'); end
            end
        elseif (c == '"') then
            return str();
        elseif (s:sub(pos, pos + 3) == 'true') then pos = pos + 4; return true;
        elseif (s:sub(pos, pos + 4) == 'false') then pos = pos + 5; return false;
        elseif (s:sub(pos, pos + 3) == 'null') then pos = pos + 4; return nil;
        else
            local num = s:match('^-?%d+%.?%d*[eE]?[-+]?%d*', pos);
            if (num == nil or num == '') then error('value'); end
            pos = pos + #num;
            return tonumber(num);
        end
    end
    local ok, res = pcall(value);
    return ok and res or nil;
end

-- One HTTPS request. Tries LuaSec (bundled with newer Ashita), then falls back to Windows curl.exe.
-- Returns the HTTP status code (0 when nothing could be sent) and the reply body.
local function http_request(method, url, body, headers)
    headers = headers or { };
    local ok_https, https = pcall(require, 'socket.ssl.https');
    if (not ok_https) then
        ok_https, https = pcall(require, 'ssl.https');
    end
    local ok_ltn, ltn12 = pcall(require, 'socket.ltn12');
    if (not ok_ltn) then
        ok_ltn, ltn12 = pcall(require, 'ltn12');
    end

    if (ok_https and ok_ltn) then
        local hdr = { };
        for k, v in pairs(headers) do hdr[k] = v; end
        hdr['Content-Length'] = tostring(body and #body or 0);
        local resp = { };
        local ok, r, code = pcall(https.request, {
            url     = url,
            method  = method,
            headers = hdr,
            source  = body and ltn12.source.string(body) or nil,
            sink    = ltn12.sink.table(resp),
        });
        if (ok and r ~= nil and tonumber(code) ~= nil) then
            return tonumber(code), table.concat(resp);
        end
    end

    -- Fallback: curl.exe (included with Windows 10 and 11). Headers go through a file so the
    -- bot token is not on the command line.
    local base = ('%s\\discord_'):fmt(addon.path or '.');
    local f_hdr, f_body, f_out = base .. 'headers.txt', base .. 'upload.json', base .. 'reply.json';
    local f = io.open(f_hdr, 'wb');
    if (f == nil) then
        return 0, 'could not write a temp file in the addon folder';
    end
    for k, v in pairs(headers) do f:write(('%s: %s\n'):fmt(k, v)); end
    f:close();
    local data_arg = '-d ""';
    if (body ~= nil) then
        f = io.open(f_body, 'wb');
        if (f == nil) then os.remove(f_hdr); return 0, 'could not write a temp file in the addon folder'; end
        f:write(body);
        f:close();
        data_arg = ('--data-binary "@%s"'):fmt(f_body);
    end
    local cmd = ('curl.exe -s -X %s -H "@%s" %s -o "%s" -w "%%{http_code}" "%s"'):fmt(method, f_hdr, data_arg, f_out, url);
    local p = io.popen(cmd);
    local out = '';
    if (p ~= nil) then
        out = p:read('*a') or '';
        p:close();
    end
    local reply = '';
    f = io.open(f_out, 'rb');
    if (f ~= nil) then
        reply = f:read('*a') or '';
        f:close();
    end
    os.remove(f_hdr); os.remove(f_body); os.remove(f_out);
    if (p == nil) then
        return 0, 'no HTTPS library and curl.exe could not run';
    end
    return tonumber(out:match('%d+')) or 0, reply;
end

-- Short reason for a failed Discord reply.
local function discord_error(code, reply)
    local j = json_decode(reply);
    local text = ('HTTP %d'):fmt(code);
    if (type(j) == 'table' and j.message ~= nil) then
        text = ('%s: %s'):fmt(text, tostring(j.message));
    elseif (code == 0 and reply ~= nil and reply ~= '') then
        text = reply;
    end
    local hints = {
        [10003]  = ' (the forum post was not found, it may have been deleted)',
        [40067]  = ' (this forum requires a tag: set a Forum tag ID in the Discord settings)',
        [220001] = ' (the webhook is for a forum channel: pick "Forum channel" in the Discord settings)',
        [50013]  = ' (the bot is missing permissions: it needs View Channel and Pin Messages)',
        [50001]  = ' (the bot cannot see that channel or post)',
        [50083]  = ' (the post is archived)',
    };
    if (type(j) == 'table' and hints[tonumber(j.code) or 0] ~= nil) then
        text = text .. hints[tonumber(j.code)];
    elseif (code == 401) then
        text = text .. ' (the bot token is wrong)';
    end
    return text, (type(j) == 'table' and tonumber(j.code)) or 0;
end

local function bot_token_ok(t)
    -- Bot tokens are three dot separated base64 parts.
    return trim(t):match('^[%w_%-]+%.[%w_%-]+%.[%w_%-]+$') ~= nil;
end

local function bot_headers()
    return {
        ['Authorization'] = 'Bot ' .. trim(discord_cfg().bot_token),
        ['User-Agent']    = ('DiscordBot (https://github.com/jcofer555/eventtracker, %s)'):fmt(addon.version),
    };
end

-- Pins a message (bot token only).
local function bot_pin(channel_id, message_id)
    local code, reply = http_request('PUT', ('%s/channels/%s/messages/pins/%s'):fmt(DISCORD_API, channel_id, message_id), nil, bot_headers());
    if (code >= 200 and code < 300) then
        return true;
    end
    return false, (discord_error(code, reply));
end

local function webhook_id(url)
    return url:match('/webhooks/(%d+)/');
end

-- Which upload a message is: 'points', 'dbox', 'more' (a later part) or nil.
-- Embeds are told apart by their footer ('Event · Points', 'Event · Points · part 2/3'),
-- plain text messages from older versions by their first line.
local function message_kind(m)
    local e = type(m.embeds) == 'table' and m.embeds[1] or nil;
    local foot = (type(e) == 'table' and type(e.footer) == 'table') and tostring(e.footer.text or '') or '';
    if (foot ~= '') then
        if (foot:match(' part %d+/%d+$')) then return 'more'; end
        if (foot:match(' Points$')) then return 'points'; end
        if (foot:match(' Delivery box$')) then return 'dbox'; end
        return nil;
    end
    local content = tostring(m.content or '');
    local first = content:match('^[^\n]*') or '';
    if (first:match('^%*%*.*%*%* %- Points %- ')) then return 'points'; end
    if (first:match('^%*%*.*%*%* %- Delivery box %- ')) then return 'dbox'; end
    if (content:sub(1, 3) == '```') then return 'more'; end
    return nil;
end

-- Looks for a forum post with this title on Discord (bot token needed), for posts the addon
-- does not remember (made from another character or another computer).
-- Returns the post (thread) id and the ids of the addon's last points and dbox messages in it.
local function bot_find_post(url, title)
    local code, reply = http_request('GET', url, nil, { });
    local hook = json_decode(reply);
    if (code ~= 200 or type(hook) ~= 'table' or hook.channel_id == nil or hook.guild_id == nil) then
        return nil;
    end
    local forum, want = tostring(hook.channel_id), title:lower();
    local thread = nil;
    local function search(path)
        local c, r = http_request('GET', DISCORD_API .. path, nil, bot_headers());
        local j = json_decode(r);
        if (c ~= 200 or type(j) ~= 'table' or type(j.threads) ~= 'table') then return; end
        for _, t in ipairs(j.threads) do
            if (tostring(t.parent_id) == forum and tostring(t.name or ''):lower() == want) then
                thread = tostring(t.id);
                return;
            end
        end
    end
    search(('/guilds/%s/threads/active'):fmt(tostring(hook.guild_id)));
    if (thread == nil) then
        search(('/channels/%s/threads/archived/public?limit=100'):fmt(forum));
    end
    if (thread == nil) then
        return nil;
    end

    -- The addon's own messages in the post, oldest first. A bot cannot read message text without
    -- the Message Content intent, so the text is read back through the webhook instead.
    local msgs = { };
    code, reply = http_request('GET', ('%s/channels/%s/messages?limit=100'):fmt(DISCORD_API, thread), nil, bot_headers());
    local list = json_decode(reply);
    if (code == 200 and type(list) == 'table') then
        local wid, cur = webhook_id(url), nil;
        for i = #list, 1, -1 do
            local m = list[i];
            if (type(m) == 'table' and tostring(m.webhook_id or '') == wid) then
                local full = m;
                if ((m.content or '') == '' and (type(m.embeds) ~= 'table' or #m.embeds == 0)) then
                    local c2, r2 = http_request('GET', ('%s/messages/%s?thread_id=%s'):fmt(url, tostring(m.id), thread), nil, { });
                    local j2 = json_decode(r2);
                    full = (c2 == 200 and type(j2) == 'table') and j2 or { };
                end
                local kind = message_kind(full);
                if (kind == 'points' or kind == 'dbox') then
                    cur = { tostring(m.id) };
                    msgs[kind] = cur;
                elseif (kind == 'more' and cur ~= nil) then
                    cur[#cur + 1] = tostring(m.id);
                else
                    cur = nil;
                end
            else
                cur = nil;
            end
        end
    end
    return thread, msgs;
end

-- Sends one upload (kind is 'points' or 'dbox') under the event's post title.
--   The addon remembers each title's post and messages. When the title is known (or a forum post
--   with that title is found with the bot), the old points or dbox message is edited in place.
--   Otherwise a new forum post with that title is made (or new messages, in a regular channel).
local function discord_send(ev, kind, messages, switched)
    local cfg = discord_cfg();
    local d   = event_discord(ev);
    local url = trim(data.webhook);
    if (not valid_webhook(url)) then
        set_status('Set a Discord webhook URL first (Discord section on the main screen).');
        return false;
    end
    if (not d.post) then
        set_status(('Discord posting is turned off for "%s" (checkbox in the event list on the main screen).'):fmt(ev.name));
        return false;
    end
    local forum = (cfg.mode == 'forum');
    local title = (trim(d.title) ~= '' and trim(d.title) or ev.name):sub(1, 100);
    local key   = cfg.mode .. ':' .. title:lower();
    local wid   = webhook_id(url);

    local rec = cfg.posts[key];
    if (type(rec) ~= 'table' or rec.webhook ~= wid) then rec = nil; end
    local found = false;
    if (rec == nil and forum and bot_token_ok(cfg.bot_token)) then
        local thread, msgs = bot_find_post(url, title);
        if (thread ~= nil) then
            rec = { webhook = wid, thread = thread, channel = thread, msgs = msgs };
            found = true;
        end
    end
    if (rec == nil) then
        rec = { webhook = wid, thread = '', channel = '', msgs = { } };
    end
    rec.title = title;
    rec.msgs  = type(rec.msgs) == 'table' and rec.msgs or { };
    rec.thread  = tostring(rec.thread or '');
    rec.channel = tostring(rec.channel or '');

    local function in_thread(u, first)
        if (forum and rec.thread ~= '') then
            return u .. (first and '?' or '&') .. 'thread_id=' .. rec.thread;
        end
        return u;
    end

    local old = rec.msgs[kind] or { };
    local ids, edited, created = { }, 0, 0;
    local retried = false;
    local i = 1;
    while (i <= #messages) do
        -- Each message is one embed; content is cleared so older plain text messages turn into embeds.
        local content = ('"","embeds":[%s]'):fmt(messages[i]);
        local done    = false;
        local restart = false;
        repeat

        -- Edit the message that is already there.
        if (old[i] ~= nil) then
            local code, reply = http_request('PATCH', in_thread(('%s/messages/%s'):fmt(url, old[i]), true),
                ('{"content":%s}'):fmt(content), { ['Content-Type'] = 'application/json' });
            if (code >= 200 and code < 300) then
                ids[i] = old[i];
                edited = edited + 1;
                done = true;
            else
                local _, dcode = discord_error(code, reply);
                if (dcode == 10003 and not retried) then
                    retried = true;
                    -- The post is gone: start over with a new post.
                    rec.thread, rec.channel, rec.msgs, old, ids = '', '', { }, { }, { };
                    restart = true;
                    break;
                end
                -- Message deleted (or cannot be edited): post a new one below.
            end
        end

        if (not done) then
            local fields = { ('"username":"Event Tracker","content":%s'):fmt(content) };
            if (forum and rec.thread == '') then
                fields[#fields + 1] = '"thread_name":' .. json_string(title);
                if (cfg.tag_id:match('^%d+$')) then
                    fields[#fields + 1] = ('"applied_tags":["%s"]'):fmt(cfg.tag_id);
                end
            end
            local code, reply = http_request('POST', in_thread(url .. '?wait=true', false),
                '{' .. table.concat(fields, ',') .. '}', { ['Content-Type'] = 'application/json' });
            if (code < 200 or code >= 300) then
                local text, dcode = discord_error(code, reply);
                if (dcode == 10003 and rec.thread ~= '' and not retried) then
                    retried = true;
                    rec.thread, rec.channel, rec.msgs, old, ids = '', '', { }, { }, { };
                    restart = true;
                    break;
                end
                -- Wrong channel type picked: switch it and try once more.
                --   220001: forum webhook used without a post, 220003: post made through a regular channel webhook.
                local msg_l = tostring((json_decode(reply) or { }).message or ''):lower();
                local to_channel = forum and (dcode == 220003 or msg_l:find('only create threads in forum', 1, true) ~= nil);
                local to_forum   = (not forum) and (dcode == 220001 or msg_l:find('must have a thread_name or thread_id', 1, true) ~= nil);
                if ((to_channel or to_forum) and not switched and edited == 0 and created == 0) then
                    cfg.mode = to_channel and 'channel' or 'forum';
                    ui.tag_id[1] = cfg.tag_id;
                    save();
                    local ok = discord_send(ev, kind, messages, true);
                    set_status(('This webhook is for a %s, so the Discord setting was switched to "%s". %s'):fmt(
                        to_channel and 'regular channel' or 'forum channel',
                        to_channel and 'Regular channel' or 'Forum channel', ui.status));
                    return ok;
                end
                if (to_channel) then
                    text = 'this webhook is for a regular channel. Pick "Regular channel" in the Discord settings, or use a forum channel\'s webhook.';
                elseif (to_forum) then
                    text = 'this webhook is for a forum channel. Pick "Forum channel" in the Discord settings.';
                end
                set_status(('Discord upload failed on part %d/%d: %s'):fmt(i, #messages, text));
                return false;
            end
            local m = json_decode(reply) or { };
            if (m.id == nil) then
                set_status('Discord did not return the message id.');
                return false;
            end
            ids[i] = tostring(m.id);
            rec.channel = tostring(m.channel_id or rec.channel);
            if (forum and rec.thread == '') then
                -- A new post's id is the channel its first message landed in.
                rec.thread = rec.channel;
            end
            created = created + 1;
        end
        until true;
        if (restart) then
            i, edited, created = 1, 0, 0;
        else
            i = i + 1;
        end
    end

    -- The list got shorter: remove the parts that are no longer needed.
    for j = #messages + 1, #old do
        http_request('DELETE', in_thread(('%s/messages/%s'):fmt(url, old[j]), true), nil, { });
    end

    rec.msgs[kind] = ids;
    if (forum and rec.channel == '') then rec.channel = rec.thread; end
    cfg.posts[key] = rec;
    save();

    local where = forum and ('post "%s"'):fmt(title) or 'the channel';
    local text;
    if (edited > 0 and created == 0) then
        text = ('Updated %s in %s.'):fmt(kind, where);
    elseif (edited > 0) then
        text = ('Updated %s in %s (%d new part%s).'):fmt(kind, where, created, created == 1 and '' or 's');
    else
        text = ('Posted %s to %s.'):fmt(kind, where);
    end
    if (found) then text = text .. ' (Found the post on Discord.)'; end

    -- Pinning (bot token only). Pinning a message that is already pinned does nothing.
    if (cfg.pin) then
        if (not bot_token_ok(cfg.bot_token)) then
            text = text .. ' Not pinned: no bot token set.';
        elseif (rec.channel == '') then
            text = text .. ' Not pinned: the channel is not known yet, post once more.';
        else
            local failed = nil;
            for _, id in ipairs(ids) do
                local ok, err = bot_pin(rec.channel, id);
                if (not ok) then failed = err; break; end
            end
            text = text .. (failed and (' Pin failed: ' .. failed) or ' Pinned.');
        end
    end
    set_status(text);
    return true;
end

----------------------------------------------------------------------------------------------------
-- Main window: event list
----------------------------------------------------------------------------------------------------
local function draw_window_settings()
    if (not imgui.CollapsingHeader('Window')) then
        return;
    end
    local top = { data.on_top == true };
    if (imgui.Checkbox('Always on top##et_ontop', top)) then
        data.on_top = top[1];
        save();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Keeps the Event Tracker window in front of other addon windows (XIUI and others)\nand the game menus. Other windows still come forward while you click or drag them.');
    end
    if (top[1]) then
        imgui.Indent(20);
        local hide = { data.hide_overlays ~= false };
        if (imgui.Checkbox('Hide XIUI and other overlays while the window is open##et_hideov', hide)) then
            data.hide_overlays = hide[1];
            save();
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('XIUI draws on a layer that is always above every window, so it can only be kept\nout of the way by hiding it. They come back as soon as you close this window.');
        end
        imgui.Unindent(20);
    end
    local pad = { data.pad_close ~= false };
    if (imgui.Checkbox('Controller: B x3 closes the window##et_padclose', pad)) then
        data.pad_close = pad[1];
        save();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('On an Xbox controller, press B three times quickly to close the Event Tracker window\n(the presses still reach the game). /et opens it again.');
    end
    local esc = { data.esc_close ~= false };
    if (imgui.Checkbox('Keyboard: Esc x3 closes the window##et_escclose', esc)) then
        data.esc_close = esc[1];
        save();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Press Esc three times quickly to close the Event Tracker window\n(the presses still reach the game). /et opens it again.');
    end
end

local function draw_discord_settings()
    if (not imgui.CollapsingHeader('Discord')) then
        return;
    end
    local cfg = discord_cfg();
    imgui.TextColored(COLOR_GREY, 'Discord channel > Edit Channel > Integrations > Webhooks > Copy Webhook URL');
    imgui.PushItemWidth(-90);
    imgui.InputText('##webhook', ui.webhook, 256, ImGuiInputTextFlags_Password);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Save URL')) then
        local url = trim(ui.webhook[1]);
        if (#url > 0 and not valid_webhook(url)) then
            set_status('That does not look like a Discord webhook URL.');
        else
            data.webhook = url;
            save();
            set_status(#url > 0 and 'Webhook saved.' or 'Webhook cleared.');
        end
    end
    imgui.TextColored(valid_webhook(data.webhook) and COLOR_GREEN or COLOR_GREY,
        valid_webhook(data.webhook) and 'Webhook is set.' or 'No webhook set.');

    imgui.Text('Webhook channel type:');
    imgui.SameLine();
    if (imgui.RadioButton('Regular channel##dc_mode', cfg.mode == 'channel')) then
        cfg.mode = 'channel';
        save();
    end
    imgui.SameLine();
    if (imgui.RadioButton('Forum channel##dc_mode', cfg.mode == 'forum')) then
        cfg.mode = 'forum';
        save();
    end
    if (cfg.mode == 'forum') then
        imgui.TextColored(COLOR_GREY, 'Uploads go into the forum post with the title you type in the event\'s Discord popup.');
        imgui.Text('Forum tag ID (only if the forum requires a tag):');
        imgui.SameLine();
        imgui.PushItemWidth(170);
        if (imgui.InputText('##dc_tag', ui.tag_id, 32)) then
            local t = trim(ui.tag_id[1]);
            if (t == '' or t:match('^%d+$')) then
                cfg.tag_id = t;
                save();
            end
        end
        imgui.PopItemWidth();
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Developer Mode on, then right click the tag in the forum settings > Copy ID.');
        end
    end

    imgui.Separator();
    local pin = { cfg.pin };
    if (imgui.Checkbox('Pin posted messages##dc_pin', pin)) then
        cfg.pin = pin[1];
        save();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('A webhook cannot pin, so this uses a Discord bot.\nThe bot must be in the server with View Channel and Pin Messages.');
    end
    if (cfg.pin) then
        imgui.TextColored(COLOR_GREY, 'Bot token (discord.com/developers > your app > Bot > Reset Token):');
        imgui.PushItemWidth(-90);
        imgui.InputText('##dc_token', ui.bot_token, 128, ImGuiInputTextFlags_Password);
        imgui.PopItemWidth();
        imgui.SameLine();
        if (imgui.Button('Save Token')) then
            local t = trim(ui.bot_token[1]);
            if (#t > 0 and not bot_token_ok(t)) then
                set_status('That does not look like a bot token.');
            else
                cfg.bot_token = t;
                save();
                set_status(#t > 0 and 'Bot token saved.' or 'Bot token cleared.');
            end
        end
        imgui.TextColored(bot_token_ok(cfg.bot_token) and COLOR_GREEN or COLOR_GREY,
            bot_token_ok(cfg.bot_token) and 'Bot token is set.' or 'No bot token set: messages will post but not pin.');
    end
end

local function draw_event_list()
    imgui.Text('Known event:');
    imgui.SameLine();
    imgui.PushItemWidth(200);
    local picked = draw_known_combo('##known_pick', known_event(ui.new_event[1]) and known_event(ui.new_event[1]).name or nil, true);
    imgui.PopItemWidth();
    if (picked == false) then
        ui.new_event[1] = '';
    elseif (picked ~= nil) then
        ui.new_event[1] = picked.name;
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Events from the HorizonXI wiki come with their info, drop list and key items.\nPick Custom to type your own name.');
    end
    imgui.Text('New event:');
    imgui.SameLine();
    imgui.PushItemWidth(220);
    local enter = imgui.InputText('##new_event', ui.new_event, MAX_EVENT_LEN, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Add Event') or enter) then
        local name = trim(ui.new_event[1]);
        if (#name == 0) then
            set_status('Type an event name first.');
        else
            local exists = false;
            for _, ev in ipairs(data.events) do
                if (ev.name:lower() == name:lower()) then exists = true; break; end
            end
            if (exists) then
                set_status(('"%s" already exists.'):fmt(name));
            else
                local ev = { name = name, parties = 1, players = { } };
                fix_event(ev);   -- a name that matches a known event gets its info, drops and key items
                table.insert(data.events, ev);
                save();
                ui.new_event[1] = '';
                set_status(ev.known ~= nil and ('Added event "%s" with its wiki info, drops and key items.'):fmt(name)
                    or ('Added event "%s".'):fmt(name));
            end
        end
    end

    draw_window_settings();
    draw_discord_settings();
    imgui.Separator();

    if (#data.events == 0) then
        imgui.TextColored(COLOR_GREY, 'No events yet. Add one above, for example "Waking The Beast".');
        return;
    end

    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_SizingStretchProp);
    if (imgui.BeginTable('##events', 5, flags)) then
        imgui.TableSetupColumn('Event', ImGuiTableColumnFlags_WidthStretch);
        imgui.TableSetupColumn('Players', ImGuiTableColumnFlags_WidthFixed, 55);
        imgui.TableSetupColumn('Parties', ImGuiTableColumnFlags_WidthFixed, 55);
        imgui.TableSetupColumn('Discord', ImGuiTableColumnFlags_WidthFixed, 55);
        imgui.TableSetupColumn('##remove', ImGuiTableColumnFlags_WidthFixed, 60);
        imgui.TableHeadersRow();

        local remove_idx = nil;
        for i, ev in ipairs(data.events) do
            imgui.TableNextRow();
            imgui.TableNextColumn();
            if (imgui.Selectable(('%s##ev%d'):fmt(ev.name, i), false)) then
                ui.current = i;
            end
            if (imgui.IsItemHovered()) then
                imgui.SetTooltip('Click to open this event.');
            end
            imgui.TableNextColumn();
            imgui.Text(tostring(#(ev.players or { })));
            imgui.TableNextColumn();
            imgui.Text(tostring(ev.parties or 1));
            imgui.TableNextColumn();
            local dc = event_discord(ev);
            local post = { dc.post };
            if (imgui.Checkbox('##dcpost' .. i, post)) then
                dc.post = post[1];
                save();
            end
            if (imgui.IsItemHovered()) then
                imgui.SetTooltip('Checked = this event can be posted to Discord.');
            end
            imgui.TableNextColumn();
            if (confirm_button('Remove', 'rmev' .. i)) then
                remove_idx = i;
            end
        end
        imgui.EndTable();

        if (remove_idx ~= nil) then
            local ev = table.remove(data.events, remove_idx);
            save();
            set_status(('Removed event "%s".'):fmt(ev.name));
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Event view: Players tab
----------------------------------------------------------------------------------------------------
local function draw_add_players(ev, st)
    imgui.Text('Search / add:');
    imgui.SameLine();
    imgui.PushItemWidth(140);
    local enter = imgui.InputText('##new_player', st.new_player, MAX_NAME_LEN + 1, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Add Player') or enter) then
        if (add_player(ev, st.new_player[1])) then
            st.new_player[1] = '';
        end
    end
    imgui.SameLine();
    if (imgui.Button('Add Target')) then
        local n = target_player_name();
        if (n == nil) then
            set_status('Target a player first.');
        else
            add_player(ev, n);
        end
    end
    imgui.SameLine();
    if (imgui.Button('Add Party')) then
        local party = AshitaCore:GetMemoryManager():GetParty();
        local c = 0;
        for i = 0, 17 do
            if (party:GetMemberIsActive(i) ~= 0) then
                local n = normalize_name(party:GetMemberName(i));
                if (n ~= nil and find_player(ev, n) == nil and blacklisted(n) == nil) then
                    table.insert(ev.players, { name = n, points = 0, party = first_open_party(ev), leader = false });
                    c = c + 1;
                end
            end
        end
        save();
        set_status(('Added %d party/alliance member(s).'):fmt(c));
    end

    -- Runs the game's /sea all <name>. Results show in the game's Search menu.
    local typed = trim(st.new_player[1]);
    if (#typed > 0 and not typed:find('[^%a]')) then
        if (imgui.Button(('Search Online for "%s"'):fmt(typed))) then
            AshitaCore:GetChatManager():QueueCommand(1, ('/sea all %s'):fmt(typed));
            set_status('Results open in the game Search menu. Type the name you want here and press Add Player.');
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Runs /sea all <name>. The results show in the game menu, not in this window.');
        end
        imgui.SameLine();
    end
    draw_capture(ev);
end

local function draw_alliance_controls(ev, st)
    imgui.Text('Parties:');
    imgui.SameLine();
    local box = { ev.parties };
    amount_box('parties', box, 1, 3);
    if (box[1] ~= ev.parties) then
        ev.parties = box[1];
        fix_event(ev);
        save();
    end
    if (ev.parties > 1) then
        imgui.SameLine();
        if (imgui.Button('Auto Split')) then
            -- Fills party 1, then 2, then 3 in list order, 6 each. Leaders marked earlier stay
            -- leaders when they stay in the same party; nobody is made leader automatically.
            for i, p in ipairs(ev.players) do
                local n = math.min(ev.parties, math.floor((i - 1) / PARTY_SIZE) + 1);
                if (p.party ~= n) then p.leader = false; end
                p.party = n;
            end
            fix_event(ev);
            save();
            set_status('Players split into parties of 6. Tick Lead for each party leader.');
        end
    end
    imgui.SameLine();
    if (imgui.Button('Tell Leaders')) then
        tell_leaders(ev);
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Sends each party leader (Lead box, other than you) a /tell listing who they should invite.');
    end
    if (ev.parties > 1) then

        imgui.Text('Move selected to:');
        for n = 1, ev.parties do
            imgui.SameLine();
            if (imgui.Button(('Party %d##mv'):fmt(n))) then
                for _, p in ipairs(ev.players) do
                    if (sel_box(st.sel_inv, p.name)[1]) then
                        if (p.party ~= n) then p.leader = false; end
                        p.party = n;
                    end
                end
                save();
            end
        end

        -- Live counts from the game: slots 0-5 are your party, 6-11 and 12-17 the other alliance parties.
        local live = { 0, 0, 0 };
        local party = AshitaCore:GetMemoryManager():GetParty();
        for i = 0, 17 do
            if (party:GetMemberIsActive(i) ~= 0) then
                local n = math.floor(i / 6) + 1;
                live[n] = live[n] + 1;
            end
        end
        local parts = { };
        for n = 1, ev.parties do
            parts[#parts + 1] = ('P%d: %d/6 (planned %d)'):fmt(n, live[n], party_size(ev, n));
        end
        imgui.TextColored(COLOR_BLUE, table.concat(parts, '   ') .. ('   (you: P%d)'):fmt(my_party(ev)));
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Live counts come from the game: your own party first, then the other alliance parties.\nPlanned = players on this list in that party. Your party is the one you are listed in (P1 if you are not listed).');
        end
    end
end

-- Removes the selected players (sel = st.sel_inv or st.sel_pts), or everyone when sel is nil.
local function remove_players(ev, st, sel)
    local keep, removed = { }, 0;
    for _, p in ipairs(ev.players) do
        if (sel == nil or sel_box(sel, p.name)[1]) then
            keep_removed(ev, p);
            st.sel_inv[p.name] = nil;
            st.sel_pts[p.name] = nil;
            st.invited[p.name] = nil;
            removed = removed + 1;
        else
            keep[#keep + 1] = p;
        end
    end
    if (removed == 0) then
        set_status('No players selected.');
        return;
    end
    -- Rebuild the list in place so the saved table keeps its identity.
    for i = #ev.players, 1, -1 do ev.players[i] = nil; end
    for i, p in ipairs(keep) do ev.players[i] = p; end
    save();
    set_status(('Removed %d player(s).'):fmt(removed));
end

local function count_selected(ev, sel)
    local n = 0;
    for _, p in ipairs(ev.players) do
        if (sel_box(sel, p.name)[1]) then n = n + 1; end
    end
    return n;
end

----------------------------------------------------------------------------------------------------
-- Share points in chat (same channels as dboxtracker)
----------------------------------------------------------------------------------------------------
local SHARE_MODES = {
    { label = 'Say',        cmd = '/s'  },
    { label = 'Tell',       cmd = '/t'  },
    { label = 'Party',      cmd = '/p'  },
    { label = 'Linkshell',  cmd = '/l'  },
    { label = 'Linkshell2', cmd = '/l2' },
    { label = 'Yell',       cmd = '/y'  },
    { label = 'Shout',      cmd = '/sh' },
};
-- HorizonXI (LandSandBoat) keeps at most 128 bytes of a chat or tell message (Str[128] / Mes[128]
-- in the chat packets) and cuts off the rest. Lines are kept to 120 bytes after the /p, /l, /t Name
-- part, which leaves a safety margin, and a long list is split into several lines.
local MAX_CHAT_LINE = 120;

local share = {
    req   = false,
    modes = { { true } },   -- one checkbox per channel in SHARE_MODES, Say picked by default
    tell  = { '' },
    text  = { '' },          -- optional message sent first, {Phrase} tags allowed
    at_search = { '' },      -- auto-translate phrase finder
    at_cat    = nil,
};
for i = 2, #SHARE_MODES do share.modes[i] = { false }; end

local function tell_picked()
    for i, m in ipairs(SHARE_MODES) do
        if (m.label == 'Tell' and share.modes[i][1]) then return true; end
    end
    return false;
end

local function chat_safe(text)
    return (tostring(text):gsub('%c', ''));
end

-- Length of a line as the game gets it: each {Phrase} tag is sent as 6 bytes.
local function chat_len(text)
    return #at.from_tags(text);
end

-- Cuts a line down to max bytes as sent (default MAX_CHAT_LINE), without splitting a {Phrase} tag.
local function fit_chat(text, max)
    max = max or MAX_CHAT_LINE;
    while (chat_len(text) > max) do
        local cut = text:match('^(.*){[^{}]*}$');
        if (cut == nil) then
            cut = text:sub(1, -2):gsub('{[^{}]*$', '');   -- drop a tag that was cut in half
        end
        text = cut;
    end
    return text;
end

-- Names of {tags} in the text that are not known auto-translate phrases.
local function unknown_tags(text)
    local unknown = { };
    at.from_tags(text, unknown);
    return unknown;
end

-- Builds the chat lines for the selected players, highest points first.
local function share_lines(ev, st)
    local list = { };
    for _, p in ipairs(ev.players) do
        if (sel_box(st.sel_pts, p.name)[1]) then list[#list + 1] = p; end
    end
    table.sort(list, function (a, b)
        if (a.points == b.points) then return a.name < b.name; end
        return a.points > b.points;
    end);
    local lines = { };
    local title = chat_safe(ev.name);
    title = fit_chat(title, 40);   -- leave room for names on every line
    local head = title .. ' points: ';
    local cur = head;
    for i, p in ipairs(list) do
        local part = ('%s %d'):fmt(p.name, p.points);
        if (cur ~= head and chat_len(cur) + #part + 2 > MAX_CHAT_LINE - 8) then   -- 8 = room for " (1/3)"
            lines[#lines + 1] = cur;
            cur = head;
        end
        cur = cur .. ((cur == head) and '' or ', ') .. part;
    end
    if (cur ~= head) then lines[#lines + 1] = cur; end
    -- Number the lines when there is more than one, e.g. "(1/3)".
    if (#lines > 1) then
        for i = 1, #lines do
            local tag = (' (%d/%d)'):fmt(i, #lines);
            if (chat_len(lines[i]) + #tag <= MAX_CHAT_LINE) then lines[i] = lines[i] .. tag; end
        end
    end
    return lines;
end

-- Sends chat lines in every channel checked in the share popup.
local function send_lines(lines)
    -- The optional message from the popup goes first, as its own line.
    local text = fit_chat(chat_safe(trim(share.text[1])));
    if (text ~= '') then
        local all = { text };
        for _, l in ipairs(lines) do all[#all + 1] = l; end
        lines = all;
    end
    if (#lines == 0) then
        set_status('Nothing to share.');
        return false;
    end
    local prefixes, labels = { }, { };
    for i, m in ipairs(SHARE_MODES) do
        if (share.modes[i][1]) then
            local prefix = m.cmd;
            if (m.label == 'Tell') then
                local who = trim(share.tell[1]);
                if (not who:match('^%a+$') or #who < 3 or #who > 15) then
                    set_status('Enter the name of the player to send the tell to (letters only).');
                    return false;
                end
                prefix = ('%s %s'):fmt(m.cmd, who);
            end
            prefixes[#prefixes + 1] = prefix;
            labels[#labels + 1] = m.label;
        end
    end
    if (#prefixes == 0) then
        set_status('Pick at least one channel to share in.');
        return false;
    end
    -- Sent through the same queue as invites, one line at a time with a delay in between,
    -- so every line reaches every channel.
    for _, prefix in ipairs(prefixes) do
        for _, l in ipairs(lines) do
            table.insert(invite.queue, { cmd = ('%s %s'):fmt(prefix, l), name = '', chat = true });
        end
    end
    local unknown = unknown_tags(table.concat(lines, ' '));
    if (#unknown > 0) then
        set_status(('Sharing %d line(s) in %s. Not auto-translate phrases, sent as typed: {%s}'):fmt(
            #lines, table.concat(labels, ', '), table.concat(unknown, '}, {')));
    else
        set_status(('Sharing %d line(s) in %s.'):fmt(#lines, table.concat(labels, ', ')));
    end
    return true;
end

local function send_share(ev, st)
    local lines = share_lines(ev, st);
    if (#lines == 0 and trim(share.text[1]) == '') then
        set_status('Select the players to share first, or type a message.');
        return false;
    end
    return send_lines(lines);
end

-- Optional message line with the auto-translate phrase finder, used by both share popups.
local function draw_share_message()
    imgui.Text('Message (optional, sent first):');
    imgui.PushItemWidth(360);
    imgui.InputText('##share_text', share.text, 256);
    imgui.PopItemWidth();
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Type an auto-translate phrase in curly brackets, like {Thank you.} or {Good job!}.\nIt works in the event name too. Pick one below to add it.');
    end
    local text = trim(share.text[1]);
    if (text ~= '') then
        local unknown = unknown_tags(text);
        if (#unknown > 0) then
            imgui.TextColored(COLOR_RED, ('Not auto-translate phrases (sent as typed): {%s}'):fmt(table.concat(unknown, '}, {')));
        end
        local n = chat_len(chat_safe(text));
        if (n > MAX_CHAT_LINE) then
            imgui.TextColored(COLOR_RED, ('Message is %d bytes, only the first %d are sent.'):fmt(n, MAX_CHAT_LINE));
        end
    end
    if (imgui.CollapsingHeader('Auto-translate phrases##share_at')) then
        imgui.PushItemWidth(180);
        imgui.InputText('Search##share_at_search', share.at_search, 64);
        imgui.PopItemWidth();
        imgui.SameLine();
        local cat_list = at.categories();
        local cat_label = 'All categories';
        for _, c in ipairs(cat_list) do
            if (c[1] == share.at_cat) then cat_label = c[2]; end
        end
        imgui.PushItemWidth(170);
        if (imgui.BeginCombo('##share_at_cat', cat_label)) then
            ui.popup_seen = true;
            if (imgui.Selectable('All categories', share.at_cat == nil)) then share.at_cat = nil; end
            for i, c in ipairs(cat_list) do
                imgui.PushID(('share_at_cat_%d'):fmt(i));
                if (imgui.Selectable(c[2], c[1] == share.at_cat)) then share.at_cat = c[1]; end
                imgui.PopID();
            end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        imgui.TextDisabled('Click a phrase to add it to the end of the message.');
        local found = at.search(share.at_search[1], share.at_cat, 200);
        imgui.BeginChild('##share_at_list', { 360, 150 });
        for i, e in ipairs(found) do
            imgui.PushID(('share_at_%d'):fmt(i));
            if (imgui.Selectable(e[1], false)) then
                local cur = share.text[1];
                if (cur ~= '' and not cur:match('%s$')) then cur = cur .. ' '; end
                share.text[1] = cur .. '{' .. e[1] .. '}';
            end
            imgui.PopID();
        end
        if (#found == 0) then imgui.TextDisabled('No phrases match.'); end
        imgui.EndChild();
    end
end

-- Channel picker used by both share popups. Returns true when Send was pressed.
local function draw_share_channels()
    draw_share_message();
    imgui.Separator();
    imgui.Text('Send to (pick one or more):');
    for i, m in ipairs(SHARE_MODES) do
        imgui.Checkbox(('%s (%s)##share_%d'):fmt(m.label, m.cmd, i), share.modes[i]);
    end
    if (tell_picked()) then
        imgui.PushItemWidth(150);
        imgui.InputText('Player name##share_tell', share.tell, 16);
        imgui.PopItemWidth();
    end
    imgui.Separator();
    local send = imgui.Button('Send##share_send');
    imgui.SameLine();
    if (imgui.Button('Cancel##share_cancel')) then
        imgui.CloseCurrentPopup();
    end
    return send;
end

local function draw_share_popup(ev, st)
    if (share.req) then
        imgui.OpenPopup('Share Points##et_share');
        share.req = false;
    end
    if (not imgui.BeginPopup('Share Points##et_share')) then
        return;
    end
    ui.popup_seen = true;
    local lines = share_lines(ev, st);
    imgui.Text(('Share points for %d selected player(s)'):fmt(count_selected(ev, st.sel_pts)));
    for _, l in ipairs(lines) do
        imgui.TextColored(COLOR_GREY, l);
    end
    imgui.Separator();
    if (draw_share_channels()) then
        if (send_share(ev, st)) then imgui.CloseCurrentPopup(); end
    end
    imgui.EndPopup();
end

----------------------------------------------------------------------------------------------------
-- Chat tools: /tell popup (Msg buttons), party chat templates, ready check
----------------------------------------------------------------------------------------------------
-- Channel for templates and ready checks (no Tell).
local function chat_mode()
    local m = SHARE_MODES[tonumber(data.chat_mode) or 3];
    if (m == nil or m.label == 'Tell') then m = SHARE_MODES[3]; end
    return m;
end

-- Queues one chat line (cut to the chat limit). {Phrase} tags become auto-translate phrases.
local function queue_chat(prefix, text)
    text = fit_chat(chat_safe(trim(text)));
    if (text == '') then return false; end
    table.insert(invite.queue, { cmd = ('%s %s'):fmt(prefix, text), name = '', chat = true });
    return true;
end

local function fill_template(ev, text)
    local name = ev and ev.name or '';
    return (tostring(text):gsub('%%event%%', function () return name; end));
end

-- /tell popup
local tell_ui = { req = false, name = '', text = { '' } };

open_tell = function (name)
    tell_ui.name = name;
    tell_ui.req = true;
end

local function draw_tell_popup(ev)
    if (tell_ui.req) then
        imgui.OpenPopup('Message##et_tell');
        tell_ui.req = false;
    end
    if (not imgui.BeginPopup('Message##et_tell')) then
        return;
    end
    ui.popup_seen = true;
    imgui.TextColored(COLOR_GOLD, ('/tell %s'):fmt(tell_ui.name));
    imgui.PushItemWidth(360);
    local enter = imgui.InputText('##tell_text', tell_ui.text, 256, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Auto-translate phrases work here too, like {Thank you.}');
    end
    local n = chat_len(chat_safe(trim(tell_ui.text[1])));
    if (n > MAX_CHAT_LINE) then
        imgui.TextColored(COLOR_RED, ('Message is %d bytes, only the first %d are sent.'):fmt(n, MAX_CHAT_LINE));
    end
    if (imgui.Button('Send##tell_send') or enter) then
        if (queue_chat(('/tell %s'):fmt(tell_ui.name), tell_ui.text[1])) then
            set_status(('Sending a tell to %s.'):fmt(tell_ui.name));
            tell_ui.text[1] = '';
            imgui.CloseCurrentPopup();
        else
            set_status('Type a message first.');
        end
    end
    imgui.SameLine();
    if (imgui.Button('Cancel##tell_cancel')) then
        imgui.CloseCurrentPopup();
    end
    if (#data.templates > 0) then
        imgui.Separator();
        imgui.TextDisabled('Templates (click to use):');
        imgui.BeginChild('##tell_tpl', { 360, 120 });
        for i, t in ipairs(data.templates) do
            imgui.PushID('tt' .. i);
            if (imgui.Selectable(fill_template(ev, t), false)) then
                tell_ui.text[1] = fill_template(ev, t);
            end
            imgui.PopID();
        end
        imgui.EndChild();
    end
    imgui.EndPopup();
end

-- Party chat templates popup (Chat button in the event header).
local tpl_ui = { req = false, new = { '' }, edit = nil, edit_text = { '' } };

local function draw_mode_combo(id)
    local m = chat_mode();
    imgui.PushItemWidth(150);
    if (imgui.BeginCombo(id, ('%s (%s)'):fmt(m.label, m.cmd))) then
        ui.popup_seen = true;
        for i, x in ipairs(SHARE_MODES) do
            if (x.label ~= 'Tell' and imgui.Selectable(('%s (%s)'):fmt(x.label, x.cmd), x == m)) then
                data.chat_mode = i;
                save();
            end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
end

local function draw_templates_popup(ev)
    if (tpl_ui.req) then
        imgui.OpenPopup('Party Chat##et_tpl');
        tpl_ui.req = false;
    end
    if (not imgui.BeginPopup('Party Chat##et_tpl')) then
        return;
    end
    ui.popup_seen = true;
    imgui.Text('Send in:');
    imgui.SameLine();
    draw_mode_combo('##tpl_mode');
    imgui.SameLine();
    imgui.TextDisabled('(party chat reaches the whole alliance)');
    imgui.Separator();
    local remove = nil;
    for i, t in ipairs(data.templates) do
        imgui.PushID('tpl' .. i);
        if (tpl_ui.edit == i) then
            imgui.PushItemWidth(380);
            imgui.InputText('##tpl_edit', tpl_ui.edit_text, 256);
            imgui.PopItemWidth();
            imgui.SameLine();
            if (imgui.SmallButton('Save')) then
                if (trim(tpl_ui.edit_text[1]) ~= '') then
                    data.templates[i] = trim(tpl_ui.edit_text[1]);
                    save();
                end
                tpl_ui.edit = nil;
            end
        else
            if (imgui.SmallButton('Send')) then
                local m = chat_mode();
                if (queue_chat(m.cmd, fill_template(ev, t))) then
                    set_status(('Sending in %s: %s'):fmt(m.label, fill_template(ev, t)));
                end
            end
            imgui.SameLine();
            imgui.Text(fill_template(ev, t));
            imgui.SameLine();
            if (imgui.SmallButton('Edit')) then
                tpl_ui.edit = i;
                tpl_ui.edit_text[1] = t;
            end
            imgui.SameLine();
            if (imgui.SmallButton('X')) then
                remove = i;
            end
            if (imgui.IsItemHovered()) then
                imgui.SetTooltip('Delete this template.');
            end
        end
        imgui.PopID();
    end
    if (remove ~= nil) then
        table.remove(data.templates, remove);
        tpl_ui.edit = nil;
        save();
    end
    imgui.Separator();
    imgui.PushItemWidth(380);
    local enter = imgui.InputText('##tpl_new', tpl_ui.new, 256, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('%event% becomes the event name. Auto-translate phrases like {Thank you.} work too.');
    end
    imgui.SameLine();
    if (imgui.Button('Add##tpl_add') or enter) then
        if (trim(tpl_ui.new[1]) ~= '') then
            data.templates[#data.templates + 1] = trim(tpl_ui.new[1]);
            tpl_ui.new[1] = '';
            save();
        end
    end
    if (imgui.Button('Close##tpl_close')) then
        imgui.CloseCurrentPopup();
    end
    imgui.EndPopup();
end

-- Ready check. FFXI has no built-in ready check, so it is done in chat: a line asks everyone to
-- answer r (ready) or n (not ready) in party chat, and the answers are read from incoming party
-- messages (packet 0x017) and your own outgoing ones (packet 0x0B5).
local rc = { active = false, ev = nil, started = 0, answers = { } };   -- answers[lower name] = 'ready' | 'not'

rc.READY_WORDS = { 'r', 'rdy', 'ready', 'y', 'yes', 'yep', 'yup', '+', '+1', 'k', 'ok', 'go', 'ready!', 'r!' };
rc.NOT_WORDS   = { 'n', 'no', 'nr', 'not ready', 'wait', 'sec', '1 sec', '1sec', 'brb', 'nope', 'hold', 'not yet', 'w8' };

function rc.ready_answer(text)
    local t = trim(tostring(text):gsub('[%c]', '')):lower():gsub('[%.!]+$', '');
    for _, w in ipairs(rc.NOT_WORDS) do
        if (t == w or t:find('^' .. w:gsub('%p', '%%%0') .. '%f[%W]') ~= nil) then return 'not'; end
    end
    for _, w in ipairs(rc.READY_WORDS) do
        if (t == w) then return 'ready'; end
    end
    if (t:find('^ready%f[%W]') or t:find('^rdy%f[%W]')) then return 'ready'; end
    return nil;
end

function rc.ready_heard(name, text)
    if (not rc.active or name == nil or name == '') then return; end
    local a = rc.ready_answer(text);
    if (a ~= nil) then
        rc.answers[name:lower()] = a;
    end
end

-- Players asked in a ready check: event players in your party/alliance (everyone on the list
-- when none of them are in it yet).
function rc.ready_players(ev)
    local in_alliance = alliance_names();
    local list, all = { }, { };
    for _, p in ipairs(ev.players) do
        all[#all + 1] = p.name;
        if (in_alliance[p.name:lower()]) then list[#list + 1] = p.name; end
    end
    return (#list > 0) and list or all;
end

function rc.start_ready_check(ev)
    local m = chat_mode();
    rc.active, rc.ev, rc.started, rc.answers = true, ev, os.clock(), { };
    queue_chat(m.cmd, ('Ready check for %s! Type r if ready or n if not.'):fmt(ev.name));
    set_status(('Ready check sent in %s. Answers show next to names.'):fmt(m.label));
end

draw_ready_mark = function (name)
    if (not rc.active) then return; end
    local a = rc.answers[name:lower()];
    imgui.SameLine();
    if (a == 'ready') then
        imgui.TextColored(COLOR_GREEN, '[ready]');
    elseif (a == 'not') then
        imgui.TextColored(COLOR_RED, '[not ready]');
    else
        imgui.TextColored(COLOR_GREY, '[?]');
    end
end

function rc.draw_ready_panel(ev)
    if (not rc.active or rc.ev ~= ev) then return; end
    local names = rc.ready_players(ev);
    local ready, notr, none = { }, { }, { };
    for _, n in ipairs(names) do
        local a = rc.answers[n:lower()];
        if (a == 'ready') then ready[#ready + 1] = n;
        elseif (a == 'not') then notr[#notr + 1] = n;
        else none[#none + 1] = n; end
    end
    local secs = math.floor(os.clock() - rc.started);
    imgui.TextColored(COLOR_GOLD, ('Ready check %d:%02d'):fmt(math.floor(secs / 60), secs % 60));
    imgui.SameLine();
    imgui.TextColored(COLOR_GREEN, ('Ready %d'):fmt(#ready));
    imgui.SameLine();
    imgui.TextColored(COLOR_RED, ('Not ready %d'):fmt(#notr));
    imgui.SameLine();
    imgui.TextColored(COLOR_GREY, ('No answer %d'):fmt(#none));
    if (imgui.IsItemHovered() and #none > 0) then
        imgui.SetTooltip(table.concat(none, ', '));
    end
    imgui.SameLine();
    if (#none + #notr > 0 and imgui.SmallButton('Remind')) then
        local wait = { };
        for _, n in ipairs(notr) do wait[#wait + 1] = n; end
        for _, n in ipairs(none) do wait[#wait + 1] = n; end
        queue_chat(chat_mode().cmd, 'Still waiting on: ' .. table.concat(wait, ', ') .. '. Type r when ready.');
    end
    if (#none + #notr == 0 and #ready > 0) then
        imgui.TextColored(COLOR_GREEN, 'Everyone is ready!');
    end
    imgui.SameLine();
    if (imgui.SmallButton('Mark me ready')) then
        local me = self_name();
        if (me ~= nil) then rc.answers[me:lower()] = 'ready'; end
    end
    imgui.SameLine();
    if (imgui.SmallButton('End##rc_end')) then
        rc.active = false;
    end
end

local function draw_players_tab(ev, st)
    draw_add_players(ev, st);
    imgui.Separator();
    draw_alliance_controls(ev, st);
    imgui.Separator();

    -- Selection and invite controls.
    if (imgui.Button('Select All##inv')) then
        for _, p in ipairs(ev.players) do sel_box(st.sel_inv, p.name)[1] = true; end
    end
    imgui.SameLine();
    if (imgui.Button('Select None##inv')) then
        for _, p in ipairs(ev.players) do sel_box(st.sel_inv, p.name)[1] = false; end
    end
    imgui.SameLine();
    -- The Random box can only go as high as the number of players it can pick from
    -- (on the list, not in your party/alliance, not invited yet).
    local pickable = 0;
    do
        local in_alliance = alliance_names();
        for _, p in ipairs(ev.players) do
            if (not in_alliance[p.name:lower()] and not st.invited[p.name] and blacklisted(p.name) == nil) then
                pickable = pickable + 1;
            end
        end
    end
    imgui.Text(('  Random (of %d)'):fmt(pickable));
    imgui.SameLine();
    amount_box('pick_n', st.pick_n, math.min(1, pickable), math.max(0, pickable));
    imgui.SameLine();
    if (imgui.Button('Pick##random_n')) then
        -- Picks N random players who are not in your alliance and not invited yet.
        local in_alliance = alliance_names();
        local pool = { };
        for _, p in ipairs(ev.players) do
            sel_box(st.sel_inv, p.name)[1] = false;
            if (not in_alliance[p.name:lower()] and not st.invited[p.name] and blacklisted(p.name) == nil) then
                pool[#pool + 1] = p.name;
            end
        end
        for i = #pool, 2, -1 do
            local j = math.random(i);
            pool[i], pool[j] = pool[j], pool[i];
        end
        local n = math.min(st.pick_n[1], #pool);
        for i = 1, n do sel_box(st.sel_inv, pool[i])[1] = true; end
        set_status(('Randomly picked %d player(s).'):fmt(n));
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Randomly selects N players who are not in your party/alliance and have not been invited yet.');
    end

    local selected = { };
    for _, p in ipairs(ev.players) do
        if (sel_box(st.sel_inv, p.name)[1]) then
            selected[#selected + 1] = p;
        end
    end

    if (imgui.Button(('Invite Selected (%d)'):fmt(#selected))) then
        queue_invites(ev, selected);
    end
    imgui.SameLine();
    if (imgui.Button('Invite All')) then
        queue_invites(ev, ev.players);
    end
    imgui.SameLine();
    if (imgui.Button('Reset Invited')) then
        st.invited = { };
    end
    if (#invite.queue > 0) then
        imgui.SameLine();
        if (imgui.Button(('Cancel Queue (%d)'):fmt(#invite.queue))) then
            invite.queue = { };
            set_status('Invite queue cleared.');
        end
    end
    if (confirm_button(('Remove Selected (%d)'):fmt(count_selected(ev, st.sel_inv)), 'rmsel_inv')) then
        remove_players(ev, st, st.sel_inv);
    end
    imgui.SameLine();
    if (confirm_button('Remove All', 'rmall_inv')) then
        remove_players(ev, st, nil);
    end
    imgui.TextColored(COLOR_GREY, ('Your party: %d/6   Invite delay: %.1fs   Green = in your party/alliance'):fmt(own_party_count(), data.invite_delay));

    imgui.Separator();

    if (#ev.players == 0) then
        imgui.TextColored(COLOR_GREY, 'No players yet.');
        return;
    end

    local alliance = ev.parties > 1;
    local in_alliance = alliance_names();
    local cols = alliance and 6 or 5;
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp);
    if (imgui.BeginTable('##players', cols, flags, { 0, -1 })) then
        imgui.TableSetupScrollFreeze(0, 1);
        imgui.TableSetupColumn('##sel', ImGuiTableColumnFlags_WidthFixed, 24);
        imgui.TableSetupColumn('Player', ImGuiTableColumnFlags_WidthStretch);
        if (alliance) then
            imgui.TableSetupColumn('Party', ImGuiTableColumnFlags_WidthFixed, 40);
        end
        imgui.TableSetupColumn('Lead', ImGuiTableColumnFlags_WidthFixed, 34);
        imgui.TableSetupColumn('Points', ImGuiTableColumnFlags_WidthFixed, 50);
        imgui.TableSetupColumn('Actions', ImGuiTableColumnFlags_WidthFixed, 320);
        imgui.TableHeadersRow();

        local remove_idx = nil;
        for i, p in ipairs(ev.players) do
            imgui.PushID('pl' .. i);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            imgui.Checkbox('##sel', sel_box(st.sel_inv, p.name));
            imgui.TableNextColumn();
            local bl = blacklisted(p.name);
            if (bl ~= nil) then
                imgui.TextColored(COLOR_RED, p.name .. ' (blacklisted)');
                if (imgui.IsItemHovered() and (bl.reason or '') ~= '') then
                    imgui.SetTooltip(bl.reason);
                end
            elseif (in_alliance[p.name:lower()]) then
                imgui.TextColored(COLOR_GREEN, p.name);
            elseif (st.invited[p.name]) then
                imgui.TextColored(COLOR_GOLD, p.name .. ' (invited)');
            else
                imgui.Text(p.name);
            end
            draw_ready_mark(p.name);
            if (alliance) then
                imgui.TableNextColumn();
                -- Click to cycle the party number.
                if (imgui.SmallButton(('P%d##party'):fmt(p.party))) then
                    p.party = (p.party % ev.parties) + 1;
                    p.leader = false;
                    save();
                end
            end
            imgui.TableNextColumn();
            local lead = { p.leader };
            if (imgui.Checkbox('##lead', lead)) then
                -- Only one leader per party.
                for _, o in ipairs(ev.players) do
                    if (o.party == p.party) then o.leader = false; end
                end
                p.leader = lead[1];
                save();
            end
            if (imgui.IsItemHovered()) then
                imgui.SetTooltip('Party leader. Their party members get invited by them (Tell Leaders sends them the list).');
            end
            imgui.TableNextColumn();
            imgui.Text(tostring(p.points));
            imgui.TableNextColumn();
            -- Buttons, in order: Msg  Invite  Leave  Make  Lead  Remove
            local in_group = in_alliance[p.name:lower()] == true;
            local is_me    = self_name() == p.name;
            if (not is_me) then
                if (imgui.Button('Msg')) then
                    open_tell(p.name);
                end
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip(('Send %s a /tell.'):fmt(p.name));
                end
                imgui.SameLine();
            end
            local cmd, why = invite_info(ev, p);
            if (in_group or bl ~= nil or is_me) then
                -- Already in your party/alliance, blacklisted or you: no invite.
            elseif (cmd ~= nil and cmd:find('^/pcmd')) then
                if (imgui.Button('Invite')) then
                    queue_player_command(ev, p, cmd, true);
                end
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip('Invite to your party (/pcmd add).');
                end
                imgui.SameLine();
            elseif (why == 'by lead' or why == 'no lead') then
                imgui.TextColored(COLOR_GREY, why);
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip(why == 'by lead' and ('%s (party %d leader) invites this player.'):fmt(party_leader(ev, p.party) or '?', p.party)
                        or ('Party %d has no leader. Tick Lead for one of its players.'):fmt(p.party));
                end
                imgui.SameLine();
            end
            if (in_group and not is_me) then
                if (imgui.Button('Leave')) then
                    if (own_party_names()[p.name:lower()]) then
                        queue_player_command(ev, p, ('/pcmd kick %s'):fmt(p.name), false);
                        set_status(('Removing %s from your party.'):fmt(p.name));
                    elseif (p.leader) then
                        queue_player_command(ev, p, ('/acmd kick %s'):fmt(p.name), false);
                        set_status(('Removing %s\'s party from the alliance.'):fmt(p.name));
                    else
                        set_status(('%s is in another alliance party. Only their party leader can remove them.'):fmt(p.name));
                    end
                end
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip('Remove from your party (/pcmd kick). For a party 2/3 leader, removes their party from the alliance (/acmd kick).');
                end
                imgui.SameLine();
            end
            if (alliance and p.leader and bl == nil and not is_me and cmd ~= nil and cmd:find('^/acmd')) then
                if (imgui.Button('Make')) then
                    queue_player_command(ev, p, ('/acmd add %s'):fmt(p.name), true);
                    set_status(('Inviting %s\'s party to form an alliance.'):fmt(p.name));
                end
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip('Form an alliance with this leader\'s party (/acmd add). They must already lead a party.');
                end
                imgui.SameLine();
            end
            if (in_group and not is_me) then
                local in_own = own_party_names()[p.name:lower()] == true;
                if (in_own or p.leader) then
                    if (imgui.Button('Lead')) then
                        if (in_own) then
                            queue_player_command(ev, p, ('/pcmd leader %s'):fmt(p.name), false);
                            set_status(('Making %s the party leader.'):fmt(p.name));
                        else
                            queue_player_command(ev, p, ('/acmd leader %s'):fmt(p.name), false);
                            set_status(('Making %s the alliance leader.'):fmt(p.name));
                        end
                    end
                    if (imgui.IsItemHovered()) then
                        imgui.SetTooltip(in_own and 'Pass party leader to this player (/pcmd leader). You must be the party leader.'
                            or 'Pass alliance leader to this party leader (/acmd leader). You must be the alliance leader.');
                    end
                    imgui.SameLine();
                end
            end
            if (confirm_button('Remove', 'rmpl' .. i)) then
                remove_idx = i;
            end
            if (imgui.IsItemHovered()) then
                imgui.SetTooltip('Remove from this event list.');
            end
            imgui.PopID();
        end
        imgui.EndTable();

        if (remove_idx ~= nil) then
            local p = table.remove(ev.players, remove_idx);
            keep_removed(ev, p);
            st.sel_inv[p.name] = nil;
            st.sel_pts[p.name] = nil;
            save();
            set_status(('Removed %s.'):fmt(p.name));
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Event view: Points tab
----------------------------------------------------------------------------------------------------
local function change_points(ev, st, only_selected, sign)
    local amount = st.amount[1] * sign;
    local c = 0;
    for _, p in ipairs(ev.players) do
        if (not only_selected or sel_box(st.sel_pts, p.name)[1]) then
            p.points = math.max(0, (tonumber(p.points) or 0) + amount);
            c = c + 1;
        end
    end
    if (c == 0) then
        set_status('No players selected.');
        return;
    end
    save();
    set_status(('%s %d point(s) %s %d player(s).'):fmt(sign > 0 and 'Gave' or 'Took', st.amount[1], sign > 0 and 'to' or 'from', c));
end

local function draw_points_tab(ev, st)
    imgui.Text('Amount:');
    imgui.SameLine();
    amount_box('amount', st.amount, 1, MAX_AMOUNT);

    local nsel = 0;
    for _, p in ipairs(ev.players) do
        if (sel_box(st.sel_pts, p.name)[1]) then nsel = nsel + 1; end
    end

    if (imgui.Button(('Give to Selected (%d)'):fmt(nsel))) then
        change_points(ev, st, true, 1);
    end
    imgui.SameLine();
    if (imgui.Button('Give to All')) then
        change_points(ev, st, false, 1);
    end
    imgui.SameLine();
    if (imgui.Button(('Take from Selected (%d)'):fmt(nsel))) then
        change_points(ev, st, true, -1);
    end

    if (imgui.Button('Select All##pts')) then
        for _, p in ipairs(ev.players) do sel_box(st.sel_pts, p.name)[1] = true; end
    end
    imgui.SameLine();
    if (imgui.Button('Select None##pts')) then
        for _, p in ipairs(ev.players) do sel_box(st.sel_pts, p.name)[1] = false; end
    end
    imgui.SameLine();
    if (imgui.Button('Select Party/Alliance##pts')) then
        -- Selects exactly the event players who are in your party or alliance right now.
        local in_alliance = alliance_names();
        local c = 0;
        for _, p in ipairs(ev.players) do
            local on = in_alliance[p.name:lower()] == true;
            sel_box(st.sel_pts, p.name)[1] = on;
            if (on) then c = c + 1; end
        end
        set_status(c > 0 and ('Selected %d player(s) in your party/alliance.'):fmt(c)
            or 'None of this event\'s players are in your party/alliance.');
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Selects the players on this list who are in your party or alliance right now\n(everyone else is unselected).');
    end
    imgui.SameLine();
    imgui.Checkbox('Sort by points', st.sort_pts);
    imgui.SameLine();
    if (confirm_button('Reset All Points', 'resetpts')) then
        for _, p in ipairs(ev.players) do p.points = 0; end
        save();
        set_status('All points reset to 0.');
    end

    if (imgui.Button(('Share Selected (%d)'):fmt(nsel))) then
        if (nsel == 0) then
            set_status('Select the players to share first.');
        else
            share.req = true;
        end
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Post the selected players and their points in Say, Tell, Party, Linkshell, Linkshell2, Yell or Shout.');
    end
    imgui.SameLine();
    if (confirm_button(('Remove Selected (%d)'):fmt(nsel), 'rmsel_pts')) then
        remove_players(ev, st, st.sel_pts);
    end
    imgui.SameLine();
    if (confirm_button('Remove All', 'rmall_pts')) then
        remove_players(ev, st, nil);
    end
    draw_share_popup(ev, st);

    imgui.Separator();

    -- Room at the bottom for the removed players list.
    local removed_h = 0;
    if (#ev.removed > 0) then
        removed_h = imgui.GetFrameHeightWithSpacing() * (math.min(#ev.removed, 5) + 3);
    end

    if (#ev.players == 0) then
        imgui.TextColored(COLOR_GREY, 'No players yet. Add them on the Players tab.');
    end

    -- Build the display order without changing the saved order.
    local order = { };
    for i = 1, #ev.players do order[i] = ev.players[i]; end
    if (st.sort_pts[1]) then
        table.sort(order, function (a, b)
            if (a.points == b.points) then return a.name < b.name; end
            return a.points > b.points;
        end);
    end

    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp);
    if (#ev.players > 0 and imgui.BeginTable('##points', 3, flags, { 0, -1 - removed_h })) then
        imgui.TableSetupScrollFreeze(0, 1);
        imgui.TableSetupColumn('##sel', ImGuiTableColumnFlags_WidthFixed, 24);
        imgui.TableSetupColumn('Player', ImGuiTableColumnFlags_WidthStretch);
        imgui.TableSetupColumn('Points', ImGuiTableColumnFlags_WidthFixed, 130);
        imgui.TableHeadersRow();

        local in_alliance = alliance_names();
        local me = self_name();
        for _, p in ipairs(order) do
            imgui.PushID('pt_' .. p.name);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            imgui.Checkbox('##sel', sel_box(st.sel_pts, p.name));
            imgui.TableNextColumn();
            if (p.name ~= me) then
                if (imgui.SmallButton('Msg')) then open_tell(p.name); end
                if (imgui.IsItemHovered()) then imgui.SetTooltip(('Send %s a /tell.'):fmt(p.name)); end
                imgui.SameLine();
            end
            if (in_alliance[p.name:lower()]) then
                imgui.TextColored(COLOR_GREEN, p.name);
            else
                imgui.Text(p.name);
            end
            imgui.TableNextColumn();
            -- Per player points, editable with -/+ or by typing.
            local box = { tonumber(p.points) or 0 };
            amount_box('pts', box, 0, MAX_AMOUNT);
            if (box[1] ~= p.points) then
                p.points = box[1];
                save();
            end
            imgui.PopID();
        end
        imgui.EndTable();
    end

    -- Players removed from the event keep their points here.
    if (#ev.removed > 0) then
        imgui.Separator();
        imgui.TextColored(COLOR_GOLD, ('Removed players (points kept): %d'):fmt(#ev.removed));
        local rflags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp);
        if (imgui.BeginTable('##removed_pts', 3, rflags, { 0, -1 })) then
            imgui.TableSetupColumn('Player', ImGuiTableColumnFlags_WidthStretch);
            imgui.TableSetupColumn('Points', ImGuiTableColumnFlags_WidthFixed, 60);
            imgui.TableSetupColumn('##act', ImGuiTableColumnFlags_WidthFixed, 140);
            local forget = nil;
            for i, r in ipairs(ev.removed) do
                imgui.PushID('rm_' .. i);
                imgui.TableNextRow();
                imgui.TableNextColumn();
                imgui.TextColored(COLOR_GREY, r.name);
                imgui.TableNextColumn();
                imgui.TextColored(COLOR_GREY, tostring(r.points));
                imgui.TableNextColumn();
                if (imgui.SmallButton('Add Back')) then
                    add_player(ev, r.name);   -- restores the kept points
                    imgui.PopID();
                    break;
                end
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip('Put this player back in the event with their points.');
                end
                imgui.SameLine();
                if (confirm_button('Forget', 'forget' .. i)) then
                    forget = i;
                end
                imgui.PopID();
            end
            imgui.EndTable();
            if (forget ~= nil) then
                local r = table.remove(ev.removed, forget);
                save();
                set_status(('Forgot %s and their %d point(s).'):fmt(r.name, r.points));
            end
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Dbox Tracker (delivery box pickups, same packet logic as the dboxtracker addon)
--
-- Packet 0x004B GP_SERV_COMMAND_PBX_RESULT (delivery box results from the server)
--  0x04 u8  Command     (0x01 Work, 0x06 Recv, 0x07 Confirm, 0x08 Accept, 0x09 Reject,
--                        0x0A Get, 0x0B Clear, 0x0F Close)
--  0x05 i8  BoxNo       (1 = incoming/delivery box, 2 = outgoing/send box)
--  0x06 i8  PostWorkNo  (slot 0..7)
--  0x0C i8  Result      (1 = success)
--  0x14 c16 From        (sender name; filled when the box lists its items, blank on Get)
--  0x30 u16 ItemNo
--  0x38 u32 Stack       (quantity)
-- Only reads packets the server already sends. Items are recorded only when the sender is a
-- player in one of your events; each event's tab shows only the items that event tracks
-- (or everything if it tracks none) from that event's players.
----------------------------------------------------------------------------------------------------
local dbox_slots = { };   -- [slot] = { id, count, sender }
-- Defined with the Discord uploads further down.
local upload_dbox;

local dbox_ui = {
    track    = { '' },
    man_from = { '' },
    man_item = { '' },
    man_cnt  = { 1 },
    share    = nil,        -- { sender, name, count }
    req      = false,
};

local function item_name(id)
    if (id == 0xFFFF) then return 'Gil'; end
    local ok, res = pcall(function ()
        return AshitaCore:GetResourceManager():GetItemById(id);
    end);
    if (ok and res ~= nil and res.Name ~= nil and res.Name[1] ~= nil and res.Name[1] ~= '') then
        return res.Name[1];
    end
    return ('Item #%d'):fmt(id);
end

-- The game's spelling of an item name, or nil when no item has that name.
local function canonical_item(name)
    local ok, res = pcall(function ()
        local rm = AshitaCore:GetResourceManager();
        return rm:GetItemByName(name, 0) or rm:GetItemByName(name, 2);
    end);
    if (ok and res ~= nil and res.Name ~= nil and res.Name[1] ~= nil and res.Name[1] ~= '') then
        return res.Name[1];
    end
    return nil;
end

local function cstr(d, offset, len)
    local str = d:sub(offset + 1, offset + len);
    local z = str:find('\0', 1, true);
    if (z ~= nil) then str = str:sub(1, z - 1); end
    return str;
end

-- Adds delta (can be negative) to a sender's count of an item. Entries that reach 0 are removed.
local function dbox_adjust(sender, name, delta)
    sender = normalize_name(sender) or trim(sender);
    if (sender == '') then sender = 'Unknown'; end
    local key = trim(name):lower();
    if (key == '' or delta == 0) then return; end
    data.dbox = data.dbox or { senders = { } };
    local senders = data.dbox.senders;
    if (senders[sender] == nil) then
        if (delta < 0) then return; end
        senders[sender] = { };
    end
    local it = senders[sender][key];
    if (it == nil) then
        if (delta < 0) then return; end
        it = { name = trim(name), count = 0 };
        senders[sender][key] = it;
    end
    it.count = it.count + delta;
    if (it.count <= 0) then senders[sender][key] = nil; end
    if (next(senders[sender]) == nil) then senders[sender] = nil; end
end

-- True when name is on the player list of any event (dbox only tracks event players).
local function in_any_event(name)
    local lname = (normalize_name(name) or trim(name or '')):lower();
    if (lname == '') then return false; end
    for _, ev in ipairs(data.events or { }) do
        for _, p in ipairs(ev.players or { }) do
            if (p.name:lower() == lname) then return true; end
        end
    end
    return false;
end

local function dbox_record(sender, id, count)
    if (count == nil or count < 1) then count = 1; end
    local name = item_name(id);
    if (not in_any_event(sender)) then
        msg(('Delivery box: %s x%d from %s not tracked (not in an event).'):fmt(name, count, sender ~= '' and sender or 'Unknown'));
        return;
    end
    dbox_adjust(sender, name, count);
    save();
    msg(('Delivery box: %s x%d from %s.'):fmt(name, count, sender ~= '' and sender or 'Unknown'));
end

local function dbox_packet(e)
    local d = e.data_modified or e.data;
    if (d == nil or #d < 0x14) then return; end
    local cmd    = struct.unpack('B', d, 0x04 + 1);
    local box    = struct.unpack('b', d, 0x05 + 1);
    local slot   = struct.unpack('b', d, 0x06 + 1);
    local result = struct.unpack('b', d, 0x0C + 1);

    if (cmd == 0x0F) then
        dbox_slots = { };
        return;
    end
    -- Only the incoming (delivery) box matters; taking back your own unsent items is ignored.
    if (box ~= 1 or result ~= 1 or slot < 0 or slot > 7) then return; end

    local full   = #d >= 0x3C;
    local sender = full and cstr(d, 0x14, 16) or '';
    local id     = full and struct.unpack('H', d, 0x30 + 1) or 0;
    local count  = full and struct.unpack('I', d, 0x38 + 1) or 0;

    if (cmd == 0x0A) then
        -- Item taken from the box. The server leaves the sender blank here, so use the cache.
        local cached = dbox_slots[slot];
        if (id == 0 and cached ~= nil) then id = cached.id; end
        if (count == 0 and cached ~= nil) then count = cached.count; end
        if (sender == '' and cached ~= nil and cached.id == id) then sender = cached.sender; end
        dbox_slots[slot] = nil;
        if (id ~= 0) then dbox_record(sender, id, count); end
        return;
    end
    if (cmd == 0x09 or cmd == 0x0B) then
        -- Returned to sender or discarded: not collected.
        dbox_slots[slot] = nil;
        return;
    end
    -- Any other successful incoming-box packet describes what sits in a slot.
    if (full) then
        if (id ~= 0 and sender ~= '') then
            dbox_slots[slot] = { id = id, count = count, sender = sender };
        elseif (cmd == 0x01 and id == 0) then
            dbox_slots[slot] = nil;
        end
    end
end

-- Senders with the items this event tracks: event players, and players removed from the
-- event (their old counts are kept). Everyone else is left out.
local function dbox_lists(ev)
    local members, former = { }, { };
    for _, p in ipairs(ev.players) do members[p.name:lower()] = true; end
    for _, p in ipairs(ev.removed or { }) do former[p.name:lower()] = true; end
    local track_all = next(ev.tracked) == nil;
    local inside, outside = { }, { };
    for sender, items in pairs((data.dbox or { }).senders or { }) do
        local list, total = { }, 0;
        for key, it in pairs(items) do
            if (track_all or ev.tracked[key] ~= nil) then
                list[#list + 1] = { key = key, name = ev.tracked[key] or it.name, count = it.count };
                total = total + it.count;
            end
        end
        if (#list > 0) then
            table.sort(list, function (a, b)
                if (a.count ~= b.count) then return a.count > b.count; end
                return a.name < b.name;
            end);
            local entry = { name = sender, items = list, total = total };
            if (members[sender:lower()]) then
                inside[#inside + 1] = entry;
            elseif (former[sender:lower()]) then
                outside[#outside + 1] = entry;
            end
        end
    end
    local function by_total(a, b)
        if (a.total ~= b.total) then return a.total > b.total; end
        return a.name < b.name;
    end
    table.sort(inside, by_total);
    table.sort(outside, by_total);
    return inside, outside;
end

local function draw_dbox_sender(s, grey)
    local label = ('%s  (%d)##dbx_%s'):fmt(s.name, s.total, s.name);
    if (not imgui.CollapsingHeader(label, ImGuiTreeNodeFlags_DefaultOpen)) then
        return;
    end
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_SizingStretchProp);
    if (imgui.BeginTable('##dbxt_' .. s.name, 3, flags)) then
        imgui.TableSetupColumn('Item', ImGuiTableColumnFlags_WidthStretch);
        imgui.TableSetupColumn('Count', ImGuiTableColumnFlags_WidthFixed, 50);
        imgui.TableSetupColumn('Edit', ImGuiTableColumnFlags_WidthFixed, 110);
        for _, it in ipairs(s.items) do
            local id = ('##%s_%s'):fmt(s.name, it.key);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            if (grey) then imgui.TextColored(COLOR_GREY, it.name); else imgui.Text(it.name); end
            imgui.TableNextColumn();
            if (grey) then imgui.TextColored(COLOR_GREY, tostring(it.count)); else imgui.Text(tostring(it.count)); end
            imgui.TableNextColumn();
            if (imgui.SmallButton('-' .. id)) then dbox_adjust(s.name, it.key, -1); save(); end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Subtract 1'); end
            imgui.SameLine();
            if (imgui.SmallButton('+' .. id)) then dbox_adjust(s.name, it.name, 1); save(); end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Add 1'); end
            imgui.SameLine();
            if (imgui.SmallButton('>>' .. id)) then
                dbox_ui.share = { sender = s.name, name = it.name, count = it.count };
                dbox_ui.req = true;
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Share in chat'); end
            imgui.SameLine();
            if (imgui.SmallButton('x' .. id)) then
                dbox_adjust(s.name, it.key, -it.count);
                save();
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Delete this row'); end
        end
        imgui.EndTable();
    end
end

local function draw_dbox_share_popup()
    if (dbox_ui.req) then
        imgui.OpenPopup('Share##et_dbox_share');
        dbox_ui.req = false;
    end
    if (not imgui.BeginPopup('Share##et_dbox_share')) then
        return;
    end
    ui.popup_seen = true;
    local sh = dbox_ui.share;
    if (sh ~= nil) then
        local line = chat_safe(('Delivery box: %s x%d from %s'):fmt(sh.name, sh.count, sh.sender));
        line = fit_chat(line);
        imgui.Text(line);
        imgui.Separator();
        if (draw_share_channels()) then
            if (send_lines({ line })) then imgui.CloseCurrentPopup(); end
        end
    end
    imgui.EndPopup();
end

local function draw_dbox_tab(ev)
    -- Items this event counts.
    imgui.Text('Track item:');
    imgui.SameLine();
    imgui.PushItemWidth(180);
    local enter = imgui.InputText('##dbx_track', dbox_ui.track, 64, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if ((imgui.Button('Track') or enter) and trim(dbox_ui.track[1]) ~= '') then
        local raw = trim(dbox_ui.track[1]);
        local real = canonical_item(raw);
        ev.tracked[raw:lower()] = real or raw;
        dbox_ui.track[1] = '';
        save();
        set_status(real and ('Now tracking %s.'):fmt(real) or ('Now tracking %s (no item with that exact name was found, check the spelling).'):fmt(raw));
    end
    local tracked = { };
    for key, name in pairs(ev.tracked) do tracked[#tracked + 1] = { key = key, name = name }; end
    table.sort(tracked, function (a, b) return a.name < b.name; end);
    if (#tracked == 0) then
        imgui.TextColored(COLOR_GREY, 'Tracking every item. Add items above to only count those for this event.');
    else
        imgui.TextColored(COLOR_GREY, 'Tracking:');
        for _, t in ipairs(tracked) do
            imgui.SameLine();
            if (imgui.SmallButton(('%s  x##untrack_%s'):fmt(t.name, t.key))) then
                ev.tracked[t.key] = nil;
                save();
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Stop tracking this item for this event (counts are kept).'); end
        end
    end

    -- Manual entry.
    if (imgui.CollapsingHeader('Manual entry##dbx_manual')) then
        imgui.PushItemWidth(140);
        imgui.InputText('Player##dbx_from', dbox_ui.man_from, 16);
        imgui.SameLine();
        imgui.InputText('Item##dbx_item', dbox_ui.man_item, 64);
        imgui.PopItemWidth();
        imgui.SameLine();
        amount_box('dbx_cnt', dbox_ui.man_cnt, 1, MAX_AMOUNT);
        local from = normalize_name(dbox_ui.man_from[1]);
        local item = trim(dbox_ui.man_item[1]);
        if (imgui.Button('Add##dbx_add')) then
            if (from == nil or item == '') then
                set_status('Enter a player name (letters only) and an item.');
            elseif (find_player(ev, from) == nil) then
                set_status(('%s is not in this event, add them on the Players tab first.'):fmt(from));
            else
                dbox_adjust(from, canonical_item(item) or item, dbox_ui.man_cnt[1]);
                save();
                set_status(('Added %s x%d from %s.'):fmt(item, dbox_ui.man_cnt[1], from));
            end
        end
        imgui.SameLine();
        if (imgui.Button('Subtract##dbx_sub')) then
            if (from ~= nil and item ~= '') then
                dbox_adjust(from, item, -dbox_ui.man_cnt[1]);
                save();
            end
        end
    end
    imgui.Separator();

    local inside, outside = dbox_lists(ev);
    local total = 0;
    for _, s in ipairs(inside) do total = total + s.total; end
    imgui.TextColored(COLOR_GOLD, ('Event players: %d item(s) from %d player(s)'):fmt(total, #inside));
    imgui.SameLine();
    if (imgui.SmallButton('Post to Discord##dbx_post')) then
        upload_dbox(ev);
    end
    if (imgui.BeginChild('##dbx_scroll', { 0, -1 })) then
        if (#inside == 0) then
            imgui.TextColored(COLOR_GREY, 'Nothing received from players in this event yet.');
        end
        for _, s in ipairs(inside) do draw_dbox_sender(s, false); end

        -- Players removed from this event keep what they already sent, in a greyed section.
        if (#outside > 0) then
            imgui.Separator();
            imgui.TextColored(COLOR_GREY, ('No longer in this event: %d player(s)'):fmt(#outside));
            for _, s in ipairs(outside) do draw_dbox_sender(s, true); end
        end
    end
    imgui.EndChild();
    draw_dbox_share_popup();
end

----------------------------------------------------------------------------------------------------
-- Blacklist tab (one list shared by all events)
--   Blacklisted players cannot be added to an event, are skipped by Invite All/Selected and the
--   random pick, start unchecked in a capture, and show in red if they are already on a list.
----------------------------------------------------------------------------------------------------
local bl_ui = {
    name   = { '' },
    reason = { '' },
    filter = { '' },
};

local function blacklist_add(raw, reason)
    local name = normalize_name(raw);
    if (name == nil) then
        set_status(('"%s" is not a valid name (3-15 letters).'):fmt(trim(raw)));
        return false;
    end
    data.blacklist = data.blacklist or { };
    local key = name:lower();
    if (data.blacklist[key] ~= nil) then
        data.blacklist[key].reason = trim(reason);
        set_status(('Updated the reason for %s.'):fmt(name));
    else
        data.blacklist[key] = { name = name, reason = trim(reason), added = os.date('%Y-%m-%d') };
        set_status(('Blacklisted %s.'):fmt(name));
    end
    save();
    return true;
end

local function draw_blacklist_tab(ev, st)
    imgui.Text('Name:');
    imgui.SameLine();
    imgui.PushItemWidth(130);
    imgui.InputText('##bl_name', bl_ui.name, MAX_NAME_LEN + 1);
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.Text('Reason:');
    imgui.SameLine();
    imgui.PushItemWidth(200);
    local enter = imgui.InputText('##bl_reason', bl_ui.reason, 100, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Blacklist') or enter) then
        if (blacklist_add(bl_ui.name[1], bl_ui.reason[1])) then
            bl_ui.name[1] = '';
            bl_ui.reason[1] = '';
        end
    end
    imgui.SameLine();
    if (imgui.Button('Add Target##bl')) then
        local n = target_player_name();
        if (n == nil) then
            set_status('Target a player first.');
        else
            blacklist_add(n, bl_ui.reason[1]);
        end
    end

    -- Blacklist the players checked on the Players tab.
    local nsel = count_selected(ev, st.sel_inv);
    if (imgui.Button(('Blacklist Selected Players (%d)'):fmt(nsel))) then
        local c = 0;
        for _, p in ipairs(ev.players) do
            if (sel_box(st.sel_inv, p.name)[1] and blacklisted(p.name) == nil) then
                data.blacklist[p.name:lower()] = { name = p.name, reason = trim(bl_ui.reason[1]), added = os.date('%Y-%m-%d') };
                c = c + 1;
            end
        end
        save();
        set_status(('Blacklisted %d player(s). They stay on the event list in red until you remove them.'):fmt(c));
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Uses the checkboxes on the Players tab and the reason typed above.');
    end
    imgui.Separator();

    local list = { };
    local f = trim(bl_ui.filter[1]):lower();
    for _, b in pairs(data.blacklist or { }) do
        if (f == '' or b.name:lower():find(f, 1, true) or (b.reason or ''):lower():find(f, 1, true)) then
            list[#list + 1] = b;
        end
    end
    table.sort(list, function (a, b) return a.name < b.name; end);

    local total = 0;
    for _ in pairs(data.blacklist or { }) do total = total + 1; end
    imgui.TextColored(COLOR_GOLD, ('Blacklisted players: %d'):fmt(total));
    imgui.SameLine();
    imgui.PushItemWidth(160);
    imgui.InputText('Filter##bl_filter', bl_ui.filter, 32);
    imgui.PopItemWidth();

    if (#list == 0) then
        imgui.TextColored(COLOR_GREY, total == 0 and 'Nobody is blacklisted.' or 'No matches.');
        return;
    end

    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp);
    if (imgui.BeginTable('##blacklist', 4, flags, { 0, -1 })) then
        imgui.TableSetupScrollFreeze(0, 1);
        imgui.TableSetupColumn('Player', ImGuiTableColumnFlags_WidthFixed, 120);
        imgui.TableSetupColumn('Reason', ImGuiTableColumnFlags_WidthStretch);
        imgui.TableSetupColumn('Added', ImGuiTableColumnFlags_WidthFixed, 80);
        imgui.TableSetupColumn('##act', ImGuiTableColumnFlags_WidthFixed, 110);
        imgui.TableHeadersRow();
        local unlist = nil;
        for i, b in ipairs(list) do
            imgui.PushID('bl_' .. b.name);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            imgui.TextColored(COLOR_RED, b.name);
            imgui.TableNextColumn();
            local r = { b.reason or '' };
            imgui.PushItemWidth(-1);
            if (imgui.InputText('##reason', r, 100)) then
                b.reason = r[1];
                save();
            end
            imgui.PopItemWidth();
            imgui.TableNextColumn();
            imgui.TextColored(COLOR_GREY, b.added or '');
            imgui.TableNextColumn();
            if (confirm_button('Un-blacklist', 'unbl_' .. b.name)) then
                unlist = b;
            end
            imgui.PopID();
        end
        imgui.EndTable();
        if (unlist ~= nil) then
            data.blacklist[unlist.name:lower()] = nil;
            save();
            set_status(('%s is no longer blacklisted.'):fmt(unlist.name));
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Discord uploads (points list and dbox list) and the per event Discord settings popup
----------------------------------------------------------------------------------------------------
-- Discord embeds: one embed per message, gold for points and blue for dbox.
local E_GOLD1  = '\240\159\165\135';   -- 1st place medal
local E_GOLD2  = '\240\159\165\136';   -- 2nd place medal
local E_GOLD3  = '\240\159\165\137';   -- 3rd place medal
local E_TROPHY = '\240\159\143\134';
local E_BOX    = '\240\159\147\166';
local E_STAR   = '\226\152\133';
local E_TIMES  = '\195\151';
local E_DOT    = '\194\183';
local EMBED_GOLD = 0xF1C40F;
local EMBED_BLUE = 0x3498DB;
local MEDALS = { E_GOLD1, E_GOLD2, E_GOLD3 };

-- Discord's markdown characters in player and item names are shown as typed.
local function md_safe(s)
    return (tostring(s):gsub('([\\%*_~`|>])', '\\%1'));
end

local function iso_time()
    return os.date('!%Y-%m-%dT%H:%M:%SZ');
end

-- One embed as JSON. fields = { { name, value, inline } }.
local function embed_json(e)
    local parts = {
        '"title":' .. json_string(e.title:sub(1, 250)),
        ('"color":%d'):fmt(e.color),
        '"timestamp":' .. json_string(iso_time()),
        '"footer":{"text":' .. json_string(e.footer) .. '}',
    };
    if (e.description ~= nil and e.description ~= '') then
        parts[#parts + 1] = '"description":' .. json_string(e.description);
    end
    if (e.fields ~= nil and #e.fields > 0) then
        local f = { };
        for _, x in ipairs(e.fields) do
            f[#f + 1] = ('{"name":%s,"value":%s,"inline":%s}'):fmt(json_string(x.name:sub(1, 250)),
                json_string(x.value:sub(1, 1000)), x.inline and 'true' or 'false');
        end
        parts[#parts + 1] = '"fields":[' .. table.concat(f, ',') .. ']';
    end
    return '{' .. table.concat(parts, ',') .. '}';
end

-- Footer text, also used to tell the addon's messages apart when searching a post:
-- 'Event · Points' on the first message, 'Event · Points · part 2/3' on the rest.
local function embed_footer(ev, what, i, n)
    local f = ('%s %s %s'):fmt(ev.name, E_DOT, what);
    if (i > 1) then f = ('%s %s part %d/%d'):fmt(f, E_DOT, i, n); end
    return f;
end

local function build_points_messages(ev)
    local order = { };
    for i = 1, #ev.players do order[i] = ev.players[i]; end
    table.sort(order, function (a, b)
        if (a.points == b.points) then return a.name < b.name; end
        return a.points > b.points;
    end);
    local total = 0;
    for _, p in ipairs(order) do total = total + p.points; end

    -- Ranked lines, split into descriptions under Discord's 4096 character limit.
    local chunks, cur = { }, '';
    for i, p in ipairs(order) do
        -- Party numbers are left out of the Discord post (user's choice).
        local rank = MEDALS[i] or ('`%2d.`'):fmt(i);
        local line = ('%s **%s** %s %d pt%s'):fmt(rank, md_safe(p.name), E_DOT, p.points, p.points == 1 and '' or 's');
        if (#cur + #line + 1 > 3800) then
            chunks[#chunks + 1] = cur;
            cur = '';
        end
        cur = cur .. (cur == '' and '' or '\n') .. line;
    end
    if (cur == '') then cur = '*No players yet.*'; end
    chunks[#chunks + 1] = cur;

    local messages = { };
    for i, text in ipairs(chunks) do
        local e = {
            title       = ('%s %s %s Points'):fmt(E_TROPHY, ev.name, E_DOT),
            color       = EMBED_GOLD,
            description = text,
            footer      = embed_footer(ev, 'Points', i, #chunks),
        };
        if (i == 1) then
            e.fields = {
                { name = 'Players', value = tostring(#order), inline = true },
                { name = 'Total points', value = tostring(total), inline = true },
            };
        end
        messages[i] = embed_json(e);
    end
    return messages;
end

local function build_dbox_messages(ev)
    -- Only players in the event are posted; other senders stay in the addon.
    local inside = dbox_lists(ev);
    local total = 0;
    for _, s in ipairs(inside) do total = total + s.total; end

    -- One field per sender (3 per row), at most 24 fields in an embed.
    local fields = { };
    local function add(s)
        local lines = { };
        for _, it in ipairs(s.items) do
            lines[#lines + 1] = ('%s %s %d'):fmt(md_safe(it.name), E_TIMES, it.count);
        end
        fields[#fields + 1] = { name = ('%s (%d)'):fmt(s.name, s.total), value = table.concat(lines, '\n'), inline = true };
    end
    for _, s in ipairs(inside) do add(s); end

    local summary = ('**%d** item%s from **%d** player%s'):fmt(total, total == 1 and '' or 's', #inside, #inside == 1 and '' or 's');
    if (#fields == 0) then summary = '*Nothing received yet.*'; end

    local groups = { };
    for i = 1, math.max(1, math.ceil(#fields / 24)) do
        local g = { };
        for j = (i - 1) * 24 + 1, math.min(#fields, i * 24) do g[#g + 1] = fields[j]; end
        groups[i] = g;
    end
    local messages = { };
    for i, g in ipairs(groups) do
        messages[i] = embed_json({
            title       = ('%s %s %s Delivery Box'):fmt(E_BOX, ev.name, E_DOT),
            color       = EMBED_BLUE,
            description = (i == 1) and summary or nil,
            fields      = g,
            footer      = embed_footer(ev, 'Delivery box', i, #groups),
        });
    end
    return messages;
end

local function upload_event(ev)
    return discord_send(ev, 'points', build_points_messages(ev));
end

upload_dbox = function (ev)
    return discord_send(ev, 'dbox', build_dbox_messages(ev));
end

-- Points, then dbox, with both results in the status line.
local function upload_both(ev)
    if (not upload_event(ev)) then return false; end
    local first = ui.status;
    local ok = upload_dbox(ev);
    set_status(first .. ' ' .. ui.status);
    return ok;
end

local dc_ui = {
    req   = false,
    title = { '' },
};

-- The Discord popup in an event: one post title field and the post buttons.
local function draw_discord_popup(ev)
    local d = event_discord(ev);
    if (dc_ui.req) then
        dc_ui.title[1] = d.title ~= '' and d.title or ev.name;
        imgui.OpenPopup('Discord##et_discord_event');
        dc_ui.req = false;
    end
    if (not imgui.BeginPopup('Discord##et_discord_event')) then
        return;
    end
    ui.popup_seen = true;
    local cfg = discord_cfg();
    imgui.Text('Post title:');
    imgui.SameLine();
    imgui.PushItemWidth(300);
    if (imgui.InputText('##dc_title', dc_ui.title, 100)) then
        local t = trim(dc_ui.title[1]);
        d.title = (t == ev.name) and '' or t;
        save();
    end
    imgui.PopItemWidth();

    local title = (trim(d.title) ~= '' and trim(d.title) or ev.name):sub(1, 100);
    local rec = cfg.posts[cfg.mode .. ':' .. title:lower()];
    if (type(rec) == 'table' and rec.webhook == webhook_id(trim(data.webhook))) then
        imgui.TextColored(COLOR_GREEN, 'A post with this title exists: its messages will be updated.');
    elseif (cfg.mode == 'forum' and bot_token_ok(cfg.bot_token)) then
        imgui.TextColored(COLOR_GREY, 'Updates the forum post with this title, or makes a new post if there is none.');
    elseif (cfg.mode == 'forum') then
        imgui.TextColored(COLOR_GREY, 'No post with this title made from here yet: a new forum post will be made.');
    else
        imgui.TextColored(COLOR_GREY, 'Nothing posted under this title yet: new messages will be posted.');
    end

    imgui.Separator();
    if (imgui.Button('Post Points')) then upload_event(ev); end
    imgui.SameLine();
    if (imgui.Button('Post Dbox')) then upload_dbox(ev); end
    imgui.SameLine();
    if (imgui.Button('Post Both')) then upload_both(ev); end
    imgui.SameLine();
    if (imgui.Button('Close')) then imgui.CloseCurrentPopup(); end
    if (#ui.status > 0 and (os.clock() - ui.status_time) < 6.0) then
        imgui.PushTextWrapPos(460);
        imgui.TextColored(COLOR_RED, ui.status);
        imgui.PopTextWrapPos();
    end
    imgui.EndPopup();
end

----------------------------------------------------------------------------------------------------
-- Event view
----------------------------------------------------------------------------------------------------
----------------------------------------------------------------------------------------------------
-- Known events (knownevents.lua): Info, Drops and Key Items tabs
----------------------------------------------------------------------------------------------------
local info_ui = { attach = nil, new_drop = { '' }, new_rate = { '' }, new_ki = { '' }, notes = { }, award = { } };

-- Your own key items and items, used by "Check Mine" on the Key Items tab.
info_ui.ki_ids = nil;   -- [lower key item name] = id
function info_ui.key_item_id(name)
    if (info_ui.ki_ids == nil) then
        info_ui.ki_ids = { };
        pcall(function ()
            local rm = AshitaCore:GetResourceManager();
            for id = 0, 4095 do
                local n = rm:GetString('keyitems.names', id);
                if (n ~= nil and n ~= '') then info_ui.ki_ids[n:lower()] = id; end
            end
        end);
    end
    return info_ui.ki_ids[name:lower()];
end

-- true/false when you have the key item or item (any bag), nil when it cannot be told.
function info_ui.self_has(name)
    local id = info_ui.key_item_id(name);
    if (id ~= nil) then
        local ok, has = pcall(function ()
            return AshitaCore:GetMemoryManager():GetPlayer():HasKeyItem(id);
        end);
        if (ok) then return has == true; end
    end
    local ok, res = pcall(function ()
        local item = AshitaCore:GetResourceManager():GetItemByName(name, 0);
        if (item == nil) then return nil; end
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        for c = 0, 16 do
            for i = 0, 80 do
                local it = inv:GetContainerItem(c, i);
                if (it ~= nil and it.Id == item.Id) then return true; end
            end
        end
        return false;
    end);
    if (ok) then return res; end
    return nil;
end

-- Short column names for the key item table: "Eye of Flames" -> "Flames" when all share a prefix.
function info_ui.ki_short_names(kis)
    local prefix = nil;
    for _, n in ipairs(kis) do
        local p = n:match('^(%a+ of )') or n:match('^(%a+ the )');
        if (prefix == nil) then prefix = p; elseif (prefix ~= p) then prefix = false; end
    end
    local out = { };
    for i, n in ipairs(kis) do
        out[i] = (prefix and #kis > 1) and n:sub(#prefix + 1) or n;
    end
    return out;
end

function info_ui.today()
    return os.date('%Y-%m-%d');
end

-- Records that a player got a drop. Returns false when it was recorded already today.
function info_ui.record_drop(ev, item, name, quiet)
    for _, g in ipairs(ev.got) do
        if (g.item == item and g.name == name and g.date == info_ui.today() and quiet) then return false; end
    end
    table.insert(ev.got, { item = item, name = name, date = info_ui.today() });
    save();
    return true;
end

function info_ui.drops_of(ev, item)
    local names = { };
    for _, g in ipairs(ev.got) do
        if (g.item == item) then names[#names + 1] = g; end
    end
    return names;
end


draw_known_combo = function (id, current, include_custom)
    local label = current or 'Custom';
    local picked = nil;
    if (imgui.BeginCombo(id, label)) then
        ui.popup_seen = true;
        if (include_custom and imgui.Selectable('Custom', current == nil)) then picked = false; end
        for i, k in ipairs(KNOWN) do
            imgui.PushID('kn' .. i);
            if (imgui.Selectable(k.name, k.name == current)) then picked = k; end
            if (imgui.IsItemHovered()) then imgui.SetTooltip(('%s - %s'):fmt(k.kind or '', k.zone or '')); end
            imgui.PopID();
        end
        imgui.EndCombo();
    end
    return picked;
end

local function draw_info_tab(ev)
    local k = known_event(ev.known or '') or known_event(ev.name);
    if (k ~= nil) then
        imgui.TextColored(COLOR_GOLD, k.name);
        imgui.SameLine();
        imgui.TextColored(COLOR_GREY, ('%s%s%s'):fmt(k.kind or '', (k.zone or '') ~= '' and (' - ' .. k.zone) or '',
            (k.level or '') ~= '' and (' - level ' .. k.level) or ''));
        for _, line in ipairs(k.details or { }) do
            imgui.Bullet();
            imgui.TextWrapped(line);
        end
        if (k.rewards ~= nil and #k.rewards > 0) then
            imgui.Text('Rewards:');
            for _, r in ipairs(k.rewards) do
                imgui.SameLine();
                imgui.TextColored(COLOR_GREEN, r);
            end
        end
        if (k.kis ~= nil and #k.kis > 0) then
            imgui.TextWrapped(('%s: %s'):fmt(k.kis_label or 'Key items', table.concat(k.kis, ', ')));
        end
        if ((k.link or '') ~= '') then
            imgui.TextColored(COLOR_BLUE, k.link);
            imgui.SameLine();
            if (imgui.SmallButton('Copy link')) then
                pcall(imgui.SetClipboardText, k.link);
                set_status('Wiki link copied.');
            end
        end
        imgui.TextDisabled('Drops are on the Drops tab, key items on the Key Items tab.');
    else
        imgui.TextColored(COLOR_GREY, 'This is a custom event. Pick a known event to use its wiki info, drops and key items:');
    end
    imgui.Text('Use info from:');
    imgui.SameLine();
    imgui.PushItemWidth(220);
    local picked = draw_known_combo('##attach_known', ev.known, true);
    imgui.PopItemWidth();
    if (picked == false) then
        ev.known = nil;
        save();
    elseif (picked ~= nil) then
        info_ui.attach = picked;
    end
    if (info_ui.attach ~= nil) then
        imgui.SameLine();
        if (confirm_button(('Use %s'):fmt(info_ui.attach.name), 'attach_known')) then
            apply_known(ev, info_ui.attach);
            save();
            set_status(('Using the wiki info, drops and key items of %s.'):fmt(info_ui.attach.name));
            info_ui.attach = nil;
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Replaces this event\'s drop list and key item list (who got what is kept).');
        end
    end
    imgui.Separator();
    imgui.Text('Notes:');
    local box = info_ui.notes[ev];
    if (box == nil) then
        box = { ev.notes or '' };
        info_ui.notes[ev] = box;
    end
    if (imgui.InputTextMultiline('##ev_notes', box, 2048, { -1, -1 })) then
        ev.notes = box[1];
        save();
    end
end

local function draw_drops_tab(ev)
    local auto = { data.auto_drops ~= false };
    if (imgui.Checkbox('Record drops from "obtains" messages##auto_drops', auto)) then
        data.auto_drops = auto[1];
        save();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('When the game says "<player> obtains <item>." and that player is in this event and the item\nis on this list, it is recorded here.');
    end
    imgui.SameLine();
    if (imgui.Button('Share in chat##drops_share')) then
        -- One line per item that somebody got: "Kirin's Osode: Bob, Tom"
        local lines = { };
        for _, d in ipairs(ev.drops) do
            local got = info_ui.drops_of(ev, d.name);
            if (#got > 0) then
                local names = { };
                for _, g in ipairs(got) do names[#names + 1] = g.name; end
                lines[#lines + 1] = fit_chat(chat_safe(('%s: %s'):fmt(d.name, table.concat(names, ', '))));
            end
        end
        if (#lines == 0) then
            set_status('Nobody has a drop recorded yet.');
        else
            local m = chat_mode();
            for _, l in ipairs(lines) do queue_chat(m.cmd, l); end
            set_status(('Sharing %d drop line(s) in %s.'):fmt(#lines, m.label));
        end
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip(('Posts who got each drop in %s (channel set in the Chat window).'):fmt(chat_mode().label));
    end

    if (#ev.drops == 0) then
        imgui.TextColored(COLOR_GREY, 'No drops listed. Add items below, or pick a known event on the Info tab.');
    end
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp);
    local remove_drop = nil;
    if (#ev.drops > 0 and imgui.BeginTable('##drops', 4, flags, { 0, -imgui.GetFrameHeightWithSpacing() * 6 })) then
        imgui.TableSetupScrollFreeze(0, 1);
        imgui.TableSetupColumn('Item', ImGuiTableColumnFlags_WidthFixed, 190);
        imgui.TableSetupColumn('Rate', ImGuiTableColumnFlags_WidthFixed, 50);
        imgui.TableSetupColumn('Got it (right-click a name to remove)', ImGuiTableColumnFlags_WidthStretch);
        imgui.TableSetupColumn('##act', ImGuiTableColumnFlags_WidthFixed, 120);
        imgui.TableHeadersRow();
        for i, d in ipairs(ev.drops) do
            imgui.PushID('dr' .. i);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            imgui.Text(d.name);
            imgui.TableNextColumn();
            imgui.TextColored(COLOR_GREY, d.rate or '');
            imgui.TableNextColumn();
            local got = info_ui.drops_of(ev, d.name);
            if (#got == 0) then
                imgui.TextColored(COLOR_GREY, '-');
            end
            local drop_g = nil;
            for j, g in ipairs(got) do
                if (j > 1) then imgui.SameLine(); end
                imgui.TextColored(COLOR_GREEN, g.name .. (j < #got and ',' or ''));
                if (imgui.IsItemHovered()) then
                    imgui.SetTooltip(('%s got this on %s. Right-click to remove.'):fmt(g.name, g.date or '?'));
                    if (imgui.IsMouseClicked(1)) then drop_g = g; end
                end
            end
            if (drop_g ~= nil) then
                for x, g in ipairs(ev.got) do
                    if (g == drop_g) then table.remove(ev.got, x); break; end
                end
                save();
            end
            imgui.TableNextColumn();
            imgui.PushItemWidth(80);
            if (imgui.BeginCombo('##award', 'Got it')) then
                ui.popup_seen = true;
                for _, p in ipairs(ev.players) do
                    if (imgui.Selectable(p.name, false)) then
                        info_ui.record_drop(ev, d.name, p.name, false);
                        set_status(('Recorded: %s got %s.'):fmt(p.name, d.name));
                    end
                end
                if (#ev.players == 0) then imgui.TextDisabled('No players yet.'); end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Pick the player who got this item.'); end
            imgui.SameLine();
            if (confirm_button('X', 'rmdrop' .. i)) then remove_drop = i; end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Take this item off the drop list.'); end
            imgui.PopID();
        end
        imgui.EndTable();
    end
    if (remove_drop ~= nil) then
        table.remove(ev.drops, remove_drop);
        save();
    end

    imgui.Text('Add item:');
    imgui.SameLine();
    imgui.PushItemWidth(180);
    local enter = imgui.InputText('##new_drop', info_ui.new_drop, 64, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.PushItemWidth(50);
    imgui.InputText('Rate##new_rate', info_ui.new_rate, 12);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Add##add_drop') or enter) then
        local n = trim(info_ui.new_drop[1]);
        if (n ~= '') then
            n = canonical_item(n) or n;
            ev.drops[#ev.drops + 1] = { name = n, rate = trim(info_ui.new_rate[1]) };
            info_ui.new_drop[1], info_ui.new_rate[1] = '', '';
            save();
        end
    end

    -- Per player summary.
    local by = { };
    for _, g in ipairs(ev.got) do
        by[g.name] = by[g.name] or { };
        table.insert(by[g.name], g.item);
    end
    local names = { };
    for n in pairs(by) do names[#names + 1] = n; end
    table.sort(names);
    if (#names > 0 and imgui.CollapsingHeader(('By player (%d)##drops_by'):fmt(#names))) then
        for _, n in ipairs(names) do
            imgui.TextColored(COLOR_GOLD, n .. ':');
            imgui.SameLine();
            imgui.TextWrapped(table.concat(by[n], ', '));
        end
    end
end

local function draw_kis_tab(ev)
    local label = ev.kis_label or 'Key items';
    imgui.TextColored(COLOR_GREY, ('%s each player has. Click a box to mark it.'):fmt(label));
    if (#ev.kis > 0) then
        imgui.SameLine();
        if (imgui.Button('Check Mine')) then
            local me = self_name();
            local _, p = find_player(ev, me or '');
            if (p == nil) then
                set_status('You are not on this event\'s player list.');
            else
                local c, unknown = 0, 0;
                for _, n in ipairs(ev.kis) do
                    local has = info_ui.self_has(n);
                    if (has == nil) then unknown = unknown + 1;
                    else p.have[n] = has or nil; if (has) then c = c + 1; end end
                end
                save();
                set_status(('You have %d of %d.%s'):fmt(c, #ev.kis, unknown > 0 and (' %d could not be checked.'):fmt(unknown) or ''));
            end
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Marks your own key items and items (all bags) from the game.');
        end
        imgui.SameLine();
        if (imgui.Button('Share Missing')) then
            local lines = { };
            for _, n in ipairs(ev.kis) do
                local miss = { };
                for _, p in ipairs(ev.players) do
                    if (not p.have[n]) then miss[#miss + 1] = p.name; end
                end
                if (#miss > 0) then
                    lines[#lines + 1] = fit_chat(chat_safe(('Need %s: %s'):fmt(n, table.concat(miss, ', '))));
                end
            end
            if (#lines == 0) then
                set_status('Everyone has everything.');
            else
                local m = chat_mode();
                for _, l in ipairs(lines) do queue_chat(m.cmd, l); end
                set_status(('Sharing %d line(s) in %s.'):fmt(#lines, m.label));
            end
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip(('Posts who is still missing each one in %s.'):fmt(chat_mode().label));
        end
    end

    if (#ev.kis == 0) then
        imgui.TextColored(COLOR_GREY, 'Nothing to track. Add key items or pop items below, or pick a known event on the Info tab.');
    elseif (#ev.players == 0) then
        imgui.TextColored(COLOR_GREY, 'No players yet.');
    end
    local short = info_ui.ki_short_names(ev.kis);
    local cols = #ev.kis + 2;
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_ScrollX or 0, ImGuiTableFlags_SizingFixedFit or 0);
    if (#ev.kis > 0 and #ev.players > 0 and cols <= 64 and imgui.BeginTable('##kis', cols, flags, { 0, -imgui.GetFrameHeightWithSpacing() * 3 })) then
        imgui.TableSetupScrollFreeze(1, 1);
        imgui.TableSetupColumn('Player', ImGuiTableColumnFlags_WidthFixed, 110);
        for i, n in ipairs(short) do
            imgui.TableSetupColumn(n .. '##kic' .. i, ImGuiTableColumnFlags_WidthFixed, math.max(40, #n * 7 + 6));
        end
        imgui.TableSetupColumn('Has', ImGuiTableColumnFlags_WidthFixed, 40);
        imgui.TableHeadersRow();
        local totals = { };
        for r, p in ipairs(ev.players) do
            imgui.PushID('kir' .. r);
            imgui.TableNextRow();
            imgui.TableNextColumn();
            imgui.Text(p.name);
            local c = 0;
            for i, n in ipairs(ev.kis) do
                imgui.TableNextColumn();
                local box = { p.have[n] == true };
                if (imgui.Checkbox('##ki' .. i, box)) then
                    p.have[n] = box[1] or nil;
                    save();
                end
                if (imgui.IsItemHovered()) then imgui.SetTooltip(('%s - %s'):fmt(p.name, n)); end
                if (p.have[n]) then
                    c = c + 1;
                    totals[i] = (totals[i] or 0) + 1;
                end
            end
            imgui.TableNextColumn();
            imgui.TextColored(c == #ev.kis and COLOR_GREEN or COLOR_GREY, ('%d/%d'):fmt(c, #ev.kis));
            imgui.PopID();
        end
        -- Totals row.
        imgui.TableNextRow();
        imgui.TableNextColumn();
        imgui.TextColored(COLOR_GOLD, 'Total');
        for i = 1, #ev.kis do
            imgui.TableNextColumn();
            imgui.TextColored(COLOR_GOLD, ('%d/%d'):fmt(totals[i] or 0, #ev.players));
        end
        imgui.TableNextColumn();
        imgui.EndTable();
    end

    imgui.Text('Add:');
    imgui.SameLine();
    imgui.PushItemWidth(180);
    local enter = imgui.InputText('##new_ki', info_ui.new_ki, 64, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Add##add_ki') or enter) then
        local n = trim(info_ui.new_ki[1]);
        if (n ~= '') then
            local dup = false;
            for _, x in ipairs(ev.kis) do if (x:lower() == n:lower()) then dup = true; end end
            if (not dup) then ev.kis[#ev.kis + 1] = n; save(); end
            info_ui.new_ki[1] = '';
        end
    end
    if (#ev.kis > 0) then
        imgui.SameLine();
        imgui.PushItemWidth(150);
        if (imgui.BeginCombo('##rm_ki', 'Remove one')) then
            ui.popup_seen = true;
            for i, n in ipairs(ev.kis) do
                if (imgui.Selectable(n .. '##rmki' .. i, false)) then
                    table.remove(ev.kis, i);
                    save();
                    break;
                end
            end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
    end
end

-- "Bob obtains a Kirin's Osode." lines: record the drop for event players (Drops tab).
local function drop_message(text)
    if (data.auto_drops == false) then return; end
    -- Drop the game's color and formatting codes.
    local t = tostring(text):gsub('\30.', ''):gsub('\31.', ''):gsub('\127.', ''):gsub('[%c]', '');
    t = trim(t);
    local name, rest = t:match('^(%a+) obtains? (.-)%.?$');
    if (name == nil) then return; end
    rest = rest:gsub('^an? ', ''):gsub('^the ', ''):gsub('^%d+ ', ''):lower();
    local function try(ev)
        fix_event(ev);
        if (find_player(ev, name) == nil) then return false; end
        for _, d in ipairs(ev.drops) do
            local l = d.name:lower();
            if (rest == l or rest == l .. 's' or rest:find(l, 1, true) == 1) then
                if (info_ui.record_drop(ev, d.name, (normalize_name(name) or name), true)) then
                    set_status(('Recorded: %s got %s.'):fmt(name, d.name));
                end
                return true;
            end
        end
        return false;
    end
    -- The open event first, otherwise the first event that has both the player and the item.
    local cur = ui.current and data.events[ui.current];
    if (cur ~= nil and try(cur)) then return; end
    for _, ev in ipairs(data.events) do
        if (ev ~= cur and try(ev)) then return; end
    end
end

----------------------------------------------------------------------------------------------------
-- Sync: send an event to another player who has EventTracker, through /tell lines.
--   Each line: "ETS1 <id> <part>/<parts> <data>". The other addon hides these tells, puts the
--   parts together and asks its user to import the event. Nothing is imported without a click.
----------------------------------------------------------------------------------------------------
local SYNC_TAG   = 'ETS1';
local SYNC_CHUNK = 90;
local sync = { req = false, target = { '' }, incoming = { }, offers = { } };

function sync.sync_esc(s)
    return (tostring(s or ''):gsub('[^%w%.\'%-]', function (c)
        if (c == ' ') then return '_'; end
        return ('~%02X'):format(c:byte());
    end));
end

function sync.sync_unesc(s)
    s = tostring(s or ''):gsub('_', ' ');
    return (s:gsub('~(%x%x)', function (h) return string.char(tonumber(h, 16)); end));
end

function sync.sync_encode(ev)
    local r = { 'N,' .. sync.sync_esc(ev.name), 'P,' .. ev.parties };
    if (ev.known ~= nil) then r[#r + 1] = 'K,' .. sync.sync_esc(ev.known); end
    if (ev.kis_label ~= nil) then r[#r + 1] = 'L,' .. sync.sync_esc(ev.kis_label); end
    for _, n in ipairs(ev.kis) do r[#r + 1] = 'k,' .. sync.sync_esc(n); end
    for _, d in ipairs(ev.drops) do r[#r + 1] = ('d,%s,%s'):fmt(sync.sync_esc(d.name), sync.sync_esc(d.rate)); end
    for _, p in ipairs(ev.players) do
        local have = { };
        for i, n in ipairs(ev.kis) do have[i] = p.have[n] and '1' or '0'; end
        r[#r + 1] = ('p,%s,%d,%d,%d,%s'):fmt(p.name, p.points, p.party, p.leader and 1 or 0, table.concat(have));
    end
    for _, g in ipairs(ev.got) do
        r[#r + 1] = ('g,%s,%s,%s'):fmt(sync.sync_esc(g.item), g.name, (g.date or ''):gsub('%-', ''));
    end
    for _, x in ipairs(ev.removed) do r[#r + 1] = ('r,%s,%d'):fmt(x.name, tonumber(x.points) or 0); end
    return table.concat(r, ';');
end

function sync.sync_decode(s)
    local ev = { name = 'Synced event', parties = 1, players = { }, removed = { }, tracked = { }, kis = { }, drops = { }, got = { } };
    for rec in (s .. ';'):gmatch('([^;]*);') do
        local f = { };
        for x in (rec .. ','):gmatch('([^,]*),') do f[#f + 1] = x; end
        local t = f[1];
        if (t == 'N') then ev.name = trim(sync.sync_unesc(f[2])):sub(1, MAX_EVENT_LEN);
        elseif (t == 'P') then ev.parties = tonumber(f[2]) or 1;
        elseif (t == 'K') then ev.known = sync.sync_unesc(f[2]);
        elseif (t == 'L') then ev.kis_label = sync.sync_unesc(f[2]);
        elseif (t == 'k') then ev.kis[#ev.kis + 1] = sync.sync_unesc(f[2]);
        elseif (t == 'd') then ev.drops[#ev.drops + 1] = { name = sync.sync_unesc(f[2]), rate = sync.sync_unesc(f[3] or '') };
        elseif (t == 'p') then
            local name = normalize_name(f[2] or '');
            if (name ~= nil) then
                local p = { name = name, points = math.max(0, tonumber(f[3]) or 0), party = tonumber(f[4]) or 1, leader = f[5] == '1', have = { } };
                local bits = f[6] or '';
                for i = 1, #bits do
                    if (bits:sub(i, i) == '1' and ev.kis[i] ~= nil) then p.have[ev.kis[i]] = true; end
                end
                ev.players[#ev.players + 1] = p;
            end
        elseif (t == 'g') then
            local d = f[4] or '';
            ev.got[#ev.got + 1] = { item = sync.sync_unesc(f[2]), name = normalize_name(f[3] or '') or (f[3] or '?'),
                date = (#d == 8) and ('%s-%s-%s'):fmt(d:sub(1, 4), d:sub(5, 6), d:sub(7, 8)) or d };
        elseif (t == 'r') then
            local name = normalize_name(f[2] or '');
            if (name ~= nil) then ev.removed[#ev.removed + 1] = { name = name, points = tonumber(f[3]) or 0 }; end
        end
    end
    if (ev.name == '') then ev.name = 'Synced event'; end
    return ev;
end

function sync.sync_send(ev, target)
    local who = normalize_name(target);
    if (who == nil) then
        set_status('Type the name of the player to sync with (3-15 letters).');
        return false;
    end
    local body = sync.sync_encode(ev);
    local parts = math.ceil(#body / SYNC_CHUNK);
    if (parts > 80) then
        set_status('This event is too big to sync in chat.');
        return false;
    end
    local id = ('%04X'):format(math.random(0, 0xFFFF));
    for i = 1, parts do
        local chunk = body:sub((i - 1) * SYNC_CHUNK + 1, i * SYNC_CHUNK);
        table.insert(invite.queue, { cmd = ('/tell %s %s %s %d/%d %s'):fmt(who, SYNC_TAG, id, i, parts, chunk), name = '', chat = true });
    end
    set_status(('Sending "%s" to %s in %d tell(s), about %d seconds. They need EventTracker 1.18+.'):fmt(
        ev.name, who, parts, math.ceil(parts * math.max(CHAT_DELAY, tonumber(data.invite_delay) or 2))));
    return true;
end

-- Incoming sync tell. Returns true when the line belongs to a sync (so it is hidden).
function sync.sync_receive(from, text)
    local id, i, n, chunk = tostring(text):match('^' .. SYNC_TAG .. ' (%x%x%x%x) (%d+)/(%d+) (.*)$');
    if (id == nil) then return false; end
    i, n = tonumber(i), tonumber(n);
    from = normalize_name(from) or from;
    if (n < 1 or n > 80 or i < 1 or i > n) then return true; end
    local key = from .. ':' .. id;
    local inc = sync.incoming[key];
    if (inc == nil) then
        local open = 0;
        for _ in pairs(sync.incoming) do open = open + 1; end
        if (open >= 5) then return true; end
        inc = { from = from, n = n, parts = { }, got = 0, time = os.clock() };
        sync.incoming[key] = inc;
    end
    inc.time = os.clock();
    if (inc.parts[i] == nil) then
        inc.parts[i] = chunk;
        inc.got = inc.got + 1;
    end
    if (inc.got >= inc.n) then
        sync.incoming[key] = nil;
        local ok, ev = pcall(sync.sync_decode, table.concat(inc.parts));
        if (ok and ev ~= nil) then
            table.insert(sync.offers, { from = from, ev = ev });
            if (#sync.offers > 5) then table.remove(sync.offers, 1); end
            msg(('%s sent you the event "%s" (%d players). Open /et to import it.'):fmt(from, ev.name, #ev.players));
        end
    end
    return true;
end

function sync.sync_expire()
    local now = os.clock();
    for k, inc in pairs(sync.incoming) do
        if (now - inc.time > 120) then
            sync.incoming[k] = nil;
            msg(('A sync from %s stopped part way (%d of %d parts).'):fmt(inc.from, inc.got, inc.n));
        end
    end
end

-- Offers from other players, shown at the top of the window.
function sync.draw_sync_offers()
    local done = nil;
    for i, o in ipairs(sync.offers) do
        imgui.PushID('offer' .. i);
        local mine = nil;
        for j, ev in ipairs(data.events) do
            if (ev.name:lower() == o.ev.name:lower()) then mine = j; end
        end
        imgui.TextColored(COLOR_GOLD, ('%s sent "%s" (%d players, %d drops recorded).'):fmt(o.from, o.ev.name, #o.ev.players, #o.ev.got));
        if (mine ~= nil) then
            if (confirm_button('Replace Mine', 'sync_rep' .. i)) then
                data.events[mine] = o.ev;
                fix_event(o.ev);
                save();
                set_status(('Replaced "%s" with %s\'s copy.'):fmt(o.ev.name, o.from));
                done = i;
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Your event with this name is replaced by theirs.'); end
            imgui.SameLine();
            if (imgui.Button('Keep Both')) then
                o.ev.name = ('%s (%s)'):fmt(o.ev.name, o.from):sub(1, MAX_EVENT_LEN);
                table.insert(data.events, o.ev);
                fix_event(o.ev);
                save();
                set_status(('Imported "%s".'):fmt(o.ev.name));
                done = i;
            end
        else
            if (imgui.Button('Import')) then
                table.insert(data.events, o.ev);
                fix_event(o.ev);
                save();
                set_status(('Imported "%s".'):fmt(o.ev.name));
                done = i;
            end
        end
        imgui.SameLine();
        if (imgui.Button('Ignore')) then done = i; end
        imgui.PopID();
    end
    if (done ~= nil) then
        table.remove(sync.offers, done);
    end
    if (#sync.offers > 0) then imgui.Separator(); end
end

function sync.draw_sync_popup(ev)
    if (sync.req) then
        imgui.OpenPopup('Sync##et_sync');
        sync.req = false;
    end
    if (not imgui.BeginPopup('Sync##et_sync')) then
        return;
    end
    ui.popup_seen = true;
    imgui.TextWrapped('Send this event (players, points, parties, drops and key items) to another player who has EventTracker 1.18 or newer. It goes as /tell lines that their addon hides, and they choose whether to import it.');
    imgui.Text('Player:');
    imgui.SameLine();
    imgui.PushItemWidth(140);
    local enter = imgui.InputText('##sync_to', sync.target, 16, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.PushItemWidth(120);
    if (imgui.BeginCombo('##sync_pick', 'Pick player')) then
        for _, p in ipairs(ev.players) do
            if (imgui.Selectable(p.name, false)) then sync.target[1] = p.name; end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    if (imgui.Button('Send##sync_send') or enter) then
        if (sync.sync_send(ev, sync.target[1])) then imgui.CloseCurrentPopup(); end
    end
    imgui.SameLine();
    if (imgui.Button('Cancel##sync_cancel')) then imgui.CloseCurrentPopup(); end
    imgui.EndPopup();
end

local function draw_event_view()
    local ev = data.events[ui.current];
    if (ev == nil) then
        ui.current = nil;
        return;
    end
    fix_event(ev);
    local st = get_state(ev);

    if (imgui.Button('< Back')) then
        ui.current = nil;
        return;
    end
    imgui.SameLine();
    imgui.TextColored(COLOR_GOLD, ev.name);
    imgui.SameLine();
    imgui.TextColored(COLOR_GREY, ('(%d players)'):fmt(#ev.players));
    imgui.SameLine();
    if (imgui.Button('Discord')) then
        dc_ui.req = true;
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Post points or dbox to Discord, and this event\'s Discord settings.');
    end
    draw_discord_popup(ev);
    imgui.SameLine();
    if (imgui.Button('Chat')) then
        tpl_ui.req = true;
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Templated messages for party chat (or another channel), one click to send.');
    end
    imgui.SameLine();
    if (imgui.Button('Ready Check')) then
        rc.start_ready_check(ev);
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip(('Asks everyone in %s to type r (ready) or n (not ready) and shows the answers next to names.'):fmt(chat_mode().label));
    end
    imgui.SameLine();
    if (imgui.Button('Sync')) then
        sync.req = true;
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Send this event to another player who has EventTracker.');
    end
    draw_templates_popup(ev);
    sync.draw_sync_popup(ev);
    draw_tell_popup(ev);
    rc.draw_ready_panel(ev);

    if (imgui.BeginTabBar('##event_tabs', ImGuiTabBarFlags_None)) then
        if (imgui.BeginTabItem('Players')) then
            draw_players_tab(ev, st);
            imgui.EndTabItem();
        end
        if (imgui.BeginTabItem('Points')) then
            draw_points_tab(ev, st);
            imgui.EndTabItem();
        end
        if (imgui.BeginTabItem('Info')) then
            draw_info_tab(ev);
            imgui.EndTabItem();
        end
        if (imgui.BeginTabItem(('Drops (%d)###drops_tab'):fmt(#ev.got))) then
            draw_drops_tab(ev);
            imgui.EndTabItem();
        end
        -- Tab name from the list label: "Eyes (key items)" -> "Eyes", "Pop items" -> "Pop Items".
        local kis_tab = trim((ev.kis_label or 'Key items'):gsub('%b()', '')):gsub('(%a)(%a*)', function (x, y) return x:upper() .. y; end);
        if (imgui.BeginTabItem(('%s (%d)###kis_tab'):fmt(kis_tab, #ev.kis))) then
            draw_kis_tab(ev);
            imgui.EndTabItem();
        end
        if (imgui.BeginTabItem('Dbox Tracker')) then
            draw_dbox_tab(ev);
            imgui.EndTabItem();
        end
        if (imgui.BeginTabItem('Blacklist')) then
            draw_blacklist_tab(ev, st);
            imgui.EndTabItem();
        end
        imgui.EndTabBar();
    end
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
-- Server message 0x009 (standard message). The inviter gets one of these when an invite
-- fails or is declined. It does not say who declined, so the oldest unanswered invite is used.
--   0x0A u16 MesNo: 11 invitation declined, 12 is a party member, 23 cannot invite,
--                   33 person is away, 182 already in an alliance, 225 blocking invites,
--                   236 cannot invite (level sync)
local INVITE_FAIL = {
    [11]  = 'Invite to %s was declined.',
    [12]  = '%s is already a party member.',
    [23]  = 'Could not invite %s right now.',
    [33]  = '%s is away and could not be invited.',
    [182] = '%s is already in an alliance.',
    [225] = '%s is blocking invites.',
    [236] = 'Could not invite %s (level sync).',
};

-- Server chat message 0x017: 0x04 u8 Kind (0 say, 1 shout, 3 tell, 4 party, 5 linkshell,
-- 26 yell, 27 linkshell 2), 0x08 c15 sender name, 0x17 message text.
local CHAT_KIND_TELL = 3;
local function chat_packet(e)
    local d = e.data;
    if (d == nil or #d < 0x18) then return; end
    local kind = struct.unpack('B', d, 0x04 + 1);
    local from = cstr(d, 0x08, 15);
    local text = cstr(d, 0x17, #d - 0x17);
    if (kind == CHAT_KIND_TELL) then
        if (sync.sync_receive(from, text)) then
            e.blocked = true;   -- sync data is not shown in the chat log
        end
        return;
    end
    rc.ready_heard(from, text);
end

ashita.events.register('packet_in', 'eventtracker_packet_in', function (e)
    if (e.id == 0x004B) then
        dbox_packet(e);
        return;
    end
    if (e.id == 0x0017) then
        pcall(chat_packet, e);
        return;
    end
    if (e.id ~= 0x0009 or #invite.pending == 0) then
        return;
    end
    local data_in = e.data;
    if (data_in == nil or #data_in < 0x0C) then
        return;
    end
    local mes = struct.unpack('H', data_in, 0x0A + 1);
    if (INVITE_FAIL[mes] ~= nil) then
        invite_answered(INVITE_FAIL[mes]);
    end
end);

-- Your own chat (packet 0x0B5: 0x04 u8 Kind, 0x06 message) counts as your ready check answer.
ashita.events.register('packet_out', 'eventtracker_packet_out', function (e)
    if (e.id ~= 0x00B5 or not rc.active) then
        return;
    end
    pcall(function ()
        local d = e.data;
        local kind = struct.unpack('B', d, 0x04 + 1);
        if (kind ~= CHAT_KIND_TELL) then
            rc.ready_heard(self_name(), cstr(d, 0x06, #d - 0x06));
        end
    end);
end);

-- Chat log lines: hide the echo of sync tells you send, and record "obtains" drops.
ashita.events.register('text_in', 'eventtracker_text_in', function (e)
    local m = e.message;
    if (m == nil or m == '') then
        return;
    end
    if (m:find(SYNC_TAG .. ' %x%x%x%x %d+/%d+ ') ~= nil) then
        e.blocked = true;
        return;
    end
    if (m:find('obtain', 1, true) ~= nil) then
        pcall(drop_message, m);
    end
end);

settings.register('settings', 'eventtracker_settings_update', function (s)
    if (s ~= nil) then
        data = s;
        ui.current = nil;
        ui.webhook[1] = data.webhook or '';
        ui.bot_token[1] = (data.discord or { }).bot_token or '';
        ui.tag_id[1] = (data.discord or { }).tag_id or '';
    end
end);

-- "Always on top": the window asks imgui to put it in front every frame, so it stays above other
-- addons' windows. Skipped while the mouse is held, any widget is in use or one of our popups or
-- dropdowns is open (focusing the window would close them), so other windows can still be clicked,
-- dragged and typed into.
--
-- v1.18 fix: focusing the window every frame moved imgui's keyboard/controller navigation back to
-- the main window all the time (away from the scrolling player table it lives in), which could
-- stop row buttons such as Leave from taking a click. Now the window is only brought forward when
-- it is not already focused, the mouse is not over it and no mouse button was used in the last
-- half second.
local last_click = 0;
local function keep_on_top()
    local popup = ui.popup_seen;
    ui.popup_seen = false;
    if (data.on_top ~= true or popup or imgui.SetNextWindowFocus == nil) then
        return;
    end
    local now = os.clock();
    for b = 0, 2 do
        if (imgui.IsMouseDown(b)) then last_click = now; end
    end
    if (now - last_click < 0.5) then
        return;
    end
    if (ui.win_focused or ui.win_hovered) then
        return;
    end
    if (imgui.IsAnyItemActive ~= nil and imgui.IsAnyItemActive()) then
        return;
    end
    imgui.SetNextWindowFocus();
end

-- XIUI and similar addons draw on imgui's foreground layer, which is always above every window,
-- so no window can be put in front of them. With Always on top and "Hide other overlays" on,
-- Ashita's on-screen objects are hidden while the window is open (XIUI hides itself when they
-- are, the same way the autohide addon works) and shown again when it closes.
-- Only undoes what this addon did.
local overlays_hidden = false;
local function set_overlays_hidden(hide)
    if (overlays_hidden == hide) then
        return;
    end
    local fm = AshitaCore:GetFontManager();
    local pm = AshitaCore:GetPrimitiveManager();
    local ok = pcall(function ()
        if (fm.SetVisible ~= nil) then fm:SetVisible(not hide); else fm:SetHideObjects(hide); end
    end);
    pcall(function ()
        if (pm.SetVisible ~= nil) then pm:SetVisible(not hide); else pm:SetHideObjects(hide); end
    end);
    if (ok) then
        overlays_hidden = hide;
    end
end

ashita.events.register('d3d_present', 'eventtracker_present', function ()
    process_invites();
    sync.sync_expire();
    poll_capture(ui.current and data.events[ui.current] or nil);

    local want_hidden = (data.on_top == true and data.hide_overlays ~= false and ui.is_open[1] and not capture.hidden) or false;
    if (want_hidden or overlays_hidden) then
        pcall(set_overlays_hidden, want_hidden);
    end

    if (not ui.is_open[1] or capture.hidden) then
        return;
    end

    imgui.SetNextWindowSize({ 580, 520 }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ 480, 260 }, { 1600, 1600 });
    keep_on_top();
    winsnap.Before('eventtracker:main');
    if (imgui.Begin('Event Tracker', ui.is_open, ImGuiWindowFlags_NoCollapse)) then
        winsnap.After('eventtracker:main');
        -- Used by keep_on_top next frame (root window and its children, such as the tables).
        ui.win_focused = imgui.IsWindowFocused(ImGuiFocusedFlags_RootAndChildWindows or 3);
        ui.win_hovered = imgui.IsWindowHovered(ImGuiHoveredFlags_RootAndChildWindows or 3);
        -- Status line on top so the tables below can fill the rest of the window.
        if (#ui.status > 0 and (os.clock() - ui.status_time) < 6.0) then
            imgui.TextColored(COLOR_RED, ui.status);
        else
            imgui.TextColored(COLOR_GREY, ui.current == nil and 'Click an event to open it.' or ' ');
        end

        sync.draw_sync_offers();
        if (ui.current == nil) then
            draw_event_list();
        else
            draw_event_view();
        end
    else
        ui.win_focused, ui.win_hovered = false, false;
    end
    imgui.End();
end);

-- Pressing a button three times quickly (within 0.8 seconds) closes the window. Returns true on
-- the third press. Only presses count (holding a key down or letting go does not).
local function triple_press(t)
    local now, keep = os.clock(), { };
    for _, p in ipairs(t.presses) do
        if (now - p <= 0.8) then keep[#keep + 1] = p; end
    end
    keep[#keep + 1] = now;
    if (#keep >= 3) then
        t.presses = { };
        ui.is_open[1] = false;
        return true;
    end
    t.presses = keep;
    return false;
end

-- Xbox controller: B three times quickly closes the window. B is button 13 as Ashita v4 reports
-- it (same as the user's infoexporter addon and tCrossBar's Xbox layout). The presses still reach
-- the game. Can be turned off under Window.
local pad_b = { down = false, presses = { } };
ashita.events.register('xinput_button', 'eventtracker_pad_cb', function (e)
    if (e.button ~= 13 or data.pad_close == false) then
        return;
    end
    local down = (e.state == 1);
    if (down and not pad_b.down and ui.is_open[1]) then
        triple_press(pad_b);
    end
    pad_b.down = down;
end);

-- Keyboard: Esc three times quickly closes the window. lparam bit 31 is set when the key is let go
-- and bit 30 when it was already down (key repeat while held), so only fresh presses count. The
-- presses still reach the game. Can be turned off under Window.
local VK_ESCAPE = 0x1B;
local esc_key = { presses = { } };
ashita.events.register('key', 'eventtracker_key_cb', function (e)
    if (e.wparam ~= VK_ESCAPE or data.esc_close == false or not ui.is_open[1]) then
        return;
    end
    if (bit.band(e.lparam, 0xC0000000) ~= 0) then
        return;
    end
    triple_press(esc_key);
end);

ashita.events.register('command', 'eventtracker_command', function (e)
    local args = e.command:args();
    if (#args == 0 or not args[1]:any('/et', '/eventtracker')) then
        return;
    end
    e.blocked = true;

    if (#args == 1) then
        ui.is_open[1] = not ui.is_open[1];
        return;
    end

    local sub = args[2]:lower();
    if (sub == 'show') then
        ui.is_open[1] = true;
    elseif (sub == 'hide') then
        ui.is_open[1] = false;
    elseif (sub == 'ontop') then
        data.on_top = not (data.on_top == true);
        save();
        msg(data.on_top and 'Always on top is on.' or 'Always on top is off.');
    elseif (sub == 'delay' and #args >= 3) then
        local d = tonumber(args[3]);
        if (d == nil or d < 0.5 or d > 30) then
            msg('Delay must be a number from 0.5 to 30.');
            return;
        end
        data.invite_delay = d;
        save();
        msg(('Invite delay set to %.1f seconds.'):fmt(d));
    elseif (sub == 'at') then
        -- /et at <phrase>: type "/et at ", press Tab to pick an auto-translate item or key item,
        -- then Enter. The addon learns it, so it can be typed as {Name} in a message.
        local rest = e.command:match('^%S+%s+%S+%s*(.*)$') or '';
        local found = at.learn_all(rest);
        at.save();
        if (#found == 0) then
            msg(('Type /et at, then press Tab to pick an auto-translate phrase, then Enter. Known phrases: %d.'):fmt(at.count()));
            return;
        end
        for _, n in ipairs(found) do
            msg(('Learned {%s}. Type {%s} in a share message to use it.'):fmt(n, n));
        end
    elseif (sub == 'add') then
        -- /et add <name>: adds a player to the open event, same as the Add Player button.
        local ev = ui.current and data.events[ui.current];
        if (ev == nil) then
            msg('Open an event first, then run /et add <name>.');
            return;
        end
        if (#args < 3) then
            msg('Usage: /et add <name>');
            return;
        end
        fix_event(ev);
        add_player(ev, table.concat(args, ' ', 3));
        msg(ui.status);
    elseif (sub == 'upload') then
        local ev = ui.current and data.events[ui.current];
        if (ev == nil) then
            msg('Open an event first, then run /et upload [points|dbox].');
            return;
        end
        fix_event(ev);
        local what = (args[3] or 'points'):lower();
        if (what == 'dbox') then
            upload_dbox(ev);
        elseif (what == 'all') then
            upload_both(ev);
        else
            upload_event(ev);
        end
        msg(ui.status);
    else
        msg('/et - toggle window | /et show | /et hide | /et ontop | /et delay <seconds> | /et upload [points|dbox|all] | /et at <Tab phrase>');
    end
end);

ashita.events.register('load', 'eventtracker_load', function ()
    at.load();
end);

ashita.events.register('unload', 'eventtracker_unload', function ()
    if (overlays_hidden) then
        pcall(set_overlays_hidden, false);
    end
    save();
    at.save();
end);
