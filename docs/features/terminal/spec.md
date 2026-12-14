# Embedded terminal

Run a local shell in a frame of a [panel space](../panel-spaces/spec.md). Each Edit window owns separate shells and panel layouts for its [folder contexts](../folders/spec.md) and its standalone context.

## Open, hide, and focus

Control plus the physical key above Tab works across keyboard layouts. From the editor, sidebar, preview or Control, reveal and focus a terminal. From Control also dismiss the palette. When no terminal exists, create one. On first use this opens a space with one shell. From a focused terminal, the same shortcut hides its panel and returns focus to the document. Holding the shortcut does not repeat the action. Hiding the right panel, moving frames and switching spaces preserve existing shells and scrollback.

When changing folders, keep the outgoing document, title and panels together until the destination is ready. Save the outgoing layout and history, close its shell processes, and restore the new context. Close Workspace switches back to the standalone context. Other windows keep their shells running. Opening files within the current context and changing directories in a shell leave its ownership unchanged.

## Quit and reopen

Restore each terminal's last known working directory, text size, wrapping preference, recent history and both scroll positions along with its frame.

Keep up to 2,000 recent scrollback rows and the last visible alternate screen in the private session file. Save up to 256 KiB of text per terminal with a bounded set of color and style changes for the newest output. Reopening preserves ANSI palette colors and true-color text. Unstyled text follows the current terminal appearance. Older sessions saved as plain text still reopen.

Leave the trailing input prompt out of saved history when its single line is identified by OSC 133 or matches the prompt observed at shell startup while bracketed paste is enabled. Preserve output, lines with typed input, and history saved by older versions.

Quitting ends the shell processes. Reopening Edit starts fresh login shells in the window’s current context, including a hidden inspector and unselected spaces. Start shells for inactive contexts when those contexts open again in the same window. Restore frozen terminals with their history and the Restart button. Replay the saved output before the shell starts. Use the saved directory when available and the home directory if it no longer exists. Closing an individual window closes all its terminal spaces. If a file is missing at startup, keep its window available when it has terminal history to restore.

Each shell frame has a **Restart Running Command on Reopen** pin in its header. Keep it visible even when the split and expand actions move into the menu. The pin starts off and becomes available when the shell reports its first prompt. Show an outlined pin when off and a filled pin in the accent color when on, even without hover or focus. A saved pin can always be turned off.

On session restore, a fresh shell executes the command that was still running at quit, from the directory where the user submitted it. Compound commands, pipelines and quoted arguments stay together. A completed command, frozen shell, changed shell executable or missing launch directory has no command to resume. Hiding or moving a frame and hot swapping retain the existing process. Folder changes save terminal history and start fresh shells in the destination context.

Command and prompt reports come from the interactive login shell. Edit supplies hooks for zsh, Bash and fish, keeps the user's startup files, and authenticates reports per PTY. Bash reports commands recorded by its history and leaves an existing DEBUG trap in place. If a shell configuration replaces the hooks or omits a command from history, Edit skips the unavailable command.

## Project directory warning

Confine the amber background to the 24-point notice. The terminal viewport and its margins keep their normal material.

When the login shell reaches a prompt outside the window's project tree, show a compact amber notice above that terminal with **Go to Project** and a dismiss button. A canonical subdirectory or symlink into the project counts as inside. A shell without a project, a remote session, an executing command and a Tests frame show the regular viewport. **Go to Project** changes the interactive shell's directory and preserves the unfinished command line. In a narrow frame keep both actions visible using their icons. Dismissing the notice lasts throughout the excursion, including visits to other outside directories. A prompt back inside the project arms the notice for the next departure.

## Shell and display

