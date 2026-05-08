#ifndef MINICC_AST_H
#define MINICC_AST_H

#include "common.h"

ASTNode *ast_alloc(void);
void ast_free_all(void);
void nodelist_init(NodeList *list);
void nodelist_push(NodeList *list, ASTNode *node);

#endif
