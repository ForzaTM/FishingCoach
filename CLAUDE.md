# Fishing Coach (formerly ReelGold): project context

> **Resuming work?** Jump to "Status and next steps (handoff)" at the end of this file.

Context for anyone (human or AI) making future updates. Read this first, then
`README.md` for user-facing docs. Keep this file current when decisions change.

## What it is
**Renamed 2026-11-16 from "ReelGold" to "Fishing Coach"** (code name `FishingCoach`, saved vars
`FishingCoachDB` / `FishingCoachCharDB`, commands `/fcoach` `/fishingcoach`). The installer migrates
old `ReelGold` folders and `ReelGold.lua` saved variables (`$OldAddonName` in install.ps1).
Use "Fishing Coach" in text players see, `FishingCoach` for folder/file/global names.

A free World of Warcraft addon for **WoW: Forever**. It tracks fishing gold per
time unit, ranks the most profitable fishing spots, and shows fishing tips.
- Repo: https://github.com/ForzaTM/FishingCoach (public, default branch `main`)
- Releases: v1.0.0 (manual release, see history), v1.0.1 (first automatic release)
- Owner works on Windows 11, repo at `E:\ClaudeWork\FishingCoach`. Tools available:
  git, gh (logged in as ForzaTM), node/npm, Python 3.14, Windows PowerShell 5.1 + pwsh 7.

## The game: WoW: Forever (verified Nov 2026)
- Blizzard's "Classic+": announced BlizzCon 2026-09-12, launched 2026-11-04.
  Vanilla 1-60 setting, overhauled zones, ~1000 new quests. New zones: Riverglades,
  Mount Hyjal, Shen'dralas, Zephras Isle. New race Skyborne. Dalaran in Alterac.
- Client **1.60.1**, TOC **`## Interface: 16001`** (from community addon devs,
  not an official Blizzard number). Check in game: `/dump select(4, GetBuildInfo())`.
- Runs on the **modern Mainline (12.x / Midnight) client API**, not Classic API.
  Midnight "secret values" restrictions also apply: use `issecretvalue` guards.
- Use a single unsuffixed TOC. `_Forever.toc` was announced as an alias of
  `_Camelot.toc`, but devs reported the client didn't recognize it.
- Install folder: `World of Warcraft\_forever_\Interface\AddOns\` (beta was `_forever_beta_`).
  Saved variables live in `_forever_\WTF\...`.
- Fishing in Forever: every zone has a skill requirement; at that skill all catches
  succeed. Expert trainer Old Man Heming (Booty Bay); Artisan quest Nat Pagle
  (Dustwallow). Stranglethorn Fishing Extravaganza Sundays 14-16, first 50 win.
  Legacy perk Luremaster; Fishing Rack (140) / Fishing Hut (300) camping items.
  Source: warcraft.wiki.gg/wiki/Forever_fishing_techniques

## Hard rules (Blizzard policy + owner's requirements)
- **Read and display only.** No casting, looting, clicking, key binding overrides,
  secure action buttons, AH scanning/posting, chat messages or network traffic. Only
  exception: the version number in `Core/VersionCheck.lua`.
  Automation violates the Terms of Use. This is the main safety argument; keep it.
- UI Add-On Development Policy (2009): free, code not obfuscated, no harm to realm
  performance, no ads, no in-game donation requests, teen-rated content, follow
  ToU/EULA, Blizzard may disable features. Questions: WoWUI@blizzard.com.
- Icons and item names must be real: always read them from the client by item ID
  (`ns.C.GetItemIcon`, `ns.C.GetItemInfo`). The only bundled image is our own logo
  `Media/Icon.tga` (`ns.Icons.logo`), used for branding spots only; skill/fishing
  meaning keeps Blizzard's `Trade_Fishing`.
- The owner wants clarifying questions when something is ambiguous, and
  confirmation before outward-facing actions (pushing tags/releases, publishing).

## Architecture
```
FishingCoach.toc          load order; Interface number; @project-version@ token
Data/GameVersion.lua  TESTED_INTERFACE / TESTED_CLIENT / DATA_VERSION / DATA_DATE
Data/Fish.lua         itemID -> use hint; ns.Icons (UI texture paths)
Data/Locations.lua    seed spots: mapID, minSkill, catchesPerHour, junkCopper, loot shares
Data/Tips.lua         general tips
Data/Gear.lua         fishing gear (poles, lures, hat/boots/line, gloves enchant 845, Forever camping
                      items Fish Bowl 279967 / Fishing Rack 279965 / Fishing Hut 279966) + sources
