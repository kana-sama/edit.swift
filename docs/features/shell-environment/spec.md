# Shell environment

When launched from Spotlight, Finder, or the Dock, Edit reads the user's exported environment once in the background. With zsh it starts an interactive login shell in the home directory so both `~/.zprofile` and `~/.zshrc` take effect. Use `SHELL` when set and otherwise use the account's shell. Edit recognizes the same shell-specific invocation modes as VS Code. Startup files can use `EDIT_RESOLVING_ENVIRONMENT=1` or the compatible `VSCODE_RESOLVING_ENVIRONMENT=1` to skip terminal-only work during this request. [VS Code implementation](https://github.com/microsoft/vscode/blob/main/src/vs/platform/shell/node/shellEnv.ts)

Language servers, Zig tests, Jujutsu and integrated terminals share the first launch's environment across windows and projects. Use its PATH to find a tool and pass its exports when starting the tool or querying its toolchain. Terminals retain their own working directory, terminal variables, and normal shell startup. Restart Edit to reload the captured exports. [VS Code terminal environment](https://code.visualstudio.com/docs/terminal/advanced#_process-environment)

A fresh launch with `edit`, `./script/run`, or the bundle executable uses the caller's exports directly. Opening more files through the launcher keeps the running editor's environment. The launch flags `--force-user-env` and `--force-disable-user-env` request or bypass shell resolution at startup. The disable flag takes precedence. Use `--` to open a file named like a flag.

The editor opens while the shell starts. Concurrent requests share one capture. A failure displays one warning and tools use the inherited environment for this session. The timeout defaults to 10 seconds. Set the application preference `application.shellEnvironmentResolutionTimeout` to a number of seconds from 1 to 120. For example, run `defaults write dev.edit-swift.Edit application.shellEnvironmentResolutionTimeout -int 30` and restart. To give integrated terminals a minimal launch environment, use `defaults write dev.edit-swift.Edit terminal.integrated.inheritEnv -bool false`. [VS Code shell environment FAQ](https://code.visualstudio.com/docs/supporting/faq#_resolving-shell-environment-fails)

## Acceptance

- Launch through Launch Services with a tool directory and a multiline export set only in a disposable zshrc. Start a tool through Edit and verify that it sees the login and interactive exports. Shell banners and logout messages may contain arbitrary text.
- Request the environment concurrently, open another window, and start another tool. Observe one environment capture. Start fresh through the CLI with a terminal-only export and verify the tool inherits it.
- Make shell startup fail or hang. The editor stays usable and tools use the inherited environment. Restore the shell configuration and relaunch to recover.
