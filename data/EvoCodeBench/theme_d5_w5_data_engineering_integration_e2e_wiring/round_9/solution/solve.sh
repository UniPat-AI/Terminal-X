#!/bin/bash
# Round 9 oracle: cumulative through round 9.
# Adds `window` stage (tumble/slide time-window aggregation).
# Changes `rank` method=percent formula from (r-1)/max(1,n-1) to (r-1)/n.
# Adds `dropped_late` counter to the summary line (retroactive, all runs).

set -euo pipefail
APP=/app

mkdir -p "$APP/cmd/flowctl" \
         "$APP/internal/config" \
         "$APP/internal/source" \
         "$APP/internal/stages" \
         "$APP/internal/sink" \
         "$APP/internal/pipeline"

# ---------- config.go ----------
cat > "$APP/internal/config/config.go" <<'GO'
package config

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// parseFiniteFloat parses a string as a finite float64 (no NaN/Inf).
// Separate copy from the pipeline-pkg helper so config can validate numerics.
func parseFiniteFloat(s string) (float64, error) {
	if s == "" {
		return 0, fmt.Errorf("empty")
	}
	ls := strings.ToLower(s)
	if ls == "nan" || ls == "inf" || ls == "+inf" || ls == "-inf" || ls == "infinity" || ls == "+infinity" || ls == "-infinity" {
		return 0, fmt.Errorf("non-finite")
	}
	f, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return 0, err
	}
	if math.IsNaN(f) || math.IsInf(f, 0) {
		return 0, fmt.Errorf("non-finite")
	}
	return f, nil
}

type Config struct {
	InputPath  string
	InputFmt   string
	InputQuery string
	Stages     []StageConfig
	OutputPath string
	OutputFmt  string
	OutCols    []string
	HasOutCols bool
	ConfigDir  string
}

type StageConfig struct {
	Type    string
	Filter  *FilterConfig
	Project *ProjectConfig
	Sort    *SortConfig
	Limit   *LimitConfig
	Group   *GroupConfig
	Join    *JoinConfig
	Dedup   *DedupConfig
	Rank    *RankConfig
	Pivot   *PivotConfig
	Unpivot *UnpivotConfig
	Bucket  *BucketConfig
	Window  *WindowConfig
}

// WindowConfig captures all round-9 window stage settings.
type WindowConfig struct {
	TimeColumn         string
	TimeFormat         string // unix_seconds|unix_millis|rfc3339
	UseTumble          bool
	UseSlide           bool
	UseSession         bool
	TumbleSize         float64
	TumbleOrigin       float64
	SlideSize          float64
	SlideStep          float64
	SlideOrigin        float64
	SessionGap         float64
	SessionMaxDuration float64
	SessionHasMaxDur   bool
	PartitionBy        []string
	Aggregates         []WindowAgg
	WindowStartInto    string
	WindowEndInto      string
	EmitTimeFormat     string
	AllowedLateness    float64
	OnLate             string // drop|include|error (default drop)
	OnMissingTime      string // drop|error (default error)
	OnNonParseableTime string // drop|error (default error)
	EmitEmptyWindows   bool
	EmitSchema         string // wide|long; default wide
	MetricNameInto     string
	MetricValueInto    string
	EmitMode           string // batched_at_end|closed_on_advance; default batched_at_end
	OutOrder           string // metric-first|aggregate-first; default metric-first (only valid under emit_schema: long)
}

// WindowAgg represents one aggregate entry in a window stage.
type WindowAgg struct {
	Op     string // sum|count|avg|min|max|first|last|p50|p95|stddev|distinct
	Column string
	Into   string
}

type DedupConfig struct {
	By       []string
	Keep     string
	On       string
	Fallback string
	When     *FilterConfig
}

type RankConfig struct {
	PartitionBy []string
	OrderBy     []RankSortKey
	Method      string
	Into        string
	Start       int
	SkipNulls   bool
	EmitPeers   string
	ResetOn     string
	HasBounds   bool
	BoundsMin   int
	BoundsMax   int
}

type RankSortKey struct {
	Column       string
	Order        string
	As           string
	NullPosition string
}

type FilterConfig struct {
	Column string
	Op     string
	Value  string
}

type ProjectConfig struct{ Columns []ProjectColumn }
type ProjectColumn struct{ Name, As string }

type SortConfig struct{ Keys []SortKey }
type SortKey struct{ Column, Order, As string }

type LimitConfig struct{ Count int }

type GroupConfig struct {
	By         []string
	Aggregates []Aggregate
}
type Aggregate struct{ As, Op, Column string }

type JoinConfig struct {
	Kind      string
	On        []string
	RightPath string
	RightFmt  string
	RightQry  string
	Select    []string
	HasSelect bool
	Prefix    string
	ConfigDir string
}

// PivotConfig captures all pivot-stage settings.
type PivotConfig struct {
	Index        []string
	Columns      string
	Values       string
	As           string // "string" | "number"
	Agg          string // sum|min|max|avg|count|first|last
	Fill         string
	SortColumns  string // asc|desc|ingest
	ColumnPrefix string
	StrictSchema bool
	DropEmpty    bool
	OnConflict   string // error|keep_first|keep_last
}

// AxisConfig captures one axis entry for the axes-mode unpivot (round 7).
type AxisConfig struct {
	Name  string
	Group int
}

// UnpivotConfig captures all unpivot-stage settings (round 7).
type UnpivotConfig struct {
	Id                  []string
	Measures            []string
	HasMeasures         bool
	MatchPrefix         string
	HasMatchPrefix      bool
	MatchSuffix         string
	HasMatchSuffix      bool
	MatchRegex          string
	HasMatchRegex       bool
	HasMeasuresMatch    bool
	Exclude             []string
	HasExclude          bool
	Variable            string
	HasVariable         bool
	Axes                []AxisConfig
	HasAxes             bool
	Value               string
	VariableStripPrefix string
	VariableStripSuffix string
	DropEmpty           bool
	OnMissing           string // keep_empty|skip|error
	Sort                string // input|measure
	ValueType           string // pass|number|string
}

// BucketConfig captures all bucket-stage settings (round 8).
type BucketConfig struct {
	Column        string
	Into          string
	Edges         []float64
	Labels        []string
	HasLabels     bool
	Inclusive     string // left|right (default right)
	UnderLabel    string
	HasUnderLabel bool
	OverLabel     string
	HasOverLabel  bool
	OnMissing     string // keep_empty|drop|error
	OnNonNumeric  string // error|drop|keep_empty
	// width-mode
	UseWidth   bool
	WidthStep  float64
	WidthStart float64
	WidthCount int
}

func Load(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read config: %w", err)
	}
	root, err := parseYAML(string(data))
	if err != nil {
		return nil, fmt.Errorf("config: parse: %w", err)
	}
	m, ok := root.(map[string]any)
	if !ok {
		return nil, fmt.Errorf("config: top-level must be a mapping")
	}
	cfg := &Config{ConfigDir: filepath.Dir(path)}
	inm, err := asMap(m["input"], "input")
	if err != nil {
		return nil, err
	}
	cfg.InputPath, cfg.InputFmt, cfg.InputQuery, err = parseSourceBlock(cfg.ConfigDir, inm)
	if err != nil {
		return nil, err
	}
	stRaw, ok := m["stages"]
	if !ok {
		return nil, fmt.Errorf("config: missing stages")
	}
	stages, ok := stRaw.([]any)
	if !ok {
		return nil, fmt.Errorf("config: stages must be a list")
	}
	for i, s := range stages {
		sm, ok := s.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("config: stages[%d] must be a mapping", i)
		}
		sc, err := parseStage(cfg.ConfigDir, sm)
		if err != nil {
			return nil, fmt.Errorf("config: stages[%d]: %w", i, err)
		}
		cfg.Stages = append(cfg.Stages, sc)
	}
	om, err := asMap(m["output"], "output")
	if err != nil {
		return nil, err
	}
	opath, _ := om["path"].(string)
	ofmt, _ := om["format"].(string)
	if opath == "" || ofmt == "" {
		return nil, fmt.Errorf("config: output.path and output.format are required")
	}
	if ofmt != "jsonl" {
		return nil, fmt.Errorf("config: unsupported output format: %s", ofmt)
	}
	cfg.OutputFmt = ofmt
	if opath == "-" {
		cfg.OutputPath = "-"
	} else {
		cfg.OutputPath = resolvePath(cfg.ConfigDir, opath)
	}
	if cols, ok := om["columns"]; ok {
		cs, err := toStringList(cols)
		if err != nil {
			return nil, fmt.Errorf("config: output.columns: %w", err)
		}
		cfg.OutCols = cs
		cfg.HasOutCols = true
	}
	return cfg, nil
}

func asMap(v any, name string) (map[string]any, error) {
	if v == nil {
		return nil, fmt.Errorf("config: missing %s", name)
	}
	mm, ok := v.(map[string]any)
	if !ok {
		return nil, fmt.Errorf("config: %s must be a mapping", name)
	}
	return mm, nil
}

func parseSourceBlock(configDir string, m map[string]any) (string, string, string, error) {
	ipath, _ := m["path"].(string)
	ifmt, _ := m["format"].(string)
	if ipath == "" || ifmt == "" {
		return "", "", "", fmt.Errorf("config: source: path and format are required")
	}
	var q string
	switch ifmt {
	case "csv", "ndjson":
	case "sqlite":
		q, _ = m["query"].(string)
		if strings.TrimSpace(q) == "" {
			return "", "", "", fmt.Errorf("config: source: query is required for sqlite")
		}
	default:
		return "", "", "", fmt.Errorf("config: unsupported format: %s", ifmt)
	}
	return resolvePath(configDir, ipath), ifmt, q, nil
}

func parseStage(configDir string, m map[string]any) (StageConfig, error) {
	t, _ := m["type"].(string)
	switch t {
	case "filter":
		w, ok := m["where"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("filter: missing where")
		}
		col, _ := w["column"].(string)
		op, _ := w["op"].(string)
		val := ""
		switch v := w["value"].(type) {
		case string:
			val = v
		default:
			val = fmt.Sprint(v)
		}
		return StageConfig{Type: "filter", Filter: &FilterConfig{Column: col, Op: op, Value: val}}, nil
	case "project":
		colsRaw, ok := m["columns"].([]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("project: missing columns")
		}
		var cols []ProjectColumn
		seen := map[string]bool{}
		for _, c := range colsRaw {
			switch v := c.(type) {
			case string:
				if seen[v] {
					return StageConfig{}, fmt.Errorf("project: rename collision on %q", v)
				}
				seen[v] = true
				cols = append(cols, ProjectColumn{Name: v, As: v})
			case map[string]any:
				name, _ := v["name"].(string)
				as, _ := v["as"].(string)
				if name == "" || as == "" {
					return StageConfig{}, fmt.Errorf("project: mapping entry needs name and as")
				}
				if seen[as] {
					return StageConfig{}, fmt.Errorf("project: rename collision on %q", as)
				}
				seen[as] = true
				cols = append(cols, ProjectColumn{Name: name, As: as})
			default:
				return StageConfig{}, fmt.Errorf("project: columns entry must be string or mapping")
			}
		}
		return StageConfig{Type: "project", Project: &ProjectConfig{Columns: cols}}, nil
	case "sort":
		keysRaw, ok := m["keys"].([]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("sort: missing keys")
		}
		var keys []SortKey
		for _, k := range keysRaw {
			km, ok := k.(map[string]any)
			if !ok {
				return StageConfig{}, fmt.Errorf("sort: key must be mapping")
			}
			col, _ := km["column"].(string)
			if col == "" {
				return StageConfig{}, fmt.Errorf("sort: key column required")
			}
			order, _ := km["order"].(string)
			if order == "" {
				order = "asc"
			}
			if order != "asc" && order != "desc" {
				return StageConfig{}, fmt.Errorf("sort: key order must be asc or desc")
			}
			as, _ := km["as"].(string)
			if as == "" {
				as = "string"
			}
			if as != "string" && as != "number" {
				return StageConfig{}, fmt.Errorf("sort: key as must be string or number")
			}
			keys = append(keys, SortKey{Column: col, Order: order, As: as})
		}
		return StageConfig{Type: "sort", Sort: &SortConfig{Keys: keys}}, nil
	case "limit":
		cntRaw, ok := m["count"]
		if !ok {
			return StageConfig{}, fmt.Errorf("limit: missing count")
		}
		cnt, err := toInt(cntRaw)
		if err != nil || cnt < 0 {
			return StageConfig{}, fmt.Errorf("limit: count must be a non-negative integer")
		}
		return StageConfig{Type: "limit", Limit: &LimitConfig{Count: cnt}}, nil
	case "group":
		byRaw, ok := m["by"]
		if !ok {
			return StageConfig{}, fmt.Errorf("group: missing by")
		}
		by, err := toStringList(byRaw)
		if err != nil || len(by) == 0 {
			return StageConfig{}, fmt.Errorf("group: by must be a non-empty list of column names")
		}
		aggsRaw, ok := m["aggregates"].([]any)
		if !ok || len(aggsRaw) == 0 {
			return StageConfig{}, fmt.Errorf("group: aggregates must be a non-empty list")
		}
		var aggs []Aggregate
		seen := map[string]bool{}
		for _, a := range aggsRaw {
			am, ok := a.(map[string]any)
			if !ok {
				return StageConfig{}, fmt.Errorf("group: aggregate must be mapping")
			}
			as, _ := am["as"].(string)
			op, _ := am["op"].(string)
			col, _ := am["column"].(string)
			if as == "" {
				return StageConfig{}, fmt.Errorf("group: aggregate.as is required")
			}
			if seen[as] {
				return StageConfig{}, fmt.Errorf("group: duplicate aggregate as %q", as)
			}
			seen[as] = true
			switch op {
			case "count":
			case "sum", "min", "max", "avg":
				if col == "" {
					return StageConfig{}, fmt.Errorf("group: %s requires column", op)
				}
			default:
				return StageConfig{}, fmt.Errorf("group: unknown op %q", op)
			}
			aggs = append(aggs, Aggregate{As: as, Op: op, Column: col})
		}
		return StageConfig{Type: "group", Group: &GroupConfig{By: by, Aggregates: aggs}}, nil
	case "join":
		kind, _ := m["kind"].(string)
		if kind != "inner" && kind != "left" {
			return StageConfig{}, fmt.Errorf("join: kind must be inner or left")
		}
		onRaw, ok := m["on"]
		if !ok {
			return StageConfig{}, fmt.Errorf("join: missing on")
		}
		on, err := toStringList(onRaw)
		if err != nil || len(on) == 0 {
			return StageConfig{}, fmt.Errorf("join: on must be a non-empty list")
		}
		rightRaw, ok := m["right"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("join: missing right")
		}
		inmRaw, ok := rightRaw["input"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("join: missing right.input")
		}
		rp, rf, rq, err := parseSourceBlock(configDir, inmRaw)
		if err != nil {
			return StageConfig{}, err
		}
		jc := &JoinConfig{Kind: kind, On: on, RightPath: rp, RightFmt: rf, RightQry: rq, ConfigDir: configDir}
		if sel, ok := rightRaw["select"]; ok {
			selList, err := toStringList(sel)
			if err != nil {
				return StageConfig{}, fmt.Errorf("join: select: %w", err)
			}
			jc.Select = selList
			jc.HasSelect = true
		}
		if px, ok := rightRaw["prefix"].(string); ok {
			jc.Prefix = px
		}
		return StageConfig{Type: "join", Join: jc}, nil
	case "dedup":
		byRaw, ok := m["by"]
		if !ok {
			return StageConfig{}, fmt.Errorf("dedup: missing by")
		}
		by, err := toStringList(byRaw)
		if err != nil || len(by) == 0 {
			return StageConfig{}, fmt.Errorf("dedup: by must be a non-empty list")
		}
		keep := "first"
		if kRaw, ok := m["keep"]; ok {
			ks, sOk := kRaw.(string)
			if !sOk {
				return StageConfig{}, fmt.Errorf("dedup: keep must be first, last, min, max, or unique")
			}
			if ks != "first" && ks != "last" && ks != "min" && ks != "max" && ks != "unique" {
				return StageConfig{}, fmt.Errorf("dedup: keep must be first, last, min, max, or unique")
			}
			keep = ks
		}
		on := ""
		if oRaw, ok := m["on"]; ok {
			os, sOk := oRaw.(string)
			if !sOk || os == "" {
				return StageConfig{}, fmt.Errorf("dedup: on must be a non-empty column name string")
			}
			on = os
		}
		fallback := ""
		if fRaw, ok := m["fallback"]; ok {
			fs, sOk := fRaw.(string)
			if !sOk {
				return StageConfig{}, fmt.Errorf("dedup: fallback must be first or last")
			}
			if fs != "first" && fs != "last" {
				return StageConfig{}, fmt.Errorf("dedup: fallback must be first or last")
			}
			fallback = fs
		}
		if keep == "min" || keep == "max" {
			if on == "" {
				return StageConfig{}, fmt.Errorf("dedup: on is required when keep is %s", keep)
			}
			if fallback == "" {
				fallback = "first"
			}
		} else {
			if on != "" {
				return StageConfig{}, fmt.Errorf("dedup: on must be absent when keep is %s", keep)
			}
			if fallback != "" {
				return StageConfig{}, fmt.Errorf("dedup: fallback must be absent when keep is %s", keep)
			}
		}
		var when *FilterConfig
		if wRaw, ok := m["when"]; ok {
			wm, wOk := wRaw.(map[string]any)
			if !wOk {
				return StageConfig{}, fmt.Errorf("dedup: when must be a mapping")
			}
			wcol, _ := wm["column"].(string)
			wop, _ := wm["op"].(string)
			if wcol == "" || wop == "" {
				return StageConfig{}, fmt.Errorf("dedup: when must have column and op")
			}
			wval := ""
			if v, exists := wm["value"]; exists {
				switch vt := v.(type) {
				case string:
					wval = vt
				default:
					wval = fmt.Sprint(vt)
				}
			}
			switch wop {
			case "==", "!=", ">", ">=", "<", "<=":
			default:
				return StageConfig{}, fmt.Errorf("dedup: when.op %q is not supported", wop)
			}
			when = &FilterConfig{Column: wcol, Op: wop, Value: wval}
		}
		return StageConfig{Type: "dedup", Dedup: &DedupConfig{By: by, Keep: keep, On: on, Fallback: fallback, When: when}}, nil
	case "rank":
		allowed := map[string]bool{"type": true, "partition_by": true, "order_by": true, "method": true, "into": true, "start": true, "skip_nulls": true, "emit_peers": true, "reset_on": true, "bounds": true}
		for k := range m {
			if !allowed[k] {
				return StageConfig{}, fmt.Errorf("rank: unknown field %s", k)
			}
		}
		var partBy []string
		if pRaw, ok := m["partition_by"]; ok {
			pb, err := toStringList(pRaw)
			if err != nil {
				return StageConfig{}, fmt.Errorf("rank: partition_by must be a list of strings")
			}
			partBy = pb
		}
		obRaw, ok := m["order_by"]
		if !ok {
			return StageConfig{}, fmt.Errorf("rank: order_by is required")
		}
		obArr, obOk := obRaw.([]any)
		if !obOk || len(obArr) == 0 {
			return StageConfig{}, fmt.Errorf("rank: order_by must be a non-empty list")
		}
		var orderBy []RankSortKey
		for _, ei := range obArr {
			em, emOk := ei.(map[string]any)
			if !emOk {
				return StageConfig{}, fmt.Errorf("rank: order_by entry must be a mapping")
			}
			col, _ := em["column"].(string)
			as, _ := em["as"].(string)
			ord, _ := em["order"].(string)
			np, _ := em["null_position"].(string)
			if col == "" {
				return StageConfig{}, fmt.Errorf("rank: order_by entry missing column")
			}
			if as != "string" && as != "number" {
				return StageConfig{}, fmt.Errorf("rank: order_by entry as must be string or number")
			}
			if ord != "asc" && ord != "desc" {
				return StageConfig{}, fmt.Errorf("rank: order_by entry order must be asc or desc")
			}
			if np != "first" && np != "last" {
				return StageConfig{}, fmt.Errorf("rank: null_position must be first or last")
			}
			orderBy = append(orderBy, RankSortKey{Column: col, As: as, Order: ord, NullPosition: np})
		}
		method := "dense"
		if mRaw, ok := m["method"]; ok {
			ms, sOk := mRaw.(string)
			if !sOk || (ms != "dense" && ms != "rank" && ms != "row" && ms != "percent") {
				return StageConfig{}, fmt.Errorf("rank: method must be dense, rank, row, or percent")
			}
			method = ms
		}
		intoRaw, iok := m["into"]
		if !iok {
			return StageConfig{}, fmt.Errorf("rank: into is required")
		}
		into, intoOk := intoRaw.(string)
		if !intoOk || into == "" {
			return StageConfig{}, fmt.Errorf("rank: into must be a non-empty string")
		}
		start := 1
		startSpecified := false
		if sRaw, ok := m["start"]; ok {
			startSpecified = true
			var ss string
			switch v := sRaw.(type) {
			case string:
				ss = v
			case int64:
				if v < 0 {
					return StageConfig{}, fmt.Errorf("rank: start must be a non-negative integer literal")
				}
				ss = strconv.FormatInt(v, 10)
			default:
				return StageConfig{}, fmt.Errorf("rank: start must be a non-negative integer literal")
			}
			if len(ss) == 0 {
				return StageConfig{}, fmt.Errorf("rank: start must be a non-negative integer literal")
			}
			for _, c := range ss {
				if c < '0' || c > '9' {
					return StageConfig{}, fmt.Errorf("rank: start must be a non-negative integer literal")
				}
			}
			if len(ss) > 1 && ss[0] == '0' {
				return StageConfig{}, fmt.Errorf("rank: start must be a non-negative integer literal")
			}
			iv := 0
			for _, c := range ss {
				iv = iv*10 + int(c-'0')
			}
			start = iv
		}
		if method == "percent" && startSpecified {
			return StageConfig{}, fmt.Errorf("rank: percent does not accept start")
		}
		skipNulls := false
		if snRaw, ok := m["skip_nulls"]; ok {
			switch v := snRaw.(type) {
			case bool:
				skipNulls = v
			case string:
				if v != "true" && v != "false" {
					return StageConfig{}, fmt.Errorf("rank: skip_nulls must be true or false")
				}
				skipNulls = v == "true"
			default:
				return StageConfig{}, fmt.Errorf("rank: skip_nulls must be true or false")
			}
		}
		emitPeers := ""
		if epRaw, ok := m["emit_peers"]; ok {
			eps, epOk := epRaw.(string)
			if !epOk || eps == "" {
				return StageConfig{}, fmt.Errorf("rank: emit_peers must be a non-empty string")
			}
			if eps == into {
				return StageConfig{}, fmt.Errorf("rank: emit_peers must differ from into")
			}
			emitPeers = eps
		}
		resetOn := ""
		if roRaw, ok := m["reset_on"]; ok {
			ros, roOk := roRaw.(string)
			if !roOk || ros == "" {
				return StageConfig{}, fmt.Errorf("rank: reset_on must be a non-empty string")
			}
			if method == "percent" {
				return StageConfig{}, fmt.Errorf("rank: reset_on not allowed with percent")
			}
			if ros == into {
				return StageConfig{}, fmt.Errorf("rank: reset_on must differ from into")
			}
			if emitPeers != "" && ros == emitPeers {
				return StageConfig{}, fmt.Errorf("rank: reset_on must differ from emit_peers")
			}
			resetOn = ros
		}
		hasBounds := false
		boundsMin := 0
		boundsMax := 0
		if bRaw, ok := m["bounds"]; ok {
			if method == "percent" {
				return StageConfig{}, fmt.Errorf("rank: bounds not allowed with percent")
			}
			bm, bmOk := bRaw.(map[string]any)
			if !bmOk {
				return StageConfig{}, fmt.Errorf("rank: bounds must be a mapping with min and max")
			}
			parseBoundInt := func(key string) (int, error) {
				v, present := bm[key]
				if !present {
					return 0, fmt.Errorf("rank: bounds missing %s", key)
				}
				var ss string
				switch vv := v.(type) {
				case string:
					ss = vv
				case int64:
					if vv < 0 {
						return 0, fmt.Errorf("rank: bounds %s must be a non-negative integer literal", key)
					}
					ss = strconv.FormatInt(vv, 10)
				default:
					return 0, fmt.Errorf("rank: bounds %s must be a non-negative integer literal", key)
				}
				if len(ss) == 0 {
					return 0, fmt.Errorf("rank: bounds %s must be a non-negative integer literal", key)
				}
				for _, c := range ss {
					if c < '0' || c > '9' {
						return 0, fmt.Errorf("rank: bounds %s must be a non-negative integer literal", key)
					}
				}
				if len(ss) > 1 && ss[0] == '0' {
					return 0, fmt.Errorf("rank: bounds %s must be a non-negative integer literal", key)
				}
				iv := 0
				for _, c := range ss {
					iv = iv*10 + int(c-'0')
				}
				return iv, nil
			}
			var berr error
			boundsMin, berr = parseBoundInt("min")
			if berr != nil {
				return StageConfig{}, berr
			}
			boundsMax, berr = parseBoundInt("max")
			if berr != nil {
				return StageConfig{}, berr
			}
			if boundsMax < boundsMin {
				return StageConfig{}, fmt.Errorf("rank: bounds max (%d) must be >= min (%d)", boundsMax, boundsMin)
			}
			hasBounds = true
		}
		return StageConfig{Type: "rank", Rank: &RankConfig{PartitionBy: partBy, OrderBy: orderBy, Method: method, Into: into, Start: start, SkipNulls: skipNulls, EmitPeers: emitPeers, ResetOn: resetOn, HasBounds: hasBounds, BoundsMin: boundsMin, BoundsMax: boundsMax}}, nil
	case "pivot":
		return parsePivot(m)
	case "unpivot":
		return parseUnpivot(m)
	case "bucket":
		return parseBucket(m)
	case "window":
		return parseWindow(m)
	default:
		return StageConfig{}, fmt.Errorf("unknown stage type: %s", t)
	}
}

