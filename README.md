# EventTracker (Ashita v4 addon for HorizonXI)

Runs group events from one window: who is coming, which party they are in, their points, who got which drop,
and who still needs a key item. Current version: 1.22.

- **Players and parties**: build a list, split it into 1 to 3 parties, and invite one, some, all or a random pick.
- **Points**: give or take points, share them in chat, and keep the points of players you remove.
- **Known events**: 24 HorizonXI events with wiki info, drop lists and key item / pop item checklists.
- **Dbox Tracker**: counts what each player sent to your delivery box.
- **Discord**: posts points and delivery box lists, and edits the same post on every update.
- **Chat and sync**: message templates, auto-translate phrases, and sending an event to another player.
- **Blacklist**: one list shared by every event.

**About the pictures:** the images on this page are mockups drawn to match the addon's windows, with made-up players.
They are not in-game captures, so fonts, colors and spacing can look a little different in your game.

![Players tab: an 18-player event split into three parties](docs/screenshots/players_tab.png)

## Install
1. Copy the `eventtracker` folder (`eventtracker.lua`, `knownevents.lua`, `at.lua`, `atlist.lua`, `winsnap.lua` and
   `seacapture.ps1`) into `HorizonXI\Game\addons\` so you have
   `HorizonXI\Game\addons\eventtracker\eventtracker.lua`.
2. In game: `/addon load eventtracker`
3. To load it every time, add `/addon load eventtracker` to
   `HorizonXI\Game\scripts\default.txt`.

To update, replace the files and run `/addon reload eventtracker`. Your events are kept.

## Commands
`/eventtracker` works in place of `/et`.

| Command | What it does |
|---|---|
| `/et` | Toggle the window (it starts hidden when the addon loads) |
| `/et show` / `/et hide` | Show or hide the window |
| `/et add <name>` | Add a player to the open event, same as the **Add Player** button |
| `/et ontop` | Turn **Always on top** on or off |
| `/et delay <seconds>` | Delay between queued invites (0.5 to 30, default 2) |
| `/et upload [points\|dbox\|all]` | Post the open event's points list, dbox list, or both to Discord (default points) |
| `/et at <Tab phrase>` | Teach the addon an auto-translate item or key item so you can type it as `{Name}` (phrases are built in) |
| `/et help` | Show the command list in chat |

## Main window
![Main window: event list and Window options](docs/screenshots/event_list.png)

- **Known event**: pick an event from the HorizonXI wiki list (or **Custom**), or type an event name (for
  example `Waking The Beast`), then press **Add Event** or Enter. A name that matches a known event gets its
  wiki info, drop list and key item / pop item list (see **Known events** below).
- Click an event name to open it. The event view replaces the list in the same window; **< Back** returns.
- The **Discord** checkbox on each event decides whether that event can be posted to Discord.
- **Remove** asks "Sure?" and needs a second click within 3 seconds.
- **Window** (collapsible, on the main screen):
  - **Always on top** keeps the Event Tracker window in front of other addon windows (XIUI and others) and the
    game menus. Other windows still come forward while you click or drag them, and it pauses while a popup or
    dropdown of this addon is open. It also leaves the window alone while the mouse is over it,
    while it already has focus and for half a second after any click, so its own buttons always take clicks.
  - **Hide XIUI and other overlays while the window is open** (shown when Always on top is on, on by default):
    XIUI draws on a layer that is always above every window, so the only way to keep it out of the way is to hide
    it. It comes back as soon as you close the Event Tracker window.
  - **Controller: B x3 closes the window** (on by default): on an Xbox controller, press B three times within
    0.8 seconds to close the window. The presses still reach the game. `/et` opens it again.
  - **Keyboard: Esc x3 closes the window** (on by default): press Esc three times within 0.8 seconds to close
    the window. The presses still reach the game. `/et` opens it again.

## Players tab
- **Add Player**: type a name and press Add Player (or Enter).
- **Search Online for "name"** runs the game's `/sea all <name>`, which covers every online player.
  The game shows those results in its own Search menu (addons can't read that menu), so add the name you want
  from there by typing it and pressing **Add Player**. The button shows once you type a name.
- **Capture Search Results** (screen reading): run `/sea all ...` so the game's Search Results window is on
  screen, then press this button. The addon hides itself for a moment, `seacapture.ps1` screenshots the game
  window and reads it with the OCR built into Windows 10/11, and the names show up as a checklist.
  Players already in the event start unchecked. Fix any misread name in its box, then press **Add Checked**.
  Checked names that aren't valid (3 to 15 letters) stay in the list so you can fix them.
  Each capture replaces the checklist with what is in the Search Results now. Rows are found by their
  `[JOB/SUB]` column, so chat and other windows are ignored. Typing part of the name first (for example `matt`)
  lets the addon fix look-alike letters the OCR gets wrong (Nattssj -> Mattssj).
  It only reads the screen (no game memory or network). If something fails, the reason shows in the status
  line, and `addons\eventtracker\capture\lines.txt` holds everything OCR read, for troubleshooting.
  Needs Windows PowerShell (built in) and an English language pack (normally already installed).
- **Remove Selected (n)** / **Remove All** remove players from the event (click, then "Sure?").
- **Add Target** (your current player target), **Add Party** (everyone in your party/alliance).
- Each row has a checkbox and action buttons, in this order:
  - **Msg**: opens a small box to send them a `/tell` (with your chat templates to pick from).
  - **Invite**: invite to your party (`/pcmd add`). Hidden once they are in your party/alliance.
    Members of a party whose marked leader is someone else show "by lead" instead; a party 2/3 with no
    leader shows "no lead".
  - **Leave**: only for people in your party/alliance. Removes them from your party (`/pcmd kick`); for a
    party 2/3 leader it removes their party from the alliance (`/acmd kick`).
  - **Make**: only on players marked as leader of another party. Forms an alliance with their party (`/acmd add`).
  - **Lead**: for someone in your party, passes party leader to them (`/pcmd leader`). For a party 2/3
    leader in your alliance, passes alliance leader to them (`/acmd leader`).
  - **Remove**: removes them from this event list.
- **Invite Selected (n)** invites the checked players, **Invite All** invites everyone.
- **Random (of X) [- N +] Pick** randomly checks N players who are not in your party/alliance, not invited yet and
  not blacklisted. X is how many players it can pick from.
- Invites are sent one at a time using the delay above. Players already in your party/alliance are skipped.
  **Cancel Queue (n)** shows while anything is waiting to be sent, and clears it.
- Green name = in your party/alliance. Gold "(invited)" = invite sent and not answered yet. The mark clears by itself when they join, decline
  (or the invite fails), when you cancel the queue before it was sent, or after 90 seconds.
  **Reset Invited** clears all marks.

![Names read from the Search Results, ready to check and add](docs/screenshots/search_capture.png)

### Party leaders and alliances (2 or 3 parties)
- Every party works the same way, party 1 included: you are **not** assumed to be anyone's leader. Tick
  **Lead** for the leader of each party (one per party). Leave it empty in your own party if you lead it.
- Your party is the one you are listed in (party 1 if you are not on the list).
- Set **Parties [- N +]** to 2 or 3 to get the **Party** column (click P1/P2/P3 to cycle).
- **Auto Split** fills party 1, then 2, then 3 in list order (6 each). It does not pick leaders for you.
- **Move selected to Party N** moves the checked players.
- The party line shows live counts from the game plus your plan, e.g. `P1: 1/6 (planned 4)`.
- Invites: members of your party get `/pcmd add` when it has no marked leader or you are its leader.
  Leaders of other parties get `/acmd add`, which brings their party into your alliance. Members of a party
  whose leader is someone else show "by lead", because their leader invites them.
- **Tell Leaders** sends each marked party leader (other than you) a `/tell` listing who they should invite.

## Points tab
![Points tab, sorted by points, with removed players at the bottom](docs/screenshots/points_tab.png)

- **Amount [- N +]**: use the buttons, or click the number and type one.
- **Give to Selected**, **Give to All**, **Take from Selected** (points never drop below 0).
- Every player row also has its own **- / number / +** box to fix one player's total.
- **Share Selected (n)** opens a popup to post the selected players and their points in Say, Tell (enter a
  name), Party, Linkshell, Linkshell2, Yell or Shout, highest points first, e.g.
  `Waking The Beast points: Bob 12, Carl 9`. HorizonXI cuts chat and tells off after 128 bytes, so each line is kept to
  120 characters (after the /p or /t Name part). Longer lists are split into numbered lines like (1/3).
  You can tick several channels at once (for example Say and Tell). Every line goes out at least 2 seconds
  after the one before it (or the invite delay, if that is longer), so no channel's message gets dropped.
  The `>>` share on the Dbox Tracker tab works the same way.
  The popup also has an optional **Message** line that is sent first, and it can use auto-translate (see below).

  ![Share popup with a message and several channels](docs/screenshots/share_points.png)

- **Remove Selected (n)** / **Remove All** remove players from the event (click, then "Sure?").
- Removing a player (any remove button) keeps their points. They are listed at the bottom under
  **Removed players (points kept)**. **Add Back** puts them back in the event with their points (adding the same
  name again does this too, also with Add Party or a capture). **Forget** deletes them and their points.
- **Select Party/Alliance** checks exactly the players on the list who are in your party or alliance right
  now, so you can give them points in one click.
- Each name has a **Msg** button to send them a `/tell`.
- **Sort by points** changes the display order only. **Reset All Points** needs a confirm click.

## Known events (Info, Drops and key item tabs)
`knownevents.lua` holds 24 events from the [HorizonXI wiki](https://horizonffxi.wiki): Waking the Beast,
Divine Might, Kirin and the four gods, Fafnir, Nidhogg, Adamantoise, Aspidochelone, Behemoth, King Behemoth,
Tiamat, Jormungand, Vrtra, Simurgh, Serket, King Arthro, the four Sea Jailers and Absolute Virtue. Edit that
file to add more.
![Info tab for Waking the Beast](docs/screenshots/info_tab.png)

- **Info** tab: how to get there or spawn it, limits, Horizon changes, rewards and the wiki link
  (**Copy link**), plus a notes box. A custom event can pick **Use info from** to take a known event's lists.

![Drops tab: who got what](docs/screenshots/drops_tab.png)

- **Drops** tab: the event's drop list with drop rates. **Got it** records which player got an item; names
  show next to the item (right-click one to remove it). When the game prints `<player> obtains <item>.` for a
  player in the event and the item is on the list, it is recorded by itself (turn off with the checkbox).
  **Add item** adds your own items. **By player** lists what each player has received. **Share in chat**
  posts who got what.

![Eyes tab: which player has which key item](docs/screenshots/key_items_tab.png)

- **Key items / Pop items** tab (for example **Eyes** for Waking the Beast): a checkbox grid of who has which
  key item or pop item, with totals. **Check Mine** fills in your own from the game. **Share Missing** posts
  who still needs each one. You can add or remove entries.

## Chat and sync (buttons at the top of an event)
- **Chat**: templated messages for party chat, one click each (**Send**). Pick another channel at the top
  (party chat reaches your whole alliance). `%event%` becomes the event name and auto-translate tags like
  `{Thank you.}` work. Templates can be edited, deleted and added (deleted ones stay deleted).

![Chat templates](docs/screenshots/chat_templates.png)

- **Sync**: sends the event (players, points, parties, leaders, drops and key items) to another player who
  has EventTracker 1.18 or newer. It goes as several `/tell` lines (2 seconds apart) that both addons hide from
  the chat log. The other player sees the offer at the top of their window and picks **Import** (or
  **Replace Mine** / **Keep Both** when they have an event with the same name) or **Ignore**. Replacing keeps their
  own notes, tracked dbox items and Discord settings for that event.

![A synced event waiting to be accepted](docs/screenshots/sync_offer.png)

## Dbox Tracker tab
![Dbox Tracker tab](docs/screenshots/dbox_tracker.png)

Counts items you take out of your delivery box, by who sent them (same packet reading as dboxtracker:
it only reads what the server sends, never sends anything).
- Only pickups from players who are in an event are recorded (once for your character, shared by all events).
  Items from anyone else are ignored, with a chat line saying so. Each event's tab shows:
  - **Event players** first: senders who are on this event's player list.
  - **No longer in this event** in a greyed section at the bottom: players removed from the event keep
    what they already sent (new items from them are not tracked unless they are in another event).
- **Track item**: type an item name and press Track to only count those items for this event.
  With nothing tracked, every item shows. Click an item's `x` chip to stop tracking it (counts are kept).
- Each row has `-` `+` `>>` (share in Say/Tell/Party/Linkshell/Linkshell2/Yell/Shout) and `x` (delete the row).
- **Manual entry** adds or subtracts counts by hand (the player must be in the open event).

## Blacklist tab
![Blacklist tab](docs/screenshots/blacklist_tab.png)

One blacklist shared by every event (saved per character).
- Type a **Name** and optional **Reason** and press **Blacklist**, or use **Add Target**, or
  **Blacklist Selected Players** (the ones checked on the Players tab).
- Blacklisted players cannot be added to an event (typed, Add Party, or capture), are skipped by
  Invite Selected / Invite All / the random pick, and start unchecked with a red **BL** in a capture.
- Anyone already on an event list who gets blacklisted shows in red with "(blacklisted)" and has no Invite or
  Make button. Remove them from the event yourself if you want them gone.
- The list can be filtered, reasons can be edited in place, and **Un-blacklist** (click, then "Sure?") removes someone.

## Discord upload
![The Discord popup in an event, and the posts it makes](docs/screenshots/discord_post.png)

1. In Discord: channel settings > Integrations > Webhooks > New Webhook > Copy Webhook URL.
   This works for a regular text channel and for a forum channel.
2. In the addon's main screen open **Discord**, paste the URL and press **Save URL**.
3. Pick **Regular channel** or **Forum channel** to match the channel the webhook belongs to.
   If the wrong one is picked, the first upload notices it, switches the setting and posts again.
4. Open an event and press **Discord**. The popup has one field, **Post title** (starts as the event name),
   and the **Post Points**, **Post Dbox** and **Post Both** buttons
   (the Dbox Tracker tab also has a **Post to Discord** button, and `/et upload` works too).
   Long lists are split into several messages.
   Messages are Discord embeds: a gold **Points** card (players ranked, medals for the top three, player
   count and total; parties are not shown) and a blue **Delivery Box** card (one box per event player
   with their items; senders not in the event are left out). The footer shows the event name and the time of the last update.

![Discord settings on the main window](docs/screenshots/discord_settings.png)

How the title works:
- If a post with that title already exists, the points message (or dbox message) in it is **edited in place**,
  so the post always shows the current list. The first dbox upload adds a dbox message to the post.
- If there is no post with that title, a new forum post with that title is made.
- In a regular channel the title just groups the messages: the same title edits the same messages.
- The addon remembers the posts it made. With a bot token set (see Pinning) it also searches the forum for a post
  with that title, so posts made from another character or another PC are found too. Without a bot token a post
  the addon does not remember gets a new post instead.
- If the post or a message was deleted on Discord, a new one is made.
- If Discord can't be reached or is busy, the upload stops with a message. Post again to finish it.
- The checkbox in the **Discord** column of the main screen decides whether that event can be posted at all.
- If the forum requires a tag, put the tag's ID in **Forum tag ID** (Developer Mode, right click the tag > Copy ID).

### Pinning
A webhook cannot pin messages, so pinning uses a Discord bot:
1. discord.com/developers/applications > New Application > **Bot** > **Reset Token** and copy the token.
2. **OAuth2 > URL Generator**: scope `bot`, permissions **View Channels**, **Read Message History** and
   **Pin Messages**. Open the link and add the bot to your server. Make sure it can see the channel or forum.
   (Since February 2026 Discord needs the Pin Messages permission; Manage Messages alone is not enough.)
3. In the addon's **Discord** settings tick **Pin posted messages**, paste the token and press **Save Token**.
- The points and dbox messages are pinned in their channel or forum post (edits keep the pin).
- The addon calls Discord with the token directly (pins, and searching the forum for a title), so you do not need to host or run the bot.
- The token is saved in plain text in the settings file below. Do not share that file.

- The upload uses the HTTPS library bundled with Ashita, and falls back to Windows `curl.exe` if that is missing.
  The game pauses for a moment while it uploads.

## Auto-translate in chat messages
Every message the addon sends in Say, Tell, Party, Linkshell, Linkshell2, Yell or Shout (shares and Tell Leaders)
can use the game's auto-translate phrases. Type a phrase in curly brackets, like `{Thank you.}` or `{Good job!}`,
and it goes out as a real auto-translate phrase (the green brackets), so players on a Japanese client read it in Japanese.
This works the same way as in the xmacro addon and uses the same phrase list.

- Type tags in the share popup's **Message** box, or in an event's name (it starts every points line).
- Open **Auto-translate phrases** in the share popup to search by name or category. Click a phrase to add its tag
  to the end of the message.
- Every English phrase is built in (`atlist.lua`). Upper or lower case doesn't matter. A name the game uses more
  than once has its category added, like `{Fire (General Terms)}`.
- Items and key items aren't built in. Type `/et at ` in the chat line, press **Tab**, pick one, and press **Enter**.
  The addon says `Learned {Name}`, and you can type that tag from then on. Learned ones are kept in
  `addons\eventtracker\autotranslate.txt`.
- A tag that isn't a known phrase is sent as typed, and the popup shows it in red.
- A phrase takes 6 bytes of the 128-byte chat limit, so line lengths are counted that way.

## Where data is saved
`HorizonXI\Game\config\addons\eventtracker\<Character>_<id>\settings.lua`
Events are saved per character.

## Window snapping
While you drag a window, its edges snap to the edges of other windows within 10 pixels: this addon's own windows, the windows of jcofer555's other addons that have it (eventtracker, mapnotes, xmacro, infomanager), and the edges of the screen. Side by side windows also line up their tops or bottoms, and stacked windows line up their left or right sides. It lives in `winsnap.lua`, which is the same file in each of those addons.
