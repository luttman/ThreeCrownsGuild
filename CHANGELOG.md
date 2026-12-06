## v1.3.0

- Chat now uses two channels: a built-in main channel (`Threecrownsgchat2`) and the channel from Guild Info as the backup. Older versions keep working on the backup channel.
- Fixes joining the channel on WoW Forever. The addon joins like the game's own `/join`, keeps the channel in a chat window so `/<number>` works, and rejoins an inactive channel.
- Failed joins back off instead of repeating every 10 seconds. A Join button appears when the game ignores an automatic join.
- Hides join and leave notices of the shared channels.
- Adds the Show debug text setting (off by default), `/tc trace`, and `/tc versions`. The addon version is now part of the online status.

## v1.2.0

- ThreeCrownsGuild now has shared chat, the chat window with the member list, and LFM only.
- Removes stats, deaths, level race, and map dots.