// parsePivot implements round-6 pivot config parsing with strict field set.
func parsePivot(m map[string]any) (StageConfig, error) {
	allowed := map[string]bool{
		"type": true, "index": true, "columns": true, "values": true,
		"as": true, "agg": true, "fill": true, "sort_columns": true,
		"column_prefix": true, "strict_schema": true, "drop_empty": true,
		"on_conflict": true,
	}
	for k := range m {
		if !allowed[k] {
			return StageConfig{}, fmt.Errorf("config: pivot: unknown field %s", k)
		}
	}
	idxRaw, ok := m["index"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: index must be a non-empty list")
	}
	index, err := toStringList(idxRaw)
	if err != nil || len(index) == 0 {
		return StageConfig{}, fmt.Errorf("config: pivot: index must be a non-empty list")
	}
	colsRaw, ok := m["columns"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: columns is required")
	}
	colsStr, ok := colsRaw.(string)
	if !ok || colsStr == "" {
		return StageConfig{}, fmt.Errorf("config: pivot: columns is required")
	}
	valRaw, ok := m["values"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: values is required")
	}
	valStr, ok := valRaw.(string)
	if !ok || valStr == "" {
		return StageConfig{}, fmt.Errorf("config: pivot: values is required")
	}
	asRaw, ok := m["as"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: as is required")
	}
	asStr, ok := asRaw.(string)
	if !ok || (asStr != "string" && asStr != "number") {
		return StageConfig{}, fmt.Errorf("config: pivot: as must be string or number")
	}
	aggRaw, ok := m["agg"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: agg is required")
	}
	aggStr, ok := aggRaw.(string)
	if !ok {
		return StageConfig{}, fmt.Errorf("config: pivot: agg is required")
	}
	switch aggStr {
	case "sum", "min", "max", "avg", "count", "first", "last":
	default:
		return StageConfig{}, fmt.Errorf("config: pivot: unknown agg %s", aggStr)
	}
	switch aggStr {
	case "sum", "min", "max", "avg":
		if asStr != "number" {
			return StageConfig{}, fmt.Errorf("config: pivot: agg %s requires as: number", aggStr)
		}
	case "first", "last":
		if asStr != "string" {
			return StageConfig{}, fmt.Errorf("config: pivot: agg %s requires as: string", aggStr)
		}
	}
	fill := ""
	if v, ok := m["fill"]; ok {
		switch vv := v.(type) {
		case string:
			fill = vv
		default:
			fill = fmt.Sprint(vv)
		}
	}
	sortCols := "asc"
	if v, ok := m["sort_columns"]; ok {
		s, sOk := v.(string)
		if !sOk || (s != "asc" && s != "desc" && s != "ingest") {
			return StageConfig{}, fmt.Errorf("config: pivot: unknown sort_columns %v", v)
		}
		sortCols = s
	}
	prefix := ""
	if v, ok := m["column_prefix"]; ok {
		s, sOk := v.(string)
		if !sOk {
			return StageConfig{}, fmt.Errorf("config: pivot: column_prefix must be a string")
		}
		prefix = s
	}
	strictSchema := false
	if v, ok := m["strict_schema"]; ok {
		switch vv := v.(type) {
		case bool:
			strictSchema = vv
		case string:
			if vv != "true" && vv != "false" {
				return StageConfig{}, fmt.Errorf("config: pivot: strict_schema must be true or false")
			}
			strictSchema = vv == "true"
		default:
			return StageConfig{}, fmt.Errorf("config: pivot: strict_schema must be true or false")
		}
	}
	dropEmpty := false
	if v, ok := m["drop_empty"]; ok {
		switch vv := v.(type) {
		case bool:
			dropEmpty = vv
		case string:
			if vv != "true" && vv != "false" {
				return StageConfig{}, fmt.Errorf("config: pivot: drop_empty must be true or false")
			}
			dropEmpty = vv == "true"
		default:
			return StageConfig{}, fmt.Errorf("config: pivot: drop_empty must be true or false")
		}
	}
	onConflict := "error"
	_, onConflictPresent := m["on_conflict"]
	if onConflictPresent {
		v := m["on_conflict"]
		s, sOk := v.(string)
		if !sOk || (s != "error" && s != "keep_first" && s != "keep_last") {
			return StageConfig{}, fmt.Errorf("config: pivot: unknown on_conflict %v", v)
		}
		onConflict = s
	}
	if onConflictPresent {
		if aggStr != "first" && aggStr != "last" {
			return StageConfig{}, fmt.Errorf("config: pivot: on_conflict only valid with agg: first or agg: last")
		}
		if aggStr == "first" && onConflict == "keep_last" {
			return StageConfig{}, fmt.Errorf("config: pivot: keep_last invalid with agg: first")
		}
		if aggStr == "last" && onConflict == "keep_first" {
			return StageConfig{}, fmt.Errorf("config: pivot: keep_first invalid with agg: last")
		}
	}
	return StageConfig{Type: "pivot", Pivot: &PivotConfig{
		Index:        index,
		Columns:      colsStr,
		Values:       valStr,
		As:           asStr,
		Agg:          aggStr,
		Fill:         fill,
		SortColumns:  sortCols,
		ColumnPrefix: prefix,
		StrictSchema: strictSchema,
		DropEmpty:    dropEmpty,
		OnConflict:   onConflict,
	}}, nil
}

// parseUnpivot implements round-7 unpivot config parsing with strict field set.
func parseUnpivot(m map[string]any) (StageConfig, error) {
	allowed := map[string]bool{
		"type": true, "id": true, "measures": true, "measures_match": true,
		"exclude": true, "variable": true, "axes": true, "value": true,
		"variable_strip_prefix": true, "variable_strip_suffix": true,
		"drop_empty": true, "on_missing": true, "sort": true,
		"value_type": true,
	}
	for k := range m {
		if !allowed[k] {
			return StageConfig{}, fmt.Errorf("config: unpivot: unknown field %s", k)
		}
	}
	uc := &UnpivotConfig{OnMissing: "keep_empty", Sort: "input", ValueType: "pass"}
	idRaw, ok := m["id"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: unpivot: id must be a non-empty list")
	}
	idList, err := toStringList(idRaw)
	if err != nil || len(idList) == 0 {
		return StageConfig{}, fmt.Errorf("config: unpivot: id must be a non-empty list")
	}
	seenId := map[string]bool{}
	for _, c := range idList {
		if c == "" {
			return StageConfig{}, fmt.Errorf("config: unpivot: id must be a non-empty list")
		}
		if seenId[c] {
			return StageConfig{}, fmt.Errorf("config: unpivot: id has duplicate column %s", c)
		}
		seenId[c] = true
	}
	uc.Id = idList

	_, hasMeasures := m["measures"]
	_, hasMatch := m["measures_match"]
	if hasMeasures && hasMatch {
		return StageConfig{}, fmt.Errorf("config: unpivot: exactly one of measures or measures_match is required")
	}
	if !hasMeasures && !hasMatch {
		return StageConfig{}, fmt.Errorf("config: unpivot: exactly one of measures or measures_match is required")
	}
	if hasMeasures {
		uc.HasMeasures = true
		ml, err := toStringList(m["measures"])
		if err != nil || len(ml) == 0 {
			return StageConfig{}, fmt.Errorf("config: unpivot: measures must be a non-empty list")
	}
		seenM := map[string]bool{}
		for _, c := range ml {
			if c == "" {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures must be a non-empty list")
			}
			if seenM[c] {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures has duplicate column %s", c)
			}
			seenM[c] = true
			if seenId[c] {
				return StageConfig{}, fmt.Errorf("config: unpivot: column %s appears in both id and measures", c)
			}
		}
		uc.Measures = ml
	}
	if hasMatch {
		uc.HasMeasuresMatch = true
		mmRaw := m["measures_match"]
		mm, ok := mmRaw.(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: unpivot: measures_match must be a mapping")
		}
		mmAllowed := map[string]bool{"prefix": true, "suffix": true, "regex": true}
		for k := range mm {
			if !mmAllowed[k] {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match unknown selector %s", k)
			}
		}
		anySel := false
		if v, ok := mm["prefix"]; ok {
			s, sOk := v.(string)
			if !sOk {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.prefix must be a string")
			}
			if s == "" {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.prefix must be non-empty")
			}
			uc.MatchPrefix = s
			uc.HasMatchPrefix = true
			anySel = true
		}
		if v, ok := mm["suffix"]; ok {
			s, sOk := v.(string)
			if !sOk {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.suffix must be a string")
			}
			if s == "" {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.suffix must be non-empty")
			}
			uc.MatchSuffix = s
			uc.HasMatchSuffix = true
			anySel = true
		}
		if v, ok := mm["regex"]; ok {
			s, sOk := v.(string)
			if !sOk {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.regex must be a string")
			}
			if s == "" {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.regex must be non-empty")
			}
			if _, err := regexp.Compile(s); err != nil {
				return StageConfig{}, fmt.Errorf("config: unpivot: measures_match.regex invalid: %v", err)
			}
			uc.MatchRegex = s
			uc.HasMatchRegex = true
			anySel = true
		}
		if !anySel {
			return StageConfig{}, fmt.Errorf("config: unpivot: measures_match requires at least one selector")
		}
	}

	if exRaw, ok := m["exclude"]; ok {
		if hasMeasures {
			return StageConfig{}, fmt.Errorf("config: unpivot: exclude is only valid with measures_match")
		}
		el, err := toStringList(exRaw)
		if err != nil {
			return StageConfig{}, fmt.Errorf("config: unpivot: exclude must be a list of strings")
		}
		uc.Exclude = el
		uc.HasExclude = true
	}

	_, hasVariable := m["variable"]
	_, hasAxes := m["axes"]
	if hasVariable && hasAxes {
		return StageConfig{}, fmt.Errorf("config: unpivot: variable and axes are mutually exclusive")
	}
	if !hasVariable && !hasAxes {
		return StageConfig{}, fmt.Errorf("config: unpivot: one of variable or axes is required")
	}
	valRaw, ok := m["value"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: unpivot: value must be a non-empty string")
	}
	valStr, ok := valRaw.(string)
	if !ok || valStr == "" {
		return StageConfig{}, fmt.Errorf("config: unpivot: value must be a non-empty string")
	}
	for _, c := range uc.Id {
		if c == valStr {
			return StageConfig{}, fmt.Errorf("config: unpivot: value must differ from id and variable")
		}
	}
	uc.Value = valStr

	if hasVariable {
		varStr, ok := m["variable"].(string)
		if !ok || varStr == "" {
			return StageConfig{}, fmt.Errorf("config: unpivot: variable must be a non-empty string")
		}
		if varStr == valStr {
			return StageConfig{}, fmt.Errorf("config: unpivot: variable must differ from id and value")
		}
		for _, c := range uc.Id {
			if c == varStr {
				return StageConfig{}, fmt.Errorf("config: unpivot: variable must differ from id and value")
			}
		}
		uc.Variable = varStr
		uc.HasVariable = true
	}

	if hasAxes {
		if !uc.HasMatchRegex {
			return StageConfig{}, fmt.Errorf("config: unpivot: axes requires measures_match with regex")
		}
		axRaw := m["axes"]
		axList, ok := axRaw.([]any)
		if !ok || len(axList) == 0 {
			return StageConfig{}, fmt.Errorf("config: unpivot: axes must be a non-empty list")
		}
		re, _ := regexp.Compile(uc.MatchRegex)
		nGroups := re.NumSubexp()
		seenAxis := map[string]bool{}
		for _, a := range axList {
			am, ok := a.(map[string]any)
			if !ok {
				return StageConfig{}, fmt.Errorf("config: unpivot: axes entry must be a mapping")
			}
			axAllowed := map[string]bool{"name": true, "group": true}
			nmRaw, nmOk := am["name"]
			if !nmOk {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis missing name")
			}
			nm, nmStrOk := nmRaw.(string)
			if !nmStrOk || nm == "" {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis name must be a non-empty string")
			}
			grpRaw, grpOk := am["group"]
			if !grpOk {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis %s missing group", nm)
			}
			var grp int
			switch gv := grpRaw.(type) {
			case int:
				grp = gv
			case int64:
				grp = int(gv)
			case float64:
				grp = int(gv)
			case string:
				parsed, perr := strconv.Atoi(gv)
				if perr != nil {
					return StageConfig{}, fmt.Errorf("config: unpivot: axis %s group must be a positive integer", nm)
				}
				grp = parsed
			default:
				return StageConfig{}, fmt.Errorf("config: unpivot: axis %s group must be a positive integer", nm)
			}
			if grp < 1 {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis %s group must be a positive integer", nm)
			}
			if grp > nGroups {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis %s group %d exceeds regex capture group count %d", nm, grp, nGroups)
			}
			for k := range am {
				if !axAllowed[k] {
					return StageConfig{}, fmt.Errorf("config: unpivot: unknown key %s in axis %s", k, nm)
				}
			}
			if seenAxis[nm] {
				return StageConfig{}, fmt.Errorf("config: unpivot: axes has duplicate name %s", nm)
			}
			seenAxis[nm] = true
			if nm == valStr {
				return StageConfig{}, fmt.Errorf("config: unpivot: axis name %s must differ from id and value", nm)
			}
			for _, c := range uc.Id {
				if c == nm {
					return StageConfig{}, fmt.Errorf("config: unpivot: axis name %s must differ from id and value", nm)
				}
			}
			uc.Axes = append(uc.Axes, AxisConfig{Name: nm, Group: grp})
		}
		uc.HasAxes = true
	}

	if v, ok := m["variable_strip_prefix"]; ok {
		s, sOk := v.(string)
		if !sOk {
			return StageConfig{}, fmt.Errorf("config: unpivot: variable_strip_prefix must be a string")
		}
		uc.VariableStripPrefix = s
	}
	if v, ok := m["variable_strip_suffix"]; ok {
		s, sOk := v.(string)
		if !sOk {
			return StageConfig{}, fmt.Errorf("config: unpivot: variable_strip_suffix must be a string")
		}
		uc.VariableStripSuffix = s
	}
	if v, ok := m["drop_empty"]; ok {
		switch vv := v.(type) {
		case bool:
			uc.DropEmpty = vv
		case string:
			if vv != "true" && vv != "false" {
				return StageConfig{}, fmt.Errorf("config: unpivot: drop_empty must be true or false")
			}
			uc.DropEmpty = vv == "true"
		default:
			return StageConfig{}, fmt.Errorf("config: unpivot: drop_empty must be true or false")
		}
	}
	if v, ok := m["on_missing"]; ok {
		s, sOk := v.(string)
		if !sOk || (s != "keep_empty" && s != "skip" && s != "error") {
			return StageConfig{}, fmt.Errorf("config: unpivot: on_missing must be keep_empty, skip, or error")
		}
		uc.OnMissing = s
	}
	if v, ok := m["sort"]; ok {
		s, sOk := v.(string)
		if !sOk || (s != "input" && s != "measure") {
			return StageConfig{}, fmt.Errorf("config: unpivot: sort must be input or measure")
		}
		uc.Sort = s
	}
	if v, ok := m["value_type"]; ok {
		s, sOk := v.(string)
		if !sOk || (s != "pass" && s != "number" && s != "string") {
			return StageConfig{}, fmt.Errorf("config: unpivot: value_type must be pass, number, or string")
		}
		uc.ValueType = s
	}
	return StageConfig{Type: "unpivot", Unpivot: uc}, nil
}

