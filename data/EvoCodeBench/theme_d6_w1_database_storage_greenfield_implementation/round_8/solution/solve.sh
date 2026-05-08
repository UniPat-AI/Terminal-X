#!/bin/bash
set -e

cd /app

###############################################################################
# engine/memtable.go — In-memory sorted table with MVCC + TTL
###############################################################################
cat > engine/memtable.go << 'GOEOF'
package engine

import (
	"sort"
)

const (
	OpPut         uint8 = 1
	OpDelete      uint8 = 2
	OpDeleteRange uint8 = 3
	OpMerge       uint8 = 4
)

type Entry struct {
	Key      string
	Value    string // For DELETE_RANGE: end_key
	OpType   uint8
	SeqNum   uint64
	ExpireAt uint64 // Unix timestamp in seconds; 0 = no expiration
}

type MemTable struct {
	entries  []*Entry
	dataSize int
}

func NewMemTable() *MemTable {
	return &MemTable{}
}

func (mt *MemTable) Add(e *Entry) {
	mt.entries = append(mt.entries, e)
	mt.dataSize += len(e.Key) + len(e.Value)
}

func (mt *MemTable) DataSize() int {
	return mt.dataSize
}

func (mt *MemTable) Len() int {
	return len(mt.entries)
}

func (mt *MemTable) Entries() []*Entry {
	return mt.entries
}

// Get returns the value for a key at the given maxSeq.
// Returns (value, found).
func (mt *MemTable) Get(key string, maxSeq uint64) (string, bool) {
	var bestEntry *Entry
	var bestSeq uint64
	var bestRangeTombSeq uint64

	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			if key >= e.Key && key <= e.Value {
				if e.SeqNum > bestRangeTombSeq {
					bestRangeTombSeq = e.SeqNum
				}
			}
			continue
		}
		if e.Key == key {
			if bestEntry == nil || e.SeqNum >= bestSeq {
				bestEntry = e
				bestSeq = e.SeqNum
			}
		}
	}

	if bestEntry == nil {
		if bestRangeTombSeq > 0 {
			return "", false
		}
		return "", false
	}

	if bestEntry.OpType == OpDelete {
		return "", false
	}

	if bestRangeTombSeq > bestSeq {
		return "", false
	}

	return bestEntry.Value, true
}

// GetEntry returns the full entry for a key at maxSeq (used for TTL lookups)
func (mt *MemTable) GetEntry(key string, maxSeq uint64) (*Entry, bool) {
	var bestEntry *Entry
	var bestSeq uint64
	var bestRangeTombSeq uint64

	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			if key >= e.Key && key <= e.Value {
				if e.SeqNum > bestRangeTombSeq {
					bestRangeTombSeq = e.SeqNum
				}
			}
			continue
		}
		if e.Key == key {
			if bestEntry == nil || e.SeqNum >= bestSeq {
				bestEntry = e
				bestSeq = e.SeqNum
			}
		}
	}

	if bestEntry == nil {
		return nil, false
	}
	if bestEntry.OpType == OpDelete {
		return nil, false
	}
	if bestRangeTombSeq > bestSeq {
		return nil, false
	}
	return bestEntry, true
}

// HasKeyWithSeqGreaterThan checks if any entry for the given key has seqnum > minSeq
func (mt *MemTable) HasKeyWithSeqGreaterThan(key string, minSeq uint64) bool {
	for _, e := range mt.entries {
		if e.OpType == OpDeleteRange {
			continue
		}
		if e.Key == key && e.SeqNum > minSeq {
			return true
		}
	}
	return false
}

// HasAnyKeyInRangeWithSeqGreaterThan checks if any key in [start, end] has seqnum > minSeq
func (mt *MemTable) HasAnyKeyInRangeWithSeqGreaterThan(startKey, endKey string, minSeq uint64) bool {
	for _, e := range mt.entries {
		if e.OpType == OpDeleteRange {
			continue
		}
		if e.Key >= startKey && e.Key <= endKey && e.SeqNum > minSeq {
			return true
		}
	}
	return false
}

// GetVisibleEntries returns all non-tombstoned, deduplicated entries in the range [startKey, endKey]
// visible at maxSeq. Returns them sorted by key.
func (mt *MemTable) GetVisibleEntries(startKey, endKey string, maxSeq uint64) []*Entry {
	bestByKey := make(map[string]*Entry)
	var rangeTombs []*Entry

	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, e)
			continue
		}
		if e.Key < startKey || e.Key > endKey {
			continue
		}
		prev, ok := bestByKey[e.Key]
		if !ok || e.SeqNum >= prev.SeqNum {
			bestByKey[e.Key] = e
		}
	}

	var result []*Entry
	for _, e := range bestByKey {
		if e.OpType == OpDelete {
			continue
		}
		covered := false
		for _, rt := range rangeTombs {
			if e.Key >= rt.Key && e.Key <= rt.Value && rt.SeqNum > e.SeqNum {
				covered = true
				break
			}
		}
		if covered {
			continue
		}
		result = append(result, e)
	}

	sort.Slice(result, func(i, j int) bool {
		return result[i].Key < result[j].Key
	})
	return result
}

// IsDeletedAt checks if a key is deleted (by point tombstone or range tombstone) at maxSeq
func (mt *MemTable) IsDeletedAt(key string, maxSeq uint64) (deleted bool, rangeTombSeq uint64, found bool) {
	var bestEntry *Entry
	var bestSeq uint64
	var bestRTSeq uint64

	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			if key >= e.Key && key <= e.Value {
				if e.SeqNum > bestRTSeq {
					bestRTSeq = e.SeqNum
				}
			}
			continue
		}
		if e.Key == key {
			if bestEntry == nil || e.SeqNum >= bestSeq {
				bestEntry = e
				bestSeq = e.SeqNum
			}
		}
	}

	if bestEntry != nil {
		if bestEntry.OpType == OpDelete {
			return true, 0, true
		}
		if bestRTSeq > bestSeq {
			return true, bestRTSeq, true
		}
		return false, 0, true
	}
	if bestRTSeq > 0 {
		return true, bestRTSeq, false
	}
	return false, 0, false
}

func (mt *MemTable) Clear() {
	mt.entries = nil
	mt.dataSize = 0
}

// GetAllVersions returns all entries for a key with seqNum <= maxSeq, ordered by seqNum ascending.
// This includes OpMerge, OpPut, OpDelete entries.
func (mt *MemTable) GetAllVersions(key string, maxSeq uint64) []*Entry {
	var result []*Entry
	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			continue
		}
		if e.Key == key {
			result = append(result, e)
		}
	}
	sort.SliceStable(result, func(i, j int) bool {
		return result[i].SeqNum < result[j].SeqNum
	})
	return result
}

// SortedEntries returns all entries sorted by key asc, seqnum asc
func (mt *MemTable) SortedEntries() []*Entry {
	result := make([]*Entry, len(mt.entries))
	copy(result, mt.entries)
	sort.Slice(result, func(i, j int) bool {
		if result[i].Key != result[j].Key {
			return result[i].Key < result[j].Key
		}
		return result[i].SeqNum < result[j].SeqNum
	})
	return result
}
GOEOF

###############################################################################
# engine/wal.go — Write-Ahead Log with segment rotation + binary format + TTL
###############################################################################
cat > engine/wal.go << 'GOEOF'
package engine

import (
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

const (
	WALSingle    uint8 = 1
	WALBatch     uint8 = 2
	segmentSize  int64 = 64 * 1024 // 64KB
)

type WALOp struct {
	Op       uint8
	Key      string
	Value    string
	ExpireAt uint64
}

type WALRecord struct {
	Type   uint8
	SeqNum uint64
	Ops    []WALOp
}

type WAL struct {
	dataDir    string
	segNum     int
	segFile    *os.File
	segSize    int64
}

func segmentFileName(num int) string {
	return fmt.Sprintf("wal_%06d.log", num)
}

func parseSegmentNum(name string) (int, bool) {
	base := filepath.Base(name)
	if !strings.HasPrefix(base, "wal_") || !strings.HasSuffix(base, ".log") {
		return 0, false
	}
	numStr := strings.TrimPrefix(base, "wal_")
	numStr = strings.TrimSuffix(numStr, ".log")
	n, err := strconv.Atoi(numStr)
	if err != nil {
		return 0, false
	}
	return n, true
}

func listSegments(dataDir string) []int {
	matches, _ := filepath.Glob(filepath.Join(dataDir, "wal_*.log"))
	var nums []int
	for _, m := range matches {
		if n, ok := parseSegmentNum(m); ok {
			nums = append(nums, n)
		}
	}
	sort.Ints(nums)
	return nums
}

func OpenWAL(dataDir string) (*WAL, error) {
	w := &WAL{dataDir: dataDir}
	segs := listSegments(dataDir)
	if len(segs) == 0 {
		w.segNum = 1
		path := filepath.Join(dataDir, segmentFileName(1))
		f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0644)
		if err != nil {
			return nil, err
		}
		w.segFile = f
		w.segSize = 0
		return w, nil
	}
	// Open the latest segment for append
	latest := segs[len(segs)-1]
	w.segNum = latest
	path := filepath.Join(dataDir, segmentFileName(latest))
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0644)
	if err != nil {
		return nil, err
	}
	fi, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, err
	}
	if _, err := f.Seek(0, io.SeekEnd); err != nil {
		f.Close()
		return nil, err
	}
	w.segFile = f
	w.segSize = fi.Size()
	return w, nil
}

func (w *WAL) rotateSegment() error {
	if w.segFile != nil {
		if err := w.segFile.Sync(); err != nil {
			return err
		}
		if err := w.segFile.Close(); err != nil {
			return err
		}
	}
	w.segNum++
	path := filepath.Join(w.dataDir, segmentFileName(w.segNum))
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0644)
	if err != nil {
		return err
	}
	w.segFile = f
	w.segSize = 0
	return nil
}

func (w *WAL) maybeRotate() error {
	if w.segSize >= segmentSize {
		return w.rotateSegment()
	}
	return nil
}

// WAL single format: entry_type(1) + op(1) + seqnum(8) + expire_at(8) + key_len(4) + key + val_len(4) + value + crc(4)
func (w *WAL) AppendSingle(op uint8, seqnum uint64, key, value string, expireAt uint64) error {
	var buf []byte
	buf = append(buf, WALSingle)
	buf = append(buf, op)

	seq := make([]byte, 8)
	binary.LittleEndian.PutUint64(seq, seqnum)
	buf = append(buf, seq...)

	ea := make([]byte, 8)
	binary.LittleEndian.PutUint64(ea, expireAt)
	buf = append(buf, ea...)

	keyBytes := []byte(key)
	kl := make([]byte, 4)
	binary.LittleEndian.PutUint32(kl, uint32(len(keyBytes)))
	buf = append(buf, kl...)
	buf = append(buf, keyBytes...)

	valBytes := []byte(value)
	vl := make([]byte, 4)
	binary.LittleEndian.PutUint32(vl, uint32(len(valBytes)))
	buf = append(buf, vl...)
	buf = append(buf, valBytes...)

	crc := crc32.ChecksumIEEE(buf)
	crcBytes := make([]byte, 4)
	binary.LittleEndian.PutUint32(crcBytes, crc)
	buf = append(buf, crcBytes...)

	n, err := w.segFile.Write(buf)
	if err != nil {
		return err
	}
	w.segSize += int64(n)
	if err := w.segFile.Sync(); err != nil {
		return err
	}
	return w.maybeRotate()
}

// WAL batch format: entry_type(1) + seqnum(8) + op_count(4) + [op(1) + expire_at(8) + key_len(4) + key + val_len(4) + val]... + crc(4)
func (w *WAL) AppendBatch(seqnum uint64, ops []WALOp) error {
	var buf []byte
	buf = append(buf, WALBatch)

	seq := make([]byte, 8)
	binary.LittleEndian.PutUint64(seq, seqnum)
	buf = append(buf, seq...)

	countBytes := make([]byte, 4)
	binary.LittleEndian.PutUint32(countBytes, uint32(len(ops)))
	buf = append(buf, countBytes...)

	for _, op := range ops {
		buf = append(buf, op.Op)

		ea := make([]byte, 8)
		binary.LittleEndian.PutUint64(ea, op.ExpireAt)
		buf = append(buf, ea...)

		keyBytes := []byte(op.Key)
		kl := make([]byte, 4)
		binary.LittleEndian.PutUint32(kl, uint32(len(keyBytes)))
		buf = append(buf, kl...)
		buf = append(buf, keyBytes...)

		valBytes := []byte(op.Value)
		vl := make([]byte, 4)
		binary.LittleEndian.PutUint32(vl, uint32(len(valBytes)))
		buf = append(buf, vl...)
		buf = append(buf, valBytes...)
	}

	crc := crc32.ChecksumIEEE(buf)
	crcBytes := make([]byte, 4)
	binary.LittleEndian.PutUint32(crcBytes, crc)
	buf = append(buf, crcBytes...)

	n, err := w.segFile.Write(buf)
	if err != nil {
		return err
	}
	w.segSize += int64(n)
	if err := w.segFile.Sync(); err != nil {
		return err
	}
	return w.maybeRotate()
}

// ReplayWAL replays ALL WAL segment files in numerical order.
// If a corrupted entry is found in a segment, that segment and all later segments are skipped.
func ReplayWAL(dataDir string) ([]WALRecord, error) {
	segs := listSegments(dataDir)
	var records []WALRecord
	for _, num := range segs {
		path := filepath.Join(dataDir, segmentFileName(num))
		segRecords, corrupted := replaySegmentFile(path)
		records = append(records, segRecords...)
		if corrupted {
			// Stop replaying this and all later segments
			break
		}
	}
	return records, nil
}

func replaySegmentFile(path string) ([]WALRecord, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, true
	}
	defer f.Close()

	var records []WALRecord
	for {
		rec, err := readRecordFrom(f)
		if err != nil {
			if err == io.EOF || err == io.ErrUnexpectedEOF {
				// Normal end of file or short read at tail
				break
			}
			// Corruption detected
			return records, true
		}
		records = append(records, rec)
	}
	return records, false
}

