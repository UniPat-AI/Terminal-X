#!/bin/bash
# Round 1 Oracle: build the first cut of flowctl.
set -eu

cd /app

mkdir -p cmd/flowctl internal/config internal/pipeline internal/source internal/sink internal/stages

#############################
# go.mod (module, no deps)
#############################
cat > go.mod <<'EOF'
module example.com/flowctl

go 1.22
EOF

#############################
# internal/config/config.go
#############################
cat > internal/config/config.go <<'EOF'
package config

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type Config struct {
	InputPath   string
	InputFormat string
	Stages      []StageConfig
	OutputPath  string
	OutputFmt   string
	OutCols     []string // non-nil means explicit schema
	Dir         string
}

type StageConfig struct {
	Type   string
	Filter *FilterConfig
	Proj   *ProjectConfig
	Sort   *SortConfig
	Limit  *LimitConfig
}

type FilterConfig struct {
	Column string
	Op     string
	Value  string
}

type ProjectConfig struct {
	Columns []ProjectColumn
}

type ProjectColumn struct {
	Name string
	As   string
}

type SortConfig struct {
	Keys []SortKey
}

type SortKey struct {
	Column string
	Order  string // asc|desc
	As     string // string|number
}

type LimitConfig struct {
	Count int
}

func Load(path string) (*Config, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("config: cannot read %s: %v", path, err)
	}
	root, err := parseYAML(string(b))
	if err != nil {
		return nil, fmt.Errorf("config: %v", err)
	}
	m, ok := root.(map[string]any)
	if !ok {
		return nil, errors.New("config: top-level must be a mapping")
	}
	cfg := &Config{Dir: filepath.Dir(path)}
	in, ok := m["input"].(map[string]any)
	if !ok {
		return nil, errors.New("config: missing input")
	}
	ipath, _ := in["path"].(string)
	ifmt, _ := in["format"].(string)
	if ipath == "" || ifmt == "" {
		return nil, errors.New("config: input.path and input.format are required")
	}
	if ifmt != "csv" && ifmt != "ndjson" {
		return nil, fmt.Errorf("config: unsupported input format %q", ifmt)
	}
	cfg.InputFormat = ifmt
	cfg.InputPath = resolvePath(cfg.Dir, ipath)

	out, ok := m["output"].(map[string]any)
	if !ok {
		return nil, errors.New("config: missing output")
	}
	opath, _ := out["path"].(string)
	ofmt, _ := out["format"].(string)
	if opath == "" || ofmt == "" {
		return nil, errors.New("config: output.path and output.format are required")
	}
	if ofmt != "jsonl" {
		return nil, fmt.Errorf("config: unsupported output format %q", ofmt)
	}
	cfg.OutputFmt = ofmt
	if opath == "-" {
		cfg.OutputPath = "-"
	} else {
		cfg.OutputPath = resolvePath(cfg.Dir, opath)
	}
	if colsRaw, ok := out["columns"]; ok && colsRaw != nil {
		colsList, ok := colsRaw.([]any)
		if !ok {
			return nil, errors.New("config: output.columns must be a list")
		}
		for i, c := range colsList {
			s, ok := c.(string)
			if !ok {
				return nil, fmt.Errorf("config: output.columns[%d] must be a string", i)
			}
			cfg.OutCols = append(cfg.OutCols, s)
		}
		if cfg.OutCols == nil {
			cfg.OutCols = []string{}
		}
	}

	stagesRaw, ok := m["stages"]
	if !ok {
		return nil, errors.New("config: missing stages")
	}
	if stagesRaw == nil {
		return cfg, nil
	}
	stagesList, ok := stagesRaw.([]any)
	if !ok {
		return nil, errors.New("config: stages must be a list")
	}
	for i, raw := range stagesList {
		sm, ok := raw.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("config: stages[%d] must be a mapping", i)
		}
		typ, _ := sm["type"].(string)
		sc := StageConfig{Type: typ}
		switch typ {
		case "filter":
			where, ok := sm["where"].(map[string]any)
			if !ok {
				return nil, fmt.Errorf("config: stages[%d] filter: missing where", i)
			}
			col, _ := where["column"].(string)
			op, _ := where["op"].(string)
			if col == "" || op == "" {
				return nil, fmt.Errorf("config: stages[%d] filter: column and op required", i)
			}
			switch op {
			case "==", "!=", "<", "<=", ">", ">=":
			default:
				return nil, fmt.Errorf("config: stages[%d] filter: unknown op %q", i, op)
			}
			valAny, has := where["value"]
			if !has {
				return nil, fmt.Errorf("config: stages[%d] filter: value required", i)
			}
			sc.Filter = &FilterConfig{Column: col, Op: op, Value: scalarToString(valAny)}
		case "project":
			colsRaw, ok := sm["columns"].([]any)
			if !ok {
				return nil, fmt.Errorf("config: stages[%d] project: columns must be a list", i)
			}
			pc := &ProjectConfig{}
			seen := map[string]bool{}
			for j, c := range colsRaw {
				switch v := c.(type) {
				case string:
					if seen[v] {
						return nil, fmt.Errorf("config: stages[%d] project: rename collision for %q", i, v)
					}
					seen[v] = true
					pc.Columns = append(pc.Columns, ProjectColumn{Name: v, As: v})
				case map[string]any:
					name, _ := v["name"].(string)
					as, _ := v["as"].(string)
					if name == "" {
						return nil, fmt.Errorf("config: stages[%d] project col %d: name required", i, j)
					}
					outName := name
					if as != "" {
						outName = as
					}
					if seen[outName] {
						return nil, fmt.Errorf("config: stages[%d] project: rename collision for %q", i, outName)
					}
					seen[outName] = true
					pc.Columns = append(pc.Columns, ProjectColumn{Name: name, As: outName})
				default:
					return nil, fmt.Errorf("config: stages[%d] project col %d: bad type", i, j)
				}
			}
			sc.Proj = pc
		case "sort":
			keysRaw, ok := sm["keys"].([]any)
			if !ok {
				return nil, fmt.Errorf("config: stages[%d] sort: keys must be a list", i)
			}
			sck := &SortConfig{}
			for j, c := range keysRaw {
				km, ok := c.(map[string]any)
				if !ok {
					return nil, fmt.Errorf("config: stages[%d] sort key %d: must be mapping", i, j)
				}
				col, _ := km["column"].(string)
				if col == "" {
					return nil, fmt.Errorf("config: stages[%d] sort key %d: column required", i, j)
				}
				order, _ := km["order"].(string)
				if order == "" {
					order = "asc"
				}
				if order != "asc" && order != "desc" {
					return nil, fmt.Errorf("config: stages[%d] sort key %d: order must be asc|desc", i, j)
				}
				as, _ := km["as"].(string)
				if as == "" {
					as = "string"
				}
				if as != "string" && as != "number" {
					return nil, fmt.Errorf("config: stages[%d] sort key %d: as must be string|number", i, j)
				}
				sck.Keys = append(sck.Keys, SortKey{Column: col, Order: order, As: as})
			}
			sc.Sort = sck
		case "limit":
			cntAny, has := sm["count"]
			if !has {
				return nil, fmt.Errorf("config: stages[%d] limit: count required", i)
			}
			var cnt int
			switch v := cntAny.(type) {
			case int64:
				cnt = int(v)
			case float64:
				cnt = int(v)
			case string:
				n, err := strconv.Atoi(v)
				if err != nil {
					return nil, fmt.Errorf("config: stages[%d] limit: count must be an integer", i)
				}
				cnt = n
			default:
				return nil, fmt.Errorf("config: stages[%d] limit: count must be an integer", i)
			}
			if cnt < 0 {
				return nil, fmt.Errorf("config: stages[%d] limit: count must be >= 0", i)
			}
			sc.Limit = &LimitConfig{Count: cnt}
		default:
			return nil, fmt.Errorf("config: stages[%d] unknown type %q", i, typ)
		}
		cfg.Stages = append(cfg.Stages, sc)
	}
	return cfg, nil
}

