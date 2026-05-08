#!/bin/bash
set -e

mkdir -p /app/cmd/mlforge
mkdir -p /app/internal/types
mkdir -p /app/internal/checkpoint
mkdir -p /app/internal/timeline
mkdir -p /app/internal/anomaly
mkdir -p /app/internal/lineage
mkdir -p /app/internal/query

###############################################################################
# internal/types/types.go
###############################################################################
cat > /app/internal/types/types.go << 'GOEOF'
package types

type Checkpoint struct {
	Path                 string
	FileName             string
	FileHash             string
	Version              uint16
	NumTensors           uint32
	NumMetadata          uint32
	Signed               bool
	CreationTs           int64
	Tensors              []TensorInfo
	Metadata             map[string]string
	Prov                 Provenance
	HeaderChecksumValid  bool
	TensorChecksumsValid bool
	SignatureValid       *bool
	Issues               []string
}

type TensorInfo struct {
	Name     string
	Dtype    uint8
	Shape    []uint32
	DataSize uint64
}

type Provenance struct {
	GitCommit        string
	DatasetHash      string
	ConfigHash       string
	TrainingTimestamp int64
	TrainingDuration float64
	Framework        string
	FrameworkVersion string
	Epoch            uint32
	GlobalStep       uint64
	LearningRate     float64
	ParentHash       string
}

type RawLogEntry struct {
	Ts       string   `json:"ts"`
	Epoch    int      `json:"epoch"`
	Step     int      `json:"step"`
	Loss     *float64 `json:"loss,omitempty"`
	Lr       *float64 `json:"lr,omitempty"`
	GradNorm *float64 `json:"grad_norm,omitempty"`
	Acc      *float64 `json:"acc,omitempty"`
	Event    string   `json:"event,omitempty"`
	Source   string   `json:"-"`
}

type TimelineEntry struct {
	Ts       string
	Epoch    int
	Step     int
	Loss     *float64
	Lr       *float64
	GradNorm *float64
	Acc      *float64
	Event    string
	Sources  []string
	Conflict bool
}

type TimelineGap struct {
	AfterStep  int
	BeforeStep int
	Epoch      int
	GapSteps   int
	AfterTs    string
	BeforeTs   string
}

type Anomaly struct {
	ID       string
	Type     string
	Severity string
	Epoch    *int
	Step     *int
	Details  map[string]interface{}
	Source   string
}

type LineageNode struct {
	File             string
	FileHash         string
	Epoch            uint32
	GlobalStep       uint64
	CreationTimestamp string
	ParentHash       string
	IsRoot           bool
	IsLeaf           bool
	IsOrphan         bool
}

type LineageEdge struct {
	From     string
	To       string
	FromFile string
	ToFile   string
}

type Config struct {
	File      string
	ModelName string
	Dataset   string
}
GOEOF

###############################################################################
# internal/checkpoint/parser.go
###############################################################################
cat > /app/internal/checkpoint/parser.go << 'GOEOF'
package checkpoint

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"fmt"
	"hash/fnv"
	"math"
	"os"
	"path/filepath"
	"time"

	"mlforge/internal/types"
)

const headerSize = 56

