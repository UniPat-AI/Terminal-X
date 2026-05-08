#!/bin/bash
set -euo pipefail

cd /app

# Round 5 extends Round 4 with two new flags:
#   --ingest-id <string>         (validated label for this run)
#   --out-parquet-manifest <path> (writes a JSON manifest describing the run)
#
# When both flags are off, the binary's --output/--rejects/--state-out/
# --audit-log/--audit-log-digest bytes are identical to Round 4.
#
# fx.go and state.go are unchanged from Round 4. Only ingest.go is modified:
#   - Parse --ingest-id with strict validation.
#   - Parse --out-parquet-manifest with parent-dir existence check.
#   - Track per-shard events_total/events_accepted while running.
#   - Track min_ts/max_ts of accepted events.
#   - Count total accepted/rejected events.
#   - After all other outputs are finalized, compute sha256/bytes for each
#     output file and write the manifest with .tmp+rename atomic semantics.

rm -f internal/pipeline/exports.go

# -----------------------------------------------------------------------------
# fx.go — unchanged from Round 4.
# -----------------------------------------------------------------------------
cat > internal/pipeline/fx.go <<'EOF'
package pipeline

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"regexp"
	"sort"
	"time"
)

type fxFile struct {
	Base *string                               `json:"base"`
	Days map[string]map[string]json.RawMessage `json:"days"`
}

type fxTable struct {
	Days           map[string]map[string]float64
	Known          map[string]bool
	DaysByCurrency map[string][]string
}

var dateRe = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)

func loadFX(path string) (*fxTable, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, newUsageError(fmt.Sprintf("cannot read rates file: %v", err))
	}
	var raw fxFile
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if err := dec.Decode(&raw); err != nil {
		return nil, newUsageError(fmt.Sprintf("rates file is not valid json: %v", err))
	}
	if raw.Base == nil || *raw.Base != "USD" {
		return nil, newUsageError("fx base must be USD")
	}
	if raw.Days == nil || len(raw.Days) == 0 {
		return nil, newUsageError("fx days invalid")
	}
	for d := range raw.Days {
		if !dateRe.MatchString(d) {
			return nil, newUsageError("fx days invalid")
		}
	}
	t := &fxTable{Days: map[string]map[string]float64{}, Known: map[string]bool{}, DaysByCurrency: map[string][]string{}}
	for d, m := range raw.Days {
		usdRaw, ok := m["USD"]
		if !ok {
			return nil, newUsageError("fx rates must include USD=1.0")
		}
		var usdNum json.Number
		if err := json.Unmarshal(usdRaw, &usdNum); err != nil {
			return nil, newUsageError("fx rates must include USD=1.0")
		}
		usdF, err := usdNum.Float64()
		if err != nil || usdF != 1.0 {
			return nil, newUsageError("fx rates must include USD=1.0")
		}
		day := map[string]float64{}
		for code, rr := range m {
			var num json.Number
			if err := json.Unmarshal(rr, &num); err != nil {
				return nil, newUsageError("fx rate is not a number")
			}
			f, err := num.Float64()
			if err != nil {
				f = math.NaN()
			}
			day[code] = f
			t.Known[code] = true
		}
		t.Days[d] = day
	}
	for d, m := range t.Days {
		for code := range m {
			t.DaysByCurrency[code] = append(t.DaysByCurrency[code], d)
		}
	}
	for c := range t.DaysByCurrency {
		sort.Strings(t.DaysByCurrency[c])
	}
	return t, nil
}

func dayEpoch(d string) int64 {
	t, err := time.Parse("2006-01-02", d)
	if err != nil {
		return 0
	}
	return t.Unix()
}

func (t *fxTable) ResolveFallback(eventDate, currency string, maxStalenessSeconds int) (float64, int, bool) {
	days := t.DaysByCurrency[currency]
	if len(days) == 0 {
		return 0, 0, false
	}
	evEpoch := dayEpoch(eventDate)
	var best string
	var bestAbs int64 = -1
	for _, d := range days {
		if d == eventDate {
			continue
		}
		diff := dayEpoch(d) - evEpoch
		abs := diff
		if abs < 0 {
			abs = -abs
		}
		if abs > int64(maxStalenessSeconds) {
			continue
		}
		if bestAbs < 0 || abs < bestAbs {
			bestAbs = abs
			best = d
			continue
		}
		if abs == bestAbs {
			if d < best {
				best = d
			}
		}
	}
	if best == "" {
		return 0, 0, false
	}
	diffSec := dayEpoch(best) - evEpoch
	daysDiff := int(diffSec / 86400)
	r := t.Days[best][currency]
	return r, daysDiff, true
}

func (t *fxTable) Rate(date, currency string) (float64, bool) {
	day, ok := t.Days[date]
	if !ok {
		return 0, false
	}
	r, ok := day[currency]
	return r, ok
}

func (t *fxTable) HasCurrency(currency string) bool {
	return t.Known[currency]
}

func rateIsBad(r float64) bool {
	if math.IsNaN(r) {
		return true
	}
	if math.IsInf(r, 0) {
		return true
	}
	if r <= 0 {
		return true
	}
	return false
}
EOF

# -----------------------------------------------------------------------------
# state.go — unchanged from Round 4.
# -----------------------------------------------------------------------------
cat > internal/pipeline/state.go <<'EOF'
package pipeline

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
)

type statePendingPurchase struct {
	ID        string  `json:"id"`
	TS        string  `json:"ts"`
	User      string  `json:"user"`
	USD       float64 `json:"usd"`
	OriginRun int     `json:"origin_run"`
}

type stateOpenSession struct {
	User         string `json:"user"`
	LastTS       string `json:"last_ts"`
	SessionIndex int    `json:"session_index"`
	StartTS      string `json:"start_ts"`
}

type stateFile struct {
	Version          int                    `json:"version"`
	Watermark        stateWatermark         `json:"watermark"`
	SeenIDs          []string               `json:"seen_ids"`
	PendingPurchases []statePendingPurchase `json:"pending_purchases"`
	OpenSessions     []stateOpenSession     `json:"open_sessions"`
	RunIndex         int                    `json:"run_index"`
}

type stateWatermark struct {
	HasMax bool   `json:"has_max"`
	MaxTS  string `json:"max_ts"`
}

type rawStateWatermark struct {
	HasMax bool             `json:"has_max"`
	MaxTS  *json.RawMessage `json:"max_ts"`
}

type rawState struct {
	Version          int                    `json:"version"`
	Watermark        rawStateWatermark      `json:"watermark"`
	SeenIDs          []string               `json:"seen_ids"`
	PendingPurchases []statePendingPurchase `json:"pending_purchases"`
	OpenSessions     []stateOpenSession     `json:"open_sessions"`
	RunIndex         int                    `json:"run_index"`
}

func loadState(path string) (*stateFile, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	var r rawState
	if err := json.Unmarshal(data, &r); err != nil {
		return nil, fmt.Errorf("state parse: %w", err)
	}
	if r.Version != 1 {
		return nil, newUsageError("state version unsupported")
	}
	s := &stateFile{
		Version:          r.Version,
		SeenIDs:          r.SeenIDs,
		PendingPurchases: r.PendingPurchases,
		OpenSessions:     r.OpenSessions,
		RunIndex:         r.RunIndex,
	}
	s.Watermark.HasMax = r.Watermark.HasMax
	if r.Watermark.MaxTS != nil {
		raw := strings.TrimSpace(string(*r.Watermark.MaxTS))
		if raw == "null" {
			s.Watermark.MaxTS = ""
		} else {
			var ts string
			if err := json.Unmarshal(*r.Watermark.MaxTS, &ts); err != nil {
				return nil, fmt.Errorf("state max_ts: %w", err)
			}
			s.Watermark.MaxTS = ts
		}
	}
	return s, nil
}

