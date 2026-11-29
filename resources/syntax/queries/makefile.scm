(comment) @comment
(string) @string
(raw_text) @string
(assignment_text) @string
(arguments (text) @string)

(targets (word) @function)
(prerequisites (word) @string)
(pattern_list (word) @string)
(include_directive filenames: (list (word) @string))

[(variable_assignment name: (word) @property)
 (shell_assignment name: (word) @property)
 (define_directive name: (word) @property)
 (ifdef_directive variable: (word) @property)
 (ifndef_directive variable: (word) @property)
 (undefine_directive variable: (word) @property)
 (export_directive variables: (list (word) @property))
 (unexport_directive variables: (list (word) @property))]

["VPATH" ".RECIPEPREFIX"] @property
[(variable_reference) (automatic_variable)] @property
(substitution_reference text: (word) @property)
(function_call function: _ @function.builtin)
(shell_function function: _ @function.builtin)

["ifeq" "ifneq" "ifdef" "ifndef" "else" "endif"
 "include" "-include" "sinclude"] @keyword.control
["define" "endef" "vpath" "export" "unexport" "override" "undefine" "private"] @keyword
["=" ":=" "::=" "?=" "+=" "!="] @operator
(rule [":" "::" "&:" "|"] @operator)
(recipe_line ["@" "-" "+"] @operator)