func readRecordFrom(r io.Reader) (WALRecord, error) {
	var rec WALRecord
	var allBytes []byte

	typeBuf := make([]byte, 1)
	if _, err := io.ReadFull(r, typeBuf); err != nil {
		return rec, err
	}
	allBytes = append(allBytes, typeBuf...)
	rec.Type = typeBuf[0]

	switch rec.Type {
	case WALSingle:
		opBuf := make([]byte, 1)
		if _, err := io.ReadFull(r, opBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, opBuf...)

		seqBuf := make([]byte, 8)
		if _, err := io.ReadFull(r, seqBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, seqBuf...)
		rec.SeqNum = binary.LittleEndian.Uint64(seqBuf)

		eaBuf := make([]byte, 8)
		if _, err := io.ReadFull(r, eaBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, eaBuf...)
		expireAt := binary.LittleEndian.Uint64(eaBuf)

		klBuf := make([]byte, 4)
		if _, err := io.ReadFull(r, klBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, klBuf...)
		keyLen := binary.LittleEndian.Uint32(klBuf)
		keyBuf := make([]byte, keyLen)
		if _, err := io.ReadFull(r, keyBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, keyBuf...)

		vlBuf := make([]byte, 4)
		if _, err := io.ReadFull(r, vlBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, vlBuf...)
		valLen := binary.LittleEndian.Uint32(vlBuf)
		valBuf := make([]byte, valLen)
		if _, err := io.ReadFull(r, valBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, valBuf...)

		rec.Ops = []WALOp{{Op: opBuf[0], Key: string(keyBuf), Value: string(valBuf), ExpireAt: expireAt}}

	case WALBatch:
		seqBuf := make([]byte, 8)
		if _, err := io.ReadFull(r, seqBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, seqBuf...)
		rec.SeqNum = binary.LittleEndian.Uint64(seqBuf)

		countBuf := make([]byte, 4)
		if _, err := io.ReadFull(r, countBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, countBuf...)
		count := binary.LittleEndian.Uint32(countBuf)

		for i := uint32(0); i < count; i++ {
			opBuf := make([]byte, 1)
			if _, err := io.ReadFull(r, opBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, opBuf...)

			eaBuf := make([]byte, 8)
			if _, err := io.ReadFull(r, eaBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, eaBuf...)
			expireAt := binary.LittleEndian.Uint64(eaBuf)

			klBuf := make([]byte, 4)
			if _, err := io.ReadFull(r, klBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, klBuf...)
			keyLen := binary.LittleEndian.Uint32(klBuf)
			keyBuf := make([]byte, keyLen)
			if _, err := io.ReadFull(r, keyBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, keyBuf...)

			vlBuf := make([]byte, 4)
			if _, err := io.ReadFull(r, vlBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, vlBuf...)
			valLen := binary.LittleEndian.Uint32(vlBuf)
			valBuf := make([]byte, valLen)
			if _, err := io.ReadFull(r, valBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, valBuf...)

			rec.Ops = append(rec.Ops, WALOp{Op: opBuf[0], Key: string(keyBuf), Value: string(valBuf), ExpireAt: expireAt})
		}

	default:
		return rec, io.ErrUnexpectedEOF
	}

	crcBuf := make([]byte, 4)
	if _, err := io.ReadFull(r, crcBuf); err != nil {
		return rec, err
	}
	storedCRC := binary.LittleEndian.Uint32(crcBuf)
	computedCRC := crc32.ChecksumIEEE(allBytes)
	if storedCRC != computedCRC {
		return rec, fmt.Errorf("CRC mismatch")
	}

	return rec, nil
}

// DeleteSegmentsBefore deletes all segment files (except the current active one)
// whose highest seqnum is <= maxSeq.
func (w *WAL) DeleteSegmentsBefore(maxSeq uint64) error {
	segs := listSegments(w.dataDir)
	for _, num := range segs {
		if num == w.segNum {
			continue // never delete the active segment
		}
		path := filepath.Join(w.dataDir, segmentFileName(num))
		highSeq := findMaxSeqInSegment(path)
		if highSeq <= maxSeq {
			os.Remove(path)
		}
	}
	return nil
}

func findMaxSeqInSegment(path string) uint64 {
	f, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer f.Close()

	var maxSeq uint64
	for {
		rec, err := readRecordFrom(f)
		if err != nil {
			break
		}
		if rec.SeqNum > maxSeq {
			maxSeq = rec.SeqNum
		}
	}
	return maxSeq
}

func (w *WAL) Truncate() error {
	// Truncate removes all segment files except the current one,
	// and truncates the current one.
	segs := listSegments(w.dataDir)
	for _, num := range segs {
		if num == w.segNum {
			continue
		}
		os.Remove(filepath.Join(w.dataDir, segmentFileName(num)))
	}
	if err := w.segFile.Truncate(0); err != nil {
		return err
	}
	w.segSize = 0
	_, err := w.segFile.Seek(0, io.SeekStart)
	return err
}

func (w *WAL) Size() (int64, error) {
	var total int64
	segs := listSegments(w.dataDir)
	for _, num := range segs {
		path := filepath.Join(w.dataDir, segmentFileName(num))
		fi, err := os.Stat(path)
		if err != nil {
			continue
		}
		total += fi.Size()
	}
	return total, nil
}

func (w *WAL) Close() error {
	if w.segFile != nil {
		return w.segFile.Close()
	}
	return nil
}
GOEOF

###############################################################################
# engine/sstable.go — SSTable read/write + TTL + CRC-32 data block checksums
###############################################################################
cat > engine/sstable.go << 'GOEOF'
package engine

import (
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"sort"
)

const (
	FooterSize      = 76
	MagicNumber     = uint64(0x4C534D5453535400)
	TargetBlockSize = 4096
	BlockCRCSize    = 4 // CRC-32 checksum appended after each data block
)

type SSTableEntry struct {
	Key      string
	Value    string
	OpType   uint8
	SeqNum   uint64
	ExpireAt uint64
}

type IndexEntry struct {
	FirstKey    string
	BlockOffset uint64
	BlockSize   uint32
}

type RangeTombstone struct {
	StartKey string
	EndKey   string
	SeqNum   uint64
}

type SSTableMeta struct {
	Path            string
	Level           int
	KeyCount        uint64
	DataSize        uint64
	IndexOffset     uint64
	IndexSize       uint32
	BloomOffset     uint64
	BloomSize       uint32
	RangeTombOffset uint64
	RangeTombSize   uint32
	MinSeqNum       uint64
	MaxSeqNum       uint64
	Index           []IndexEntry
	Bloom           *BloomFilter
	RangeTombs      []RangeTombstone
	FirstKey        string
	LastKey         string
}

func WriteSSTable(path string, entries []*Entry) (*SSTableMeta, error) {
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].Key != entries[j].Key {
			return entries[i].Key < entries[j].Key
		}
		return entries[i].SeqNum < entries[j].SeqNum
	})

	f, err := os.Create(path + ".tmp")
	if err != nil {
		return nil, err
	}

	meta := &SSTableMeta{Path: path}
	var minSeq, maxSeq uint64
	minSeq = ^uint64(0)

	var pointEntries []*Entry
	var rangeTombs []RangeTombstone

	pointKeyCount := 0
	for _, e := range entries {
		if e.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, RangeTombstone{
				StartKey: e.Key,
				EndKey:   e.Value,
				SeqNum:   e.SeqNum,
			})
		} else {
			pointEntries = append(pointEntries, e)
			pointKeyCount++
		}
		if e.SeqNum < minSeq {
			minSeq = e.SeqNum
		}
		if e.SeqNum > maxSeq {
			maxSeq = e.SeqNum
		}
	}

	if minSeq == ^uint64(0) {
		minSeq = 0
	}

	bloom := NewBloomFilter(pointKeyCount, 10)
	for _, e := range pointEntries {
		bloom.Add([]byte(e.Key))
	}

	var indexEntries []IndexEntry
	var offset uint64
	var blockBuf []byte
	var blockFirstKey string
	var blockStartOffset uint64
	var totalDataSize uint64

	flushBlock := func() error {
		if len(blockBuf) == 0 {
			return nil
		}
		// Write data block bytes
		n, err := f.Write(blockBuf)
		if err != nil {
			return err
		}
		// Write CRC-32 checksum of the data block
		crc := crc32.ChecksumIEEE(blockBuf)
		crcBuf := make([]byte, 4)
		binary.LittleEndian.PutUint32(crcBuf, crc)
		if _, err := f.Write(crcBuf); err != nil {
			return err
		}
		indexEntries = append(indexEntries, IndexEntry{
			FirstKey:    blockFirstKey,
			BlockOffset: blockStartOffset,
			BlockSize:   uint32(n), // BlockSize does NOT include the CRC bytes
		})
		offset += uint64(n) + BlockCRCSize
		totalDataSize += uint64(n)
		blockBuf = nil
		return nil
	}

	if len(pointEntries) > 0 {
		meta.FirstKey = pointEntries[0].Key
		meta.LastKey = pointEntries[len(pointEntries)-1].Key
	}

	var prevKeyInBlock string
	var blockEntryIndex int

	for _, e := range pointEntries {
		keyBytes := []byte(e.Key)
		valBytes := []byte(e.Value)

		var entryBuf []byte

		if blockEntryIndex == 0 {
			// First entry in block: key_len(4) + key + val_len(4) + value + op_type(1) + seqnum(8) + expire_at(8)
			kl := make([]byte, 4)
			binary.LittleEndian.PutUint32(kl, uint32(len(keyBytes)))
			entryBuf = append(entryBuf, kl...)
			entryBuf = append(entryBuf, keyBytes...)
		} else {
			// Subsequent entries: shared_prefix_len(2) + key_len(4, suffix only) + key_suffix + ...
			prevBytes := []byte(prevKeyInBlock)
			shared := 0
			for shared < len(prevBytes) && shared < len(keyBytes) && prevBytes[shared] == keyBytes[shared] {
				shared++
			}
			suffix := keyBytes[shared:]

			sp := make([]byte, 2)
			binary.LittleEndian.PutUint16(sp, uint16(shared))
			entryBuf = append(entryBuf, sp...)

			kl := make([]byte, 4)
			binary.LittleEndian.PutUint32(kl, uint32(len(suffix)))
			entryBuf = append(entryBuf, kl...)
			entryBuf = append(entryBuf, suffix...)
		}

		vl := make([]byte, 4)
		binary.LittleEndian.PutUint32(vl, uint32(len(valBytes)))
		entryBuf = append(entryBuf, vl...)
		entryBuf = append(entryBuf, valBytes...)

		entryBuf = append(entryBuf, e.OpType)

		seqBuf := make([]byte, 8)
		binary.LittleEndian.PutUint64(seqBuf, e.SeqNum)
		entryBuf = append(entryBuf, seqBuf...)

		eaBuf := make([]byte, 8)
		binary.LittleEndian.PutUint64(eaBuf, e.ExpireAt)
		entryBuf = append(entryBuf, eaBuf...)

		if len(blockBuf) == 0 {
			blockFirstKey = e.Key
			blockStartOffset = offset
			blockEntryIndex = 0
		}

		prevKeyInBlock = e.Key
		blockBuf = append(blockBuf, entryBuf...)
		blockEntryIndex++

		if len(blockBuf) >= TargetBlockSize {
			if err := flushBlock(); err != nil {
				f.Close()
				os.Remove(path + ".tmp")
				return nil, err
			}
			blockEntryIndex = 0
			prevKeyInBlock = ""
		}
	}
	if err := flushBlock(); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}

	// Write index section
	indexOffset := offset
	var indexBuf []byte
	for _, ie := range indexEntries {
		fkBytes := []byte(ie.FirstKey)
		fkl := make([]byte, 4)
		binary.LittleEndian.PutUint32(fkl, uint32(len(fkBytes)))
		indexBuf = append(indexBuf, fkl...)
		indexBuf = append(indexBuf, fkBytes...)

		bo := make([]byte, 8)
		binary.LittleEndian.PutUint64(bo, ie.BlockOffset)
		indexBuf = append(indexBuf, bo...)

		bs := make([]byte, 4)
		binary.LittleEndian.PutUint32(bs, ie.BlockSize)
		indexBuf = append(indexBuf, bs...)
	}
	if _, err := f.Write(indexBuf); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}
	offset += uint64(len(indexBuf))

	// Write bloom filter section
	bloomOffset := offset
	bloomData := bloom.Serialize()
	if _, err := f.Write(bloomData); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}
	offset += uint64(len(bloomData))

	// Write range tombstone section
	rangeTombOffset := offset
	var rtBuf []byte
	countBuf := make([]byte, 4)
	binary.LittleEndian.PutUint32(countBuf, uint32(len(rangeTombs)))
	rtBuf = append(rtBuf, countBuf...)
	for _, rt := range rangeTombs {
		skBytes := []byte(rt.StartKey)
		skl := make([]byte, 4)
		binary.LittleEndian.PutUint32(skl, uint32(len(skBytes)))
		rtBuf = append(rtBuf, skl...)
		rtBuf = append(rtBuf, skBytes...)

		ekBytes := []byte(rt.EndKey)
		ekl := make([]byte, 4)
		binary.LittleEndian.PutUint32(ekl, uint32(len(ekBytes)))
		rtBuf = append(rtBuf, ekl...)
		rtBuf = append(rtBuf, ekBytes...)

		seqBuf := make([]byte, 8)
		binary.LittleEndian.PutUint64(seqBuf, rt.SeqNum)
		rtBuf = append(rtBuf, seqBuf...)
	}
	if _, err := f.Write(rtBuf); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}
	offset += uint64(len(rtBuf))

	// Write footer (76 bytes)
	footer := make([]byte, FooterSize)
	binary.LittleEndian.PutUint64(footer[0:8], indexOffset)
	binary.LittleEndian.PutUint32(footer[8:12], uint32(len(indexBuf)))
	binary.LittleEndian.PutUint64(footer[12:20], bloomOffset)
	binary.LittleEndian.PutUint32(footer[20:24], uint32(len(bloomData)))
	binary.LittleEndian.PutUint64(footer[24:32], rangeTombOffset)
	binary.LittleEndian.PutUint32(footer[32:36], uint32(len(rtBuf)))
	binary.LittleEndian.PutUint64(footer[36:44], uint64(pointKeyCount))
	binary.LittleEndian.PutUint64(footer[44:52], totalDataSize)
	binary.LittleEndian.PutUint64(footer[52:60], minSeq)
	binary.LittleEndian.PutUint64(footer[60:68], maxSeq)
	binary.LittleEndian.PutUint64(footer[68:76], MagicNumber)

	if _, err := f.Write(footer); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}

	if err := f.Sync(); err != nil {
		f.Close()
		os.Remove(path + ".tmp")
		return nil, err
	}
	f.Close()

	if err := os.Rename(path+".tmp", path); err != nil {
		return nil, err
	}

	meta.KeyCount = uint64(pointKeyCount)
	meta.DataSize = totalDataSize
	meta.IndexOffset = indexOffset
	meta.IndexSize = uint32(len(indexBuf))
	meta.BloomOffset = bloomOffset
	meta.BloomSize = uint32(len(bloomData))
	meta.RangeTombOffset = rangeTombOffset
	meta.RangeTombSize = uint32(len(rtBuf))
	meta.MinSeqNum = minSeq
	meta.MaxSeqNum = maxSeq
	meta.Index = indexEntries
	meta.Bloom = bloom
	meta.RangeTombs = rangeTombs
	return meta, nil
}