func writeState(path string, s *stateFile) error {
	buf := &strings.Builder{}
	buf.WriteString("{\n")
	fmt.Fprintf(buf, "  \"version\": %d,\n", s.Version)
	buf.WriteString("  \"watermark\": {\n")
	if s.Watermark.HasMax {
		buf.WriteString("    \"has_max\": true,\n")
		fmt.Fprintf(buf, "    \"max_ts\": \"%s\"\n", s.Watermark.MaxTS)
	} else {
		buf.WriteString("    \"has_max\": false,\n")
		buf.WriteString("    \"max_ts\": null\n")
	}
	buf.WriteString("  },\n")

	ids := append([]string{}, s.SeenIDs...)
	sort.Strings(ids)
	uniq := ids[:0]
	for i, id := range ids {
		if i == 0 || id != ids[i-1] {
			uniq = append(uniq, id)
		}
	}
	if len(uniq) == 0 {
		buf.WriteString("  \"seen_ids\": [],\n")
	} else {
		buf.WriteString("  \"seen_ids\": [\n")
		for i, id := range uniq {
			comma := ","
			if i == len(uniq)-1 {
				comma = ""
			}
			fmt.Fprintf(buf, "    \"%s\"%s\n", id, comma)
		}
		buf.WriteString("  ],\n")
	}

	pp := append([]statePendingPurchase{}, s.PendingPurchases...)
	sort.Slice(pp, func(i, j int) bool {
		if pp[i].TS != pp[j].TS {
			return pp[i].TS < pp[j].TS
		}
		return pp[i].ID < pp[j].ID
	})
	if len(pp) == 0 {
		buf.WriteString("  \"pending_purchases\": [],\n")
	} else {
		buf.WriteString("  \"pending_purchases\": [\n")
		for i, p := range pp {
			buf.WriteString("    {\n")
			fmt.Fprintf(buf, "      \"id\": \"%s\",\n", p.ID)
			fmt.Fprintf(buf, "      \"ts\": \"%s\",\n", p.TS)
			fmt.Fprintf(buf, "      \"user\": \"%s\",\n", p.User)
			fmt.Fprintf(buf, "      \"usd\": %s,\n", formatMoney(p.USD))
			fmt.Fprintf(buf, "      \"origin_run\": %d\n", p.OriginRun)
			if i == len(pp)-1 {
				buf.WriteString("    }\n")
			} else {
				buf.WriteString("    },\n")
			}
		}
		buf.WriteString("  ],\n")
	}

	osList := append([]stateOpenSession{}, s.OpenSessions...)
	sort.Slice(osList, func(i, j int) bool {
		return osList[i].User < osList[j].User
	})
	if len(osList) == 0 {
		buf.WriteString("  \"open_sessions\": [],\n")
	} else {
		buf.WriteString("  \"open_sessions\": [\n")
		for i, e := range osList {
			buf.WriteString("    {\n")
			fmt.Fprintf(buf, "      \"user\": \"%s\",\n", e.User)
			fmt.Fprintf(buf, "      \"last_ts\": \"%s\",\n", e.LastTS)
			fmt.Fprintf(buf, "      \"session_index\": %d,\n", e.SessionIndex)
			fmt.Fprintf(buf, "      \"start_ts\": \"%s\"\n", e.StartTS)
			if i == len(osList)-1 {
				buf.WriteString("    }\n")
			} else {
				buf.WriteString("    },\n")
			}
		}
		buf.WriteString("  ],\n")
	}

	fmt.Fprintf(buf, "  \"run_index\": %d\n", s.RunIndex)
	buf.WriteString("}\n")

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
EOF

# -----------------------------------------------------------------------------
# ingest.go — Round 5: adds --ingest-id and --out-parquet-manifest.
# -----------------------------------------------------------------------------
cat > internal/pipeline/ingest.go <<'EOF'
package pipeline

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var isoDayRe = regexp.MustCompile(`^[0-9]{4}-[0-9]{2}-[0-9]{2}$`)

// ingestIDRe is the validation regex for --ingest-id (Round 5).
var ingestIDRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.:-]*$`)

func validateAndCanonicalizeRates(path string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", newUsageError(fmt.Sprintf("cannot read rates file: %v", err))
	}
	var top map[string]json.RawMessage
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if err := dec.Decode(&top); err != nil {
		return "", newUsageError(fmt.Sprintf("rates file is not valid json: %v", err))
	}
	baseRaw, ok := top["base"]
	if !ok {
		return "", newUsageError("ingest: rates.json: base required")
	}
	var baseStr string
	if err := json.Unmarshal(baseRaw, &baseStr); err != nil || baseStr == "" {
		return "", newUsageError("ingest: rates.json: base required")
	}
	daysRaw, ok := top["days"]
	if !ok {
		return "", newUsageError("fx days invalid")
	}
	var days map[string]map[string]json.RawMessage
	{
		d2 := json.NewDecoder(bytes.NewReader(daysRaw))
		d2.UseNumber()
		if err := d2.Decode(&days); err != nil {
			return "", newUsageError(fmt.Sprintf("rates file is not valid json: %v", err))
		}
	}
	if len(days) == 0 {
		return "", newUsageError("fx days invalid")
	}
	dayKeys := make([]string, 0, len(days))
	for k := range days {
		if !isoDayRe.MatchString(k) {
			return "", newUsageError(fmt.Sprintf("ingest: rates.json: invalid day key %s", k))
		}
		dayKeys = append(dayKeys, k)
	}
	sort.Strings(dayKeys)
	for _, d := range dayKeys {
		m := days[d]
		for cur, rr := range m {
			trimmed := strings.TrimLeft(string(rr), " \t\r\n")
			if len(trimmed) == 0 {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: non-numeric rate for %s/%s", d, cur))
			}
			c0 := trimmed[0]
			if !(c0 == '-' || c0 == '+' || (c0 >= '0' && c0 <= '9')) {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: non-numeric rate for %s/%s", d, cur))
			}
			var num json.Number
			if err := json.Unmarshal(rr, &num); err != nil {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: non-numeric rate for %s/%s", d, cur))
			}
			_ = num
		}
		if len(m) > 0 {
			br, ok := m[baseStr]
			if !ok {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: base currency %s must have rate 1.0 on day %s", baseStr, d))
			}
			var n json.Number
			if err := json.Unmarshal(br, &n); err != nil {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: base currency %s must have rate 1.0 on day %s", baseStr, d))
			}
			f, err := n.Float64()
			if err != nil || f != 1.0 {
				return "", newUsageError(fmt.Sprintf("ingest: rates.json: base currency %s must have rate 1.0 on day %s", baseStr, d))
			}
		}
	}
	buf := &strings.Builder{}
	fmt.Fprintf(buf, "base=%s\n", baseStr)
	for _, d := range dayKeys {
		m := days[d]
		curs := make([]string, 0, len(m))
		for c := range m {
			curs = append(curs, c)
		}
		sort.Strings(curs)
		for _, c := range curs {
			var n json.Number
			_ = json.Unmarshal(m[c], &n)
			f, _ := n.Float64()
			fmt.Fprintf(buf, "%s:%s=%s\n", d, c, strconv.FormatFloat(f, 'f', -1, 64))
		}
	}
	sum := sha256.Sum256([]byte(buf.String()))
	return hex.EncodeToString(sum[:]), nil
}

var validTypes = map[string]bool{
	"purchase":   true,
	"refund":     true,
	"chargeback": true,
	"signup":     true,
	"login":      true,
}

var tsRe = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$`)

type rawEvent struct {
	V           *int             `json:"v"`
	ID          string           `json:"id"`
	TS          string           `json:"ts"`
	Type        *string          `json:"type"`
	EventType   *string          `json:"event_type"`
	UserID      *string          `json:"user_id"`
	Actor       *string          `json:"actor"`
	Amount      *json.RawMessage `json:"amount"`
	AmountCents *json.RawMessage `json:"amount_cents"`
	Currency    *string          `json:"currency"`
	RefID       *string          `json:"ref_id"`
}

type inLine struct {
	raw       string
	shard     string
	lineIdx   int
	mergedIdx int
}

type event struct {
	ID             string
	TS             string
	Type           string
	User           string
	USDAmount      float64
	HasAmount      bool
	RefID          string
	raw            string
	mergedIdx      int
	shard          string
	lineIdx        int
	FXFallbackDays int
}

type rejectItem struct {
	raw       string
	mergedIdx int
	bucket    int
}

type sessionInfo struct {
	indices            []int
	starts             []string
	extended           bool
	lastTS             string
	lastSessionIndex   int
	lastSessionStartTS string
}

type auditRec struct {
	mergedIdx      int
	hasID          bool
	id             string
	hasTS          bool
	ts             string
	hasType        bool
	typ            string
	shard          string
	line           int
	bucket         string
	usd            float64
	sessionIndex   int
	resolvedKind   int
	fxFallbackDays int
	emitFallback   bool
	reasonCode     string
	cutoff         string
	dupReason      string
	refID          string
}

// shardStat tracks per-shard manifest statistics.
type shardStat struct {
	name            string
	eventsTotal     int
	eventsAccepted  int
}

