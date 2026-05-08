#!/bin/bash
set -e

###############################################################################
# Round 5: Extend query language with NOT operator and parenthesized expressions
###############################################################################

# 1. Update docs/analysis_rules.md - replace section 3 query language
python3 - << 'PYEOF'
with open('/app/docs/analysis_rules.md', 'r') as f:
    content = f.read()

# Find section 3 and replace it
idx3 = content.find('## 3. Query Language')
if idx3 < 0:
    print("ERROR: section 3 not found")
    exit(1)

# Find the next section boundary (--- or ## 4.)
idx_end = content.find('\n---\n', idx3)
if idx_end < 0:
    idx_end = content.find('\n## 4.', idx3)
if idx_end < 0:
    idx_end = len(content)

new_section3 = '''## 3. Query Language

### 3.1 Grammar

```
query      := or_expr
or_expr    := and_expr ("OR" and_expr)*
and_expr   := not_expr ("AND" not_expr)*
not_expr   := "NOT" not_expr | atom
atom       := "(" or_expr ")" | condition
condition  := field COMP_OP value
COMP_OP    := ">" | "<" | ">=" | "<=" | "==" | "!="
field      := "step" | "epoch" | "loss" | "lr" | "grad_norm" | "acc" | "event" | "ts"
value      := NUMBER | QUOTED_STRING | TIMESTAMP
NUMBER     := integer or float literal
QUOTED_STRING := '"' ... '"' (double-quoted string)
TIMESTAMP  := ISO 8601 format (e.g., 2024-01-15T10:30:00Z)
```

### 3.2 Operator Precedence

- `NOT` has the highest precedence (prefix, right-associative)
- `AND` binds tighter than `OR`
- Parentheses `(` `)` allow explicit grouping and override default precedence
- Evaluation: recursive descent following the grammar above

Example: `loss > 1.0 OR NOT grad_norm > 5.0 AND epoch == 3`
Parses as: `loss > 1.0 OR ((NOT grad_norm > 5.0) AND epoch == 3)`

Example: `(step < 5 OR step > 95) AND epoch == 0`
Parentheses group the OR, then AND with epoch condition.

### 3.3 Type Rules

- `step`, `epoch`: integer comparisons
- `loss`, `lr`, `grad_norm`, `acc`: float comparisons (tolerance 1e-9 for `==`)
- `event`: string comparisons (`==`, `!=` only)
- `ts`: timestamp comparisons (parse both sides as time, compare chronologically)

### 3.4 Output

JSON array of matching timeline entries (after reconstruction), sorted by `(epoch ASC, step ASC)`.

### 3.5 Error Handling

- Invalid query syntax (including mismatched parentheses): exit code 1, error message to stderr
- Unknown field name: exit code 1, error message to stderr
- Type mismatch (e.g., `event > 5`): exit code 1, error message to stderr
'''

content = content[:idx3] + new_section3 + content[idx_end:]

with open('/app/docs/analysis_rules.md', 'w') as f:
    f.write(content)
PYEOF

# 2. Replace internal/query/engine.go with new AST-based parser
cat > /app/internal/query/engine.go << 'GOEOF'
package query

import (
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
	"time"

	"mlforge/internal/types"
)

// AST node interface
type node interface {
	eval(e types.TimelineEntry) bool
}

type condNode struct {
	field, op, value string
}

type andNode struct {
	children []node
}

type orNode struct {
	children []node
}

type notNode struct {
	child node
}

func (c *condNode) eval(e types.TimelineEntry) bool {
	return evalCond(c.field, c.op, c.value, e)
}

func (n *andNode) eval(e types.TimelineEntry) bool {
	for _, ch := range n.children {
		if !ch.eval(e) {
			return false
		}
	}
	return true
}

func (n *orNode) eval(e types.TimelineEntry) bool {
	for _, ch := range n.children {
		if ch.eval(e) {
			return true
		}
	}
	return false
}

func (n *notNode) eval(e types.TimelineEntry) bool {
	return !n.child.eval(e)
}