func ReadSSTableMeta(path string) (*SSTableMeta, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	fi, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if fi.Size() < FooterSize {
		return nil, io.ErrUnexpectedEOF
	}

	footerBuf := make([]byte, FooterSize)
	if _, err := f.ReadAt(footerBuf, fi.Size()-int64(FooterSize)); err != nil {
		return nil, err
	}

	magic := binary.LittleEndian.Uint64(footerBuf[68:76])
	if magic != MagicNumber {
		return nil, io.ErrUnexpectedEOF
	}

	meta := &SSTableMeta{Path: path}
	meta.IndexOffset = binary.LittleEndian.Uint64(footerBuf[0:8])
	meta.IndexSize = binary.LittleEndian.Uint32(footerBuf[8:12])
	meta.BloomOffset = binary.LittleEndian.Uint64(footerBuf[12:20])
	meta.BloomSize = binary.LittleEndian.Uint32(footerBuf[20:24])
	meta.RangeTombOffset = binary.LittleEndian.Uint64(footerBuf[24:32])
	meta.RangeTombSize = binary.LittleEndian.Uint32(footerBuf[32:36])
	meta.KeyCount = binary.LittleEndian.Uint64(footerBuf[36:44])
	meta.DataSize = binary.LittleEndian.Uint64(footerBuf[44:52])
	meta.MinSeqNum = binary.LittleEndian.Uint64(footerBuf[52:60])
	meta.MaxSeqNum = binary.LittleEndian.Uint64(footerBuf[60:68])

	if meta.IndexSize > 0 {
		indexBuf := make([]byte, meta.IndexSize)
		if _, err := f.ReadAt(indexBuf, int64(meta.IndexOffset)); err != nil {
			return nil, err
		}
		meta.Index = parseIndex(indexBuf)
	}

	if len(meta.Index) > 0 {
		meta.FirstKey = meta.Index[0].FirstKey
		lastIdx := meta.Index[len(meta.Index)-1]
		blockData, err := readAndVerifyBlock(f, lastIdx)
		if err == nil {
			entries := parseDataBlock(blockData)
			if len(entries) > 0 {
				meta.LastKey = entries[len(entries)-1].Key
			}
		}
	}

	if meta.BloomSize > 0 {
		bloomBuf := make([]byte, meta.BloomSize)
		if _, err := f.ReadAt(bloomBuf, int64(meta.BloomOffset)); err != nil {
			return nil, err
		}
		meta.Bloom = DeserializeBloomFilter(bloomBuf)
	}

	if meta.RangeTombSize > 0 {
		rtBuf := make([]byte, meta.RangeTombSize)
		if _, err := f.ReadAt(rtBuf, int64(meta.RangeTombOffset)); err != nil {
			return nil, err
		}
		meta.RangeTombs = parseRangeTombstones(rtBuf)
	}

	return meta, nil
}

// readAndVerifyBlock reads a data block and verifies its CRC-32 checksum.
func readAndVerifyBlock(f *os.File, idx IndexEntry) ([]byte, error) {
	blockData := make([]byte, idx.BlockSize)
	if _, err := f.ReadAt(blockData, int64(idx.BlockOffset)); err != nil {
		return nil, err
	}
	// Read the 4-byte CRC that follows the block
	crcBuf := make([]byte, BlockCRCSize)
	if _, err := f.ReadAt(crcBuf, int64(idx.BlockOffset)+int64(idx.BlockSize)); err != nil {
		return nil, err
	}
	storedCRC := binary.LittleEndian.Uint32(crcBuf)
	computedCRC := crc32.ChecksumIEEE(blockData)
	if storedCRC != computedCRC {
		return nil, fmt.Errorf("data corruption detected")
	}
	return blockData, nil
}

func ReadSSTableEntries(path string, meta *SSTableMeta) ([]*SSTableEntry, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	var result []*SSTableEntry
	for _, idx := range meta.Index {
		blockData, err := readAndVerifyBlock(f, idx)
		if err != nil {
			return nil, fmt.Errorf("ERROR: data corruption detected")
		}
		entries := parseDataBlock(blockData)
		result = append(result, entries...)
	}
	return result, nil
}

func SSTableGet(path string, meta *SSTableMeta, key string, maxSeq uint64) (string, bool, error) {
	if meta.Bloom != nil && !meta.Bloom.MayContain([]byte(key)) {
		return "", false, nil
	}

	f, err := os.Open(path)
	if err != nil {
		return "", false, err
	}
	defer f.Close()

	blockIdx := -1
	for i := len(meta.Index) - 1; i >= 0; i-- {
		if key >= meta.Index[i].FirstKey {
			blockIdx = i
			break
		}
	}
	if blockIdx < 0 {
		return "", false, nil
	}

	idx := meta.Index[blockIdx]
	blockData, err := readAndVerifyBlock(f, idx)
	if err != nil {
		return "", false, fmt.Errorf("ERROR: data corruption detected")
	}

	entries := parseDataBlock(blockData)

	var best *SSTableEntry
	for _, e := range entries {
		if e.Key == key && e.SeqNum <= maxSeq {
			if best == nil || e.SeqNum > best.SeqNum {
				best = e
			}
		}
	}

	if best == nil {
		return "", false, nil
	}
	if best.OpType == OpDelete {
		return "", false, nil
	}
	for _, rt := range meta.RangeTombs {
		if key >= rt.StartKey && key <= rt.EndKey && rt.SeqNum <= maxSeq && rt.SeqNum > best.SeqNum {
			return "", false, nil
		}
	}
	return best.Value, true, nil
}

func parseIndex(data []byte) []IndexEntry {
	var entries []IndexEntry
	pos := 0
	for pos < len(data) {
		if pos+4 > len(data) {
			break
		}
		fkl := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		if pos+int(fkl) > len(data) {
			break
		}
		firstKey := string(data[pos : pos+int(fkl)])
		pos += int(fkl)
		if pos+12 > len(data) {
			break
		}
		blockOffset := binary.LittleEndian.Uint64(data[pos : pos+8])
		pos += 8
		blockSize := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		entries = append(entries, IndexEntry{
			FirstKey:    firstKey,
			BlockOffset: blockOffset,
			BlockSize:   blockSize,
		})
	}
	return entries
}

func parseDataBlock(data []byte) []*SSTableEntry {
	var entries []*SSTableEntry
	pos := 0
	var prevKey string
	entryIndex := 0
	for pos < len(data) {
		var key string
		if entryIndex == 0 {
			// First entry: key_len(4) + full_key
			if pos+4 > len(data) {
				break
			}
			kl := binary.LittleEndian.Uint32(data[pos : pos+4])
			pos += 4
			if pos+int(kl) > len(data) {
				break
			}
			key = string(data[pos : pos+int(kl)])
			pos += int(kl)
		} else {
			// Subsequent entries: shared_prefix_len(2) + key_len(4, suffix) + key_suffix
			if pos+2 > len(data) {
				break
			}
			sharedLen := binary.LittleEndian.Uint16(data[pos : pos+2])
			pos += 2
			if pos+4 > len(data) {
				break
			}
			suffixLen := binary.LittleEndian.Uint32(data[pos : pos+4])
			pos += 4
			if pos+int(suffixLen) > len(data) {
				break
			}
			suffix := string(data[pos : pos+int(suffixLen)])
			pos += int(suffixLen)
			if int(sharedLen) > len(prevKey) {
				sharedLen = uint16(len(prevKey))
			}
			key = prevKey[:sharedLen] + suffix
		}
		if pos+4 > len(data) {
			break
		}
		vl := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		if pos+int(vl) > len(data) {
			break
		}
		value := string(data[pos : pos+int(vl)])
		pos += int(vl)
		if pos+1 > len(data) {
			break
		}
		opType := data[pos]
		pos += 1
		if pos+8 > len(data) {
			break
		}
		seqNum := binary.LittleEndian.Uint64(data[pos : pos+8])
		pos += 8
		if pos+8 > len(data) {
			break
		}
		expireAt := binary.LittleEndian.Uint64(data[pos : pos+8])
		pos += 8
		prevKey = key
		entryIndex++
		entries = append(entries, &SSTableEntry{
			Key:      key,
			Value:    value,
			OpType:   opType,
			SeqNum:   seqNum,
			ExpireAt: expireAt,
		})
	}
	return entries
}

func parseRangeTombstones(data []byte) []RangeTombstone {
	if len(data) < 4 {
		return nil
	}
	count := binary.LittleEndian.Uint32(data[0:4])
	pos := 4
	var tombs []RangeTombstone
	for i := uint32(0); i < count; i++ {
		if pos+4 > len(data) {
			break
		}
		skl := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		if pos+int(skl) > len(data) {
			break
		}
		startKey := string(data[pos : pos+int(skl)])
		pos += int(skl)
		if pos+4 > len(data) {
			break
		}
		ekl := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		if pos+int(ekl) > len(data) {
			break
		}
		endKey := string(data[pos : pos+int(ekl)])
		pos += int(ekl)
		if pos+8 > len(data) {
			break
		}
		seqNum := binary.LittleEndian.Uint64(data[pos : pos+8])
		pos += 8
		tombs = append(tombs, RangeTombstone{
			StartKey: startKey,
			EndKey:   endKey,
			SeqNum:   seqNum,
		})
	}
	return tombs
}

// VerifySSTable verifies the integrity of a single SSTable file.
// Returns nil if OK, or an error describing the corruption.
func VerifySSTable(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return fmt.Errorf("cannot open file")
	}
	defer f.Close()

	fi, err := f.Stat()
	if err != nil {
		return fmt.Errorf("cannot stat file")
	}
	if fi.Size() < FooterSize {
		return fmt.Errorf("file too small for footer")
	}

	// 1. Read and validate footer magic
	footerBuf := make([]byte, FooterSize)
	if _, err := f.ReadAt(footerBuf, fi.Size()-int64(FooterSize)); err != nil {
		return fmt.Errorf("cannot read footer")
	}
	magic := binary.LittleEndian.Uint64(footerBuf[68:76])
	if magic != MagicNumber {
		return fmt.Errorf("bad magic number")
	}

	indexOffset := binary.LittleEndian.Uint64(footerBuf[0:8])
	indexSize := binary.LittleEndian.Uint32(footerBuf[8:12])
	bloomOffset := binary.LittleEndian.Uint64(footerBuf[12:20])
	bloomSize := binary.LittleEndian.Uint32(footerBuf[20:24])

	// 2. Read index
	var index []IndexEntry
	if indexSize > 0 {
		indexBuf := make([]byte, indexSize)
		if _, err := f.ReadAt(indexBuf, int64(indexOffset)); err != nil {
			return fmt.Errorf("cannot read index")
		}
		index = parseIndex(indexBuf)
	}

	// 3. Verify each data block checksum
	var bloom *BloomFilter
	if bloomSize > 0 {
		bloomBuf := make([]byte, bloomSize)
		if _, err := f.ReadAt(bloomBuf, int64(bloomOffset)); err != nil {
			return fmt.Errorf("cannot read bloom filter")
		}
		bloom = DeserializeBloomFilter(bloomBuf)
	}

	for _, idx := range index {
		blockData, err := readAndVerifyBlock(f, idx)
		if err != nil {
			return fmt.Errorf("data block checksum mismatch")
		}

		// 4. Verify bloom filter contains keys in data blocks
		if bloom != nil {
			entries := parseDataBlock(blockData)
			for _, ent := range entries {
				if !bloom.MayContain([]byte(ent.Key)) {
					return fmt.Errorf("bloom filter missing key")
				}
			}
		}
	}

	// 5. Verify index offsets are consistent
	for i := 1; i < len(index); i++ {
		prev := index[i-1]
		expectedOffset := prev.BlockOffset + uint64(prev.BlockSize) + BlockCRCSize
		if index[i].BlockOffset != expectedOffset {
			return fmt.Errorf("index offset inconsistency")
		}
	}

	return nil
}
GOEOF

###############################################################################
# engine/engine.go — Core engine with TTL support + MVCC-aware L0 compaction + Backup/Restore
###############################################################################
cat > engine/engine.go << 'GOEOF'
package engine

import (
	"bufio"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	MemTableFlushThreshold = 4096
	L0CompactionThreshold  = 4
	L1TargetSSTableSize    = 65536
)

type Transaction struct {
	ID          uint64
	SnapshotSeq uint64
	WriteBuffer []*Entry
	Active      bool
}

type Cursor struct {
	ID       uint64
	SnapSeq  uint64
	Keys     []string
	Values   []string
	Position int // -1 = before first, len(Keys) = after last
	Reverse  bool
	Prefix   string
}

type Engine struct {
	dataDir      string
	memTable     *MemTable
	wal          *WAL
	sstables     []*SSTableMeta
	nextSeqNum   uint64
	snapshots    map[uint64]uint64
	nextSnapID   uint64
	transactions map[uint64]*Transaction
	nextTxID     uint64
	cursors      map[uint64]*Cursor
	nextCursorID uint64
}