Core/Compat.lua       EVERY WoW API call goes through ns.C (the one place to fix after patches)
Core/Util.lua         money/duration formatting, debounce, print
Core/Pricing.lua      manual override > Auctionator > TSM > vendor; 5% AH cut option
Core/Tracker.lua      session + per-zone stats from fishing loot only
Core/Recommend.lua    spot ranking + context tips
UI/Widgets.lua        tiny widget factory on long-lived Blizzard templates
UI/MainFrame.lua      560x520 window: Session / For me / Spots / Tips / Settings / How to use tabs (paged rows)
UI/HUD.lua            222x62 movable tracker with close (X) button; X sets hud.shown=false
UI/MinimapButton.lua  library-free minimap button + Addon Compartment functions
UI/OptionsPanel.lua   Options -> AddOns page (Settings.RegisterCanvasLayoutCategory), registered on PLAYER_LOGIN
Core/Init.lua         saved vars, MIGRATIONS, events, slash commands (loaded last)
Media/Icon.tga        128x128 32-bit TGA logo (built from docs/art/icon.svg by `npm run icon`)
```
Saved variables: `FishingCoachDB` (account: settings, priceOverrides, zoneStats keyed by
uiMapID) and `FishingCoachCharDB` (character: current session).
Slash: `/fcoach` or `/fishingcoach` with `show|guide|session|best|spots|tips|settings|options|prices|hud|reset|minimap|version`.

## Key behaviours and why
- **Version check** (`Core/VersionCheck.lua`, owner decided 2027-01-01, reversing the November
  "sends nothing" choice): addon message `V:x.y.z` to GUILD and home PARTY/RAID, max one per
  minute per channel, silent in instances/chat lockdown/dev/beta builds, default ON with a Settings
  switch (`versionCheck`). Players on v1.1.1 or older don't have it. `tests/run.js` allows exactly
  this one send call and no other.
- **Update notices:** `ns.GetNotice()` in Init.lua: banner on top of the window when
  client interface > TESTED_INTERFACE (dismiss per interface: `dismissedInterface`) or when
  Fishing Coach's version changed since last login (`lastSeenVersion` / `updatedFrom`; never for "dev").
  Settings has a read-only copyable `GameVersion.UPDATE_URL`.
- **Gear checklist** (`R.GearAdvice`, Tips tab): each row has status missing / alt / have / later.
  Tips order: missing, alt, have, "Now" tips, later, general (page 1 = what fits your skill now).
  `R.SnapshotInventory` saves each character's gear in `FishingCoachDB.inventory[Name-Realm]` (login,
  bag and equipment changes); alts only count for non-soulbound items. owned = bags+bank(+Warband) or equipped; pole
  advice is faction-aware; lures recommend strongest usable + cheapest vendor one; camping items
  show "At skill N" below their skill. Gloves enchant ID 845 is from classic data (unverified in Forever).
  Hut blueprint drop source was undocumented on 2026-11-16.
- **First launch:** `seenGuide` false -> PLAYER_LOGIN opens the How to use tab after 3 s; also the
  first `/fcoach` without a tab. Set true when the guide tab is shown.
- **Map marker** (`UI/MapPin.lua`): own red X on `WorldMapFrame:GetCanvas()` (Forever's
  `C_Map.SetUserWaypoint` is unreliable, per the Forever Dungeon Journal addon); position = map
  fraction x canvas size, scaled 1/canvas scale; hooks OnShow/OnHide + `hooksecurefunc OnMapChanged`;
  opens the map with `OpenWorldMap` (never in combat). Positions: favourite 40x40 cell of your
  catches (`zoneStats[mapID].cells`, `Tracker.FavouriteSpot`), else approximate seed x/y (only for
  spots near a known landmark), else no X. All 15 seed mapIDs are confirmed used by Forever.
- **Pole bonus** (`CompleteBonus` in Compat.lua, GitHub issue #1, 2027-01-01): `GetProfessionInfo`'s
  modifier left out a Strong Fishing Pole's +5 (reported 75 with a +75 lure); Mastercraft's code notes
  record a +25 pole that WAS included. So never add the pole blindly: it is added only when
  (modifier - lure) < pole bonus. Pole and lure values come from the item/worn tooltips, with
  Gear.lua and classic lure enchant IDs (263-266, unverified) as fallback. Known gap: fishing food
  or gear worth at least the pole's bonus hides a missing pole. Not confirmed in the live client yet.
- **Policy guard:** `tests/run.js` fails if addon code calls message/cast/binding/AH-action APIs.
- **AH cut toggle:** only on the Settings tab and Options page (owner moved it off the Session tab).
- **Loot:** `LOOT_READY` and `LOOT_OPENED` both fire; a `handled` flag dedupes per
  loot window, reset on `LOOT_CLOSED`. Only `IsFishingLoot()` windows count.
  Coins come from the `GetMoney()` delta between ready and closed.
- **Active time:** the gap between catches counts only if <= idle timeout
  (default 300 s); the first catch after a break adds a 15 s estimate. Rates
  (per minute / hour / custom N minutes) = value / active seconds x unit.
- **Price updates:** `Pricing.HookSources()` registers `Auctionator.API.v1.RegisterForDBUpdate`
  (fires after full scans AND processed AH searches; verified in Auctionator 347 source)
  at login and on `ADDON_LOADED` Auctionator; `AUCTION_HOUSE_CLOSED` refreshes as TSM fallback.
  Chat message max once per AH visit. Title bar: Refresh prices button + `Pricing.ShortStatus()`.
  Auctionator 347's TOC lists interface 16001 too (independent confirmation).
- **Prices shown vs counted:** `Pricing.GetDetail(id)` -> `market` (AH price exactly as Auctionator's
  `m` = last seen minimum buyout per unit) and `value` (market minus 5% AH cut when `applyAHCut`,
  floored). Catch log shows `market` each and `value` totals; gold/hour uses `value`. Owner once
  reported "wrong prices": it was the unlabelled 5% cut (verified against their Auctionator DB).
  Auctionator saves prices CBOR-encoded per realm in `AUCTIONATOR_PRICE_DATABASE`.
- **Spots:** estimate = sum(share x price) + junk, x catchesPerHour. Day/night
  entries (18:00-06:00 = night, game time) and seasons (Apr-Sep summer) filter
  loot. After `minLearnCatches` (40) in a zone, YOUR data replaces the estimate,
  and zones not in the seed data (new Forever zones) are ranked automatically.
  A zone with your own data is always `canFish` (fix in 1.0.1).
- **For me tab** (`R.ForSkill`): top 3 `canFish` spots; next goal = locked spot paying more than
  your best, closest `minSkill` first; `R.BoostFor(gap)` suggests a lure for gaps <= 100.
- **Micro maps** roll up to their parent zone in `C.GetPlayerMap`; dungeon maps don't.
- **Version notice:** if the client interface is newer than TESTED_INTERFACE, a one-time chat notice.

## Data caveats (not verified in game yet)
- Fish item IDs were verified against Wowhead Classic (27 items). Forever may change some.
- Seed `mapID`s are Classic uiMapIDs (Azshara 1447, Feralas 1444, ...). If Forever
  uses different IDs, names fall back to English and learned data still works.
- `minSkill`, loot shares and catchesPerHour are vanilla-based estimates.
- Whole addon has NOT been loaded in the real client yet; only the mocks below.

## Workflows
```bash
npm test                       # 22 Lua scenario tests (Fengari + tests/wowmock.lua)
npm run test:installer         # 9 installer tests with fake WoW folders (PowerShell 5.1)
python tools/release.py bump --interface 16002 --client 1.60.2   # new client patch
python tools/release.py data --note "what changed"               # after editing Data/*.lua
python tools/release.py package --version X.Y.Z                  # dist/ addon zip + windows installer zip
```
Release: update `CHANGELOG.md` (move Unreleased into `## X.Y.Z (date)`), run both
test suites, commit, `git tag vX.Y.Z`, `git push origin main vX.Y.Z`. The
Release workflow then runs tests, the BigWigs packager (GitHub Release + CurseForge
once configured) and attaches the Windows installer. Check both release zips after.
CurseForge auto-upload is not set up: needs `## X-Curse-Project-ID:` in the TOC and
a `CF_API_KEY` repo secret.