// parseBucket implements round-8 bucket config parsing.
func parseBucket(m map[string]any) (StageConfig, error) {
	allowed := map[string]bool{
		"type": true, "column": true, "into": true,
		"edges": true, "labels": true, "inclusive": true,
		"under_label": true, "over_label": true,
		"on_missing": true, "on_non_numeric": true,
		"width": true,
	}
	for k := range m {
		if !allowed[k] {
			return StageConfig{}, fmt.Errorf("config: bucket: unknown field %s", k)
		}
	}
	bc := &BucketConfig{Inclusive: "right", OnMissing: "keep_empty", OnNonNumeric: "error"}
	colV, ok := m["column"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: bucket: column must be a non-empty string")
	}
	colS, ok := colV.(string)
	if !ok || colS == "" {
		return StageConfig{}, fmt.Errorf("config: bucket: column must be a non-empty string")
	}
	bc.Column = colS
	intoV, ok := m["into"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: bucket: into must be a non-empty string")
	}
	intoS, ok := intoV.(string)
	if !ok || intoS == "" {
		return StageConfig{}, fmt.Errorf("config: bucket: into must be a non-empty string")
	}
	if intoS == bc.Column {
		return StageConfig{}, fmt.Errorf("config: bucket: into must differ from column")
	}
	bc.Into = intoS

	_, hasEdges := m["edges"]
	widthV, hasWidth := m["width"]
	if hasEdges == hasWidth {
		return StageConfig{}, fmt.Errorf("config: bucket: exactly one of edges or width is required")
	}

	if hasEdges {
		arr, ok := m["edges"].([]any)
		if !ok || len(arr) < 2 {
			return StageConfig{}, fmt.Errorf("config: bucket: edges must have at least two entries")
		}
		edges := make([]float64, len(arr))
		for i, e := range arr {
			var s string
			switch v := e.(type) {
			case string:
				s = v
			case int:
				s = strconv.Itoa(v)
			case int64:
				s = strconv.FormatInt(v, 10)
			case float64:
				s = strconv.FormatFloat(v, 'g', -1, 64)
			default:
				return StageConfig{}, fmt.Errorf("config: bucket: edges[%d] is not a finite number", i)
			}
			f, err := parseFiniteFloat(s)
			if err != nil {
				return StageConfig{}, fmt.Errorf("config: bucket: edges[%d] is not a finite number", i)
			}
			edges[i] = f
		}
		for i := 1; i < len(edges); i++ {
			if edges[i] <= edges[i-1] {
				return StageConfig{}, fmt.Errorf("config: bucket: edges must be strictly increasing")
			}
		}
		bc.Edges = edges
	} else {
		wm, ok := widthV.(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: bucket: width must be a mapping")
		}
		wAllowed := map[string]bool{"step": true, "start": true, "count": true}
		for k := range wm {
			if !wAllowed[k] {
				return StageConfig{}, fmt.Errorf("config: bucket: unknown key %s in width", k)
			}
		}
		stepV, ok := wm["step"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: bucket: width.step must be a positive finite number")
		}
		stepStr := toNumStr(stepV)
		step, err := parseFiniteFloat(stepStr)
		if err != nil || step <= 0 {
			return StageConfig{}, fmt.Errorf("config: bucket: width.step must be a positive finite number")
		}
		bc.WidthStep = step
		start := 0.0
		if sv, ok := wm["start"]; ok {
			startStr := toNumStr(sv)
			sf, err := parseFiniteFloat(startStr)
			if err != nil {
				return StageConfig{}, fmt.Errorf("config: bucket: width.start must be a finite number")
			}
			start = sf
		}
		bc.WidthStart = start
		cntV, ok := wm["count"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: bucket: width.count must be a positive integer")
		}
		var cnt int
		switch cv := cntV.(type) {
		case int:
			cnt = cv
		case int64:
			cnt = int(cv)
		case string:
			n, err := strconv.Atoi(cv)
			if err != nil {
				return StageConfig{}, fmt.Errorf("config: bucket: width.count must be a positive integer")
			}
			cnt = n
		case float64:
			if cv != float64(int(cv)) {
				return StageConfig{}, fmt.Errorf("config: bucket: width.count must be a positive integer")
			}
			cnt = int(cv)
		default:
			return StageConfig{}, fmt.Errorf("config: bucket: width.count must be a positive integer")
		}
		if cnt < 1 {
			return StageConfig{}, fmt.Errorf("config: bucket: width.count must be a positive integer")
		}
		bc.WidthCount = cnt
		bc.UseWidth = true
		edges := make([]float64, cnt+1)
		for i := 0; i <= cnt; i++ {
			edges[i] = start + float64(i)*step
		}
		bc.Edges = edges
	}

	if inc, ok := m["inclusive"]; ok {
		s, ok := inc.(string)
		if !ok || (s != "left" && s != "right") {
			return StageConfig{}, fmt.Errorf("config: bucket: inclusive must be left or right")
		}
		bc.Inclusive = s
	}

	if lv, ok := m["labels"]; ok {
		arr, ok := lv.([]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: bucket: labels length 0 does not match edges-1 %d", len(bc.Edges)-1)
		}
		labels := make([]string, len(arr))
		seen := map[string]bool{}
		for i, e := range arr {
			s, ok := e.(string)
			if !ok || s == "" {
				return StageConfig{}, fmt.Errorf("config: bucket: labels[%d] must be a non-empty string", i)
			}
			if seen[s] {
				return StageConfig{}, fmt.Errorf("config: bucket: labels has duplicate entry %s", s)
			}
			seen[s] = true
			labels[i] = s
		}
		if len(labels) != len(bc.Edges)-1 {
			return StageConfig{}, fmt.Errorf("config: bucket: labels length %d does not match edges-1 %d", len(labels), len(bc.Edges)-1)
		}
		bc.Labels = labels
		bc.HasLabels = true
	}

	if uv, ok := m["under_label"]; ok {
		s, ok := uv.(string)
		if !ok || s == "" {
			return StageConfig{}, fmt.Errorf("config: bucket: under_label must be a non-empty string")
		}
		if bc.HasLabels {
			for _, l := range bc.Labels {
				if l == s {
					return StageConfig{}, fmt.Errorf("config: bucket: under_label collides with labels entry %s", s)
				}
			}
		}
		bc.UnderLabel = s
		bc.HasUnderLabel = true
	}
	if ov, ok := m["over_label"]; ok {
		s, ok := ov.(string)
		if !ok || s == "" {
			return StageConfig{}, fmt.Errorf("config: bucket: over_label must be a non-empty string")
		}
		if bc.HasLabels {
			for _, l := range bc.Labels {
				if l == s {
					return StageConfig{}, fmt.Errorf("config: bucket: over_label collides with labels entry %s", s)
				}
			}
		}
		bc.OverLabel = s
		bc.HasOverLabel = true
	}

	if omv, ok := m["on_missing"]; ok {
		s, ok := omv.(string)
		if !ok || (s != "keep_empty" && s != "drop" && s != "error") {
			return StageConfig{}, fmt.Errorf("config: bucket: on_missing must be keep_empty, drop, or error")
		}
		bc.OnMissing = s
	}
	if onv, ok := m["on_non_numeric"]; ok {
		s, ok := onv.(string)
		if !ok || (s != "error" && s != "drop" && s != "keep_empty") {
			return StageConfig{}, fmt.Errorf("config: bucket: on_non_numeric must be error, drop, or keep_empty")
		}
		bc.OnNonNumeric = s
	}
	return StageConfig{Type: "bucket", Bucket: bc}, nil
}

// parseWindow implements round-9 window stage config parsing.
func parseWindow(m map[string]any) (StageConfig, error) {
	allowed := map[string]bool{
		"type": true, "time_column": true, "time_format": true,
		"window": true, "partition_by": true, "aggregates": true,
		"window_start_into": true, "window_end_into": true,
		"emit_time_format": true, "allowed_lateness": true,
		"on_late": true, "on_missing_time": true,
		"on_non_parseable_time": true, "emit_empty_windows": true,
		"emit_schema": true, "metric_name_into": true, "metric_value_into": true,
		"emit_mode": true, "out_order": true,
	}
	for k := range m {
		if !allowed[k] {
			return StageConfig{}, fmt.Errorf("config: window: unknown field %s", k)
		}
	}
	wc := &WindowConfig{OnLate: "drop", OnMissingTime: "error", OnNonParseableTime: "error"}
	// time_column
	tcRaw, ok := m["time_column"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: time_column must be a non-empty string")
	}
	tcStr, ok := tcRaw.(string)
	if !ok || tcStr == "" {
		return StageConfig{}, fmt.Errorf("config: window: time_column must be a non-empty string")
	}
	wc.TimeColumn = tcStr
	// time_format
	tfRaw, ok := m["time_format"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: time_format must be unix_seconds, unix_millis, or rfc3339")
	}
	tfStr, ok := tfRaw.(string)
	if !ok || (tfStr != "unix_seconds" && tfStr != "unix_millis" && tfStr != "rfc3339") {
		return StageConfig{}, fmt.Errorf("config: window: time_format must be unix_seconds, unix_millis, or rfc3339")
	}
	wc.TimeFormat = tfStr
	wc.EmitTimeFormat = tfStr
	// window (tumble xor slide xor session)
	wRaw, ok := m["window"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: exactly one of window.tumble, window.slide, or window.session is required")
	}
	wm, ok := wRaw.(map[string]any)
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: exactly one of window.tumble, window.slide, or window.session is required")
	}
	_, hasT := wm["tumble"]
	_, hasS := wm["slide"]
	_, hasSess := wm["session"]
	modeCount := 0
	if hasT {
		modeCount++
	}
	if hasS {
		modeCount++
	}
	if hasSess {
		modeCount++
	}
	if modeCount != 1 {
		return StageConfig{}, fmt.Errorf("config: window: exactly one of window.tumble, window.slide, or window.session is required")
	}
	if hasT {
		tm, ok := wm["tumble"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: tumble.size must be a positive finite number")
		}
		szRaw, ok := tm["size"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: tumble.size must be a positive finite number")
		}
		sz, err := parseFiniteFloat(toNumStr(szRaw))
		if err != nil || sz <= 0 {
			return StageConfig{}, fmt.Errorf("config: window: tumble.size must be a positive finite number")
		}
		wc.TumbleSize = sz
		if orRaw, ok := tm["origin"]; ok {
			or, err := parseFiniteFloat(toNumStr(orRaw))
			if err != nil {
				return StageConfig{}, fmt.Errorf("config: window: tumble.origin must be a finite number")
			}
			wc.TumbleOrigin = or
		}
		wc.UseTumble = true
	} else if hasS {
		sm, ok := wm["slide"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: slide.size must be a positive finite number")
		}
		szRaw, ok := sm["size"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: slide.size must be a positive finite number")
		}
		sz, err := parseFiniteFloat(toNumStr(szRaw))
		if err != nil || sz <= 0 {
			return StageConfig{}, fmt.Errorf("config: window: slide.size must be a positive finite number")
		}
		stRaw, ok := sm["step"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: slide.step must be a positive finite number")
		}
		st, err := parseFiniteFloat(toNumStr(stRaw))
		if err != nil || st <= 0 {
			return StageConfig{}, fmt.Errorf("config: window: slide.step must be a positive finite number")
		}
		if st > sz {
			return StageConfig{}, fmt.Errorf("config: window: slide.step must be <= slide.size")
		}
		wc.SlideSize = sz
		wc.SlideStep = st
		if orRaw, ok := sm["origin"]; ok {
			or, err := parseFiniteFloat(toNumStr(orRaw))
			if err != nil {
				return StageConfig{}, fmt.Errorf("config: window: slide.origin must be a finite number")
			}
			wc.SlideOrigin = or
		}
		wc.UseSlide = true
	} else {
		// session
		ssm, ok := wm["session"].(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: session.gap must be a positive finite number")
		}
		for k := range ssm {
			if k != "gap" && k != "max_duration" {
				return StageConfig{}, fmt.Errorf("config: window: session unknown field %s", k)
			}
		}
		gapRaw, ok := ssm["gap"]
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: session.gap must be a positive finite number")
		}
		gap, err := parseFiniteFloat(toNumStr(gapRaw))
		if err != nil || gap <= 0 {
			return StageConfig{}, fmt.Errorf("config: window: session.gap must be a positive finite number")
		}
		wc.SessionGap = gap
		if mdRaw, ok := ssm["max_duration"]; ok {
			md, err := parseFiniteFloat(toNumStr(mdRaw))
			if err != nil || md <= 0 {
				return StageConfig{}, fmt.Errorf("config: window: session.max_duration must be a positive finite number")
			}
			if md < gap {
				return StageConfig{}, fmt.Errorf("config: window: session.max_duration must be >= session.gap")
			}
			wc.SessionMaxDuration = md
			wc.SessionHasMaxDur = true
		}
		wc.UseSession = true
	}
	// partition_by
	if pbRaw, ok := m["partition_by"]; ok {
		pb, err := toStringList(pbRaw)
		if err != nil {
			return StageConfig{}, fmt.Errorf("config: window: partition_by must be a list of strings")
		}
		seenPB := map[string]bool{}
		for _, c := range pb {
			if c == "" {
				return StageConfig{}, fmt.Errorf("config: window: partition_by must be a list of non-empty strings")
			}
			if seenPB[c] {
				return StageConfig{}, fmt.Errorf("config: window: partition_by has duplicate column %s", c)
			}
			seenPB[c] = true
		}
		wc.PartitionBy = pb
	}
	// window_start_into / window_end_into
	wsiRaw, ok := m["window_start_into"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: window_start_into must be a non-empty string")
	}
	wsi, ok := wsiRaw.(string)
	if !ok || wsi == "" {
		return StageConfig{}, fmt.Errorf("config: window: window_start_into must be a non-empty string")
	}
	weiRaw, ok := m["window_end_into"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: window_end_into must be a non-empty string")
	}
	wei, ok := weiRaw.(string)
	if !ok || wei == "" {
		return StageConfig{}, fmt.Errorf("config: window: window_end_into must be a non-empty string")
	}
	if wsi == wei {
		return StageConfig{}, fmt.Errorf("config: window: window_start_into collides with window_end_into")
	}
	for _, pb := range wc.PartitionBy {
		if wsi == pb {
			return StageConfig{}, fmt.Errorf("config: window: window_start_into collides with partition_by column %s", pb)
		}
		if wei == pb {
			return StageConfig{}, fmt.Errorf("config: window: window_end_into collides with partition_by column %s", pb)
		}
	}
	wc.WindowStartInto = wsi
	wc.WindowEndInto = wei
	// aggregates
	agRaw, ok := m["aggregates"]
	if !ok {
		return StageConfig{}, fmt.Errorf("config: window: aggregates must be a non-empty list")
	}
	agList, ok := agRaw.([]any)
	if !ok || len(agList) == 0 {
		return StageConfig{}, fmt.Errorf("config: window: aggregates must be a non-empty list")
	}
	seenInto := map[string]bool{}
	for i, a := range agList {
		am, ok := a.(map[string]any)
		if !ok {
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d] must be a mapping", i)
		}
		for k := range am {
			if k != "op" && k != "column" && k != "into" {
				return StageConfig{}, fmt.Errorf("config: window: aggregates[%d] unknown field %s", i, k)
			}
		}
		opRaw, opOk := am["op"].(string)
		if !opOk {
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].op must be one of sum, count, avg, min, max, first, last, p50, p95, stddev, distinct", i)
		}
		switch opRaw {
		case "sum", "count", "avg", "min", "max", "first", "last", "p50", "p95", "stddev", "distinct":
		default:
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].op must be one of sum, count, avg, min, max, first, last, p50, p95, stddev, distinct", i)
		}
		colRaw, colPresent := am["column"]
		colStr := ""
		if colPresent {
			cs, ok := colRaw.(string)
			if !ok {
				return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].column must be a string", i)
			}
			colStr = cs
		}
		if opRaw == "count" {
			if colPresent {
				return StageConfig{}, fmt.Errorf("config: window: aggregates[%d] count does not accept column", i)
			}
		} else {
			if !colPresent || colStr == "" {
				return StageConfig{}, fmt.Errorf("config: window: aggregates[%d] op %s requires column", i, opRaw)
			}
		}
		intoRaw, intoOk := am["into"].(string)
		if !intoOk || intoRaw == "" {
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].into must be a non-empty string", i)
		}
		if seenInto[intoRaw] {
			return StageConfig{}, fmt.Errorf("config: window: aggregates has duplicate into %s", intoRaw)
		}
		seenInto[intoRaw] = true
		if intoRaw == wsi {
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].into %s collides with window_start_into", i, intoRaw)
		}
		if intoRaw == wei {
			return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].into %s collides with window_end_into", i, intoRaw)
		}
		for _, pb := range wc.PartitionBy {
			if intoRaw == pb {
				return StageConfig{}, fmt.Errorf("config: window: aggregates[%d].into %s collides with partition_by column %s", i, intoRaw, pb)
			}
		}
		wc.Aggregates = append(wc.Aggregates, WindowAgg{Op: opRaw, Column: colStr, Into: intoRaw})
	}
	// emit_time_format
	if etfRaw, ok := m["emit_time_format"]; ok {
		etfStr, ok := etfRaw.(string)
		if !ok || (etfStr != "unix_seconds" && etfStr != "unix_millis" && etfStr != "rfc3339") {
			return StageConfig{}, fmt.Errorf("config: window: emit_time_format must be unix_seconds, unix_millis, or rfc3339")
		}
		wc.EmitTimeFormat = etfStr
	}
	// allowed_lateness
	if alRaw, ok := m["allowed_lateness"]; ok {
		al, err := parseFiniteFloat(toNumStr(alRaw))
		if err != nil || al < 0 {
			return StageConfig{}, fmt.Errorf("config: window: allowed_lateness must be a non-negative finite number")
		}
		wc.AllowedLateness = al
	}
	// on_late
	if olRaw, ok := m["on_late"]; ok {
		ol, ok := olRaw.(string)
		if !ok || (ol != "drop" && ol != "include" && ol != "error") {
			return StageConfig{}, fmt.Errorf("config: window: on_late must be drop, include, or error")
		}
		wc.OnLate = ol
	}
	// on_missing_time
	if omRaw, ok := m["on_missing_time"]; ok {
		om, ok := omRaw.(string)
		if !ok || (om != "drop" && om != "error") {
			return StageConfig{}, fmt.Errorf("config: window: on_missing_time must be drop or error")
		}
		wc.OnMissingTime = om
	}
	// on_non_parseable_time
	if onRaw, ok := m["on_non_parseable_time"]; ok {
		on, ok := onRaw.(string)
		if !ok || (on != "drop" && on != "error") {
			return StageConfig{}, fmt.Errorf("config: window: on_non_parseable_time must be drop or error")
		}
		wc.OnNonParseableTime = on
	}
	// emit_empty_windows
	if eeRaw, ok := m["emit_empty_windows"]; ok {
		switch vv := eeRaw.(type) {
		case bool:
			wc.EmitEmptyWindows = vv
		case string:
			if vv != "true" && vv != "false" {
				return StageConfig{}, fmt.Errorf("config: window: emit_empty_windows must be true or false")
			}
			wc.EmitEmptyWindows = vv == "true"
		default:
			return StageConfig{}, fmt.Errorf("config: window: emit_empty_windows must be true or false")
		}
	}
	// emit_schema (default wide)
	wc.EmitSchema = "wide"
	if esRaw, ok := m["emit_schema"]; ok {
		esStr, ok := esRaw.(string)
		if !ok || (esStr != "wide" && esStr != "long") {
			return StageConfig{}, fmt.Errorf("config: window: emit_schema must be wide or long")
		}
		wc.EmitSchema = esStr
	}
	// metric_name_into / metric_value_into
	mnRaw, mnPresent := m["metric_name_into"]
	mvRaw, mvPresent := m["metric_value_into"]
	var mnStr, mvStr string
	if mnPresent {
		s, ok := mnRaw.(string)
		if !ok || s == "" {
			return StageConfig{}, fmt.Errorf("config: window: metric_name_into must be a non-empty string")
		}
		mnStr = s
	}
	if mvPresent {
		s, ok := mvRaw.(string)
		if !ok || s == "" {
			return StageConfig{}, fmt.Errorf("config: window: metric_value_into must be a non-empty string")
		}
		mvStr = s
	}
	if wc.EmitSchema == "wide" {
		if mnPresent || mvPresent {
			return StageConfig{}, fmt.Errorf("config: window: metric_name_into/metric_value_into are only valid when emit_schema is long")
		}
	} else {
		// long
		if !mnPresent || !mvPresent {
			return StageConfig{}, fmt.Errorf("config: window: emit_schema long requires metric_name_into and metric_value_into")
		}
		if mnStr == mvStr {
			return StageConfig{}, fmt.Errorf("config: window: metric_name_into collides with metric_value_into")
		}
		// collisions: against window_start_into, window_end_into, partition_by, aggregates[].into
		for _, name := range []struct{ val, kind string }{
			{mnStr, "metric_name_into"}, {mvStr, "metric_value_into"},
		} {
			if name.val == wsi {
				return StageConfig{}, fmt.Errorf("config: window: %s collides with window_start_into", name.kind)
			}
			if name.val == wei {
				return StageConfig{}, fmt.Errorf("config: window: %s collides with window_end_into", name.kind)
			}
			for _, pb := range wc.PartitionBy {
				if name.val == pb {
					return StageConfig{}, fmt.Errorf("config: window: %s collides with partition_by column %s", name.kind, pb)
				}
			}
			for _, a := range wc.Aggregates {
				if name.val == a.Into {
					return StageConfig{}, fmt.Errorf("config: window: %s collides with aggregates into %s", name.kind, a.Into)
				}
			}
		}
		wc.MetricNameInto = mnStr
		wc.MetricValueInto = mvStr
	}
	// emit_mode (default batched_at_end)
	wc.EmitMode = "batched_at_end"
	if emRaw, ok := m["emit_mode"]; ok {
		emStr, ok := emRaw.(string)
		if !ok || (emStr != "batched_at_end" && emStr != "closed_on_advance") {
			return StageConfig{}, fmt.Errorf("config: window: emit_mode must be batched_at_end or closed_on_advance")
		}
		if emStr == "closed_on_advance" && wc.UseSession {
			return StageConfig{}, fmt.Errorf("config: window: emit_mode closed_on_advance is not compatible with session windows")
		}
		wc.EmitMode = emStr
	}
	// out_order (default metric-first when long; forbidden when wide)
	if ooRaw, ok := m["out_order"]; ok {
		if wc.EmitSchema != "long" {
			return StageConfig{}, fmt.Errorf("config: window: out_order is only valid when emit_schema is long")
		}
		ooStr, ok := ooRaw.(string)
		if !ok || (ooStr != "metric-first" && ooStr != "aggregate-first") {
			return StageConfig{}, fmt.Errorf("config: window: out_order must be metric-first or aggregate-first")
		}
		wc.OutOrder = ooStr
	} else if wc.EmitSchema == "long" {
		wc.OutOrder = "metric-first"
	}
	return StageConfig{Type: "window", Window: wc}, nil
}