func OpenEngine(dataDir string) (*Engine, error) {
	if err := os.MkdirAll(dataDir, 0755); err != nil {
		return nil, err
	}

	e := &Engine{
		dataDir:      dataDir,
		memTable:     NewMemTable(),
		nextSeqNum:   1,
		snapshots:    make(map[uint64]uint64),
		nextSnapID:   1,
		transactions: make(map[uint64]*Transaction),
		nextTxID:     1,
		cursors:      make(map[uint64]*Cursor),
		nextCursorID: 1,
	}

	tmpFiles, _ := filepath.Glob(filepath.Join(dataDir, "*.tmp"))
	for _, f := range tmpFiles {
		os.Remove(f)
	}

	sstFiles, _ := filepath.Glob(filepath.Join(dataDir, "*.sst"))
	for _, f := range sstFiles {
		meta, err := ReadSSTableMeta(f)
		if err != nil {
			continue
		}
		base := filepath.Base(f)
		seqStr := strings.TrimSuffix(base, ".sst")
		parts := strings.Split(seqStr, "_")
		level := 0
		if len(parts) > 1 {
			level, _ = strconv.Atoi(parts[1])
		}
		meta.Level = level
		e.sstables = append(e.sstables, meta)
		if meta.MaxSeqNum >= e.nextSeqNum {
			e.nextSeqNum = meta.MaxSeqNum + 1
		}
	}
	e.sortSSTables()

	// Track max seqnum from SSTables before WAL replay
	maxSSTSeq := e.nextSeqNum - 1
	if e.nextSeqNum == 1 {
		maxSSTSeq = 0
	}

	wal, err := OpenWAL(dataDir)
	if err != nil {
		return nil, err
	}
	e.wal = wal

	records, _ := ReplayWAL(dataDir)
	for _, rec := range records {
		if rec.SeqNum >= e.nextSeqNum {
			e.nextSeqNum = rec.SeqNum + 1
		}
		// Only replay entries not already in SSTables
		if rec.SeqNum <= maxSSTSeq {
			continue
		}
		for _, op := range rec.Ops {
			e.memTable.Add(&Entry{
				Key:      op.Key,
				Value:    op.Value,
				OpType:   op.Op,
				SeqNum:   rec.SeqNum,
				ExpireAt: op.ExpireAt,
			})
		}
	}

	return e, nil
}

func (e *Engine) sortSSTables() {
	sort.Slice(e.sstables, func(i, j int) bool {
		return e.sstables[i].MaxSeqNum > e.sstables[j].MaxSeqNum
	})
}

func nowUnix() uint64 {
	return uint64(time.Now().Unix())
}

func isExpired(expireAt uint64) bool {
	if expireAt == 0 {
		return false
	}
	return nowUnix() >= expireAt
}

func (e *Engine) Put(key, value string, expireAt uint64) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendSingle(OpPut, seq, key, value, expireAt); err != nil {
		return 0, err
	}
	e.memTable.Add(&Entry{Key: key, Value: value, OpType: OpPut, SeqNum: seq, ExpireAt: expireAt})

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		if err := e.flushMemTable(); err != nil {
			return seq, err
		}
		e.maybeCompact()
	}
	return seq, nil
}

func (e *Engine) Delete(key string) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendSingle(OpDelete, seq, key, "", 0); err != nil {
		return 0, err
	}
	e.memTable.Add(&Entry{Key: key, Value: "", OpType: OpDelete, SeqNum: seq})

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		if err := e.flushMemTable(); err != nil {
			return seq, err
		}
		e.maybeCompact()
	}
	return seq, nil
}

func (e *Engine) DeleteRange(startKey, endKey string) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendSingle(OpDeleteRange, seq, startKey, endKey, 0); err != nil {
		return 0, err
	}
	e.memTable.Add(&Entry{Key: startKey, Value: endKey, OpType: OpDeleteRange, SeqNum: seq})

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		if err := e.flushMemTable(); err != nil {
			return seq, err
		}
		e.maybeCompact()
	}
	return seq, nil
}

func (e *Engine) Merge(key, operand string) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendSingle(OpMerge, seq, key, operand, 0); err != nil {
		return 0, err
	}
	e.memTable.Add(&Entry{Key: key, Value: operand, OpType: OpMerge, SeqNum: seq})

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		if err := e.flushMemTable(); err != nil {
			return seq, err
		}
		e.maybeCompact()
	}
	return seq, nil
}

func (e *Engine) Get(key string) (string, bool, error) {
	return e.getAt(key, math.MaxUint64, true)
}

// foldMergeEntries takes a list of entries sorted by seqNum ascending for the same key,
// walks from newest to oldest to find the base (PUT or DELETE), then folds MERGEs.
// Returns (value, found).
func foldMergeEntries(entries []mergeEntry) (string, bool) {
	if len(entries) == 0 {
		return "", false
	}

	// Walk from newest to oldest to find the base
	baseIdx := -1
	for i := len(entries) - 1; i >= 0; i-- {
		if entries[i].OpType == OpPut || entries[i].OpType == OpDelete {
			baseIdx = i
			break
		}
	}

	if baseIdx >= 0 && entries[baseIdx].OpType == OpDelete {
		// Base is a DELETE. Collect MERGEs after it.
		if baseIdx == len(entries)-1 {
			return "", false
		}
		var parts []string
		for i := baseIdx + 1; i < len(entries); i++ {
			if entries[i].OpType == OpMerge {
				parts = append(parts, entries[i].Value)
			}
		}
		if len(parts) == 0 {
			return "", false
		}
		return strings.Join(parts, ","), true
	}

	if baseIdx >= 0 && entries[baseIdx].OpType == OpPut {
		// Base is a PUT. Start with its value, append MERGEs after it.
		result := entries[baseIdx].Value
		for i := baseIdx + 1; i < len(entries); i++ {
			if entries[i].OpType == OpMerge {
				result = result + "," + entries[i].Value
			}
		}
		return result, true
	}

	// No base found (only MERGEs)
	var parts []string
	for _, e := range entries {
		if e.OpType == OpMerge {
			parts = append(parts, e.Value)
		}
	}
	if len(parts) == 0 {
		return "", false
	}
	return strings.Join(parts, ","), true
}

type mergeEntry struct {
	Key      string
	Value    string
	OpType   uint8
	SeqNum   uint64
	ExpireAt uint64
}

// getAt returns value for key. If checkTTL is true, expired keys return not found.
func (e *Engine) getAt(key string, maxSeq uint64, checkTTL bool) (string, bool, error) {
	// Collect all entries across memtable and SSTables for merge folding
	var allEntries []mergeEntry

	// Check for range tombstones first
	var highestRTSeq uint64
	for _, ent := range e.memTable.Entries() {
		if ent.SeqNum > maxSeq {
			continue
		}
		if ent.OpType == OpDeleteRange {
			if key >= ent.Key && key <= ent.Value {
				if ent.SeqNum > highestRTSeq {
					highestRTSeq = ent.SeqNum
				}
			}
		}
	}

	// Gather memtable entries
	mtEntries := e.memTable.GetAllVersions(key, maxSeq)
	for _, ent := range mtEntries {
		allEntries = append(allEntries, mergeEntry{
			Key: ent.Key, Value: ent.Value, OpType: ent.OpType,
			SeqNum: ent.SeqNum, ExpireAt: ent.ExpireAt,
		})
	}

	// Check if we have any merge operations that require looking at SSTables
	hasMerge := false
	for _, ent := range allEntries {
		if ent.OpType == OpMerge {
			hasMerge = true
			break
		}
	}

	// If no merge ops and we found a definitive answer in memtable, use it
	if !hasMerge && len(allEntries) > 0 {
		best := allEntries[len(allEntries)-1] // highest seqnum (sorted ascending)
		if best.OpType == OpDelete {
			return "", false, nil
		}
		if highestRTSeq > best.SeqNum {
			return "", false, nil
		}
		if checkTTL && isExpired(best.ExpireAt) {
			return "", false, nil
		}
		return best.Value, true, nil
	}

	// Need to check SSTables - either for merge folding or because memtable had nothing
	needSSTSearch := hasMerge
	if !hasMerge && len(allEntries) == 0 {
		needSSTSearch = true
	}
	// If we have merges but no PUT/DELETE base in memtable, we need to search deeper
	if hasMerge {
		hasBase := false
		for i := len(allEntries) - 1; i >= 0; i-- {
			if allEntries[i].OpType == OpPut || allEntries[i].OpType == OpDelete {
				hasBase = true
				break
			}
		}
		if hasBase {
			needSSTSearch = false
		}
	}

	// Search SSTables
	for _, meta := range e.sstables {
		for _, rt := range meta.RangeTombs {
			if key >= rt.StartKey && key <= rt.EndKey && rt.SeqNum <= maxSeq {
				if rt.SeqNum > highestRTSeq {
					highestRTSeq = rt.SeqNum
				}
			}
		}

		if !needSSTSearch {
			continue
		}

		if meta.Bloom != nil && !meta.Bloom.MayContain([]byte(key)) {
			continue
		}

		entries, err := e.searchSSTableForKey(meta, key, maxSeq)
		if err != nil {
			if strings.Contains(err.Error(), "corruption") {
				return "", false, err
			}
			continue
		}
		if entries == nil {
			continue
		}

		for _, ent := range entries {
			if ent.Key == key && ent.SeqNum <= maxSeq {
				allEntries = append(allEntries, mergeEntry{
					Key: ent.Key, Value: ent.Value, OpType: ent.OpType,
					SeqNum: ent.SeqNum, ExpireAt: ent.ExpireAt,
				})
			}
		}
	}

	if len(allEntries) == 0 {
		return "", false, nil
	}

	// Sort by seqNum ascending (stable to preserve insertion order for same seqNum in batches)
	sort.SliceStable(allEntries, func(i, j int) bool {
		return allEntries[i].SeqNum < allEntries[j].SeqNum
	})

	// Remove entries covered by range tombstones
	if highestRTSeq > 0 {
		var filtered []mergeEntry
		for _, ent := range allEntries {
			if ent.SeqNum > highestRTSeq {
				filtered = append(filtered, ent)
			}
		}
		// If RT is the newest thing, also add a synthetic DELETE at RT seq
		if len(filtered) == 0 {
			return "", false, nil
		}
		allEntries = filtered
	}

	// Check if there are any merge ops
	hasMerge = false
	for _, ent := range allEntries {
		if ent.OpType == OpMerge {
			hasMerge = true
			break
		}
	}

	if !hasMerge {
		// No merges, just return the newest entry
		best := allEntries[len(allEntries)-1]
		if best.OpType == OpDelete {
			return "", false, nil
		}
		if checkTTL && isExpired(best.ExpireAt) {
			return "", false, nil
		}
		return best.Value, true, nil
	}

	// Fold merge entries
	val, found := foldMergeEntries(allEntries)
	if !found {
		return "", false, nil
	}

	// For TTL: check if the base entry (newest PUT) has TTL
	if checkTTL {
		for i := len(allEntries) - 1; i >= 0; i-- {
			if allEntries[i].OpType == OpPut {
				if isExpired(allEntries[i].ExpireAt) {
					return "", false, nil
				}
				break
			}
		}
	}

	return val, true, nil
}

// getEntryAt returns the full entry for a key (used for TTL command)
func (e *Engine) getEntryAt(key string, maxSeq uint64) (*Entry, bool) {
	ent, found := e.memTable.GetEntry(key, maxSeq)
	if found {
		return ent, true
	}

	deleted, rtSeq, entryFound := e.memTable.IsDeletedAt(key, maxSeq)
	if deleted && entryFound {
		return nil, false
	}

	highestRTSeq := rtSeq
	if deleted && !entryFound {
		highestRTSeq = rtSeq
	}

	for _, meta := range e.sstables {
		for _, rt := range meta.RangeTombs {
			if key >= rt.StartKey && key <= rt.EndKey && rt.SeqNum <= maxSeq {
				if rt.SeqNum > highestRTSeq {
					highestRTSeq = rt.SeqNum
				}
			}
		}

		if meta.Bloom != nil && !meta.Bloom.MayContain([]byte(key)) {
			continue
		}

		entries, err := e.searchSSTableForKey(meta, key, maxSeq)
		if err != nil || entries == nil {
			continue
		}

		var best *SSTableEntry
		for _, ent := range entries {
			if ent.Key == key && ent.SeqNum <= maxSeq {
				if best == nil || ent.SeqNum > best.SeqNum {
					best = ent
				}
			}
		}

		if best != nil {
			if best.OpType == OpDelete {
				return nil, false
			}
			if highestRTSeq > best.SeqNum {
				return nil, false
			}
			return &Entry{
				Key:      best.Key,
				Value:    best.Value,
				OpType:   best.OpType,
				SeqNum:   best.SeqNum,
				ExpireAt: best.ExpireAt,
			}, true
		}
	}
	return nil, false
}