func RunIngest(args []string) error {
	fs := flag.NewFlagSet("ingest", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	inputDir := fs.String("input-dir", "", "")
	rates := fs.String("rates", "", "")
	output := fs.String("output", "", "")
	rejects := fs.String("rejects", "", "")
	sessionGap := fs.Int("session-gap", 0, "")
	watermarkLag := fs.Int("watermark-lag", -1, "")
	stateIn := fs.String("state-in", "", "")
	stateOut := fs.String("state-out", "", "")
	pendingTTL := fs.Int("pending-ttl", 0, "")
	maxOpenSessions := fs.Int("max-open-sessions", 0, "")
	auditLog := fs.String("audit-log", "", "")
	auditLogDigest := fs.String("audit-log-digest", "", "")
	ratesStrict := fs.Bool("rates-strict", false, "")
	ratesMaxStaleness := fs.Int("rates-max-staleness", 0, "")
	// Round 5 additions.
	ingestID := fs.String("ingest-id", "", "")
	outManifest := fs.String("out-parquet-manifest", "", "")
	manifestSignature := fs.String("manifest-signature", "", "")
	ingestIDSet := false
	if err := fs.Parse(args); err != nil {
		return newUsageError(err.Error())
	}
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "ingest-id" {
			ingestIDSet = true
		}
	})
	if ingestIDSet {
		if !isValidIngestID(*ingestID) {
			return newUsageError("ingest: --ingest-id: invalid (must match ^[A-Za-z0-9][A-Za-z0-9_.:-]*$, 1..128 chars)")
		}
	}
	if *outManifest != "" {
		parent := filepath.Dir(*outManifest)
		if parent == "" {
			parent = "."
		}
		if st, err := os.Stat(parent); err != nil || !st.IsDir() {
			return newUsageError("ingest --out-parquet-manifest parent directory does not exist")
		}
	}
	if *manifestSignature != "" {
		if *outManifest == "" {
			return newUsageError("ingest: --manifest-signature requires --out-parquet-manifest")
		}
		parent := filepath.Dir(*manifestSignature)
		if parent == "" {
			parent = "."
		}
		if st, err := os.Stat(parent); err != nil || !st.IsDir() {
			return newUsageError("ingest --manifest-signature parent directory does not exist")
		}
	}
	if *ratesMaxStaleness < 0 {
		return newUsageError("ingest --rates-max-staleness must be a non-negative integer")
	}
	if *inputDir == "" || *rates == "" || *output == "" || *rejects == "" || *sessionGap <= 0 || *watermarkLag < 0 {
		return newUsageError("ingest requires --input-dir, --rates, --output, --rejects, --session-gap, --watermark-lag")
	}
	if *pendingTTL < 0 {
		return newUsageError("ingest --pending-ttl must be a non-negative integer")
	}
	if *maxOpenSessions < 0 {
		return newUsageError("ingest --max-open-sessions must be a non-negative integer")
	}
	if *auditLog != "" {
		parent := filepath.Dir(*auditLog)
		if parent == "" {
			parent = "."
		}
		if st, err := os.Stat(parent); err != nil || !st.IsDir() {
			return newUsageError("ingest --audit-log parent directory does not exist")
		}
	}
	if *auditLogDigest != "" {
		if *auditLog == "" {
			return newUsageError("ingest --audit-log-digest requires --audit-log")
		}
		parent := filepath.Dir(*auditLogDigest)
		if parent == "" {
			parent = "."
		}
		if st, err := os.Stat(parent); err != nil || !st.IsDir() {
			return newUsageError("ingest --audit-log-digest parent directory does not exist")
		}
	}

	var priorState *stateFile
	if *stateIn != "" {
		s, err := loadState(*stateIn)
		if err != nil {
			return err
		}
		priorState = s
	}

	carryInPending := 0
	if priorState != nil {
		carryInPending = len(priorState.PendingPurchases)
	}

	var carriedOpenSessions []stateOpenSession
	if priorState != nil {
		carriedOpenSessions = priorState.OpenSessions
	}
	carriedByUser := map[string]stateOpenSession{}
	for _, c := range carriedOpenSessions {
		carriedByUser[c.User] = c
	}
	openSessionsCarriedCount := len(carriedOpenSessions)

	ttlDroppedCount := 0
	if priorState != nil && *pendingTTL > 0 && priorState.Watermark.HasMax {
		seededMax := parseTSEpoch(priorState.Watermark.MaxTS)
		cutoff := seededMax - int64(*pendingTTL)
		kept := priorState.PendingPurchases[:0]
		for _, p := range priorState.PendingPurchases {
			if parseTSEpoch(p.TS) < cutoff {
				ttlDroppedCount++
				continue
			}
			kept = append(kept, p)
		}
		priorState.PendingPurchases = kept
	}

	if *stateOut != "" {
		if existing, err := loadState(*stateOut); err == nil && existing != nil {
			threshold := 1
			if priorState != nil {
				threshold = priorState.RunIndex + 1
			}
			if existing.RunIndex >= threshold {
				return newUsageError("state-out target is not older than input state")
			}
		}
	}

	ratesDigest, err := validateAndCanonicalizeRates(*rates)
	if err != nil {
		return err
	}
	fx, err := loadFX(*rates)
	if err != nil {
		return err
	}

	entries, err := os.ReadDir(*inputDir)
	if err != nil {
		return newUsageError(fmt.Sprintf("cannot read input-dir: %v", err))
	}
	var shardNames []string
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		if !e.Type().IsRegular() {
			continue
		}
		if !strings.HasSuffix(e.Name(), ".ndjson") {
			continue
		}
		if strings.HasPrefix(e.Name(), ".") {
			continue
		}
		shardNames = append(shardNames, e.Name())
	}
	sort.Strings(shardNames)

	// Per-shard stats (Round 5): events_total is the count of non-blank lines;
	// events_accepted is filled in after the audit buckets are assigned.
	shardStats := map[string]*shardStat{}
	for _, name := range shardNames {
		shardStats[name] = &shardStat{name: name}
	}
	// shardByMergedIdx lets us attribute each event to its shard after the fact.
	shardByMergedIdx := map[int]string{}

	var all []inLine
	arrival := 0
	for _, name := range shardNames {
		f, err := os.Open(filepath.Join(*inputDir, name))
		if err != nil {
			return fmt.Errorf("open shard %s: %w", name, err)
		}
		scanner := bufio.NewScanner(f)
		scanner.Buffer(make([]byte, 0, 1024*1024), 16*1024*1024)
		idx := 0
		for scanner.Scan() {
			line := scanner.Text()
			if strings.TrimSpace(line) == "" {
				idx++
				continue
			}
			all = append(all, inLine{raw: line, shard: name, lineIdx: idx, mergedIdx: arrival})
			shardStats[name].eventsTotal++
			shardByMergedIdx[arrival] = name
			arrival++
			idx++
		}
		if err := scanner.Err(); err != nil {
			f.Close()
			return fmt.Errorf("read shard %s: %w", name, err)
		}
		f.Close()
	}

	var maxTSEpoch int64 = math.MinInt64
	haveMaxTS := false
	if priorState != nil && priorState.Watermark.HasMax {
		maxTSEpoch = parseTSEpoch(priorState.Watermark.MaxTS)
		haveMaxTS = true
	}
	lagSec := int64(*watermarkLag)

	seenFromState := map[string]bool{}
	if priorState != nil {
		for _, id := range priorState.SeenIDs {
			seenFromState[id] = true
		}
	}

	auditByMerged := map[int]*auditRec{}
	var auditOrder []int

	var rejectsList []rejectItem
	var validated []event
	crossRunDupCount := 0

	for _, l := range all {
		if !isJSONObject(l.raw) {
			continue
		}
		ar := &auditRec{
			mergedIdx: l.mergedIdx,
			shard:     l.shard,
			line:      l.lineIdx + 1,
		}
		fillAuditBase(ar, l.raw)
		auditByMerged[l.mergedIdx] = ar
		auditOrder = append(auditOrder, l.mergedIdx)
	}

	for _, l := range all {
		ar := auditByMerged[l.mergedIdx]
		ev, ok := parseEvent(l.raw, fx, *ratesStrict, *ratesMaxStaleness)
		if !ok {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 1})
			if ar != nil {
				ar.bucket = "invalid"
				ar.reasonCode = classifyInvalidReason(l.raw, fx, *ratesStrict, *ratesMaxStaleness)
			}
			continue
		}
		ev.mergedIdx = l.mergedIdx
		ev.shard = l.shard
		ev.lineIdx = l.lineIdx
		evEpoch := parseTSEpoch(ev.TS)
		if haveMaxTS && evEpoch < maxTSEpoch-lagSec {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 2})
			if ar != nil {
				ar.bucket = "late"
				ar.cutoff = time.Unix(maxTSEpoch-lagSec, 0).UTC().Format("2006-01-02T15:04:05Z")
			}
			continue
		}
		if seenFromState[ev.ID] {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 3})
			crossRunDupCount++
			if ar != nil {
				ar.bucket = "duplicate"
				ar.dupReason = "cross_run"
			}
			continue
		}
		if !haveMaxTS || evEpoch > maxTSEpoch {
			maxTSEpoch = evEpoch
			haveMaxTS = true
		}
		validated = append(validated, ev)
	}

	bestIdx := map[string]int{}
	for i, ev := range validated {
		cur, ok := bestIdx[ev.ID]
		if !ok {
			bestIdx[ev.ID] = i
			continue
		}
		if ev.TS > validated[cur].TS {
			bestIdx[ev.ID] = i
		} else if ev.TS == validated[cur].TS && ev.mergedIdx < validated[cur].mergedIdx {
			bestIdx[ev.ID] = i
		}
	}
	kept := make([]bool, len(validated))
	for _, i := range bestIdx {
		kept[i] = true
	}
	var dedupLosers []rejectItem
	var survivors []event
	for i, ev := range validated {
		if kept[i] {
			survivors = append(survivors, ev)
		} else {
			dedupLosers = append(dedupLosers, rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 3})
			if ar := auditByMerged[ev.mergedIdx]; ar != nil {
				ar.bucket = "duplicate"
				ar.dupReason = "same_run"
			}
		}
	}

	sort.Slice(survivors, func(i, j int) bool { return survivors[i].mergedIdx < survivors[j].mergedIdx })

	purchaseByID := map[string]int{}
	chargedBack := map[string]bool{}
	for i, ev := range survivors {
		if ev.Type == "purchase" {
			purchaseByID[ev.ID] = i
		}
	}
	pendingByID := map[string]statePendingPurchase{}
	pendingRetired := map[string]bool{}
	if priorState != nil {
		for _, p := range priorState.PendingPurchases {
			pendingByID[p.ID] = p
		}
	}

	kept2 := make([]bool, len(survivors))
	for i := range kept2 {
		kept2[i] = true
	}
	negations := map[int]float64{}
	cbResolvedAgainst := map[int]int{}
	var cbLosers []rejectItem
	for i, ev := range survivors {
		if ev.Type != "chargeback" {
			continue
		}
		pIdx, okCurrent := purchaseByID[ev.RefID]
		if okCurrent && pIdx < i && !chargedBack[ev.RefID] {
			chargedBack[ev.RefID] = true
			negations[pIdx] = survivors[pIdx].USDAmount
			cbResolvedAgainst[i] = 1
			continue
		}
		if _, okPending := pendingByID[ev.RefID]; okPending && !pendingRetired[ev.RefID] {
			pendingRetired[ev.RefID] = true
			cbResolvedAgainst[i] = 2
			continue
		}
		kept2[i] = false
		cbLosers = append(cbLosers, rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 4})
		if ar := auditByMerged[ev.mergedIdx]; ar != nil {
			ar.bucket = "unresolved_chargeback"
			ar.refID = ev.RefID
		}
	}
	final := make([]event, 0, len(survivors))
	for i, ev := range survivors {
		if kept2[i] {
			final = append(final, ev)
		}
	}

	var b1, b2, b3FromState []rejectItem
	for _, r := range rejectsList {
		switch r.bucket {
		case 1:
			b1 = append(b1, r)
		case 2:
			b2 = append(b2, r)
		case 3:
			b3FromState = append(b3FromState, r)
		}
	}
	sort.Slice(b1, func(i, j int) bool { return b1[i].mergedIdx < b1[j].mergedIdx })
	sort.Slice(b2, func(i, j int) bool { return b2[i].mergedIdx < b2[j].mergedIdx })
	allDedup := append([]rejectItem{}, b3FromState...)
	allDedup = append(allDedup, dedupLosers...)
	sort.Slice(allDedup, func(i, j int) bool { return allDedup[i].mergedIdx < allDedup[j].mergedIdx })
	sort.Slice(cbLosers, func(i, j int) bool { return cbLosers[i].mergedIdx < cbLosers[j].mergedIdx })

	allRejects := make([]rejectItem, 0)
	allRejects = append(allRejects, b1...)
	allRejects = append(allRejects, b2...)
	allRejects = append(allRejects, allDedup...)
	allRejects = append(allRejects, cbLosers...)

	anomalyCounts := [4]int{len(b1), len(b2), len(allDedup), len(cbLosers)}

	nextRunIndex := 1
	if priorState != nil {
		nextRunIndex = priorState.RunIndex + 1
	}

	carryOutPending := 0
	if priorState != nil {
		for _, p := range priorState.PendingPurchases {
			if pendingRetired[p.ID] {
				continue
			}
			carryOutPending++
		}
	}
	for _, ev := range final {
		if ev.Type != "purchase" {
			continue
		}
		if chargedBack[ev.ID] {
			continue
		}
		carryOutPending++
	}
	retiredThisRun := 0
	for _, v := range pendingRetired {
		if v {
			retiredThisRun++
		}
	}

	userEvents := map[string][]event{}
	for _, ev := range final {
		userEvents[ev.User] = append(userEvents[ev.User], ev)
	}
	eventSessionIdx := map[int]int{}
	sessionsByUser := map[string]*sessionInfo{}
	openSessionsExtendedCount := 0
	for u, evs := range userEvents {
		sort.Slice(evs, func(i, j int) bool {
			if evs[i].TS != evs[j].TS {
				return evs[i].TS < evs[j].TS
			}
			return evs[i].mergedIdx < evs[j].mergedIdx
		})
		userEvents[u] = evs
		startIdx := 1
		extended := false
		if c, ok := carriedByUser[u]; ok {
			firstEpoch := parseTSEpoch(evs[0].TS)
			carriedEpoch := parseTSEpoch(c.LastTS)
			diff := firstEpoch - carriedEpoch
			if diff >= 0 && diff <= int64(*sessionGap) {
				startIdx = c.SessionIndex
				extended = true
				openSessionsExtendedCount++
			} else {
				startIdx = c.SessionIndex + 1
			}
		}
		curIdx := startIdx
		info := &sessionInfo{extended: extended}
		info.indices = append(info.indices, curIdx)
		info.starts = append(info.starts, evs[0].TS)
		eventSessionIdx[evs[0].mergedIdx] = curIdx
		for i := 1; i < len(evs); i++ {
			prev := parseTSEpoch(evs[i-1].TS)
			cur := parseTSEpoch(evs[i].TS)
			if cur-prev > int64(*sessionGap) {
				curIdx++
				info.indices = append(info.indices, curIdx)
				info.starts = append(info.starts, evs[i].TS)
			}
			eventSessionIdx[evs[i].mergedIdx] = curIdx
		}
		info.lastTS = evs[len(evs)-1].TS
		info.lastSessionIndex = info.indices[len(info.indices)-1]
		info.lastSessionStartTS = info.starts[len(info.starts)-1]
		sessionsByUser[u] = info
	}

	inFinal := make([]bool, len(survivors))
	for i := range survivors {
		if kept2[i] {
			inFinal[i] = true
		}
	}
	for i, ev := range survivors {
		if !inFinal[i] {
			continue
		}
		ar := auditByMerged[ev.mergedIdx]
		if ar == nil {
			continue
		}
		ar.bucket = "accepted"
		switch ev.Type {
		case "purchase", "refund":
			ar.usd = ev.USDAmount
			ar.fxFallbackDays = ev.FXFallbackDays
			ar.emitFallback = true
		default:
			ar.usd = 0
		}
		ar.sessionIndex = eventSessionIdx[ev.mergedIdx]
		if ev.Type == "chargeback" {
			kind := cbResolvedAgainst[i]
			ar.resolvedKind = kind
		} else {
			ar.resolvedKind = 0
		}
	}

	// Round 5: tally accepted events per shard and min/max accepted TS.
	var minAcceptedTS, maxAcceptedTS string
	acceptedCount := 0
	for _, ar := range auditByMerged {
		if ar == nil || ar.bucket != "accepted" {
			continue
		}
		acceptedCount++
		if sn, ok := shardByMergedIdx[ar.mergedIdx]; ok {
			if s := shardStats[sn]; s != nil {
				s.eventsAccepted++
			}
		}
		if ar.hasTS {
			if minAcceptedTS == "" || ar.ts < minAcceptedTS {
				minAcceptedTS = ar.ts
			}
			if ar.ts > maxAcceptedTS {
				maxAcceptedTS = ar.ts
			}
		}
	}
	// Events that never entered auditByMerged (non-JSON lines) are also counted
	// as rejected. anomalyCounts[0] already covers them because non-JSON lines
	// end up in bucket 1 via the rejectsList path when parseEvent fails;
	// however, lines that are not JSON objects skip that path entirely. Those
	// lines still contribute to events_total per shard but have no audit record.
	// For manifest purposes we count them via the shard events_total minus
	// accepted sum => events_rejected_total.
	rejectedTotal := anomalyCounts[0] + anomalyCounts[1] + anomalyCounts[2] + anomalyCounts[3]

	var newOpenSessions []stateOpenSession
	for u, info := range sessionsByUser {
		startTS := info.lastSessionStartTS
		if info.extended && len(info.indices) == 1 {
			if c, ok := carriedByUser[u]; ok {
				startTS = c.StartTS
			}
		}
		newOpenSessions = append(newOpenSessions, stateOpenSession{
			User:         u,
			LastTS:       info.lastTS,
			SessionIndex: info.lastSessionIndex,
			StartTS:      startTS,
		})
	}
	sort.Slice(newOpenSessions, func(i, j int) bool {
		return newOpenSessions[i].User < newOpenSessions[j].User
	})

	openSessionsEvictedCount := 0
	if *maxOpenSessions > 0 && len(newOpenSessions) > *maxOpenSessions {
		byAge := append([]stateOpenSession{}, newOpenSessions...)
		sort.Slice(byAge, func(i, j int) bool {
			if byAge[i].LastTS != byAge[j].LastTS {
				return byAge[i].LastTS < byAge[j].LastTS
			}
			return byAge[i].User < byAge[j].User
		})
		evictN := len(byAge) - *maxOpenSessions
		evictedUsers := map[string]bool{}
		for i := 0; i < evictN; i++ {
			evictedUsers[byAge[i].User] = true
		}
		keptE := newOpenSessions[:0]
		for _, e := range newOpenSessions {
			if evictedUsers[e.User] {
				continue
			}
			keptE = append(keptE, e)
		}
		newOpenSessions = keptE
		sort.Slice(newOpenSessions, func(i, j int) bool {
			return newOpenSessions[i].User < newOpenSessions[j].User
		})
		openSessionsEvictedCount = evictN
	}

	var stats *summaryStateStats
	if *stateIn != "" || *stateOut != "" {
		stats = &summaryStateStats{
			CarryIn:              carryInPending,
			CarryOut:             carryOutPending,
			Retired:              retiredThisRun,
			TTLDropped:           ttlDroppedCount,
			CrossRunDupes:        crossRunDupCount,
			OpenSessionsCarried:  openSessionsCarriedCount,
			OpenSessionsExtended: openSessionsExtendedCount,
			OpenSessionsEvicted:  openSessionsEvictedCount,
			RunIndex:             nextRunIndex,
		}
	}

	if err := writeSummary(*output, final, survivors, negations, *sessionGap, anomalyCounts, stats, sessionsByUser, userEvents); err != nil {
		return err
	}
	if err := writeRejects(*rejects, allRejects); err != nil {
		return err
	}

	if *stateOut != "" {
		seenSet := map[string]bool{}
		if priorState != nil {
			for _, id := range priorState.SeenIDs {
				seenSet[id] = true
			}
		}
		for _, ev := range validated {
			seenSet[ev.ID] = true
		}
		for _, r := range b2 {
			var re rawEvent
			if err := json.Unmarshal([]byte(r.raw), &re); err == nil && re.ID != "" {
				seenSet[re.ID] = true
			}
		}
		ids := make([]string, 0, len(seenSet))
		for id := range seenSet {
			ids = append(ids, id)
		}
		sort.Strings(ids)

		var newPending []statePendingPurchase
		if priorState != nil {
			for _, p := range priorState.PendingPurchases {
				if pendingRetired[p.ID] {
					continue
				}
				newPending = append(newPending, p)
			}
		}
		for _, ev := range final {
			if ev.Type != "purchase" {
				continue
			}
			if chargedBack[ev.ID] {
				continue
			}
			newPending = append(newPending, statePendingPurchase{
				ID:        ev.ID,
				TS:        ev.TS,
				User:      ev.User,
				USD:       ev.USDAmount,
				OriginRun: nextRunIndex,
			})
		}
		sort.Slice(newPending, func(i, j int) bool {
			if newPending[i].TS != newPending[j].TS {
				return newPending[i].TS < newPending[j].TS
			}
			return newPending[i].ID < newPending[j].ID
		})

		var wm stateWatermark
		if haveMaxTS {
			wm.HasMax = true
			wm.MaxTS = time.Unix(maxTSEpoch, 0).UTC().Format("2006-01-02T15:04:05Z")
		} else {
			wm.HasMax = false
		}

		s := &stateFile{
			Version:          1,
			Watermark:        wm,
			SeenIDs:          ids,
			PendingPurchases: newPending,
			OpenSessions:     newOpenSessions,
			RunIndex:         nextRunIndex,
		}
		if err := writeState(*stateOut, s); err != nil {
			return err
		}
	}

	if *auditLog != "" {
		sort.Ints(auditOrder)
		records := make([]*auditRec, 0, len(auditOrder))
		for _, m := range auditOrder {
			if ar := auditByMerged[m]; ar != nil && ar.bucket != "" {
				records = append(records, ar)
			}
		}
		if err := writeAuditLog(*auditLog, records); err != nil {
			return err
		}
		if *auditLogDigest != "" {
			if err := writeAuditDigest(*auditLogDigest, *auditLog, records, ratesDigest); err != nil {
				return err
			}
		}
	}

	// Round 5: write the ingest manifest AFTER all other outputs are finalized.
	if *outManifest != "" {
		m := manifestInfo{
			ingestIDSet:    ingestIDSet,
			ingestID:       *ingestID,
			runIndex:       nextRunIndex,
			ratesDigest:    ratesDigest,
			inputDir:       *inputDir,
			shardNames:     shardNames,
			shardStats:     shardStats,
			summaryPath:    *output,
			rejectsPath:    *rejects,
			statePath:      *stateOut,
			auditPath:      *auditLog,
			digestPath:     *auditLogDigest,
			minAcceptedTS:  minAcceptedTS,
			maxAcceptedTS:  maxAcceptedTS,
			acceptedTotal:  acceptedCount,
			rejectedTotal:  rejectedTotal,
			bucketAccepted:             acceptedCount,
			bucketInvalid:              anomalyCounts[0],
			bucketLate:                 anomalyCounts[1],
			bucketDuplicate:            anomalyCounts[2],
			bucketUnresolvedChargeback: anomalyCounts[3],
		}
		if err := writeManifest(*outManifest, m); err != nil {
			return err
		}
		if *manifestSignature != "" {
			if err := writeManifestSignature(*manifestSignature, *outManifest, m.maxAcceptedTS); err != nil {
				return err
			}
		}
	}
	return nil
}

