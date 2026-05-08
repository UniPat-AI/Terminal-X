#!/bin/bash
set -e
cd /app

cat > go.mod << 'GOMOD'
module secsentinel

go 1.18
GOMOD

cat > main.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strings"
	"time"
)

type LogEntry struct {
	Timestamp   string            `json:"timestamp"`
	SourceIP    string            `json:"source_ip"`
	DestIP      string            `json:"dest_ip"`
	DestPort    int               `json:"dest_port"`
	Protocol    string            `json:"protocol"`
	Action      string            `json:"action"`
	EventType   string            `json:"event_type"`
	User        string            `json:"user"`
	Severity    string            `json:"severity"`
	PayloadSize int64             `json:"payload_size"`
	Metadata    map[string]string `json:"metadata"`
}

func sevNum(s string) float64 {
	switch s {
	case "low": return 1
	case "medium": return 2
	case "high": return 3
	case "critical": return 4
	}
	return 0
}

func sevInt(s string) int {
	switch s {
	case "low": return 0
	case "medium": return 1
	case "high": return 2
	case "critical": return 3
	}
	return -1
}

type Threat struct {
	ThreatType      string   `json:"threat_type"`
	SourceIP        string   `json:"source_ip,omitempty"`
	DestIP          string   `json:"dest_ip,omitempty"`
	User            string   `json:"user,omitempty"`
	Count           int      `json:"count,omitempty"`
	TotalBytes      int64    `json:"total_bytes,omitempty"`
	FirstSeen       string   `json:"first_seen,omitempty"`
	LastSeen        string   `json:"last_seen,omitempty"`
	Timestamp       string   `json:"timestamp,omitempty"`
	TargetUsers     []string `json:"target_users,omitempty"`
	PortsScanned    []int    `json:"ports_scanned,omitempty"`
	DestIPs         []string `json:"dest_ips,omitempty"`
	PriorFailures   int      `json:"prior_failures,omitempty"`
	CompromisedHosts []string `json:"compromised_hosts,omitempty"`
	QueryCount      int      `json:"query_count,omitempty"`
	AvgPayload      float64  `json:"avg_payload,omitempty"`
	RiskScore       float64  `json:"risk_score"`
	firstSeenTime   time.Time
}

type Chain struct {
	ChainType      string   `json:"chain_type"`
	SourceIP       string   `json:"source_ip"`
	Stages         []string `json:"stages"`
	TotalRiskScore float64  `json:"total_risk_score"`
	FirstSeen      string   `json:"first_seen"`
	LastSeen       string   `json:"last_seen"`
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: secsentinel <subcommand> [options]")
		os.Exit(1)
	}
	switch os.Args[1] {
	case "analyze": cmdAnalyze()
	case "summarize": cmdSummarize()
	case "filter": cmdFilter()
	case "respond": cmdRespond()
	default:
		fmt.Fprintf(os.Stderr, "Unknown subcommand: %s\n", os.Args[1])
		os.Exit(1)
	}
}

func readEntries() ([]LogEntry, error) {
	var entries []LogEntry
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var e LogEntry
		if err := json.Unmarshal([]byte(line), &e); err != nil {
			return entries, fmt.Errorf("malformed JSON: %s", line)
		}
		entries = append(entries, e)
	}
	if err := scanner.Err(); err != nil {
		return entries, err
	}
	return entries, nil
}

func parseTS(s string) time.Time {
	t, _ := time.Parse(time.RFC3339, s)
	return t
}

func roundF(f float64, n int) float64 {
	p := math.Pow(10, float64(n))
	return math.Round(f*p) / p
}

