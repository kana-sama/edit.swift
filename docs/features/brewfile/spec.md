# Manage packages from a Brewfile

Opening an editable `Brewfile` or `.Brewfile` in Ruby mode connects the current text to the packages on this Mac. Keep the existing Ruby highlighting, editing and comment commands. Other Ruby files and historical revisions have no package actions.

## Reading and changing state

Hover over a top-level declaration method for an example, common options and a link to the [Homebrew Bundle guide](https://docs.brew.sh/Brew-Bundle-and-Brewfile). This works locally with language servers and syntax colors off.

For `brew`, `cask`, `cargo`, `npm` and `uv`, put a clickable status after the code on the method's visual row. Show Installed, Outdated or Not installed. Include installed and available versions when Homebrew supplies them. A missing entry covers both a previous uninstall and a package never installed here. While discovery is pending, show Checking. Failure to read a manager produces Unavailable. If only an update check fails, retain the installed inventory and surface the error at the end of the document.

Click the status or use the line's context menu to install a missing package, upgrade an outdated package, uninstall an installed package or remove the declaration from the buffer. Keep the menu available if the lens cannot fit beside wrapped text. Leave wrapping, line heights, gutter positions and the document title unchanged.

After the last line, including in an empty file or a file without a final newline, show insertion lenses grouped by manager. Offer individual packages, a group and all unlisted packages. Include only requested Homebrew formulae, keep qualified tap names, match aliases, and keep npm scopes and supported Cargo and uv options. Insertion uses the buffer's line endings. Insertion and removal are ordinary undoable text edits. Removing a declaration preserves a trailing comment. A commented declaration is inactive.

Offer batch install and upgrade for applicable rows, and individual or batch uninstall for extras. **Every system change requires confirmation** listing the selected packages. Cancel leaves both states unchanged. Execute only the selected operation and keep the text intact. Never run a global cleanup, force an uninstall or zap cask data. Show progress, refresh after completion including partial failure, and make errors inspectable. Use Refresh after external changes. Returning to a Brewfile refreshes a snapshot older than 30 seconds. All windows share inventory and one operation at a time.

## Discovery and execution

Use the current incremental Ruby tree to identify complete top-level calls. Ignore comments and strings. Retain method documentation while limiting package operations to literal names. Hide extra-package suggestions for incomplete or dynamic files, where the set of declared packages is uncertain.

Never evaluate the editor buffer. Resolve executables in the [shell environment](../shell-environment/spec.md) and run outside the opened project. Read `brew info --installed --json=v2` for formulae and casks. Query `brew bundle dump` separately for Cargo, global npm packages and uv tools. Check updates against those installed entries with `brew bundle check --verbose`. This can contact package registries. A source edit only re-evaluates the local comparison.

Use a temporary Brewfile reconstructed from validated names and supported literal service, linking, pinning, `source:` and `with:` options for Bundle checks and installs. Never copy arbitrary options, hooks or Ruby expressions to the generated file. Entries with unsupported options retain name-based status and uninstall but require manual installation. Uninstall through the corresponding manager with explicit arguments. Tested against Homebrew 7.0.21-75-g11c6f6a.

## Acceptance

Run `./script/check --only brewfile [screenshot-path]`. Use disposable package responses to exercise all five managers through native document opening, hover, CodeLens layout, insertion, Undo, cancellation, execution and refresh. Check alias and dependency handling, untrusted Ruby, partial failure, recovery, an empty dotfile and a held switch to ordinary Ruby. Confirm the old title and actions stay together while pending and disappear together on the first destination frame. Run `./script/check --only syntax` for Ruby typing in a Brewfile.