type summaryStateStats struct {
	CarryIn              int
	CarryOut             int
	Retired              int
	TTLDropped           int
	CrossRunDupes        int
	OpenSessionsCarried  int
	OpenSessionsExtended int
	OpenSessionsEvicted  int `json:"open_sessions_evicted"`
	RunIndex             int
}

// isValidIngestID enforces Round 5's --ingest-id constraints.
func isValidIngestID(s string) bool {
	if len(s) == 0 || len(s) > 128 {
		return false
	}
	return ingestIDRe.MatchString(s)
}

func extractTS(raw string) string {
	var x struct {
		TS string `json:"ts"`
	}
	dec := json.NewDecoder(strings.NewReader(raw))
	if err := dec.Decode(&x); err != nil {
		return ""
	}
	if !tsRe.MatchString(x.TS) {
		return ""
	}
	return x.TS
}

func parseTSEpoch(ts string) int64 {
	t, err := time.Parse("2006-01-02T15:04:05Z", ts)
	if err != nil {
		return 0
	}
	return t.Unix()
}

func isJSONObject(raw string) bool {
	var v json.RawMessage
	dec := json.NewDecoder(strings.NewReader(raw))
	if err := dec.Decode(&v); err != nil {
		return false
	}
	trim := strings.TrimLeft(string(v), " \t\r\n")
	if len(trim) == 0 || trim[0] != '{' {
		return false
	}
	var anything json.RawMessage
	if err := dec.Decode(&anything); err == nil {
		return false
	}
	return true
}