func scalarToString(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case bool:
		return strconv.FormatBool(t)
	case int64:
		return strconv.FormatInt(t, 10)
	case float64:
		return strconv.FormatFloat(t, 'f', -1, 64)
	default:
		return fmt.Sprint(v)
	}
}

func resolvePath(dir, p string) string {
	if filepath.IsAbs(p) {
		return p
	}
	return filepath.Join(dir, p)
}

// --- minimal YAML parser --- ONLY the subset we need for flowctl configs.

type yamlLine struct {
	indent int
	text   string
}

func parseYAML(src string) (any, error) {
	lines := []yamlLine{}
	for _, raw := range strings.Split(src, "\n") {
		trimmed := stripComment(raw)
		if strings.TrimSpace(trimmed) == "" {
			continue
		}
		indent := 0
		for indent < len(trimmed) && trimmed[indent] == ' ' {
			indent++
		}
		lines = append(lines, yamlLine{indent: indent, text: trimmed[indent:]})
	}
	val, _, err := parseBlock(lines, 0, 0)
	return val, err
}

func stripComment(s string) string {
	inStr := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '"' {
			j := i - 1
			bs := 0
			for j >= 0 && s[j] == '\\' {
				bs++
				j--
			}
			if bs%2 == 0 {
				inStr = !inStr
			}
			continue
		}
		if c == '#' && !inStr {
			return s[:i]
		}
	}
	return s
}

