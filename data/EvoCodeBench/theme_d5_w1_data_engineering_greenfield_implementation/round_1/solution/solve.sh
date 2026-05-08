#!/bin/bash
set -euo pipefail

cd /app

cat > go.mod <<'EOF'
module eventq

go 1.22
EOF

mkdir -p cmd/eventq internal/pipeline

cat > cmd/eventq/main.go <<'EOF'
package main

import (
	"fmt"
	"os"

	"eventq/internal/pipeline"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: eventq <ingest|query> [flags]")
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "ingest":
		err = pipeline.RunIngest(os.Args[2:])
	case "query":
		err = pipeline.RunQuery(os.Args[2:])
	default:
		fmt.Fprintln(os.Stderr, "error: unknown subcommand:", os.Args[1])
		os.Exit(2)
	}
	if err != nil {
		if pipeline.IsUsageError(err) {
			fmt.Fprintln(os.Stderr, "error:", err)
			os.Exit(2)
		}
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}
EOF

cat > internal/pipeline/errors.go <<'EOF'
package pipeline

type usageError struct{ msg string }

func (e *usageError) Error() string { return e.msg }

func newUsageError(msg string) error { return &usageError{msg: msg} }

func IsUsageError(err error) bool {
	_, ok := err.(*usageError)
	return ok
}
EOF

cat > internal/pipeline/money.go <<'EOF'
package pipeline

import (
	"fmt"
	"math"
)

func formatMoney(v float64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	scaled := math.Floor(v*100 + 0.5)
	intPart := int64(scaled) / 100
	fracPart := int64(scaled) % 100
	s := fmt.Sprintf("%d.%02d", intPart, fracPart)
	if neg {
		s = "-" + s
	}
	return s
}
EOF

cat > internal/pipeline/fx.go <<'EOF'
package pipeline

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"regexp"
)

type fxFile struct {
	Base *string                               `json:"base"`
	Days map[string]map[string]json.RawMessage `json:"days"`
}

type fxTable struct {
	Days map[string]map[string]float64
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
	t := &fxTable{Days: map[string]map[string]float64{}}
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
				return nil, newUsageError("fx rates must be positive finite")
			}
			f, err := num.Float64()
			if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f <= 0 {
				return nil, newUsageError("fx rates must be positive finite")
			}
			day[code] = f
		}
		t.Days[d] = day
	}
	return t, nil
}

func (t *fxTable) Rate(date, currency string) (float64, bool) {
	day, ok := t.Days[date]
	if !ok {
		return 0, false
	}
	r, ok := day[currency]
	return r, ok
}
EOF

cat > internal/pipeline/ingest.go <<'EOF'
package pipeline

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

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
	ID        string
	TS        string
	Type      string
	User      string
	USDAmount float64
	HasAmount bool
	RefID     string
	raw       string
	mergedIdx int
}