func fillAuditBase(ar *auditRec, raw string) {
	var m map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		return
	}
	if v, ok := m["id"]; ok {
		var s string
		if err := json.Unmarshal(v, &s); err == nil {
			ar.hasID = true
			ar.id = s
		}
	}
	if v, ok := m["ts"]; ok {
		var s string
		if err := json.Unmarshal(v, &s); err == nil {
			ar.hasTS = true
			ar.ts = s
		}
	}
	if v, ok := m["type"]; ok {
		var s string
		if err := json.Unmarshal(v, &s); err == nil {
			ar.hasType = true
			ar.typ = s
		}
	}
	if !ar.hasType {
		if v, ok := m["event_type"]; ok {
			var s string
			if err := json.Unmarshal(v, &s); err == nil {
				ar.hasType = true
				ar.typ = s
			}
		}
	}
}

func classifyInvalidReason(raw string, fx *fxTable, ratesStrict bool, ratesMaxStaleness int) string {
	var m map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		return "schema_version"
	}
	vRaw, ok := m["v"]
	if !ok {
		return "schema_version"
	}
	var vNum json.Number
	if err := json.Unmarshal(vRaw, &vNum); err != nil {
		return "schema_version"
	}
	vi, err := vNum.Int64()
	if err != nil {
		return "schema_version"
	}
	if vi != 1 && vi != 2 {
		return "schema_version"
	}
	idRaw, ok := m["id"]
	if !ok {
		return "missing_id"
	}
	var idStr string
	if err := json.Unmarshal(idRaw, &idStr); err != nil || idStr == "" {
		return "missing_id"
	}
	tsRaw, ok := m["ts"]
	if !ok {
		return "missing_ts"
	}
	var tsStr string
	if err := json.Unmarshal(tsRaw, &tsStr); err != nil {
		return "bad_ts"
	}
	if !tsRe.MatchString(tsStr) {
		return "bad_ts"
	}
	var typeField string
	if vi == 1 {
		typeField = "type"
	} else {
		typeField = "event_type"
	}
	tRaw, ok := m[typeField]
	if !ok {
		return "missing_type"
	}
	var tStr string
	if err := json.Unmarshal(tRaw, &tStr); err != nil {
		return "bad_type"
	}
	if !validTypes[tStr] {
		return "bad_type"
	}
	var userField string
	if vi == 1 {
		userField = "user_id"
	} else {
		userField = "actor"
	}
	uRaw, ok := m[userField]
	if !ok {
		return "missing_user"
	}
	var uStr string
	if err := json.Unmarshal(uRaw, &uStr); err != nil || uStr == "" {
		return "missing_user"
	}
	switch tStr {
	case "purchase", "refund":
		if vi == 1 {
			aRaw, ok := m["amount"]
			if !ok {
				return "missing_amount"
			}
			var n json.Number
			if err := json.Unmarshal(aRaw, &n); err != nil {
				return "missing_amount"
			}
			f, err := n.Float64()
			if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f <= 0 {
				return "missing_amount"
			}
		} else {
			aRaw, ok := m["amount_cents"]
			if !ok {
				return "missing_amount"
			}
			rawStr := strings.TrimSpace(string(aRaw))
			if strings.ContainsAny(rawStr, ".eE") {
				return "missing_amount"
			}
			var n json.Number
			if err := json.Unmarshal(aRaw, &n); err != nil {
				return "missing_amount"
			}
			i64, err := n.Int64()
			if err != nil || i64 <= 0 {
				return "missing_amount"
			}
		}
		cRaw, ok := m["currency"]
		if !ok {
			return "missing_currency"
		}
		var cStr string
		if err := json.Unmarshal(cRaw, &cStr); err != nil || cStr == "" {
			return "missing_currency"
		}
		date := tsStr[:10]
		if !fx.HasCurrency(cStr) {
			return "fx_unknown_currency"
		}
		r, ok := fx.Rate(date, cStr)
		if !ok {
			if ratesMaxStaleness > 0 {
				fr, _, fok := fx.ResolveFallback(date, cStr, ratesMaxStaleness)
				if fok {
					if rateIsBad(fr) {
						if ratesStrict {
							return "fx_bad_rate"
						}
						return "fx_no_rate_for_date"
					}
					return "schema_version"
				}
			}
			return "fx_no_rate_for_date"
		}
		if rateIsBad(r) {
			if ratesStrict {
				return "fx_bad_rate"
			}
			return "fx_no_rate_for_date"
		}
		return "schema_version"
	case "chargeback":
		rRaw, ok := m["ref_id"]
		if !ok {
			return "missing_ref_id"
		}
		var rStr string
		if err := json.Unmarshal(rRaw, &rStr); err != nil || rStr == "" {
			return "missing_ref_id"
		}
		return "schema_version"
	case "signup", "login":
		return "schema_version"
	}
	return "schema_version"
}

