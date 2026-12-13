# ThreeCrownsGuild

Shared chat and LFM (looking for more) across several guilds on the same realm.
Supports WoW Forever (Interface `16xxx`) and TBC Anniversary (`20xxx`).

## Installation

Copy the folder to `Interface\AddOns\ThreeCrownsGuild`. The folder name must match the `.toc` file.

## Setup

An officer adds the same lines to **Guild Info** in every participating guild:

```text
TCGc:channelname:password
TCGp:Guild One:G1
TCGp:Guild Two:G2
```

Include one `TCGp` line per guild, including your own. A single guild needs only its own line.

The addon uses two channels with the same password: the main channel from the `TCGc` line, which older versions also use, and a built-in backup channel, `Threecrownsgchat2`. It sends on both and listens on both, and shows each message once. If one channel stops working, the other still carries chat. Run `/tc status` to see which channels you are in.

## Commands

| Command | Action |
|---|---|
| `/tcg` | Open or close the window |
| `/tcg text` | Send a message to all connected guilds |
| `/tcg settings` | Open the settings tab |
| `/tc lfm` | Open the LFM dialog |
| `/tcg help` | Show all chat commands |
| `/tcgcraft <item>` | Ask every guild who can craft an item. You can shift-click the item |
| `/tc recipes` | Show your recipe lists and the ones your guildmates shared |

## Craft search

When you open a profession window, the addon saves the recipes you know and shares them with
guildmates who run the addon. To find a crafter, use `/tcgcraft <item>` or the **Who can craft...**
box in the window. Every player with the addon answers from the lists they hold, so offline
crafters are found while someone from their guild is online. Craft search needs WoW Forever.

## Publishing to GitHub and CurseForge

GitHub Actions checks the Lua code on pushes and pull requests. A version tag such as `v0.1.0`
builds a ZIP containing the `ThreeCrownsGuild` folder, sets the addon version from the tag,
and publishes a GitHub Release. Test files and workflows are excluded from the ZIP.
Packaging uses the [BigWigs packager](https://github.com/BigWigsMods/packager).

To enable CurseForge uploads, complete this setup once:

1. Create a World of Warcraft project in [CurseForge Authors](https://authors.curseforge.com/).
2. Open the GitHub repository's **Settings → Secrets and variables → Actions**.
3. Set the repository variable `CF_PROJECT_ID` to your project's numeric ID.
4. Create a [CurseForge upload API token](https://www.curseforge.com/account/api-tokens)
   and save it as the repository secret `CF_API_KEY`. Never put the token in the source code.

Without `CF_PROJECT_ID`, only the GitHub release is published, and the workflow reports a warning.
If a project ID is configured, an API token is also required. CurseForge may need to approve
both the project and uploaded files before they become available.

To publish a new version from the project folder, use a new version number each time. First, describe
the changes in `CHANGELOG.md`, which is shown on GitHub and CurseForge:

```sh
git add .
git commit -m "Prepare release v0.1.1"
git push origin main
git tag -a v0.1.1 -m "Release v0.1.1"
git push origin v0.1.1
```

A regular push updates the code on GitHub. Pushing a version tag starts automatic publishing
to CurseForge when the settings above are configured.