func parseBlock(lines []yamlLine, start, indent int) (any, int, error) {
	if start >= len(lines) {
		return nil, start, nil
	}
	cur := lines[start]
	if cur.indent < indent {
		return nil, start, nil
	}
	if strings.HasPrefix(cur.text, "- ") || cur.text == "-" {
		return parseSeq(lines, start, cur.indent)
	}
	return parseMap(lines, start, cur.indent)
}

func parseMap(lines []yamlLine, start, indent int) (map[string]any, int, error) {
	m := map[string]any{}
	i := start
	for i < len(lines) {
		cur := lines[i]
		if cur.indent < indent {
			break
		}
		if cur.indent > indent {
			return nil, i, fmt.Errorf("unexpected indent at %q", cur.text)
		}
		key, rest, err := splitKey(cur.text)
		if err != nil {
			return nil, i, err
		}
		if rest == "" {
			if i+1 < len(lines) && lines[i+1].indent > indent {
				child, ni, err := parseBlock(lines, i+1, lines[i+1].indent)
				if err != nil {
					return nil, i, err
				}
				m[key] = child
				i = ni
				continue
			}
			m[key] = nil
			i++
			continue
		}
		// inline value: could be a scalar OR a flow list like [a, b, c]
		m[key] = parseInlineValue(rest)
		i++
	}
	return m, i, nil
}

func parseSeq(lines []yamlLine, start, indent int) ([]any, int, error) {
	var out []any
	i := start
	for i < len(lines) {
		cur := lines[i]
		if cur.indent < indent {
			break
		}
		if cur.indent > indent {
			return nil, i, fmt.Errorf("unexpected indent at %q", cur.text)
		}
		if !strings.HasPrefix(cur.text, "- ") && cur.text != "-" {
			break
		}
		var rest string
		if cur.text == "-" {
			rest = ""
		} else {
			rest = cur.text[2:]
		}
		if rest == "" {
			if i+1 < len(lines) && lines[i+1].indent > indent {
				child, ni, err := parseBlock(lines, i+1, lines[i+1].indent)
				if err != nil {
					return nil, i, err
				}
				out = append(out, child)
				i = ni
				continue
			}
			out = append(out, nil)
			i++
			continue
		}
		if key, _, err := splitKey(rest); err == nil && key != "" {
			pseudo := []yamlLine{{indent: indent + 2, text: rest}}
			for j := i + 1; j < len(lines); j++ {
				if lines[j].indent <= indent {
					break
				}
				pseudo = append(pseudo, lines[j])
			}
			base := pseudo[0].indent
			for k := range pseudo {
				pseudo[k].indent = pseudo[k].indent - base + indent + 2
			}
			child, ni, err := parseMap(pseudo, 0, indent+2)
			if err != nil {
				return nil, i, err
			}
			out = append(out, child)
			i += ni
			continue
		}
		out = append(out, parseInlineValue(rest))
		i++
	}
	return out, i, nil
}

