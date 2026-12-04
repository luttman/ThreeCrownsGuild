# ThreeCrownsGuild Lite

Shared chat and LFM (looking for more) across several guilds. This is the `lite` branch of
ThreeCrownsGuild, without stats, deaths, level race, and map dots.

## Installation

1. Copy this folder to `Interface\AddOns\ThreeCrownsGuildLite`.
2. Disable ThreeCrownsGuild if you have it. Don't enable both.

Lite uses the same channel messages as the full addon, so players with either one can chat together.
Settings and chat history don't carry over.

## Setup

An officer adds the same lines to **Guild Info** in every participating guild:

```text
TCGc:channelname:password
TCGp:Guild One:G1
TCGp:Guild Two:G2
```

Include one `TCGp` line per guild, including your own. A single guild needs only its own line.

## Commands

| Command | Action |
|---|---|
| `/tcg` | Open or close the window |
| `/tcg text` | Send a message to all connected guilds |
| `/tcg settings` | Open the settings tab |
| `/tc lfm` | Open the LFM dialog |
| `/tcg help` | Show all chat commands |
