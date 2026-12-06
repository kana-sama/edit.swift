# Folder settings

An opened folder can supply Edit settings in its `.edit` directory. Each window uses its own opened folder, including when the active document belongs to a nested project. Opening a standalone file uses Edit's defaults.

## Zig

To override the executable for either [Zig language server](../zig-analyzer/spec.md), create `.edit/zig.json` in the opened folder. For example, a project with its own toolchain can use this file.

```json
{
  "zls_path": "tools/zig/zls",
  "zig_analyzer_path": "tools/zig/zig-analyzer"
}
```

Each optional path accepts an absolute path, a path starting with `~/`, or a path relative to the opened folder. Opening a folder with a recognized Zig project automatically runs each configured or discovered server with the user's permissions, subject to the workspace's existing **Stop LSP** preference. The program receives the usual language server environment and project working directory.

Edit reads the file at each Zig server launch. Use **Restart LSP** to apply an edit to a running session. An absent file, omitted key, or JSON `null` uses the usual `PATH` lookup. A malformed file or an invalid executable path gives the affected server a **Failed** status with the reason in the server tooltip. Correct the file and use **Start LSP** to retry.

## Acceptance

- Open a folder containing a nested Zig project and a relative `zls_path` with spaces. Verify that the selected executable starts for the nested project.
- Open the nested project as the workspace while viewing the same file. Verify that its settings take effect even though the server's project root is unchanged.
- Set a missing path, then malformed JSON. Check the failure reason in both cases. Supply a valid absolute path and retry. Opening the same file on its own uses the ordinary `PATH` lookup.