func parseEvent(line string, fx *fxTable, ratesStrict bool, ratesMaxStaleness int) (event, bool) {
	dec := json.NewDecoder(strings.NewReader(line))
	dec.UseNumber()
	var re rawEvent
	if err := dec.Decode(&re); err != nil {
		return event{}, false
	}
	if re.V == nil || (*re.V != 1 && *re.V != 2) {
		return event{}, false
	}
	if re.ID == "" || re.TS == "" {
		return event{}, false
	}
	if !tsRe.MatchString(re.TS) {
		return event{}, false
	}
	if *re.V == 1 {
		if re.EventType != nil || re.Actor != nil || re.AmountCents != nil {
			return event{}, false
		}
		if re.Type == nil || re.UserID == nil {
			return event{}, false
		}
		if !validTypes[*re.Type] || *re.UserID == "" {
			return event{}, false
		}
	} else {
		if re.Type != nil || re.UserID != nil || re.Amount != nil {
			return event{}, false
		}
		if re.EventType == nil || re.Actor == nil {
			return event{}, false
		}
		if !validTypes[*re.EventType] || *re.Actor == "" {
			return event{}, false
		}
	}

	var etype, user string
	if *re.V == 1 {
		etype = *re.Type
		user = *re.UserID
	} else {
		etype = *re.EventType
		user = *re.Actor
	}

	ev := event{ID: re.ID, TS: re.TS, Type: etype, User: user, raw: line}
	date := re.TS[:10]

	switch etype {
	case "purchase", "refund":
		if re.Currency == nil || re.RefID != nil {
			return event{}, false
		}
		if !fx.HasCurrency(*re.Currency) {
			return event{}, false
		}
		rate, ok := fx.Rate(date, *re.Currency)
		fallbackDays := 0
		if !ok {
			if ratesMaxStaleness > 0 {
				fr, fd, fok := fx.ResolveFallback(date, *re.Currency, ratesMaxStaleness)
				if fok {
					rate = fr
					fallbackDays = fd
					ok = true
				}
			}
			if !ok {
				return event{}, false
			}
		}
		if rateIsBad(rate) {
			return event{}, false
		}
		ev.FXFallbackDays = fallbackDays
		var usd float64
		if *re.V == 1 {
			if re.Amount == nil {
				return event{}, false
			}
			var n json.Number
			if err := json.Unmarshal(*re.Amount, &n); err != nil {
				return event{}, false
			}
			f, err := n.Float64()
			if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f <= 0 {
				return event{}, false
			}
			usd = f * rate
		} else {
			if re.AmountCents == nil {
				return event{}, false
			}
			raw := strings.TrimSpace(string(*re.AmountCents))
			if strings.ContainsAny(raw, ".eE") {
				return event{}, false
			}
			var n json.Number
			if err := json.Unmarshal(*re.AmountCents, &n); err != nil {
				return event{}, false
			}
			i64, err := n.Int64()
			if err != nil || i64 <= 0 {
				return event{}, false
			}
			usd = float64(i64) / 100.0 * rate
		}
		ev.USDAmount = usd
		ev.HasAmount = true
	case "chargeback":
		if re.Currency != nil || re.Amount != nil || re.AmountCents != nil {
			return event{}, false
		}
		if re.RefID == nil || *re.RefID == "" {
			return event{}, false
		}
		ev.RefID = *re.RefID
	case "signup", "login":
		if re.Currency != nil || re.Amount != nil || re.AmountCents != nil || re.RefID != nil {
			return event{}, false
		}
	}
	return ev, true
}

var typeOrder = []string{"chargeback", "login", "purchase", "refund", "signup"}

type hourBucket struct {
	Hour  string
	Count int
	Total float64
}

