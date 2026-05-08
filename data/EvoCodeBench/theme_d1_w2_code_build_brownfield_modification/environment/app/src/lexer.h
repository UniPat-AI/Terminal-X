#ifndef MINICC_LEXER_H
#define MINICC_LEXER_H

#include "common.h"

typedef struct {
    const char *source;
    int pos;
    int line;
    int col;
    Token tokens[MAX_TOKENS];
    int token_count;
} Lexer;

void lexer_init(Lexer *lex, const char *source);
int lexer_tokenize(Lexer *lex);
const char *token_type_name(TokenType t);

#endif
