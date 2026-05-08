#ifndef MINICC_PARSER_H
#define MINICC_PARSER_H

#include "common.h"
#include "lexer.h"
#include "ast.h"

typedef struct {
    Token *tokens;
    int count;
    int pos;
    int had_error;
} Parser;

void parser_init(Parser *p, Token *tokens, int count);
ASTNode *parse_program(Parser *p);

#endif