func detectThreats(entries []LogEntry) []Threat {
	var threats []Threat
	sensitivePorts := map[int]bool{22: true, 3389: true, 445: true, 1433: true, 3306: true, 5432: true}

	// Brute Force
	ipAuthFails := make(map[string][]int)
	for i, e := range entries {
		if e.EventType == "auth_failure" {
			ipAuthFails[e.SourceIP] = append(ipAuthFails[e.SourceIP], i)
		}
	}
	detectedBF := make(map[string]bool)
	for ip, indices := range ipAuthFails {
		if len(indices) < 5 || detectedBF[ip] { continue }
		for i := 0; i <= len(indices)-5; i++ {
			startTS := parseTS(entries[indices[i]].Timestamp)
			endTS := startTS.Add(60 * time.Second)
			windowEnd := i
			for windowEnd < len(indices) {
				if parseTS(entries[indices[windowEnd]].Timestamp).After(endTS) { break }
				windowEnd++
			}
			count := windowEnd - i
			if count >= 5 {
				detectedBF[ip] = true
				users := make(map[string]bool)
				for j := i; j < windowEnd; j++ {
					if u := entries[indices[j]].User; u != "" { users[u] = true }
				}
				var userList []string
				for u := range users { userList = append(userList, u) }
				sort.Strings(userList)
				first := entries[indices[i]].Timestamp
				last := entries[indices[windowEnd-1]].Timestamp
				rs := float64(count) * 5.0
				if len(userList) > 3 { rs = float64(count) * 10.0 }
				threats = append(threats, Threat{
					ThreatType: "brute_force", SourceIP: ip, Count: count,
					FirstSeen: first, LastSeen: last, TargetUsers: userList,
					RiskScore: rs, firstSeenTime: parseTS(first),
				})
				break
			}
		}
	}

	// Port Scan
	type scanKey struct{ src, dst string }
	scanEvents := make(map[scanKey][]int)
	for i, e := range entries {
		if e.EventType == "connection" || e.EventType == "port_scan" {
			scanEvents[scanKey{e.SourceIP, e.DestIP}] = append(scanEvents[scanKey{e.SourceIP, e.DestIP}], i)
		}
	}
	detectedPS := make(map[scanKey]bool)
	for k, indices := range scanEvents {
		if detectedPS[k] { continue }
		for i := 0; i < len(indices); i++ {
			startTS := parseTS(entries[indices[i]].Timestamp)
			endTS := startTS.Add(300 * time.Second)
			ports := make(map[int]bool)
			var wIdx []int
			for j := i; j < len(indices); j++ {
				if parseTS(entries[indices[j]].Timestamp).After(endTS) { break }
				ports[entries[indices[j]].DestPort] = true
				wIdx = append(wIdx, indices[j])
			}
			if len(ports) >= 10 {
				detectedPS[k] = true
				var pl []int
				for p := range ports { pl = append(pl, p) }
				sort.Ints(pl)
				rs := float64(len(pl)) * 3.0
				for _, p := range pl {
					if sensitivePorts[p] { rs += 20.0; break }
				}
				threats = append(threats, Threat{
					ThreatType: "port_scan", SourceIP: k.src, DestIP: k.dst,
					PortsScanned: pl, FirstSeen: entries[wIdx[0]].Timestamp,
					LastSeen: entries[wIdx[len(wIdx)-1]].Timestamp, RiskScore: rs,
					firstSeenTime: parseTS(entries[wIdx[0]].Timestamp),
				})
				break
			}
		}
	}

	// Data Exfiltration
	exfilEvents := make(map[string][]int)
	for i, e := range entries {
		if e.Action == "ALLOW" { exfilEvents[e.SourceIP] = append(exfilEvents[e.SourceIP], i) }
	}
	detectedDE := make(map[string]bool)
	for ip, indices := range exfilEvents {
		if detectedDE[ip] { continue }
		for i := 0; i < len(indices); i++ {
			startTS := parseTS(entries[indices[i]].Timestamp)
			endTS := startTS.Add(3600 * time.Second)
			var totalBytes int64
			dips := make(map[string]bool)
			var wIdx []int
			for j := i; j < len(indices); j++ {
				if parseTS(entries[indices[j]].Timestamp).After(endTS) { break }
				totalBytes += entries[indices[j]].PayloadSize
				dips[entries[indices[j]].DestIP] = true
				wIdx = append(wIdx, indices[j])
			}
			if totalBytes > 104857600 {
				detectedDE[ip] = true
				var ipList []string
				for d := range dips { ipList = append(ipList, d) }
				sort.Strings(ipList)
				rs := (float64(totalBytes) / 1048576.0) * 0.5
				threats = append(threats, Threat{
					ThreatType: "data_exfiltration", SourceIP: ip, TotalBytes: totalBytes,
					FirstSeen: entries[wIdx[0]].Timestamp, LastSeen: entries[wIdx[len(wIdx)-1]].Timestamp,
					DestIPs: ipList, RiskScore: rs, firstSeenTime: parseTS(entries[wIdx[0]].Timestamp),
				})
				break
			}
		}
	}

	// Privilege Escalation
	type userFail struct{ ts time.Time; user string }
	var authFails []userFail
	for _, e := range entries {
		if e.EventType == "auth_failure" && e.User != "" {
			authFails = append(authFails, userFail{parseTS(e.Timestamp), e.User})
		}
	}
	detectedPE := make(map[string]bool)
	for _, e := range entries {
		if e.EventType == "auth_success" && e.Metadata["privilege_change"] == "elevated" && !detectedPE[e.User] {
			ts := parseTS(e.Timestamp)
			windowStart := ts.Add(-300 * time.Second)
			count := 0
			for _, f := range authFails {
				if f.user == e.User && !f.ts.Before(windowStart) && f.ts.Before(ts) { count++ }
			}
			if count > 0 {
				detectedPE[e.User] = true
				threats = append(threats, Threat{
					ThreatType: "privilege_escalation", User: e.User, SourceIP: e.SourceIP,
					Timestamp: e.Timestamp, PriorFailures: count, RiskScore: float64(count) * 25.0,
					firstSeenTime: ts, FirstSeen: e.Timestamp, LastSeen: e.Timestamp,
				})
			}
		}
	}

	// Lateral Movement
	type authEvent struct{ idx int; ts time.Time; srcIP, dstIP, user, evType string }
	var authEvents []authEvent
	for i, e := range entries {
		if e.EventType == "auth_success" || e.EventType == "auth_failure" {
			authEvents = append(authEvents, authEvent{i, parseTS(e.Timestamp), e.SourceIP, e.DestIP, e.User, e.EventType})
		}
	}
	detectedLM := make(map[string]bool)
	type srcDst struct{ src, dst string }
	successBySrc := make(map[string][]authEvent)
	failBySrcDst := make(map[srcDst][]authEvent)
	for _, ae := range authEvents {
		if ae.evType == "auth_success" {
			successBySrc[ae.srcIP] = append(successBySrc[ae.srcIP], ae)
		} else {
			failBySrcDst[srcDst{ae.srcIP, ae.dstIP}] = append(failBySrcDst[srcDst{ae.srcIP, ae.dstIP}], ae)
		}
	}
	for srcIP, successes := range successBySrc {
		if detectedLM[srcIP] { continue }
		for i := 0; i < len(successes); i++ {
			startTS := successes[i].ts
			endTS := startTS.Add(600 * time.Second)
			compromised := make(map[string]bool)
			var wSucc []authEvent
			for j := i; j < len(successes); j++ {
				if successes[j].ts.After(endTS) { break }
				dstIP := successes[j].dstIP
				failWindow := successes[j].ts.Add(-300 * time.Second)
				fails := failBySrcDst[srcDst{srcIP, dstIP}]
				hasPriorFail := false
				for _, f := range fails {
					if !f.ts.Before(failWindow) && f.ts.Before(successes[j].ts) {
						hasPriorFail = true; break
					}
				}
				if hasPriorFail {
					compromised[dstIP] = true
					wSucc = append(wSucc, successes[j])
				}
			}
			if len(compromised) >= 3 {
				detectedLM[srcIP] = true
				var hosts []string
				for h := range compromised { hosts = append(hosts, h) }
				sort.Strings(hosts)
				first := wSucc[0].ts
				last := wSucc[len(wSucc)-1].ts
				for _, s := range wSucc {
					if s.ts.Before(first) { first = s.ts }
					if s.ts.After(last) { last = s.ts }
				}
				threats = append(threats, Threat{
					ThreatType: "lateral_movement", SourceIP: srcIP,
					CompromisedHosts: hosts,
					FirstSeen: first.Format(time.RFC3339), LastSeen: last.Format(time.RFC3339),
					RiskScore: float64(len(compromised)) * 40.0, firstSeenTime: first,
				})
				break
			}
		}
	}

	// DNS Tunneling
	dnsEvents := make(map[string][]int)
	for i, e := range entries {
		if e.EventType == "dns_query" { dnsEvents[e.SourceIP] = append(dnsEvents[e.SourceIP], i) }
	}
	detectedDNS := make(map[string]bool)
	for ip, indices := range dnsEvents {
		if detectedDNS[ip] || len(indices) < 50 { continue }
		for i := 0; i < len(indices); i++ {
			startTS := parseTS(entries[indices[i]].Timestamp)
			endTS := startTS.Add(60 * time.Second)
			var wIdx []int
			for j := i; j < len(indices); j++ {
				if parseTS(entries[indices[j]].Timestamp).After(endTS) { break }
				wIdx = append(wIdx, indices[j])
			}
			if len(wIdx) >= 50 {
				var totalPL int64
				for _, idx := range wIdx { totalPL += entries[idx].PayloadSize }
				avgPL := float64(totalPL) / float64(len(wIdx))
				if avgPL > 512 {
					detectedDNS[ip] = true
					avgPLR := roundF(avgPL, 2)
					rs := (avgPLR / 512.0) * float64(len(wIdx)) * 0.5
					threats = append(threats, Threat{
						ThreatType: "dns_tunneling", SourceIP: ip, QueryCount: len(wIdx),
						AvgPayload: avgPLR,
						FirstSeen: entries[wIdx[0]].Timestamp, LastSeen: entries[wIdx[len(wIdx)-1]].Timestamp,
						RiskScore: rs, firstSeenTime: parseTS(entries[wIdx[0]].Timestamp),
					})
					break
				}
			}
		}
	}

	sort.SliceStable(threats, func(i, j int) bool {
		if threats[i].RiskScore != threats[j].RiskScore {
			return threats[i].RiskScore > threats[j].RiskScore
		}
		if !threats[i].firstSeenTime.Equal(threats[j].firstSeenTime) {
			return threats[i].firstSeenTime.Before(threats[j].firstSeenTime)
		}
		return threats[i].ThreatType < threats[j].ThreatType
	})

	return threats
}