// Tokenizer
func tokenize(s string) ([]string, error) {
	var toks []string
	i := 0
	for i < len(s) {
		if s[i] == ' ' || s[i] == '\t' {
			i++
			continue
		}
		if s[i] == '(' {
			toks = append(toks, "(")
			i++
			continue
		}
		if s[i] == ')' {
			toks = append(toks, ")")
			i++
			continue
		}
		if s[i] == '"' {
			j := i + 1
			for j < len(s) && s[j] != '"' {
				j++
			}
			if j >= len(s) {
				return nil, fmt.Errorf("unterminated string")
			}
			toks = append(toks, s[i:j+1])
			i = j + 1
			continue
		}
		if s[i] == '>' || s[i] == '<' || s[i] == '=' || s[i] == '!' {
			j := i + 1
			if j < len(s) && s[j] == '=' {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
			continue
		}
		j := i
		for j < len(s) && s[j] != ' ' && s[j] != '\t' && s[j] != '>' && s[j] != '<' && s[j] != '=' && s[j] != '!' && s[j] != '(' && s[j] != ')' {
			j++
		}
		toks = append(toks, s[i:j])
		i = j
	}
	return toks, nil
}

// Recursive descent parser
type parser struct {
	tokens []string
	pos    int
}

func (p *parser) peek() string {
	if p.pos >= len(p.tokens) {
		return ""
	}
	return p.tokens[p.pos]
}

func (p *parser) advance() string {
	t := p.tokens[p.pos]
	p.pos++
	return t
}

func (p *parser) parseOrExpr() (node, error) {
	left, err := p.parseAndExpr()
	if err != nil {
		return nil, err
	}
	children := []node{left}
	for p.pos < len(p.tokens) && strings.ToUpper(p.peek()) == "OR" {
		p.advance()
		right, err := p.parseAndExpr()
		if err != nil {
			return nil, err
		}
		children = append(children, right)
	}
	if len(children) == 1 {
		return children[0], nil
	}
	return &orNode{children: children}, nil
}

func (p *parser) parseAndExpr() (node, error) {
	left, err := p.parseNotExpr()
	if err != nil {
		return nil, err
	}
	children := []node{left}
	for p.pos < len(p.tokens) && strings.ToUpper(p.peek()) == "AND" {
		p.advance()
		right, err := p.parseNotExpr()
		if err != nil {
			return nil, err
		}
		children = append(children, right)
	}
	if len(children) == 1 {
		return children[0], nil
	}
	return &andNode{children: children}, nil
}

func (p *parser) parseNotExpr() (node, error) {
	if p.pos < len(p.tokens) && strings.ToUpper(p.peek()) == "NOT" {
		p.advance()
		child, err := p.parseNotExpr()
		if err != nil {
			return nil, err
		}
		return &notNode{child: child}, nil
	}
	return p.parseAtom()
}

func (p *parser) parseAtom() (node, error) {
	if p.pos >= len(p.tokens) {
		return nil, fmt.Errorf("unexpected end of query")
	}
	if p.peek() == "(" {
		p.advance() // consume (
		inner, err := p.parseOrExpr()
		if err != nil {
			return nil, err
		}
		if p.pos >= len(p.tokens) || p.peek() != ")" {
			return nil, fmt.Errorf("missing closing parenthesis")
		}
		p.advance() // consume )
		return inner, nil
	}
	return p.parseCond()
}

var validFields = map[string]bool{
	"step": true, "epoch": true, "loss": true, "lr": true,
	"grad_norm": true, "acc": true, "event": true, "ts": true,
}
var validOps = map[string]bool{">": true, "<": true, ">=": true, "<=": true, "==": true, "!=": true}

func (p *parser) parseCond() (node, error) {
	if p.pos+2 >= len(p.tokens) {
		return nil, fmt.Errorf("incomplete condition")
	}
	f := p.advance()
	o := p.advance()
	v := p.advance()
	if !validFields[f] {
		return nil, fmt.Errorf("unknown field: %s", f)
	}
	if !validOps[o] {
		return nil, fmt.Errorf("invalid operator: %s", o)
	}
	if f == "event" && o != "==" && o != "!=" {
		return nil, fmt.Errorf("event only supports == and !=")
	}
	return &condNode{field: f, op: o, value: v}, nil
}

func parseQuery(tokens []string) (node, error) {
	p := &parser{tokens: tokens, pos: 0}
	n, err := p.parseOrExpr()
	if err != nil {
		return nil, err
	}
	if p.pos < len(p.tokens) {
		return nil, fmt.Errorf("unexpected token: %s", p.tokens[p.pos])
	}
	return n, nil
}

func Execute(entries []types.TimelineEntry, qs string) ([]types.TimelineEntry, error) {
	toks, err := tokenize(qs)
	if err != nil {
		return nil, err
	}
	if len(toks) == 0 {
		return nil, fmt.Errorf("empty query")
	}
	root, err := parseQuery(toks)
	if err != nil {
		return nil, err
	}
	var res []types.TimelineEntry
	for _, ent := range entries {
		if root.eval(ent) {
			res = append(res, ent)
		}
	}
	sort.Slice(res, func(i, j int) bool {
		if res[i].Epoch != res[j].Epoch {
			return res[i].Epoch < res[j].Epoch
		}
		return res[i].Step < res[j].Step
	})
	return res, nil
}

func evalCond(field, op, value string, e types.TimelineEntry) bool {
	switch field {
	case "step":
		v, err := strconv.Atoi(value)
		if err != nil {
			return false
		}
		return cmpI(e.Step, op, v)
	case "epoch":
		v, err := strconv.Atoi(value)
		if err != nil {
			return false
		}
		return cmpI(e.Epoch, op, v)
	case "loss":
		if e.Loss == nil {
			return false
		}
		v, _ := strconv.ParseFloat(value, 64)
		return cmpF(*e.Loss, op, v)
	case "lr":
		if e.Lr == nil {
			return false
		}
		v, _ := strconv.ParseFloat(value, 64)
		return cmpF(*e.Lr, op, v)
	case "grad_norm":
		if e.GradNorm == nil {
			return false
		}
		v, _ := strconv.ParseFloat(value, 64)
		return cmpF(*e.GradNorm, op, v)
	case "acc":
		if e.Acc == nil {
			return false
		}
		v, _ := strconv.ParseFloat(value, 64)
		return cmpF(*e.Acc, op, v)
	case "event":
		val := strings.Trim(value, "\"")
		if op == "==" {
			return e.Event == val
		}
		return e.Event != val
	case "ts":
		val := strings.Trim(value, "\"")
		t1, e1 := time.Parse(time.RFC3339, e.Ts)
		t2, e2 := time.Parse(time.RFC3339, val)
		if e1 != nil || e2 != nil {
			return false
		}
		return cmpT(t1, op, t2)
	}
	return false
}

func cmpI(a int, op string, b int) bool {
	switch op {
	case ">":
		return a > b
	case "<":
		return a < b
	case ">=":
		return a >= b
	case "<=":
		return a <= b
	case "==":
		return a == b
	case "!=":
		return a != b
	}
	return false
}
func cmpF(a float64, op string, b float64) bool {
	switch op {
	case ">":
		return a > b
	case "<":
		return a < b
	case ">=":
		return a >= b
	case "<=":
		return a <= b
	case "==":
		return math.Abs(a-b) < 1e-9
	case "!=":
		return math.Abs(a-b) >= 1e-9
	}
	return false
}
func cmpT(a time.Time, op string, b time.Time) bool {
	switch op {
	case ">":
		return a.After(b)
	case "<":
		return a.Before(b)
	case ">=":
		return !a.Before(b)
	case "<=":
		return !a.After(b)
	case "==":
		return a.Equal(b)
	case "!=":
		return !a.Equal(b)
	}
	return false
}
GOEOF

# 3. Rebuild
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 5 build successful"
