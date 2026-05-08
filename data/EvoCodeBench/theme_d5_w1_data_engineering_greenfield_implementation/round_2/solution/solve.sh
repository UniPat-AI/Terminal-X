#!/bin/bash
set -euo pipefail

cd /app

# Remove any residual exports.go from earlier drafts of this round.
rm -f internal/pipeline/exports.go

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

// Custom decoding for max_ts that must accept JSON null.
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
	if err := fs.Parse(args); err != nil {
		return newUsageError(err.Error())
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

	var rejectsList []rejectItem
	var validated []event
	crossRunDupCount := 0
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
		if seenFromState[ev.ID] {
			rejectsList = append(rejectsList, rejectItem{raw: l.raw, mergedIdx: l.mergedIdx, bucket: 3})
			crossRunDupCount++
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
	var cbLosers []rejectItem
	for i, ev := range survivors {
		if ev.Type != "chargeback" {
			continue
		}
		pIdx, okCurrent := purchaseByID[ev.RefID]
		if okCurrent && pIdx < i && !chargedBack[ev.RefID] {
			chargedBack[ev.RefID] = true
			negations[pIdx] = survivors[pIdx].USDAmount
			continue
		}
		if _, okPending := pendingByID[ev.RefID]; okPending && !pendingRetired[ev.RefID] {
			pendingRetired[ev.RefID] = true
			continue
		}
		kept2[i] = false
		cbLosers = append(cbLosers, rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 4})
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

	// Per-user sessionization with cross-run extension/close logic.
	userEvents := map[string][]event{}
	for _, ev := range final {
		userEvents[ev.User] = append(userEvents[ev.User], ev)
	}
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
		for i := 1; i < len(evs); i++ {
			prev := parseTSEpoch(evs[i-1].TS)
			cur := parseTSEpoch(evs[i].TS)
			if cur-prev > int64(*sessionGap) {
				curIdx++
				info.indices = append(info.indices, curIdx)
				info.starts = append(info.starts, evs[i].TS)
			}
		}
		info.lastTS = evs[len(evs)-1].TS
		info.lastSessionIndex = info.indices[len(info.indices)-1]
		info.lastSessionStartTS = info.starts[len(info.starts)-1]
		sessionsByUser[u] = info
	}

	// Build post-run open_sessions entries: one per user with surviving events.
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
		kept := newOpenSessions[:0]
		for _, e := range newOpenSessions {
			if evictedUsers[e.User] {
				continue
			}
			kept = append(kept, e)
		}
		newOpenSessions = kept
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
EOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