func cmdAnalyze() {
	entries, err := readEntries()
	malformed := err != nil
	if malformed { fmt.Fprintln(os.Stderr, err) }

	chainMode := false
	for _, a := range os.Args[2:] {
		if a == "--chain" { chainMode = true }
	}

	threats := detectThreats(entries)
	for _, t := range threats {
		b, _ := json.Marshal(t)
		fmt.Println(string(b))
	}

	if chainMode {
		byIP := make(map[string][]Threat)
		for _, t := range threats {
			byIP[t.SourceIP] = append(byIP[t.SourceIP], t)
		}
		var chains []Chain
		for ip, ts := range byIP {
			typeMap := make(map[string]Threat)
			for _, t := range ts { typeMap[t.ThreatType] = t }
			// Recon -> Exploit -> Exfil
			ps, hasPS := typeMap["port_scan"]
			bf, hasBF := typeMap["brute_force"]
			pe, hasPE := typeMap["privilege_escalation"]
			de, hasDE := typeMap["data_exfiltration"]
			if hasPS && hasDE {
				exploit := Threat{}
				hasExploit := false
				if hasBF && parseTS(bf.FirstSeen).After(parseTS(ps.FirstSeen)) {
					exploit = bf; hasExploit = true
				}
				if hasPE && parseTS(pe.FirstSeen).After(parseTS(ps.FirstSeen)) {
					if !hasExploit || parseTS(pe.FirstSeen).Before(parseTS(exploit.FirstSeen)) {
						exploit = pe; hasExploit = true
					}
				}
				if hasExploit && parseTS(de.FirstSeen).After(parseTS(exploit.FirstSeen)) {
					allTS := []time.Time{parseTS(ps.FirstSeen), parseTS(exploit.FirstSeen), parseTS(de.FirstSeen)}
					allTSEnd := []time.Time{parseTS(ps.LastSeen), parseTS(exploit.LastSeen), parseTS(de.LastSeen)}
					first := allTS[0]; last := allTSEnd[0]
					for _, t := range allTS { if t.Before(first) { first = t } }
					for _, t := range allTSEnd { if t.After(last) { last = t } }
					chains = append(chains, Chain{
						ChainType: "recon_exploit_exfil", SourceIP: ip,
						Stages: []string{ps.ThreatType, exploit.ThreatType, de.ThreatType},
						TotalRiskScore: ps.RiskScore + exploit.RiskScore + de.RiskScore,
						FirstSeen: first.Format(time.RFC3339), LastSeen: last.Format(time.RFC3339),
					})
				}
			}
			// Credential Stuffing -> Lateral Movement
			lm, hasLM := typeMap["lateral_movement"]
			if hasBF && hasLM && parseTS(lm.FirstSeen).After(parseTS(bf.FirstSeen)) {
				first := parseTS(bf.FirstSeen); last := parseTS(lm.LastSeen)
				if parseTS(lm.FirstSeen).Before(first) { first = parseTS(lm.FirstSeen) }
				if parseTS(bf.LastSeen).After(last) { last = parseTS(bf.LastSeen) }
				chains = append(chains, Chain{
					ChainType: "credential_lateral", SourceIP: ip,
					Stages: []string{"brute_force", "lateral_movement"},
					TotalRiskScore: bf.RiskScore + lm.RiskScore,
					FirstSeen: first.Format(time.RFC3339), LastSeen: last.Format(time.RFC3339),
				})
			}
		}
		sort.SliceStable(chains, func(i, j int) bool {
			if chains[i].TotalRiskScore != chains[j].TotalRiskScore {
				return chains[i].TotalRiskScore > chains[j].TotalRiskScore
			}
			return parseTS(chains[i].FirstSeen).Before(parseTS(chains[j].FirstSeen))
		})
		for _, c := range chains {
			b, _ := json.Marshal(c)
			fmt.Println(string(b))
		}
	}
	if malformed { os.Exit(2) }
}