func (e *Engine) searchSSTableForKey(meta *SSTableMeta, key string, maxSeq uint64) ([]*SSTableEntry, error) {
	f, err := os.Open(meta.Path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	blockIdx := -1
	for i := len(meta.Index) - 1; i >= 0; i-- {
		if key >= meta.Index[i].FirstKey {
			blockIdx = i
			break
		}
	}
	if blockIdx < 0 {
		return nil, nil
	}

	idx := meta.Index[blockIdx]
	blockData, err := readAndVerifyBlock(f, idx)
	if err != nil {
		return nil, fmt.Errorf("ERROR: data corruption detected")
	}

	return parseDataBlock(blockData), nil
}

type scanResult struct {
	Key   string
	Value string
}

func (e *Engine) Scan(startKey, endKey string, prefix string, limit int, reverse bool) []scanResult {
	return e.scanAt(startKey, endKey, prefix, limit, reverse, math.MaxUint64, true)
}

func (e *Engine) scanAt(startKey, endKey string, prefix string, limit int, reverse bool, maxSeq uint64, checkTTL bool) []scanResult {
	type versioned struct {
		Key      string
		Value    string
		OpType   uint8
		SeqNum   uint64
		ExpireAt uint64
	}

	var all []versioned

	for _, e := range e.memTable.Entries() {
		if e.SeqNum > maxSeq {
			continue
		}
		all = append(all, versioned{
			Key:      e.Key,
			Value:    e.Value,
			OpType:   e.OpType,
			SeqNum:   e.SeqNum,
			ExpireAt: e.ExpireAt,
		})
	}

	for _, meta := range e.sstables {
		if meta.FirstKey >= endKey || meta.LastKey < startKey {
			for _, rt := range meta.RangeTombs {
				if rt.SeqNum <= maxSeq {
					all = append(all, versioned{
						Key:    rt.StartKey,
						Value:  rt.EndKey,
						OpType: OpDeleteRange,
						SeqNum: rt.SeqNum,
					})
				}
			}
			continue
		}

		entries, err := ReadSSTableEntries(meta.Path, meta)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			if ent.SeqNum <= maxSeq {
				all = append(all, versioned{
					Key:      ent.Key,
					Value:    ent.Value,
					OpType:   ent.OpType,
					SeqNum:   ent.SeqNum,
					ExpireAt: ent.ExpireAt,
				})
			}
		}

		for _, rt := range meta.RangeTombs {
			if rt.SeqNum <= maxSeq {
				all = append(all, versioned{
					Key:    rt.StartKey,
					Value:  rt.EndKey,
					OpType: OpDeleteRange,
					SeqNum: rt.SeqNum,
				})
			}
		}
	}

	var rangeTombs []versioned
	var pointEntries []versioned
	for _, v := range all {
		if v.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, v)
		} else {
			pointEntries = append(pointEntries, v)
		}
	}

	// Sort by key asc, seqNum asc (stable to preserve insertion order for same seqNum in batches)
	sort.SliceStable(pointEntries, func(i, j int) bool {
		if pointEntries[i].Key != pointEntries[j].Key {
			return pointEntries[i].Key < pointEntries[j].Key
		}
		return pointEntries[i].SeqNum < pointEntries[j].SeqNum
	})

	// Group by key and fold merges
	now := nowUnix()
	var results []scanResult
	i := 0
	for i < len(pointEntries) {
		j := i
		for j < len(pointEntries) && pointEntries[j].Key == pointEntries[i].Key {
			j++
		}
		keyGroup := pointEntries[i:j]
		key := keyGroup[0].Key

		if key < startKey || key >= endKey {
			i = j
			continue
		}
		if prefix != "" && !strings.HasPrefix(key, prefix) {
			i = j
			continue
		}

		// Check range tombstones - find highest RT seq for this key
		var highestRT uint64
		for _, rt := range rangeTombs {
			if key >= rt.Key && key <= rt.Value && rt.SeqNum > highestRT {
				highestRT = rt.SeqNum
			}
		}

		// Filter out entries covered by range tombstones
		var filtered []mergeEntry
		for _, v := range keyGroup {
			if highestRT > 0 && v.SeqNum <= highestRT {
				continue
			}
			filtered = append(filtered, mergeEntry{
				Key: v.Key, Value: v.Value, OpType: v.OpType,
				SeqNum: v.SeqNum, ExpireAt: v.ExpireAt,
			})
		}

		if len(filtered) == 0 {
			i = j
			continue
		}

		// Check if there are any merges
		hasMerge := false
		for _, ent := range filtered {
			if ent.OpType == OpMerge {
				hasMerge = true
				break
			}
		}

		if !hasMerge {
			// No merges, just use newest
			newest := filtered[len(filtered)-1]
			if newest.OpType == OpDelete {
				i = j
				continue
			}
			if checkTTL && newest.ExpireAt != 0 && now >= newest.ExpireAt {
				i = j
				continue
			}
			results = append(results, scanResult{Key: key, Value: newest.Value})
		} else {
			// Fold merges
			val, found := foldMergeEntries(filtered)
			if found {
				// Check TTL on base PUT
				expired := false
				if checkTTL {
					for k := len(filtered) - 1; k >= 0; k-- {
						if filtered[k].OpType == OpPut {
							if filtered[k].ExpireAt != 0 && now >= filtered[k].ExpireAt {
								expired = true
							}
							break
						}
					}
				}
				if !expired {
					results = append(results, scanResult{Key: key, Value: val})
				}
			}
		}

		i = j
	}

	sort.Slice(results, func(i, j int) bool {
		return results[i].Key < results[j].Key
	})

	if reverse {
		for i, j := 0, len(results)-1; i < j; i, j = i+1, j-1 {
			results[i], results[j] = results[j], results[i]
		}
	}

	if limit > 0 && len(results) > limit {
		results = results[:limit]
	}

	return results
}

func (e *Engine) Flush() error {
	if e.memTable.Len() == 0 {
		return nil
	}
	return e.flushMemTable()
}

func (e *Engine) flushMemTable() error {
	entries := e.memTable.SortedEntries()
	if len(entries) == 0 {
		return nil
	}

	var maxSeq uint64
	for _, ent := range entries {
		if ent.SeqNum > maxSeq {
			maxSeq = ent.SeqNum
		}
	}

	path := filepath.Join(e.dataDir, fmt.Sprintf("%06d_0.sst", maxSeq))
	meta, err := WriteSSTable(path, entries)
	if err != nil {
		return err
	}
	meta.Level = 0

	e.sstables = append([]*SSTableMeta{meta}, e.sstables...)
	e.sortSSTables()
	e.memTable.Clear()
	if err := e.wal.DeleteSegmentsBefore(maxSeq); err != nil {
		return err
	}
	return nil
}

func (e *Engine) Compact() error {
	return e.fullCompact()
}

func (e *Engine) fullCompact() error {
	var allEntries []*Entry

	for i := len(e.sstables) - 1; i >= 0; i-- {
		meta := e.sstables[i]
		entries, err := ReadSSTableEntries(meta.Path, meta)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			allEntries = append(allEntries, &Entry{
				Key:      ent.Key,
				Value:    ent.Value,
				OpType:   ent.OpType,
				SeqNum:   ent.SeqNum,
				ExpireAt: ent.ExpireAt,
			})
		}
		for _, rt := range meta.RangeTombs {
			allEntries = append(allEntries, &Entry{
				Key:    rt.StartKey,
				Value:  rt.EndKey,
				OpType: OpDeleteRange,
				SeqNum: rt.SeqNum,
			})
		}
	}

	if len(allEntries) == 0 {
		return nil
	}

	minSnapSeq := uint64(math.MaxUint64)
	hasSnaps := false
	for _, sseq := range e.snapshots {
		hasSnaps = true
		if sseq < minSnapSeq {
			minSnapSeq = sseq
		}
	}
	for _, tx := range e.transactions {
		if tx.Active {
			hasSnaps = true
			if tx.SnapshotSeq < minSnapSeq {
				minSnapSeq = tx.SnapshotSeq
			}
		}
	}
	for _, cur := range e.cursors {
		hasSnaps = true
		if cur.SnapSeq < minSnapSeq {
			minSnapSeq = cur.SnapSeq
		}
	}

	sort.Slice(allEntries, func(i, j int) bool {
		if allEntries[i].Key != allEntries[j].Key {
			return allEntries[i].Key < allEntries[j].Key
		}
		return allEntries[i].SeqNum > allEntries[j].SeqNum
	})

	var rangeTombs []*Entry
	var pointEntries []*Entry
	for _, e := range allEntries {
		if e.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, e)
		} else {
			pointEntries = append(pointEntries, e)
		}
	}

	now := nowUnix()

	var merged []*Entry
	i := 0
	for i < len(pointEntries) {
		j := i
		for j < len(pointEntries) && pointEntries[j].Key == pointEntries[i].Key {
			j++
		}
		keyEntries := pointEntries[i:j] // sorted by seqNum desc

		newest := keyEntries[0]
		newestExpired := newest.ExpireAt != 0 && now >= newest.ExpireAt

		if newestExpired && newest.OpType != OpDelete {
			if !hasSnaps {
				// No snapshots, GC all versions of expired key
				i = j
				continue
			}
			// Has snapshots: keep versions that snapshots might need
			keptAny := false
			for k := 0; k < len(keyEntries); k++ {
				ent := keyEntries[k]
				if ent.SeqNum >= minSnapSeq {
					merged = append(merged, ent)
					keptAny = true
				} else if !keptAny {
					merged = append(merged, ent)
					keptAny = true
					break
				} else {
					break
				}
			}
			i = j
			continue
		}

		// Check if this key group has any merge entries
		hasMergeEntries := false
		for _, ent := range keyEntries {
			if ent.OpType == OpMerge {
				hasMergeEntries = true
				break
			}
		}

		if hasMergeEntries {
			// Handle merge collapse during compaction
			if !hasSnaps {
				// No snapshots: collapse all merges into a single PUT
				// keyEntries is sorted by seqNum desc, reverse for folding
				var forFold []mergeEntry
				for k := len(keyEntries) - 1; k >= 0; k-- {
					forFold = append(forFold, mergeEntry{
						Key: keyEntries[k].Key, Value: keyEntries[k].Value,
						OpType: keyEntries[k].OpType, SeqNum: keyEntries[k].SeqNum,
						ExpireAt: keyEntries[k].ExpireAt,
					})
				}
				val, found := foldMergeEntries(forFold)
				if found {
					merged = append(merged, &Entry{
						Key: keyEntries[0].Key, Value: val, OpType: OpPut,
						SeqNum: keyEntries[0].SeqNum, // use newest seqnum
					})
				}
			} else {
				// Has snapshots: keep entries that snapshots need to see
				// We can collapse runs of merges only if no snapshot falls within them
				for _, ent := range keyEntries {
					merged = append(merged, ent)
				}
			}
			i = j
			continue
		}

		// Normal MVCC GC (no merge entries)
		merged = append(merged, keyEntries[0])
		if len(keyEntries) > 1 {
			if !hasSnaps {
				// No snapshots: keep only newest
			} else {
				keptBelowSnap := keyEntries[0].SeqNum <= minSnapSeq
				for k := 1; k < len(keyEntries); k++ {
					ent := keyEntries[k]
					if ent.SeqNum >= minSnapSeq {
						merged = append(merged, ent)
					} else if !keptBelowSnap {
						merged = append(merged, ent)
						keptBelowSnap = true
					}
				}
			}
		}

		i = j
	}

	var final []*Entry
	for _, e := range merged {
		if e.OpType == OpDelete {
			if hasSnaps && e.SeqNum >= minSnapSeq {
				final = append(final, e)
				continue
			}
			continue
		}
		covered := false
		for _, rt := range rangeTombs {
			if e.Key >= rt.Key && e.Key <= rt.Value && rt.SeqNum > e.SeqNum {
				covered = true
				break
			}
		}
		if covered {
			if hasSnaps && e.SeqNum >= minSnapSeq {
				final = append(final, e)
			} else if hasSnaps {
				for _, rt := range rangeTombs {
					if e.Key >= rt.Key && e.Key <= rt.Value && rt.SeqNum > e.SeqNum && rt.SeqNum > minSnapSeq {
						final = append(final, e)
						break
					}
				}
			}
			continue
		}
		final = append(final, e)
	}

	if hasSnaps {
		for _, rt := range rangeTombs {
			if rt.SeqNum >= minSnapSeq {
				final = append(final, rt)
			}
		}
	}

	sort.Slice(final, func(i, j int) bool {
		if final[i].Key != final[j].Key {
			return final[i].Key < final[j].Key
		}
		return final[i].SeqNum < final[j].SeqNum
	})

	for _, meta := range e.sstables {
		os.Remove(meta.Path)
	}
	e.sstables = nil

	if len(final) == 0 {
		return nil
	}

	fileCounter := e.nextSeqNum
	for len(final) > 0 {
		chunkSize := 0
		chunkEnd := 0
		for i, ent := range final {
			s := len(ent.Key) + len(ent.Value) + 21
			if chunkSize+s > L1TargetSSTableSize && i > 0 {
				break
			}
			chunkSize += s
			chunkEnd = i + 1
		}
		chunk := final[:chunkEnd]
		final = final[chunkEnd:]

		fid := fileCounter
		fileCounter++

		path := filepath.Join(e.dataDir, fmt.Sprintf("%06d_1.sst", fid))
		meta, err := WriteSSTable(path, chunk)
		if err != nil {
			return err
		}
		meta.Level = 1
		e.sstables = append(e.sstables, meta)
	}
	e.nextSeqNum = fileCounter

	e.sortSSTables()
	return nil
}

func (e *Engine) maybeCompact() {
	l0Count := 0
	for _, m := range e.sstables {
		if m.Level == 0 {
			l0Count++
		}
	}
	if l0Count >= L0CompactionThreshold {
		e.compactL0()
	}
}

