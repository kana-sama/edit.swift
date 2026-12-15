// A token stream with local context for names. Only interpolation needs nesting.
// Identifier ranges follow isIdFirst and isIdRest in Lean’s Init/Meta/Defs.lean.
const first = /[a-zA-Z_À-ÖØ-öø-ſΑ-ΟΡΤ-Ωα-κμ-ϻἀ-῾℀-⅏𝒜-𝖟]/u
const rest = /[0-9'!?₀-₉ₐ-ₜᵢ-ᵪⱼ]/
const part = choice(seq(first, repeat(choice(first, rest))), /«[^»\n]*»/)
const name = seq(part, repeat(seq('.', part)))

module.exports = grammar({
  name: 'lean',
  extras: _ => [/[ \t\r]/],
  externals: $ => [$.block_comment, $.raw_string, $.interpolation_prefix],

  rules: {
    // Split off the first line instead of using repeat1 for faster subtree reuse.
    // Blank lines end blocks. The last block may end mid-line.
    source_file: $ => seq(repeat(choice($.block, '\n')), optional($._tail)),
    block: $ => seq($.line, repeat($.line), '\n'),
    _tail: $ => choice($._content, seq($.line, repeat($.line), optional($._content))),
    line: $ => seq($._content, '\n'),
    _content: $ => seq($._item, repeat($._item)),
    _item: $ => choice($._token, '{', '}'),
    _token: $ => choice(
      $.line_comment, $.block_comment, $.string, $.raw_string, $.char_lit,
      $.interpolated_string, $.name_lit, $.number, $.placeholder, $.proof,
      $.declaration, $.type_declaration, $.attribute, $.keyword, $.operator,
      $.identifier, token(prec(-1, /[^\s{}]/)),
    ),

    name_lit: _ => token(seq(choice('`', '``'), name)),
    declaration: $ => prec.right(seq(
      choice('def', 'abbrev', 'theorem', 'axiom', 'opaque', 'instance'), optional($.identifier),
    )),
    type_declaration: $ => prec.right(seq(
      choice('inductive', 'structure', 'class', 'namespace', 'import'), optional($.identifier),
    )),
    attribute: $ => prec.right(choice(
      seq('@[', optional($.identifier)),
      seq('attribute', optional(seq('[', optional($.identifier)))),
    )),
    placeholder: _ => 'sorry',
    proof: _ => prec.right(seq('by', optional('admit'))),
    keyword: _ => token(choice(
      'Prop', 'Type', 'Sort', 'section', 'end', 'variable', 'universe', 'example',
      'extends', 'deriving', 'where', 'open', 'export', 'partial', 'noncomputable',
      'unsafe', 'private', 'protected', 'scoped', 'local', 'set_option',
      'syntax', 'macro', 'macro_rules', 'elab_rules', 'notation', 'infix', 'infixl',
      'infixr', 'prefix', 'postfix', 'let', 'have', 'suffices', 'show', 'from',
      'fun', 'λ', 'do', 'if', 'then', 'else', 'match', 'with', 'for', 'in',
      'forall', '∀', '∃', 'calc', '#check', '#eval', '#eval!', '#print', '#reduce', '#synth',
    )),
    operator: _ => token(choice(
      '→', '->', '↔', '<->', '↦', '=>', '←', '<-', '∨', '∧', '¬', '≠', '≤', '≥',
      '∈', '∉', '⊆', '⊂', '⊇', '⊃', '=', ':=', '++', '::', '+', '-', '*', '/', '%',
    )),
    identifier: _ => token(choice(name, seq(choice('.', '#'), part))),

    line_comment: _ => /--[^\n]*/,
    number: _ => token(choice(
      /0[xX][0-9a-fA-F_]+/, /0[bB][01_]+/, /0[oO][0-7_]+/,
      /[0-9][0-9_]*(\.[0-9][0-9_]*)?([eE][+-]?[0-9][0-9_]*)?/,
    )),
    char_lit: _ => /'([^'\\\n]|\\(x[\da-fA-F]{2}|u[\da-fA-F]{4}|.))'/,
    string: _ => /"([^"\\]|\\(.|\n))*("|\\)?/,
    interpolated_string: $ => seq(
      $.interpolation_prefix, '"', repeat(choice($.string_content, $.interpolation)), '"',
    ),
    string_content: _ => token.immediate(/([^"{\\]|\\(.|\n))+/),
    interpolation: $ => seq('{', repeat(choice($._token, $.interpolation, '\n')), '}'),
  },
})
