# PortPilot

Shows what runs on each port of this Mac and stops only the server you pick. A menu bar app and a command, `port`, share the same code.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/portpilot-dark.png">
  <img src="docs/portpilot-light.png" width="440" alt="The PortPilot window: dev servers grouped by project, each with its port, uptime, branch, folder, the tool that started it, and memory use">
</picture>

## Download and install

Needs macOS 14 or later on Apple Silicon and the Command Line Tools (`xcode-select --install`). Xcode is not needed.

```bash
git clone https://github.com/ahmedajmal25/PortPilot.git
cd PortPilot
make install
```

This puts the app in `/Applications` and `port` in `~/.local/bin`, then opens the app. It stops if a different `port` command exists. `make` only builds. If your shell does not find `port`, add `~/.local/bin` to your `PATH`.

To update, run `git pull` and `make install` in the same folder.

Launch at login: gear menu in the app.

To remove PortPilot, turn off "Launch at login", quit the app, and move these to the Trash: `/Applications/PortPilot.app`, `~/.local/bin/port` and `~/Library/Application Support/PortPilot`.

## App

- The stop button on a row stops that server. "Stop project" stops all servers of a project.
- "Kill all" stops every dev server. It lists them first and asks. Databases and Docker containers keep running.
- If a watcher such as nodemon would start a server again, the app offers to stop it too.
- The arrow on a row shows the process, PID, start time, full command and folder.
- "Find and copy" copies the next free port.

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
- Origins are saved in `~/Library/Application Support/PortPilot/origins.json` with PID and start time, never with other environment values. The app must be running to catch a server before its session closes.
- "Stop project" covers the project's servers, not databases. In a monorepo it covers all packages of the repo.
- Ports below 1024 can't be tested without admin rights.
- The app is signed for this Mac only. After a rebuild macOS may ask again for access to folders such as Documents.
- The full command of a server is shown as is, including any password passed as an argument.

## Development

`Sources/PortCore` is the shared module, `Sources/port` the command, `Sources/PortPilot` the app.

- `make test`: unit tests
- `make live-test` and `make app-test`: stop throwaway servers they start themselves in temp folders
- `make snapshots`: pictures of the app in `build/snapshots`

The Makefile calls `swiftc` directly and prefers the macOS 26 SDK, because the macOS 27 SDK needs a SwiftUI plugin that ships only with Xcode. Set another one with `make SDK=/path/to.sdk`.

## License

[MIT](LICENSE)