func ParseFile(path string) (*types.Checkpoint, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read file: %w", err)
	}
	if len(data) < headerSize {
		return nil, fmt.Errorf("file too small: %d bytes", len(data))
	}

	magic := string(data[0:4])
	if magic != "MLCK" {
		return nil, fmt.Errorf("invalid magic: %q", magic)
	}
	version := binary.LittleEndian.Uint16(data[4:6])
	if version != 1 {
		return nil, fmt.Errorf("unsupported version: %d", version)
	}
	flags := binary.LittleEndian.Uint16(data[6:8])
	numTensors := binary.LittleEndian.Uint32(data[8:12])
	numMetadata := binary.LittleEndian.Uint32(data[12:16])
	metaOff := binary.LittleEndian.Uint64(data[16:24])
	provOff := binary.LittleEndian.Uint64(data[24:32])
	sigOff := binary.LittleEndian.Uint64(data[32:40])
	creationTs := int64(binary.LittleEndian.Uint64(data[40:48]))
	storedCksum := binary.LittleEndian.Uint64(data[48:56])

	h := fnv.New64a()
	h.Write(data[0:48])
	headerValid := storedCksum == h.Sum64()

	issues := make([]string, 0)
	if !headerValid {
		issues = append(issues, "header_checksum_mismatch")
	}

	off := 56
	tensors := make([]types.TensorInfo, 0, numTensors)
	tensorValid := true
	for i := 0; i < int(numTensors); i++ {
		if off+2 > len(data) {
			return nil, fmt.Errorf("truncated tensor block %d", i)
		}
		nameLen := int(binary.LittleEndian.Uint16(data[off : off+2]))
		off += 2
		if off+nameLen > len(data) {
			return nil, fmt.Errorf("truncated tensor name %d", i)
		}
		name := string(data[off : off+nameLen])
		off += nameLen
		if off+2 > len(data) {
			return nil, fmt.Errorf("truncated tensor header %d", i)
		}
		dtype := data[off]
		off++
		numDims := int(data[off])
		off++
		if off+4*numDims > len(data) {
			return nil, fmt.Errorf("truncated tensor shape %d", i)
		}
		shape := make([]uint32, numDims)
		for d := 0; d < numDims; d++ {
			shape[d] = binary.LittleEndian.Uint32(data[off : off+4])
			off += 4
		}
		if off+8 > len(data) {
			return nil, fmt.Errorf("truncated tensor data size %d", i)
		}
		dataSize := binary.LittleEndian.Uint64(data[off : off+8])
		off += 8
		if off+int(dataSize)+32 > len(data) {
			return nil, fmt.Errorf("truncated tensor data %d", i)
		}
		tensorData := data[off : off+int(dataSize)]
		off += int(dataSize)
		var storedHash [32]byte
		copy(storedHash[:], data[off:off+32])
		off += 32
		computedHash := sha256.Sum256(tensorData)
		if computedHash != storedHash {
			tensorValid = false
			issues = append(issues, fmt.Sprintf("tensor_checksum_mismatch:%s", name))
		}
		tensors = append(tensors, types.TensorInfo{Name: name, Dtype: dtype, Shape: shape, DataSize: dataSize})
	}

	moff := int(metaOff)
	metadata := make(map[string]string)
	for i := 0; i < int(numMetadata); i++ {
		if moff+2 > len(data) {
			break
		}
		kl := int(binary.LittleEndian.Uint16(data[moff : moff+2]))
		moff += 2
		if moff+kl > len(data) {
			break
		}
		key := string(data[moff : moff+kl])
		moff += kl
		if moff+4 > len(data) {
			break
		}
		vl := int(binary.LittleEndian.Uint32(data[moff : moff+4]))
		moff += 4
		if moff+vl > len(data) {
			break
		}
		metadata[key] = string(data[moff : moff+vl])
		moff += vl
	}

	poff := int(provOff)
	if poff+40+32+32+8+8 > len(data) {
		return nil, fmt.Errorf("truncated provenance")
	}
	gitCommit := string(data[poff : poff+40])
	poff += 40
	var dsHash [32]byte
	copy(dsHash[:], data[poff:poff+32])
	poff += 32
	var cfgHash [32]byte
	copy(cfgHash[:], data[poff:poff+32])
	poff += 32
	trainingTs := int64(binary.LittleEndian.Uint64(data[poff : poff+8]))
	poff += 8
	trainingDur := math.Float64frombits(binary.LittleEndian.Uint64(data[poff : poff+8]))
	poff += 8
	if poff+2 > len(data) {
		return nil, fmt.Errorf("truncated provenance framework")
	}
	fwLen := int(binary.LittleEndian.Uint16(data[poff : poff+2]))
	poff += 2
	if poff+fwLen > len(data) {
		return nil, fmt.Errorf("truncated provenance framework name")
	}
	framework := string(data[poff : poff+fwLen])
	poff += fwLen
	if poff+2 > len(data) {
		return nil, fmt.Errorf("truncated provenance fw version len")
	}
	fwvLen := int(binary.LittleEndian.Uint16(data[poff : poff+2]))
	poff += 2
	if poff+fwvLen > len(data) {
		return nil, fmt.Errorf("truncated provenance fw version")
	}
	fwVersion := string(data[poff : poff+fwvLen])
	poff += fwvLen
	if poff+4+8+8+2 > len(data) {
		return nil, fmt.Errorf("truncated provenance tail")
	}
	epoch := binary.LittleEndian.Uint32(data[poff : poff+4])
	poff += 4
	globalStep := binary.LittleEndian.Uint64(data[poff : poff+8])
	poff += 8
	lr := math.Float64frombits(binary.LittleEndian.Uint64(data[poff : poff+8]))
	poff += 8
	phLen := int(binary.LittleEndian.Uint16(data[poff : poff+2]))
	poff += 2
	parentHash := ""
	if phLen > 0 && poff+phLen <= len(data) {
		parentHash = string(data[poff : poff+phLen])
	}

	signed := flags&1 != 0
	var sigValid *bool
	if signed && sigOff > 0 {
		soff := int(sigOff)
		if soff+1+2 <= len(data) {
			algo := data[soff]
			soff++
			sidLen := int(binary.LittleEndian.Uint16(data[soff : soff+2]))
			soff += 2
			if soff+sidLen+2 <= len(data) {
				signerId := string(data[soff : soff+sidLen])
				soff += sidLen
				sLen := int(binary.LittleEndian.Uint16(data[soff : soff+2]))
				soff += 2
				if soff+sLen <= len(data) {
					sig := data[soff : soff+sLen]
					if algo == 0 {
						mac := hmac.New(sha256.New, []byte(signerId))
						mac.Write(data[0:int(sigOff)])
						v := hmac.Equal(mac.Sum(nil), sig)
						sigValid = &v
						if !v {
							issues = append(issues, "signature_invalid")
						}
					}
				}
			}
		}
	}

	fileHash := sha256.Sum256(data)
	_ = time.Now()

	return &types.Checkpoint{
		Path: path, FileName: filepath.Base(path),
		FileHash: fmt.Sprintf("%x", fileHash), Version: version,
		NumTensors: numTensors, NumMetadata: numMetadata, Signed: signed,
		CreationTs: creationTs, Tensors: tensors, Metadata: metadata,
		Prov: types.Provenance{
			GitCommit: gitCommit, DatasetHash: fmt.Sprintf("%x", dsHash),
			ConfigHash: fmt.Sprintf("%x", cfgHash), TrainingTimestamp: trainingTs,
			TrainingDuration: trainingDur, Framework: framework,
			FrameworkVersion: fwVersion, Epoch: epoch, GlobalStep: globalStep,
			LearningRate: lr, ParentHash: parentHash,
		},
		HeaderChecksumValid: headerValid, TensorChecksumsValid: tensorValid,
		SignatureValid: sigValid, Issues: issues,
	}, nil
}

func ScanDir(dir string) ([]*types.Checkpoint, []error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, []error{err}
	}
	var cps []*types.Checkpoint
	var errs []error
	for _, e := range entries {
		if e.IsDir() || filepath.Ext(e.Name()) != ".mlck" {
			continue
		}
		cp, err := ParseFile(filepath.Join(dir, e.Name()))
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", e.Name(), err))
			continue
		}
		cps = append(cps, cp)
	}
	return cps, errs
}
GOEOF

###############################################################################
# internal/timeline/timeline.go
###############################################################################
cat > /app/internal/timeline/timeline.go << 'GOEOF'
package timeline

import (
	"bufio"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"sort"
	"time"

	"mlforge/internal/types"
)

type Result struct {
	Entries           []types.TimelineEntry
	Gaps              []types.TimelineGap
	ConflictsResolved int
}

func ParseShards(dir string) (map[string][]types.RawLogEntry, error) {
	dirEntries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	result := make(map[string][]types.RawLogEntry)
	for _, de := range dirEntries {
		if de.IsDir() || filepath.Ext(de.Name()) != ".jsonl" {
			continue
		}
		f, err := os.Open(filepath.Join(dir, de.Name()))
		if err != nil {
			continue
		}
		var entries []types.RawLogEntry
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			var re types.RawLogEntry
			if json.Unmarshal(sc.Bytes(), &re) == nil {
				re.Source = de.Name()
				entries = append(entries, re)
			}
		}
		f.Close()
		if len(entries) > 0 {
			result[de.Name()] = entries
		}
	}
	return result, nil
}

