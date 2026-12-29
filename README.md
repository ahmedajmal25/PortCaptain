# PortCaptain

**Your coding tools leave servers running. See who started each one, and stop only the right one.**

<img src="docs/switch-demo.gif" width="440" alt="Demo: one click switches from the Shop group to the Travel site group. PortCaptain lists what stops and starts, starts the three servers, and then opens an env file in VS Code.">

A native macOS menu bar app and a command, `port`. For every dev server it shows the project, folder, branch, uptime, memory and the tool that started it, such as an AI coding agent, Cursor, VS Code, Windsurf, Zed, JetBrains or a terminal.

- **Careful:** right before a stop it checks that the process is still the one you saw. It never stops macOS, Docker itself, your editor, your terminal or a running agent session.
- **Groups:** save the projects that belong together, then start or stop all of them at once, or switch from one group to another. See which branch each one is on.
- **Env files:** open the env file of any project in VS Code or Cursor, and see when a running server hasn't read your change yet.
- **Undo:** start a stopped server again with the same command, folder and settings.
- **Handles nodemon:** stops the watcher too, so the server doesn't come straight back.
- **Private:** no account, no network requests, no third-party code.

## Install

For Apple Silicon Macs with macOS 14 or later.

With [Homebrew](https://brew.sh):

```bash
brew install --cask ahmedajmal25/tap/portcaptain
```

And, if you want it, the `port` command for the terminal (not together with MacPorts, which has its own `port`):

```bash
brew install ahmedajmal25/tap/portcaptain-cli
```

Without Homebrew: **[download PortCaptain.zip](https://github.com/ahmedajmal25/PortCaptain/releases/latest/download/PortCaptain.zip)**, open the zip and move PortCaptain to your Applications folder.

Then, either way:

1. Open PortCaptain. macOS says it can't check the app, because it isn't notarized by Apple (that needs a paid developer account). Close the message.
2. Go to System Settings > Privacy & Security, scroll down and click **Open Anyway**. This is needed once per version.
3. Click the PortCaptain icon in the menu bar.

Without Homebrew, the `port` command is a [separate download](https://github.com/ahmedajmal25/PortCaptain/releases/latest). If you'd rather not trust a download, build both yourself:

## Build it yourself

Needs macOS 14 or later on Apple Silicon and the Command Line Tools (`xcode-select --install`). Xcode is not needed.

```bash
git clone https://github.com/ahmedajmal25/PortCaptain.git
cd PortCaptain
make install
```

This puts the app in `/Applications` and `port` in `~/.local/bin`, then opens the app. It stops if a different `port` command exists. `make` only builds. If your shell does not find `port`, add `~/.local/bin` to your `PATH`.

To update, run `git pull` and `make install` in the same folder. With Homebrew, run `brew update` and `brew upgrade`.

Launch at login: gear menu in the app.

If you installed with Homebrew, remove it with `brew uninstall --zap --cask portcaptain` and `brew uninstall portcaptain-cli`. Otherwise, turn off "Launch at login", quit the app, and move these to the Trash: `/Applications/PortCaptain.app`, `~/.local/bin/port`, `~/Library/Application Support/PortCaptain` and `~/Library/Logs/PortCaptain`.

## App

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tab-running-dark.png">
  <img src="docs/tab-running-light.png" width="440" alt="The Running tab: dev servers grouped by project, each with its port, uptime, branch, folder, the tool that started it, and memory use">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tab-groups-dark.png">
  <img src="docs/tab-groups-light.png" width="440" alt="The Groups tab: two saved groups with Start, Stop, Switch and Env, and each server with its port, name and branch">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/env-list-dark.png">
  <img src="docs/env-list-light.png" width="440" alt="The env files of a group: each project with a button for its env file">
</picture>

- The "Running" tab lists the servers that run now, the "Groups" tab your saved groups. The app remembers which one you used last. A search always looks through the running servers.
- Both tabs show the branch each project is on, for groups also while nothing runs.
- "New group" saves projects that belong together. Tick them in a folder, or take the servers that run now. Ports come from each project's start command or `.env` file and can be changed.
- "Start" runs what isn't running yet and stops nothing. "Switch" stops the other groups first, after showing the full list. A server that both groups have keeps running, and so do databases and servers in no group.
- If a server of a group fails, the app shows its last output, and the others keep running. A port used by something else is reported, never taken.
- "Env" on a group lists the env files of its projects, also while nothing runs. A click opens the project with that file in VS Code (or Cursor, or your text editor). An opened row has the same button.
- If an env file changed after a server started, its row says so and offers a restart. Next.js and Vite reload the file themselves, so they are left out.
- The stop button on a row stops that server. "Stop project" stops all servers of a project.
- "Recently stopped" lists what you stopped here, with a button to start it again. "Restart" in an opened row does both.
- "Kill all" stops every dev server. It lists them first and asks. Databases and Docker containers keep running.
- If a watcher such as nodemon would start a server again, the app offers to stop it too.
- The arrow on a row shows the process, PID, start time, full command and folder.
- "Find and copy" copies the next free port.
- Right-click a row for more, such as copying its address.
- The gear menu can turn on a shortcut, ⌥⌘P, that opens the list from anywhere.

## Command

| Command | Does |
| --- | --- |
| `port list` | dev servers with their projects (`--all` adds system processes and apps) |
| `port 3000` | what is on port 3000 |
| `port free 3000` | nearest free port, starting at 3000 |
| `port kill 3000` | shows the project, asks, then stops it |

`list`, lookup and `free` accept `--json`. `port kill` refuses to run without an interactive terminal.

| Exit code | Meaning |
| --- | --- |
| 0 | done |
| 1 | error |
| 2 | wrong usage |
| 3 | port is free, nothing to show or stop |
| 4 | in use but owner not visible, or port can't be tested |
| 5 | refused: protected, changed since shown, or no terminal |
| 6 | cancelled |
| 7 | still running |
| 8 | port still or again in use after the stop |

## Good to know

- **Started by** comes from the parent processes, or from markers the tool leaves in the server's environment (such as `TERM_PROGRAM` with the app's bundle ID). Without clear evidence it says Unknown. No marker is known for Grok, so Grok servers are recognised only while Grok is still a parent process.
- Origins are saved in `~/Library/Application Support/PortCaptain/origins.json` with PID and start time, never with other environment values. The app must be running to catch a server before its session closes.
- Groups are saved in `~/Library/Application Support/PortCaptain/groups.json`, readable only by you: names, folders, ports, commands and the settings you type in. Don't put passwords there; keep them in the project's `.env` file, from which PortCaptain reads only the port.
- For the env buttons and the restart hint PortCaptain looks only at file names and dates. It never shows, copies or saves what is in the files.
- A group starts its servers with the environment of a new terminal window and the port in `PORT`. Commands run directly, not in a shell, so put something like `a && b` in a script.
- Starting a server again repeats the original command with its environment. Both are kept in memory only and forgotten when the app quits. Its output goes to `~/Library/Logs/PortCaptain`. If the command isn't fully visible, for example because one command runs several servers, the app restarts only the part it is sure about, or says that it can't.
- "Stop project" covers the project's servers, not databases. In a monorepo it covers all packages of the repo.
- Ports below 1024 can't be tested without admin rights.
- The app has no Apple developer signature. After an update or a rebuild macOS may ask again for access to folders such as Documents.
- The full command of a server is shown as is, including any password passed as an argument.

## Development

`Sources/PortCore` is the shared module, `Sources/port` the command, `Sources/PortCaptain` the app.

- `make test`: unit tests
- `make live-test`, `make app-test` and `make group-test`: start and stop throwaway servers of their own in temp folders
- `make demo`: the animation above (needs Python with Pillow)
- `make icon`: the app icon, drawn from the logo in `Logo.swift`
- `make dist`: the files for a release, in `build/dist`
- `make snapshots`: pictures of the app in `build/snapshots`

The Makefile calls `swiftc` directly and prefers the macOS 26 SDK, because the macOS 27 SDK needs a SwiftUI plugin that ships only with Xcode. Set another one with `make SDK=/path/to.sdk`.

## License

[MIT](LICENSE)