func toNumStr(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case float64:
		return strconv.FormatFloat(x, 'g', -1, 64)
	}
	return ""
}

func toStringList(v any) ([]string, error) {
	arr, ok := v.([]any)
	if !ok {
		return nil, fmt.Errorf("expected list")
	}
	var out []string
	for _, e := range arr {
		s, ok := e.(string)
		if !ok {
			return nil, fmt.Errorf("expected string in list")
		}
		out = append(out, s)
	}
	return out, nil
}

func toInt(v any) (int, error) {
	switch x := v.(type) {
	case int:
		return x, nil
	case int64:
		return int(x), nil
	case float64:
		if x != float64(int(x)) {
			return 0, fmt.Errorf("not integer")
		}
		return int(x), nil
	case string:
		var n int
		if _, err := fmt.Sscanf(x, "%d", &n); err != nil {
			return 0, err
		}
		return n, nil
	}
	return 0, fmt.Errorf("not integer")
}

func resolvePath(dir, p string) string {
	if filepath.IsAbs(p) {
		return p
	}
	return filepath.Join(dir, p)
}
GO

# ---------- yaml.go (unchanged from round 2) ----------
cat > "$APP/internal/config/yaml.go" <<'GO'
package config

import (
	"fmt"
	"strconv"
	"strings"
)

type line struct {
	indent int
	text   string
}

func parseYAML(src string) (any, error) {
	raw := strings.Split(src, "\n")
	var lines []line
	for _, r := range raw {
		stripped := stripComment(r)
		trimmed := strings.TrimRight(stripped, " \t\r")
		if strings.TrimSpace(trimmed) == "" {
			continue
		}
		indent := 0
		for indent < len(trimmed) && trimmed[indent] == ' ' {
			indent++
		}
		lines = append(lines, line{indent: indent, text: trimmed[indent:]})
	}
	if len(lines) == 0 {
		return map[string]any{}, nil
	}
	v, _, err := parseNode(lines, 0, 0)
	return v, err
}

func stripComment(s string) string {
	in := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '"' {
			in = !in
		}
		if c == '#' && !in {
			return s[:i]
		}
	}
	return s
}

func parseNode(lines []line, idx int, indent int) (any, int, error) {
	if idx >= len(lines) {
		return nil, idx, nil
	}
	if strings.HasPrefix(lines[idx].text, "- ") || lines[idx].text == "-" {
		return parseSeq(lines, idx, indent)
	}
	return parseMap(lines, idx, indent)
}

func parseMap(lines []line, idx int, indent int) (map[string]any, int, error) {
	out := map[string]any{}
	for idx < len(lines) {
		l := lines[idx]
		if l.indent < indent {
			return out, idx, nil
		}
		if l.indent > indent {
			return nil, idx, fmt.Errorf("unexpected indent at line %q", l.text)
		}
		if strings.HasPrefix(l.text, "- ") || l.text == "-" {
			return out, idx, nil
		}
		key, rest, err := splitKey(l.text)
		if err != nil {
			return nil, idx, err
		}
		idx++
		if rest == "" {
			if idx < len(lines) && lines[idx].indent > indent {
				child, newIdx, err := parseNode(lines, idx, lines[idx].indent)
				if err != nil {
					return nil, idx, err
				}
				out[key] = child
				idx = newIdx
			} else {
				out[key] = nil
			}
		} else {
			v, err := parseInlineValue(rest)
			if err != nil {
				return nil, idx, err
			}
			out[key] = v
		}
	}
	return out, idx, nil
}

func parseSeq(lines []line, idx int, indent int) ([]any, int, error) {
	var out []any
	for idx < len(lines) {
		l := lines[idx]
		if l.indent < indent {
			return out, idx, nil
		}
		if l.indent > indent {
			return nil, idx, fmt.Errorf("unexpected indent at %q", l.text)
		}
		if !strings.HasPrefix(l.text, "- ") && l.text != "-" {
			return out, idx, nil
		}
		rest := ""
		if l.text != "-" {
			rest = strings.TrimSpace(l.text[2:])
		}
		idx++
		if rest == "" {
			if idx < len(lines) && lines[idx].indent > indent {
				child, newIdx, err := parseNode(lines, idx, lines[idx].indent)
				if err != nil {
					return nil, idx, err
				}
				out = append(out, child)
				idx = newIdx
			} else {
				out = append(out, nil)
			}
		} else if strings.HasPrefix(rest, "{") || strings.HasPrefix(rest, "[") {
			v, err := parseInlineValue(rest)
			if err != nil {
				return nil, idx, err
			}
			out = append(out, v)
		} else if strings.Contains(rest, ":") && !strings.HasPrefix(rest, "\"") && !strings.HasPrefix(rest, "'") {
			key, val, err := splitKey(rest)
			if err != nil {
				return nil, idx, err
			}
			m := map[string]any{}
			if val != "" {
				v, err := parseInlineValue(val)
				if err != nil {
					return nil, idx, err
				}
				m[key] = v
			} else {
				if idx < len(lines) && lines[idx].indent > indent {
					child, newIdx, err := parseNode(lines, idx, lines[idx].indent)
					if err != nil {
						return nil, idx, err
					}
					m[key] = child
					idx = newIdx
				}
			}
			for idx < len(lines) && lines[idx].indent > indent && !strings.HasPrefix(lines[idx].text, "- ") {
				k2, r2, err := splitKey(lines[idx].text)
				if err != nil {
					return nil, idx, err
				}
				if r2 == "" {
					idx++
					if idx < len(lines) && lines[idx].indent > indent+2 {
						child, newIdx, err := parseNode(lines, idx, lines[idx].indent)
						if err != nil {
							return nil, idx, err
						}
						m[k2] = child
						idx = newIdx
					} else {
						m[k2] = nil
					}
				} else {
					v, err := parseInlineValue(r2)
					if err != nil {
						return nil, idx, err
					}
					m[k2] = v
					idx++
				}
			}
			out = append(out, m)
		} else {
			v, err := parseInlineValue(rest)
			if err != nil {
				return nil, idx, err
			}
			out = append(out, v)
		}
	}
	return out, idx, nil
}

func splitKey(s string) (string, string, error) {
	q := byte(0)
	for i := 0; i < len(s); i++ {
		c := s[i]
		if q == 0 && (c == '"' || c == '\'') {
			q = c
			continue
		}
		if q != 0 {
			if c == q {
				q = 0
			}
			continue
		}
		if c == ':' {
			key := strings.TrimSpace(s[:i])
			rest := strings.TrimSpace(s[i+1:])
			key = unquote(key)
			return key, rest, nil
		}
	}
	return "", "", fmt.Errorf("missing ':' in %q", s)
}

func parseInlineValue(s string) (any, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil, nil
	}
	if s == "[]" {
		return []any{}, nil
	}
	if s == "{}" {
		return map[string]any{}, nil
	}
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
		inner := strings.TrimSpace(s[1 : len(s)-1])
		if inner == "" {
			return []any{}, nil
		}
		parts := splitFlow(inner)
		var arr []any
		for _, p := range parts {
			v, err := parseInlineValue(strings.TrimSpace(p))
			if err != nil {
				return nil, err
			}
			arr = append(arr, v)
		}
		return arr, nil
	}
	if strings.HasPrefix(s, "{") && strings.HasSuffix(s, "}") {
		inner := strings.TrimSpace(s[1 : len(s)-1])
		if inner == "" {
			return map[string]any{}, nil
		}
		parts := splitFlow(inner)
		out := map[string]any{}
		for _, p := range parts {
			p = strings.TrimSpace(p)
			k, rest, err := splitKey(p)
			if err != nil {
				return nil, err
			}
			v, err := parseInlineValue(rest)
			if err != nil {
				return nil, err
			}
			out[k] = v
		}
		return out, nil
	}
	return parseScalar(s), nil
}

func splitFlow(s string) []string {
	var parts []string
	var cur strings.Builder
	depth := 0
	q := byte(0)
	for i := 0; i < len(s); i++ {
		c := s[i]
		if q == 0 && (c == '"' || c == '\'') {
			q = c
			cur.WriteByte(c)
			continue
		}
		if q != 0 {
			cur.WriteByte(c)
			if c == q {
				q = 0
			}
			continue
		}
		if c == '[' || c == '{' {
			depth++
		}
		if c == ']' || c == '}' {
			depth--
		}
		if c == ',' && depth == 0 {
			parts = append(parts, cur.String())
			cur.Reset()
			continue
		}
		cur.WriteByte(c)
	}
	if cur.Len() > 0 {
		parts = append(parts, cur.String())
	}
	return parts
}

func parseScalar(s string) any {
	if len(s) >= 2 && ((s[0] == '"' && s[len(s)-1] == '"') || (s[0] == '\'' && s[len(s)-1] == '\'')) {
		return unquote(s)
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

func unquote(s string) string {
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		inner := s[1 : len(s)-1]
		inner = strings.ReplaceAll(inner, "\\\"", "\"")
		inner = strings.ReplaceAll(inner, "\\\\", "\\")
		inner = strings.ReplaceAll(inner, "\\n", "\n")
		inner = strings.ReplaceAll(inner, "\\t", "\t")
		return inner
	}
	if len(s) >= 2 && s[0] == '\'' && s[len(s)-1] == '\'' {
		return s[1 : len(s)-1]
	}
	return s
}
GO

# ---------- source.go (unchanged from round 2) ----------
cat > "$APP/internal/source/source.go" <<'GO'
package source

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

type Record struct {
	Cols []string
	Data map[string]string
}

func Read(format, path, query string) ([]Record, error) {
	switch format {
	case "csv":
		return readCSV(path)
	case "ndjson":
		return readNDJSON(path)
	case "sqlite":
		return readSQLite(path, query)
	}
	return nil, fmt.Errorf("unsupported format: %s", format)
}

func readCSV(path string) ([]Record, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("input: %w", err)
	}
	defer f.Close()
	r := csv.NewReader(f)
	r.FieldsPerRecord = -1
	rows, err := r.ReadAll()
	if err != nil {
		return nil, fmt.Errorf("input: csv: %w", err)
	}
	if len(rows) == 0 {
		return nil, nil
	}
	hdr := rows[0]
	var out []Record
	for i, row := range rows[1:] {
		if len(row) != len(hdr) {
			return nil, fmt.Errorf("input: csv: row %d has %d fields, want %d", i+2, len(row), len(hdr))
		}
		m := map[string]string{}
		for j, c := range hdr {
			m[c] = row[j]
		}
		cols := append([]string(nil), hdr...)
		out = append(out, Record{Cols: cols, Data: m})
	}
	return out, nil
}

func readNDJSON(path string) ([]Record, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("input: %w", err)
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 65536), 10*1024*1024)
	var out []Record
	for sc.Scan() {
		ln := strings.TrimSpace(sc.Text())
		if ln == "" {
			continue
		}
		cols, data, err := decodeJSONObject(ln)
		if err != nil {
			return nil, fmt.Errorf("input: ndjson: %w", err)
		}
		out = append(out, Record{Cols: cols, Data: data})
	}
	if err := sc.Err(); err != nil {
		return nil, fmt.Errorf("input: ndjson: %w", err)
	}
	return out, nil
}

func decodeJSONObject(s string) ([]string, map[string]string, error) {
	dec := json.NewDecoder(strings.NewReader(s))
	dec.UseNumber()
	t, err := dec.Token()
	if err != nil {
		return nil, nil, err
	}
	if d, ok := t.(json.Delim); !ok || d != '{' {
		return nil, nil, fmt.Errorf("expected object")
	}
	var cols []string
	data := map[string]string{}
	for dec.More() {
		kt, err := dec.Token()
		if err != nil {
			return nil, nil, err
		}
		key, ok := kt.(string)
		if !ok {
			return nil, nil, fmt.Errorf("expected string key")
		}
		vt, err := dec.Token()
		if err != nil {
			return nil, nil, err
		}
		sv, ok := vt.(string)
		if !ok {
			return nil, nil, fmt.Errorf("value for key %q must be a string", key)
		}
		cols = append(cols, key)
		data[key] = sv
	}
	if _, err := dec.Token(); err != nil {
		return nil, nil, err
	}
	return cols, data, nil
}

func readSQLite(path, query string) ([]Record, error) {
	if _, err := os.Stat(path); err != nil {
		return nil, fmt.Errorf("input: sqlite: %w", err)
	}
	cmdCols := exec.Command("/usr/bin/sqlite3", "-cmd", ".headers on", "-cmd", ".mode tabs", path, query+";")
	var headOut, headErr strings.Builder
	cmdCols.Stdout = &headOut
	cmdCols.Stderr = &headErr
	if err := cmdCols.Run(); err != nil {
		msg := strings.TrimSpace(headErr.String())
		if msg == "" {
			msg = err.Error()
		}
		return nil, fmt.Errorf("input: sqlite: %s", msg)
	}
	text := headOut.String()
	if text == "" {
		return nil, nil
	}
	lines := splitLines(text)
	if len(lines) == 0 {
		return nil, nil
	}
	hdr := strings.Split(lines[0], "\t")
	cmdJSON := exec.Command("/usr/bin/sqlite3", "-cmd", ".mode json", path, query+";")
	var jsonOut, jsonErr strings.Builder
	cmdJSON.Stdout = &jsonOut
	cmdJSON.Stderr = &jsonErr
	if err := cmdJSON.Run(); err != nil {
		msg := strings.TrimSpace(jsonErr.String())
		if msg == "" {
			msg = err.Error()
		}
		return nil, fmt.Errorf("input: sqlite: %s", msg)
	}
	raw := strings.TrimSpace(jsonOut.String())
	if raw == "" {
		return nil, nil
	}
	var arr []map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &arr); err != nil {
		return nil, fmt.Errorf("input: sqlite: decode: %w", err)
	}
	var out []Record
	for i, row := range arr {
		cols := append([]string(nil), hdr...)
		data := map[string]string{}
		for _, c := range cols {
			rv, ok := row[c]
			if !ok {
				data[c] = ""
				continue
			}
			s, err := renderSQLiteValue(rv)
			if err != nil {
				return nil, fmt.Errorf("input: sqlite: row %d col %q: %v", i+1, c, err)
			}
			data[c] = s
		}
		out = append(out, Record{Cols: cols, Data: data})
	}
	return out, nil
}