type ekey struct{ Epoch, Step int }

func Reconstruct(dir string) (*Result, error) {
	shards, err := ParseShards(dir)
	if err != nil {
		return nil, err
	}
	groups := make(map[ekey][]types.RawLogEntry)
	for _, entries := range shards {
		for _, e := range entries {
			k := ekey{e.Epoch, e.Step}
			groups[k] = append(groups[k], e)
		}
	}
	var merged []types.TimelineEntry
	conflicts := 0
	for _, entries := range groups {
		srcSet := map[string]bool{}
		for _, e := range entries {
			srcSet[e.Source] = true
		}
		sources := make([]string, 0, len(srcSet))
		for s := range srcSet {
			sources = append(sources, s)
		}
		sort.Strings(sources)

		if len(entries) == 1 {
			e := entries[0]
			merged = append(merged, types.TimelineEntry{
				Ts: e.Ts, Epoch: e.Epoch, Step: e.Step, Loss: e.Loss,
				Lr: e.Lr, GradNorm: e.GradNorm, Acc: e.Acc, Event: e.Event,
				Sources: sources, Conflict: false,
			})
		} else {
			identical := true
			for i := 1; i < len(entries); i++ {
				if !metricsEq(entries[0], entries[i]) {
					identical = false
					break
				}
			}
			if identical {
				e := entries[0]
				merged = append(merged, types.TimelineEntry{
					Ts: e.Ts, Epoch: e.Epoch, Step: e.Step, Loss: e.Loss,
					Lr: e.Lr, GradNorm: e.GradNorm, Acc: e.Acc, Event: e.Event,
					Sources: sources, Conflict: false,
				})
			} else {
				best := entries[0]
				bestT, _ := time.Parse(time.RFC3339, best.Ts)
				for i := 1; i < len(entries); i++ {
					t, _ := time.Parse(time.RFC3339, entries[i].Ts)
					if t.After(bestT) {
						best = entries[i]
						bestT = t
					}
				}
				merged = append(merged, types.TimelineEntry{
					Ts: best.Ts, Epoch: best.Epoch, Step: best.Step, Loss: best.Loss,
					Lr: best.Lr, GradNorm: best.GradNorm, Acc: best.Acc, Event: best.Event,
					Sources: sources, Conflict: true,
				})
				conflicts++
			}
		}
	}
	sort.Slice(merged, func(i, j int) bool {
		if merged[i].Epoch != merged[j].Epoch {
			return merged[i].Epoch < merged[j].Epoch
		}
		return merged[i].Step < merged[j].Step
	})
	var gaps []types.TimelineGap
	for i := 1; i < len(merged); i++ {
		if merged[i].Epoch == merged[i-1].Epoch {
			d := merged[i].Step - merged[i-1].Step
			if d > 100 {
				gaps = append(gaps, types.TimelineGap{
					AfterStep: merged[i-1].Step, BeforeStep: merged[i].Step,
					Epoch: merged[i].Epoch, GapSteps: d,
					AfterTs: merged[i-1].Ts, BeforeTs: merged[i].Ts,
				})
			}
		}
	}
	return &Result{Entries: merged, Gaps: gaps, ConflictsResolved: conflicts}, nil
}

func metricsEq(a, b types.RawLogEntry) bool {
	return fpEq(a.Loss, b.Loss) && fpEq(a.Lr, b.Lr) && fpEq(a.GradNorm, b.GradNorm) && fpEq(a.Acc, b.Acc)
}
func fpEq(a, b *float64) bool {
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	return math.Abs(*a-*b) < 1e-9
}
GOEOF

###############################################################################
# internal/anomaly/detector.go
###############################################################################
cat > /app/internal/anomaly/detector.go << 'GOEOF'
package anomaly

import (
	"fmt"
	"math"
	"sort"
	"time"

	"mlforge/internal/types"
)

var sevOrder = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3}

func Detect(checkpoints []*types.Checkpoint, entries []types.TimelineEntry) []types.Anomaly {
	var all []types.Anomaly
	all = append(all, gradientSpikes(entries)...)
	all = append(all, lossDivergence(entries)...)
	all = append(all, lrAnomalies(entries)...)
	all = append(all, metricRegression(entries)...)
	all = append(all, checkpointIssues(checkpoints)...)
	all = append(all, provenanceBreaks(checkpoints)...)
	all = append(all, trainingGaps(entries)...)
	all = append(all, datasetHashInconsistency(checkpoints)...)

	sort.SliceStable(all, func(i, j int) bool {
		si, sj := sevOrder[all[i].Severity], sevOrder[all[j].Severity]
		if si != sj {
			return si < sj
		}
		ei, ej := 1<<30, 1<<30
		if all[i].Epoch != nil {
			ei = *all[i].Epoch
		}
		if all[j].Epoch != nil {
			ej = *all[j].Epoch
		}
		if ei != ej {
			return ei < ej
		}
		sti, stj := 1<<30, 1<<30
		if all[i].Step != nil {
			sti = *all[i].Step
		}
		if all[j].Step != nil {
			stj = *all[j].Step
		}
		return sti < stj
	})
	for i := range all {
		all[i].ID = fmt.Sprintf("ANOM-%03d", i+1)
	}
	return all
}

func gradientSpikes(entries []types.TimelineEntry) []types.Anomaly {
	const w = 50
	type gn struct {
		v float64
		e types.TimelineEntry
	}
	var gs []gn
	for _, e := range entries {
		if e.GradNorm != nil {
			gs = append(gs, gn{*e.GradNorm, e})
		}
	}
	var out []types.Anomaly
	for i := w; i < len(gs); i++ {
		sum, sumSq := 0.0, 0.0
		for j := i - w; j < i; j++ {
			sum += gs[j].v
		}
		mean := sum / float64(w)
		for j := i - w; j < i; j++ {
			d := gs[j].v - mean
			sumSq += d * d
		}
		sd := math.Sqrt(sumSq / float64(w))
		if sd < 1e-9 {
			continue
		}
		z := (gs[i].v - mean) / sd
		if z > 3.0 {
			sev := "medium"
			if z > 5.0 {
				sev = "high"
			}
			ep, st := gs[i].e.Epoch, gs[i].e.Step
			src := ""
			if len(gs[i].e.Sources) > 0 {
				src = gs[i].e.Sources[0]
			}
			out = append(out, types.Anomaly{
				Type: "gradient_spike", Severity: sev, Epoch: &ep, Step: &st,
				Details: map[string]interface{}{
					"observed": gs[i].v, "window_mean": mean,
					"window_stddev": sd, "z_score": z,
				}, Source: src,
			})
		}
	}
	return out
}

