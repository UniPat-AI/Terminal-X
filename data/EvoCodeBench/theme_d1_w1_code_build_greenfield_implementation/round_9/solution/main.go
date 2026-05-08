package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"syscall"
	"unicode/utf8"
)

// ---------- spec types ----------

type jobSpec struct {
	Name    string
	Command string
	Deps    []string
	Workdir string
	Env     map[string]string
}

type parsedSpec struct {
	Jobs []*jobSpec
}

var nameRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_-]*$`)
var envKeyRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

var allowedTopKeys = map[string]bool{"jobs": true}
var allowedJobKeys = map[string]bool{
	"name": true, "command": true, "deps": true, "workdir": true, "env": true,
}

type specError struct {
	Code    string
	Message string
}

func (e *specError) Error() string { return e.Code + ": " + e.Message }

func perr(format string, a ...interface{}) *specError {
	return &specError{Code: "spec_parse", Message: fmt.Sprintf(format, a...)}
}

// ---------- spec loading ----------

func loadSpec(path string) (*parsedSpec, *specError) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, &specError{Code: "spec_not_found", Message: "cannot read spec: " + path}
	}
	var raw interface{}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if err := dec.Decode(&raw); err != nil {
		return nil, perr("invalid json: %v", err)
	}
	// Ensure no trailing junk.
	if dec.More() {
		return nil, perr("trailing content after top-level value")
	}
	top, ok := raw.(map[string]interface{})
	if !ok {
		return nil, perr("top-level must be an object")
	}
	for k := range top {
		if !allowedTopKeys[k] {
			// unknown_field applies only when structure is otherwise valid;
			// but to respect precedence we must first validate jobs exists/type.
			// We'll defer the unknown_field report until after core structure check.
		}
	}
	jobsRaw, ok := top["jobs"]
	if !ok {
		return nil, perr("missing jobs array")
	}
	jobsArr, ok := jobsRaw.([]interface{})
	if !ok {
		return nil, perr("jobs must be an array")
	}
	jobObjs := make([]map[string]interface{}, 0, len(jobsArr))
	for i, item := range jobsArr {
		m, ok := item.(map[string]interface{})
		if !ok {
			return nil, perr("jobs[%d] must be an object", i)
		}
		jobObjs = append(jobObjs, m)
	}
	// Type-check each job field.
	for i, m := range jobObjs {
		if v, present := m["name"]; present {
			if _, ok := v.(string); !ok {
				return nil, perr("jobs[%d].name must be a string", i)
			}
		}
		if v, present := m["command"]; present {
			if _, ok := v.(string); !ok {
				return nil, perr("jobs[%d].command must be a string", i)
			}
		}
		if v, present := m["workdir"]; present {
			if _, ok := v.(string); !ok {
				return nil, perr("jobs[%d].workdir must be a string", i)
			}
		}
		if v, present := m["deps"]; present {
			arr, ok := v.([]interface{})
			if !ok {
				return nil, perr("jobs[%d].deps must be an array", i)
			}
			for di, d := range arr {
				if _, ok := d.(string); !ok {
					return nil, perr("jobs[%d].deps[%d] must be a string", i, di)
				}
			}
		}
		if v, present := m["env"]; present {
			em, ok := v.(map[string]interface{})
			if !ok {
				return nil, perr("jobs[%d].env must be an object", i)
			}
			for k, ev := range em {
				if _, ok := ev.(string); !ok {
					return nil, perr("jobs[%d].env.%s must be a string", i, k)
				}
			}
		}
	}
	// Now check for unknown fields (precedence 3).
	for k := range top {
		if !allowedTopKeys[k] {
			return nil, &specError{Code: "unknown_field", Message: "unknown field: " + k}
		}
	}
	for i, m := range jobObjs {
		// iterate deterministically
		keys := make([]string, 0, len(m))
		for k := range m {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			if !allowedJobKeys[k] {
				return nil, &specError{Code: "unknown_field", Message: fmt.Sprintf("unknown field: jobs[%d].%s", i, k)}
			}
		}
	}

	// Build parsed jobs.
	parsed := &parsedSpec{}
	for _, m := range jobObjs {
		j := &jobSpec{
			Workdir: "/app",
			Env:     map[string]string{},
		}
		if v, ok := m["name"].(string); ok {
			j.Name = v
		}
		if v, ok := m["command"].(string); ok {
			j.Command = v
		}
		if v, ok := m["workdir"].(string); ok {
			j.Workdir = v
		}
		if v, ok := m["deps"].([]interface{}); ok {
			for _, d := range v {
				j.Deps = append(j.Deps, d.(string))
			}
		}
		if v, ok := m["env"].(map[string]interface{}); ok {
			for k, ev := range v {
				j.Env[k] = ev.(string)
			}
		}
		parsed.Jobs = append(parsed.Jobs, j)
	}

	// Precedence 4 invalid_name
	for i, j := range parsed.Jobs {
		raw, present := jobObjs[i]["name"]
		if !present {
			return nil, &specError{Code: "invalid_name", Message: "invalid name: <missing>"}
		}
		if _, ok := raw.(string); !ok {
			return nil, perr("jobs[%d].name must be a string", i) // unreachable
		}
		if j.Name == "" || !nameRe.MatchString(j.Name) {
			return nil, &specError{Code: "invalid_name", Message: "invalid name: " + j.Name}
		}
	}

	// Precedence 5 duplicate_name
	seen := map[string]bool{}
	for _, j := range parsed.Jobs {
		if seen[j.Name] {
			return nil, &specError{Code: "duplicate_name", Message: "duplicate name: " + j.Name}
		}
		seen[j.Name] = true
	}

	// Precedence 6 invalid_command
	for i, j := range parsed.Jobs {
		if _, present := jobObjs[i]["command"]; !present || j.Command == "" {
			return nil, &specError{Code: "invalid_command", Message: "invalid command for " + j.Name}
		}
	}

	// Precedence 7 invalid_env_key (iterate env keys in sorted order, jobs in file order)
	for _, j := range parsed.Jobs {
		keys := make([]string, 0, len(j.Env))
		for k := range j.Env {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			if !envKeyRe.MatchString(k) {
				return nil, &specError{Code: "invalid_env_key", Message: "invalid env key in " + j.Name + ": " + k}
			}
		}
	}

	// Precedence 8 unknown_dep, 9 duplicate_dep, 10 self_dep
	names := map[string]bool{}
	for _, j := range parsed.Jobs {
		names[j.Name] = true
	}
	for _, j := range parsed.Jobs {
		// unknown_dep first, iterating deps in file order
		for _, d := range j.Deps {
			if !names[d] {
				return nil, &specError{Code: "unknown_dep", Message: "unknown dep in " + j.Name + ": " + d}
			}
		}
		// duplicate_dep next, report first repeated entry (second occurrence) in file order
		seenDep := map[string]bool{}
		for _, d := range j.Deps {
			if seenDep[d] {
				return nil, &specError{Code: "duplicate_dep", Message: "duplicate dep in " + j.Name + ": " + d}
			}
			seenDep[d] = true
		}
		// self_dep last
		for _, d := range j.Deps {
			if d == j.Name {
				return nil, &specError{Code: "self_dep", Message: "self dep: " + j.Name}
			}
		}
	}

	// Precedence 11 cycle
	if cyc := findCycle(parsed.Jobs); cyc != nil {
		return nil, &specError{Code: "cycle", Message: strings.Join(cyc, " -> ")}
	}

	return parsed, nil
}

// findCycle returns the cycle path [a, ..., a] starting from the globally
// lex-smallest participating node across all cyclic SCCs; DFS is restricted
// to the start's SCC to avoid crossing into other cycles.
func findCycle(jobs []*jobSpec) []string {
	adj := map[string][]string{}
	for _, j := range jobs {
		ds := append([]string{}, j.Deps...)
		sort.Strings(ds)
		adj[j.Name] = ds
	}
	// sccOf[n] = SCC id for each cyclic node.
	sccOf := tarjanCyclicSCCs(adj)
	if len(sccOf) == 0 {
		return nil
	}
	cyclic := make([]string, 0, len(sccOf))
	for n := range sccOf {
		cyclic = append(cyclic, n)
	}
	sort.Strings(cyclic)
	start := cyclic[0]
	startSCC := sccOf[start]
	// DFS from start, restricted to the same SCC, picking lex smallest next.
	var path []string
	var found []string
	onStack := map[string]bool{}
	var dfs func(n string) bool
	dfs = func(n string) bool {
		path = append(path, n)
		onStack[n] = true
		for _, nb := range adj[n] {
			if sccOf[nb] != startSCC {
				continue
			}
			if nb == start && len(path) >= 1 {
				found = append([]string{}, path...)
				found = append(found, start)
				return true
			}
			if onStack[nb] {
				continue
			}
			if dfs(nb) {
				return true
			}
		}
		path = path[:len(path)-1]
		onStack[n] = false
		return false
	}
	dfs(start)
	return found
}

func tarjanCyclicSCCs(adj map[string][]string) map[string]int {
	index := 0
	stack := []string{}
	onStack := map[string]bool{}
	indices := map[string]int{}
	lowlinks := map[string]int{}
	result := map[string]int{}
	nextSCC := 0
	var strongconnect func(v string)
	strongconnect = func(v string) {
		indices[v] = index
		lowlinks[v] = index
		index++
		stack = append(stack, v)
		onStack[v] = true
		for _, w := range adj[v] {
			if _, ok := indices[w]; !ok {
				strongconnect(w)
				if lowlinks[w] < lowlinks[v] {
					lowlinks[v] = lowlinks[w]
				}
			} else if onStack[w] {
				if indices[w] < lowlinks[v] {
					lowlinks[v] = indices[w]
				}
			}
		}
		if lowlinks[v] == indices[v] {
			scc := []string{}
			for {
				w := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				onStack[w] = false
				scc = append(scc, w)
				if w == v {
					break
				}
			}
			cyclic := false
			if len(scc) > 1 {
				cyclic = true
			} else {
				// self-loop would be a cycle too, but self_dep was already caught
				n := scc[0]
				for _, w := range adj[n] {
					if w == n {
						cyclic = true
						break
					}
				}
			}
			if cyclic {
				for _, n := range scc {
					result[n] = nextSCC
				}
				nextSCC++
			}
		}
	}
	names := make([]string, 0, len(adj))
	for n := range adj {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		if _, ok := indices[n]; !ok {
			strongconnect(n)
		}
	}
	return result
}

// ---------- planning ----------

func computeLevels(jobs []*jobSpec) [][]string {
	byName := map[string]*jobSpec{}
	for _, j := range jobs {
		byName[j.Name] = j
	}
	level := map[string]int{}
	maxLvl := -1
	placed := map[string]bool{}
	// Iterate until all placed.
	for len(placed) < len(jobs) {
		progressed := false
		for _, j := range jobs {
			if placed[j.Name] {
				continue
			}
			lvl := 0
			ok := true
			for _, d := range j.Deps {
				if !placed[d] {
					ok = false
					break
				}
				if level[d]+1 > lvl {
					lvl = level[d] + 1
				}
			}
			if ok {
				level[j.Name] = lvl
				placed[j.Name] = true
				if lvl > maxLvl {
					maxLvl = lvl
				}
				progressed = true
			}
		}
		if !progressed {
			break
		}
	}
	levels := make([][]string, 0)
	if maxLvl < 0 {
		return levels
	}
	for l := 0; l <= maxLvl; l++ {
		group := []string{}
		for _, j := range jobs {
			if level[j.Name] == l && placed[j.Name] {
				group = append(group, j.Name)
			}
		}
		sort.Strings(group)
		levels = append(levels, group)
	}
	return levels
}

// ---------- plan command ----------

func cmdPlan(args []string) int {
	fs := newFlagSet("plan")
	spec := fs.stringFlag("--spec")
	format := fs.stringFlagDefault("--format", "text")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	levels := computeLevels(parsed.Jobs)
	switch *format {
	case "text":
		for i, lvl := range levels {
			fmt.Printf("L%d [%s]\n", i, strings.Join(lvl, ", "))
		}
	case "json":
		// Manual emit to control format.
		var sb strings.Builder
		sb.WriteString(`{"levels":[`)
		for i, lvl := range levels {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString("[")
			for j, n := range lvl {
				if j > 0 {
					sb.WriteString(",")
				}
				b, _ := json.Marshal(n)
				sb.Write(b)
			}
			sb.WriteString("]")
		}
		sb.WriteString("]}\n")
		io.WriteString(os.Stdout, sb.String())
	default:
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	return 0
}

// ---------- run command ----------

func cmdRun(args []string) int {
	fs := newFlagSet("run")
	spec := fs.stringFlag("--spec")
	onFail := fs.stringFlagDefault("--on-failure", "stop")
	results := fs.stringFlagDefault("--results", "")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *onFail != "stop" && *onFail != "continue" {
		fmt.Fprintln(os.Stderr, "error: bad --on-failure")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	levels := computeLevels(parsed.Jobs)
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	status := map[string]string{}
	exitCode := map[string]int{}
	stdout := map[string]string{}
	stderr := map[string]string{}

	walk := []string{}
	for _, lvl := range levels {
		for _, n := range lvl {
			walk = append(walk, n)
		}
	}

	hasFailure := false
	stopAll := false
	for _, n := range walk {
		j := byName[n]
		// Determine whether to skip.
		skip := false
		if stopAll {
			skip = true
		} else {
			for _, d := range j.Deps {
				if status[d] == "failed" || status[d] == "skipped" {
					skip = true
					break
				}
			}
		}
		if skip {
			status[n] = "skipped"
			exitCode[n] = -1
			stdout[n] = ""
			stderr[n] = ""
			hasFailure = true
			continue
		}

		cmd := exec.Command("bash", "-c", j.Command)
		cmd.Dir = j.Workdir
		envSlice := os.Environ()
		// overlay per-job env
		overlay := map[string]string{}
		for k, v := range j.Env {
			overlay[k] = v
		}
		overlay["JOBFORGE_JOB_NAME"] = j.Name
		overlay["JOBFORGE_JOB_WORKDIR"] = j.Workdir
		// remove existing occurrences that collide with overlay keys
		newEnv := make([]string, 0, len(envSlice)+len(overlay))
		for _, e := range envSlice {
			eq := strings.IndexByte(e, '=')
			if eq < 0 {
				newEnv = append(newEnv, e)
				continue
			}
			k := e[:eq]
			if _, ok := overlay[k]; ok {
				continue
			}
			newEnv = append(newEnv, e)
		}
		for k, v := range overlay {
			newEnv = append(newEnv, k+"="+v)
		}
		cmd.Env = newEnv

		var outBuf, errBuf bytes.Buffer
		cmd.Stdout = &outBuf
		cmd.Stderr = &errBuf
		err := cmd.Run()
		ec := 0
		if err != nil {
			if ee, ok := err.(*exec.ExitError); ok {
				if ws, ok := ee.ProcessState.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
					ec = 128 + int(ws.Signal())
				} else {
					ec = ee.ExitCode()
					if ec < 0 {
						ec = 1
					}
				}
			} else {
				ec = 1
			}
		}
		exitCode[n] = ec
		stdout[n] = sanitizeUTF8(outBuf.Bytes())
		stderr[n] = sanitizeUTF8(errBuf.Bytes())
		if ec == 0 {
			status[n] = "ok"
		} else {
			status[n] = "failed"
			hasFailure = true
			if *onFail == "stop" {
				stopAll = true
			}
		}
	}

	// write results if requested
	if *results != "" {
		var sb bytes.Buffer
		sb.WriteString("{\n")
		sb.WriteString("  \"on_failure\": ")
		writeJSONString(&sb, *onFail)
		sb.WriteString(",\n")
		sb.WriteString("  \"jobs\": [")
		for i, n := range walk {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString("\n    {\n")
			sb.WriteString("      \"name\": ")
			writeJSONString(&sb, n)
			sb.WriteString(",\n      \"status\": ")
			writeJSONString(&sb, status[n])
			sb.WriteString(",\n      \"exit_code\": ")
			fmt.Fprintf(&sb, "%d", exitCode[n])
			sb.WriteString(",\n      \"stdout\": ")
			writeJSONString(&sb, stdout[n])
			sb.WriteString(",\n      \"stderr\": ")
			writeJSONString(&sb, stderr[n])
			sb.WriteString("\n    }")
		}
		if len(walk) == 0 {
			sb.WriteString("]")
		} else {
			sb.WriteString("\n  ]")
		}
		sb.WriteString("\n}\n")
		if err := os.MkdirAll(filepath.Dir(*results), 0o755); err == nil {
			_ = os.WriteFile(*results, sb.Bytes(), 0o644)
		}
	}

	if hasFailure {
		return 1
	}
	return 0
}

// ---------- byte-level JSON helpers ----------

func sanitizeUTF8(b []byte) string {
	if utf8.Valid(b) {
		return string(b)
	}
	var out bytes.Buffer
	for i := 0; i < len(b); {
		r, size := utf8.DecodeRune(b[i:])
		if r == utf8.RuneError && size == 1 {
			out.WriteRune(utf8.RuneError)
			i++
			continue
		}
		out.WriteRune(r)
		i += size
	}
	return out.String()
}

func writeJSONString(w *bytes.Buffer, s string) {
	w.WriteByte('"')
	for i := 0; i < len(s); {
		c := s[i]
		switch c {
		case '"':
			w.WriteString(`\"`)
			i++
		case '\\':
			w.WriteString(`\\`)
			i++
		case '\n':
			w.WriteString(`\n`)
			i++
		case '\r':
			w.WriteString(`\r`)
			i++
		case '\t':
			w.WriteString(`\t`)
			i++
		case '\b':
			w.WriteString(`\b`)
			i++
		case '\f':
			w.WriteString(`\f`)
			i++
		default:
			if c < 0x20 {
				fmt.Fprintf(w, `\u%04x`, c)
				i++
			} else if c < 0x80 {
				w.WriteByte(c)
				i++
			} else {
				// Preserve non-ASCII UTF-8 verbatim.
				_, size := utf8.DecodeRuneInString(s[i:])
				if size <= 0 {
					size = 1
				}
				w.WriteString(s[i : i+size])
				i += size
			}
		}
	}
	w.WriteByte('"')
}