func (e *Engine) compactL0() error {
	var l0Tables []*SSTableMeta
	var l1Tables []*SSTableMeta
	var otherTables []*SSTableMeta

	for _, m := range e.sstables {
		switch m.Level {
		case 0:
			l0Tables = append(l0Tables, m)
		case 1:
			l1Tables = append(l1Tables, m)
		default:
			otherTables = append(otherTables, m)
		}
	}

	if len(l0Tables) == 0 {
		return nil
	}

	minKey, maxKey := l0Tables[0].FirstKey, l0Tables[0].LastKey
	for _, m := range l0Tables[1:] {
		if m.FirstKey < minKey {
			minKey = m.FirstKey
		}
		if m.LastKey > maxKey {
			maxKey = m.LastKey
		}
	}

	var overlapping []*SSTableMeta
	var nonOverlapping []*SSTableMeta
	for _, m := range l1Tables {
		if m.LastKey >= minKey && m.FirstKey <= maxKey {
			overlapping = append(overlapping, m)
		} else {
			nonOverlapping = append(nonOverlapping, m)
		}
	}

	var allEntries []*Entry

	for _, m := range overlapping {
		entries, err := ReadSSTableEntries(m.Path, m)
		if err != nil {
			return err
		}
		for _, ent := range entries {
			allEntries = append(allEntries, &Entry{
				Key: ent.Key, Value: ent.Value, OpType: ent.OpType, SeqNum: ent.SeqNum, ExpireAt: ent.ExpireAt,
			})
		}
		for _, rt := range m.RangeTombs {
			allEntries = append(allEntries, &Entry{
				Key: rt.StartKey, Value: rt.EndKey, OpType: OpDeleteRange, SeqNum: rt.SeqNum,
			})
		}
	}

	sort.Slice(l0Tables, func(i, j int) bool {
		return l0Tables[i].MaxSeqNum < l0Tables[j].MaxSeqNum
	})
	for _, m := range l0Tables {
		entries, err := ReadSSTableEntries(m.Path, m)
		if err != nil {
			return err
		}
		for _, ent := range entries {
			allEntries = append(allEntries, &Entry{
				Key: ent.Key, Value: ent.Value, OpType: ent.OpType, SeqNum: ent.SeqNum, ExpireAt: ent.ExpireAt,
			})
		}
		for _, rt := range m.RangeTombs {
			allEntries = append(allEntries, &Entry{
				Key: rt.StartKey, Value: rt.EndKey, OpType: OpDeleteRange, SeqNum: rt.SeqNum,
			})
		}
	}

	sort.Slice(allEntries, func(i, j int) bool {
		if allEntries[i].Key != allEntries[j].Key {
			return allEntries[i].Key < allEntries[j].Key
		}
		return allEntries[i].SeqNum > allEntries[j].SeqNum
	})

	var rangeTombs []*Entry
	var pointEntries []*Entry
	for _, ent := range allEntries {
		if ent.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, ent)
		} else {
			pointEntries = append(pointEntries, ent)
		}
	}

	// ---- MVCC-aware GC for L0 compaction (same logic as fullCompact) ----
	minSnapSeq := uint64(math.MaxUint64)
	hasSnaps := false
	for _, sseq := range e.snapshots {
		hasSnaps = true
		if sseq < minSnapSeq {
			minSnapSeq = sseq
		}
	}
	for _, tx := range e.transactions {
		if tx.Active {
			hasSnaps = true
			if tx.SnapshotSeq < minSnapSeq {
				minSnapSeq = tx.SnapshotSeq
			}
		}
	}
	for _, cur := range e.cursors {
		hasSnaps = true
		if cur.SnapSeq < minSnapSeq {
			minSnapSeq = cur.SnapSeq
		}
	}

	now := nowUnix()

	var merged []*Entry
	ci := 0
	for ci < len(pointEntries) {
		cj := ci
		for cj < len(pointEntries) && pointEntries[cj].Key == pointEntries[ci].Key {
			cj++
		}
		keyEntries := pointEntries[ci:cj]

		newest := keyEntries[0]
		newestExpired := newest.ExpireAt != 0 && now >= newest.ExpireAt

		if newestExpired && newest.OpType != OpDelete {
			if !hasSnaps {
				ci = cj
				continue
			}
			keptAny := false
			for k := 0; k < len(keyEntries); k++ {
				ent := keyEntries[k]
				if ent.SeqNum >= minSnapSeq {
					merged = append(merged, ent)
					keptAny = true
				} else if !keptAny {
					merged = append(merged, ent)
					keptAny = true
					break
				} else {
					break
				}
			}
			ci = cj
			continue
		}

		// Check if this key group has any merge entries
		hasMergeEntries := false
		for _, ent := range keyEntries {
			if ent.OpType == OpMerge {
				hasMergeEntries = true
				break
			}
		}

		if hasMergeEntries {
			if !hasSnaps {
				// No snapshots: collapse all merges into a single PUT
				var forFold []mergeEntry
				for k := len(keyEntries) - 1; k >= 0; k-- {
					forFold = append(forFold, mergeEntry{
						Key: keyEntries[k].Key, Value: keyEntries[k].Value,
						OpType: keyEntries[k].OpType, SeqNum: keyEntries[k].SeqNum,
						ExpireAt: keyEntries[k].ExpireAt,
					})
				}
				val, found := foldMergeEntries(forFold)
				if found {
					merged = append(merged, &Entry{
						Key: keyEntries[0].Key, Value: val, OpType: OpPut,
						SeqNum: keyEntries[0].SeqNum,
					})
				}
			} else {
				// Has snapshots: keep entries that snapshots need
				for _, ent := range keyEntries {
					merged = append(merged, ent)
				}
			}
			ci = cj
			continue
		}

		// Normal MVCC GC
		merged = append(merged, keyEntries[0])
		if len(keyEntries) > 1 {
			if !hasSnaps {
				// keep only newest
			} else {
				keptBelowSnap := keyEntries[0].SeqNum <= minSnapSeq
				for k := 1; k < len(keyEntries); k++ {
					ent := keyEntries[k]
					if ent.SeqNum >= minSnapSeq {
						merged = append(merged, ent)
					} else if !keptBelowSnap {
						merged = append(merged, ent)
						keptBelowSnap = true
					}
				}
			}
		}
		ci = cj
	}

	// Filter tombstones
	var deduped []*Entry
	for _, ent := range merged {
		if ent.OpType == OpDelete {
			if hasSnaps && ent.SeqNum >= minSnapSeq {
				deduped = append(deduped, ent)
				continue
			}
			// can drop if no deeper levels or no other tables
			continue
		}
		deduped = append(deduped, ent)
	}
	// ---- end MVCC-aware GC ----

	deepest := 0
	for _, m := range otherTables {
		if m.Level > deepest {
			deepest = m.Level
		}
	}
	if deepest <= 1 && len(otherTables) == 0 {
		var live []*Entry
		for _, ent := range deduped {
			if ent.OpType != OpDelete {
				covered := false
				for _, rt := range rangeTombs {
					if ent.Key >= rt.Key && ent.Key <= rt.Value && rt.SeqNum > ent.SeqNum {
						covered = true
						break
					}
				}
				if !covered {
					live = append(live, ent)
				} else if hasSnaps && ent.SeqNum >= minSnapSeq {
					live = append(live, ent)
				}
			} else {
				// Keep delete tombstones that snapshots need
				if hasSnaps && ent.SeqNum >= minSnapSeq {
					live = append(live, ent)
				}
			}
		}
		deduped = live
		// Keep range tombstones that snapshots need
		if hasSnaps {
			for _, rt := range rangeTombs {
				if rt.SeqNum >= minSnapSeq {
					deduped = append(deduped, rt)
				}
			}
			rangeTombs = nil
		} else {
			rangeTombs = nil
		}
	} else {
		// Keep delete tombstones and range tombstones when deeper levels exist
		deduped = append(deduped, rangeTombs...)
		rangeTombs = nil
	}

	sort.Slice(deduped, func(i, j int) bool {
		if deduped[i].Key != deduped[j].Key {
			return deduped[i].Key < deduped[j].Key
		}
		return deduped[i].SeqNum < deduped[j].SeqNum
	})

	var newTables []*SSTableMeta
	remaining := deduped
	fileCounter := e.nextSeqNum
	for len(remaining) > 0 {
		chunkSize := 0
		chunkEnd := 0
		for i, ent := range remaining {
			s := len(ent.Key) + len(ent.Value) + 21
			if chunkSize+s > L1TargetSSTableSize && i > 0 {
				break
			}
			chunkSize += s
			chunkEnd = i + 1
		}
		chunk := remaining[:chunkEnd]
		remaining = remaining[chunkEnd:]

		fid := fileCounter
		fileCounter++

		path := filepath.Join(e.dataDir, fmt.Sprintf("%06d_1.sst", fid))
		meta, err := WriteSSTable(path, chunk)
		if err != nil {
			return err
		}
		meta.Level = 1
		newTables = append(newTables, meta)
	}
	e.nextSeqNum = fileCounter

	for _, m := range l0Tables {
		os.Remove(m.Path)
	}
	for _, m := range overlapping {
		os.Remove(m.Path)
	}

	e.sstables = nil
	e.sstables = append(e.sstables, newTables...)
	e.sstables = append(e.sstables, nonOverlapping...)
	e.sstables = append(e.sstables, otherTables...)
	e.sortSSTables()
	return nil
}

// Snapshot operations
func (e *Engine) CreateSnapshot() uint64 {
	id := e.nextSnapID
	e.nextSnapID++
	e.snapshots[id] = e.nextSeqNum - 1
	return id
}

func (e *Engine) SnapGet(snapID uint64, key string) (string, bool, error) {
	seq, ok := e.snapshots[snapID]
	if !ok {
		return "", false, fmt.Errorf("invalid snapshot")
	}
	// Snapshots do NOT check TTL - they see the data as it was at snapshot time
	val, found, err := e.getAt(key, seq, false)
	if err != nil {
		return "", false, err
	}
	return val, found, nil
}

func (e *Engine) SnapScan(snapID uint64, startKey, endKey, prefix string, limit int, reverse bool) ([]scanResult, error) {
	seq, ok := e.snapshots[snapID]
	if !ok {
		return nil, fmt.Errorf("invalid snapshot")
	}
	return e.scanAt(startKey, endKey, prefix, limit, reverse, seq, false), nil
}

func (e *Engine) SnapRelease(snapID uint64) error {
	if _, ok := e.snapshots[snapID]; !ok {
		return fmt.Errorf("invalid snapshot")
	}
	delete(e.snapshots, snapID)
	return nil
}

// Transaction operations
func (e *Engine) Begin() uint64 {
	id := e.nextTxID
	e.nextTxID++
	e.transactions[id] = &Transaction{
		ID:          id,
		SnapshotSeq: e.nextSeqNum - 1,
		Active:      true,
	}
	return id
}

func (e *Engine) TxPut(txID uint64, key, value string, expireAt uint64) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.WriteBuffer = append(tx.WriteBuffer, &Entry{
		Key: key, Value: value, OpType: OpPut, SeqNum: math.MaxUint64, ExpireAt: expireAt,
	})
	return nil
}

func (e *Engine) TxDelete(txID uint64, key string) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.WriteBuffer = append(tx.WriteBuffer, &Entry{
		Key: key, Value: "", OpType: OpDelete, SeqNum: math.MaxUint64,
	})
	return nil
}

func (e *Engine) TxDeleteRange(txID uint64, startKey, endKey string) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.WriteBuffer = append(tx.WriteBuffer, &Entry{
		Key: startKey, Value: endKey, OpType: OpDeleteRange, SeqNum: math.MaxUint64,
	})
	return nil
}

func (e *Engine) TxMerge(txID uint64, key, operand string) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.WriteBuffer = append(tx.WriteBuffer, &Entry{
		Key: key, Value: operand, OpType: OpMerge, SeqNum: math.MaxUint64,
	})
	return nil
}

func (e *Engine) TxGet(txID uint64, key string) (string, bool, error) {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return "", false, fmt.Errorf("invalid transaction")
	}

	// Collect write buffer entries for this key (in order)
	var wbEntries []mergeEntry
	var wbRangeDeleted bool
	for _, wb := range tx.WriteBuffer {
		if wb.OpType == OpDeleteRange {
			if key >= wb.Key && key <= wb.Value {
				wbRangeDeleted = true
				wbEntries = nil // range delete clears previous entries
			}
			continue
		}
		if wb.Key == key {
			wbEntries = append(wbEntries, mergeEntry{
				Key: wb.Key, Value: wb.Value, OpType: wb.OpType,
				SeqNum: wb.SeqNum, ExpireAt: wb.ExpireAt,
			})
		}
	}

	// Check if write buffer has any merge entries
	wbHasMerge := false
	wbHasBase := false
	for _, we := range wbEntries {
		if we.OpType == OpMerge {
			wbHasMerge = true
		}
		if we.OpType == OpPut || we.OpType == OpDelete {
			wbHasBase = true
		}
	}

	if !wbHasMerge && len(wbEntries) > 0 {
		// No merges in write buffer, just use the latest entry
		latest := wbEntries[len(wbEntries)-1]
		if latest.OpType == OpDelete {
			return "", false, nil
		}
		if isExpired(latest.ExpireAt) {
			return "", false, nil
		}
		return latest.Value, true, nil
	}

	if wbHasMerge && wbHasBase {
		// Write buffer has both merges and a base - fold just the write buffer
		val, found := foldMergeEntries(wbEntries)
		if !found {
			return "", false, nil
		}
		return val, true, nil
	}

	if wbRangeDeleted && !wbHasMerge {
		return "", false, nil
	}

	if wbRangeDeleted && wbHasMerge {
		// Range deleted then merged - fold just the merge entries
		val, found := foldMergeEntries(wbEntries)
		if !found {
			return "", false, nil
		}
		return val, true, nil
	}

	if len(wbEntries) == 0 && !wbRangeDeleted {
		// Nothing in write buffer, use snapshot read
		return e.getAt(key, tx.SnapshotSeq, true)
	}

	// wbHasMerge but no base in write buffer - need to get base from engine
	val, found, err := e.getAt(key, tx.SnapshotSeq, true)
	if err != nil {
		return "", false, err
	}

	if found {
		// Prepend the engine value as a base PUT
		base := []mergeEntry{{Key: key, Value: val, OpType: OpPut, SeqNum: 0}}
		all := append(base, wbEntries...)
		result, ok := foldMergeEntries(all)
		if !ok {
			return "", false, nil
		}
		return result, true, nil
	}

	// Key not found in engine - fold just the merges
	val2, found2 := foldMergeEntries(wbEntries)
	if !found2 {
		return "", false, nil
	}
	return val2, true, nil
}

func (e *Engine) TxScan(txID uint64, startKey, endKey, prefix string, limit int, reverse bool) ([]scanResult, error) {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return nil, fmt.Errorf("invalid transaction")
	}

	// Get snapshot results with merge folding
	snapResults := e.scanAt(startKey, endKey, prefix, 0, false, tx.SnapshotSeq, true)

	resultMap := make(map[string]string)
	for _, r := range snapResults {
		resultMap[r.Key] = r.Value
	}

	// Process write buffer: collect all ops per key in order
	var wbRangeTombs []*Entry
	wbKeyOps := make(map[string][]mergeEntry)
	var wbKeyOrder []string
	for _, wb := range tx.WriteBuffer {
		if wb.OpType == OpDeleteRange {
			wbRangeTombs = append(wbRangeTombs, wb)
			// Range delete removes keys from resultMap
			for key := range resultMap {
				if key >= wb.Key && key <= wb.Value {
					delete(resultMap, key)
				}
			}
			// Also clear accumulated wb ops for keys in range
			for key := range wbKeyOps {
				if key >= wb.Key && key <= wb.Value {
					delete(wbKeyOps, key)
				}
			}
			continue
		}
		if _, seen := wbKeyOps[wb.Key]; !seen {
			wbKeyOrder = append(wbKeyOrder, wb.Key)
		}
		wbKeyOps[wb.Key] = append(wbKeyOps[wb.Key], mergeEntry{
			Key: wb.Key, Value: wb.Value, OpType: wb.OpType,
			SeqNum: wb.SeqNum, ExpireAt: wb.ExpireAt,
		})
	}

	// Apply write buffer ops to resultMap
	for key, ops := range wbKeyOps {
		if key < startKey || key >= endKey {
			continue
		}
		if prefix != "" && !strings.HasPrefix(key, prefix) {
			continue
		}

		hasMerge := false
		hasBase := false
		for _, op := range ops {
			if op.OpType == OpMerge {
				hasMerge = true
			}
			if op.OpType == OpPut || op.OpType == OpDelete {
				hasBase = true
			}
		}

		if !hasMerge {
			// No merges, just use latest
			latest := ops[len(ops)-1]
			if latest.OpType == OpDelete {
				delete(resultMap, key)
			} else {
				if isExpired(latest.ExpireAt) {
					delete(resultMap, key)
				} else {
					resultMap[key] = latest.Value
				}
			}
			continue
		}

		if hasBase {
			// Has both base and merges in write buffer, fold them
			val, found := foldMergeEntries(ops)
			if found {
				resultMap[key] = val
			} else {
				delete(resultMap, key)
			}
		} else {
			// Only merges in write buffer, need engine base
			if existing, ok := resultMap[key]; ok {
				// Prepend engine value as base
				base := []mergeEntry{{Key: key, Value: existing, OpType: OpPut, SeqNum: 0}}
				all := append(base, ops...)
				val, found := foldMergeEntries(all)
				if found {
					resultMap[key] = val
				} else {
					delete(resultMap, key)
				}
			} else {
				// No engine value, fold just merges
				val, found := foldMergeEntries(ops)
				if found {
					resultMap[key] = val
				}
			}
		}
	}

	var results []scanResult
	for key, val := range resultMap {
		if prefix != "" && !strings.HasPrefix(key, prefix) {
			continue
		}
		results = append(results, scanResult{Key: key, Value: val})
	}

	sort.Slice(results, func(i, j int) bool {
		return results[i].Key < results[j].Key
	})

	if reverse {
		for i, j := 0, len(results)-1; i < j; i, j = i+1, j-1 {
			results[i], results[j] = results[j], results[i]
		}
	}

	if limit > 0 && len(results) > limit {
		results = results[:limit]
	}

	return results, nil
}