func cmdSummarize() {
	format := "json"
	for i, a := range os.Args[2:] {
		if a == "--format" && i+1 < len(os.Args[2:]) { format = os.Args[2:][i+1] }
	}
	entries, err := readEntries()
	malformed := err != nil
	if malformed { fmt.Fprintln(os.Stderr, err) }
	if len(entries) == 0 {
		if format == "json" {
			r := map[string]interface{}{
				"total_events": 0, "time_range": map[string]string{"start": "", "end": ""},
				"by_severity": map[string]int{}, "by_action": map[string]int{},
				"by_event_type": map[string]int{},
				"top_source_ips": []interface{}{}, "top_dest_ports": []interface{}{},
				"unique_source_ips": 0, "unique_dest_ips": 0, "severity_trend": []interface{}{},
			}
			b, _ := json.Marshal(r); fmt.Println(string(b))
		}
		if malformed { os.Exit(2) }
		return
	}

	bySev := make(map[string]int); byAction := make(map[string]int); byType := make(map[string]int)
	srcIPCount := make(map[string]int); srcIPScore := make(map[string]float64)
	dstPortCount := make(map[int]int)
	srcIPs := make(map[string]bool); dstIPs := make(map[string]bool)
	var earliest, latest time.Time; first := true

	for _, e := range entries {
		ts := parseTS(e.Timestamp)
		if first { earliest = ts; latest = ts; first = false } else {
			if ts.Before(earliest) { earliest = ts }
			if ts.After(latest) { latest = ts }
		}
		bySev[e.Severity]++; byAction[e.Action]++; byType[e.EventType]++
		srcIPCount[e.SourceIP]++; srcIPScore[e.SourceIP] += sevNum(e.Severity)
		dstPortCount[e.DestPort]++; srcIPs[e.SourceIP] = true; dstIPs[e.DestIP] = true
	}

	type ipEntry struct{ IP string `json:"ip"`; Count int `json:"count"`; ThreatScore float64 `json:"threat_score"` }
	var topSrcIPs []ipEntry
	for ip, c := range srcIPCount { topSrcIPs = append(topSrcIPs, ipEntry{ip, c, srcIPScore[ip]}) }
	sort.Slice(topSrcIPs, func(i, j int) bool {
		if topSrcIPs[i].Count != topSrcIPs[j].Count { return topSrcIPs[i].Count > topSrcIPs[j].Count }
		return topSrcIPs[i].IP < topSrcIPs[j].IP
	})
	if len(topSrcIPs) > 10 { topSrcIPs = topSrcIPs[:10] }

	type portEntry struct{ Port int `json:"port"`; Count int `json:"count"` }
	var topDstPorts []portEntry
	for port, c := range dstPortCount { topDstPorts = append(topDstPorts, portEntry{port, c}) }
	sort.Slice(topDstPorts, func(i, j int) bool {
		if topDstPorts[i].Count != topDstPorts[j].Count { return topDstPorts[i].Count > topDstPorts[j].Count }
		return topDstPorts[i].Port < topDstPorts[j].Port
	})
	if len(topDstPorts) > 10 { topDstPorts = topDstPorts[:10] }

	// Severity trend
	type trendEntry struct {
		WindowStart string  `json:"window_start"`
		WindowEnd   string  `json:"window_end"`
		AvgSeverity float64 `json:"avg_severity"`
	}
	var trends []trendEntry
	windowStart := earliest
	for !windowStart.After(latest) {
		windowEnd := windowStart.Add(3600 * time.Second)
		var sum float64; var cnt int
		for _, e := range entries {
			ts := parseTS(e.Timestamp)
			if !ts.Before(windowStart) && ts.Before(windowEnd) {
				sum += sevNum(e.Severity); cnt++
			}
		}
		if cnt > 0 {
			trends = append(trends, trendEntry{
				windowStart.Format(time.RFC3339), windowEnd.Format(time.RFC3339),
				roundF(sum/float64(cnt), 2),
			})
		}
		windowStart = windowEnd
	}

	if format == "json" {
		result := map[string]interface{}{
			"total_events": len(entries),
			"time_range": map[string]string{"start": earliest.Format(time.RFC3339), "end": latest.Format(time.RFC3339)},
			"by_severity": bySev, "by_action": byAction, "by_event_type": byType,
			"top_source_ips": topSrcIPs, "top_dest_ports": topDstPorts,
			"unique_source_ips": len(srcIPs), "unique_dest_ips": len(dstIPs),
			"severity_trend": trends,
		}
		b, _ := json.Marshal(result); fmt.Println(string(b))
	} else {
		fmt.Println("=== Security Log Summary ===")
		fmt.Printf("Total Events: %d\n", len(entries))
		fmt.Printf("Time Range: %s to %s\n", earliest.Format(time.RFC3339), latest.Format(time.RFC3339))
		fmt.Printf("Unique Source IPs: %d\n", len(srcIPs))
		fmt.Printf("Unique Dest IPs: %d\n", len(dstIPs))
		fmt.Println()
		fmt.Println("--- Severity Distribution ---")
		for _, sev := range []string{"critical", "high", "medium", "low"} {
			if c, ok := bySev[sev]; ok && c > 0 {
				pct := roundF(float64(c)/float64(len(entries))*100, 1)
				fmt.Printf("  %-8s %d (%.1f%%)\n", sev+":", c, pct)
			}
		}
		fmt.Println()
		fmt.Println("--- Top Source IPs ---")
		for i, ip := range topSrcIPs {
			fmt.Printf("  %d. %s - %d events (threat score: %.0f)\n", i+1, ip.IP, ip.Count, ip.ThreatScore)
		}
		fmt.Println()
		fmt.Println("--- Action Distribution ---")
		fmt.Printf("  ALLOW: %d\n", byAction["ALLOW"])
		fmt.Printf("  DENY:  %d\n", byAction["DENY"])
		fmt.Printf("  DROP:  %d\n", byAction["DROP"])
	}
	if malformed { os.Exit(2) }
}

