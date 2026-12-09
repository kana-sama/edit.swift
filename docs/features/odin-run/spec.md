# Run Odin tests and main

In an editable `.odin` file, show **Run test** on the row containing the `test` attribute in `@(test)` or `@test`. Show **Run main** beside the package's `main` procedure. Use the same row, baseline, spacing, scroll behavior and context menu as [Zig test CodeLens](../test-codelens/spec.md). Leave code layout and the gutter unchanged.

Read the current buffer's incremental Odin syntax tree, including package declarations inside conditional branches. Ignore comments, strings, local procedures and ordinary procedures. Discovery works with OLS stopped and syntax colors off. Recheck the declaration when clicked. Keep the outgoing actions with the outgoing source until a file switch completes.

Save the active source before launching. Resolve `odin` from Edit's [shell environment](../shell-environment/spec.md) and use the file's directory as the working directory. Run `odin run .` for main and `odin test .` for tests so the compiler includes all package files. For a file whose shebang declares `odin run -file`, use its path and `-file` when running that file directly. When running the package beside such scripts, pass a temporary `-overlay` that excludes the scripts while keeping the original source paths. For tests, pass `-tests:package.name` after `--` to select the exact package and procedure. Keep the overlay and the `-out` executable in a temporary directory for the duration of the run.

For both actions, read `collections` from the nearest project's `ols.json` on each launch, including reruns. Pass each collection to the compiler with `-collection` and resolve relative paths against the directory containing the configuration. Read the configuration even when OLS is stopped. The commands run on the host and use their own compiler arguments.

Use the window's [Tests frame](../panel-spaces/spec.md) for both actions. Print the working directory, command, output and exit status. Keep keyboard focus in the editor. A click during execution reveals the running command. Control-C in the terminal interrupts it. The frame's repeat button offers **Rerun Last Test** or **Rerun Main** according to the last command. When another document is open, rerun the saved package without switching files.

## Acceptance

Run `./script/check --only odin-run [screenshot-path]` with Odin on PATH. Check the button positions after a Unicode edit, disabling highlighting, commenting out a test attribute and undoing. Run one of two similarly named tests with an unsaved fix, then run the failing neighbor. Check the output and status for each. Run main with a helper declaration in another file and a pre-existing build in the package folder. Check the outgoing and incoming states of a held file switch, then rerun main from the same frame. Use a collection with a relative path containing spaces from a parent `ols.json` with OLS stopped. Run a package test beside a standalone build script, using another source file in the package and a relative `#load`.
