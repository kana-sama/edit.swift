[(line_comment) (block_comment)] @comment
[(string) (char_lit) (raw_string) (name_lit) (string_content) "\""] @string
(number) @number
[(placeholder) "admit"] @keyword.placeholder
(operator) @operator
[(keyword) (interpolation_prefix) "by" "attribute"
 "def" "abbrev" "theorem" "axiom" "opaque" "instance"
 "inductive" "structure" "class" "namespace" "import"] @keyword
(declaration (identifier) @function)
(type_declaration (identifier) @type)
(attribute (identifier) @keyword)
