#!/bin/bash
# terminal-bench-canary DO NOT REMOVE

set -e
cd /app

# Copy solution files from /solution/ to /app/
cp -r /solution/* /app/ 2>/dev/null || true

# Make scripts executable
chmod +x /app/*.sh 2>/dev/null || true

# Create output directory
mkdir -p /app/output

# Write the Go solution
cat > /app/snapshot_sim.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strings"
)

type Topology struct {
	Processes map[string]struct {
		InitialBalance int `json:"initial_balance"`
	} `json:"processes"`
	Channels []struct {
		From string `json:"from"`
		To   string `json:"to"`
	} `json:"channels"`
}

type Event struct {
	Seq     int                    `json:"seq"`
	Type    string                 `json:"type"`
	Process string                 `json:"process"`
	Details map[string]interface{} `json:"details"`
}

type Message struct {
	MsgID       string `json:"msg_id"`
	Amount      int    `json:"amount"`
	SenderClock int    `json:"sender_clock"`
	From        string `json:"-"`
	To          string `json:"-"`
}

type ChannelBuffer struct {
	Messages []Message
}

type SnapshotContext struct {
	SnapshotID        string
	Initiator         string
	ProcessStates     map[string]*ProcessSnapshotState
	ChannelStates     map[string][]Message // "src->dst" -> messages
	MarkerReceived    map[string]map[string]bool // process -> channel_src -> received
	Recording         map[string]map[string][]Message // process -> channel_src -> recorded messages
	RecordingActive   map[string]map[string]bool // process -> channel_src -> is recording
	IsComplete        bool
	CompletionEventSeq int
}

type ProcessSnapshotState struct {
	Balance     int `json:"balance"`
	LamportClock int `json:"lamport_clock"`
}

type Process struct {
	ID           string
	Balance      int
	LamportClock int
	IsAlive      bool
	TotalSent    int
	TotalReceived int
	OutChannels  []string // processes this one sends to
	InChannels   []string // processes this one receives from
}

type EventLogEntry struct {
	Seq             int                    `json:"seq"`
	Type            string                 `json:"type"`
	Process         string                 `json:"process"`
	LamportClockAfter int                  `json:"lamport_clock_after"`
	Details         map[string]interface{} `json:"details"`
}

type SnapshotOutput struct {
	SnapshotID       string                          `json:"snapshot_id"`
	Initiator        string                          `json:"initiator"`
	ProcessStates    map[string]*ProcessSnapshotState `json:"process_states"`
	ChannelStates    map[string][]Message             `json:"channel_states"`
	IsComplete       bool                             `json:"is_complete"`
	IsConsistent     bool                             `json:"is_consistent"`
	CompletionEventSeq int                            `json:"completion_event_seq"`
	GlobalVirtualTime  int                            `json:"global_virtual_time"`
}

type FinalState struct {
	Balance       int  `json:"balance"`
	LamportClock  int  `json:"lamport_clock"`
	TotalSent     int  `json:"total_sent"`
	TotalReceived int  `json:"total_received"`
	IsAlive       bool `json:"is_alive"`
}

func main() {
	// Load topology
	topoData, err := os.ReadFile("/app/topology.json")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error reading topology: %v\n", err)
		os.Exit(1)
	}
	var topo Topology
	json.Unmarshal(topoData, &topo)

	// Load events
	eventsData, err := os.ReadFile("/app/events.json")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error reading events: %v\n", err)
		os.Exit(1)
	}
	var events []Event
	json.Unmarshal(eventsData, &events)

	// Initialize processes
	processes := make(map[string]*Process)
	for pid, pdata := range topo.Processes {
		processes[pid] = &Process{
			ID:      pid,
			Balance: pdata.InitialBalance,
			IsAlive: true,
		}
	}

	// Build channel adjacency
	channelBuffers := make(map[string]*ChannelBuffer) // "src->dst" -> buffer
	for _, ch := range topo.Channels {
		key := ch.From + "->" + ch.To
		channelBuffers[key] = &ChannelBuffer{}
		processes[ch.To].InChannels = append(processes[ch.To].InChannels, ch.From)
		processes[ch.From].OutChannels = append(processes[ch.From].OutChannels, ch.To)
	}

	// Sort channels for determinism
	for _, p := range processes {
		sort.Strings(p.InChannels)
		sort.Strings(p.OutChannels)
	}

	// Snapshot tracking
	snapshots := make(map[string]*SnapshotContext)

	// Pending markers: when a process sends markers, they go into channel buffers
	// Markers are modeled as special messages in the channel

	// Event log
	var eventLog []EventLogEntry

	// Helper: check if snapshot is complete
	checkSnapshotComplete := func(ctx *SnapshotContext) bool {
		// All processes must have recorded state
		for pid := range processes {
			if _, ok := ctx.ProcessStates[pid]; !ok {
				return false
			}
		}
		// All channels must be captured
		for _, ch := range topo.Channels {
			key := ch.From + "->" + ch.To
			if _, ok := ctx.ChannelStates[key]; !ok {
				return false
			}
		}
		return true
	}

	// Helper: initiate snapshot for a process
	initiateSnapshotForProcess := func(ctx *SnapshotContext, proc *Process) {
		// Record local state
		ctx.ProcessStates[proc.ID] = &ProcessSnapshotState{
			Balance:      proc.Balance,
			LamportClock: proc.LamportClock,
		}

		// Initialize recording and marker tracking
		if ctx.Recording[proc.ID] == nil {
			ctx.Recording[proc.ID] = make(map[string][]Message)
			ctx.RecordingActive[proc.ID] = make(map[string]bool)
			ctx.MarkerReceived[proc.ID] = make(map[string]bool)
		}

		// Start recording on all incoming channels
		for _, src := range proc.InChannels {
			ctx.RecordingActive[proc.ID][src] = true
			ctx.Recording[proc.ID][src] = []Message{}
		}

		// Send markers on all outgoing channels (markers will be processed when receive events happen)
		for _, dst := range proc.OutChannels {
			key := proc.ID + "->" + dst
			channelBuffers[key].Messages = append(channelBuffers[key].Messages, Message{
				MsgID:  "__marker__" + ctx.SnapshotID,
				Amount: 0,
				From:   proc.ID,
				To:     dst,
			})
		}
	}

	// Process events
	for _, event := range events {
		proc := processes[event.Process]

		// Skip events for crashed processes (except recovery)
		if !proc.IsAlive && event.Type != "process_recover" {
			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})
			continue
		}

		switch event.Type {
		case "internal":
			proc.LamportClock++
			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})

		case "send":
			proc.LamportClock++
			to := event.Details["to"].(string)
			amount := int(event.Details["amount"].(float64))
			msgID := event.Details["msg_id"].(string)

			proc.Balance -= amount
			proc.TotalSent++

			key := proc.ID + "->" + to
			channelBuffers[key].Messages = append(channelBuffers[key].Messages, Message{
				MsgID:       msgID,
				Amount:      amount,
				SenderClock: proc.LamportClock,
				From:        proc.ID,
				To:          to,
			})

			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})

		case "receive":
			from := event.Details["from"].(string)
			key := from + "->" + proc.ID

			// Check if this is a marker receive
			isMarker := false
			if v, ok := event.Details["is_marker"]; ok {
				isMarker = v.(bool)
			}

			if isMarker {
				snapID := event.Details["snapshot_id"].(string)
				ctx := snapshots[snapID]
				if ctx == nil {
					continue
				}

				// Remove marker from channel buffer
				buf := channelBuffers[key]
				markerID := "__marker__" + snapID
				for i, msg := range buf.Messages {
					if msg.MsgID == markerID {
						buf.Messages = append(buf.Messages[:i], buf.Messages[i+1:]...)
						break
					}
				}

				// Process marker
				if _, hasState := ctx.ProcessStates[proc.ID]; !hasState {
					// First marker for this snapshot - record state and forward markers
					initiateSnapshotForProcess(ctx, proc)
					// Channel C (from) state is empty (we just started)
					chKey := from + "->" + proc.ID
					ctx.ChannelStates[chKey] = []Message{}
					ctx.RecordingActive[proc.ID][from] = false
					ctx.MarkerReceived[proc.ID][from] = true
				} else {
					// Already recorded state - save channel recording and stop
					chKey := from + "->" + proc.ID
					if ctx.Recording[proc.ID] != nil {
						ctx.ChannelStates[chKey] = ctx.Recording[proc.ID][from]
					} else {
						ctx.ChannelStates[chKey] = []Message{}
					}
					if ctx.RecordingActive[proc.ID] != nil {
						ctx.RecordingActive[proc.ID][from] = false
					}
					if ctx.MarkerReceived[proc.ID] != nil {
						ctx.MarkerReceived[proc.ID][from] = true
					}
				}

				// Check completion
				if !ctx.IsComplete && checkSnapshotComplete(ctx) {
					ctx.IsComplete = true
					ctx.CompletionEventSeq = event.Seq
				}

				proc.LamportClock++
				eventLog = append(eventLog, EventLogEntry{
					Seq:               event.Seq,
					Type:              "receive",
					Process:           event.Process,
					LamportClockAfter: proc.LamportClock,
					Details:           event.Details,
				})

			} else {
				// Normal message receive
				msgID := event.Details["msg_id"].(string)

				// Find and remove message from channel buffer (FIFO)
				buf := channelBuffers[key]
				var msg Message
				found := false
				for i, m := range buf.Messages {
					if m.MsgID == msgID {
						msg = m
						buf.Messages = append(buf.Messages[:i], buf.Messages[i+1:]...)
						found = true
						break
					}
				}

				if !found {
					// Message not in buffer yet (shouldn't happen with valid events)
					proc.LamportClock++
				} else {
					// Lamport clock update on receive
					if msg.SenderClock > proc.LamportClock {
						proc.LamportClock = msg.SenderClock + 1
					} else {
						proc.LamportClock++
					}
					proc.Balance += msg.Amount
					proc.TotalReceived++

					// Record message in any active snapshot recordings
					for snapID, ctx := range snapshots {
						_ = snapID
						if ctx.RecordingActive[proc.ID] != nil && ctx.RecordingActive[proc.ID][from] {
							ctx.Recording[proc.ID][from] = append(ctx.Recording[proc.ID][from], msg)
						}
					}
				}

				eventLog = append(eventLog, EventLogEntry{
					Seq:               event.Seq,
					Type:              event.Type,
					Process:           event.Process,
					LamportClockAfter: proc.LamportClock,
					Details:           event.Details,
				})
			}

		case "snapshot_init":
			proc.LamportClock++
			snapID := event.Details["snapshot_id"].(string)

			ctx := &SnapshotContext{
				SnapshotID:      snapID,
				Initiator:       proc.ID,
				ProcessStates:   make(map[string]*ProcessSnapshotState),
				ChannelStates:   make(map[string][]Message),
				MarkerReceived:  make(map[string]map[string]bool),
				Recording:       make(map[string]map[string][]Message),
				RecordingActive: make(map[string]map[string]bool),
				CompletionEventSeq: -1,
			}
			snapshots[snapID] = ctx

			// Initiate snapshot for this process
			initiateSnapshotForProcess(ctx, proc)

			// Check if any process is currently crashed
			for pid, p := range processes {
				if !p.IsAlive {
					// Mark that this snapshot can't get this process's state
					// It will be marked incomplete unless the process recovers
					_ = pid
				}
			}

			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})

		case "process_fail":
			proc.LamportClock++
			proc.IsAlive = false
			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})

		case "process_recover":
			proc.LamportClock++
			proc.IsAlive = true

			// For any active snapshot that still needs this process's state, record it now
			for _, ctx := range snapshots {
				if _, hasState := ctx.ProcessStates[proc.ID]; !hasState {
					initiateSnapshotForProcess(ctx, proc)
				}
			}

			eventLog = append(eventLog, EventLogEntry{
				Seq:               event.Seq,
				Type:              event.Type,
				Process:           event.Process,
				LamportClockAfter: proc.LamportClock,
				Details:           event.Details,
			})
		}
	}

	// Build snapshot outputs
	var snapshotOutputs []SnapshotOutput
	// Sort snapshot IDs for deterministic output
	var snapIDs []string
	for id := range snapshots {
		snapIDs = append(snapIDs, id)
	}
	sort.Strings(snapIDs)

	for _, snapID := range snapIDs {
		ctx := snapshots[snapID]

		// Determine completeness
		isComplete := checkSnapshotComplete(ctx)

		// Determine consistency (only for complete snapshots)
		isConsistent := false
		if isComplete {
			isConsistent = true // Chandy-Lamport guarantees consistency
		}

		// Compute global virtual time
		gvt := -1
		if isComplete {
			gvt = math.MaxInt64
			for _, ps := range ctx.ProcessStates {
				if ps.LamportClock < gvt {
					gvt = ps.LamportClock
				}
			}
		}

		completionSeq := ctx.CompletionEventSeq
		if !isComplete {
			completionSeq = -1
		}

		// Ensure channel states has entries for all channels
		channelStates := make(map[string][]Message)
		for _, ch := range topo.Channels {
			key := ch.From + "->" + ch.To
			if msgs, ok := ctx.ChannelStates[key]; ok {
				channelStates[key] = msgs
			} else {
				channelStates[key] = []Message{}
			}
		}

		snapshotOutputs = append(snapshotOutputs, SnapshotOutput{
			SnapshotID:         snapID,
			Initiator:          ctx.Initiator,
			ProcessStates:      ctx.ProcessStates,
			ChannelStates:      channelStates,
			IsComplete:         isComplete,
			IsConsistent:        isConsistent,
			CompletionEventSeq: completionSeq,
			GlobalVirtualTime:  gvt,
		})
	}

	// Build final states
	finalStates := make(map[string]*FinalState)
	for pid, proc := range processes {
		finalStates[pid] = &FinalState{
			Balance:       proc.Balance,
			LamportClock:  proc.LamportClock,
			TotalSent:     proc.TotalSent,
			TotalReceived: proc.TotalReceived,
			IsAlive:       proc.IsAlive,
		}
	}

	// Write outputs
	writeJSON("/app/output/snapshots.json", snapshotOutputs)
	writeJSON("/app/output/final_states.json", finalStates)
	writeJSON("/app/output/event_log.json", eventLog)

	fmt.Println("Simulation complete")
}

func writeJSON(path string, data interface{}) {
	out, err := json.MarshalIndent(data, "", "  ")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error marshaling JSON for %s: %v\n", path, err)
		os.Exit(1)
	}
	err = os.WriteFile(path, out, 0644)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error writing %s: %v\n", path, err)
		os.Exit(1)
	}
}

// Ensure unused import is used
var _ = strings.Split
GOEOF

# Initialize Go module
cd /app
go mod init snapshot_sim 2>/dev/null || true

# Run the simulator
go run /app/snapshot_sim.go

echo "Solution completed"
