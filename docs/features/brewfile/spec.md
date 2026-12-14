# Manage packages from a Brewfile

Opening an editable `Brewfile` or `.Brewfile` in Ruby mode connects the current text to the packages on this Mac. Keep the existing Ruby highlighting, editing and comment commands. Other Ruby files and historical revisions have no package actions.

## Reading and changing state

Hover over a top-level declaration method for an example, common options and a link to the [Homebrew Bundle guide](https://docs.brew.sh/Brew-Bundle-and-Brewfile). This works locally with language servers and syntax colors off.

For `brew`, `cask`, `cargo`, `npm` and `uv`, align clickable statuses in a common column beside the declarations. Leave space after long lines. Show a green check with the installed version, an orange up arrow with the current and available versions, or a red down arrow with Install. Use Installed or Outdated when versions are unavailable. Keep the full state in the tooltip and accessibility label. A missing entry covers both a previous uninstall and a package never installed here. While discovery is pending, show Checking. Failure to read a manager produces Unavailable. If only an update check fails, retain the installed inventory and surface the error at the end of the document.

Click the status or use the line's context menu to install a missing package, upgrade an outdated package, uninstall an installed package or remove the declaration from the buffer. Keep the menu available if the lens cannot fit beside wrapped text. Set package names in menus and version numbers in the editor's monospace face. Leave wrapping, line heights, gutter positions and the entire document header unchanged.

After the final editable row, including in an empty file or a file without a final newline, show **Installed outside Brewfile** with a count, Add all and a menu. Group suggestions by manager. Render each as a dimmed declaration with a blue plus and its version when available. Keep suggestions outside the buffer, selection and line numbering. Allow scrolling through the entire list. Hover highlights a row and reveals its action and menu. Clicking the row adds the package. Offer individual uninstall from its menu. Keep manager additions, batch actions and Refresh in the section menu. Hide the list when it is empty and retain Refresh and applicable actions at the end of the file.

A standalone commented declaration is inactive. When exactly one such literal matches a suggestion, offer Uncomment and remove just its comment prefix. Preserve indentation, quotes, supported options and trailing notes. Never activate a trailing comment, expression or ambiguous match. Append other additions at the end of the file. Apply the same rule to individual and batch additions, with one Undo per action. Include only requested Homebrew formulae, keep qualified tap names, match aliases, and keep npm scopes and supported Cargo and uv options. Insertion uses the buffer's line endings. Insertion and removal are ordinary undoable text edits. Removing a declaration preserves a trailing comment.

Offer batch install and upgrade for applicable rows, and individual or batch uninstall for extras. **Every system change requires confirmation** listing the selected packages. Cancel leaves both states unchanged. Execute only the selected operation and keep the text intact. Never run a global cleanup, force an uninstall or zap cask data. Show progress, refresh after completion including partial failure, and make errors inspectable. Use Refresh after external changes. Returning to a Brewfile refreshes a snapshot older than 30 seconds. All windows share inventory and one operation at a time.

## Discovery and execution

Use the current incremental Ruby tree to identify complete top-level calls. Exclude comments and strings from the active set. Retain method documentation while limiting package operations to literal names. Hide extra-package suggestions for incomplete or dynamic files, where the set of declared packages is uncertain.

Never evaluate the editor buffer. Resolve executables in the [shell environment](../shell-environment/spec.md) and run outside the opened project. Read `brew info --installed --json=v2` for formulae and casks. Query `brew bundle dump` separately for Cargo, global npm packages and uv tools. Check updates against those installed entries with `brew bundle check --verbose`. This can contact package registries. A source edit only re-evaluates the local comparison.

Use a temporary Brewfile reconstructed from validated names and supported literal service, linking, pinning, `source:` and `with:` options for Bundle checks and installs. Never copy arbitrary options, hooks or Ruby expressions to the generated file. Entries with unsupported options retain name-based status and uninstall but require manual installation. Uninstall through the corresponding manager with explicit arguments. Tested against Homebrew 7.0.21-75-g11c6f6a.

## Acceptance

Run `./script/check --only brewfile [screenshot-path]`. Use disposable package responses to exercise all five managers through native document opening, hover, aligned status, narrow layout, individual suggestions, mixed restoration and insertion, Undo, cancellation, execution and refresh. Check alias and dependency handling, untrusted Ruby, partial failure, recovery, an empty dotfile and a held switch to ordinary Ruby. Confirm the old title and actions stay together while pending and disappear together on the first destination frame. Run `./script/check --only syntax` for Ruby typing in a Brewfile.
