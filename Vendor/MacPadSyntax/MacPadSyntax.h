#ifndef MACPAD_SYNTAX_H
#define MACPAD_SYNTAX_H
#include <stdbool.h>
#include <stdint.h>
typedef struct MPSyntax MPSyntax;
typedef bool (*MPPredicate)(const char *, const char *, uint32_t, const char *);
MPSyntax *mp_syntax_new(const char *language, MPPredicate predicate);
void mp_syntax_delete(MPSyntax *syntax);
bool mp_syntax_parse(MPSyntax *syntax, const char *source, uint32_t length);
uint32_t mp_syntax_count(const MPSyntax *syntax);
const char *mp_syntax_capture(const MPSyntax *syntax, uint32_t index, uint32_t *start,
                              uint32_t *end);
const char *mp_syntax_error(void);
#endif