func (e *Engine) Commit(txID uint64) (uint64, bool, error) {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return 0, false, fmt.Errorf("invalid transaction")
	}

	for _, wb := range tx.WriteBuffer {
		if wb.OpType == OpDeleteRange {
			if e.hasKeyInRangeAfter(wb.Key, wb.Value, tx.SnapshotSeq) {
				tx.Active = false
				delete(e.transactions, txID)
				return 0, true, nil
			}
			continue
		}
		if e.hasKeyModifiedAfter(wb.Key, tx.SnapshotSeq) {
			tx.Active = false
			delete(e.transactions, txID)
			return 0, true, nil
		}
	}

	seq := e.nextSeqNum
	e.nextSeqNum++

	var ops []WALOp
	for _, wb := range tx.WriteBuffer {
		ops = append(ops, WALOp{Op: wb.OpType, Key: wb.Key, Value: wb.Value, ExpireAt: wb.ExpireAt})
	}
	if len(ops) > 0 {
		if err := e.wal.AppendBatch(seq, ops); err != nil {
			return 0, false, err
		}
	}

	for _, wb := range tx.WriteBuffer {
		e.memTable.Add(&Entry{Key: wb.Key, Value: wb.Value, OpType: wb.OpType, SeqNum: seq, ExpireAt: wb.ExpireAt})
	}

	tx.Active = false
	delete(e.transactions, txID)

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		e.flushMemTable()
		e.maybeCompact()
	}

	return seq, false, nil
}

func (e *Engine) Rollback(txID uint64) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.Active = false
	delete(e.transactions, txID)
	return nil
}

func (e *Engine) hasKeyModifiedAfter(key string, afterSeq uint64) bool {
	if e.memTable.HasKeyWithSeqGreaterThan(key, afterSeq) {
		return true
	}
	for _, ent := range e.memTable.Entries() {
		if ent.OpType == OpDeleteRange && ent.SeqNum > afterSeq {
			if key >= ent.Key && key <= ent.Value {
				return true
			}
		}
	}
	for _, meta := range e.sstables {
		if meta.MinSeqNum > afterSeq || meta.MaxSeqNum > afterSeq {
			entries, err := ReadSSTableEntries(meta.Path, meta)
			if err != nil {
				continue
			}
			for _, ent := range entries {
				if ent.Key == key && ent.SeqNum > afterSeq {
					return true
				}
			}
			for _, rt := range meta.RangeTombs {
				if rt.SeqNum > afterSeq && key >= rt.StartKey && key <= rt.EndKey {
					return true
				}
			}
		}
	}
	return false
}

func (e *Engine) hasKeyInRangeAfter(startKey, endKey string, afterSeq uint64) bool {
	if e.memTable.HasAnyKeyInRangeWithSeqGreaterThan(startKey, endKey, afterSeq) {
		return true
	}
	for _, meta := range e.sstables {
		if meta.MaxSeqNum > afterSeq {
			entries, err := ReadSSTableEntries(meta.Path, meta)
			if err != nil {
				continue
			}
			for _, ent := range entries {
				if ent.Key >= startKey && ent.Key <= endKey && ent.SeqNum > afterSeq {
					return true
				}
			}
		}
	}
	return false
}

// WriteBatch executes a batch of operations atomically
func (e *Engine) WriteBatch(ops []WALOp) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendBatch(seq, ops); err != nil {
		return 0, err
	}

	for _, op := range ops {
		e.memTable.Add(&Entry{Key: op.Key, Value: op.Value, OpType: op.Op, SeqNum: seq, ExpireAt: op.ExpireAt})
	}

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		e.flushMemTable()
		e.maybeCompact()
	}

	return seq, nil
}

// TTL returns remaining seconds until expiration.
// Returns -1 if no TTL. Returns error if key not found.
func (e *Engine) TTL(key string) (int64, error) {
	ent, found := e.getEntryAt(key, math.MaxUint64)
	if !found {
		return 0, fmt.Errorf("NOT_FOUND")
	}
	if isExpired(ent.ExpireAt) {
		return 0, fmt.Errorf("NOT_FOUND")
	}
	if ent.ExpireAt == 0 {
		return -1, nil
	}
	remaining := int64(ent.ExpireAt) - int64(nowUnix())
	if remaining < 0 {
		return 0, fmt.Errorf("NOT_FOUND")
	}
	return remaining, nil
}

func (e *Engine) Stats() map[string]string {
	l0Count := 0
	totalSSTCount := len(e.sstables)
	for _, m := range e.sstables {
		if m.Level == 0 {
			l0Count++
		}
	}

	totalKeys, expiredKeys := e.countKeysWithTTL()
	mergeOps := e.countMergeOperations()

	walSize, _ := e.wal.Size()

	var currentSeq uint64
	if e.nextSeqNum > 0 {
		currentSeq = e.nextSeqNum - 1
	}

	stats := map[string]string{
		"memtable_size":       fmt.Sprintf("%d", e.memTable.DataSize()),
		"l0_sstable_count":    fmt.Sprintf("%d", l0Count),
		"total_sstable_count": fmt.Sprintf("%d", totalSSTCount),
		"total_keys":          fmt.Sprintf("%d", totalKeys),
		"expired_keys":        fmt.Sprintf("%d", expiredKeys),
		"wal_size":            fmt.Sprintf("%d", walSize),
		"current_seqnum":      fmt.Sprintf("%d", currentSeq),
		"open_snapshots":      fmt.Sprintf("%d", len(e.snapshots)),
		"open_transactions":   fmt.Sprintf("%d", len(e.transactions)),
		"merge_operations":    fmt.Sprintf("%d", mergeOps),
		"open_cursors":        fmt.Sprintf("%d", len(e.cursors)),
	}
	return stats
}

func (e *Engine) countMergeOperations() int {
	count := 0
	// Count in memtable
	for _, ent := range e.memTable.Entries() {
		if ent.OpType == OpMerge {
			count++
		}
	}
	// Count in SSTables
	for _, meta := range e.sstables {
		entries, err := ReadSSTableEntries(meta.Path, meta)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			if ent.OpType == OpMerge {
				count++
			}
		}
	}
	return count
}

func (e *Engine) countKeysWithTTL() (totalLive int, expiredCount int) {
	// Get all keys without TTL filtering (checkTTL=false)
	allResults := e.scanAt("", "\xff\xff\xff\xff", "", 0, false, math.MaxUint64, false)
	now := nowUnix()

	for _, r := range allResults {
		ent, found := e.getEntryAt(r.Key, math.MaxUint64)
		if !found {
			continue
		}
		if ent.ExpireAt != 0 && now >= ent.ExpireAt {
			expiredCount++
		} else {
			totalLive++
		}
	}
	return totalLive, expiredCount
}

// Cursor operations

func (e *Engine) CursorOpen(prefix string, reverse bool) uint64 {
	// Take a snapshot at current seq
	snapSeq := e.nextSeqNum - 1

	// Scan all visible keys at this snapshot
	// Use wide range and no limit, TTL-aware (cursors see consistent snapshot, expired keys invisible)
	results := e.scanAt("", "\xff\xff\xff\xff", prefix, 0, false, snapSeq, true)

	keys := make([]string, len(results))
	values := make([]string, len(results))
	for i, r := range results {
		keys[i] = r.Key
		values[i] = r.Value
	}

	if reverse {
		// Reverse the sorted list
		for i, j := 0, len(keys)-1; i < j; i, j = i+1, j-1 {
			keys[i], keys[j] = keys[j], keys[i]
			values[i], values[j] = values[j], values[i]
		}
	}

	id := e.nextCursorID
	e.nextCursorID++
	e.cursors[id] = &Cursor{
		ID:       id,
		SnapSeq:  snapSeq,
		Keys:     keys,
		Values:   values,
		Position: -1, // before first
		Reverse:  reverse,
		Prefix:   prefix,
	}
	return id
}

func (e *Engine) CursorNext(cursorID uint64) (string, string, bool, error) {
	c, ok := e.cursors[cursorID]
	if !ok {
		return "", "", false, fmt.Errorf("invalid cursor")
	}
	c.Position++
	if c.Position >= len(c.Keys) {
		c.Position = len(c.Keys)
		return "", "", false, nil
	}
	return c.Keys[c.Position], c.Values[c.Position], true, nil
}

func (e *Engine) CursorPrev(cursorID uint64) (string, string, bool, error) {
	c, ok := e.cursors[cursorID]
	if !ok {
		return "", "", false, fmt.Errorf("invalid cursor")
	}
	c.Position--
	if c.Position < 0 {
		c.Position = -1
		return "", "", false, nil
	}
	return c.Keys[c.Position], c.Values[c.Position], true, nil
}

func (e *Engine) CursorSeek(cursorID uint64, seekKey string) (string, string, bool, error) {
	c, ok := e.cursors[cursorID]
	if !ok {
		return "", "", false, fmt.Errorf("invalid cursor")
	}

	if !c.Reverse {
		// Forward cursor: find smallest key >= seekKey
		idx := sort.SearchStrings(c.Keys, seekKey)
		if idx >= len(c.Keys) {
			c.Position = len(c.Keys)
			return "", "", false, nil
		}
		c.Position = idx
		return c.Keys[idx], c.Values[idx], true, nil
	} else {
		// Reverse cursor: keys are in descending order
		// Find largest key <= seekKey
		found := -1
		for i, k := range c.Keys {
			if k <= seekKey {
				found = i
				break
			}
		}
		if found == -1 {
			c.Position = len(c.Keys)
			return "", "", false, nil
		}
		c.Position = found
		return c.Keys[found], c.Values[found], true, nil
	}
}

func (e *Engine) CursorClose(cursorID uint64) error {
	if _, ok := e.cursors[cursorID]; !ok {
		return fmt.Errorf("invalid cursor")
	}
	delete(e.cursors, cursorID)
	return nil
}

// Verify checks all SSTable files in the data directory for integrity.
func (e *Engine) Verify() (bool, []string) {
	sstFiles, _ := filepath.Glob(filepath.Join(e.dataDir, "*.sst"))
	var corrupted []string
	for _, path := range sstFiles {
		if err := VerifySSTable(path); err != nil {
			corrupted = append(corrupted, fmt.Sprintf("CORRUPT: %s (%s)", filepath.Base(path), err.Error()))
		}
	}
	if len(corrupted) == 0 {
		return true, nil
	}
	return false, corrupted
}


// Backup creates a consistent point-in-time copy of the database at backupDir.
func (e *Engine) Backup(backupDir string) error {
	// Flush current memtable to ensure all data is in SSTables
	if e.memTable.Len() > 0 {
		if err := e.flushMemTable(); err != nil {
			return err
		}
	}

	// Overwrite if exists
	os.RemoveAll(backupDir)
	if err := os.MkdirAll(backupDir, 0755); err != nil {
		return err
	}

	// Copy all SSTable files
	for _, meta := range e.sstables {
		srcPath := meta.Path
		fileName := filepath.Base(srcPath)
		dstPath := filepath.Join(backupDir, fileName)
		if err := copyFile(srcPath, dstPath); err != nil {
			return err
		}
	}

	// Write backup.meta
	maxSeq := uint64(0)
	if e.nextSeqNum > 1 {
		maxSeq = e.nextSeqNum - 1
	}

	metaPath := filepath.Join(backupDir, "backup.meta")
	f, err := os.Create(metaPath)
	if err != nil {
		return err
	}
	defer f.Close()

	fmt.Fprintf(f, "max_seqnum=%d\n", maxSeq)
	for _, meta := range e.sstables {
		fileName := filepath.Base(meta.Path)
		fmt.Fprintf(f, "%s %d %d\n", fileName, meta.Level, meta.MaxSeqNum)
	}

	return nil
}