func lossDivergence(entries []types.TimelineEntry) []types.Anomaly {
	const w = 50
	type le struct {
		v float64
		e types.TimelineEntry
	}
	var ls []le
	for _, e := range entries {
		if e.Loss != nil {
			ls = append(ls, le{*e.Loss, e})
		}
	}
	var out []types.Anomaly
	for i := w; i < len(ls); i++ {
		start, end := ls[i-w].v, ls[i].v
		if math.Abs(start) <= 1e-6 {
			continue
		}
		inc := (end - start) / math.Abs(start)
		if inc > 1.0 {
			sev := "high"
			if inc > 5.0 {
				sev = "critical"
			}
			ep, st := ls[i].e.Epoch, ls[i].e.Step
			src := ""
			if len(ls[i].e.Sources) > 0 {
				src = ls[i].e.Sources[0]
			}
			out = append(out, types.Anomaly{
				Type: "loss_divergence", Severity: sev, Epoch: &ep, Step: &st,
				Details: map[string]interface{}{
					"loss_start": start, "loss_end": end, "increase_ratio": inc,
					"window_start_step": ls[i-w].e.Step, "window_end_step": ls[i].e.Step,
				}, Source: src,
			})
		}
	}
	return out
}

func lrAnomalies(entries []types.TimelineEntry) []types.Anomaly {
	var out []types.Anomaly
	var prev *float64
	for _, e := range entries {
		if e.Lr == nil {
			continue
		}
		if prev != nil && *e.Lr > *prev && e.Event != "epoch_end" {
			ep, st := e.Epoch, e.Step
			src := ""
			if len(e.Sources) > 0 {
				src = e.Sources[0]
			}
			out = append(out, types.Anomaly{
				Type: "lr_anomaly", Severity: "medium", Epoch: &ep, Step: &st,
				Details: map[string]interface{}{
					"prev_lr": *prev, "curr_lr": *e.Lr, "step": e.Step,
				}, Source: src,
			})
		}
		prev = e.Lr
	}
	return out
}

func metricRegression(entries []types.TimelineEntry) []types.Anomaly {
	var out []types.Anomaly
	var cps []types.TimelineEntry
	for _, e := range entries {
		if e.Event == "checkpoint" {
			cps = append(cps, e)
		}
	}
	for i := 1; i < len(cps); i++ {
		if cps[i-1].Acc == nil || cps[i].Acc == nil {
			continue
		}
		drop := *cps[i-1].Acc - *cps[i].Acc
		if drop > 0.15 {
			ep, st := cps[i].Epoch, cps[i].Step
			src := ""
			if len(cps[i].Sources) > 0 {
				src = cps[i].Sources[0]
			}
			out = append(out, types.Anomaly{
				Type: "metric_regression", Severity: "high", Epoch: &ep, Step: &st,
				Details: map[string]interface{}{
					"prev_acc": *cps[i-1].Acc, "curr_acc": *cps[i].Acc, "drop": drop,
					"prev_checkpoint": fmt.Sprintf("epoch%d_step%d", cps[i-1].Epoch, cps[i-1].Step),
					"curr_checkpoint": fmt.Sprintf("epoch%d_step%d", cps[i].Epoch, cps[i].Step),
				}, Source: src,
			})
		}
	}
	return out
}

func checkpointIssues(checkpoints []*types.Checkpoint) []types.Anomaly {
	var out []types.Anomaly
	for _, cp := range checkpoints {
		if !cp.HeaderChecksumValid {
			out = append(out, types.Anomaly{
				Type: "header_checksum_mismatch", Severity: "critical",
				Details: map[string]interface{}{"file": cp.FileName},
				Source: cp.FileName,
			})
		}
		for _, issue := range cp.Issues {
			prefix := "tensor_checksum_mismatch:"
			if len(issue) > len(prefix) && issue[:len(prefix)] == prefix {
				tn := issue[len(prefix):]
				out = append(out, types.Anomaly{
					Type: "tensor_checksum_mismatch", Severity: "critical",
					Details: map[string]interface{}{
						"file": cp.FileName, "tensor_name": tn,
					}, Source: cp.FileName,
				})
			}
		}
		if cp.SignatureValid != nil && !*cp.SignatureValid {
			out = append(out, types.Anomaly{
				Type: "signature_invalid", Severity: "critical",
				Details: map[string]interface{}{"file": cp.FileName, "valid": false},
				Source: cp.FileName,
			})
		}
	}
	return out
}

func provenanceBreaks(checkpoints []*types.Checkpoint) []types.Anomaly {
	hset := map[string]bool{}
	for _, cp := range checkpoints {
		hset[cp.FileHash] = true
	}
	var out []types.Anomaly
	for _, cp := range checkpoints {
		if cp.Prov.ParentHash != "" && !hset[cp.Prov.ParentHash] {
			out = append(out, types.Anomaly{
				Type: "provenance_chain_break", Severity: "high",
				Details: map[string]interface{}{
					"file": cp.FileName, "parent_hash": cp.Prov.ParentHash, "found": false,
				}, Source: cp.FileName,
			})
		}
	}
	return out
}

func trainingGaps(entries []types.TimelineEntry) []types.Anomaly {
	var out []types.Anomaly
	for i := 1; i < len(entries); i++ {
		if entries[i].Epoch != entries[i-1].Epoch {
			continue
		}
		t1, e1 := time.Parse(time.RFC3339, entries[i-1].Ts)
		t2, e2 := time.Parse(time.RFC3339, entries[i].Ts)
		if e1 != nil || e2 != nil {
			continue
		}
		gap := t2.Sub(t1).Seconds()
		if gap > 7200 {
			ep := entries[i].Epoch
			src := ""
			if len(entries[i].Sources) > 0 {
				src = entries[i].Sources[0]
			}
			out = append(out, types.Anomaly{
				Type: "training_gap", Severity: "low", Epoch: &ep,
				Details: map[string]interface{}{
					"after_step": entries[i-1].Step, "before_step": entries[i].Step,
					"after_ts": entries[i-1].Ts, "before_ts": entries[i].Ts,
					"gap_seconds": gap,
				}, Source: src,
			})
		}
	}
	return out
}