SwiftTerm renders the terminal and runs the user's login shell in a local PTY with Edit's [shell environment](../shell-environment/spec.md). Start in the window's folder, the current file's containing directory, or the user's home directory, in that order. A split starts in the source terminal's working directory when the shell has reported it. [SwiftTerm 1.99.3 local terminal view](https://github.com/migueldeicaza/SwiftTerm/blob/282c3c3a932b55c129628876b70f37d993af1615/Sources/SwiftTerm/Mac/MacLocalTerminalView.swift)

Shells and Tests processes inherit only the PTY's standard input, output and error streams. Files and pipes open in Edit during launch stay with Edit.

Command-click a [local file link](../terminal-file-links/spec.md) in terminal output to open it in the current editor window.

A terminal uses the same emphasized header on focus as every other [panel frame](../panel-spaces/spec.md#arranging-a-space). Inset the shell and Tests viewport by 8 points on either side and 5 points vertically. The vertical inset yields in a short frame so the last available row stays readable. Fit the terminal grid and horizontal scrolling to that viewport. Focus changes preserve the terminal grid size.

When macOS switches between light and dark appearance, update the default text and cursor colors in open shells and Tests, including their existing output. Keep the glass visible through the terminal background. Preserve the terminal's output and active processes. Adjust low-contrast text at render time while retaining the colors recorded in the terminal buffer.

When a shell exits normally, including with a nonzero exit status, or fails to start, the frame becomes empty. A shell that ends by a signal, through Kill Terminal, or through [Stop in the Terminals card](../process-metrics/spec.md) leaves its frame frozen. Keep its scrollback available to read and copy. Block input and Clear Terminal while frozen. Show Restart below the output to start a fresh login shell in the same frame and working directory with its previous output. All other frames keep their sizes and running processes when one shell ends. Use Close Frame in the frame header to remove its place in the layout and end its shell.

The terminal's context menu offers Copy, Paste, split right or down, Wrap Lines, Clear Terminal and Kill Terminal. Each action targets the clicked terminal. Splitting adds an empty frame. Copy uses the selection and Paste sends clipboard text to its running PTY. Clear Terminal uses the same behavior as Command-K. Use Shift with the contextual click if a terminal application has taken over mouse events.

Terminals wrap to the pane width by default. Turning Wrap Lines off gives the current terminal at least 240 columns and widens it further for longer recent lines. When the terminal is wider than the pane, scroll horizontally over that pane with the trackpad or the scrollbar. A diagonal gesture follows its dominant axis. The PTY wraps at the terminal's full width.

With a terminal focused, Option-Z expands it to fit the longest recent wrapped line when that line exceeds the current width. Press Option-Z again to wrap to the pane width. Command-K clears output and scrollback in the focused terminal, moving the current input line to the top while the shell keeps running. When a full-screen program uses the alternate screen, Command-K clears that screen and preserves the normal buffer. These shortcuts follow VS Code’s [content-width toggle](https://code.visualstudio.com/docs/terminal/basics#_fixed-dimension-terminals) and [clear shortcut](https://code.visualstudio.com/docs/terminal/advanced#_macos-clear-screen).

With a terminal focused, Command-Plus or Command-Equal increases its text size, Command-Minus decreases it, and Command-0 restores the default. Size changes apply only to that terminal. Start at 12 points and change by one point within the editor's 6 to 72 point range.

## Acceptance

- Submit a compound command that changes directory and waits. Click the pin in its frame header, quit and reopen. Check that the pin still looks active. Verify that it runs again once from the original directory. Interrupt it and save again. The next session contains the preference and an idle shell. The `--only full-restart` check exercises restoration in another application process.
- At a prompt, enter a project child, then a sibling directory. Dismiss the outside warning, move to a second outside directory, return inside and leave again. Check both narrow-frame buttons. With partial input on the line, choose **Go to Project**, then submit the pending command. While a foreground program or compound command is running, its output cannot show the prompt warning or provide a command to restore.

- Open a shell with Control and the physical key above Tab. Click the buffer or sidebar and use the shortcut again. Repeat from Control. Verify focus, hiding and restoring the same terminal.
- Switch from light to dark appearance and back with a shell and a Tests frame open. Verify that existing output and the cursor stay readable and the shell keeps running.
- Run a command and move the frame within the inspector and between spaces. Check its PID, directory, scrollback and input. Run `exit` in a split. Verify the chooser appears there and its sibling keeps running.
- Kill a shell by PID. Check that its frame keeps both scrollback and the last full-screen output, blocks input, and stays frozen on reopen. Click Restart and check that a fresh shell accepts input below the retained output.
- Start a shell while Edit holds an open pipe. Close Edit's writer and verify the reader sees end of file while the shell stays alive.
- Start separate shells in two windows on the same folder. Switch folders or close the workspace in one window. Check that only its outgoing processes exit. Return and verify the fresh shells with their saved history. Include a shell in a hidden panel.
- Print indexed and true-color text, change wrap and font size, scroll horizontally and quit. Reopen the folder and check the colors, history, viewport, settings and new prompt. Exercise Command-K and Option-Z in the restored terminal.