func renderSQLiteValue(raw json.RawMessage) (string, error) {
	s := string(raw)
	if s == "null" {
		return "", nil
	}
	if len(s) > 0 && s[0] == '"' {
		var t string
		if err := json.Unmarshal(raw, &t); err != nil {
			return "", err
		}
		return t, nil
	}
	if len(s) > 0 && (s[0] == '-' || (s[0] >= '0' && s[0] <= '9')) {
		if !strings.ContainsAny(s, ".eE") {
			n, err := strconv.ParseInt(s, 10, 64)
			if err != nil {
				return "", err
			}
			return strconv.FormatInt(n, 10), nil
		}
		f, err := strconv.ParseFloat(s, 64)
		if err != nil {
			return "", err
		}
		if f == float64(int64(f)) && !strings.Contains(s, "e") && !strings.Contains(s, "E") {
			return strconv.FormatInt(int64(f), 10), nil
		}
		return strconv.FormatFloat(f, 'g', -1, 64), nil
	}
	return "", fmt.Errorf("unsupported value %s", s)
}

func splitLines(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '\n' {
			line := s[start:i]
			line = strings.TrimRight(line, "\r")
			out = append(out, line)
			start = i + 1
		}
	}
	if start < len(s) {
		line := strings.TrimRight(s[start:], "\r")
		out = append(out, line)
	}
	for len(out) > 0 && out[len(out)-1] == "" {
		out = out[:len(out)-1]
	}
	return out
}
GO

# ---------- stages.go ----------
cat > "$APP/internal/stages/stages.go" <<'GO'
package stages

import (
	"fmt"
	"math"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/source"
)

type Counters struct {
	DroppedNonNumeric int
	DroppedMissing    int
	DroppedLate       int
}

type Context struct {
	Strict      bool
	Counters    Counters
	missingSeen map[string]bool
}

func NewContext(strict bool) *Context {
	return &Context{Strict: strict, missingSeen: map[string]bool{}}
}

type indexedRecord struct {
	Rec   source.Record
	Input int
}

func Apply(ctx *Context, stages []config.StageConfig, recs []source.Record) ([]source.Record, error) {
	idx := make([]indexedRecord, len(recs))
	for i, r := range recs {
		idx[i] = indexedRecord{Rec: r, Input: i + 1}
	}
	var err error
	for _, s := range stages {
		switch s.Type {
		case "filter":
			idx, err = applyFilter(ctx, s.Filter, idx)
		case "project":
			idx, err = applyProject(s.Project, idx)
		case "sort":
			idx, err = applySort(s.Sort, idx)
		case "limit":
			idx, err = applyLimit(s.Limit, idx)
		case "group":
			idx, err = applyGroup(s.Group, idx)
		case "join":
			idx, err = applyJoin(s.Join, idx)
		case "dedup":
			idx, err = applyDedup(s.Dedup, idx)
		case "rank":
			idx, err = applyRank(s.Rank, idx)
		case "pivot":
			idx, err = applyPivot(s.Pivot, idx)
		case "unpivot":
			idx, err = applyUnpivot(s.Unpivot, idx)
		case "bucket":
			idx, err = applyBucket(ctx, s.Bucket, idx)
		case "window":
			idx, err = applyWindow(ctx, s.Window, idx)
		default:
			err = fmt.Errorf("stages: unknown type %s", s.Type)
		}
		if err != nil {
			return nil, err
		}
	}
	out := make([]source.Record, len(idx))
	for i, r := range idx {
		out[i] = r.Rec
	}
	return out, nil
}

func applyFilter(ctx *Context, fc *config.FilterConfig, in []indexedRecord) ([]indexedRecord, error) {
	var out []indexedRecord
	for _, ir := range in {
		v, ok := ir.Rec.Data[fc.Column]
		if !ok {
			ctx.Counters.DroppedMissing++
			if !ctx.missingSeen[fc.Column] {
				ctx.missingSeen[fc.Column] = true
				fmt.Fprintf(stderrWriter, "flowctl: filter: missing column %s\n", fc.Column)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: missing column %s", fc.Column)
				}
			} else if ctx.Strict {
				return nil, fmt.Errorf("strict: missing column %s", fc.Column)
			}
			continue
		}
		keep, nonNumeric, err := evalFilter(fc, v)
		if err != nil {
			return nil, err
		}
		if nonNumeric {
			ctx.Counters.DroppedNonNumeric++
			fmt.Fprintf(stderrWriter, "flowctl: filter: drop non-numeric row %d\n", ir.Input)
			if ctx.Strict {
				return nil, fmt.Errorf("strict: non-numeric row %d", ir.Input)
			}
			continue
		}
		if keep {
			out = append(out, ir)
		}
	}
	return out, nil
}

func evalFilter(fc *config.FilterConfig, v string) (bool, bool, error) {
	switch fc.Op {
	case "==":
		return v == fc.Value, false, nil
	case "!=":
		return v != fc.Value, false, nil
	case "<", "<=", ">", ">=":
		a, errA := parseFiniteFloat(v)
		b, errB := parseFiniteFloat(fc.Value)
		if errA != nil || errB != nil {
			return false, true, nil
		}
		switch fc.Op {
		case "<":
			return a < b, false, nil
		case "<=":
			return a <= b, false, nil
		case ">":
			return a > b, false, nil
		case ">=":
			return a >= b, false, nil
		}
	}
	return false, false, fmt.Errorf("unknown op: %s", fc.Op)
}

func parseFiniteFloat(s string) (float64, error) {
	if s == "" {
		return 0, fmt.Errorf("empty")
	}
	ls := strings.ToLower(s)
	if ls == "nan" || ls == "inf" || ls == "+inf" || ls == "-inf" || ls == "infinity" || ls == "+infinity" || ls == "-infinity" {
		return 0, fmt.Errorf("non-finite")
	}
	f, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return 0, err
	}
	if math.IsNaN(f) || math.IsInf(f, 0) {
		return 0, fmt.Errorf("non-finite")
	}
	return f, nil
}

func applyProject(pc *config.ProjectConfig, in []indexedRecord) ([]indexedRecord, error) {
	out := make([]indexedRecord, len(in))
	for i, ir := range in {
		newCols := make([]string, 0, len(pc.Columns))
		newData := make(map[string]string, len(pc.Columns))
		for _, col := range pc.Columns {
			v := ir.Rec.Data[col.Name]
			newCols = append(newCols, col.As)
			newData[col.As] = v
		}
		out[i] = indexedRecord{Rec: source.Record{Cols: newCols, Data: newData}, Input: ir.Input}
	}
	return out, nil
}

func applySort(sc *config.SortConfig, in []indexedRecord) ([]indexedRecord, error) {
	type sortable struct {
		ir  indexedRecord
		idx int
	}
	items := make([]sortable, len(in))
	for i, ir := range in {
		items[i] = sortable{ir: ir, idx: i}
	}
	for _, k := range sc.Keys {
		if k.As == "number" {
			for _, it := range items {
				v, ok := it.ir.Rec.Data[k.Column]
				if !ok || v == "" {
					continue
				}
				if _, err := parseFiniteFloat(v); err != nil {
					return nil, fmt.Errorf("sort: non-numeric value for column %s: %q", k.Column, v)
				}
			}
		}
	}
	sort.SliceStable(items, func(i, j int) bool {
		for _, k := range sc.Keys {
			vi, iOk := items[i].ir.Rec.Data[k.Column]
			vj, jOk := items[j].ir.Rec.Data[k.Column]
			var cmp int
			if k.As == "number" {
				iMissing := !iOk || vi == ""
				jMissing := !jOk || vj == ""
				switch {
				case iMissing && jMissing:
					cmp = 0
				case iMissing && !jMissing:
					cmp = -1
				case !iMissing && jMissing:
					cmp = 1
				default:
					fi, _ := parseFiniteFloat(vi)
					fj, _ := parseFiniteFloat(vj)
					if fi < fj {
						cmp = -1
					} else if fi > fj {
						cmp = 1
					}
				}
			} else {
				// Round-8 correction: string-mode empty/missing sorts LAST
				// under asc (NULLS LAST), FIRST under desc. Both missing
				// and present-but-empty count as the sentinel.
				iEmpty := !iOk || vi == ""
				jEmpty := !jOk || vj == ""
				switch {
				case iEmpty && jEmpty:
					cmp = 0
				case iEmpty && !jEmpty:
					// empty sorts after non-empty under asc => i > j => cmp=1
					cmp = 1
				case !iEmpty && jEmpty:
					cmp = -1
				default:
					if vi < vj {
						cmp = -1
					} else if vi > vj {
						cmp = 1
					}
				}
			}
			if cmp == 0 {
				continue
			}
			if k.Order == "desc" {
				cmp = -cmp
			}
			return cmp < 0
		}
		return items[i].idx < items[j].idx
	})
	out := make([]indexedRecord, len(items))
	for i, it := range items {
		out[i] = it.ir
	}
	return out, nil
}

func applyLimit(lc *config.LimitConfig, in []indexedRecord) ([]indexedRecord, error) {
	n := lc.Count
	if n > len(in) {
		n = len(in)
	}
	return in[:n], nil
}

// applyGroup (round-6 relaxed): missing by-columns form an empty-string key
// bucket; missing aggregate columns contribute nothing (count still counts).
// If every contributor lacks an aggregate column, render as "".
func applyGroup(gc *config.GroupConfig, in []indexedRecord) ([]indexedRecord, error) {
	type groupState struct {
		keyVals []string
		count   int64
		sums    map[string]float64
		mins    map[string]float64
		maxs    map[string]float64
		hasAny  map[string]bool
		numCnt  map[string]int64
		order   int
	}
	groups := map[string]*groupState{}
	var order []string
	for _, ir := range in {
		keyParts := make([]string, len(gc.By))
		for i, c := range gc.By {
			v, ok := ir.Rec.Data[c]
			if !ok {
				keyParts[i] = ""
			} else {
				keyParts[i] = v
			}
		}
		key := strings.Join(keyParts, "\x00")
		g, exists := groups[key]
		if !exists {
			g = &groupState{
				keyVals: keyParts,
				sums:    map[string]float64{},
				mins:    map[string]float64{},
				maxs:    map[string]float64{},
				hasAny:  map[string]bool{},
				numCnt:  map[string]int64{},
				order:   len(order),
			}
			groups[key] = g
			order = append(order, key)
		}
		g.count++
		for _, a := range gc.Aggregates {
			if a.Op == "count" {
				continue
			}
			raw, present := ir.Rec.Data[a.Column]
			if !present {
				continue
			}
			f, err := parseFiniteFloat(raw)
			if err != nil {
				return nil, fmt.Errorf("group: non-numeric value in column %s at row %d", a.Column, ir.Input)
			}
			switch a.Op {
			case "sum", "avg":
				g.sums[a.As] += f
				g.numCnt[a.As]++
			case "min":
				if !g.hasAny[a.As] || f < g.mins[a.As] {
					g.mins[a.As] = f
				}
			case "max":
				if !g.hasAny[a.As] || f > g.maxs[a.As] {
					g.maxs[a.As] = f
				}
			}
			g.hasAny[a.As] = true
		}
	}
	out := make([]indexedRecord, 0, len(order))
	for i, k := range order {
		g := groups[k]
		cols := make([]string, 0, len(gc.By)+len(gc.Aggregates))
		data := make(map[string]string, len(gc.By)+len(gc.Aggregates))
		for j, c := range gc.By {
			cols = append(cols, c)
			data[c] = g.keyVals[j]
		}
		for _, a := range gc.Aggregates {
			cols = append(cols, a.As)
			switch a.Op {
			case "count":
				data[a.As] = strconv.FormatInt(g.count, 10)
			case "sum":
				if !g.hasAny[a.As] {
					data[a.As] = ""
				} else {
					data[a.As] = renderNumber(g.sums[a.As])
				}
			case "avg":
				if !g.hasAny[a.As] || g.numCnt[a.As] == 0 {
					data[a.As] = ""
				} else {
					data[a.As] = renderNumber(g.sums[a.As] / float64(g.numCnt[a.As]))
				}
			case "min":
				if !g.hasAny[a.As] {
					data[a.As] = ""
				} else {
					data[a.As] = renderNumber(g.mins[a.As])
				}
			case "max":
				if !g.hasAny[a.As] {
					data[a.As] = ""
				} else {
					data[a.As] = renderNumber(g.maxs[a.As])
				}
			}
		}
		out = append(out, indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: -1 - i})
	}
	return out, nil
}

func renderNumber(f float64) string {
	if f == float64(int64(f)) {
		return strconv.FormatInt(int64(f), 10)
	}
	return strconv.FormatFloat(f, 'g', -1, 64)
}

// renderStddev renders a sample standard-deviation value using fixed-width
// 6-significant-digit rendering via Go's strconv.FormatFloat(x, 'g', 6, 64).
// When the rendered value collapses to an integer (no '.', no 'e'), it is
// returned as an integer string (via renderNumber). Otherwise the 6-sig-digit
// string is emitted as-is. NaN/Inf do not occur (rejected upstream).
func renderStddev(f float64) string {
	s := strconv.FormatFloat(f, 'g', 6, 64)
	// If we got exponent form, preserve as-is.
	if strings.ContainsAny(s, "eE") {
		return s
	}
	// If no '.', it's already an integer representation.
	if !strings.Contains(s, ".") {
		return s
	}
	// Otherwise keep the 6-sig-digit decimal representation.
	return s
}

func applyJoin(jc *config.JoinConfig, in []indexedRecord) ([]indexedRecord, error) {
	rightRecs, err := source.Read(jc.RightFmt, jc.RightPath, jc.RightQry)
	if err != nil {
		return nil, err
	}
	rightRender := func(r source.Record) ([]string, map[string]string, error) {
		if !jc.HasSelect {
			cols := append([]string(nil), r.Cols...)
			data := make(map[string]string, len(r.Cols))
			for _, c := range r.Cols {
				data[c] = r.Data[c]
			}
			return cols, data, nil
		}
		cols := append([]string(nil), jc.Select...)
		data := map[string]string{}
		for _, c := range cols {
			if v, ok := r.Data[c]; ok {
				data[c] = v
			} else {
				data[c] = ""
			}
		}
		return cols, data, nil
	}
	onSet := map[string]bool{}
	for _, k := range jc.On {
		onSet[k] = true
	}
	type rightIdx struct {
		cols []string
		data map[string]string
	}
	var rightList []rightIdx
	keyMap := map[string][]int{}
	for ri, r := range rightRecs {
		for _, k := range jc.On {
			if _, ok := r.Data[k]; !ok {
				return nil, fmt.Errorf("join: right record %d missing on column %s", ri+1, k)
			}
		}
		cols, data, err := rightRender(r)
		if err != nil {
			return nil, err
		}
		keyParts := make([]string, len(jc.On))
		hasEmpty := false
		for i, k := range jc.On {
			v := r.Data[k]
			keyParts[i] = v
			if v == "" {
				hasEmpty = true
			}
		}
		rightList = append(rightList, rightIdx{cols: cols, data: data})
		if hasEmpty {
			continue
		}
		key := strings.Join(keyParts, "\x00")
		keyMap[key] = append(keyMap[key], len(rightList)-1)
	}
	var rightSchema []string
	if jc.HasSelect {
		rightSchema = append([]string(nil), jc.Select...)
	} else if len(rightList) > 0 {
		rightSchema = append([]string(nil), rightList[0].cols...)
	}
	var nonOnCols []string
	for _, c := range rightSchema {
		if !onSet[c] {
			nonOnCols = append(nonOnCols, c)
		}
	}
	if len(in) > 0 {
		leftCols := map[string]bool{}
		for _, c := range in[0].Rec.Cols {
			leftCols[c] = true
		}
		for _, c := range nonOnCols {
			outName := jc.Prefix + c
			if leftCols[outName] {
				return nil, fmt.Errorf("config: join: column name collision: %s", outName)
			}
		}
	}
	var out []indexedRecord
	for _, ir := range in {
		keyParts := make([]string, len(jc.On))
		leftHasEmpty := false
		for i, k := range jc.On {
			v, ok := ir.Rec.Data[k]
			if !ok {
				return nil, fmt.Errorf("join: left record %d missing on column %s", ir.Input, k)
			}
			keyParts[i] = v
			if v == "" {
				leftHasEmpty = true
			}
		}
		var matches []int
		if !leftHasEmpty {
			key := strings.Join(keyParts, "\x00")
			matches = keyMap[key]
		}
		if len(matches) == 0 {
			if jc.Kind == "inner" {
				continue
			}
			newCols := append([]string(nil), ir.Rec.Cols...)
			newData := make(map[string]string, len(ir.Rec.Data))
			for k, v := range ir.Rec.Data {
				newData[k] = v
			}
			for _, c := range nonOnCols {
				outName := jc.Prefix + c
				newCols = append(newCols, outName)
				newData[outName] = ""
			}
			out = append(out, indexedRecord{Rec: source.Record{Cols: newCols, Data: newData}, Input: ir.Input})
			continue
		}
		for _, mi := range matches {
			r := rightList[mi]
			newCols := append([]string(nil), ir.Rec.Cols...)
			newData := make(map[string]string, len(ir.Rec.Data)+len(nonOnCols))
			for k, v := range ir.Rec.Data {
				newData[k] = v
			}
			for _, c := range nonOnCols {
				outName := jc.Prefix + c
				v, ok := r.data[c]
				if !ok {
					v = ""
				}
				newCols = append(newCols, outName)
				newData[outName] = v
			}
			out = append(out, indexedRecord{Rec: source.Record{Cols: newCols, Data: newData}, Input: ir.Input})
		}
	}
	return out, nil
}

func applyDedup(dc *config.DedupConfig, in []indexedRecord) ([]indexedRecord, error) {
	participates := make([]bool, len(in))
	if dc.When == nil {
		for i := range in {
			participates[i] = true
		}
	} else {
		fc := dc.When
		for i, ir := range in {
			v, ok := ir.Rec.Data[fc.Column]
			if !ok {
				participates[i] = false
				continue
			}
			keep, nonNumeric, err := evalFilter(fc, v)
			if err != nil {
				return nil, err
			}
			if nonNumeric {
				participates[i] = false
				continue
			}
			participates[i] = keep
		}
	}

	for i, ir := range in {
		if !participates[i] {
			continue
		}
		for _, k := range dc.By {
			if _, ok := ir.Rec.Data[k]; !ok {
				return nil, fmt.Errorf("dedup: missing by column %s at row %d", k, ir.Input)
			}
		}
	}

	if dc.Keep == "min" || dc.Keep == "max" {
		for i, ir := range in {
			if !participates[i] {
				continue
			}
			v, present := ir.Rec.Data[dc.On]
			if !present || v == "" {
				continue
			}
			if _, err := strconv.ParseFloat(v, 64); err != nil {
				return nil, fmt.Errorf("dedup: non-numeric on column %s value %q at row %d", dc.On, v, ir.Input)
			}
			f, _ := strconv.ParseFloat(v, 64)
			if math.IsInf(f, 0) || math.IsNaN(f) {
				return nil, fmt.Errorf("dedup: non-finite on column %s value %q at row %d", dc.On, v, ir.Input)
			}
		}
	}

	keyOf := func(ir indexedRecord) string {
		parts := make([]string, len(dc.By))
		for j, k := range dc.By {
			parts[j] = ir.Rec.Data[k]
		}
		return strings.Join(parts, "\x00")
	}

	survivorSet := map[int]bool{}
	switch dc.Keep {
	case "first", "last":
		keptIdx := map[string]int{}
		for i, ir := range in {
			if !participates[i] {
				continue
			}
			key := keyOf(ir)
			if _, ok := keptIdx[key]; ok {
				if dc.Keep == "last" {
					keptIdx[key] = i
				}
			} else {
				keptIdx[key] = i
			}
		}
		for _, idx := range keptIdx {
			survivorSet[idx] = true
		}
	case "min", "max":
		groupMembers := map[string][]int{}
		groupOrder := []string{}
		for i, ir := range in {
			if !participates[i] {
				continue
			}
			key := keyOf(ir)
			if _, ok := groupMembers[key]; !ok {
				groupOrder = append(groupOrder, key)
			}
			groupMembers[key] = append(groupMembers[key], i)
		}
		for _, key := range groupOrder {
			members := groupMembers[key]
			finiteIdxs := []int{}
			for _, mi := range members {
				v, present := in[mi].Rec.Data[dc.On]
				if !present || v == "" {
					continue
				}
				finiteIdxs = append(finiteIdxs, mi)
			}
			var winner int
			if len(finiteIdxs) == 0 {
				if dc.Fallback == "last" {
					winner = members[len(members)-1]
				} else {
					winner = members[0]
				}
			} else {
				var bestVal float64
				bestIdx := -1
				for _, fi := range finiteIdxs {
					v, _ := strconv.ParseFloat(in[fi].Rec.Data[dc.On], 64)
					if bestIdx == -1 {
						bestVal = v
						bestIdx = fi
						continue
					}
					if dc.Keep == "min" {
						if v < bestVal {
							bestVal = v
							bestIdx = fi
						} else if v == bestVal && dc.Fallback == "last" {
							bestIdx = fi
						}
					} else {
						if v > bestVal {
							bestVal = v
							bestIdx = fi
						} else if v == bestVal && dc.Fallback == "last" {
							bestIdx = fi
						}
					}
				}
				winner = bestIdx
			}
			survivorSet[winner] = true
		}
	case "unique":
		groupMembers := map[string][]int{}
		for i, ir := range in {
			if !participates[i] {
				continue
			}
			key := keyOf(ir)
			groupMembers[key] = append(groupMembers[key], i)
		}
		for _, members := range groupMembers {
			if len(members) == 1 {
				survivorSet[members[0]] = true
			}
		}
	}
	out := make([]indexedRecord, 0, len(in))
	for i, ir := range in {
		if !participates[i] {
			out = append(out, ir)
		} else if survivorSet[i] {
			out = append(out, ir)
		}
	}
	return out, nil
}