func datasetHashInconsistency(checkpoints []*types.Checkpoint) []types.Anomaly {
	byHash := map[string]*types.Checkpoint{}
	for _, cp := range checkpoints {
		byHash[cp.FileHash] = cp
	}
	visited := map[string]bool{}
	var out []types.Anomaly
	for _, cp := range checkpoints {
		if visited[cp.FileHash] {
			continue
		}
		var chain []*types.Checkpoint
		cur := cp
		for cur != nil && !visited[cur.FileHash] {
			visited[cur.FileHash] = true
			chain = append(chain, cur)
			if cur.Prov.ParentHash != "" {
				cur = byHash[cur.Prov.ParentHash]
			} else {
				cur = nil
			}
		}
		hs := map[string]bool{}
		for _, c := range chain {
			hs[c.Prov.DatasetHash] = true
		}
		if len(hs) > 1 {
			var files, hashes []string
			for _, c := range chain {
				files = append(files, c.FileName)
			}
			for h := range hs {
				hashes = append(hashes, h)
			}
			sort.Strings(hashes)
			out = append(out, types.Anomaly{
				Type: "dataset_hash_inconsistency", Severity: "high",
				Details: map[string]interface{}{"files": files, "hashes": hashes},
				Source: files[0],
			})
		}
	}
	return out
}
GOEOF

###############################################################################
# internal/lineage/lineage.go
###############################################################################
cat > /app/internal/lineage/lineage.go << 'GOEOF'
package lineage

import (
	"sort"
	"time"

	"mlforge/internal/types"
)

type Graph struct {
	Nodes            []types.LineageNode
	Edges            []types.LineageEdge
	Roots            []string
	Leaves           []string
	Orphans          []string
	TopologicalOrder []string
	Cycles           [][]string
}

func Build(checkpoints []*types.Checkpoint) *Graph {
	g := &Graph{
		Nodes:            make([]types.LineageNode, 0),
		Edges:            make([]types.LineageEdge, 0),
		Roots:            make([]string, 0),
		Leaves:           make([]string, 0),
		Orphans:          make([]string, 0),
		TopologicalOrder: make([]string, 0),
		Cycles:           make([][]string, 0),
	}
	if len(checkpoints) == 0 {
		return g
	}

	byHash := map[string]*types.Checkpoint{}
	children := map[string][]string{}
	for _, cp := range checkpoints {
		byHash[cp.FileHash] = cp
	}
	for _, cp := range checkpoints {
		if cp.Prov.ParentHash == "" {
			continue
		}
		if _, ok := byHash[cp.Prov.ParentHash]; ok {
			children[cp.Prov.ParentHash] = append(children[cp.Prov.ParentHash], cp.FileHash)
			g.Edges = append(g.Edges, types.LineageEdge{
				From: cp.Prov.ParentHash, To: cp.FileHash,
				FromFile: byHash[cp.Prov.ParentHash].FileName, ToFile: cp.FileName,
			})
		}
	}
	sort.Slice(g.Edges, func(i, j int) bool {
		if g.Edges[i].From != g.Edges[j].From {
			return g.Edges[i].From < g.Edges[j].From
		}
		return g.Edges[i].To < g.Edges[j].To
	})

	orphanSet := map[string]bool{}
	for _, cp := range checkpoints {
		isRoot := cp.Prov.ParentHash == ""
		isOrphan := cp.Prov.ParentHash != "" && byHash[cp.Prov.ParentHash] == nil
		isLeaf := len(children[cp.FileHash]) == 0
		if isRoot {
			g.Roots = append(g.Roots, cp.FileHash)
		}
		if isOrphan {
			g.Orphans = append(g.Orphans, cp.FileHash)
			orphanSet[cp.FileHash] = true
		}
		if isLeaf {
			g.Leaves = append(g.Leaves, cp.FileHash)
		}
		g.Nodes = append(g.Nodes, types.LineageNode{
			File: cp.FileName, FileHash: cp.FileHash,
			Epoch: cp.Prov.Epoch, GlobalStep: cp.Prov.GlobalStep,
			CreationTimestamp: time.Unix(cp.CreationTs, 0).UTC().Format(time.RFC3339),
			ParentHash: cp.Prov.ParentHash, IsRoot: isRoot, IsLeaf: isLeaf, IsOrphan: isOrphan,
		})
	}
	sort.Slice(g.Nodes, func(i, j int) bool {
		return g.Nodes[i].CreationTimestamp < g.Nodes[j].CreationTimestamp
	})
	sort.Strings(g.Roots)
	sort.Strings(g.Leaves)
	sort.Strings(g.Orphans)

	// Cycle detection
	const (
		white = 0
		gray  = 1
		black = 2
	)
	color := map[string]int{}
	var stack []string
	var dfs func(string)
	dfs = func(n string) {
		color[n] = gray
		stack = append(stack, n)
		for _, ch := range children[n] {
			if color[ch] == gray {
				for si, sn := range stack {
					if sn == ch {
						cyc := make([]string, len(stack)-si)
						copy(cyc, stack[si:])
						g.Cycles = append(g.Cycles, cyc)
						break
					}
				}
			} else if color[ch] == white {
				dfs(ch)
			}
		}
		stack = stack[:len(stack)-1]
		color[n] = black
	}
	for _, cp := range checkpoints {
		if color[cp.FileHash] == white {
			dfs(cp.FileHash)
		}
	}

	// Topological sort via Kahn's for non-orphan nodes
	if len(g.Cycles) == 0 {
		inDeg := map[string]int{}
		nonOrphan := map[string]bool{}
		for _, cp := range checkpoints {
			if !orphanSet[cp.FileHash] {
				nonOrphan[cp.FileHash] = true
				inDeg[cp.FileHash] = 0
			}
		}
		for _, e := range g.Edges {
			if nonOrphan[e.To] {
				inDeg[e.To]++
			}
		}
		var queue []string
		for h := range nonOrphan {
			if inDeg[h] == 0 {
				queue = append(queue, h)
			}
		}
		sort.Slice(queue, func(i, j int) bool {
			return byHash[queue[i]].CreationTs < byHash[queue[j]].CreationTs
		})
		var topo []string
		for len(queue) > 0 {
			node := queue[0]
			queue = queue[1:]
			topo = append(topo, node)
			var next []string
			for _, ch := range children[node] {
				if !nonOrphan[ch] {
					continue
				}
				inDeg[ch]--
				if inDeg[ch] == 0 {
					next = append(next, ch)
				}
			}
			sort.Slice(next, func(i, j int) bool {
				return byHash[next[i]].CreationTs < byHash[next[j]].CreationTs
			})
			queue = append(queue, next...)
		}
		g.TopologicalOrder = topo
	}
	return g
}
GOEOF