func cmdFilter() {
	args := os.Args[2:]
	var severity, action, eventType, sourceIP, destIP, since, until, user, hasMeta string
	var port int; hasPort := false
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--severity": if i+1 < len(args) { severity = args[i+1]; i++ }
		case "--action": if i+1 < len(args) { action = args[i+1]; i++ }
		case "--event-type": if i+1 < len(args) { eventType = args[i+1]; i++ }
		case "--source-ip": if i+1 < len(args) { sourceIP = args[i+1]; i++ }
		case "--dest-ip": if i+1 < len(args) { destIP = args[i+1]; i++ }
		case "--since": if i+1 < len(args) { since = args[i+1]; i++ }
		case "--until": if i+1 < len(args) { until = args[i+1]; i++ }
		case "--port": if i+1 < len(args) { fmt.Sscanf(args[i+1], "%d", &port); hasPort = true; i++ }
		case "--user": if i+1 < len(args) { user = args[i+1]; i++ }
		case "--has-metadata": if i+1 < len(args) { hasMeta = args[i+1]; i++ }
		}
	}
	if severity == "" { fmt.Fprintln(os.Stderr, "Error: --severity is required"); os.Exit(1) }
	minSev := sevInt(severity)
	if minSev < 0 { fmt.Fprintln(os.Stderr, "Error: invalid severity level"); os.Exit(1) }

	var sinceTS, untilTS time.Time; hasSince, hasUntil := false, false
	if since != "" { sinceTS = parseTS(since); hasSince = true }
	if until != "" { untilTS = parseTS(until); hasUntil = true }

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var e LogEntry
		if err := json.Unmarshal([]byte(line), &e); err != nil { fmt.Fprintln(os.Stderr, err); os.Exit(2) }
		if sevInt(e.Severity) < minSev { continue }
		if action != "" && e.Action != action { continue }
		if eventType != "" && e.EventType != eventType { continue }
		if sourceIP != "" && e.SourceIP != sourceIP { continue }
		if destIP != "" && e.DestIP != destIP { continue }
		if user != "" && e.User != user { continue }
		if hasPort && e.DestPort != port { continue }
		if hasSince { ts := parseTS(e.Timestamp); if ts.Before(sinceTS) { continue } }
		if hasUntil { ts := parseTS(e.Timestamp); if ts.After(untilTS) { continue } }
		if hasMeta != "" { if _, ok := e.Metadata[hasMeta]; !ok { continue } }
		fmt.Println(line)
	}
}