// Restore loads a backup from backupDir.
func (e *Engine) Restore(backupDir string) error {
	// Check if backup exists
	if _, err := os.Stat(backupDir); os.IsNotExist(err) {
		return fmt.Errorf("backup not found")
	}

	// Parse backup.meta
	metaPath := filepath.Join(backupDir, "backup.meta")
	metaFile, err := os.Open(metaPath)
	if err != nil {
		return fmt.Errorf("backup not found")
	}

	bscanner := bufio.NewScanner(metaFile)
	var maxSeqNum uint64
	type sstInfo struct {
		Filename string
		Level    int
		MaxSeq   uint64
	}
	var sstInfos []sstInfo

	lineNum := 0
	for bscanner.Scan() {
		line := strings.TrimSpace(bscanner.Text())
		if line == "" {
			continue
		}
		if lineNum == 0 {
			// Parse header: max_seqnum=N
			if strings.HasPrefix(line, "max_seqnum=") {
				val := strings.TrimPrefix(line, "max_seqnum=")
				maxSeqNum, _ = strconv.ParseUint(val, 10, 64)
			}
		} else {
			// Parse SSTable info: filename level max_seqnum
			parts := strings.Fields(line)
			if len(parts) >= 3 {
				level, _ := strconv.Atoi(parts[1])
				mseq, _ := strconv.ParseUint(parts[2], 10, 64)
				sstInfos = append(sstInfos, sstInfo{
					Filename: parts[0],
					Level:    level,
					MaxSeq:   mseq,
				})
			}
		}
		lineNum++
	}
	metaFile.Close()

	// Close current WAL
	if e.wal != nil {
		e.wal.Close()
		e.wal = nil
	}

	// Clear the entire current data directory (remove all .sst and wal files)
	sstFiles, _ := filepath.Glob(filepath.Join(e.dataDir, "*.sst"))
	for _, f := range sstFiles {
		os.Remove(f)
	}
	walFiles, _ := filepath.Glob(filepath.Join(e.dataDir, "wal_*.log"))
	for _, f := range walFiles {
		os.Remove(f)
	}
	tmpFiles, _ := filepath.Glob(filepath.Join(e.dataDir, "*.tmp"))
	for _, f := range tmpFiles {
		os.Remove(f)
	}

	// Copy SSTable files from backup to data directory
	for _, info := range sstInfos {
		srcPath := filepath.Join(backupDir, info.Filename)
		dstPath := filepath.Join(e.dataDir, info.Filename)
		if err := copyFile(srcPath, dstPath); err != nil {
			return err
		}
	}

	// Rebuild in-memory state
	e.sstables = nil
	for _, info := range sstInfos {
		path := filepath.Join(e.dataDir, info.Filename)
		meta, err := ReadSSTableMeta(path)
		if err != nil {
			continue
		}
		meta.Level = info.Level
		e.sstables = append(e.sstables, meta)
	}
	e.sortSSTables()

	// Set sequence number
	e.nextSeqNum = maxSeqNum + 1

	// Clear memtable
	e.memTable.Clear()

	// Create fresh WAL
	wal, err := OpenWAL(e.dataDir)
	if err != nil {
		return err
	}
	e.wal = wal

	// Invalidate all open snapshots, transactions, and cursors
	e.snapshots = make(map[uint64]uint64)
	e.transactions = make(map[uint64]*Transaction)
	e.cursors = make(map[uint64]*Cursor)

	return nil
}

func copyFile(src, dst string) error {
	srcFile, err := os.Open(src)
	if err != nil {
		return err
	}
	defer srcFile.Close()

	dstFile, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer dstFile.Close()

	_, err = io.Copy(dstFile, srcFile)
	return err
}

func (e *Engine) Close() error {
	if e.memTable.Len() > 0 {
		if err := e.flushMemTable(); err != nil {
			return err
		}
	}
	return e.wal.Close()
}
GOEOF

###############################################################################
# cmd/kvstore/main.go — CLI entry point with TTL support + VERIFY + BACKUP/RESTORE
###############################################################################
cat > cmd/kvstore/main.go << 'GOEOF'
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"kvstore/engine"
)

func main() {
	dataDir := flag.String("data-dir", "./data", "path to data directory")
	flag.Parse()

	eng, err := engine.OpenEngine(*dataDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "failed to open engine: %v\n", err)
		os.Exit(1)
	}
	defer eng.Close()

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)

	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}

		tokens := strings.Fields(line)
		if len(tokens) == 0 {
			continue
		}
		cmd := strings.ToUpper(tokens[0])

		switch cmd {
		case "PUT":
			// PUT key value [--ttl N]
			ttl, cleanTokens := extractTTLFromTokens(tokens)
			parts := strings.SplitN(rebuildLine(cleanTokens), " ", 3)
			if len(parts) < 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			key := parts[1]
			value := strings.TrimSpace(parts[2])
			var expireAt uint64
			if ttl > 0 {
				expireAt = uint64(time.Now().Unix()) + uint64(ttl)
			}
			seq, err := eng.Put(key, value, expireAt)
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "GET":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			val, found, err := eng.Get(tokens[1])
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else if found {
				fmt.Println(val)
			} else {
				fmt.Println("NOT_FOUND")
			}

		case "DELETE":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			seq, err := eng.Delete(tokens[1])
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "DELETE_RANGE":
			if len(tokens) != 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			seq, err := eng.DeleteRange(tokens[1], tokens[2])
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "MERGE":
			parts := strings.SplitN(line, " ", 3)
			if len(parts) < 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			key := parts[1]
			operand := strings.TrimSpace(parts[2])
			seq, err := eng.Merge(key, operand)
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "SCAN":
			if len(tokens) < 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			startKey := tokens[1]
			endKey := tokens[2]
			prefix, limit, reverse := parseScanFlags(tokens[3:])
			results := eng.Scan(startKey, endKey, prefix, limit, reverse)
			for _, r := range results {
				fmt.Printf("%s\t%s\n", r.Key, r.Value)
			}

		case "FLUSH":
			if err := eng.Flush(); err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Println("OK")
			}

		case "COMPACT":
			if err := eng.Compact(); err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Println("OK")
			}

		case "STATS":
			stats := eng.Stats()
			keys := []string{
				"memtable_size", "l0_sstable_count", "total_sstable_count",
				"total_keys", "expired_keys", "wal_size", "current_seqnum",
				"open_snapshots", "open_transactions", "merge_operations",
				"open_cursors",
			}
			for _, k := range keys {
				if v, ok := stats[k]; ok {
					fmt.Printf("%s=%s\n", k, v)
				}
			}

		case "TTL":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			remaining, err := eng.TTL(tokens[1])
			if err != nil {
				fmt.Println("NOT_FOUND")
			} else {
				fmt.Println(remaining)
			}

		case "SNAPSHOT":
			id := eng.CreateSnapshot()
			fmt.Printf("SNAP:%d\n", id)

		case "SNAP_GET":
			if len(tokens) != 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			snapID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid snapshot")
				continue
			}
			val, found, err := eng.SnapGet(snapID, tokens[2])
			if err != nil {
				fmt.Println("ERROR: invalid snapshot")
				continue
			}
			if found {
				fmt.Println(val)
			} else {
				fmt.Println("NOT_FOUND")
			}

		case "SNAP_SCAN":
			if len(tokens) < 4 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			snapID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid snapshot")
				continue
			}
			startKey := tokens[2]
			endKey := tokens[3]
			prefix, limit, reverse := parseScanFlags(tokens[4:])
			results, err := eng.SnapScan(snapID, startKey, endKey, prefix, limit, reverse)
			if err != nil {
				fmt.Println("ERROR: invalid snapshot")
				continue
			}
			for _, r := range results {
				fmt.Printf("%s\t%s\n", r.Key, r.Value)
			}

		case "SNAP_RELEASE":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			snapID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid snapshot")
				continue
			}
			if err := eng.SnapRelease(snapID); err != nil {
				fmt.Println("ERROR: invalid snapshot")
			} else {
				fmt.Println("OK")
			}

		case "BEGIN":
			id := eng.Begin()
			fmt.Printf("TX:%d\n", id)

		case "TX_PUT":
			// TX_PUT txid key value [--ttl N]
			ttl, cleanTokens := extractTTLFromTokens(tokens)
			parts := strings.SplitN(rebuildLine(cleanTokens), " ", 4)
			if len(parts) < 4 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			key := parts[2]
			value := strings.TrimSpace(parts[3])
			var expireAt uint64
			if ttl > 0 {
				expireAt = uint64(time.Now().Unix()) + uint64(ttl)
			}
			if err := eng.TxPut(txID, key, value, expireAt); err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else {
				fmt.Println("OK")
			}

		case "TX_DELETE":
			if len(tokens) != 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			if err := eng.TxDelete(txID, tokens[2]); err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else {
				fmt.Println("OK")
			}

		case "TX_DELETE_RANGE":
			if len(tokens) != 4 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			if err := eng.TxDeleteRange(txID, tokens[2], tokens[3]); err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else {
				fmt.Println("OK")
			}

		case "TX_MERGE":
			parts := strings.SplitN(line, " ", 4)
			if len(parts) < 4 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			key := parts[2]
			operand := strings.TrimSpace(parts[3])
			if err := eng.TxMerge(txID, key, operand); err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else {
				fmt.Println("OK")
			}

		case "TX_GET":
			if len(tokens) != 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			val, found, err := eng.TxGet(txID, tokens[2])
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			if found {
				fmt.Println(val)
			} else {
				fmt.Println("NOT_FOUND")
			}

		case "TX_SCAN":
			if len(tokens) < 4 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			startKey := tokens[2]
			endKey := tokens[3]
			prefix, limit, reverse := parseScanFlags(tokens[4:])
			results, err := eng.TxScan(txID, startKey, endKey, prefix, limit, reverse)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			for _, r := range results {
				fmt.Printf("%s\t%s\n", r.Key, r.Value)
			}

		case "COMMIT":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			seq, conflict, err := eng.Commit(txID)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else if conflict {
				fmt.Println("CONFLICT")
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "ROLLBACK":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			txID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid transaction")
				continue
			}
			if err := eng.Rollback(txID); err != nil {
				fmt.Println("ERROR: invalid transaction")
			} else {
				fmt.Println("OK")
			}

		case "BATCH":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			count, err := strconv.Atoi(tokens[1])
			if err != nil {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			var ops []engine.WALOp
			for i := 0; i < count; i++ {
				if !scanner.Scan() {
					break
				}
				batchLine := strings.TrimSpace(scanner.Text())
				batchTokens := strings.Fields(batchLine)
				if len(batchTokens) == 0 {
					i--
					continue
				}
				batchCmd := strings.ToUpper(batchTokens[0])
				switch batchCmd {
				case "PUT":
					ttl, cleanBatchTokens := extractTTLFromTokens(batchTokens)
					batchParts := strings.SplitN(rebuildLine(cleanBatchTokens), " ", 3)
					if len(batchParts) >= 3 {
						var expireAt uint64
						if ttl > 0 {
							expireAt = uint64(time.Now().Unix()) + uint64(ttl)
						}
						ops = append(ops, engine.WALOp{
							Op: engine.OpPut, Key: batchParts[1], Value: strings.TrimSpace(batchParts[2]), ExpireAt: expireAt,
						})
					}
				case "DELETE":
					if len(batchTokens) >= 2 {
						ops = append(ops, engine.WALOp{
							Op: engine.OpDelete, Key: batchTokens[1],
						})
					}
				case "DELETE_RANGE":
					if len(batchTokens) >= 3 {
						ops = append(ops, engine.WALOp{
							Op: engine.OpDeleteRange, Key: batchTokens[1], Value: batchTokens[2],
						})
					}
				case "MERGE":
					batchParts := strings.SplitN(rebuildLine(batchTokens), " ", 3)
					if len(batchParts) >= 3 {
						ops = append(ops, engine.WALOp{
							Op: engine.OpMerge, Key: batchParts[1], Value: strings.TrimSpace(batchParts[2]),
						})
					}
				}
			}
			seq, err := eng.WriteBatch(ops)
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
			}

		case "CURSOR_OPEN":
			prefix := ""
			reverse := false
			for i := 1; i < len(tokens); i++ {
				switch tokens[i] {
				case "--prefix":
					if i+1 < len(tokens) {
						prefix = tokens[i+1]
						i++
					}
				case "--reverse":
					reverse = true
				}
			}
			id := eng.CursorOpen(prefix, reverse)
			fmt.Printf("CURSOR:%d\n", id)

		case "CURSOR_NEXT":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			cursorID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
				continue
			}
			key, val, hasResult, err := eng.CursorNext(cursorID)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
			} else if hasResult {
				fmt.Printf("%s\t%s\n", key, val)
			} else {
				fmt.Println("END")
			}

		case "CURSOR_PREV":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			cursorID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
				continue
			}
			key, val, hasResult, err := eng.CursorPrev(cursorID)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
			} else if hasResult {
				fmt.Printf("%s\t%s\n", key, val)
			} else {
				fmt.Println("END")
			}

		case "CURSOR_SEEK":
			if len(tokens) != 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			cursorID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
				continue
			}
			key, val, hasResult, err := eng.CursorSeek(cursorID, tokens[2])
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
			} else if hasResult {
				fmt.Printf("%s\t%s\n", key, val)
			} else {
				fmt.Println("END")
			}

		case "CURSOR_CLOSE":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			cursorID, err := strconv.ParseUint(tokens[1], 10, 64)
			if err != nil {
				fmt.Println("ERROR: invalid cursor")
				continue
			}
			if err := eng.CursorClose(cursorID); err != nil {
				fmt.Println("ERROR: invalid cursor")
			} else {
				fmt.Println("OK")
			}

		case "VERIFY":
			ok, corrupted := eng.Verify()
			if ok {
				fmt.Println("OK")
			} else {
				for _, c := range corrupted {
					fmt.Println(c)
				}
				fmt.Printf("VERIFY_FAILED: %d file(s) corrupted\n", len(corrupted))
			}


		case "BACKUP":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			if err := eng.Backup(tokens[1]); err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Println("OK")
			}

		case "RESTORE":
			if len(tokens) != 2 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			if err := eng.Restore(tokens[1]); err != nil {
				fmt.Println("ERROR: backup not found")
			} else {
				fmt.Println("OK")
			}

		default:
			fmt.Println("ERROR: unknown command")
		}
	}
}

func parseScanFlags(args []string) (prefix string, limit int, reverse bool) {
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--prefix":
			if i+1 < len(args) {
				prefix = args[i+1]
				i++
			}
		case "--limit":
			if i+1 < len(args) {
				limit, _ = strconv.Atoi(args[i+1])
				i++
			}
		case "--reverse":
			reverse = true
		}
	}
	return
}

func extractTTLFromTokens(tokens []string) (int, []string) {
	var clean []string
	ttl := 0
	skip := false
	for i, t := range tokens {
		if skip {
			skip = false
			continue
		}
		if t == "--ttl" && i+1 < len(tokens) {
			ttl, _ = strconv.Atoi(tokens[i+1])
			skip = true
			continue
		}
		clean = append(clean, t)
	}
	return ttl, clean
}

func rebuildLine(tokens []string) string {
	return strings.Join(tokens, " ")
}
GOEOF

# Rebuild the binary
go build -o kvstore ./cmd/kvstore 2>&1

echo "Round 8 solution (backup/restore) applied successfully"
