# Run Zig tests from CodeLens

In an editable Zig file, show **Run test** to the right of the code on the visual row containing the declaration's `test` keyword. Align the gray label with the code's baseline. For a multiline header, anchor the button to the keyword even when the name and opening brace are below it. Keep the button outside text layout so it leaves line heights, wrapping, and the gutter geometry intact. The action moves with its row during scrolling and zooming. When a wrapped row fills the available width, use **Run test** in that row's context menu. The button's tooltip and VoiceOver label include the test name.

For `test qwe {}`, also show **Run test** on the visual row containing the name of the matching function or binding in the same scope. Both actions run the same test. If the declaration and test keyword share a visual row, show one action there. String-named tests such as `test "qwe" {}` have their action on the test row.

## Discovery

Use the current buffer's incremental Zig syntax tree to identify named tests, doctests, and unnamed blocks at file scope and in named containers such as `const Vector = struct { ... };`. This works with ZLS stopped and with syntax colors switched off. Match declarations by their syntax nodes to skip test-like text in comments and literals. Preserve the anchors of existing declarations as edits move them, and validate the clicked target against the current tree before running. Clear the previous file's actions as the next document is installed. [Asynchronous updates](../../design.md#asynchronous-updates)

The Zig extension for VS Code 0.6.17 identifies tests by regular expression in a throttled document scan. The syntax tree gives Edit the actual keyword position for a declaration, including Unicode text before it, multiline headers, and valid declarations before a syntax error. [VS Code Zig test discovery][vscode-zig-tests]

## Running a test

Save the current file using the normal save flow. Start Zig only after the save succeeds and the same document and source are still active. Resolve `zig` on PATH and use the containing project as the working directory, or the file's directory for a loose file. Use the shared [shell environment](../shell-environment/spec.md) for toolchain discovery and execution.

With Zig 0.17, use the project's `zig build` configuration when its `test` step runs a host test artifact rooted at the current file. Reuse the artifact's modules and generated dependencies, and run the selected test through an isolated build step. The project's build script stays on disk as written. A loose file, or a file outside the project test artifact, uses `zig test` with the file as the root module. Custom test runners and multiple matching host test artifacts require the project's own invocation.

Select the test by its full compiler name, including the enclosing container names, in the test runner. Zig's `--test-filter` matches substrings and unnamed blocks are included even when that filter is present. Keep other tests outside the run. The runner references public containers with tests so Zig analyzes them even when the source has no other reference to the container. Private containers must already be reached by the source during test compilation. [Zig test declarations][zig-tests]

Pass the full test name to the runner at launch. All tests in the same artifact reuse one compiled test binary. Tests in a project share the generated runner, Zig library overlay, and Edit's local and global Zig caches for the selected toolchain. Switching test files reuses Maker and selects the corresponding artifact in the build configuration. Zig validates each binary against its current inputs. Each click executes the selected test, and the build summary reports whether Zig reused the binary.

Store these files in Edit's own cache. After a run, expire groups unused for 14 days and remove the least recently used groups until the cache fits within 1 GiB and 24 project and toolchain groups. Active runs and groups just released by a terminal are skipped during cleanup.

Print the working directory and the actual Zig executable and arguments before launching. Send live output and the exit status to a **Tests** frame in the current window, keeping keyboard focus in the editor. Prefer a Tests frame in a visible space, using the most recently focused panel to break ties. Within that space use the selected frame if it holds Tests, otherwise the first Tests frame in layout order. If necessary, reveal an existing Tests frame in another space or panel. When the window has none, create one in its own space. Clicking Run test while a test in that window is running reveals the current output. Control-C in the test terminal interrupts the process. Keep the transcript after the run and inherit the [terminal's folder and window lifecycle](../terminal/spec.md).

Use **Rerun Last Test** in the Tests frame header to run that frame's last Zig test again and append its output to the same transcript. Save the test file first when it is the active document. Otherwise use the test file on disk and keep the current document open. The button is disabled during execution and until a test has run in the current frame session.

## Acceptance

Run `./script/check --only zig-test [screenshot-path]` with Zig on PATH. Verify that the multiline test's button follows its first display row after a UTF-16 edit and with word wrap. Click it with pending changes and check the saved file, precise selection, live output, and editor focus. Run the similarly named neighbor to verify failure output and reuse of the terminal. Verify the printed command for loose-file and project runs. In a project test with an injected module, check that two unchanged clicks execute the selected test with the same command and that the second compile step is cached. Add a test, run the original test to compile the changed file, then run the added test and return to the original. Both switches reuse the test binary. Switch to a loose file in the project and verify that Maker is still reused. Change the imported module and check that Zig rebuilds and runs the updated test. Verify that cleanup skips active groups and trims inactive groups by age, count, and disk usage. Hold a file switch and check the outgoing action until the new text appears. The optional screenshot shows the inline controls on the original fixture.

Use the header button with a pending edit to the test file. Check that it saves and repeats the selected test in the same frame. Switch to a plain text document and rerun again. Check that the last test runs and the plain text document stays open.

Verify both action rows for declaration tests with the matching function before the test and a binding after it. Check the declaration row's context menu, a test and declaration on one row, and the removal of the extra action when the test name becomes a string. Edit the function and run its test from the function row to verify the save and exact selection.

Run an otherwise unreferenced struct's declaration test in a project and verify that it reuses the top-level test's binary. Run a nested test in a loose file within the project and check that the top-level test with the same name is skipped.

[vscode-zig-tests]: https://github.com/ziglang/vscode-zig/blob/master/src/zigTestRunnerProvider.ts#L65-L88
[zig-tests]: https://ziglang.org/documentation/0.17.1/#Zig-Test