###############################################################################
# internal/query/engine.go
###############################################################################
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

type cond struct {
	field, op, value string
}
type expr struct {
	orGroups [][]cond
}

func tokenize(s string) ([]string, error) {
	var toks []string
	i := 0
	for i < len(s) {
		if s[i] == ' ' || s[i] == '\t' {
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
		for j < len(s) && s[j] != ' ' && s[j] != '\t' && s[j] != '>' && s[j] != '<' && s[j] != '=' && s[j] != '!' {
			j++
		}
		toks = append(toks, s[i:j])
		i = j
	}
	return toks, nil
}

func parse(tokens []string) (*expr, error) {
	pos := 0
	e := &expr{}
	g, err := parseAnd(tokens, &pos)
	if err != nil {
		return nil, err
	}
	e.orGroups = append(e.orGroups, g)
	for pos < len(tokens) && strings.ToUpper(tokens[pos]) == "OR" {
		pos++
		g, err = parseAnd(tokens, &pos)
		if err != nil {
			return nil, err
		}
		e.orGroups = append(e.orGroups, g)
	}
	if pos < len(tokens) {
		return nil, fmt.Errorf("unexpected token: %s", tokens[pos])
	}
	return e, nil
}

func parseAnd(tokens []string, pos *int) ([]cond, error) {
	var g []cond
	c, err := parseCond(tokens, pos)
	if err != nil {
		return nil, err
	}
	g = append(g, c)
	for *pos < len(tokens) && strings.ToUpper(tokens[*pos]) == "AND" {
		*pos++
		c, err = parseCond(tokens, pos)
		if err != nil {
			return nil, err
		}
		g = append(g, c)
	}
	return g, nil
}

var validFields = map[string]bool{
	"step": true, "epoch": true, "loss": true, "lr": true,
	"grad_norm": true, "acc": true, "event": true, "ts": true,
}
var validOps = map[string]bool{">": true, "<": true, ">=": true, "<=": true, "==": true, "!=": true}

func parseCond(tokens []string, pos *int) (cond, error) {
	if *pos+2 >= len(tokens) {
		return cond{}, fmt.Errorf("incomplete condition")
	}
	f := tokens[*pos]
	*pos++
	o := tokens[*pos]
	*pos++
	v := tokens[*pos]
	*pos++
	if !validFields[f] {
		return cond{}, fmt.Errorf("unknown field: %s", f)
	}
	if !validOps[o] {
		return cond{}, fmt.Errorf("invalid operator: %s", o)
	}
	if f == "event" && o != "==" && o != "!=" {
		return cond{}, fmt.Errorf("event only supports == and !=")
	}
	return cond{f, o, v}, nil
}

func Execute(entries []types.TimelineEntry, qs string) ([]types.TimelineEntry, error) {
	toks, err := tokenize(qs)
	if err != nil {
		return nil, err
	}
	e, err := parse(toks)
	if err != nil {
		return nil, err
	}
	var res []types.TimelineEntry
	for _, ent := range entries {
		if eval(e, ent) {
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

func eval(e *expr, ent types.TimelineEntry) bool {
	for _, g := range e.orGroups {
		ok := true
		for _, c := range g {
			if !evalC(c, ent) {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

func evalC(c cond, e types.TimelineEntry) bool {
	switch c.field {
	case "step":
		v, err := strconv.Atoi(c.value)
		if err != nil {
			return false
		}
		return cmpI(e.Step, c.op, v)
	case "epoch":
		v, err := strconv.Atoi(c.value)
		if err != nil {
			return false
		}
		return cmpI(e.Epoch, c.op, v)
	case "loss":
		if e.Loss == nil {
			return false
		}
		v, _ := strconv.ParseFloat(c.value, 64)
		return cmpF(*e.Loss, c.op, v)
	case "lr":
		if e.Lr == nil {
			return false
		}
		v, _ := strconv.ParseFloat(c.value, 64)
		return cmpF(*e.Lr, c.op, v)
	case "grad_norm":
		if e.GradNorm == nil {
			return false
		}
		v, _ := strconv.ParseFloat(c.value, 64)
		return cmpF(*e.GradNorm, c.op, v)
	case "acc":
		if e.Acc == nil {
			return false
		}
		v, _ := strconv.ParseFloat(c.value, 64)
		return cmpF(*e.Acc, c.op, v)
	case "event":
		val := strings.Trim(c.value, "\"")
		if c.op == "==" {
			return e.Event == val
		}
		return e.Event != val
	case "ts":
		val := strings.Trim(c.value, "\"")
		t1, e1 := time.Parse(time.RFC3339, e.Ts)
		t2, e2 := time.Parse(time.RFC3339, val)
		if e1 != nil || e2 != nil {
			return false
		}
		return cmpT(t1, c.op, t2)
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

###############################################################################
# cmd/mlforge/main.go
###############################################################################
cat > /app/cmd/mlforge/main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"mlforge/internal/anomaly"
	"mlforge/internal/checkpoint"
	"mlforge/internal/lineage"
	"mlforge/internal/query"
	"mlforge/internal/timeline"
	"mlforge/internal/types"
)

func main() {
	args, _ := parseArgs()
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: mlforge <command> <evidence-dir> [flags]\n")
		os.Exit(1)
	}
	cmd, dir := args[0], args[1]
	if _, err := os.Stat(dir); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "Error: directory does not exist: %s\n", dir)
		os.Exit(1)
	}
	var result interface{}
	var err error
	switch cmd {
	case "ingest":
		result, err = buildIngest(dir)
	case "timeline":
		result, err = buildTimeline(dir)
	case "verify":
		result, err = buildVerify(dir)
	case "detect":
		result, err = buildDetect(dir)
	case "lineage":
		result, err = buildLineage(dir)
	case "query":
		if len(args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: mlforge query <dir> \"<expression>\"\n")
			os.Exit(1)
		}
		result, err = buildQuery(dir, args[2])
	case "report":
		result, err = buildReport(dir)
	default:
		fmt.Fprintf(os.Stderr, "Unknown command: %s\n", cmd)
		os.Exit(1)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(1)
	}
	data, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(data))
}

type cliFlags struct {
	format  string
	verbose bool
}

func parseArgs() ([]string, cliFlags) {
	f := cliFlags{format: "json"}
	var a []string
	for i := 1; i < len(os.Args); i++ {
		switch os.Args[i] {
		case "--format":
			if i+1 < len(os.Args) {
				f.format = os.Args[i+1]
				i++
			}
		case "--verbose":
			f.verbose = true
		default:
			a = append(a, os.Args[i])
		}
	}
	return a, f
}

func buildIngest(dir string) (interface{}, error) {
	cps, _ := checkpoint.ScanDir(dir)
	shards, _ := timeline.ParseShards(dir)
	cfgs := scanConfigs(dir)

	cpList := make([]interface{}, 0)
	for _, cp := range cps {
		cpList = append(cpList, map[string]interface{}{
			"file": cp.FileName, "file_hash": cp.FileHash,
			"version": cp.Version, "num_tensors": cp.NumTensors,
			"num_metadata": cp.NumMetadata, "signed": cp.Signed,
			"creation_timestamp": time.Unix(cp.CreationTs, 0).UTC().Format(time.RFC3339),
			"provenance": map[string]interface{}{
				"epoch": cp.Prov.Epoch, "global_step": cp.Prov.GlobalStep,
				"framework": cp.Prov.Framework, "framework_version": cp.Prov.FrameworkVersion,
				"parent_hash": cp.Prov.ParentHash,
			},
		})
	}
	sort.Slice(cpList, func(i, j int) bool {
		return cpList[i].(map[string]interface{})["creation_timestamp"].(string) <
			cpList[j].(map[string]interface{})["creation_timestamp"].(string)
	})

	shardList := make([]interface{}, 0)
	for name, entries := range shards {
		if len(entries) == 0 {
			continue
		}
		minS, maxS, minE, maxE := entries[0].Step, entries[0].Step, entries[0].Epoch, entries[0].Epoch
		var times []time.Time
		for _, e := range entries {
			if e.Step < minS { minS = e.Step }
			if e.Step > maxS { maxS = e.Step }
			if e.Epoch < minE { minE = e.Epoch }
			if e.Epoch > maxE { maxE = e.Epoch }
			if t, err := time.Parse(time.RFC3339, e.Ts); err == nil {
				times = append(times, t)
			}
		}
		sort.Slice(times, func(i, j int) bool { return times[i].Before(times[j]) })
		tr := make([]string, 0)
		if len(times) > 0 {
			tr = []string{times[0].Format(time.RFC3339), times[len(times)-1].Format(time.RFC3339)}
		}
		shardList = append(shardList, map[string]interface{}{
			"file": name, "entries": len(entries),
			"step_range": []int{minS, maxS}, "epoch_range": []int{minE, maxE},
			"time_range": tr,
		})
	}
	sort.Slice(shardList, func(i, j int) bool {
		return shardList[i].(map[string]interface{})["file"].(string) <
			shardList[j].(map[string]interface{})["file"].(string)
	})

	cfgList := make([]interface{}, 0)
	for _, c := range cfgs {
		cfgList = append(cfgList, map[string]interface{}{
			"file": c.File, "model_name": c.ModelName, "dataset": c.Dataset,
		})
	}
	sort.Slice(cfgList, func(i, j int) bool {
		return cfgList[i].(map[string]interface{})["file"].(string) <
			cfgList[j].(map[string]interface{})["file"].(string)
	})

	return map[string]interface{}{
		"status": "ok", "evidence_dir": dir,
		"artifacts": map[string]interface{}{
			"checkpoints": cpList, "log_shards": shardList, "configs": cfgList,
		},
		"totals": map[string]interface{}{
			"checkpoints": len(cpList), "log_shards": len(shardList), "configs": len(cfgList),
		},
	}, nil
}

func tlEntryMap(e types.TimelineEntry) map[string]interface{} {
	m := map[string]interface{}{
		"ts": e.Ts, "epoch": e.Epoch, "step": e.Step,
		"sources": e.Sources, "conflict": e.Conflict,
	}
	if e.Loss != nil { m["loss"] = *e.Loss }
	if e.Lr != nil { m["lr"] = *e.Lr }
	if e.GradNorm != nil { m["grad_norm"] = *e.GradNorm }
	if e.Acc != nil { m["acc"] = *e.Acc }
	if e.Event != "" { m["event"] = e.Event }
	return m
}

func buildTimeline(dir string) (interface{}, error) {
	r, err := timeline.Reconstruct(dir)
	if err != nil {
		return nil, err
	}
	entries := make([]interface{}, 0, len(r.Entries))
	epochSet := map[int]bool{}
	minStep, maxStep := 0, 0
	var minTs, maxTs string
	for i, e := range r.Entries {
		entries = append(entries, tlEntryMap(e))
		epochSet[e.Epoch] = true
		if i == 0 || e.Step < minStep { minStep = e.Step }
		if i == 0 || e.Step > maxStep { maxStep = e.Step }
		if i == 0 || e.Ts < minTs { minTs = e.Ts }
		if i == 0 || e.Ts > maxTs { maxTs = e.Ts }
	}
	gaps := make([]interface{}, 0)
	for _, g := range r.Gaps {
		gaps = append(gaps, map[string]interface{}{
			"after_step": g.AfterStep, "before_step": g.BeforeStep,
			"epoch": g.Epoch, "gap_steps": g.GapSteps,
			"after_ts": g.AfterTs, "before_ts": g.BeforeTs,
		})
	}
	tr := make([]string, 0)
	if len(r.Entries) > 0 {
		tr = []string{minTs, maxTs}
	}
	sr := []int{minStep, maxStep}
	if len(r.Entries) == 0 {
		sr = []int{0, 0}
	}
	return map[string]interface{}{
		"status": "ok", "total_entries": len(r.Entries),
		"total_epochs": len(epochSet), "step_range": sr,
		"time_range": tr, "conflicts_resolved": r.ConflictsResolved,
		"gaps": gaps, "entries": entries,
	}, nil
}

func buildVerify(dir string) (interface{}, error) {
	cps, _ := checkpoint.ScanDir(dir)
	valid, invalid := 0, 0
	cpList := make([]interface{}, 0)
	for _, cp := range cps {
		isValid := cp.HeaderChecksumValid && cp.TensorChecksumsValid
		if cp.SignatureValid != nil && !*cp.SignatureValid {
			isValid = false
		}
		var sv interface{}
		if cp.SignatureValid != nil {
			sv = *cp.SignatureValid
		}
		iss := cp.Issues
		if iss == nil {
			iss = []string{}
		}
		cpList = append(cpList, map[string]interface{}{
			"file": cp.FileName, "valid": isValid,
			"header_checksum_valid": cp.HeaderChecksumValid,
			"tensor_checksums_valid": cp.TensorChecksumsValid,
			"signature_valid": sv, "provenance_valid": true,
			"issues": iss,
		})
		if isValid {
			valid++
		} else {
			invalid++
		}
	}
	sort.Slice(cpList, func(i, j int) bool {
		return cpList[i].(map[string]interface{})["file"].(string) <
			cpList[j].(map[string]interface{})["file"].(string)
	})
	return map[string]interface{}{
		"status": "ok", "checkpoints": cpList,
		"summary": map[string]interface{}{"total": len(cpList), "valid": valid, "invalid": invalid},
	}, nil
}

func buildDetect(dir string) (interface{}, error) {
	cps, _ := checkpoint.ScanDir(dir)
	tlR, _ := timeline.Reconstruct(dir)
	var entries []types.TimelineEntry
	if tlR != nil {
		entries = tlR.Entries
	}
	anoms := anomaly.Detect(cps, entries)
	aList := make([]interface{}, 0)
	bySev := map[string]int{}
	byType := map[string]int{}
	for _, a := range anoms {
		m := map[string]interface{}{
			"id": a.ID, "type": a.Type, "severity": a.Severity,
			"details": a.Details, "source": a.Source,
		}
		if a.Epoch != nil { m["epoch"] = *a.Epoch }
		if a.Step != nil { m["step"] = *a.Step }
		aList = append(aList, m)
		bySev[a.Severity]++
		byType[a.Type]++
	}
	return map[string]interface{}{
		"status": "ok", "anomalies": aList,
		"summary": map[string]interface{}{
			"total": len(anoms), "by_severity": bySev, "by_type": byType,
		},
	}, nil
}

func buildLineage(dir string) (interface{}, error) {
	cps, _ := checkpoint.ScanDir(dir)
	g := lineage.Build(cps)
	nList := make([]interface{}, 0)
	for _, n := range g.Nodes {
		nList = append(nList, map[string]interface{}{
			"file": n.File, "file_hash": n.FileHash,
			"epoch": n.Epoch, "global_step": n.GlobalStep,
			"creation_timestamp": n.CreationTimestamp, "parent_hash": n.ParentHash,
			"is_root": n.IsRoot, "is_leaf": n.IsLeaf, "is_orphan": n.IsOrphan,
		})
	}
	eList := make([]interface{}, 0)
	for _, e := range g.Edges {
		eList = append(eList, map[string]interface{}{
			"from": e.From, "to": e.To, "from_file": e.FromFile, "to_file": e.ToFile,
		})
	}
	return map[string]interface{}{
		"status": "ok", "nodes": nList, "edges": eList,
		"roots": g.Roots, "leaves": g.Leaves, "orphans": g.Orphans,
		"topological_order": g.TopologicalOrder, "cycles": g.Cycles,
	}, nil
}

func buildQuery(dir, qs string) (interface{}, error) {
	tlR, err := timeline.Reconstruct(dir)
	if err != nil {
		return nil, err
	}
	matches, err := query.Execute(tlR.Entries, qs)
	if err != nil {
		return nil, err
	}
	entries := make([]interface{}, 0)
	for _, e := range matches {
		entries = append(entries, tlEntryMap(e))
	}
	return map[string]interface{}{
		"status": "ok", "query": qs, "matches": len(matches), "entries": entries,
	}, nil
}

func buildReport(dir string) (interface{}, error) {
	r := map[string]interface{}{
		"version": "1.0", "generated_at": time.Now().UTC().Format(time.RFC3339),
		"evidence_dir": dir,
	}
	sections := []struct{ key, name string }{
		{"ingest", "ingest"}, {"timeline", "timeline"}, {"verify", "verify"},
		{"detect", "detect"}, {"lineage", "lineage"},
	}
	builders := map[string]func(string) (interface{}, error){
		"ingest": buildIngest, "timeline": buildTimeline, "verify": buildVerify,
		"detect": buildDetect, "lineage": buildLineage,
	}
	for _, s := range sections {
		if v, err := builders[s.key](dir); err == nil {
			r[s.key] = v
		} else {
			r[s.key] = map[string]interface{}{"status": "error", "message": err.Error()}
		}
	}
	return r, nil
}

func scanConfigs(dir string) []types.Config {
	dirEntries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var cfgs []types.Config
	for _, de := range dirEntries {
		if de.IsDir() || !strings.HasPrefix(de.Name(), "config_") || !strings.HasSuffix(de.Name(), ".json") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, de.Name()))
		if err != nil {
			continue
		}
		var raw map[string]interface{}
		if json.Unmarshal(data, &raw) != nil {
			continue
		}
		c := types.Config{File: de.Name()}
		if v, ok := raw["model_name"].(string); ok {
			c.ModelName = v
		}
		if v, ok := raw["dataset"].(string); ok {
			c.Dataset = v
		}
		cfgs = append(cfgs, c)
	}
	return cfgs
}
GOEOF

###############################################################################
# Build
###############################################################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "mlforge built successfully"
