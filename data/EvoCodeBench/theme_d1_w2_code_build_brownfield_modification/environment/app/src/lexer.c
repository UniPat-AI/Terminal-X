#include "lexer.h"
#include <stdarg.h>

void error_at(int line, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    fprintf(stderr, "error at line %d: ", line);
    vfprintf(stderr, fmt, args);
    fprintf(stderr, "\n");
    va_end(args);
}

static char peek(Lexer *lex) { return lex->source[lex->pos]; }

static char advance(Lexer *lex) {
    char c = lex->source[lex->pos++];
    if (c == '\n') { lex->line++; lex->col = 1; } else { lex->col++; }
    return c;
}

static int is_at_end(Lexer *lex) { return lex->source[lex->pos] == '\0'; }

static void skip_whitespace(Lexer *lex) {
    while (!is_at_end(lex)) {
        char c = peek(lex);
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            advance(lex);
        } else if (c == '/' && lex->source[lex->pos + 1] == '/') {
            while (!is_at_end(lex) && peek(lex) != '\n') advance(lex);
        } else {
            break;
        }
    }
}

static Token make_token(Lexer *lex, TokenType type, const char *text) {
    Token t;
    t.type = type;
    strncpy(t.text, text, MAX_STRING_LEN - 1);
    t.text[MAX_STRING_LEN - 1] = '\0';
    t.line = lex->line;
    t.col = lex->col;
    t.literal.ival = 0;
    return t;
}

static int add_token(Lexer *lex, Token t) {
    if (lex->token_count >= MAX_TOKENS) { error_at(lex->line, "too many tokens"); return -1; }
    lex->tokens[lex->token_count++] = t;
    return 0;
}

static int lex_number(Lexer *lex) {
    char buf[64]; int i = 0;
    while (!is_at_end(lex) && isdigit(peek(lex))) {
        if (i < 63) buf[i++] = advance(lex); else advance(lex);
    }
    buf[i] = '\0';
    Token t = make_token(lex, TOK_NUM, buf);
    t.literal.ival = strtoll(buf, NULL, 10);
    return add_token(lex, t);
}

static int lex_string(Lexer *lex) {
    advance(lex);
    char buf[MAX_STRING_LEN]; int i = 0;
    while (!is_at_end(lex) && peek(lex) != '"') {
        char c = advance(lex);
        if (c == '\\' && !is_at_end(lex)) {
            char esc = advance(lex);
            switch (esc) {
                case 'n':  c = '\n'; break;
                case 't':  c = '\t'; break;
                case '\\': c = '\\'; break;
                case '"':  c = '"';  break;
                default:   if (i < MAX_STRING_LEN - 1) buf[i++] = '\\'; c = esc; break;
            }
        }
        if (i < MAX_STRING_LEN - 1) buf[i++] = c;
    }
    if (is_at_end(lex)) { error_at(lex->line, "unterminated string"); return -1; }
    advance(lex);
    buf[i] = '\0';
    Token t = make_token(lex, TOK_STRING, buf);
    return add_token(lex, t);
}

static int lex_ident(Lexer *lex) {
    char buf[MAX_IDENT_LEN]; int i = 0;
    while (!is_at_end(lex) && (isalnum(peek(lex)) || peek(lex) == '_')) {
        if (i < MAX_IDENT_LEN - 1) buf[i++] = advance(lex); else advance(lex);
    }
    buf[i] = '\0';
    TokenType type = TOK_IDENT;
    if      (strcmp(buf, "if") == 0)       type = TOK_IF;
    else if (strcmp(buf, "else") == 0)     type = TOK_ELSE;
    else if (strcmp(buf, "while") == 0)    type = TOK_WHILE;
    else if (strcmp(buf, "return") == 0)   type = TOK_RETURN;
    else if (strcmp(buf, "fn") == 0)       type = TOK_FN;
    else if (strcmp(buf, "let") == 0)      type = TOK_LET;
    else if (strcmp(buf, "print") == 0)    type = TOK_PRINT;
    else if (strcmp(buf, "true") == 0)     type = TOK_TRUE;
    else if (strcmp(buf, "false") == 0)    type = TOK_FALSE;
    else if (strcmp(buf, "for") == 0)      type = TOK_FOR;
    else if (strcmp(buf, "in") == 0)       type = TOK_IN;
    else if (strcmp(buf, "of") == 0)       type = TOK_OF;
    else if (strcmp(buf, "break") == 0)    type = TOK_BREAK;
    else if (strcmp(buf, "continue") == 0) type = TOK_CONTINUE;
    Token t = make_token(lex, type, buf);
    return add_token(lex, t);
}

void lexer_init(Lexer *lex, const char *source) {
    lex->source = source; lex->pos = 0; lex->line = 1; lex->col = 1; lex->token_count = 0;
}

