## v2.0.1

- Item tooltips show at most three guild crafters, then how many more there are. The **Recipes** tab still lists everyone.

## v2.0.0

**Recipes tab**

- A new **Recipes** tab lists the recipes of each crafting profession, with AtlasLoot's categories on the right and a search box. It includes the newer WoW Forever recipes, such as the four Flasks of Natural.
- Recipes show the item they make. Those that nobody in your guild knows are grey. Hover one to see the item and who can craft it, click it for its materials, and right-click it to search all guilds.
- Item tooltips, for example on a potion in your bags, name your guild's crafters.

**Stats tab**

- Guild statistics are back: quests, kills, dungeons, raids, auctions and peak gold, the hall of shame for deaths, the level race, and boss kills for 22 dungeon and raid bosses.
- A crown marks the leader of each column, and the bottom row shows the guild total.
- Sharing is on by default, for each character. Use `/tc share off` to stop. Guildmates need this version before their numbers show.

**Other**

- The addon tells you once per session when somebody runs a newer version than yours. Versions before 2.0.0 don't have this notice.
- The craft search merges duplicates from players on v1.4.0, and your own name shows as online.
- ThreeCrownsGuild is now licensed under GPL v2. The recipe data comes from AtlasLootClassic by sliccer.

## v1.5.0

- Fixes crafters shown twice in the craft search, for example "Majkah" and "Majkah Hawks". Recipe lists saved under first names are cleared once. Your own list is kept, and guildmates' lists come back within a minute of login.
- In the **Who can craft it?** window, hover a recipe to see its materials. Click it to open its link, or shift-click it to put the link in chat. The chat summary links the recipe too.
- Click a crafter's name to see their whole profession. Shift-click puts their profession link in chat. This works for both guilds once the crafter has opened their profession window with this version.

## v1.4.0

- Craft search: `/tcgcraft <item>`, or the new **Who can craft...** box in the window, asks every guild who can craft an item. Shift-click an item to search for it. A window lists the crafters, green when they're online, and a summary appears in chat.
- When you open a profession window, the addon shares your recipes with guildmates who run it. Offline crafters are found while someone from their guild is online. `/tc recipes` shows the lists you have. Craft search needs WoW Forever.
- New setting, on by default: **Leave the shared channels unticked in chat**. The addon no longer ticks the channels again, so you can untick them once and keep their lines out of sight during boss fights.
- The channels are hidden from the start of a session, also before Guild Info loads.
- The channel from Guild Info is now called the main channel, and `Threecrownsgchat2` the backup.

## v1.3.4

- When a rejoin does not make the shared channel active, the next rejoin waits longer: 1, 2, 4, and at most 5 minutes. Other players no longer see you leave and join every minute.

## v1.3.3

- The catch-up after a chat lock now asks up to three players, players outside your group first, and merges their answers.
- Missed lines show oldest first, with the time each was written.

## v1.3.2

- Fixes the repeating Lua error "attempted to iterate a table that cannot be accessed while tainted".
- To fix it, the addon no longer changes your chat windows. Coded channel lines can show up again in battlegrounds and on clients that ignore the chat filters.

## v1.3.1

- Hides the lines and join and leave notices of the shared channels in your chat windows, also on clients that ignore the game's chat filters.
- In a battleground or arena the game hides chat text from addons. The shared channels now leave your chat windows there and return afterwards.
- After the game locks chat for 30 seconds or more, the addon asks one player with this version what you missed and shows up to 20 of their lines, marked as missed.
- Adds `/tc blocked` to show what the game hides from the addon. Join messages show only with the Show debug text setting.

## v1.3.0

- Chat now uses two channels: a built-in main channel (`Threecrownsgchat2`) and the channel from Guild Info as the backup. Older versions keep working on the backup channel.
- Fixes joining the channel on WoW Forever. The addon joins like the game's own `/join`, keeps the channel in a chat window so `/<number>` works, and rejoins an inactive channel.
- Failed joins back off instead of repeating every 10 seconds. A Join button appears when the game ignores an automatic join.
- Hides join and leave notices of the shared channels.
- Adds the Show debug text setting (off by default), `/tc trace`, and `/tc versions`. The addon version is now part of the online status.

## v1.2.0

- ThreeCrownsGuild now has shared chat, the chat window with the member list, and LFM only.
- Removes stats, deaths, level race, and map dots.