func applyRank(rc *config.RankConfig, in []indexedRecord) ([]indexedRecord, error) {
	participates := make([]bool, len(in))
	if !rc.SkipNulls {
		for i := range in {
			participates[i] = true
		}
	} else {
		for i, ir := range in {
			allSentinel := true
			for _, k := range rc.OrderBy {
				v, present := ir.Rec.Data[k.Column]
				if k.As == "number" {
					if !present || v == "" {
						continue
					}
					allSentinel = false
					break
				} else {
					if present && v != "" {
						allSentinel = false
						break
					}
				}
			}
			participates[i] = !allSentinel
		}
	}

	for i, ir := range in {
		if !participates[i] {
			continue
		}
		for _, col := range rc.PartitionBy {
			if _, ok := ir.Rec.Data[col]; !ok {
				return nil, fmt.Errorf("rank: missing partition_by column %s at row %d", col, ir.Input)
			}
		}
	}

	for i, ir := range in {
		if !participates[i] {
			continue
		}
		if _, exists := ir.Rec.Data[rc.Into]; exists {
			return nil, fmt.Errorf("rank: into column %s already present at row %d", rc.Into, ir.Input)
		}
		if rc.EmitPeers != "" {
			if _, exists := ir.Rec.Data[rc.EmitPeers]; exists {
				return nil, fmt.Errorf("rank: emit_peers column %s already present at row %d", rc.EmitPeers, ir.Input)
			}
		}
	}

	for _, k := range rc.OrderBy {
		if k.As != "number" {
			continue
		}
		for i, ir := range in {
			if !participates[i] {
				continue
			}
			v, present := ir.Rec.Data[k.Column]
			if !present || v == "" {
				continue
			}
			if _, err := parseFiniteFloat(v); err != nil {
				return nil, fmt.Errorf("rank: non-numeric value for column %s: %q", k.Column, v)
			}
		}
	}

	partKey := func(ir indexedRecord) string {
		parts := make([]string, len(rc.PartitionBy))
		for j, c := range rc.PartitionBy {
			parts[j] = ir.Rec.Data[c]
		}
		return strings.Join(parts, "\x00")
	}

	partitions := map[string][]int{}
	var partOrder []string
	for i, ir := range in {
		if !participates[i] {
			continue
		}
		key := partKey(ir)
		if _, ok := partitions[key]; !ok {
			partOrder = append(partOrder, key)
		}
		partitions[key] = append(partitions[key], i)
	}

	ranks := make(map[int]string, len(in))
	peers := make(map[int]int, len(in))

	isSentinel := func(k config.RankSortKey, v string, present bool) bool {
		if k.As == "number" {
			return !present || v == ""
		}
		return v == ""
	}
	orderByLess := func(a, b indexedRecord) int {
		for _, k := range rc.OrderBy {
			vi, iOk := a.Rec.Data[k.Column]
			vj, jOk := b.Rec.Data[k.Column]
			iSent := isSentinel(k, vi, iOk)
			jSent := isSentinel(k, vj, jOk)
			if iSent != jSent {
				if k.NullPosition == "first" {
					if iSent {
						return -1
					}
					return 1
				}
				if iSent {
					return 1
				}
				return -1
			}
			if iSent && jSent {
				continue
			}
			var cmp int
			if k.As == "number" {
				fi, _ := parseFiniteFloat(vi)
				fj, _ := parseFiniteFloat(vj)
				if fi < fj {
					cmp = -1
				} else if fi > fj {
					cmp = 1
				}
			} else {
				if vi < vj {
					cmp = -1
				} else if vi > vj {
					cmp = 1
				}
			}
			if cmp == 0 {
				continue
			}
			if k.Order == "desc" {
				cmp = -cmp
			}
			return cmp
		}
		return 0
	}

	tupleEq := func(a, b indexedRecord) bool {
		for _, k := range rc.OrderBy {
			vi, iOk := a.Rec.Data[k.Column]
			vj, jOk := b.Rec.Data[k.Column]
			if k.As == "number" {
				iMissing := !iOk || vi == ""
				jMissing := !jOk || vj == ""
				if iMissing != jMissing {
					return false
				}
				if iMissing && jMissing {
					continue
				}
				fi, _ := parseFiniteFloat(vi)
				fj, _ := parseFiniteFloat(vj)
				if fi != fj {
					return false
				}
			} else {
				if vi != vj {
					return false
				}
			}
		}
		return true
	}

	for _, pk := range partOrder {
		members := partitions[pk]
		sortedIdx := make([]int, len(members))
		copy(sortedIdx, members)
		sort.SliceStable(sortedIdx, func(a, b int) bool {
			ci := orderByLess(in[sortedIdx[a]], in[sortedIdx[b]])
			if ci != 0 {
				return ci < 0
			}
			return sortedIdx[a] < sortedIdx[b]
		})
		runs := [][]int{}
		if rc.ResetOn == "" || rc.Method == "percent" {
			runs = append(runs, sortedIdx)
		} else {
			runStart := 0
			for i := 1; i < len(sortedIdx); i++ {
				prev := in[sortedIdx[i-1]].Rec.Data[rc.ResetOn]
				cur := in[sortedIdx[i]].Rec.Data[rc.ResetOn]
				if prev != cur {
					runs = append(runs, sortedIdx[runStart:i])
					runStart = i
				}
			}
			if runStart < len(sortedIdx) {
				runs = append(runs, sortedIdx[runStart:])
			}
		}
		intRanks := make([]int, len(sortedIdx))
		posBase := 0
		computeRun := func(runIdx []int, base int) {
			switch rc.Method {
			case "dense":
				currentRank := rc.Start
				for pos := range runIdx {
					if pos == 0 {
						intRanks[base+pos] = currentRank
						continue
					}
					if !tupleEq(in[runIdx[pos-1]], in[runIdx[pos]]) {
						currentRank++
					}
					intRanks[base+pos] = currentRank
				}
			case "rank":
				for pos := range runIdx {
					if pos == 0 {
						intRanks[base+pos] = rc.Start
						continue
					}
					if tupleEq(in[runIdx[pos-1]], in[runIdx[pos]]) {
						intRanks[base+pos] = intRanks[base+pos-1]
					} else {
						intRanks[base+pos] = rc.Start + pos
					}
				}
			case "row":
				for pos := range runIdx {
					intRanks[base+pos] = rc.Start + pos
				}
			}
		}
		if rc.Method != "percent" {
			for _, run := range runs {
				computeRun(run, posBase)
				posBase += len(run)
			}
		}
		switch rc.Method {
		case "dense", "rank", "row":
		case "percent":
			classic := make([]int, len(sortedIdx))
			for pos := range sortedIdx {
				if pos == 0 {
					classic[pos] = 1
					continue
				}
				if tupleEq(in[sortedIdx[pos-1]], in[sortedIdx[pos]]) {
					classic[pos] = classic[pos-1]
				} else {
					classic[pos] = 1 + pos
				}
			}
			nPart := len(sortedIdx)
			for pos, mi := range sortedIdx {
				var p float64
				if nPart == 0 {
					p = 0
				} else {
					// Round 9: denominator is n_part (not n_part-1); no clamp.
					p = float64(classic[pos]-1) / float64(nPart)
				}
				ranks[mi] = formatPercent6(p)
			}
		}
		if rc.Method != "percent" {
			if rc.HasBounds {
				for pos := range sortedIdx {
					r := intRanks[pos]
					if r < rc.BoundsMin || r > rc.BoundsMax {
						return nil, fmt.Errorf("rank: rank %d out of bounds [%d, %d]", r, rc.BoundsMin, rc.BoundsMax)
					}
				}
			}
			for pos, mi := range sortedIdx {
				ranks[mi] = strconv.Itoa(intRanks[pos])
			}
		}
		if rc.EmitPeers != "" {
			if rc.Method == "row" {
				for _, mi := range sortedIdx {
					peers[mi] = 1
				}
			} else {
				start := 0
				for start < len(sortedIdx) {
					end := start + 1
					for end < len(sortedIdx) && tupleEq(in[sortedIdx[start]], in[sortedIdx[end]]) {
						end++
					}
					count := end - start
					for j := start; j < end; j++ {
						peers[sortedIdx[j]] = count
					}
					start = end
				}
			}
		}
	}

	out := make([]indexedRecord, 0, len(in))
	for i, ir := range in {
		if !participates[i] {
			out = append(out, ir)
			continue
		}
		newCols := append([]string(nil), ir.Rec.Cols...)
		newCols = append(newCols, rc.Into)
		if rc.EmitPeers != "" {
			newCols = append(newCols, rc.EmitPeers)
		}
		newData := make(map[string]string, len(ir.Rec.Data)+2)
		for k, v := range ir.Rec.Data {
			newData[k] = v
		}
		newData[rc.Into] = ranks[i]
		if rc.EmitPeers != "" {
			newData[rc.EmitPeers] = strconv.Itoa(peers[i])
		}
		out = append(out, indexedRecord{Input: ir.Input, Rec: source.Record{Cols: newCols, Data: newData}})
	}
	return out, nil
}

func formatPercent6(p float64) string {
	if p <= 0 {
		return "0.000000"
	}
	if p >= 1 {
		return "1.000000"
	}
	scaled := p * 1000000
	floor := math.Floor(scaled)
	diff := scaled - floor
	var n int64
	switch {
	case diff < 0.5:
		n = int64(floor)
	case diff > 0.5:
		n = int64(floor) + 1
	default:
		if int64(floor)%2 == 0 {
			n = int64(floor)
		} else {
			n = int64(floor) + 1
		}
	}
	if n >= 1000000 {
		return "1.000000"
	}
	if n <= 0 {
		return "0.000000"
	}
	whole := n / 1000000
	frac := n % 1000000
	return fmt.Sprintf("%d.%06d", whole, frac)
}

// applyPivot implements the round-6 pivot stage.
func applyPivot(pc *config.PivotConfig, in []indexedRecord) ([]indexedRecord, error) {
	type cellState struct {
		sum      float64
		minV     float64
		maxV     float64
		numCount int64
		cnt      int64
		firstSet bool
		firstVal string
		lastVal  string
		lastSet  bool
	}
	cells := map[string]map[string]*cellState{}
	idxOrder := []string{}
	idxVals := map[string][]string{}
	colOrder := []string{}
	colSeen := map[string]bool{}

	for _, ir := range in {
		parts := make([]string, len(pc.Index))
		for i, c := range pc.Index {
			v, ok := ir.Rec.Data[c]
			if !ok {
				parts[i] = ""
			} else {
				parts[i] = v
			}
		}
		idxKey := strings.Join(parts, "\x00")
		if _, seen := cells[idxKey]; !seen {
			cells[idxKey] = map[string]*cellState{}
			idxOrder = append(idxOrder, idxKey)
			idxVals[idxKey] = append([]string(nil), parts...)
		}
		cv, cvOk := ir.Rec.Data[pc.Columns]
		colKey := ""
		if cvOk {
			colKey = cv
		}
		if !colSeen[colKey] {
			colSeen[colKey] = true
			colOrder = append(colOrder, colKey)
		}
		rawVal, rawOk := ir.Rec.Data[pc.Values]
		cs, exists := cells[idxKey][colKey]
		if !exists {
			cs = &cellState{}
			cells[idxKey][colKey] = cs
		}
		cs.cnt++
		switch pc.As {
		case "number":
			if !rawOk || rawVal == "" {
				break
			}
			f, err := parseFiniteFloat(rawVal)
			if err != nil {
				return nil, fmt.Errorf("pivot: non-numeric value in column %s at row %d", pc.Values, ir.Input)
			}
			switch pc.Agg {
			case "sum", "avg":
				cs.sum += f
			case "min":
				if cs.numCount == 0 || f < cs.minV {
					cs.minV = f
				}
			case "max":
				if cs.numCount == 0 || f > cs.maxV {
					cs.maxV = f
				}
			}
			cs.numCount++
		case "string":
			val := ""
			if rawOk {
				val = rawVal
			}
			switch pc.Agg {
			case "first":
				if !cs.firstSet {
					cs.firstVal = val
					cs.firstSet = true
				} else {
					if pc.OnConflict == "error" {
						return nil, fmt.Errorf("pivot: duplicate contributor for cell %s/%s", pipeJoin(parts), colKey)
					}
					// keep_first: keep already-set value.
				}
			case "last":
				if !cs.lastSet {
					cs.lastVal = val
					cs.lastSet = true
				} else {
					if pc.OnConflict == "error" {
						return nil, fmt.Errorf("pivot: duplicate contributor for cell %s/%s", pipeJoin(parts), colKey)
					}
					cs.lastVal = val
				}
			case "count":
				// count uses cs.cnt only
			}
		}
	}

	orderedCols := append([]string(nil), colOrder...)
	switch pc.SortColumns {
	case "asc":
		sort.Strings(orderedCols)
	case "desc":
		sort.Sort(sort.Reverse(sort.StringSlice(orderedCols)))
	case "ingest":
		// keep first-seen order
	}

	out := make([]indexedRecord, 0, len(idxOrder))
	emitPos := 0
	for _, idxKey := range idxOrder {
		rowCells := cells[idxKey]
		cellStrings := make(map[string]string, len(orderedCols))
		totalContribs := int64(0)
		for _, col := range orderedCols {
			cs := rowCells[col]
			var text string
			hadContrib := false
			if cs != nil {
				switch pc.Agg {
				case "sum":
					if cs.numCount > 0 {
						text = renderNumber(cs.sum)
						hadContrib = true
					} else {
						text = pc.Fill
					}
				case "min":
					if cs.numCount > 0 {
						text = renderNumber(cs.minV)
						hadContrib = true
					} else {
						text = pc.Fill
					}
				case "max":
					if cs.numCount > 0 {
						text = renderNumber(cs.maxV)
						hadContrib = true
					} else {
						text = pc.Fill
					}
				case "avg":
					if cs.numCount > 0 {
						text = renderNumber(cs.sum / float64(cs.numCount))
						hadContrib = true
					} else {
						text = pc.Fill
					}
				case "count":
					text = strconv.FormatInt(cs.cnt, 10)
					if cs.cnt > 0 {
						hadContrib = true
					}
				case "first":
					if cs.firstSet {
						text = cs.firstVal
						hadContrib = true
					} else {
						text = pc.Fill
					}
				case "last":
					if cs.lastSet {
						text = cs.lastVal
						hadContrib = true
					} else {
						text = pc.Fill
					}
				}
			} else {
				text = pc.Fill
			}
			if hadContrib {
				totalContribs++
			}
			cellStrings[col] = text
		}
		if pc.DropEmpty {
			if pc.Agg == "count" {
				// never drop for count
			} else {
				if totalContribs == 0 {
					continue
				}
			}
		}
		if pc.StrictSchema {
			for _, col := range orderedCols {
				cs := rowCells[col]
				missing := false
				if cs == nil {
					if pc.Agg != "count" {
						missing = true
					}
				} else {
					switch pc.Agg {
					case "sum", "min", "max", "avg":
						if cs.numCount == 0 {
							missing = true
						}
					case "first":
						if !cs.firstSet {
							missing = true
						}
					case "last":
						if !cs.lastSet {
							missing = true
						}
					}
				}
				if missing {
					return nil, fmt.Errorf("pivot: row %s missing pivot value %s", pipeJoin(idxVals[idxKey]), col)
				}
			}
		}
		cols := make([]string, 0, len(pc.Index)+len(orderedCols))
		data := make(map[string]string, len(pc.Index)+len(orderedCols))
		for i, cn := range pc.Index {
			cols = append(cols, cn)
			data[cn] = idxVals[idxKey][i]
		}
		for _, col := range orderedCols {
			outName := pc.ColumnPrefix + col
			cols = append(cols, outName)
			data[outName] = cellStrings[col]
		}
		emitPos++
		out = append(out, indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: -1 - emitPos})
	}
	return out, nil
}

func pipeJoin(parts []string) string {
	return strings.Join(parts, "|")
}