func splitKey(s string) (string, string, error) {
	inStr := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '"' {
			inStr = !inStr
			continue
		}
		if c == ':' && !inStr {
			if i+1 == len(s) {
				return strings.TrimSpace(s[:i]), "", nil
			}
			if s[i+1] == ' ' || s[i+1] == '\t' {
				return strings.TrimSpace(s[:i]), strings.TrimSpace(s[i+2:]), nil
			}
		}
	}
	return "", "", fmt.Errorf("expected key: value in %q", s)
}

// parseInlineValue handles scalars and flow-style lists like [a, b, c].
func parseInlineValue(s string) any {
	s = strings.TrimSpace(s)
	if s == "[]" {
		return []any{}
	}
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
		inner := strings.TrimSpace(s[1 : len(s)-1])
		if inner == "" {
			return []any{}
		}
		items := splitFlow(inner)
		out := make([]any, 0, len(items))
		for _, it := range items {
			out = append(out, parseScalar(strings.TrimSpace(it)))
		}
		return out
	}
	return parseScalar(s)
}

func splitFlow(s string) []string {
	var out []string
	depth := 0
	inStr := false
	cur := strings.Builder{}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '"' {
			inStr = !inStr
			cur.WriteByte(c)
			continue
		}
		if !inStr {
			if c == '[' || c == '{' {
				depth++
			} else if c == ']' || c == '}' {
				depth--
			} else if c == ',' && depth == 0 {
				out = append(out, cur.String())
				cur.Reset()
				continue
			}
		}
		cur.WriteByte(c)
	}
	if cur.Len() > 0 {
		out = append(out, cur.String())
	}
	return out
}

func parseScalar(s string) any {
	s = strings.TrimSpace(s)
	if s == "[]" {
		return []any{}
	}
	if s == "{}" {
		return map[string]any{}
	}
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		u, err := unquote(s)
		if err == nil {
			return u
		}
	}
	if s == "true" {
		return true
	}
	if s == "false" {
		return false
	}
	if s == "null" || s == "~" {
		return nil
	}
	if i, err := strconv.ParseInt(s, 10, 64); err == nil {
		return i
	}
	if f, err := strconv.ParseFloat(s, 64); err == nil {
		return f
	}
	return s
}

func unquote(s string) (string, error) {
	if len(s) < 2 || s[0] != '"' || s[len(s)-1] != '"' {
		return "", errors.New("not quoted")
	}
	var b strings.Builder
	for i := 1; i < len(s)-1; i++ {
		c := s[i]
		if c == '\\' && i+1 < len(s)-1 {
			nxt := s[i+1]
			switch nxt {
			case 'n':
				b.WriteByte('\n')
			case 't':
				b.WriteByte('\t')
			case 'r':
				b.WriteByte('\r')
			case '"':
				b.WriteByte('"')
			case '\\':
				b.WriteByte('\\')
			default:
				b.WriteByte(nxt)
			}
			i++
			continue
		}
		b.WriteByte(c)
	}
	return b.String(), nil
}
EOF

#############################
# internal/source/source.go
#############################
cat > internal/source/source.go <<'EOF'
package source

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

type Record struct {
	Names  []string
	Values []string
	Row    int
}

func Read(format, path string) ([]Record, error) {
	switch format {
	case "csv":
		return readCSV(path)
	case "ndjson":
		return readNDJSON(path)
	}
	return nil, fmt.Errorf("unsupported format %q", format)
}

func readCSV(path string) ([]Record, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	r := csv.NewReader(f)
	r.FieldsPerRecord = -1
	var header []string
	var recs []Record
	rowIdx := 0
	for {
		row, e := r.Read()
		if e == io.EOF {
			break
		}
		if e != nil {
			return nil, e
		}
		rowIdx++
		if header == nil {
			header = append([]string(nil), row...)
			continue
		}
		if len(row) != len(header) {
			return nil, fmt.Errorf("row %d has %d columns, expected %d", rowIdx, len(row), len(header))
		}
		rec := Record{
			Names:  append([]string(nil), header...),
			Values: append([]string(nil), row...),
			Row:    rowIdx - 1,
		}
		recs = append(recs, rec)
	}
	return recs, nil
}

