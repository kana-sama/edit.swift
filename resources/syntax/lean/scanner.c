#include "tree_sitter/parser.h"

enum { BLOCK_COMMENT, RAW_STRING, INTERPOLATION_PREFIX };

void *tree_sitter_lean_external_scanner_create(void) { return NULL; }
void tree_sitter_lean_external_scanner_destroy(void *payload) {}
unsigned tree_sitter_lean_external_scanner_serialize(void *payload, char *buffer) { return 0; }
void tree_sitter_lean_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {}

static bool take(TSLexer *lexer, int32_t c) {
    if (lexer->lookahead != c) return false;
    lexer->advance(lexer, false);
    return true;
}

bool tree_sitter_lean_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid) {
    while (lexer->lookahead == ' ' || lexer->lookahead == '\t' || lexer->lookahead == '\r') {
        lexer->advance(lexer, true);
    }

    if (valid[BLOCK_COMMENT] && take(lexer, '/')) {
        if (!take(lexer, '-')) return false;
        unsigned depth = 1;
        while (depth && !lexer->eof(lexer)) {
            if (take(lexer, '/')) {
                if (take(lexer, '-')) depth++;
            } else if (take(lexer, '-')) {
                if (take(lexer, '/')) depth--;
            } else lexer->advance(lexer, false);
        }
        lexer->result_symbol = BLOCK_COMMENT;
        return true;
    }

    if (valid[RAW_STRING] && take(lexer, 'r')) {
        unsigned hashes = 0;
        while (take(lexer, '#')) hashes++;
        if (!take(lexer, '"')) return false;
        while (!lexer->eof(lexer)) {
            if (take(lexer, '"')) {
                unsigned seen = 0;
                while (seen < hashes && take(lexer, '#')) seen++;
                if (seen == hashes) break;
            } else lexer->advance(lexer, false);
        }
        lexer->result_symbol = RAW_STRING;
        return true;
    }

    if (valid[INTERPOLATION_PREFIX] && (take(lexer, 's') || take(lexer, 'm')) &&
        take(lexer, '!') && lexer->lookahead == '"') {
        lexer->result_symbol = INTERPOLATION_PREFIX;
        return true;
    }
    return false;
}
