# Bracket pair colors

Read nested expressions by following the color of each pair. In the source editor and read-only source previews, both delimiters use the same foreground. The outermost pair starts at the first color. All bracket types share one depth counter, so in `{[()]}` the parentheses use the third color. The fourth level starts the cycle again. Siblings share a color.

| Appearance | First | Second | Third | Unpaired |
| --- | --- | --- | --- | --- |
| Dark | `#FFD700` | `#DA70D6` | `#179FFF` | `#FF1212CC` |
| Light | `#0431FA` | `#319331` | `#7B3814` | `#FF1212CC` |
| High contrast dark | `#FFD700` | `#DA70D6` | `#87CEFA` | `#FF3232` |
| High contrast light | `#0431FA` | `#319331` | `#7B3814` | `#B5200D` |

An unmatched opener still adds a level. A closer can end an outer pair, leaving intervening openers red. In `([)]` the parentheses match and both square brackets are red. An unexpected closer leaves the depth unchanged. Color the first 200 levels in files of at most 5,000,000 UTF-16 units.

Use the language and Tree-sitter context from [bracket navigation](../bracket-navigation/spec.md). Skip comments, string contents and regular expressions. Color expressions inside interpolations. JavaScript counts `${…}` as one pair. TypeScript and TSX skip that wrapper and include type angles, excluding comparisons, shifts, arrows and JSX tag delimiters. Leave Plain Text, Markdown prose and HTML markup uncolored. Apply the embedded language's rules inside fenced code and script or style elements.

The colors remain visible during selection, when the editor loses focus and across Focus boundaries. Keep the active pair outlines and navigation independent. Apply bracket foregrounds over syntax and semantic tokens, leaving link and conflict decorations intact. Preserve text, layout, editing history and selection.

Prepare colors with the opening viewport. An opener at the end of a partial preview can still have a partner farther down. Keep its depth color until the full index arrives. On edits, retain the color of surviving visible delimiters at their shifted positions while the current index is pending. Replace the colors together when it arrives. Discard results for another buffer, language or revision.

## Acceptance

- Open nested JSON in both appearances. Inspect the first frame, select the text and apply a semantic foreground over a bracket. Check both ends through four levels and the ordinary string color of quoted brackets.
- Insert whitespace next to a delimiter. Hold the background index, inspect the first edited frame and release it. Check the shifted colors throughout. Delete the final brace and verify the unmatched opener turns red. Switch to Plain Text and check the colors clear.
- Check mixed and incomplete pairs, JavaScript and TypeScript substitutions, TSX tags, embedded code, and a preview whose outer brace closes beyond the prepared prefix. Run `./script/check --only editor`.

## References

VS Code 1.147.0 supplies the [palette](https://github.com/microsoft/vscode/blob/8a14f0cc1b08d531eb83255ea3764ae22aa932b5/src/vs/editor/common/core/editorColorRegistry.ts#L64-L70), [depth and error rules](https://github.com/microsoft/vscode/blob/8a14f0cc1b08d531eb83255ea3764ae22aa932b5/src/vs/editor/common/model/bracketPairsTextModelPart/bracketPairsTree/bracketPairsTree.ts#L282-L384), [color cycle](https://github.com/microsoft/vscode/blob/8a14f0cc1b08d531eb83255ea3764ae22aa932b5/src/vs/editor/common/model/bracketPairsTextModelPart/colorizedBracketPairsDecorationProvider.ts#L84-L115), [size limit](https://github.com/microsoft/vscode/blob/8a14f0cc1b08d531eb83255ea3764ae22aa932b5/src/vs/editor/common/model/bracketPairsTextModelPart/bracketPairsImpl.ts#L24-L26) and [language defaults](https://github.com/microsoft/vscode/blob/8a14f0cc1b08d531eb83255ea3764ae22aa932b5/src/vs/editor/common/languages/supports/languageBracketsConfiguration.ts#L44-L57). See the language configurations for [TypeScript](https://github.com/microsoft/vscode/blob/main/extensions/typescript-basics/language-configuration.json#L114-L131), [Markdown](https://github.com/microsoft/vscode/blob/main/extensions/markdown-basics/language-configuration.json#L24) and [HTML](https://github.com/microsoft/vscode/blob/main/extensions/html/language-configuration.json#L26-L27).