func readNDJSON(path string) ([]Record, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 1024*1024), 16*1024*1024)
	var recs []Record
	lineNo := 0
	recNo := 0
	for scanner.Scan() {
		lineNo++
		line := scanner.Text()
		if strings.TrimSpace(line) == "" {
			continue
		}
		// Use json.Decoder with json.UseNumber to catch numeric values; we
		// require strings-only, so we'll parse into []any via a decoder
		// that preserves key order.
		names, values, err := decodeJSONObject(line)
		if err != nil {
			return nil, fmt.Errorf("ndjson line %d: %v", lineNo, err)
		}
		recNo++
		recs = append(recs, Record{Names: names, Values: values, Row: recNo})
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	return recs, nil
}

// decodeJSONObject parses a single JSON object while preserving key order.
// All values must be JSON strings.
func decodeJSONObject(line string) ([]string, []string, error) {
	dec := json.NewDecoder(strings.NewReader(line))
	t, err := dec.Token()
	if err != nil {
		return nil, nil, err
	}
	if d, ok := t.(json.Delim); !ok || d != '{' {
		return nil, nil, errors.New("expected object")
	}
	var names, values []string
	for dec.More() {
		kt, err := dec.Token()
		if err != nil {
			return nil, nil, err
		}
		key, ok := kt.(string)
		if !ok {
			return nil, nil, errors.New("non-string key")
		}
		vt, err := dec.Token()
		if err != nil {
			return nil, nil, err
		}
		sv, ok := vt.(string)
		if !ok {
			return nil, nil, fmt.Errorf("value for key %q is not a string", key)
		}
		names = append(names, key)
		values = append(values, sv)
	}
	et, err := dec.Token()
	if err != nil {
		return nil, nil, err
	}
	if d, ok := et.(json.Delim); !ok || d != '}' {
		return nil, nil, errors.New("expected closing brace")
	}
	return names, values, nil
}
EOF

#############################
# internal/stages/stages.go
#############################
cat > internal/stages/stages.go <<'EOF'
package stages

import (
	"fmt"
	"io"
	"sort"
	"strconv"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/source"
)

type Counters struct {
	DroppedNonNumeric int
	DroppedMissing    int
}

type Context struct {
	Strict   bool
	Stderr   io.Writer
	Counters *Counters
	// per-filter state for "first-seen missing column" message suppression
	missingSeen map[string]bool
}

func NewContext(strict bool, stderr io.Writer) *Context {
	return &Context{
		Strict:      strict,
		Stderr:      stderr,
		Counters:    &Counters{},
		missingSeen: map[string]bool{},
	}
}

func Apply(ctx *Context, sc config.StageConfig, recs []source.Record) ([]source.Record, error) {
	switch sc.Type {
	case "filter":
		return applyFilter(ctx, sc.Filter, recs)
	case "project":
		return applyProject(sc.Proj, recs), nil
	case "sort":
		return applySort(sc.Sort, recs)
	case "limit":
		return applyLimit(sc.Limit, recs), nil
	}
	return nil, fmt.Errorf("unknown stage type %q", sc.Type)
}

func applyFilter(ctx *Context, cfg *config.FilterConfig, in []source.Record) ([]source.Record, error) {
	out := make([]source.Record, 0, len(in))
	for _, rec := range in {
		idx := indexOf(rec.Names, cfg.Column)
		if idx < 0 {
			ctx.Counters.DroppedMissing++
			if !ctx.missingSeen[cfg.Column] {
				fmt.Fprintf(ctx.Stderr, "flowctl: filter: missing column %s\n", cfg.Column)
				ctx.missingSeen[cfg.Column] = true
			}
			if ctx.Strict {
				return nil, fmt.Errorf("strict: missing column %s", cfg.Column)
			}
			continue
		}
		got := rec.Values[idx]
		keep := false
		switch cfg.Op {
		case "==":
			keep = got == cfg.Value
		case "!=":
			keep = got != cfg.Value
		case "<", "<=", ">", ">=":
			a, errA := parseFiniteFloat(got)
			b, errB := parseFiniteFloat(cfg.Value)
			if errA != nil || errB != nil {
				ctx.Counters.DroppedNonNumeric++
				fmt.Fprintf(ctx.Stderr, "flowctl: filter: drop non-numeric row %d\n", rec.Row)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: non-numeric row %d", rec.Row)
				}
				continue
			}
			switch cfg.Op {
			case "<":
				keep = a < b
			case "<=":
				keep = a <= b
			case ">":
				keep = a > b
			case ">=":
				keep = a >= b
			}
		}
		if keep {
			out = append(out, rec)
		}
	}
	return out, nil
}