// applyUnpivot implements round-7 unpivot stage: wide-to-long reshape.
func applyUnpivot(uc *config.UnpivotConfig, in []indexedRecord) ([]indexedRecord, error) {
	idSet := map[string]bool{}
	for _, c := range uc.Id {
		idSet[c] = true
	}
	excludeSet := map[string]bool{}
	for _, c := range uc.Exclude {
		excludeSet[c] = true
	}
	var re *regexp.Regexp
	if uc.HasMatchRegex {
		re = regexp.MustCompile(uc.MatchRegex)
	}

	columnMatches := func(name string) bool {
		if idSet[name] || excludeSet[name] {
			return false
		}
		if uc.HasMatchPrefix && !strings.HasPrefix(name, uc.MatchPrefix) {
			return false
		}
		if uc.HasMatchSuffix && !strings.HasSuffix(name, uc.MatchSuffix) {
			return false
		}
		if re != nil && !re.MatchString(name) {
			return false
		}
		return true
	}

	// Track first-seen order for measures_match across input stream
	// (used for sort: measure and for keep_empty order when absent).
	firstSeen := []string{}
	firstSeenSet := map[string]bool{}

	var out []indexedRecord
	emit := 0
	for _, ir := range in {
		rec := ir.Rec
		// Compute id tuple.
		idVals := make([]string, len(uc.Id))
		for i, c := range uc.Id {
			if v, ok := rec.Data[c]; ok {
				idVals[i] = v
			} else {
				idVals[i] = ""
			}
		}

		// Determine measure list for this record.
		var measureList []string
		if uc.HasMeasures {
			// Under `sort: input`, emit in the order of this record's
			// keys. Missing measures go after present measures, in the
			// declared `measures` order.
			if uc.Sort == "input" {
				present := map[string]bool{}
				for _, m := range uc.Measures {
					if _, ok := rec.Data[m]; ok {
						present[m] = true
					}
				}
				seen := map[string]bool{}
				for _, c := range rec.Cols {
					if present[c] && !seen[c] {
						measureList = append(measureList, c)
						seen[c] = true
					}
				}
				for _, m := range uc.Measures {
					if !seen[m] {
						measureList = append(measureList, m)
						seen[m] = true
					}
				}
			} else {
				measureList = append([]string(nil), uc.Measures...)
			}
		} else {
			// measures_match: candidates = this record's cols matching selectors
			recMatches := []string{}
			recSet := map[string]bool{}
			for _, c := range rec.Cols {
				if recSet[c] {
					continue
				}
				recSet[c] = true
				if columnMatches(c) {
					recMatches = append(recMatches, c)
					if !firstSeenSet[c] {
						firstSeenSet[c] = true
						firstSeen = append(firstSeen, c)
					}
				}
			}
			if uc.Sort == "input" {
				measureList = recMatches
			} else {
				// sort: measure → first-seen across stream order, restricted
				// to those present on this record or (for on_missing keep_empty)
				// those first-seen so far.
				present := map[string]bool{}
				for _, c := range recMatches {
					present[c] = true
				}
				// Emit in first-seen-across-stream order; include any that are
				// first-seen so far (so keep_empty covers them).
				for _, c := range firstSeen {
					if present[c] {
						measureList = append(measureList, c)
					}
				}
				// Then append those first-seen-so-far that are absent on this
				// record (handled under on_missing).
				for _, c := range firstSeen {
					if !present[c] {
						measureList = append(measureList, c)
					}
				}
			}
		}

		// Under `measures` with sort: measure, missing measures appear in
		// declared order — already the case since we use uc.Measures.

		for _, mName := range measureList {
			raw, present := rec.Data[mName]
			var valStr string
			if !present {
				switch uc.OnMissing {
				case "skip":
					continue
				case "error":
					return nil, fmt.Errorf("unpivot: missing measure column %s at row %d", mName, ir.Input)
				case "keep_empty":
					valStr = ""
				}
			} else {
				switch uc.ValueType {
				case "number":
					if raw == "" {
						valStr = ""
					} else {
						f, err := parseFiniteFloat(raw)
						if err != nil {
							return nil, fmt.Errorf("unpivot: non-numeric value in measure %s at row %d", mName, ir.Input)
						}
						valStr = renderNumber(f)
					}
				default: // pass, string
					valStr = raw
				}
			}
			if uc.DropEmpty && valStr == "" {
				continue
			}
			if uc.HasAxes {
				match := re.FindStringSubmatch(mName)
				cols := make([]string, 0, len(uc.Id)+len(uc.Axes)+1)
				data := make(map[string]string, len(uc.Id)+len(uc.Axes)+1)
				for i, c := range uc.Id {
					cols = append(cols, c)
					data[c] = idVals[i]
				}
				for _, ax := range uc.Axes {
					var axVal string
					if match != nil && ax.Group < len(match) {
						axVal = match[ax.Group]
					}
					cols = append(cols, ax.Name)
					data[ax.Name] = axVal
				}
				cols = append(cols, uc.Value)
				data[uc.Value] = valStr
				emit++
				out = append(out, indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: -1 - emit})
			} else {
				varName := mName
				if uc.VariableStripPrefix != "" && strings.HasPrefix(varName, uc.VariableStripPrefix) {
					varName = strings.TrimPrefix(varName, uc.VariableStripPrefix)
				}
				if uc.VariableStripSuffix != "" && strings.HasSuffix(varName, uc.VariableStripSuffix) {
					varName = strings.TrimSuffix(varName, uc.VariableStripSuffix)
				}
				cols := make([]string, 0, len(uc.Id)+2)
				data := make(map[string]string, len(uc.Id)+2)
				for i, c := range uc.Id {
					cols = append(cols, c)
					data[c] = idVals[i]
				}
				cols = append(cols, uc.Variable, uc.Value)
				data[uc.Variable] = varName
				data[uc.Value] = valStr
				emit++
				out = append(out, indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: -1 - emit})
			}
		}
	}
	return out, nil
}

// applyBucket implements round-8 bucket stage: tag each record with a
// label naming the half-open interval (bucket) its numeric column value
// falls into. Streaming: emits each tagged record in input order.
func applyBucket(ctx *Context, bc *config.BucketConfig, in []indexedRecord) ([]indexedRecord, error) {
	labels := make([]string, len(bc.Edges)-1)
	if bc.HasLabels {
		copy(labels, bc.Labels)
	} else {
		for i := 0; i < len(labels); i++ {
			a := renderBucketNum(bc.Edges[i])
			b := renderBucketNum(bc.Edges[i+1])
			if bc.Inclusive == "left" {
				labels[i] = "[" + a + ", " + b + ")"
			} else {
				labels[i] = "(" + a + ", " + b + "]"
			}
		}
	}
	var underL, overL string
	if bc.HasUnderLabel {
		underL = bc.UnderLabel
	} else {
		e0 := renderBucketNum(bc.Edges[0])
		if bc.Inclusive == "left" {
			underL = "(-inf, " + e0 + ")"
		} else {
			underL = "(-inf, " + e0 + "]"
		}
	}
	if bc.HasOverLabel {
		overL = bc.OverLabel
	} else {
		en := renderBucketNum(bc.Edges[len(bc.Edges)-1])
		if bc.Inclusive == "left" {
			overL = "[" + en + ", +inf)"
		} else {
			overL = "(" + en + ", +inf)"
		}
	}

	out := make([]indexedRecord, 0, len(in))
	for _, ir := range in {
		row := ir.Input
		raw, present := ir.Rec.Data[bc.Column]
		if _, exists := ir.Rec.Data[bc.Into]; exists {
			return nil, fmt.Errorf("bucket: into column %s already present at row %d", bc.Into, row)
		}
		// missing-column OR empty-string → on_missing
		if !present || raw == "" {
			switch bc.OnMissing {
			case "keep_empty":
				out = append(out, appendBucketCol(ir, bc.Into, ""))
			case "drop":
				ctx.Counters.DroppedMissing++
				fmt.Fprintf(stderrWriter, "flowctl: bucket: drop missing-column row %d\n", row)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: missing column %s", bc.Column)
				}
			case "error":
				return nil, fmt.Errorf("bucket: missing column %s at row %d", bc.Column, row)
			}
			continue
		}
		f, err := parseFiniteFloat(raw)
		if err != nil {
			switch bc.OnNonNumeric {
			case "error":
				return nil, fmt.Errorf("bucket: non-numeric value in column %s at row %d", bc.Column, row)
			case "drop":
				ctx.Counters.DroppedNonNumeric++
				fmt.Fprintf(stderrWriter, "flowctl: bucket: drop non-numeric row %d\n", row)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: non-numeric row %d", row)
				}
			case "keep_empty":
				out = append(out, appendBucketCol(ir, bc.Into, ""))
			}
			continue
		}
		label := bucketLocate(f, bc.Edges, labels, bc.Inclusive, underL, overL)
		out = append(out, appendBucketCol(ir, bc.Into, label))
	}
	return out, nil
}

func bucketLocate(v float64, edges []float64, labels []string, inclusive, underL, overL string) string {
	last := len(edges) - 1
	if inclusive == "right" {
		if v <= edges[0] {
			return underL
		}
		if v > edges[last] {
			return overL
		}
		for i := 0; i < last; i++ {
			if v > edges[i] && v <= edges[i+1] {
				return labels[i]
			}
		}
	} else {
		if v < edges[0] {
			return underL
		}
		if v >= edges[last] {
			return overL
		}
		for i := 0; i < last; i++ {
			if v >= edges[i] && v < edges[i+1] {
				return labels[i]
			}
		}
	}
	return ""
}

func appendBucketCol(ir indexedRecord, into, label string) indexedRecord {
	cols := make([]string, len(ir.Rec.Cols)+1)
	copy(cols, ir.Rec.Cols)
	cols[len(ir.Rec.Cols)] = into
	data := make(map[string]string, len(ir.Rec.Data)+1)
	for k, v := range ir.Rec.Data {
		data[k] = v
	}
	data[into] = label
	return indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: ir.Input}
}

// renderBucketNum: integer values drop .0; otherwise Go %g.
func renderBucketNum(f float64) string {
	if f == math.Trunc(f) && !math.IsInf(f, 0) && math.Abs(f) < 1e16 {
		return strconv.FormatInt(int64(f), 10)
	}
	return strconv.FormatFloat(f, 'g', -1, 64)
}

// ---- round 9: window stage ----

// windowParseTime parses an input time value under the given time_format,
// returning a float representing the raw unit (seconds / milliseconds / UnixNano).
// For rfc3339, returns UnixNano as float so comparisons work numerically.
func windowParseTime(format, s string) (float64, error) {
	switch format {
	case "unix_seconds", "unix_millis":
		f, err := parseFiniteFloat(s)
		if err != nil {
			return 0, err
		}
		return f, nil
	case "rfc3339":
		t, err := time.Parse(time.RFC3339Nano, s)
		if err != nil {
			return 0, err
		}
		// Return seconds-since-epoch as float with nanosecond precision.
		return float64(t.Unix()) + float64(t.Nanosecond())/1e9, nil
	}
	return 0, fmt.Errorf("unsupported format: %s", format)
}

// windowRenderTime renders a window boundary using emit_time_format.
// Value is in the raw unit of the FORMAT: seconds for unix_seconds and rfc3339,
// milliseconds for unix_millis. For rfc3339, the value is UnixNano.
// When the source and emit formats differ we need to convert; rawInSourceUnit
// holds the source raw unit number.
func windowRenderTime(emitFormat string, raw float64) string {
	switch emitFormat {
	case "unix_seconds":
		if raw == math.Trunc(raw) && math.Abs(raw) < 1e16 {
			return strconv.FormatInt(int64(raw), 10)
		}
		return strconv.FormatFloat(raw, 'g', -1, 64)
	case "unix_millis":
		// truncate to nearest ms (toward -inf)
		ms := math.Floor(raw)
		return strconv.FormatInt(int64(ms), 10)
	case "rfc3339":
		// raw is seconds-since-epoch (float); split into sec and nsec.
		sec := int64(math.Floor(raw))
		nsec := int64(math.Round((raw - float64(sec)) * 1e9))
		if nsec >= int64(1e9) {
			sec++
			nsec -= int64(1e9)
		} else if nsec < 0 {
			sec--
			nsec += int64(1e9)
		}
		t := time.Unix(sec, nsec).UTC()
		return t.Format(time.RFC3339Nano)
	}
	return ""
}

// convertTimeToEmit takes a raw value in source format and converts it to
// the raw value in emit format.
func convertTimeToEmit(sourceFormat, emitFormat string, raw float64) float64 {
	if sourceFormat == emitFormat {
		return raw
	}
	// Normalize to seconds, then scale to emit unit.
	var secs float64
	switch sourceFormat {
	case "unix_seconds":
		secs = raw
	case "unix_millis":
		secs = raw / 1000.0
	case "rfc3339":
		secs = raw
	}
	switch emitFormat {
	case "unix_seconds":
		return secs
	case "unix_millis":
		return secs * 1000.0
	case "rfc3339":
		return secs
	}
	return raw
}

type winKey struct {
	part  string
	start float64
	end   float64
}

type winState struct {
	partVals    []string
	start       float64
	end         float64
	count       int64
	sum         map[string]float64
	numCnt      map[string]int64
	minV        map[string]float64
	maxV        map[string]float64
	hasNum      map[string]bool
	firstSet    map[string]bool
	firstVal    map[string]string
	lastVal     map[string]string
	lastSet     map[string]bool
	// p50/p95/stddev: collect numeric values per agg
	numVals     map[string][]float64
	// distinct: set of raw strings per agg
	distinctSet map[string]map[string]bool
}

func newWinState(partVals []string, start, end float64) *winState {
	return &winState{
		partVals:    partVals,
		start:       start,
		end:         end,
		sum:         map[string]float64{},
		numCnt:      map[string]int64{},
		minV:        map[string]float64{},
		maxV:        map[string]float64{},
		hasNum:      map[string]bool{},
		firstSet:    map[string]bool{},
		firstVal:    map[string]string{},
		lastVal:     map[string]string{},
		lastSet:     map[string]bool{},
		numVals:     map[string][]float64{},
		distinctSet: map[string]map[string]bool{},
	}
}

// aggregateWindowRow updates a winState from one input record for a given set
// of aggregate configs. Returns error on non-parseable numeric aggregate value.
func aggregateWindowRow(ws *winState, rec source.Record, aggs []config.WindowAgg, rowNum int) error {
	ws.count++
	for _, a := range aggs {
		if a.Op == "count" {
			continue
		}
		raw, present := rec.Data[a.Column]
		if !present || raw == "" {
			continue
		}
		switch a.Op {
		case "sum", "avg", "min", "max", "p50", "p95", "stddev":
			f, err := parseFiniteFloat(raw)
			if err != nil {
				return fmt.Errorf("flowctl: window: non-numeric value in aggregate column %s at row %d", a.Column, rowNum)
			}
			switch a.Op {
			case "sum", "avg":
				ws.sum[a.Into] += f
				ws.numCnt[a.Into]++
			case "min":
				if !ws.hasNum[a.Into] || f < ws.minV[a.Into] {
					ws.minV[a.Into] = f
				}
				ws.numCnt[a.Into]++
			case "max":
				if !ws.hasNum[a.Into] || f > ws.maxV[a.Into] {
					ws.maxV[a.Into] = f
				}
				ws.numCnt[a.Into]++
			case "p50", "p95", "stddev":
				ws.numVals[a.Into] = append(ws.numVals[a.Into], f)
				ws.sum[a.Into] += f
				ws.numCnt[a.Into]++
			}
			ws.hasNum[a.Into] = true
		case "first":
			if !ws.firstSet[a.Into] {
				ws.firstVal[a.Into] = raw
				ws.firstSet[a.Into] = true
			}
		case "last":
			ws.lastVal[a.Into] = raw
			ws.lastSet[a.Into] = true
		case "distinct":
			set, ok := ws.distinctSet[a.Into]
			if !ok {
				set = map[string]bool{}
				ws.distinctSet[a.Into] = set
			}
			set[raw] = true
		}
	}
	return nil
}

// renderAggregate renders one aggregate column's value for a finished window.
func renderAggregate(ws *winState, a config.WindowAgg) string {
	switch a.Op {
	case "count":
		return strconv.FormatInt(ws.count, 10)
	case "sum":
		if ws.count == 0 {
			return "0"
		}
		if !ws.hasNum[a.Into] {
			return "0"
		}
		return renderNumber(ws.sum[a.Into])
	case "avg":
		if ws.numCnt[a.Into] == 0 {
			return ""
		}
		return renderNumber(ws.sum[a.Into] / float64(ws.numCnt[a.Into]))
	case "min":
		if !ws.hasNum[a.Into] {
			return ""
		}
		return renderNumber(ws.minV[a.Into])
	case "max":
		if !ws.hasNum[a.Into] {
			return ""
		}
		return renderNumber(ws.maxV[a.Into])
	case "first":
		if !ws.firstSet[a.Into] {
			return ""
		}
		return ws.firstVal[a.Into]
	case "last":
		if !ws.lastSet[a.Into] {
			return ""
		}
		return ws.lastVal[a.Into]
	case "p50", "p95":
		vs := ws.numVals[a.Into]
		n := len(vs)
		if n == 0 {
			return ""
		}
		if n == 1 {
			return renderNumber(vs[0])
		}
		sorted := append([]float64(nil), vs...)
		sort.Float64s(sorted)
		var p float64
		if a.Op == "p50" {
			p = 0.5
		} else {
			p = 0.95
		}
		idx := float64(n-1) * p
		lo := int(math.Floor(idx))
		hi := int(math.Ceil(idx))
		frac := idx - float64(lo)
		res := sorted[lo] + frac*(sorted[hi]-sorted[lo])
		return renderNumber(res)
	case "stddev":
		vs := ws.numVals[a.Into]
		n := len(vs)
		if n <= 1 {
			return ""
		}
		mean := ws.sum[a.Into] / float64(n)
		var ss float64
		for _, v := range vs {
			d := v - mean
			ss += d * d
		}
		variance := ss / float64(n-1)
		return renderStddev(math.Sqrt(variance))
	case "distinct":
		set := ws.distinctSet[a.Into]
		return strconv.FormatInt(int64(len(set)), 10)
	}
	return ""
}