type rejectItem struct {
	raw       string
	mergedIdx int
	bucket    int // 1=validation, 2=late, 3=dup, 4=chargeback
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
	if err := fs.Parse(args); err != nil {
		return newUsageError(err.Error())
	}
	if *inputDir == "" || *rates == "" || *output == "" || *rejects == "" || *sessionGap <= 0 || *watermarkLag < 0 {
		return newUsageError("ingest requires --input-dir, --rates, --output, --rejects, --session-gap, --watermark-lag")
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

	// Arrival stream: collect non-blank lines in (shard_name asc, line_index asc).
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
			arrival++
			idx++
		}
		if err := scanner.Err(); err != nil {
			f.Close()
			return fmt.Errorf("read shard %s: %w", name, err)
		}
		f.Close()
	}

	var rejectsList []rejectItem
	var validated []event
	var maxTSEpoch int64 = math.MinInt64
	haveMaxTS := false
	lagSec := int64(*watermarkLag)

	// Pass 1: parse+validate, then watermark filter, in arrival order.
	for _, l := range all {
		ev, ok := parseEvent(l.raw, fx)
		if !ok {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 1})
			continue
		}
		ev.mergedIdx = l.mergedIdx
		evEpoch := parseTSEpoch(ev.TS)
		if haveMaxTS && evEpoch < maxTSEpoch-lagSec {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 2})
			continue
		}
		if !haveMaxTS || evEpoch > maxTSEpoch {
			maxTSEpoch = evEpoch
			haveMaxTS = true
		}
		validated = append(validated, ev)
	}

	// Dedup by id. Keep largest ts; tie -> earliest mergedIdx.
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
		}
	}

	// Resolve chargebacks: walk survivors in merged-stream order (survivors currently sorted by mergedIdx because merged sort was stable; let's sort explicitly).
	sort.Slice(survivors, func(i, j int) bool { return survivors[i].mergedIdx < survivors[j].mergedIdx })

	purchaseByID := map[string]int{} // id -> index in survivors
	chargedBack := map[string]bool{} // purchase id -> already charged back
	for i, ev := range survivors {
		if ev.Type == "purchase" {
			purchaseByID[ev.ID] = i
		}
	}
	kept2 := make([]bool, len(survivors))
	for i := range kept2 {
		kept2[i] = true
	}
	negations := map[int]float64{} // purchase survivor idx -> negated amount
	var cbLosers []rejectItem
	for i, ev := range survivors {
		if ev.Type != "chargeback" {
			continue
		}
		pIdx, ok := purchaseByID[ev.RefID]
		if !ok || pIdx > i || chargedBack[ev.RefID] {
			kept2[i] = false
			cbLosers = append(cbLosers, rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 4})
			continue
		}
		chargedBack[ev.RefID] = true
		negations[pIdx] = survivors[pIdx].USDAmount
	}
	final := make([]event, 0, len(survivors))
	for i, ev := range survivors {
		if kept2[i] {
			final = append(final, ev)
		}
	}

	// Assemble rejects in the required order: bucket 1, 2, 3, 4.
	// bucket 1 and 2 are already in merged-stream order (we walked in sorted order).
	// dedupLosers and cbLosers too.
	allRejects := make([]rejectItem, 0, len(rejectsList)+len(dedupLosers)+len(cbLosers))
	// Separate bucket 1 from bucket 2 in rejectsList to preserve required order.
	var b1, b2 []rejectItem
	for _, r := range rejectsList {
		if r.bucket == 1 {
			b1 = append(b1, r)
		} else {
			b2 = append(b2, r)
		}
	}
	sort.Slice(b1, func(i, j int) bool { return b1[i].mergedIdx < b1[j].mergedIdx })
	sort.Slice(b2, func(i, j int) bool { return b2[i].mergedIdx < b2[j].mergedIdx })
	sort.Slice(dedupLosers, func(i, j int) bool { return dedupLosers[i].mergedIdx < dedupLosers[j].mergedIdx })
	sort.Slice(cbLosers, func(i, j int) bool { return cbLosers[i].mergedIdx < cbLosers[j].mergedIdx })
	allRejects = append(allRejects, b1...)
	allRejects = append(allRejects, b2...)
	allRejects = append(allRejects, dedupLosers...)
	allRejects = append(allRejects, cbLosers...)

	anomalyCounts := [4]int{len(b1), len(b2), len(dedupLosers), len(cbLosers)}
	if err := writeSummary(*output, final, survivors, negations, *sessionGap, anomalyCounts); err != nil {
		return err
	}
	return writeRejects(*rejects, allRejects)
}

// extractTS pulls the ts string from a raw line; returns "" if parse fails.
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