When Blizzard renames an API: fix `Core/Compat.lua` AND the matching fake in
`tests/wowmock.lua`, then `npm test`. When saved-variable layout changes: bump
`DB_DEFAULTS.schema` and add a `MIGRATIONS[n]` function in `Core/Init.lua`.

## Installer (tools/installer)
`Install-FishingCoach.cmd` -> `install.ps1` (PowerShell 5.1 compatible: no `??`, no ternary).
Search order: registry (Blizzard + Uninstall keys), Battle.net `product.db` path
strings, common folders on fixed drives, optional deep scan (depth 3, asks first).
Flavors `_forever_` > `_forever_beta_` > `_forever_ptr_`. Only ever deletes a
`Fishing Coach` folder that contains `FishingCoach.toc`. Options: `-ListOnly -Path -Uninstall
-DeepScan -Yes` (+ `-SearchRoot -NoDefaultSearch` for tests). On the owner's PC it
finds `D:\Games\World of Warcraft\_forever_`.
Repo mode copies only TOC-listed files + LICENSE; bundle mode copies `.\Fishing Coach\`.

## Gotchas already hit
- Textures: WoW reliably loads TGA/BLP (power-of-two sizes), referenced without extension.
  `tests/run.js` fails if a referenced `Interface\AddOns\FishingCoach\...` texture is missing.
  The installer copies `Media/` in repo mode (it is not listed in the TOC).
  New files (TOC entries or textures) need a full client restart, not `/reload`.
- Workflow `GITHUB_TOKEN` is read-only by default: release.yml needs
  `permissions: contents: write` (v1.0.0 release failed with 403, then created manually).
  A tag run uses the workflow file *from the tagged commit*.
- BigWigs packager leaves `.release/` in the CI checkout: `release.py` skips all
  hidden top-level folders (v1.0.1 installer asset was rebuilt and replaced).
- Packager stamps the version as the tag (`v1.0.1`); `release.py` stamps `1.0.1`.
- Fengari is Lua 5.3 (WoW is 5.1): stay in the common subset; the mock adds
  `math.atan2`, `unpack`, etc. Syntax is also checked as 5.1 with luaparse.
- Mock frames: any CamelCase method is a no-op; lowercase fields are nil. Keep
  addon fields lowercase and methods CamelCase so this stays true.
- Windows PowerShell 5.1 turns native stderr into exceptions under
  `$ErrorActionPreference='Stop'`: the installer test runner sets `Continue`.
- `.gitattributes`: LF everywhere except `*.cmd` / `*.ps1` (CRLF).
- Packaging ignores: `.pkgmeta` AND `PACKAGE_IGNORE` in `tools/release.py`; update both.
- Commits use the owner's GitHub no-reply identity (repo-local git config); don't
  put personal email addresses in files.

## CurseForge page assets
`docs/curseforge/`: `description.md` (page text, Markdown), `project-settings.md`
(form values + post-approval steps), `logo.svg` / `logo.png` (original 400x400
design, no Blizzard art), `screenshots/*.png` (1280x720). Screenshots are a
labelled MOCKUP rendered by `python tools/curseforge/make_screenshots.py`
(headless Edge/Chrome, icons from the Wowhead CDN); replace them with real
in-game screenshots when available. They don't show the For me / How to use tabs, the HUD close button or the 560 px width yet. Re-render the logo with headless Edge
(`--screenshot --window-size=400,400` on an HTML page embedding logo.svg).
`docs/` is excluded from addon zips (`.pkgmeta` + `PACKAGE_IGNORE`).

## Status and next steps (handoff, updated 2026-11-17)

Start here when resuming. Generic WoW: Forever addon know-how (for new addons too) lives in
`E:\ClaudeWork\CLAUDE.md` (the "WoW: Forever addon playbook").

### Where things stand
- **Released v1.2.0 on 2027-01-01** (in-game new-version notice via guild/group): GitHub zips
  verified; CurseForge file was Under Review. v1.1.1 (pole bonus fix, issue #1) was approved there
  within about 15 minutes. Public page: https://www.curseforge.com/wow/addons/fishing-coach
- The version exchange hasn't been seen between two real players yet (dev copies don't take part).
- CurseForge description edits: the editor is rich text even in Markdown mode. Filling the whole
  text at once squashes it into one paragraph; replace single lines (triple-click, type) and check
  before Save. Keep `docs/curseforge/description.md` in step.
- Issue #1 was answered and left open, waiting for the player to confirm in game.
- **Released v1.1.0 on 2026-11-17** (tag `v1.1.0`): GitHub release
  https://github.com/ForzaTM/FishingCoach/releases/tag/v1.1.0 (addon zip + Windows installer,
  both verified) and uploaded to CurseForge.
- **CurseForge project "Fishing Coach", ID 1812968**
  (https://authors.curseforge.com/#/projects/1812968). MIT, 3rd-party distribution allowed,
  comments off. File `v1.1.0-forever` uploaded as Release, game version **1.60.1** detected
  automatically. Project + file were **awaiting moderation** at the end of 2026-11-17; check the
  Files tab status next time (Processing -> Approved). Owner was advised to add real
  screenshots (Media tab) and consider enabling comments.
- `main` is clean and pushed, CI green. Tests: `npm test` (32 Lua scenarios),
  `npm run test:installer` (10 PowerShell).
- Local folder: `E:\ClaudeWork\FishingCoach` (renamed from ReelGold on 2026-11-17).
- Installed in the owner's game (`D:\Games\World of Warcraft\_forever_\Interface\AddOns\FishingCoach`).
- Not yet checked in game by the owner: map X on Forever maps, gear highlights + alts,
  How to use first launch, "How to use" tab label width at 560 px, renamed addon/migration.

### Releasing an update (the normal loop)
1. Make the change; add tests in `tests/scenarios.lua` (fake API in `tests/wowmock.lua`).
2. `npm test` and `npm run test:installer`.
3. Add a line under `## Unreleased` in CHANGELOG.md.
4. When the owner wants a release: move Unreleased into `## X.Y.Z (date)`, commit, push,
   **ask the owner**, then `git tag vX.Y.Z && git push origin vX.Y.Z`.
5. Watch: `gh run list --repo ForzaTM/FishingCoach --workflow release.yml --limit 1`,
   `gh run watch <id> --exit-status`, check the log for "Uploading ... Success!" and the
   game version, then verify both GitHub zips (no `.release/`, tests/, tools/, docs/).
6. Reinstall locally: `powershell -NoProfile -ExecutionPolicy Bypass -File tools/installer/install.ps1 -Path "D:\Games\World of Warcraft" -Yes`.
   Tag names containing `beta`/`alpha` publish as Beta/Alpha on CurseForge.

### When WoW: Forever gets a new patch
1. Owner runs in game: `/dump select(4, GetBuildInfo())` (interface) and notes the client
   version shown at login (e.g. 1.61.0). Cross-check: Auctionator's TOC `## Interface:` list.
2. `python tools/release.py bump --interface <n> --client <x.y.z>` (TOC + Data/GameVersion.lua
   + CHANGELOG line).
3. Read the patch's API notes (warcraft.wiki.gg "Patch <x>/API changes"); fix renamed APIs in
   `Core/Compat.lua` AND `tests/wowmock.lua`; `npm test`.
4. If fishing content changed: edit `Data/*.lua`, then
   `python tools/release.py data --note "..."` (bumps DATA_VERSION; players see a notice).
5. Release as above. CurseForge needs to know the new game version; if the upload log
   says the version is unknown, the owner picks it in the CurseForge file form.
6. Players on the new client see the in-window "WoW: Forever was updated" banner until
   they update (shown when client interface > TESTED_INTERFACE).

### Things that are unverified or approximate
- Seed spot coordinates (`x`, `y` in Data/Locations.lua) are approximate, from classic maps;
  only Booty Bay and Forgotten Pools were cross-checked with Forever data.
- Gloves fishing enchant ID 845 (classic); Fishing Hut blueprint source undocumented.
- Interface 16001 confirmed by Auctionator 347's TOC; client 1.60.1.

### Owner preferences
- Ask clarifying questions when unsure; confirm before anything public (tags, releases,
  repo changes beyond what was asked). Never handle API keys.
- Owner chose: version check via guild/group messages (only the version number), AH cut toggle
  lives in Settings, name "Fishing Coach", allow 3rd-party distribution.

### Tooling gotcha for Claude sessions
- Bash heredocs here can collapse `\\` to `\` and turn `\b` into a backspace character.
  Write code with backslashes using the Write/Edit tools, or `chr(92)` in Python.
- The session's own Bash shell keeps a lock on the folder it is `cd`'d into (blocked the
  folder rename until the shell left it).

### Ideas not built yet
- Browser UI preview driven by the mock (record SetPoint/SetSize/text and render it).
- Verify Forever zone skill requirements and fish in the new zones (Riverglades, Mount Hyjal,
  Shen'dralas, Zephras Isle); add seed spots once known.
- Refresh CurseForge mockup screenshots or replace with real ones (tools/curseforge/make_screenshots.py).
- Local reference pages outside the repo (not maintained):
  `E:\ClaudeWork\FishingCoach-ui-preview.html` and `E:\ClaudeWork\FishingCoach-icon-gallery.html`.