int lexer_tokenize(Lexer *lex) {
    while (!is_at_end(lex)) {
        skip_whitespace(lex);
        if (is_at_end(lex)) break;
        char c = peek(lex);
        if (isdigit(c)) { if (lex_number(lex) < 0) return -1; }
        else if (c == '"') { if (lex_string(lex) < 0) return -1; }
        else if (isalpha(c) || c == '_') { if (lex_ident(lex) < 0) return -1; }
        else {
            advance(lex);
            char buf[4] = {c, '\0', '\0', '\0'};
            TokenType type = TOK_ERROR;
            switch (c) {
                case '+': if (peek(lex)=='='){advance(lex);type=TOK_PLUS_ASSIGN;strcpy(buf,"+=");}else{type=TOK_PLUS;} break;
                case '-': if (peek(lex)=='='){advance(lex);type=TOK_MINUS_ASSIGN;strcpy(buf,"-=");}else{type=TOK_MINUS;} break;
                case '*': if (peek(lex)=='='){advance(lex);type=TOK_STAR_ASSIGN;strcpy(buf,"*=");}else{type=TOK_STAR;} break;
                case '/': if (peek(lex)=='='){advance(lex);type=TOK_SLASH_ASSIGN;strcpy(buf,"/=");}else{type=TOK_SLASH;} break;
                case '%': if (peek(lex)=='='){advance(lex);type=TOK_PERCENT_ASSIGN;strcpy(buf,"%=");}else{type=TOK_PERCENT;} break;
                case '(': type = TOK_LPAREN; break;
                case ')': type = TOK_RPAREN; break;
                case '{': type = TOK_LBRACE; break;
                case '}': type = TOK_RBRACE; break;
                case '[': type = TOK_LBRACKET; break;
                case ']': type = TOK_RBRACKET; break;
                case ';': type = TOK_SEMICOLON; break;
                case ',': type = TOK_COMMA; break;
                case '!': if (peek(lex)=='='){advance(lex);type=TOK_NEQ;strcpy(buf,"!=");}else{type=TOK_NOT;} break;
                case '=': if (peek(lex)=='='){advance(lex);type=TOK_EQ;strcpy(buf,"==");}else{type=TOK_ASSIGN;} break;
                case '<': if (peek(lex)=='='){advance(lex);type=TOK_LEQ;strcpy(buf,"<=");}else{type=TOK_LT;} break;
                case '>': if (peek(lex)=='='){advance(lex);type=TOK_GEQ;strcpy(buf,">=");}else{type=TOK_GT;} break;
                case '&': if (peek(lex)=='&'){advance(lex);type=TOK_AND;strcpy(buf,"&&");}
                          else{error_at(lex->line,"unexpected character '&'");return -1;} break;
                case '|': if (peek(lex)=='|'){advance(lex);type=TOK_OR;strcpy(buf,"||");}
                          else{error_at(lex->line,"unexpected character '|'");return -1;} break;
                default: error_at(lex->line, "unexpected character '%c'", c); return -1;
            }
            Token t = make_token(lex, type, buf);
            if (add_token(lex, t) < 0) return -1;
        }
    }
    Token eof = make_token(lex, TOK_EOF, "");
    return add_token(lex, eof);
}

const char *token_type_name(TokenType t) {
    switch (t) {
        case TOK_NUM: return "NUM"; case TOK_STRING: return "STRING"; case TOK_IDENT: return "IDENT";
        case TOK_PLUS: return "+"; case TOK_MINUS: return "-"; case TOK_STAR: return "*";
        case TOK_SLASH: return "/"; case TOK_PERCENT: return "%";
        case TOK_EQ: return "=="; case TOK_NEQ: return "!=";
        case TOK_LT: return "<"; case TOK_GT: return ">"; case TOK_LEQ: return "<="; case TOK_GEQ: return ">=";
        case TOK_ASSIGN: return "="; case TOK_AND: return "&&"; case TOK_OR: return "||"; case TOK_NOT: return "!";
        case TOK_LPAREN: return "("; case TOK_RPAREN: return ")";
        case TOK_LBRACE: return "{"; case TOK_RBRACE: return "}";
        case TOK_LBRACKET: return "["; case TOK_RBRACKET: return "]";
        case TOK_SEMICOLON: return ";"; case TOK_COMMA: return ",";
        case TOK_IF: return "if"; case TOK_ELSE: return "else"; case TOK_WHILE: return "while";
        case TOK_RETURN: return "return"; case TOK_FN: return "fn"; case TOK_LET: return "let";
        case TOK_PRINT: return "print"; case TOK_TRUE: return "true"; case TOK_FALSE: return "false";
        case TOK_FOR: return "for"; case TOK_IN: return "in";
        case TOK_BREAK: return "break"; case TOK_CONTINUE: return "continue";
        case TOK_PLUS_ASSIGN: return "+="; case TOK_MINUS_ASSIGN: return "-=";
        case TOK_STAR_ASSIGN: return "*="; case TOK_SLASH_ASSIGN: return "/=";
        case TOK_PERCENT_ASSIGN: return "%=";
        case TOK_EOF: return "EOF"; case TOK_ERROR: return "ERROR";
        default: return "UNKNOWN";
    }
}
