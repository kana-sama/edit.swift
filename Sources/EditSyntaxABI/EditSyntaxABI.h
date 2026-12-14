#ifndef EDIT_SYNTAX_ABI_H
#define EDIT_SYNTAX_ABI_H

#include <stdbool.h>
#include <stdint.h>

typedef void (*EditSyntaxCapture)(void * _Null_unspecified context, uint32_t start, uint32_t end,
                                  const char * _Nullable name);
// Enter an embedded grammar by name, or leave the current grammar with NULL.
typedef void (*EditSyntaxLanguageScope)(void * _Null_unspecified context, const char * _Nullable language);
typedef bool (*EditSyntaxCancelled)(void * _Null_unspecified context);
typedef void (*EditSyntaxPreview)(void * _Null_unspecified context);

typedef bool EditSyntaxAnalysisFunction(const char * _Nonnull language, const char * _Nonnull queryDirectory,
                                        const uint16_t * _Nonnull units, uint32_t count,
                                        uint32_t previewStart, uint32_t previewEnd,
                                        EditSyntaxPreview _Nullable publishPreview,
                                        EditSyntaxCapture _Nullable highlight, EditSyntaxCapture _Nullable bracket,
                                        EditSyntaxCancelled _Nullable cancelled, void * _Null_unspecified context);

typedef EditSyntaxAnalysisFunction *EditSyntaxAnalyze;
extern EditSyntaxAnalysisFunction edit_syntax_analyze_v1;

typedef void * _Nullable EditSyntaxTreeProjectFunction(
    const void * _Nonnull previous, const uint16_t * _Nonnull previousUnits, uint32_t previousCount,
    const uint16_t * _Nonnull units, uint32_t count, uint32_t prefix, uint32_t suffix,
    EditSyntaxCancelled _Nullable cancelled, void * _Null_unspecified context);
typedef EditSyntaxTreeProjectFunction *EditSyntaxTreeProject;
typedef void * _Nullable EditSyntaxTreeParseFunction(
    const char * _Nonnull language, const uint16_t * _Nonnull units, uint32_t count, const void * _Nullable previous,
    EditSyntaxCancelled _Nullable cancelled, void * _Null_unspecified context);
typedef EditSyntaxTreeParseFunction *EditSyntaxTreeParse;
typedef bool EditSyntaxTreeQueryFunction(
    const void * _Nonnull tree, const char * _Nonnull language, const char * _Nonnull queryDirectory,
    const uint16_t * _Nonnull units, uint32_t count, uint32_t start, uint32_t end, bool cachedQueriesOnly,
    EditSyntaxLanguageScope _Nullable languageScope, EditSyntaxCapture _Nullable highlight, EditSyntaxCapture _Nullable bracket,
    EditSyntaxCancelled _Nullable cancelled, void * _Null_unspecified context);
typedef EditSyntaxTreeQueryFunction *EditSyntaxTreeQuery;
typedef void EditSyntaxTreeReleaseFunction(void * _Nonnull tree);
typedef EditSyntaxTreeReleaseFunction *EditSyntaxTreeRelease;

typedef void (*EditZigTestCapture)(void * _Null_unspecified context, uint32_t scope, uint32_t start, uint32_t headerEnd,
                                   uint32_t nameStart, uint32_t nameEnd, bool isIdentifier);
typedef void (*EditZigDefinitionCapture)(void * _Null_unspecified context, uint32_t scope, uint32_t nameStart, uint32_t nameEnd);
typedef void (*EditZigScopeCapture)(void * _Null_unspecified context, uint32_t scope, uint32_t parent,
                                    uint32_t nameStart, uint32_t nameEnd, bool isPublic);
typedef bool EditZigTestsFunction(const void * _Nonnull tree, EditZigTestCapture _Nonnull test,
                                  EditZigDefinitionCapture _Nonnull definition, EditZigScopeCapture _Nonnull scope,
                                  EditSyntaxCancelled _Nonnull cancelled, void * _Null_unspecified context);
typedef EditZigTestsFunction *EditZigTests;
extern EditZigTestsFunction edit_zig_tests_v3;

typedef void (*EditOdinRunCapture)(void * _Null_unspecified context, uint32_t anchor, uint32_t nameStart,
                                   uint32_t nameEnd, const char * _Nonnull kind);
typedef bool EditOdinRunsFunction(const void * _Nonnull tree, const uint16_t * _Nonnull units, uint32_t count,
                                 EditOdinRunCapture _Nonnull capture, EditSyntaxCancelled _Nonnull cancelled,
                                 void * _Null_unspecified context);
typedef EditOdinRunsFunction *EditOdinRuns;
extern EditOdinRunsFunction edit_odin_runs_v2;

typedef bool EditRubyStatementsFunction(const void * _Nonnull tree, EditSyntaxCapture _Nonnull statement,
                                       EditSyntaxCancelled _Nonnull cancelled, void * _Null_unspecified context);
typedef EditRubyStatementsFunction *EditRubyStatements;
extern EditRubyStatementsFunction edit_ruby_statements_v1;

typedef bool EditMarkdownTableFunction(const uint16_t * _Nonnull units, uint32_t count, uint32_t caret,
                                       EditSyntaxCapture _Nonnull row, void * _Null_unspecified context);

typedef EditMarkdownTableFunction *EditMarkdownTable;
extern EditMarkdownTableFunction edit_markdown_table_v1;

typedef bool EditSolidityEnumMembersFunction(
    const uint16_t * _Nonnull units, uint32_t count, uint32_t receiverStart, uint32_t receiverEnd,
    EditSyntaxCapture _Nonnull member, EditSyntaxCancelled _Nullable cancelled, void * _Null_unspecified context);
typedef EditSolidityEnumMembersFunction *EditSolidityEnumMembers;
extern EditSolidityEnumMembersFunction edit_solidity_enum_members_v1;

#endif
