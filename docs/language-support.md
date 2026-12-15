# Language support

Track highlighting quality separately for each bundled language mode. **✅** means confirmed, **❌** means missing or known to fail, and **❔** means unverified. In the last column, **❔** also covers modes with no LSP highlighting to compare against.

| Language mode | Tree-sitter highlighting | Tokenizer and flicker-free editing | Unclosed strings | LSP highlighting | Tree-sitter as a base for LSP |
| --- | :---: | :---: | :---: | :---: | :---: |
| Zig | ✅ | ✅ | ✅ | ✅ | ✅ |
| Odin | ✅ | ✅ | ✅ | ✅ | ✅ |
| Lean 4 | ✅ | ✅ | ❔ | ✅ | ✅ |
| Ruby (including [Brewfile](features/brewfile/spec.md)) | ✅ | ✅ | ✅ | ❌ | ❔ |
| Solidity | ✅ | ✅ | ✅ | ❌ | ❔ |
| Swift | ✅ | ✅ | ❔ | ✅ | ❌ |
| Makefile | ✅ | ✅ | ❔ | ❌ | ❔ |
| Shell Script | ✅ | ✅ | ❔ | ❌ | ❔ |
| C | ✅ | ✅ | ❔ | ❔ | ❌ |
| C++ | ✅ | ✅ | ❔ | ❔ | ❌ |
| Clojure | ✅ | ✅ | ❔ | ❌ | ❔ |
| CSS | ✅ | ✅ | ❔ | ❌ | ❔ |
| Erlang | ✅ | ✅ | ❔ | ❌ | ❔ |
| Go | ✅ | ✅ | ❔ | ❌ | ❔ |
| HTML | ✅ | ✅ | ❔ | ❌ | ❔ |
| JavaScript | ✅ | ✅ | ❔ | ❌ | ❔ |
| JavaScript JSX | ✅ | ✅ | ❔ | ❌ | ❔ |
| JSON | ✅ | ✅ | ❔ | ❌ | ❔ |
| Lua | ✅ | ✅ | ❔ | ❌ | ❔ |
| Markdown | ✅ | ✅ | ❔ | ❌ | ❔ |
| Objective-C | ✅ | ✅ | ❔ | ❔ | ❌ |
| Objective-C++ | ✅ | ✅ | ❔ | ❔ | ❌ |
| Python | ✅ | ✅ | ❔ | ❌ | ❔ |
| Rust | ✅ | ✅ | ❔ | ❌ | ❔ |
| TOML | ✅ | ✅ | ❔ | ❌ | ❔ |
| TypeScript | ✅ | ✅ | ❔ | ❌ | ❔ |
| TypeScript JSX | ✅ | ✅ | ❔ | ❌ | ❔ |
| YAML | ✅ | ✅ | ❔ | ❌ | ❔ |

## What to verify

1. **Tree-sitter highlighting** requires a bundled grammar, an active highlight query, and a passing capture check. The [native syntax checks](../Sources/Edit/Checks/SyntaxCheck.swift) cover all listed modes.
2. **Tokenizer and flicker-free editing** requires language-aware token boundaries and responsive typing without intermediate color flashes. Verify the rendered frames with LSP off and the fresh parse held, per the [editing requirements](features/syntax-highlighting/spec.md#tokenization-during-editing). All 28 bundled modes have native editing fixtures. They cover typing and Backspace with the parse held, the first frame of the edit, and the first frame of the new result. Embedded cases include JavaScript and CSS inside HTML, code fences in Markdown, shell recipes in Makefiles, and JSX/TSX tags. Lean fixtures cover a Unicode theorem name, converting the declaration to a comment, a nested block comment, inline code in a line comment, editing interpolated string text beside a Lean expression, and editing a second quoted symbol in `notation` while the next theorem stays highlighted. The [Makefile fixtures](features/makefile/spec.md) cover a Unicode target, a shell recipe command, a Make variable in a recipe, and turning a target into a comment. The [Odin fixtures](features/odin/spec.md) cover edits inside procedure and local names, a hexadecimal number, a multiline raw string, import paths with and without aliases or a closing quote, and commenting out a declaration. Solidity cases cover comments, numbers, operators, declarations, shortened keywords and booleans, and inserting a new line next to a colored token. They also cover typing at the beginning of a number in a file beyond the foreground parse limit. The Zig cases cover numbers, comments, quoted and multiline strings, editing a large file, and typing in ZON.
3. **Unclosed strings** requires string color from the opening delimiter while typing, through the boundary defined by the language, and a clean transition after closing the string. The native check covers Odin and Zig up to the line break and Ruby through EOF. Solidity cases cover single and double quotes, Unicode and hex literals, inline Yul, escaped quotes, and escaped line breaks. Capture fixtures also cover Odin triple-quoted strings and ZON.
4. **LSP highlighting** requires Edit to render semantic tokens from the server. [Native LSP highlighting checks](../Sources/Edit/Checks/LSPSemanticHighlightCheck.swift) confirm this for Swift with SourceKit-LSP and Zig with ZLS. The [zig-analyzer check](../Sources/Edit/Checks/ZigAnalyzerCheck.swift) also verifies semantic coloring on a Zig function call. The [native OLS check](../Sources/Edit/Checks/OdinLSPCheck.swift) verifies Odin semantic colors with Tree-sitter disabled and stable colors while editing nested import paths, type names beside paired braces, and local binding names with both layers enabled. It also checks the color when names join and when code becomes a comment. C, C++, Objective-C, and Objective-C++ route to SourceKit-LSP with clangd. Their current native test verifies [LSP integration](../Sources/Edit/Checks/SourceKitLSPCheck.swift), and semantic color rendering for those modes is still unverified. The [LSP feature checklist](lsp-checklist.md) tracks individual methods.
5. **Tree-sitter as a base for LSP** requires Tree-sitter to color roles the grammar can establish, leave ambiguous names to the server, and agree in color where both layers classify the same syntax. The native Zig test checks that division of responsibility. Known gaps include name-based type guesses in [Swift](../resources/syntax/queries/swift.scm#L155) and uppercase-constant guesses in the [shared C-family query](../resources/syntax/queries/c.scm#L3). See the [rules for both layers](features/syntax-highlighting/spec.md#tree-sitter-and-semantic-tokens).

The [native Lean check](../Sources/Edit/Checks/LeanLSPCheck.swift) checks both layers on declarations, interpolated and raw strings, proof placeholders and an unsolved goal. It leaves local names, auxiliary definitions and tactic names to the server and checks the rendered tactic color with Tree-sitter off.

The [native Odin comparison](../Sources/Edit/Checks/OdinLSPCheck.swift) checks all shared colors on a fixture with live OLS. It also checks that Tree-sitter leaves call targets, qualified member accesses, initializer and attribute values, and procedure headers without a parsed body to OLS.

Solidity uses Tree-sitter for syntax colors and [Solar](features/solidity-lsp/spec.md) for language services. The Forge 1.10.0 Solar server does not supply semantic colors.

Update the affected cells when adding a mode, changing highlighting, confirming a defect, or verifying a fix. Keep modes sorted by descending ✅ count, with alphabetical order for ties. Keep evidence beneath the table and leave ❔ until the relevant behavior is verified. The [bundled modes](../Sources/Edit/SyntaxLanguage.swift), [grammar inventory](../resources/syntax/README.md), and [server routing](../Sources/Edit/LanguageServer.swift) define the scope of the checklist.