func applyProject(cfg *config.ProjectConfig, in []source.Record) []source.Record {
	out := make([]source.Record, 0, len(in))
	for _, rec := range in {
		nr := source.Record{Row: rec.Row}
		for _, col := range cfg.Columns {
			idx := indexOf(rec.Names, col.Name)
			val := ""
			if idx >= 0 {
				val = rec.Values[idx]
			}
			nr.Names = append(nr.Names, col.As)
			nr.Values = append(nr.Values, val)
		}
		out = append(out, nr)
	}
	return out
}

func applyLimit(cfg *config.LimitConfig, in []source.Record) []source.Record {
	if cfg.Count >= len(in) {
		return in
	}
	return in[:cfg.Count]
}

func applySort(cfg *config.SortConfig, in []source.Record) ([]source.Record, error) {
	type wrap struct {
		rec source.Record
		idx int
	}
	w := make([]wrap, len(in))
	for i, r := range in {
		w[i] = wrap{r, i}
	}
	var sortErr error
	less := func(a, b int) bool {
		ra, rb := w[a].rec, w[b].rec
		for _, k := range cfg.Keys {
			ia := indexOf(ra.Names, k.Column)
			ib := indexOf(rb.Names, k.Column)
			av, bv := "", ""
			if ia >= 0 {
				av = ra.Values[ia]
			}
			if ib >= 0 {
				bv = rb.Values[ib]
			}
			if k.As == "number" {
				af, errA := parseFiniteFloat(av)
				bf, errB := parseFiniteFloat(bv)
				if errA != nil || errB != nil {
					sortErr = fmt.Errorf("sort: non-numeric value in column %q", k.Column)
					return false
				}
				if af == bf {
					continue
				}
				if k.Order == "asc" {
					return af < bf
				}
				return af > bf
			}
			if av == bv {
				continue
			}
			if k.Order == "asc" {
				return av < bv
			}
			return av > bv
		}
		// equal on all keys: use original index for stability
		return w[a].idx < w[b].idx
	}
	sort.SliceStable(w, less)
	if sortErr != nil {
		return nil, sortErr
	}
	out := make([]source.Record, len(w))
	for i, x := range w {
		out[i] = x.rec
	}
	return out, nil
}

func indexOf(ss []string, s string) int {
	for i, v := range ss {
		if v == s {
			return i
		}
	}
	return -1
}

func parseFiniteFloat(s string) (float64, error) {
	f, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return 0, err
	}
	if f != f { // NaN
		return 0, fmt.Errorf("NaN")
	}
	if f > 1e308 || f < -1e308 || (f == 1e309-1e309) {
		// treat Inf as non-finite
	}
	// ParseFloat may accept "Inf"; strconv returns err for nothing else.
	if s == "NaN" || s == "nan" || s == "+Inf" || s == "-Inf" || s == "Inf" || s == "inf" {
		return 0, fmt.Errorf("non-finite")
	}
	return f, nil
}
EOF

#############################
# internal/sink/jsonl.go
#############################
cat > internal/sink/jsonl.go <<'EOF'
package sink

import (
	"bufio"
	"io"
	"os"
	"strconv"
	"strings"

	"example.com/flowctl/internal/source"
)

func Write(path string, recs []source.Record, schema []string, stdout io.Writer) error {
	if path == "-" {
		w := bufio.NewWriter(stdout)
		defer w.Flush()
		for _, rec := range recs {
			if err := writeRec(w, rec, schema); err != nil {
				return err
			}
		}
		return nil
	}
	tmp := path + ".tmp"
	f, err := os.Create(tmp)
	if err != nil {
		return err
	}
	w := bufio.NewWriter(f)
	for _, rec := range recs {
		if err := writeRec(w, rec, schema); err != nil {
			f.Close()
			os.Remove(tmp)
			return err
		}
	}
	if err := w.Flush(); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}

