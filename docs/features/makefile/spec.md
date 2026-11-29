# Makefile highlighting

Edit detects `Makefile`, `GNUmakefile`, `OCamlMakefile`, `Makefile.am`, `Makefile.in`, and files ending in `.mk`, `.mak`, or `.make` without regard to case. **Change Language Mode…** can select Makefile for any buffer. Markdown fences labeled `make`, `makefile`, or `mk` use the same grammar.

The offline GNU Make grammar colors rule targets and prerequisites, assignments, variable references, automatic variables, built-in functions, directives, and comments. In a tabbed or semicolon recipe, a shell assignment, or a `$(shell …)` call, Edit uses the bundled Bash grammar for shell syntax. Make expansions retain their Make colors inside commands and quoted arguments. A continued recipe line belongs to the same shell command. Recipes with a custom `.RECIPEPREFIX` are outside the bundled grammar's coverage.

The [native syntax check](../../../Sources/Edit/Checks/SyntaxCheck.swift) opens Makefiles with LSP off. It types and deletes characters in a Unicode target, a shell command name, and a Make variable inside a recipe. It also comments out a target. It checks the displayed glyphs before, during, and after a held parse against the [shared editing requirements](../syntax-highlighting/spec.md#tokenization-during-editing).
