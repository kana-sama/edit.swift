; Lean's extensible syntax leaves the meaning of ordinary names to the server.
[(line_comment) (block_comment) (doc_comment) (module_doc_comment)] @comment
; Both sorry and admit use this node in term and tactic positions.
(sorry) @keyword.placeholder
[(num_lit) (scientific_lit)] @number
[(str_lit) (char_lit) (raw_string) (escape_sequence) (name_lit)] @string
(string_content) @string
["s!\"" "m!\"" "\""] @string

[
  (moduleTk) (prelude) (public) (meta) (all) (prop_const)
  "Type" "Sort" "import" "namespace" "section" "end" "variable" "universe" "universes"
  "def" "abbrev" "theorem" "example" "instance" "axiom" "constant"
  "opaque" "structure" "class" "inductive" "extends" "deriving" "where"
  "open" "export" "partial" "noncomputable" "nonrec" "unsafe" "private" "protected"
  "scoped" "local" "set_option" "attribute" "builtin_initialize" "initialize"
  "declare_syntax_cat" "syntax" "macro" "macro_rules" "elab_rules" "notation"
  "infix" "infixl" "infixr" "prefix" "postfix" "alias"
  "let" "letI" "mut" "rec" "have" "haveI" "suffices" "show" "from" "fun" "λ"
  "by" "do" "if" "then" "else" "match" "with" "for" "in"
  "forall" "∀" "exists" "∃" "case" "cases" "induction" "by_cases" "generalizing" "using"
  "obtain" "set" "#check" "#eval" "#print" "#reduce" "#synth" "#exit" "#version"
  (true_const) (false_const)
] @keyword

["→" "->" "↔" "<->" "↦" "=>" "←" "<-" "∨" "∧" "¬" "≠" "≤" "≥"
 "∈" "∉" "⊆" "⊂" "⊇" "⊃" "=" ":=" "++" "::" "+" "-" "*" "/" "%"] @operator

[
  (def name: (identifier) @function)
  (abbrev name: (identifier) @function)
  (axiom name: (identifier) @function)
  (opaque name: (identifier) @function)
  (theorem name: (identifier) @function)
  (instance name: (identifier) @function)
  (where_aux_def name: (identifier) @function)
]
(attributes name: (identifier) @keyword)
(attribute_cmd name: (identifier) @keyword)
(structure name: (identifier) @type)
(inductive name: (identifier) @type)
(namespace name: (identifier) @namespace)
(section name: (identifier) @namespace)
(end name: (identifier) @namespace)
(import name: (identifier) @module)
(proj field: (identifier) @property)

; The first term of a tactic statement names its tactic, including user-defined tactics.
(by (identifier) @keyword)
(by (app fn: (identifier) @keyword))