func writeSummary(path string, final []event, survivors []event, negations map[int]float64, sessionGap int, anomalies [4]int, stats *summaryStateStats, sessionsByUser map[string]*sessionInfo, userEvents map[string][]event) error {
	counts := map[string]int{}
	totals := map[string]float64{}
	users := map[string]bool{}
	buckets := map[string]*hourBucket{}
	var minTS, maxTS string
	for i, ev := range final {
		counts[ev.Type]++
		users[ev.User] = true
		hourKey := ev.TS[:13] + ":00:00Z"
		b, ok := buckets[hourKey]
		if !ok {
			b = &hourBucket{Hour: hourKey}
			buckets[hourKey] = b
		}
		b.Count++
		if ev.Type == "purchase" || ev.Type == "refund" {
			totals[ev.Type] += ev.USDAmount
			b.Total += ev.USDAmount
		}
		if i == 0 {
			minTS, maxTS = ev.TS, ev.TS
		} else {
			if ev.TS < minTS {
				minTS = ev.TS
			}
			if ev.TS > maxTS {
				maxTS = ev.TS
			}
		}
	}
	for sIdx, amt := range negations {
		p := survivors[sIdx]
		totals["purchase"] -= amt
		hourKey := p.TS[:13] + ":00:00Z"
		if b, ok := buckets[hourKey]; ok {
			b.Total -= amt
		}
	}

	buf := &strings.Builder{}
	buf.WriteString("{\n")
	fmt.Fprintf(buf, "  \"total_events\": %d,\n", len(final))
	fmt.Fprintf(buf, "  \"unique_users\": %d,\n", len(users))

	buf.WriteString("  \"by_type\": {\n")
	for i, t := range typeOrder {
		c := counts[t]
		var tot, avg float64
		if t == "purchase" || t == "refund" {
			tot = totals[t]
			if c > 0 {
				avg = tot / float64(c)
			}
		}
		comma := ","
		if i == len(typeOrder)-1 {
			comma = ""
		}
		fmt.Fprintf(buf, "    \"%s\": {\"count\": %d, \"total_usd\": %s, \"avg_usd\": %s}%s\n", t, c, formatMoney(tot), formatMoney(avg), comma)
	}
	buf.WriteString("  },\n")

	bhKeys := make([]string, 0, len(buckets))
	for k := range buckets {
		bhKeys = append(bhKeys, k)
	}
	sort.Strings(bhKeys)
	if len(bhKeys) == 0 {
		buf.WriteString("  \"by_hour\": [],\n")
	} else {
		buf.WriteString("  \"by_hour\": [\n")
		for i, k := range bhKeys {
			b := buckets[k]
			comma := ","
			if i == len(bhKeys)-1 {
				comma = ""
			}
			fmt.Fprintf(buf, "    {\"hour\": \"%s\", \"count\": %d, \"total_usd\": %s}%s\n", b.Hour, b.Count, formatMoney(b.Total), comma)
		}
		buf.WriteString("  ],\n")
	}

	userList := make([]string, 0, len(userEvents))
	for u := range userEvents {
		userList = append(userList, u)
	}
	sort.Strings(userList)

	type userSession struct {
		User     string
		Count    int
		First    string
		Last     string
		TotalUSD float64
	}
	var uss []userSession
	totalSessions := 0
	for _, u := range userList {
		evs := userEvents[u]
		info := sessionsByUser[u]
		sessions := len(info.indices)
		var tot float64
		for _, ev := range evs {
			if ev.Type == "purchase" || ev.Type == "refund" {
				tot += ev.USDAmount
			}
		}
		for sIdx, amt := range negations {
			if survivors[sIdx].User == u {
				tot -= amt
			}
		}
		uss = append(uss, userSession{
			User:     u,
			Count:    len(evs),
			First:    evs[0].TS,
			Last:     evs[len(evs)-1].TS,
			TotalUSD: tot,
		})
		totalSessions += sessions
	}

	buf.WriteString("  \"sessions\": {\n")
	fmt.Fprintf(buf, "    \"total\": %d,\n", totalSessions)
	if len(uss) == 0 {
		buf.WriteString("    \"by_user\": []\n")
	} else {
		buf.WriteString("    \"by_user\": [\n")
		for i, u := range uss {
			comma := ","
			if i == len(uss)-1 {
				comma = ""
			}
			fmt.Fprintf(buf, "      {\"user\": \"%s\", \"count\": %d, \"first_ts\": \"%s\", \"last_ts\": \"%s\", \"total_usd\": %s}%s\n", u.User, u.Count, u.First, u.Last, formatMoney(u.TotalUSD), comma)
		}
		buf.WriteString("    ]\n")
	}
	buf.WriteString("  },\n")

	buf.WriteString("  \"time_range\": {\n")
	if len(final) == 0 {
		buf.WriteString("    \"min\": null,\n")
		buf.WriteString("    \"max\": null\n")
	} else {
		fmt.Fprintf(buf, "    \"min\": \"%s\",\n", minTS)
		fmt.Fprintf(buf, "    \"max\": \"%s\"\n", maxTS)
	}
	buf.WriteString("  },\n")
	buf.WriteString("  \"anomalies\": {\n")
	fmt.Fprintf(buf, "    \"invalid\": %d,\n", anomalies[0])
	fmt.Fprintf(buf, "    \"late\": %d,\n", anomalies[1])
	fmt.Fprintf(buf, "    \"duplicate\": %d,\n", anomalies[2])
	fmt.Fprintf(buf, "    \"unresolved_chargeback\": %d\n", anomalies[3])
	if stats != nil {
		buf.WriteString("  },\n")
		buf.WriteString("  \"state_stats\": {\n")
		fmt.Fprintf(buf, "    \"carry_in_pending\": %d,\n", stats.CarryIn)
		fmt.Fprintf(buf, "    \"carry_out_pending\": %d,\n", stats.CarryOut)
		fmt.Fprintf(buf, "    \"retired_this_run\": %d,\n", stats.Retired)
		fmt.Fprintf(buf, "    \"ttl_dropped\": %d,\n", stats.TTLDropped)
		fmt.Fprintf(buf, "    \"cross_run_duplicates\": %d,\n", stats.CrossRunDupes)
		fmt.Fprintf(buf, "    \"open_sessions_carried\": %d,\n", stats.OpenSessionsCarried)
		fmt.Fprintf(buf, "    \"open_sessions_extended\": %d,\n", stats.OpenSessionsExtended)
		fmt.Fprintf(buf, "    \"open_sessions_evicted\": %d,\n", stats.OpenSessionsEvicted)
		fmt.Fprintf(buf, "    \"run_index\": %d\n", stats.RunIndex)
		buf.WriteString("  }\n")
	} else {
		buf.WriteString("  }\n")
	}
	buf.WriteString("}\n")

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func writeRejects(path string, items []rejectItem) error {
	var data []byte
	for _, it := range items {
		data = append(data, it.raw...)
		data = append(data, '\n')
	}
	return os.WriteFile(path, data, 0644)
}

func jsonEscape(s string) string {
	b := &strings.Builder{}
	for _, r := range s {
		switch r {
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
		case '\b':
			b.WriteString("\\b")
		case '\f':
			b.WriteString("\\f")
		default:
			if r < 0x20 {
				fmt.Fprintf(b, "\\u%04x", r)
			} else {
				b.WriteRune(r)
			}
		}
	}
	return b.String()
}

func auditStrOrNull(has bool, s string) string {
	if !has {
		return "null"
	}
	return "\"" + jsonEscape(s) + "\""
}

func writeAuditLog(path string, records []*auditRec) error {
	buf := &strings.Builder{}
	for _, ar := range records {
		buf.WriteString("{")
		buf.WriteString("\"id\": ")
		buf.WriteString(auditStrOrNull(ar.hasID, ar.id))
		buf.WriteString(", \"ts\": ")
		buf.WriteString(auditStrOrNull(ar.hasTS, ar.ts))
		buf.WriteString(", \"type\": ")
		buf.WriteString(auditStrOrNull(ar.hasType, ar.typ))
		fmt.Fprintf(buf, ", \"shard\": \"%s\"", jsonEscape(ar.shard))
		fmt.Fprintf(buf, ", \"line\": %d", ar.line)
		fmt.Fprintf(buf, ", \"bucket\": \"%s\"", ar.bucket)
		switch ar.bucket {
		case "accepted":
			fmt.Fprintf(buf, ", \"usd\": %s", formatMoney(ar.usd))
			fmt.Fprintf(buf, ", \"session_index\": %d", ar.sessionIndex)
			buf.WriteString(", \"resolved_against\": ")
			switch ar.resolvedKind {
			case 1:
				buf.WriteString("\"current_run\"")
			case 2:
				buf.WriteString("\"carry_over\"")
			default:
				buf.WriteString("null")
			}
			if ar.emitFallback {
				fmt.Fprintf(buf, ", \"fx_fallback_days\": %d", ar.fxFallbackDays)
			}
		case "invalid":
			fmt.Fprintf(buf, ", \"reason\": \"%s\"", ar.reasonCode)
		case "late":
			fmt.Fprintf(buf, ", \"cutoff\": \"%s\"", ar.cutoff)
		case "duplicate":
			fmt.Fprintf(buf, ", \"reason\": \"%s\"", ar.dupReason)
		case "unresolved_chargeback":
			fmt.Fprintf(buf, ", \"ref_id\": \"%s\"", jsonEscape(ar.refID))
		}
		buf.WriteString("}\n")
	}
	data := []byte(buf.String())
	if len(records) == 0 {
		data = nil
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func writeAuditDigest(digestPath, auditPath string, records []*auditRec, ratesDigest string) error {
	var accepted, invalid, late, duplicate, unresolved int
	invalidReasons := map[string]int{}
	var dupSame, dupCross int
	var raCurrent, raCarry, raNull int
	var fxTotalMon, fxExact, fxFallback, fxMaxAbs int
	for _, ar := range records {
		switch ar.bucket {
		case "accepted":
			accepted++
			switch ar.resolvedKind {
			case 1:
				raCurrent++
			case 2:
				raCarry++
			default:
				raNull++
			}
			if ar.emitFallback {
				fxTotalMon++
				if ar.fxFallbackDays == 0 {
					fxExact++
				} else {
					fxFallback++
					abs := ar.fxFallbackDays
					if abs < 0 {
						abs = -abs
					}
					if abs > fxMaxAbs {
						fxMaxAbs = abs
					}
				}
			}
		case "invalid":
			invalid++
			invalidReasons[ar.reasonCode]++
		case "late":
			late++
		case "duplicate":
			duplicate++
			switch ar.dupReason {
			case "same_run":
				dupSame++
			case "cross_run":
				dupCross++
			}
		case "unresolved_chargeback":
			unresolved++
		}
	}
	data, err := os.ReadFile(auditPath)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(data)
	shaHex := hex.EncodeToString(sum[:])

	buf := &strings.Builder{}
	buf.WriteString("{\n")
	fmt.Fprintf(buf, "  \"audit_log\": \"%s\",\n", jsonEscape(filepath.Base(auditPath)))
	fmt.Fprintf(buf, "  \"total_records\": %d,\n", len(records))
	buf.WriteString("  \"bucket_counts\": {\n")
	fmt.Fprintf(buf, "    \"accepted\": %d,\n", accepted)
	fmt.Fprintf(buf, "    \"invalid\": %d,\n", invalid)
	fmt.Fprintf(buf, "    \"late\": %d,\n", late)
	fmt.Fprintf(buf, "    \"duplicate\": %d,\n", duplicate)
	fmt.Fprintf(buf, "    \"unresolved_chargeback\": %d\n", unresolved)
	buf.WriteString("  },\n")

	if len(invalidReasons) == 0 {
		buf.WriteString("  \"invalid_reasons\": {},\n")
	} else {
		keys := make([]string, 0, len(invalidReasons))
		for k := range invalidReasons {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		buf.WriteString("  \"invalid_reasons\": {\n")
		for i, k := range keys {
			comma := ","
			if i == len(keys)-1 {
				comma = ""
			}
			fmt.Fprintf(buf, "    \"%s\": %d%s\n", jsonEscape(k), invalidReasons[k], comma)
		}
		buf.WriteString("  },\n")
	}

	buf.WriteString("  \"duplicate_reasons\": {\n")
	fmt.Fprintf(buf, "    \"same_run\": %d,\n", dupSame)
	fmt.Fprintf(buf, "    \"cross_run\": %d\n", dupCross)
	buf.WriteString("  },\n")

	buf.WriteString("  \"resolved_against\": {\n")
	fmt.Fprintf(buf, "    \"current_run\": %d,\n", raCurrent)
	fmt.Fprintf(buf, "    \"carry_over\": %d,\n", raCarry)
	fmt.Fprintf(buf, "    \"null\": %d\n", raNull)
	buf.WriteString("  },\n")

	buf.WriteString("  \"fx_fallback_stats\": {\n")
	fmt.Fprintf(buf, "    \"total_monetary\": %d,\n", fxTotalMon)
	fmt.Fprintf(buf, "    \"exact_day\": %d,\n", fxExact)
	fmt.Fprintf(buf, "    \"fallback\": %d,\n", fxFallback)
	fmt.Fprintf(buf, "    \"max_fallback_abs_days\": %d\n", fxMaxAbs)
	buf.WriteString("  },\n")

	fmt.Fprintf(buf, "  \"rates_digest\": \"%s\",\n", ratesDigest)
	fmt.Fprintf(buf, "  \"sha256\": \"%s\"\n", shaHex)
	buf.WriteString("}\n")

	tmp := digestPath + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		return err
	}
	return os.Rename(tmp, digestPath)
}

// ---------------------------------------------------------------------------
// Round 5: manifest writer.
// ---------------------------------------------------------------------------

type manifestInfo struct {
	ingestIDSet   bool
	ingestID      string
	runIndex      int
	ratesDigest   string
	inputDir      string
	shardNames    []string
	shardStats    map[string]*shardStat
	summaryPath   string
	rejectsPath   string
	statePath     string // "" if --state-out not set
	auditPath     string // "" if --audit-log not set
	digestPath    string // "" if --audit-log-digest not set
	minAcceptedTS string // "" if no accepted events
	maxAcceptedTS string // "" if no accepted events
	acceptedTotal int
	rejectedTotal int
	// Per-bucket totals for this run (current-run only), emitted inside
	// window.bucket_counts in ASCII-sorted key order.
	bucketAccepted             int
	bucketDuplicate            int
	bucketInvalid              int
	bucketLate                 int
	bucketUnresolvedChargeback int
}

// fileStat computes sha256 hex + size for a file on disk.
func fileStat(path string) (string, int64, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", 0, err
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]), int64(len(data)), nil
}

func writeManifest(path string, m manifestInfo) error {
	buf := &strings.Builder{}
	buf.WriteString("{\n")

	// schema_version — always the first key, fixed literal.
	buf.WriteString("  \"schema_version\": \"eventq.manifest/v1\",\n")

	// ingest_id
	if m.ingestIDSet {
		fmt.Fprintf(buf, "  \"ingest_id\": \"%s\",\n", jsonEscape(m.ingestID))
	} else {
		buf.WriteString("  \"ingest_id\": null,\n")
	}

	// run_index
	fmt.Fprintf(buf, "  \"run_index\": %d,\n", m.runIndex)

	// rates_digest — always present since --rates is required.
	fmt.Fprintf(buf, "  \"rates_digest\": \"%s\",\n", m.ratesDigest)

	// input_shards
	if len(m.shardNames) == 0 {
		buf.WriteString("  \"input_shards\": [],\n")
	} else {
		buf.WriteString("  \"input_shards\": [\n")
		// shardNames is already sorted ascending by basename.
		for i, name := range m.shardNames {
			shardPath := filepath.Join(m.inputDir, name)
			sh, sz, err := fileStat(shardPath)
			if err != nil {
				return err
			}
			st := m.shardStats[name]
			et, ea := 0, 0
			if st != nil {
				et = st.eventsTotal
				ea = st.eventsAccepted
			}
			comma := ","
			if i == len(m.shardNames)-1 {
				comma = ""
			}
			fmt.Fprintf(buf, "    {\"shard\": \"%s\", \"sha256\": \"%s\", \"bytes\": %d, \"events_total\": %d, \"events_accepted\": %d}%s\n",
				jsonEscape(name), sh, sz, et, ea, comma)
		}
		buf.WriteString("  ],\n")
	}

	// outputs
	buf.WriteString("  \"outputs\": {\n")

	// summary — always present.
	sumSha, sumSz, err := fileStat(m.summaryPath)
	if err != nil {
		return err
	}
	fmt.Fprintf(buf, "    \"summary\": {\"path\": \"%s\", \"sha256\": \"%s\", \"sha256_short\": \"%s\", \"bytes\": %d},\n",
		jsonEscape(filepath.Base(m.summaryPath)), sumSha, sumSha[:12], sumSz)

	// rejects — always present.
	rejSha, rejSz, err := fileStat(m.rejectsPath)
	if err != nil {
		return err
	}
	fmt.Fprintf(buf, "    \"rejects\": {\"path\": \"%s\", \"sha256\": \"%s\", \"sha256_short\": \"%s\", \"bytes\": %d},\n",
		jsonEscape(filepath.Base(m.rejectsPath)), rejSha, rejSha[:12], rejSz)

	// state — only if --state-out set.
	if m.statePath != "" {
		stSha, stSz, err := fileStat(m.statePath)
		if err != nil {
			return err
		}
		fmt.Fprintf(buf, "    \"state\": {\"path\": \"%s\", \"sha256\": \"%s\", \"sha256_short\": \"%s\", \"bytes\": %d},\n",
			jsonEscape(filepath.Base(m.statePath)), stSha, stSha[:12], stSz)
	} else {
		buf.WriteString("    \"state\": null,\n")
	}

	// audit_log
	if m.auditPath != "" {
		auSha, auSz, err := fileStat(m.auditPath)
		if err != nil {
			return err
		}
		fmt.Fprintf(buf, "    \"audit_log\": {\"path\": \"%s\", \"sha256\": \"%s\", \"sha256_short\": \"%s\", \"bytes\": %d},\n",
			jsonEscape(filepath.Base(m.auditPath)), auSha, auSha[:12], auSz)
	} else {
		buf.WriteString("    \"audit_log\": null,\n")
	}

	// audit_digest
	if m.digestPath != "" {
		dgSha, dgSz, err := fileStat(m.digestPath)
		if err != nil {
			return err
		}
		fmt.Fprintf(buf, "    \"audit_digest\": {\"path\": \"%s\", \"sha256\": \"%s\", \"sha256_short\": \"%s\", \"bytes\": %d}\n",
			jsonEscape(filepath.Base(m.digestPath)), dgSha, dgSha[:12], dgSz)
	} else {
		buf.WriteString("    \"audit_digest\": null\n")
	}
	buf.WriteString("  },\n")

	// window
	buf.WriteString("  \"window\": {\n")
	if m.minAcceptedTS == "" {
		buf.WriteString("    \"min_ts\": null,\n")
	} else {
		fmt.Fprintf(buf, "    \"min_ts\": \"%s\",\n", m.minAcceptedTS)
	}
	if m.maxAcceptedTS == "" {
		buf.WriteString("    \"max_ts\": null,\n")
	} else {
		fmt.Fprintf(buf, "    \"max_ts\": \"%s\",\n", m.maxAcceptedTS)
	}
	fmt.Fprintf(buf, "    \"events_accepted_total\": %d,\n", m.acceptedTotal)
	fmt.Fprintf(buf, "    \"events_rejected_total\": %d,\n", m.rejectedTotal)
	// Round 5 extension: per-bucket classification totals for this run, with
	// exactly the five keys in ASCII-sorted order (accepted, duplicate,
	// invalid, late, unresolved_chargeback). Always emitted, even on empty
	// input (all zeros).
	buf.WriteString("    \"bucket_counts\": {\n")
	fmt.Fprintf(buf, "      \"accepted\": %d,\n", m.bucketAccepted)
	fmt.Fprintf(buf, "      \"duplicate\": %d,\n", m.bucketDuplicate)
	fmt.Fprintf(buf, "      \"invalid\": %d,\n", m.bucketInvalid)
	fmt.Fprintf(buf, "      \"late\": %d,\n", m.bucketLate)
	fmt.Fprintf(buf, "      \"unresolved_chargeback\": %d\n", m.bucketUnresolvedChargeback)
	buf.WriteString("    }\n")
	buf.WriteString("  }\n")

	buf.WriteString("}\n")

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		// Best-effort cleanup of .tmp on failure.
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// writeManifestSignature emits the Round 5 --manifest-signature sidecar file.
// signedMaxTS is the manifest's window.max_ts (empty when the manifest has
// JSON null for max_ts); in that case the fallback literal is used so that
// signed_at_utc is fully deterministic and independent of wall-clock time.
func writeManifestSignature(path, manifestPath, signedMaxTS string) error {
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(data)
	shaHex := hex.EncodeToString(sum[:])
	sz := int64(len(data))
	signedAt := signedMaxTS
	if signedAt == "" {
		signedAt = "1970-01-01T00:00:00Z"
	}
	buf := &strings.Builder{}
	buf.WriteString("{\n")
	fmt.Fprintf(buf, "  \"manifest_path\": \"%s\",\n", jsonEscape(filepath.Base(manifestPath)))
	fmt.Fprintf(buf, "  \"manifest_sha256\": \"%s\",\n", shaHex)
	fmt.Fprintf(buf, "  \"manifest_bytes\": %d,\n", sz)
	fmt.Fprintf(buf, "  \"signed_at_utc\": \"%s\",\n", jsonEscape(signedAt))
	buf.WriteString("  \"tool_version\": \"eventq/0.5.0\"\n")
	buf.WriteString("}\n")

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}
EOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
