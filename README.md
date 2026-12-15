# Edit

A personal macOS text editor in Swift and AppKit.

## Build and run

Requires macOS 27 and Apple Command Line Tools with the macOS 27 SDK and Swift 6.4. Build and run from Terminal.

| Command | Result |
| --- | --- |
| `./script/build` | Build and sign `.build/app/debug/Edit.app`. |
| `./script/build release` | Build and sign `.build/app/release/Edit.app`. |
| `./script/build release --background` | Prepare the regular release for a later install and return immediately. |
| `./script/run [path ...]` | Build and open the development app. Pass paths to open files or folders, or start new named buffers. |
| `./script/check` | Check editing and file-session recovery and render the result in a separate, non-activating test app. |
| `./script/check --only editor\|inline-diff [screenshot-path]` | Run one set of native checks and optionally save a PNG. |
| `./script/install` | Follow the log of a matching release build in this checkout and install its result. Otherwise reuse the signed release cache or build it. Installs to `~/Applications` with the `edit [path ...]` launcher in `/opt/homebrew/bin`. Pass an application directory or set `EDIT_BIN_DIRECTORY` to change those destinations. |

The first build downloads the pinned SwiftTerm package and its dependencies. The app build reuses the package checkouts, build products, and SDK modules under `.local/swift-sdk` even when `.build` is recreated.

When Edit is already running, `edit` and `./script/run` bring an open file or worktree to its window. A file inside an open worktree opens there. A different project or an unrelated file uses an empty or new window. Pass `-n` (`--new-window`) for a new window or `-r` (`--reuse-window`) to use the active window explicitly. Use `--` before a filename that matches a flag.