func parseEvent(line string, fx *fxTable) (event, bool) {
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
		rate, ok := fx.Rate(date, *re.Currency)
		if !ok {
			return event{}, false
		}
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
			if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f < 0 {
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
			if err != nil || i64 < 0 {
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

func writeSummary(path string, final []event, survivors []event, negations map[int]float64, sessionGap int, anomalies [4]int) error {
	// Counts are based on final (surviving after chargeback resolution).
	counts := map[string]int{}
	totals := map[string]float64{}
	users := map[string]bool{}
	buckets := map[string]*hourBucket{}
	var minTS, maxTS string
	// Build a map from merged idx -> final idx for quick lookups (not needed now).
	// For purchase totals, we subtract negations of the referenced purchase.
	// The referenced purchases are in `survivors` by index; but survivors and final have same purchases.
	// We'll compute purchase totals = sum(purchase.usd) - sum(negations[idx]) for purchases present in final.
	purchaseIdxInFinal := map[string]bool{}
	for _, ev := range final {
		if ev.Type == "purchase" {
			purchaseIdxInFinal[ev.ID] = true
		}
	}
	// Map survivor idx -> survivor ID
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
	// Apply negations: for each purchase survivor idx in negations, subtract amount from purchase total and from its hour bucket.
	for sIdx, amt := range negations {
		p := survivors[sIdx]
		totals["purchase"] -= amt
		hourKey := p.TS[:13] + ":00:00Z"
		if b, ok := buckets[hourKey]; ok {
			b.Total -= amt
		}
	}

	sortedBuckets := make([]*hourBucket, 0, len(buckets))
	for _, b := range buckets {
		sortedBuckets = append(sortedBuckets, b)
	}
	sort.Slice(sortedBuckets, func(i, j int) bool { return sortedBuckets[i].Hour < sortedBuckets[j].Hour })

	// Sessions: group final events by user.
	byUser := map[string][]event{}
	for _, ev := range final {
		byUser[ev.User] = append(byUser[ev.User], ev)
	}
	userIDs := make([]string, 0, len(byUser))
	for u := range byUser {
		userIDs = append(userIDs, u)
	}
	sort.Strings(userIDs)

	type userAgg struct {
		user     string
		count    int
		first    string
		last     string
		totalUSD float64
	}
	// Build per-user negation map: purchase id -> negation amount if charged back.
	purchaseNegAmount := map[string]float64{}
	for sIdx, amt := range negations {
		purchaseNegAmount[survivors[sIdx].ID] = amt
	}

	userAggs := make([]userAgg, 0, len(userIDs))
	totalSessions := 0
	for _, u := range userIDs {
		evs := byUser[u]
		sort.Slice(evs, func(i, j int) bool {
			if evs[i].TS != evs[j].TS {
				return evs[i].TS < evs[j].TS
			}
			return evs[i].mergedIdx < evs[j].mergedIdx
		})
		sessions := 1
		for i := 1; i < len(evs); i++ {
			prev := parseTSEpoch(evs[i-1].TS)
			cur := parseTSEpoch(evs[i].TS)
			if cur-prev > int64(sessionGap) {
				sessions++
			}
		}
		totalSessions += sessions
		first := evs[0].TS
		last := evs[len(evs)-1].TS
		var total float64
		for _, ev := range evs {
			if ev.Type == "purchase" {
				total += ev.USDAmount
				if neg, ok := purchaseNegAmount[ev.ID]; ok {
					total -= neg
				}
			} else if ev.Type == "refund" {
				total += ev.USDAmount
			}
		}
		userAggs = append(userAggs, userAgg{user: u, count: len(evs), first: first, last: last, totalUSD: total})
	}

	buf := &strings.Builder{}
	buf.WriteString("{\n")
	fmt.Fprintf(buf, "  \"total_events\": %d,\n", len(final))
	fmt.Fprintf(buf, "  \"unique_users\": %d,\n", len(users))
	buf.WriteString("  \"by_type\": {\n")
	for i, t := range typeOrder {
		count := counts[t]
		var total, avg string
		if t == "purchase" || t == "refund" {
			total = formatMoney(totals[t])
			if count > 0 {
				avg = formatMoney(totals[t] / float64(count))
			} else {
				avg = "0.00"
			}
		} else {
			total = "0.00"
			avg = "0.00"
		}
		buf.WriteString("    \"" + t + "\": {\n")
		fmt.Fprintf(buf, "      \"count\": %d,\n", count)
		fmt.Fprintf(buf, "      \"total_usd\": %s,\n", total)
		fmt.Fprintf(buf, "      \"avg_usd\": %s\n", avg)
		if i == len(typeOrder)-1 {
			buf.WriteString("    }\n")
		} else {
			buf.WriteString("    },\n")
		}
	}
	buf.WriteString("  },\n")

	buf.WriteString("  \"by_hour\": [")
	if len(sortedBuckets) == 0 {
		buf.WriteString("],\n")
	} else {
		buf.WriteString("\n")
		for i, b := range sortedBuckets {
			buf.WriteString("    {\n")
			fmt.Fprintf(buf, "      \"hour\": \"%s\",\n", b.Hour)
			fmt.Fprintf(buf, "      \"count\": %d,\n", b.Count)
			fmt.Fprintf(buf, "      \"total_usd\": %s\n", formatMoney(b.Total))
			if i == len(sortedBuckets)-1 {
				buf.WriteString("    }\n")
			} else {
				buf.WriteString("    },\n")
			}
		}
		buf.WriteString("  ],\n")
	}

	buf.WriteString("  \"sessions\": {\n")
	fmt.Fprintf(buf, "    \"total\": %d,\n", totalSessions)
	buf.WriteString("    \"by_user\": [")
	if len(userAggs) == 0 {
		buf.WriteString("]\n")
	} else {
		buf.WriteString("\n")
		for i, ua := range userAggs {
			buf.WriteString("      {\n")
			fmt.Fprintf(buf, "        \"user\": \"%s\",\n", ua.user)
			fmt.Fprintf(buf, "        \"count\": %d,\n", ua.count)
			fmt.Fprintf(buf, "        \"first_ts\": \"%s\",\n", ua.first)
			fmt.Fprintf(buf, "        \"last_ts\": \"%s\",\n", ua.last)
			fmt.Fprintf(buf, "        \"total_usd\": %s\n", formatMoney(ua.totalUSD))
			if i == len(userAggs)-1 {
				buf.WriteString("      }\n")
			} else {
				buf.WriteString("      },\n")
			}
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
	buf.WriteString("  }\n")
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
EOF

cat > internal/pipeline/query.go <<'EOF'
package pipeline

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"os"
)

type loadedSummary struct {
	ByType map[string]struct {
		Count    int         `json:"count"`
		TotalUSD json.Number `json:"total_usd"`
		AvgUSD   json.Number `json:"avg_usd"`
	} `json:"by_type"`
}

func RunQuery(args []string) error {
	fs := flag.NewFlagSet("query", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	summary := fs.String("summary", "", "")
	typ := fs.String("type", "", "")
	if err := fs.Parse(args); err != nil {
		return newUsageError(err.Error())
	}
	if *summary == "" || *typ == "" {
		return newUsageError("query requires --summary and --type")
	}
	if !validTypes[*typ] {
		return newUsageError(fmt.Sprintf("unknown type: %s", *typ))
	}
	data, err := os.ReadFile(*summary)
	if err != nil {
		return newUsageError(fmt.Sprintf("cannot read summary: %v", err))
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	var doc loadedSummary
	if err := dec.Decode(&doc); err != nil {
		return fmt.Errorf("parse summary: %w", err)
	}
	entry, ok := doc.ByType[*typ]
	if !ok {
		return fmt.Errorf("summary missing type: %s", *typ)
	}
	fmt.Printf("%s count=%d total=%s avg=%s\n", *typ, entry.Count, entry.TotalUSD.String(), entry.AvgUSD.String())
	return nil
}
EOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
