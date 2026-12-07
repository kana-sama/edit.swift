# Run Odin tests and main

In an editable `.odin` file, show **Run test** beside the name of a procedure marked `@(test)` or `@test`. Show **Run main** beside the package's `main` procedure. Use the same row, baseline, spacing, scroll behavior and context menu as [Zig test CodeLens](../test-codelens/spec.md). The action belongs to the procedure name even when the attribute is on an earlier line. Leave code layout and the gutter unchanged.

Read the current buffer's incremental Odin syntax tree, including package declarations inside conditional branches. Ignore comments, strings, local procedures and ordinary procedures. Discovery works with OLS stopped and syntax colors off. Recheck the declaration when clicked. Keep the outgoing actions with the outgoing source until a file switch completes.

Save the active source before launching. Resolve `odin` from Edit's [shell environment](../shell-environment/spec.md) and use the file's directory as the working directory so the compiler includes sibling files in the package. Run `odin run .` for main. For a test use `odin test .` and pass `-tests:package.name` after `--` to the Odin test runner. Select the exact package and procedure names. In both cases pass a unique temporary path with `-out` to preserve existing builds in the package directory.

Use the window's [Tests frame](../panel-spaces/spec.md) for both actions. Print the working directory, command, output and exit status. Keep keyboard focus in the editor. A click during execution reveals the running command. Control-C in the terminal interrupts it. The frame's repeat button offers **Rerun Last Test** or **Rerun Main** according to the last command. When another document is open, rerun the saved package without switching files.

## Acceptance

Run `./script/check --only odin-run [screenshot-path]` with Odin on PATH. Check the button positions after a Unicode edit, disabling highlighting, commenting out a test attribute and undoing. Run one of two similarly named tests with an unsaved fix, then run the failing neighbor. Check the output and status for each. Run main with a helper declaration in another file and a pre-existing build in the package folder. Check the outgoing and incoming states of a held file switch, then rerun main from the same frame.