func cmdRespond() {
	templatePath := ""
	for i, a := range os.Args[2:] {
		if a == "--template" && i+1 < len(os.Args[2:]) { templatePath = os.Args[2:][i+1] }
	}
	if templatePath == "" { fmt.Fprintln(os.Stderr, "Error: --template is required"); os.Exit(1) }

	tmplData, err := os.ReadFile(templatePath)
	if err != nil { fmt.Fprintf(os.Stderr, "Error: template file not found: %s\n", templatePath); os.Exit(1) }

	templates := make(map[string]string)
	for _, line := range strings.Split(string(tmplData), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") { continue }
		idx := strings.Index(line, ": ")
		if idx < 0 { continue }
		templates[line[:idx]] = line[idx+2:]
	}

	var threats []map[string]interface{}
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	malformed := false
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var t map[string]interface{}
		if err := json.Unmarshal([]byte(line), &t); err != nil {
			fmt.Fprintln(os.Stderr, err)
			malformed = true
			break
		}
		threats = append(threats, t)
	}
	if err := scanner.Err(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		malformed = true
	}

	sort.SliceStable(threats, func(i, j int) bool {
		ri, _ := threats[i]["risk_score"].(float64)
		rj, _ := threats[j]["risk_score"].(float64)
		if ri != rj { return ri > rj }
		ti, _ := threats[i]["threat_type"].(string)
		tj, _ := threats[j]["threat_type"].(string)
		return ti < tj
	})

	for _, t := range threats {
		tt, _ := t["threat_type"].(string)
		tmpl, ok := templates[tt]
		if !ok { continue }
		srcIP, _ := t["source_ip"].(string); if srcIP == "" { srcIP = "N/A" }
		dstIP, _ := t["dest_ip"].(string); if dstIP == "" { dstIP = "N/A" }
		userV, _ := t["user"].(string); if userV == "" { userV = "N/A" }
		tsV, _ := t["timestamp"].(string)
		if tsV == "" { tsV, _ = t["first_seen"].(string) }
		if tsV == "" { tsV = "N/A" }
		portsStr := "N/A"
		if ps, ok := t["ports_scanned"]; ok {
			if psList, ok := ps.([]interface{}); ok {
				var parts []string
				for _, p := range psList { parts = append(parts, fmt.Sprintf("%.0f", p.(float64))) }
				portsStr = strings.Join(parts, ",")
			}
		}
		rs, _ := t["risk_score"].(float64)
		cmd := tmpl
		cmd = strings.ReplaceAll(cmd, "{source_ip}", srcIP)
		cmd = strings.ReplaceAll(cmd, "{dest_ip}", dstIP)
		cmd = strings.ReplaceAll(cmd, "{user}", userV)
		cmd = strings.ReplaceAll(cmd, "{timestamp}", tsV)
		cmd = strings.ReplaceAll(cmd, "{ports}", portsStr)
		fmt.Printf("# Response for %s from %s (risk: %.1f)\n", tt, srcIP, rs)
		fmt.Println(cmd)
	}
	if malformed { os.Exit(2) }
}
GOEOF

go build -o secsentinel .
