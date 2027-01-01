# Fine

English · [한국어](README.ko.md) · [日本語](README.ja.md) · [中文](README.zh.md)

Fine puts your coding conversations in one Mac sidebar. Open a review in Codex, then switch back to the change in Claude Code.

![The sidebar lists two conversations. Fix token expiry is selected, with the corresponding diff open in Claude Code.](media/sidebar.png)

Each tab runs the actual CLI: Claude Code, Codex, OpenCode, omp or Antigravity (`agy`). Fine uses the accounts and history those tools already have. There's no separate Fine sign-in.

## Install

**Apple Silicon · macOS 26 or later.** Install and sign in to the agent CLIs you want to use. Fine looks for them at launch.

- **Fine with managed sessions:** [Install seol](https://github.com/oesoll/seol#install) for the prebuilt app, the `fine` command and the session layer.
- **Fine on its own:** Build the app and CLI with Xcode and the macOS 26 SDK. The first build downloads the terminal engine (about 35 MB).

```sh
git clone https://github.com/oesoll/Fine.git
cd Fine
./scripts/package-app.sh release
ditto .build/Fine.app /Applications/Fine.app
mkdir -p ~/.local/bin
install -m 755 .build/release/fine-cli ~/.local/bin/fine
```

With either installation, make sure `~/.local/bin` is on your `PATH`, then run:

```sh
open -a Fine
fine doctor
```

`fine doctor` lists missing tools and how to add them. If you install another agent, reopen Fine to refresh the list.

## Start a conversation

**Before you start:** Fine launches agents in automatic approval modes. For Claude Code and `agy` it skips permission prompts; for Codex it bypasses approvals and the sandbox. To choose your own launch options, open a plain shell instead.

- **New conversation:** Click **새 대화** in the sidebar, choose the agent and model, and type your question.
- **Plain shell:** Hold **새 대화**, click the terminal chip below the composer or run `fine shell`. The shell starts in your home directory.
- **Find a conversation:** Press **⌘F** on the home screen or run `fine find token expiry`. Fine sends your description and excerpts from recent conversations to Haiku through Claude Code to pick a match. Select a tab directly if you don't want to use model search.

## What happens when you close Fine?

On its own, Fine starts agents directly. You can reopen conversations from saved history where the agent supports it. Quitting the app doesn't keep those terminal processes running.

Fine detects [seol](https://github.com/oesoll/seol) when installed. For tabs managed by seol:

| Action | Result |
| --- | --- |
| Quit Fine and reopen it | Fine reconnects to running sessions, including shells and their programs. |
| Close a Fine tab | Fine stops that session. Closing an agent pane in [SpaceManager](https://github.com/oesoll/SpaceManager) only removes the view. |
| Restart the Mac | Processes end. Fine can open a new shell and resume a Claude Code, Codex or `agy` conversation it identified there. Other shell commands don't resume. |

## Settings and commands

Fine uses the `fine` command instead of a settings window.

```sh
fine tabs                     # open tabs across windows
fine appearance dark          # switch immediately; also light or system
fine models --harness claude  # available models and effort levels
fine find token expiry        # reopen a recent conversation via Haiku
```

Automatic model and effort selection uses a local System One server at `127.0.0.1:8009`. Without it, Fine falls back to your previous settings. The [setup skill](skills/fine-setup/SKILL.md) covers configuration and diagnostics for a coding agent.

## Credits

Fine and SpaceManager use [GhosttyTerminal](https://github.com/oesoll/GhosttyTerminal) to draw their terminals with [libghostty](https://github.com/ghostty-org/ghostty). Home scenes are from [ascii.rest](https://github.com/bas3line/ascii) by bas3line. Agent icons include marks from [Lobe Icons](https://github.com/lobehub/lobe-icons).

[MIT License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)

[More tools by SEOL](https://github.com/oesoll)