func writeRec(w *bufio.Writer, rec source.Record, schema []string) error {
	var b strings.Builder
	b.WriteByte('{')
	if schema == nil {
		for i, name := range rec.Names {
			if i > 0 {
				b.WriteByte(',')
			}
			encString(&b, name)
			b.WriteByte(':')
			encString(&b, rec.Values[i])
		}
	} else {
		for i, name := range schema {
			if i > 0 {
				b.WriteByte(',')
			}
			encString(&b, name)
			b.WriteByte(':')
			idx := indexOf(rec.Names, name)
			val := ""
			if idx >= 0 {
				val = rec.Values[idx]
			}
			encString(&b, val)
		}
	}
	b.WriteByte('}')
	b.WriteByte('\n')
	_, err := w.WriteString(b.String())
	return err
}

func indexOf(ss []string, s string) int {
	for i, v := range ss {
		if v == s {
			return i
		}
	}
	return -1
}

func encString(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if c < 0x20 {
				b.WriteString("\\u")
				b.WriteString(pad4(strconv.FormatInt(int64(c), 16)))
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}

func pad4(s string) string {
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}
EOF

#############################
# internal/pipeline/pipeline.go
#############################
cat > internal/pipeline/pipeline.go <<'EOF'
package pipeline

import (
	"fmt"
	"io"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/sink"
	"example.com/flowctl/internal/source"
	"example.com/flowctl/internal/stages"
)

type Pipeline struct {
	Cfg    *config.Config
	Stderr io.Writer
	Stdout io.Writer
	Strict bool
}

func (p *Pipeline) Run() error {
	recs, err := source.Read(p.Cfg.InputFormat, p.Cfg.InputPath)
	if err != nil {
		return err
	}
	processed := len(recs)
	ctx := stages.NewContext(p.Strict, p.Stderr)
	cur := recs
	for _, s := range p.Cfg.Stages {
		cur, err = stages.Apply(ctx, s, cur)
		if err != nil {
			return err
		}
	}
	if err := sink.Write(p.Cfg.OutputPath, cur, p.Cfg.OutCols, p.Stdout); err != nil {
		return err
	}
	fmt.Fprintf(p.Stderr, "flowctl: processed=%d emitted=%d dropped_nonnumeric=%d dropped_missing=%d\n",
		processed, len(cur), ctx.Counters.DroppedNonNumeric, ctx.Counters.DroppedMissing)
	return nil
}
EOF

#############################
# cmd/flowctl/main.go
#############################
cat > cmd/flowctl/main.go <<'EOF'
package main

import (
	"fmt"
	"os"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/pipeline"
)

func main() {
	if err := realMain(os.Args[1:]); err != nil {
		fmt.Fprintf(os.Stderr, "flowctl: %v\n", err)
		os.Exit(1)
	}
}

func realMain(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: flowctl <command> [args]")
	}
	switch args[0] {
	case "run":
		return runCmd(args[1:])
	default:
		return fmt.Errorf("unknown command %q", args[0])
	}
}

func runCmd(args []string) error {
	var cfgPath string
	strict := false
	i := 0
	for i < len(args) {
		a := args[i]
		switch a {
		case "--config", "-c":
			if i+1 >= len(args) {
				return fmt.Errorf("--config requires a value")
			}
			cfgPath = args[i+1]
			i += 2
		case "--strict":
			strict = true
			i++
		default:
			if v, ok := stringAfter(a, "--config="); ok {
				cfgPath = v
				i++
				continue
			}
			return fmt.Errorf("unknown flag %q", a)
		}
	}
	if cfgPath == "" {
		return fmt.Errorf("--config is required")
	}
	cfg, err := config.Load(cfgPath)
	if err != nil {
		return err
	}
	p := &pipeline.Pipeline{Cfg: cfg, Stderr: os.Stderr, Stdout: os.Stdout, Strict: strict}
	return p.Run()
}

func stringAfter(s, prefix string) (string, bool) {
	if len(s) >= len(prefix) && s[:len(prefix)] == prefix {
		return s[len(prefix):], true
	}
	return "", false
}
EOF

cd /app
go build -o /app/flowctl ./cmd/flowctl

echo "round 1 solve.sh: built /app/flowctl"