// ---------- validate command ----------

func cmdValidate(args []string) int {
	fs := newFlagSet("validate")
	spec := fs.stringFlag("--spec")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if _, serr := loadSpec(*spec); serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	return 0
}

// ---------- list command ----------

func cmdList(args []string) int {
	fs := newFlagSet("list")
	spec := fs.stringFlag("--spec")
	format := fs.stringFlagDefault("--format", "text")
	only := fs.stringFlagDefault("--only", "")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *format != "text" && *format != "json" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	// Determine walk order and level per job (always over the full spec).
	levels := computeLevels(parsed.Jobs)
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	levelOf := map[string]int{}
	fullOrdered := make([]*jobSpec, 0, len(parsed.Jobs))
	for li, lvl := range levels {
		for _, n := range lvl {
			levelOf[n] = li
			fullOrdered = append(fullOrdered, byName[n])
		}
	}
	ordered := fullOrdered
	if *only != "" {
		requested := strings.Split(*only, ",")
		want := map[string]bool{}
		for _, n := range requested {
			if _, ok := byName[n]; !ok {
				fmt.Fprintf(os.Stderr, "error: unknown_dep: unknown dep in --only: %s\n", n)
				return 2
			}
			want[n] = true
		}
		// Close under transitive deps.
		var closure func(n string)
		closure = func(n string) {
			for _, d := range byName[n].Deps {
				if !want[d] {
					want[d] = true
					closure(d)
				}
			}
		}
		for n := range want {
			closure(n)
		}
		filtered := make([]*jobSpec, 0, len(want))
		for _, j := range fullOrdered {
			if want[j.Name] {
				filtered = append(filtered, j)
			}
		}
		ordered = filtered
	}
	switch *format {
	case "text":
		for _, j := range ordered {
			depsStr := strings.Join(j.Deps, ",")
			keys := make([]string, 0, len(j.Env))
			for k := range j.Env {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			var envPairs []string
			for _, k := range keys {
				envPairs = append(envPairs, k+"="+j.Env[k])
			}
			envStr := strings.Join(envPairs, ",")
			fmt.Printf("%s\tlevel=%d\tworkdir=%s\tdeps=%s\tenv=%s\n",
				j.Name, levelOf[j.Name], j.Workdir, depsStr, envStr)
		}
	case "json":
		var sb bytes.Buffer
		sb.WriteString(`{"spec_path":`)
		writeJSONString(&sb, *spec)
		fmt.Fprintf(&sb, `,"count":%d,"jobs":[`, len(ordered))
		for i, j := range ordered {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"name":`)
			writeJSONString(&sb, j.Name)
			fmt.Fprintf(&sb, `,"level":%d`, levelOf[j.Name])
			sb.WriteString(`,"workdir":`)
			writeJSONString(&sb, j.Workdir)
			sb.WriteString(`,"deps":[`)
			for di, d := range j.Deps {
				if di > 0 {
					sb.WriteString(",")
				}
				writeJSONString(&sb, d)
			}
			sb.WriteString(`],"env":{`)
			keys := make([]string, 0, len(j.Env))
			for k := range j.Env {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			for ki, k := range keys {
				if ki > 0 {
					sb.WriteString(",")
				}
				writeJSONString(&sb, k)
				sb.WriteString(":")
				writeJSONString(&sb, j.Env[k])
			}
			sb.WriteString(`},"command":`)
			writeJSONString(&sb, j.Command)
			sb.WriteString(`}`)
		}
		sb.WriteString("]}\n")
		io.WriteString(os.Stdout, sb.String())
	}
	return 0
}

// ---------- graph command ----------

func dotEscapeID(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		default:
			sb.WriteByte(c)
		}
	}
	return sb.String()
}

func mermaidID(name string) string {
	var sb strings.Builder
	for i := 0; i < len(name); i++ {
		c := name[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' {
			sb.WriteByte(c)
		} else {
			sb.WriteByte('_')
		}
	}
	return sb.String()
}

func mermaidLabel(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '"' {
			sb.WriteString("#quot;")
		} else {
			sb.WriteByte(c)
		}
	}
	return sb.String()
}

func cmdGraph(args []string) int {
	fs := newFlagSet("graph")
	spec := fs.stringFlag("--spec")
	format := fs.stringFlagDefault("--format", "dot")
	only := fs.stringFlagDefault("--only", "")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *format != "dot" && *format != "mermaid" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	levels := computeLevels(parsed.Jobs)
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	levelOf := map[string]int{}
	fullOrdered := make([]*jobSpec, 0, len(parsed.Jobs))
	for li, lvl := range levels {
		for _, n := range lvl {
			levelOf[n] = li
			fullOrdered = append(fullOrdered, byName[n])
		}
	}
	ordered := fullOrdered
	inSet := map[string]bool{}
	if *only != "" {
		requested := strings.Split(*only, ",")
		want := map[string]bool{}
		for _, n := range requested {
			if _, ok := byName[n]; !ok {
				fmt.Fprintf(os.Stderr, "error: unknown_dep: unknown dep in --only: %s\n", n)
				return 2
			}
			want[n] = true
		}
		var closure func(n string)
		closure = func(n string) {
			for _, d := range byName[n].Deps {
				if !want[d] {
					want[d] = true
					closure(d)
				}
			}
		}
		for n := range want {
			closure(n)
		}
		filtered := make([]*jobSpec, 0, len(want))
		for _, j := range fullOrdered {
			if want[j.Name] {
				filtered = append(filtered, j)
			}
		}
		ordered = filtered
		for n := range want {
			inSet[n] = true
		}
	} else {
		for _, j := range fullOrdered {
			inSet[j.Name] = true
		}
	}

	var sb bytes.Buffer
	switch *format {
	case "dot":
		sb.WriteString("digraph jobforge {\n")
		sb.WriteString("\trankdir=LR;\n")
		for _, j := range ordered {
			fmt.Fprintf(&sb, "\t\"%s\" [level=\"%d\" workdir=\"%s\"];\n",
				dotEscapeID(j.Name), levelOf[j.Name], dotEscapeID(j.Workdir))
		}
		for _, j := range ordered {
			for _, d := range j.Deps {
				if !inSet[d] {
					continue
				}
				fmt.Fprintf(&sb, "\t\"%s\" -> \"%s\";\n", dotEscapeID(d), dotEscapeID(j.Name))
			}
		}
		sb.WriteString("}\n")
	case "mermaid":
		sb.WriteString("graph LR\n")
		edgeCount := 0
		for _, j := range ordered {
			for _, d := range j.Deps {
				if inSet[d] {
					edgeCount++
				}
			}
		}
		fmt.Fprintf(&sb, "\t%%%% nodes=%d edges=%d\n", len(ordered), edgeCount)
		for _, j := range ordered {
			fmt.Fprintf(&sb, "\t%s[\"%s\"]\n", mermaidID(j.Name), mermaidLabel(j.Name))
		}
		for _, j := range ordered {
			for _, d := range j.Deps {
				if !inSet[d] {
					continue
				}
				fmt.Fprintf(&sb, "\t%s --> %s\n", mermaidID(d), mermaidID(j.Name))
			}
		}
	}
	io.WriteString(os.Stdout, sb.String())
	return 0
}

// ---------- hash command ----------

func cmdHash(args []string) int {
	fs := newFlagSet("hash")
	spec := fs.stringFlag("--spec")
	format := fs.stringFlagDefault("--format", "short")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *format != "short" && *format != "long" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	levels := computeLevels(parsed.Jobs)
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	var buf bytes.Buffer
	for _, lvl := range levels {
		for _, n := range lvl {
			j := byName[n]
			buf.WriteString(j.Name)
			buf.WriteByte(0)
			buf.WriteString(j.Workdir)
			buf.WriteByte(0)
			buf.WriteString(j.Command)
			buf.WriteByte(0)
			buf.WriteString("deps=")
			buf.WriteString(strings.Join(j.Deps, ","))
			buf.WriteByte(0)
			buf.WriteString("env=")
			keys := make([]string, 0, len(j.Env))
			for k := range j.Env {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			for ki, k := range keys {
				if ki > 0 {
					buf.WriteByte(',')
				}
				buf.WriteString(k)
				buf.WriteByte('=')
				buf.WriteString(j.Env[k])
			}
			buf.WriteByte('\n')
		}
	}
	sum := sha256.Sum256(buf.Bytes())
	hexStr := hex.EncodeToString(sum[:])
	if *format == "short" {
		fmt.Println(hexStr[:12])
	} else {
		fmt.Println(hexStr)
	}
	return 0
}

// ---------- diff ----------

type jobTuple struct {
	Workdir string
	Command string
	Deps    []string
	EnvKV   []string // sorted by byte-order: "k=v" each
	Level   int
}

func buildJobMap(parsed *parsedSpec) (map[string]*jobTuple, []string) {
	levels := computeLevels(parsed.Jobs)
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	m := map[string]*jobTuple{}
	var order []string
	for lvl, names := range levels {
		for _, n := range names {
			j := byName[n]
			kvs := make([]string, 0, len(j.Env))
			keys := make([]string, 0, len(j.Env))
			for k := range j.Env {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			for _, k := range keys {
				kvs = append(kvs, k+"="+j.Env[k])
			}
			depsCopy := make([]string, len(j.Deps))
			copy(depsCopy, j.Deps)
			m[n] = &jobTuple{
				Workdir: j.Workdir,
				Command: j.Command,
				Deps:    depsCopy,
				EnvKV:   kvs,
				Level:   lvl,
			}
			order = append(order, n)
		}
	}
	return m, order
}

func renderDeps(d []string) string {
	return "[" + strings.Join(d, ",") + "]"
}

func renderEnv(kvs []string) string {
	return "{" + strings.Join(kvs, ",") + "}"
}

func sliceEq(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func cmdDiff(args []string) int {
	fs := newFlagSet("diff")
	oldP := fs.stringFlag("--old")
	newP := fs.stringFlag("--new")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *oldP == "" {
		fmt.Fprintln(os.Stderr, "error: --old required")
		return 2
	}
	if *newP == "" {
		fmt.Fprintln(os.Stderr, "error: --new required")
		return 2
	}
	oldParsed, oldErr := loadSpec(*oldP)
	newParsed, newErr := loadSpec(*newP)
	if oldErr != nil {
		fmt.Fprintf(os.Stderr, "error: old: %s: %s\n", oldErr.Code, oldErr.Message)
		return 2
	}
	if newErr != nil {
		fmt.Fprintf(os.Stderr, "error: new: %s: %s\n", newErr.Code, newErr.Message)
		return 2
	}
	oldMap, oldOrder := buildJobMap(oldParsed)
	newMap, newOrder := buildJobMap(newParsed)

	var out bytes.Buffer

	// Added: in new not in old, walk order of new
	for _, n := range newOrder {
		if _, ok := oldMap[n]; !ok {
			fmt.Fprintf(&out, "+ %s\n", n)
		}
	}
	// Removed: in old not in new, walk order of old
	for _, n := range oldOrder {
		if _, ok := newMap[n]; !ok {
			fmt.Fprintf(&out, "- %s\n", n)
		}
	}
	// Changed: in both, walk order of new
	for _, n := range newOrder {
		o, ok := oldMap[n]
		if !ok {
			continue
		}
		ne := newMap[n]
		if o.Workdir != ne.Workdir {
			fmt.Fprintf(&out, "~ %s workdir: %s -> %s\n", n, o.Workdir, ne.Workdir)
		}
		if o.Command != ne.Command {
			fmt.Fprintf(&out, "~ %s command: %s -> %s\n", n, o.Command, ne.Command)
		}
		if !sliceEq(o.Deps, ne.Deps) {
			fmt.Fprintf(&out, "~ %s deps: %s -> %s\n", n, renderDeps(o.Deps), renderDeps(ne.Deps))
		}
		if !sliceEq(o.EnvKV, ne.EnvKV) {
			fmt.Fprintf(&out, "~ %s env: %s -> %s\n", n, renderEnv(o.EnvKV), renderEnv(ne.EnvKV))
		}
		if o.Level != ne.Level {
			fmt.Fprintf(&out, "~ %s level: %d -> %d\n", n, o.Level, ne.Level)
		}
	}

	if out.Len() == 0 {
		return 0
	}
	os.Stdout.Write(out.Bytes())
	return 1
}

// ---------- flag helpers ----------

type flagSet struct {
	name   string
	strs   map[string]*string
	defs   map[string]string
	haveEq bool
}

func newFlagSet(name string) *flagSet {
	return &flagSet{name: name, strs: map[string]*string{}, defs: map[string]string{}}
}
func (f *flagSet) stringFlag(name string) *string {
	s := ""
	f.strs[name] = &s
	return &s
}
func (f *flagSet) stringFlagDefault(name, def string) *string {
	s := def
	f.strs[name] = &s
	return &s
}
func (f *flagSet) parse(args []string) error {
	i := 0
	for i < len(args) {
		a := args[i]
		if strings.HasPrefix(a, "--") {
			var key, val string
			if eq := strings.IndexByte(a, '='); eq >= 0 {
				key = a[:eq]
				val = a[eq+1:]
			} else {
				key = a
				if i+1 >= len(args) {
					return fmt.Errorf("flag %s needs value", key)
				}
				val = args[i+1]
				i++
			}
			p, ok := f.strs[key]
			if !ok {
				return fmt.Errorf("unknown flag: %s", key)
			}
			*p = val
		} else {
			return fmt.Errorf("unexpected positional: %s", a)
		}
		i++
	}
	return nil
}

// ---------- main ----------

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: jobforge <subcommand> --spec <path>")
		os.Exit(2)
	}
	sub := os.Args[1]
	rest := os.Args[2:]
	switch sub {
	case "plan":
		os.Exit(cmdPlan(rest))
	case "run":
		os.Exit(cmdRun(rest))
	case "validate":
		os.Exit(cmdValidate(rest))
	case "list":
		os.Exit(cmdList(rest))
	case "graph":
		os.Exit(cmdGraph(rest))
	case "hash":
		os.Exit(cmdHash(rest))
	case "diff":
		os.Exit(cmdDiff(rest))
	case "schedule":
		os.Exit(cmdSchedule(rest))
	case "critical":
		os.Exit(cmdCritical(rest))
	case "ancestors":
		os.Exit(cmdAncestors(rest))
	case "impact":
		os.Exit(cmdImpact(rest))
	default:
		fmt.Fprintln(os.Stderr, "unknown subcommand: "+sub)
		os.Exit(2)
	}
}

// ---------- critical ----------

func cmdCritical(args []string) int {
	fs := newFlagSet("critical")
	spec := fs.stringFlag("--spec")
	format := fs.stringFlagDefault("--format", "text")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *format != "text" && *format != "json" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}

	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}

	levels := computeLevels(parsed.Jobs)
	length := map[string]int{}
	for _, lvl := range levels {
		for _, n := range lvl {
			j := byName[n]
			best := 0
			for _, d := range j.Deps {
				if length[d] > best {
					best = length[d]
				}
			}
			length[n] = 1 + best
		}
	}

	// Total length L
	L := 0
	for _, v := range length {
		if v > L {
			L = v
		}
	}

	// Empty spec case
	var path []string
	if L > 0 {
		// Sink selection: max length, first byte-order
		var candidates []string
		for n, v := range length {
			if v == L {
				candidates = append(candidates, n)
			}
		}
		sort.Strings(candidates)
		cur := candidates[0]
		path = append(path, cur)
		for {
			j := byName[cur]
			if len(j.Deps) == 0 {
				break
			}
			// Pick dep with largest length, tie-break byte-order
			var best string
			bestLen := -1
			// iterate deps in byte order for deterministic tie-break
			sortedDeps := make([]string, len(j.Deps))
			copy(sortedDeps, j.Deps)
			sort.Strings(sortedDeps)
			for _, d := range sortedDeps {
				l := length[d]
				if l > bestLen {
					bestLen = l
					best = d
				}
			}
			path = append(path, best)
			cur = best
		}
		// Reverse path to root-to-sink
		for i, j := 0, len(path)-1; i < j; i, j = i+1, j-1 {
			path[i], path[j] = path[j], path[i]
		}
	}

	if *format == "text" {
		fmt.Fprintf(os.Stdout, "length=%d\n", L)
		for _, n := range path {
			fmt.Fprintln(os.Stdout, n)
		}
	} else {
		var buf bytes.Buffer
		fmt.Fprintf(&buf, `{"length":%d,"path":[`, L)
		for i, n := range path {
			if i > 0 {
				buf.WriteByte(',')
			}
			b, _ := json.Marshal(n)
			buf.Write(b)
		}
		buf.WriteString("]}\n")
		os.Stdout.Write(buf.Bytes())
	}
	return 0
}

// ---------- schedule ----------

func parseWorkers(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	// Reject leading + or leading zero (except "0" which is rejected anyway).
	if s[0] == '+' {
		return 0, false
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, false
	}
	n := 0
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, false
		}
		n = n*10 + int(c-'0')
		if n > 1000000 {
			return 0, false
		}
	}
	if n < 1 {
		return 0, false
	}
	return n, true
}

type assignment struct {
	Name   string
	Worker int
	Start  int
	End    int
}

func cmdSchedule(args []string) int {
	fs := newFlagSet("schedule")
	spec := fs.stringFlag("--spec")
	workersStr := fs.stringFlag("--workers")
	format := fs.stringFlagDefault("--format", "text")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *workersStr == "" {
		fmt.Fprintln(os.Stderr, "error: --workers required")
		return 2
	}
	N, ok := parseWorkers(*workersStr)
	if !ok {
		fmt.Fprintln(os.Stderr, "error: bad --workers")
		return 2
	}
	if *format != "text" && *format != "json" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	levels := computeLevels(parsed.Jobs)

	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}

	endTime := map[string]int{}
	busyUntil := make([]int, N)
	var assigns []assignment

	for _, lvl := range levels {
		for _, name := range lvl {
			j := byName[name]
			earliest := 0
			for _, dep := range j.Deps {
				if e := endTime[dep]; e > earliest {
					earliest = e
				}
			}
			// Pick the first worker with busy_until <= earliest
			pick := -1
			for w := 0; w < N; w++ {
				if busyUntil[w] <= earliest {
					pick = w
					break
				}
			}
			if pick == -1 {
				// None available: pick smallest busy_until, tie-break smallest index.
				best := 0
				for w := 1; w < N; w++ {
					if busyUntil[w] < busyUntil[best] {
						best = w
					}
				}
				pick = best
				earliest = busyUntil[pick]
			}
			start := earliest
			end := start + 1
			busyUntil[pick] = end
			endTime[name] = end
			assigns = append(assigns, assignment{Name: name, Worker: pick, Start: start, End: end})
		}
	}

	makespan := 0
	for _, a := range assigns {
		if a.End > makespan {
			makespan = a.End
		}
	}

	if *format == "text" {
		fmt.Fprintf(os.Stdout, "makespan=%d\n", makespan)
		for _, a := range assigns {
			fmt.Fprintf(os.Stdout, "%s\tworker=%d\tstart=%d\tend=%d\n", a.Name, a.Worker, a.Start, a.End)
		}
	} else {
		var buf bytes.Buffer
		fmt.Fprintf(&buf, `{"workers":%d,"makespan":%d,"assignments":[`, N, makespan)
		for i, a := range assigns {
			if i > 0 {
				buf.WriteByte(',')
			}
			nameJSON, _ := json.Marshal(a.Name)
			fmt.Fprintf(&buf, `{"name":%s,"worker":%d,"start":%d,"end":%d}`, nameJSON, a.Worker, a.Start, a.End)
		}
		buf.WriteString("]}\n")
		os.Stdout.Write(buf.Bytes())
	}
	return 0
}

// ---------- ancestors ----------

func cmdAncestors(args []string) int {
	fs := newFlagSet("ancestors")
	spec := fs.stringFlag("--spec")
	job := fs.stringFlag("--job")
	format := fs.stringFlagDefault("--format", "text")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *job == "" {
		fmt.Fprintln(os.Stderr, "error: --job required")
		return 2
	}
	if *format != "text" && *format != "json" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	if _, ok := byName[*job]; !ok {
		fmt.Fprintf(os.Stderr, "error: unknown_job: %s\n", *job)
		return 2
	}
	anc := map[string]bool{}
	queue := []string{}
	for _, d := range byName[*job].Deps {
		if !anc[d] {
			anc[d] = true
			queue = append(queue, d)
		}
	}
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		for _, d := range byName[cur].Deps {
			if !anc[d] {
				anc[d] = true
				queue = append(queue, d)
			}
		}
	}
	levels := computeLevels(parsed.Jobs)
	var ordered []string
	for _, lvl := range levels {
		for _, n := range lvl {
			if anc[n] {
				ordered = append(ordered, n)
			}
		}
	}

	if *format == "text" {
		for _, n := range ordered {
			fmt.Fprintln(os.Stdout, n)
		}
	} else {
		var buf bytes.Buffer
		buf.WriteByte('[')
		for i, n := range ordered {
			if i > 0 {
				buf.WriteByte(',')
			}
			b, _ := json.Marshal(n)
			buf.Write(b)
		}
		buf.WriteString("]\n")
		os.Stdout.Write(buf.Bytes())
	}
	return 0
}

// ---------- impact ----------

func cmdImpact(args []string) int {
	fs := newFlagSet("impact")
	spec := fs.stringFlag("--spec")
	job := fs.stringFlag("--job")
	format := fs.stringFlagDefault("--format", "text")
	if err := fs.parse(args); err != nil {
		fmt.Fprintln(os.Stderr, "error: "+err.Error())
		return 2
	}
	if *spec == "" {
		fmt.Fprintln(os.Stderr, "error: --spec required")
		return 2
	}
	if *job == "" {
		fmt.Fprintln(os.Stderr, "error: --job required")
		return 2
	}
	if *format != "text" && *format != "json" {
		fmt.Fprintln(os.Stderr, "error: bad --format")
		return 2
	}
	parsed, serr := loadSpec(*spec)
	if serr != nil {
		fmt.Fprintf(os.Stderr, "error: %s: %s\n", serr.Code, serr.Message)
		return 2
	}
	byName := map[string]*jobSpec{}
	for _, j := range parsed.Jobs {
		byName[j.Name] = j
	}
	if _, ok := byName[*job]; !ok {
		fmt.Fprintf(os.Stderr, "error: unknown_job: %s\n", *job)
		return 2
	}
	// Build reverse adjacency: dep -> [dependents]
	rev := map[string][]string{}
	for _, j := range parsed.Jobs {
		for _, d := range j.Deps {
			rev[d] = append(rev[d], j.Name)
		}
	}
	desc := map[string]bool{}
	queue := []string{}
	for _, n := range rev[*job] {
		if !desc[n] {
			desc[n] = true
			queue = append(queue, n)
		}
	}
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		for _, n := range rev[cur] {
			if !desc[n] {
				desc[n] = true
				queue = append(queue, n)
			}
		}
	}
	levels := computeLevels(parsed.Jobs)
	var ordered []string
	for _, lvl := range levels {
		for _, n := range lvl {
			if desc[n] {
				ordered = append(ordered, n)
			}
		}
	}

	if *format == "text" {
		for _, n := range ordered {
			fmt.Fprintln(os.Stdout, n)
		}
	} else {
		var buf bytes.Buffer
		buf.WriteByte('[')
		for i, n := range ordered {
			if i > 0 {
				buf.WriteByte(',')
			}
			b, _ := json.Marshal(n)
			buf.Write(b)
		}
		buf.WriteString("]\n")
		os.Stdout.Write(buf.Bytes())
	}
	return 0
}