func applyWindow(ctx *Context, wc *config.WindowConfig, in []indexedRecord) ([]indexedRecord, error) {
	tumbleSize := wc.TumbleSize
	tumbleOrigin := wc.TumbleOrigin
	slideSize := wc.SlideSize
	slideStep := wc.SlideStep
	slideOrigin := wc.SlideOrigin
	allowedLateness := wc.AllowedLateness

	partKeyFor := func(rec source.Record) (string, []string) {
		parts := make([]string, len(wc.PartitionBy))
		for i, c := range wc.PartitionBy {
			v, ok := rec.Data[c]
			if !ok {
				parts[i] = ""
			} else {
				parts[i] = v
			}
		}
		return strings.Join(parts, "\x00"), parts
	}

	// Session-mode state is tracked per partition and uses a list of closed
	// sessions plus one optional open session.
	type sessWin struct {
		ws        *winState
		partVals  []string
		startT    float64
		lastT     float64
		forcedEnd float64 // set when forced close by max_duration
		hasForced bool
	}
	type sessPart struct {
		closed []*sessWin
		open   *sessWin
	}

	// ----- SESSION MODE -----
	if wc.UseSession {
		sessions := map[string]*sessPart{}
		partOrder := []string{}
		var watermark float64
		watermarkSet := false

		closeSession := func(sp *sessPart) {
			if sp.open == nil {
				return
			}
			// Finalize open session: set end = lastT (or forcedEnd).
			s := sp.open
			if s.hasForced {
				s.ws.end = s.forcedEnd
			} else {
				s.ws.end = s.lastT
			}
			sp.closed = append(sp.closed, s)
			sp.open = nil
		}

		for _, ir := range in {
			rowNum := ir.Input
			rec := ir.Rec
			tRaw, present := rec.Data[wc.TimeColumn]
			if !present || tRaw == "" {
				switch wc.OnMissingTime {
				case "error":
					return nil, fmt.Errorf("flowctl: window: missing column %s at row %d", wc.TimeColumn, rowNum)
				case "drop":
					ctx.Counters.DroppedMissing++
					fmt.Fprintf(stderrWriter, "flowctl: window: drop missing-time row %d\n", rowNum)
					if ctx.Strict {
						return nil, fmt.Errorf("strict: missing column %s", wc.TimeColumn)
					}
					continue
				}
			}
			t, perr := windowParseTime(wc.TimeFormat, tRaw)
			if perr != nil {
				switch wc.OnNonParseableTime {
				case "error":
					return nil, fmt.Errorf("flowctl: window: non-parseable time value in column %s at row %d", wc.TimeColumn, rowNum)
				case "drop":
					ctx.Counters.DroppedNonNumeric++
					fmt.Fprintf(stderrWriter, "flowctl: window: drop non-parseable-time row %d\n", rowNum)
					if ctx.Strict {
						return nil, fmt.Errorf("strict: non-parseable-time row %d", rowNum)
					}
					continue
				}
			}
			// lateness vs watermark
			late := false
			if watermarkSet && t < watermark-allowedLateness {
				late = true
			}
			if late {
				switch wc.OnLate {
				case "drop":
					ctx.Counters.DroppedLate++
					fmt.Fprintf(stderrWriter, "flowctl: window: drop late row %d\n", rowNum)
					if ctx.Strict {
						return nil, fmt.Errorf("strict: late row %d", rowNum)
					}
					continue
				case "error":
					return nil, fmt.Errorf("flowctl: window: late row %d beyond allowed_lateness", rowNum)
				case "include":
					// fall through; create a mini-session
				}
			}
			if !watermarkSet || t > watermark {
				watermark = t
				watermarkSet = true
			}
			pk, parts := partKeyFor(rec)
			sp, ok := sessions[pk]
			if !ok {
				sp = &sessPart{}
				sessions[pk] = sp
				partOrder = append(partOrder, pk)
			}
			// Late-include: fold into a mini-session of its own — do NOT
			// merge with existing open or past sessions.
			if late && wc.OnLate == "include" {
				miniWS := newWinState(append([]string(nil), parts...), t, t)
				if err := aggregateWindowRow(miniWS, rec, wc.Aggregates, rowNum); err != nil {
					return nil, err
				}
				sp.closed = append(sp.closed, &sessWin{ws: miniWS, partVals: miniWS.partVals, startT: t, lastT: t})
				continue
			}
			if sp.open == nil {
				miniWS := newWinState(append([]string(nil), parts...), t, t)
				sp.open = &sessWin{ws: miniWS, partVals: miniWS.partVals, startT: t, lastT: t}
				if err := aggregateWindowRow(miniWS, rec, wc.Aggregates, rowNum); err != nil {
					return nil, err
				}
				continue
			}
			// Existing open session for this partition.
			open := sp.open
			// Gap close?
			if t-open.lastT > wc.SessionGap {
				closeSession(sp)
				miniWS := newWinState(append([]string(nil), parts...), t, t)
				sp.open = &sessWin{ws: miniWS, partVals: miniWS.partVals, startT: t, lastT: t}
				if err := aggregateWindowRow(miniWS, rec, wc.Aggregates, rowNum); err != nil {
					return nil, err
				}
				continue
			}
			// max_duration force-close?
			if wc.SessionHasMaxDur && (t-open.startT) >= wc.SessionMaxDuration {
				open.hasForced = true
				open.forcedEnd = open.startT + wc.SessionMaxDuration
				closeSession(sp)
				miniWS := newWinState(append([]string(nil), parts...), t, t)
				sp.open = &sessWin{ws: miniWS, partVals: miniWS.partVals, startT: t, lastT: t}
				if err := aggregateWindowRow(miniWS, rec, wc.Aggregates, rowNum); err != nil {
					return nil, err
				}
				continue
			}
			// Extend existing session.
			if t > open.lastT {
				open.lastT = t
				open.ws.end = t
			}
			if err := aggregateWindowRow(open.ws, rec, wc.Aggregates, rowNum); err != nil {
				return nil, err
			}
		}
		// Close all open sessions at end-of-input.
		for _, pk := range partOrder {
			closeSession(sessions[pk])
		}
		// Collect all sessions, set final end, and sort by (start, end, partition).
		var items []*sessWin
		for _, pk := range partOrder {
			for _, s := range sessions[pk].closed {
				items = append(items, s)
			}
		}
		sort.SliceStable(items, func(i, j int) bool {
			ai := items[i].ws
			bj := items[j].ws
			if ai.start != bj.start {
				return ai.start < bj.start
			}
			if ai.end != bj.end {
				return ai.end < bj.end
			}
			for k := range wc.PartitionBy {
				va := ai.partVals[k]
				vb := bj.partVals[k]
				if va != vb {
					return va < vb
				}
			}
			return false
		})
		wsItems := make([]*winState, 0, len(items))
		for _, it := range items {
			wsItems = append(wsItems, it.ws)
		}
		return renderWindowItems(wc, wsItems), nil
	}

	// ----- TUMBLE / SLIDE MODE -----
	states := map[string]*winState{}
	closedStates := map[string]*winState{} // windows already emitted under closed_on_advance
	partFirst := map[string]float64{}
	partLast := map[string]float64{}
	partOrder := []string{}
	partVals := map[string][]string{}

	var watermark float64
	watermarkSet := false

	// For closed_on_advance: emitted output records accumulated mid-stream.
	var streamOut []indexedRecord
	streamIdx := -1

	renderOneWin := func(ws *winState) {
		wsList := []*winState{ws}
		rendered := renderWindowItems(wc, wsList)
		for _, r := range rendered {
			r.Input = streamIdx
			streamIdx--
			streamOut = append(streamOut, r)
		}
	}

	recordPartition := func(pk string, parts []string) {
		if _, ok := partVals[pk]; !ok {
			partVals[pk] = append([]string(nil), parts...)
			partOrder = append(partOrder, pk)
		}
	}

	membershipFor := func(t float64) []struct{ start, end float64 } {
		var out []struct{ start, end float64 }
		if wc.UseTumble {
			size := tumbleSize
			origin := tumbleOrigin
			k := math.Floor((t - origin) / size)
			s := origin + k*size
			out = append(out, struct{ start, end float64 }{s, s + size})
			return out
		}
		size := slideSize
		step := slideStep
		origin := slideOrigin
		if t < origin {
			return out
		}
		kMax := int64(math.Floor((t - origin) / step))
		kMinF := (t - size - origin) / step
		kMin := int64(math.Floor(kMinF)) + 1
		if kMin < 0 {
			kMin = 0
		}
		for k := kMin; k <= kMax; k++ {
			s := origin + float64(k)*step
			out = append(out, struct{ start, end float64 }{s, s + size})
		}
		return out
	}

	for _, ir := range in {
		rowNum := ir.Input
		rec := ir.Rec
		tRaw, present := rec.Data[wc.TimeColumn]
		if !present || tRaw == "" {
			switch wc.OnMissingTime {
			case "error":
				return nil, fmt.Errorf("flowctl: window: missing column %s at row %d", wc.TimeColumn, rowNum)
			case "drop":
				ctx.Counters.DroppedMissing++
				fmt.Fprintf(stderrWriter, "flowctl: window: drop missing-time row %d\n", rowNum)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: missing column %s", wc.TimeColumn)
				}
				continue
			}
		}
		t, perr := windowParseTime(wc.TimeFormat, tRaw)
		if perr != nil {
			switch wc.OnNonParseableTime {
			case "error":
				return nil, fmt.Errorf("flowctl: window: non-parseable time value in column %s at row %d", wc.TimeColumn, rowNum)
			case "drop":
				ctx.Counters.DroppedNonNumeric++
				fmt.Fprintf(stderrWriter, "flowctl: window: drop non-parseable-time row %d\n", rowNum)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: non-parseable-time row %d", rowNum)
				}
				continue
			}
		}
		late := false
		if watermarkSet && t < watermark-allowedLateness {
			late = true
		}
		if late {
			switch wc.OnLate {
			case "drop":
				ctx.Counters.DroppedLate++
				fmt.Fprintf(stderrWriter, "flowctl: window: drop late row %d\n", rowNum)
				if ctx.Strict {
					return nil, fmt.Errorf("strict: late row %d", rowNum)
				}
				continue
			case "error":
				return nil, fmt.Errorf("flowctl: window: late row %d beyond allowed_lateness", rowNum)
			case "include":
			}
		}
		if !watermarkSet || t > watermark {
			watermark = t
			watermarkSet = true
		}
		pk, parts := partKeyFor(rec)
		recordPartition(pk, parts)
		mems := membershipFor(t)
		for _, m := range mems {
			wkStr := fmt.Sprintf("%s\x01%g\x01%g", pk, m.start, m.end)
			// If window is already closed, only on_late:include may touch it.
			if cws, ok := closedStates[wkStr]; ok {
				if late && wc.OnLate == "include" {
					if err := aggregateWindowRow(cws, rec, wc.Aggregates, rowNum); err != nil {
						return nil, err
					}
					if wc.EmitMode == "closed_on_advance" {
						renderOneWin(cws)
					}
				}
				continue
			}
			ws, ok := states[wkStr]
			if !ok {
				ws = newWinState(append([]string(nil), parts...), m.start, m.end)
				states[wkStr] = ws
			}
			if err := aggregateWindowRow(ws, rec, wc.Aggregates, rowNum); err != nil {
				return nil, err
			}
			if f, ok := partFirst[pk]; !ok {
				partFirst[pk] = m.start
				partLast[pk] = m.start
				_ = f
			} else {
				if m.start < f {
					partFirst[pk] = m.start
				}
				if m.start > partLast[pk] {
					partLast[pk] = m.start
				}
			}
		}
		// closed_on_advance: close and emit any windows with end < watermark - allowed_lateness.
		if wc.EmitMode == "closed_on_advance" {
			threshold := watermark - allowedLateness
			var toClose []string
			for k, ws := range states {
				if ws.end < threshold {
					toClose = append(toClose, k)
				}
			}
			if len(toClose) > 0 {
				closedItems := make([]*winState, 0, len(toClose))
				for _, k := range toClose {
					ws := states[k]
					closedItems = append(closedItems, ws)
					closedStates[k] = ws
					delete(states, k)
				}
				sort.SliceStable(closedItems, func(i, j int) bool {
					a := closedItems[i]
					b := closedItems[j]
					if a.start != b.start {
						return a.start < b.start
					}
					if a.end != b.end {
						return a.end < b.end
					}
					for idx := range wc.PartitionBy {
						va := a.partVals[idx]
						vb := b.partVals[idx]
						if va != vb {
							return va < vb
						}
					}
					return false
				})
				for _, ws := range closedItems {
					renderOneWin(ws)
				}
			}
		}
	}

	if wc.EmitEmptyWindows {
		var step, size, origin float64
		if wc.UseTumble {
			step = tumbleSize
			size = tumbleSize
			origin = tumbleOrigin
		} else {
			step = slideStep
			size = slideSize
			origin = slideOrigin
		}
		for _, pk := range partOrder {
			first, ok := partFirst[pk]
			if !ok {
				continue
			}
			last := partLast[pk]
			if last <= first {
				continue
			}
			kStart := int64(math.Round((first - origin) / step))
			kEnd := int64(math.Round((last - origin) / step))
			for k := kStart + 1; k < kEnd; k++ {
				s := origin + float64(k)*step
				e := s + size
				wkStr := fmt.Sprintf("%s\x01%g\x01%g", pk, s, e)
				if _, exists := states[wkStr]; !exists {
					ws := newWinState(append([]string(nil), partVals[pk]...), s, e)
					states[wkStr] = ws
				}
			}
		}
	}

	// If closed_on_advance: flush remaining open windows at EOI and return
	// the accumulated stream.
	if wc.EmitMode == "closed_on_advance" {
		remaining := make([]*winState, 0, len(states))
		for _, ws := range states {
			remaining = append(remaining, ws)
		}
		sort.SliceStable(remaining, func(i, j int) bool {
			a := remaining[i]
			b := remaining[j]
			if a.start != b.start {
				return a.start < b.start
			}
			if a.end != b.end {
				return a.end < b.end
			}
			for idx := range wc.PartitionBy {
				va := a.partVals[idx]
				vb := b.partVals[idx]
				if va != vb {
					return va < vb
				}
			}
			return false
		})
		for _, ws := range remaining {
			renderOneWin(ws)
		}
		return streamOut, nil
	}

	// Convert states into a list, sort, and render.
	items := make([]*winState, 0, len(states))
	for _, ws := range states {
		items = append(items, ws)
	}
	sort.SliceStable(items, func(i, j int) bool {
		a := items[i]
		b := items[j]
		if a.start != b.start {
			return a.start < b.start
		}
		if a.end != b.end {
			return a.end < b.end
		}
		for idx := range wc.PartitionBy {
			va := a.partVals[idx]
			vb := b.partVals[idx]
			if va != vb {
				return va < vb
			}
		}
		return false
	})
	return renderWindowItems(wc, items), nil
}

// renderWindowItems takes sorted winStates and renders each into an output
// record, respecting emit_schema (wide or long) and out_order (long only).
func renderWindowItems(wc *config.WindowConfig, items []*winState) []indexedRecord {
	out := make([]indexedRecord, 0, len(items))
	outIdx := -1
	buildLongRow := func(ws *winState, a config.WindowAgg, startStr, endStr string) indexedRecord {
		cols := make([]string, 0, len(wc.PartitionBy)+4)
		data := make(map[string]string, len(wc.PartitionBy)+4)
		for idx, c := range wc.PartitionBy {
			cols = append(cols, c)
			data[c] = ws.partVals[idx]
		}
		cols = append(cols, wc.WindowStartInto)
		data[wc.WindowStartInto] = startStr
		cols = append(cols, wc.WindowEndInto)
		data[wc.WindowEndInto] = endStr
		cols = append(cols, wc.MetricNameInto)
		data[wc.MetricNameInto] = a.Into
		cols = append(cols, wc.MetricValueInto)
		data[wc.MetricValueInto] = renderAggregate(ws, a)
		return indexedRecord{Rec: source.Record{Cols: cols, Data: data}}
	}
	// Long with aggregate-first: outer loop aggregates, inner loop windows.
	if wc.EmitSchema == "long" && wc.OutOrder == "aggregate-first" {
		// Precompute per-window emit strings once.
		type winEmit struct {
			ws       *winState
			startStr string
			endStr   string
		}
		cache := make([]winEmit, 0, len(items))
		for _, ws := range items {
			startEmit := convertTimeToEmit(wc.TimeFormat, wc.EmitTimeFormat, ws.start)
			endEmit := convertTimeToEmit(wc.TimeFormat, wc.EmitTimeFormat, ws.end)
			cache = append(cache, winEmit{
				ws:       ws,
				startStr: windowRenderTime(wc.EmitTimeFormat, startEmit),
				endStr:   windowRenderTime(wc.EmitTimeFormat, endEmit),
			})
		}
		for _, a := range wc.Aggregates {
			for _, c := range cache {
				rec := buildLongRow(c.ws, a, c.startStr, c.endStr)
				rec.Input = outIdx
				outIdx--
				out = append(out, rec)
			}
		}
		return out
	}
	for _, ws := range items {
		startEmit := convertTimeToEmit(wc.TimeFormat, wc.EmitTimeFormat, ws.start)
		endEmit := convertTimeToEmit(wc.TimeFormat, wc.EmitTimeFormat, ws.end)
		startStr := windowRenderTime(wc.EmitTimeFormat, startEmit)
		endStr := windowRenderTime(wc.EmitTimeFormat, endEmit)
		if wc.EmitSchema == "long" {
			for _, a := range wc.Aggregates {
				rec := buildLongRow(ws, a, startStr, endStr)
				rec.Input = outIdx
				outIdx--
				out = append(out, rec)
			}
			continue
		}
		// wide
		cols := make([]string, 0, len(wc.PartitionBy)+2+len(wc.Aggregates))
		data := make(map[string]string, len(wc.PartitionBy)+2+len(wc.Aggregates))
		for idx, c := range wc.PartitionBy {
			cols = append(cols, c)
			data[c] = ws.partVals[idx]
		}
		cols = append(cols, wc.WindowStartInto)
		data[wc.WindowStartInto] = startStr
		cols = append(cols, wc.WindowEndInto)
		data[wc.WindowEndInto] = endStr
		for _, a := range wc.Aggregates {
			cols = append(cols, a.Into)
			data[a.Into] = renderAggregate(ws, a)
		}
		out = append(out, indexedRecord{Rec: source.Record{Cols: cols, Data: data}, Input: outIdx})
		outIdx--
	}
	return out
}
GO

# ---------- stderr.go ----------
cat > "$APP/internal/stages/stderr.go" <<'GO'
package stages

import (
	"io"
	"os"
)

var stderrWriter io.Writer = os.Stderr
func SetStderr(w io.Writer) { stderrWriter = w }
GO

# ---------- sink jsonl ----------
cat > "$APP/internal/sink/jsonl.go" <<'GO'
package sink

import (
	"fmt"
	"io"
	"os"
	"strings"

	"example.com/flowctl/internal/source"
)

func Write(path, format string, recs []source.Record, cols []string, hasCols bool) error {
	if format != "jsonl" {
		return fmt.Errorf("sink: unsupported format %s", format)
	}
	if path == "-" {
		return writeAll(os.Stdout, recs, cols, hasCols)
	}
	tmp := path + ".tmp"
	f, err := os.Create(tmp)
	if err != nil {
		return fmt.Errorf("sink: %w", err)
	}
	if err := writeAll(f, recs, cols, hasCols); err != nil {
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

func writeAll(w io.Writer, recs []source.Record, cols []string, hasCols bool) error {
	for _, r := range recs {
		var keys []string
		if hasCols {
			keys = cols
		} else {
			keys = r.Cols
		}
		var b strings.Builder
		b.WriteByte('{')
		for i, k := range keys {
			if i > 0 {
				b.WriteByte(',')
			}
			b.WriteByte('"')
			writeJSONString(&b, k)
			b.WriteByte('"')
			b.WriteByte(':')
			b.WriteByte('"')
			writeJSONString(&b, r.Data[k])
			b.WriteByte('"')
		}
		b.WriteByte('}')
		b.WriteByte('\n')
		if _, err := io.WriteString(w, b.String()); err != nil {
			return err
		}
	}
	return nil
}

func writeJSONString(b *strings.Builder, s string) {
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\':
			b.WriteString("\\\\")
		case '"':
			b.WriteString("\\\"")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if c < 0x20 {
				fmt.Fprintf(b, "\\u%04x", c)
			} else {
				b.WriteByte(c)
			}
		}
	}
}
GO

# ---------- pipeline.go ----------
cat > "$APP/internal/pipeline/pipeline.go" <<'GO'
package pipeline

import (
	"fmt"
	"os"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/sink"
	"example.com/flowctl/internal/source"
	"example.com/flowctl/internal/stages"
)

type Pipeline struct {
	Cfg    *config.Config
	Strict bool
}

func (p *Pipeline) Run() error {
	recs, err := source.Read(p.Cfg.InputFmt, p.Cfg.InputPath, p.Cfg.InputQuery)
	if err != nil {
		return err
	}
	ctx := stages.NewContext(p.Strict)
	out, err := stages.Apply(ctx, p.Cfg.Stages, recs)
	if err != nil {
		return err
	}
	if err := sink.Write(p.Cfg.OutputPath, p.Cfg.OutputFmt, out, p.Cfg.OutCols, p.Cfg.HasOutCols); err != nil {
		return err
	}
	fmt.Fprintf(os.Stderr, "flowctl: processed=%d emitted=%d dropped_nonnumeric=%d dropped_missing=%d dropped_late=%d\n",
		len(recs), len(out), ctx.Counters.DroppedNonNumeric, ctx.Counters.DroppedMissing, ctx.Counters.DroppedLate)
	return nil
}
GO

# ---------- cmd main ----------
cat > "$APP/cmd/flowctl/main.go" <<'GO'
package main

import (
	"fmt"
	"os"

	"example.com/flowctl/internal/config"
	"example.com/flowctl/internal/pipeline"
)

func main() {
	if len(os.Args) < 2 {
		fatal("missing subcommand")
	}
	switch os.Args[1] {
	case "run":
		runCmd(os.Args[2:])
	default:
		fatal(fmt.Sprintf("unknown subcommand: %s", os.Args[1]))
	}
}

func runCmd(args []string) {
	var cfgPath string
	strict := false
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch a {
		case "--config", "-c":
			if i+1 >= len(args) {
				fatal("--config requires a value")
			}
			cfgPath = args[i+1]
			i++
		case "--strict":
			strict = true
		default:
			if len(a) > 9 && a[:9] == "--config=" {
				cfgPath = a[9:]
				continue
			}
			fatal(fmt.Sprintf("unknown argument: %s", a))
		}
	}
	if cfgPath == "" {
		fatal("missing --config")
	}
	cfg, err := config.Load(cfgPath)
	if err != nil {
		fatal(err.Error())
	}
	p := &pipeline.Pipeline{Cfg: cfg, Strict: strict}
	if err := p.Run(); err != nil {
		fatal(err.Error())
	}
}

func fatal(msg string) {
	fmt.Fprintf(os.Stderr, "flowctl: %s\n", msg)
	os.Exit(1)
}
GO

cat > "$APP/go.mod" <<'GO'
module example.com/flowctl

go 1.22
GO

cd "$APP"
go build -o /app/flowctl ./cmd/flowctl