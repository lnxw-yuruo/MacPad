#include "MacPadSyntax.h"
#include "SyntaxLanguages.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tree_sitter/api.h>

typedef struct {
    uint32_t start, end, capture;
} MPSpan;
struct MPSyntax {
    struct MPSyntax *inline_syntax;
    TSParser *parser;
    TSTree *tree;
    TSQuery *query;
    char *source;
    uint32_t length, count, capacity;
    MPSpan *spans;
    MPPredicate predicate;
};
static _Thread_local char error_message[256];
const char *mp_syntax_error(void) {
    return error_message;
}
MPSyntax *mp_syntax_new(const char *name, MPPredicate predicate) {
    error_message[0] = 0;
    const TSLanguage *language = NULL;
    const char *query = NULL;
    if (!mp_language(name, &language, &query))
        return NULL;
    MPSyntax *s = calloc(1, sizeof(MPSyntax));
    if (!s)
        return NULL;
    s->parser = ts_parser_new();
    if (!s->parser || !ts_parser_set_language(s->parser, language)) {
        snprintf(error_message, sizeof(error_message), "Incompatible grammar ABI for %s", name);
        mp_syntax_delete(s);
        return NULL;
    }
    uint32_t offset;
    TSQueryError error;
    s->query = ts_query_new(language, query, (uint32_t)strlen(query), &offset, &error);
    if (!s->query) {
        snprintf(error_message, sizeof(error_message), "%s query error %d at byte %u", name, error,
                 offset);
        mp_syntax_delete(s);
        return NULL;
    }
    s->predicate = predicate;
    if (!strcmp(name, "markdown")) {
        s->inline_syntax = mp_syntax_new("markdown_inline", predicate);
        if (!s->inline_syntax) {
            mp_syntax_delete(s);
            return NULL;
        }
    }
    return s;
}
void mp_syntax_delete(MPSyntax *s) {
    if (!s)
        return;
    mp_syntax_delete(s->inline_syntax);
    if (s->parser)
        ts_parser_delete(s->parser);
    if (s->tree)
        ts_tree_delete(s->tree);
    if (s->query)
        ts_query_delete(s->query);
    free(s->source);
    free(s->spans);
    free(s);
}
static TSPoint point_at(const char *text, uint32_t offset) {
    TSPoint point = {0, 0};
    for (uint32_t i = 0; i < offset; i++) {
        if (text[i] == '\n') {
            point.row++;
            point.column = 0;
        } else
            point.column++;
    }
    return point;
}
static bool predicates_match(MPSyntax *s, const TSQueryMatch *match) {
    uint32_t count;
    const TSQueryPredicateStep *steps =
        ts_query_predicates_for_pattern(s->query, match->pattern_index, &count);
    for (uint32_t i = 0; i < count;) {
        uint32_t begin = i;
        while (i < count && steps[i].type != TSQueryPredicateStepTypeDone)
            i++;
        uint32_t end = i++;
        if (end - begin < 3)
            continue;
        uint32_t ignored;
        const char *name = ts_query_string_value_for_id(s->query, steps[begin].value_id, &ignored);
        if (!strcmp(name, "set!") || !strcmp(name, "is-not?") || !strcmp(name, "is?"))
            continue;
        if (steps[begin + 1].type != TSQueryPredicateStepTypeCapture)
            continue;
        for (uint32_t c = 0; c < match->capture_count; c++) {
            TSQueryCapture capture = match->captures[c];
            if (capture.index != steps[begin + 1].value_id)
                continue;
            uint32_t start = ts_node_start_byte(capture.node),
                     end_byte = ts_node_end_byte(capture.node);
            bool negative = !strncmp(name, "not-", 4);
            bool found = negative;
            for (uint32_t arg = begin + 2; arg < end; arg++) {
                if (steps[arg].type != TSQueryPredicateStepTypeString)
                    continue;
                const char *value =
                    ts_query_string_value_for_id(s->query, steps[arg].value_id, &ignored);
                bool matches = s->predicate(name, s->source + start, end_byte - start, value);
                if (negative && !matches)
                    found = false;
                if (!negative && matches)
                    found = true;
            }
            if (!found)
                return false;
        }
    }
    return true;
}
// Preserve disjoint included ranges when Markdown block continuation markers split inline text.
static bool append_range(TSRange **ranges, uint32_t *count, uint32_t *capacity, TSRange range) {
    if (range.start_byte >= range.end_byte)
        return true;
    if (*count == *capacity) {
        uint32_t next_capacity = *capacity ? *capacity * 2 : 64;
        TSRange *next = realloc(*ranges, sizeof(TSRange) * next_capacity);
        if (!next)
            return false;
        *ranges = next;
        *capacity = next_capacity;
    }
    (*ranges)[(*count)++] = range;
    return true;
}
bool mp_syntax_parse(MPSyntax *s, const char *source, uint32_t length) {
    // Represent the replacement as a single UTF-8 edit, rounded to scalar boundaries.
    if (s->tree && s->source) {
        uint32_t prefix = 0, old_end = s->length, new_end = length;
        while (prefix < old_end && prefix < new_end && s->source[prefix] == source[prefix])
            prefix++;
        while (prefix > 0 && prefix < length && ((unsigned char)source[prefix] & 0xc0) == 0x80)
            prefix--;
        while (old_end > prefix && new_end > prefix &&
               s->source[old_end - 1] == source[new_end - 1]) {
            old_end--;
            new_end--;
        }
        while (new_end < length && ((unsigned char)source[new_end] & 0xc0) == 0x80) {
            old_end++;
            new_end++;
        }
        TSInputEdit edit = {prefix,
                            old_end,
                            new_end,
                            point_at(s->source, prefix),
                            point_at(s->source, old_end),
                            point_at(source, new_end)};
        ts_tree_edit(s->tree, &edit);
    }
    char *next_source = malloc((size_t)length + 1);
    if (!next_source) {
        if (s->tree)
            ts_tree_delete(s->tree);
        s->tree = NULL;
        return false;
    }
    memcpy(next_source, source, length);
    next_source[length] = 0;
    TSTree *tree = ts_parser_parse_string(s->parser, s->tree, next_source, length);
    if (!tree) {
        free(next_source);
        if (s->tree)
            ts_tree_delete(s->tree);
        s->tree = NULL;
        return false;
    }
    if (s->tree)
        ts_tree_delete(s->tree);
    free(s->source);
    s->source = next_source;
    s->length = length;
    s->tree = tree;
    s->count = 0;
    TSQueryCursor *cursor = ts_query_cursor_new();
    ts_query_cursor_exec(cursor, s->query, ts_tree_root_node(tree));
    TSQueryMatch match;
    while (ts_query_cursor_next_match(cursor, &match)) {
        if (!predicates_match(s, &match))
            continue;
        for (uint32_t c = 0; c < match.capture_count; c++) {
            if (s->count == s->capacity) {
                uint32_t capacity = s->capacity ? s->capacity * 2 : 256;
                MPSpan *spans = realloc(s->spans, sizeof(MPSpan) * capacity);
                if (!spans) {
                    ts_query_cursor_delete(cursor);
                    return false;
                }
                s->capacity = capacity;
                s->spans = spans;
            }
            TSQueryCapture capture = match.captures[c];
            s->spans[s->count++] = (MPSpan){ts_node_start_byte(capture.node),
                                            ts_node_end_byte(capture.node), capture.index};
        }
    }
    ts_query_cursor_delete(cursor);
    // Markdown has separate block and inline grammars. Only parse inline nodes,
    // preserving code fences and absolute source offsets.
    if (s->inline_syntax) {
        TSRange *ranges = NULL;
        uint32_t range_count = 0, range_capacity = 0;
        TSTreeCursor tree_cursor = ts_tree_cursor_new(ts_tree_root_node(tree));
        bool done = false;
        while (!done) {
            TSNode node = ts_tree_cursor_current_node(&tree_cursor);
            if (!strcmp(ts_node_type(node), "inline") ||
                !strcmp(ts_node_type(node), "pipe_table_cell")) {
                TSRange range = {ts_node_start_point(node), ts_node_end_point(node),
                                 ts_node_start_byte(node), ts_node_end_byte(node)};
                uint32_t children = ts_node_named_child_count(node);
                bool included = true;
                for (uint32_t i = 0; i < children; i++) {
                    TSNode child = ts_node_named_child(node, i);
                    range.end_point = ts_node_start_point(child);
                    range.end_byte = ts_node_start_byte(child);
                    if (!append_range(&ranges, &range_count, &range_capacity, range)) {
                        included = false;
                        break;
                    }
                    range.start_point = ts_node_end_point(child);
                    range.start_byte = ts_node_end_byte(child);
                }
                range.end_point = ts_node_end_point(node);
                range.end_byte = ts_node_end_byte(node);
                if (!included || !append_range(&ranges, &range_count, &range_capacity, range)) {
                    free(ranges);
                    ts_tree_cursor_delete(&tree_cursor);
                    return false;
                }
            } else if (ts_tree_cursor_goto_first_child(&tree_cursor))
                continue;
            while (!ts_tree_cursor_goto_next_sibling(&tree_cursor)) {
                if (!ts_tree_cursor_goto_parent(&tree_cursor)) {
                    done = true;
                    break;
                }
            }
        }
        ts_tree_cursor_delete(&tree_cursor);
        if (range_count) {
            ts_parser_set_included_ranges(s->inline_syntax->parser, ranges, range_count);
            if (!mp_syntax_parse(s->inline_syntax, source, length)) {
                free(ranges);
                return false;
            }
        } else
            s->inline_syntax->count = 0;
        free(ranges);
    }
    return true;
}
uint32_t mp_syntax_count(const MPSyntax *s) {
    return s->count + (s->inline_syntax ? s->inline_syntax->count : 0);
}
const char *mp_syntax_capture(const MPSyntax *s, uint32_t index, uint32_t *start, uint32_t *end) {
    if (index >= s->count) {
        if (s->inline_syntax)
            return mp_syntax_capture(s->inline_syntax, index - s->count, start, end);
        return NULL;
    }
    MPSpan span = s->spans[index];
    *start = span.start;
    *end = span.end;
    uint32_t length;
    const char *name = ts_query_capture_name_for_id(s->query, span.capture, &length);
    static _Thread_local char capture_name[256];
    if (length > 255)
        length = 255;
    memcpy(capture_name, name, length);
    capture_name[length] = 0;
    return capture_name;
}
