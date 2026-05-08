#!/bin/bash
set -e

cd /app

# Create go.mod
cat > go.mod << 'GOMOD'
module kvstore

go 1.22
GOMOD

# Create directory structure
mkdir -p cmd/kvstore
mkdir -p engine

###############################################################################
# engine/bloom.go — Bloom filter implementation
###############################################################################
cat > engine/bloom.go << 'GOEOF'
package engine

import (
	"encoding/binary"
	"hash/fnv"
)

type BloomFilter struct {
	Bits    []byte
	NumBits uint64
	K       int
}

func NewBloomFilter(numKeys int, bitsPerKey int) *BloomFilter {
	if numKeys < 1 {
		numKeys = 1
	}
	numBits := uint64(numKeys * bitsPerKey)
	if numBits < 64 {
		numBits = 64
	}
	return &BloomFilter{
		Bits:    make([]byte, (numBits+7)/8),
		NumBits: numBits,
		K:       7,
	}
}

func (bf *BloomFilter) hashValues(key []byte) []uint64 {
	h1 := fnv.New64a()
	h1.Write(key)
	hash1 := h1.Sum64()

	h2 := fnv.New64()
	h2.Write(key)
	hash2 := h2.Sum64()

	hashes := make([]uint64, bf.K)
	for i := 0; i < bf.K; i++ {
		hashes[i] = (hash1 + uint64(i)*hash2) % bf.NumBits
	}
	return hashes
}

func (bf *BloomFilter) Add(key []byte) {
	for _, pos := range bf.hashValues(key) {
		bf.Bits[pos/8] |= 1 << (pos % 8)
	}
}

func (bf *BloomFilter) MayContain(key []byte) bool {
	for _, pos := range bf.hashValues(key) {
		if bf.Bits[pos/8]&(1<<(pos%8)) == 0 {
			return false
		}
	}
	return true
}

func (bf *BloomFilter) Serialize() []byte {
	buf := make([]byte, 8+4+len(bf.Bits))
	binary.LittleEndian.PutUint64(buf[0:8], bf.NumBits)
	binary.LittleEndian.PutUint32(buf[8:12], uint32(bf.K))
	copy(buf[12:], bf.Bits)
	return buf
}

func DeserializeBloomFilter(data []byte) *BloomFilter {
	if len(data) < 12 {
		return NewBloomFilter(1, 10)
	}
	numBits := binary.LittleEndian.Uint64(data[0:8])
	k := int(binary.LittleEndian.Uint32(data[8:12]))
	bits := make([]byte, len(data)-12)
	copy(bits, data[12:])
	return &BloomFilter{Bits: bits, NumBits: numBits, K: k}
}
GOEOF

###############################################################################
# engine/memtable.go — In-memory sorted table with MVCC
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
)

type Entry struct {
	Key    string
	Value  string // For DELETE_RANGE: end_key
	OpType uint8
	SeqNum uint64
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
	// Find the entry with highest seqnum <= maxSeq for this key
	var bestEntry *Entry
	var bestSeq uint64

	// Also track range tombstones
	var bestRangeTombSeq uint64

	for _, e := range mt.entries {
		if e.SeqNum > maxSeq {
			continue
		}
		if e.OpType == OpDeleteRange {
			// Check if key is in range [e.Key, e.Value]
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
		// No point entry found, but maybe range tombstone applies
		// Either way, not found at this level
		if bestRangeTombSeq > 0 {
			return "", false // covered by range tombstone
		}
		return "", false
	}

	if bestEntry.OpType == OpDelete {
		return "", false
	}

	// Check if range tombstone shadows it
	if bestRangeTombSeq > bestSeq {
		return "", false
	}

	return bestEntry.Value, true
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
	// Collect best entry per key
	bestByKey := make(map[string]*Entry)

	// Collect range tombstones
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

	// Build result, filtering tombstones
	var result []*Entry
	for _, e := range bestByKey {
		if e.OpType == OpDelete {
			continue
		}
		// Check range tombstones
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
// Returns (isDeleted, found) where found means we found any entry for the key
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
# engine/wal.go — Write-Ahead Log with binary format
###############################################################################
cat > engine/wal.go << 'GOEOF'
package engine

import (
	"encoding/binary"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
)

const (
	WALSingle uint8 = 1
	WALBatch  uint8 = 2
)

type WALOp struct {
	Op    uint8
	Key   string
	Value string
}

type WALRecord struct {
	Type   uint8
	SeqNum uint64
	Ops    []WALOp
}

type WAL struct {
	file *os.File
	path string
}

func OpenWAL(dir string) (*WAL, error) {
	path := filepath.Join(dir, "wal.log")
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0644)
	if err != nil {
		return nil, err
	}
	if _, err := f.Seek(0, io.SeekEnd); err != nil {
		f.Close()
		return nil, err
	}
	return &WAL{file: f, path: path}, nil
}

func (w *WAL) AppendSingle(op uint8, seqnum uint64, key, value string) error {
	var buf []byte
	buf = append(buf, WALSingle)
	buf = append(buf, op)

	seq := make([]byte, 8)
	binary.LittleEndian.PutUint64(seq, seqnum)
	buf = append(buf, seq...)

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

	if _, err := w.file.Write(buf); err != nil {
		return err
	}
	return w.file.Sync()
}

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

	if _, err := w.file.Write(buf); err != nil {
		return err
	}
	return w.file.Sync()
}

func (w *WAL) Replay() ([]WALRecord, error) {
	if _, err := w.file.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}

	var records []WALRecord
	for {
		rec, err := w.readRecord()
		if err != nil {
			break
		}
		records = append(records, rec)
	}

	if _, err := w.file.Seek(0, io.SeekEnd); err != nil {
		return records, err
	}
	return records, nil
}

func (w *WAL) readRecord() (WALRecord, error) {
	var rec WALRecord
	var allBytes []byte

	// Read entry_type
	typeBuf := make([]byte, 1)
	if _, err := io.ReadFull(w.file, typeBuf); err != nil {
		return rec, err
	}
	allBytes = append(allBytes, typeBuf...)
	rec.Type = typeBuf[0]

	switch rec.Type {
	case WALSingle:
		// op
		opBuf := make([]byte, 1)
		if _, err := io.ReadFull(w.file, opBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, opBuf...)

		// seqnum
		seqBuf := make([]byte, 8)
		if _, err := io.ReadFull(w.file, seqBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, seqBuf...)
		rec.SeqNum = binary.LittleEndian.Uint64(seqBuf)

		// key_len + key
		klBuf := make([]byte, 4)
		if _, err := io.ReadFull(w.file, klBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, klBuf...)
		keyLen := binary.LittleEndian.Uint32(klBuf)
		keyBuf := make([]byte, keyLen)
		if _, err := io.ReadFull(w.file, keyBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, keyBuf...)

		// val_len + value
		vlBuf := make([]byte, 4)
		if _, err := io.ReadFull(w.file, vlBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, vlBuf...)
		valLen := binary.LittleEndian.Uint32(vlBuf)
		valBuf := make([]byte, valLen)
		if _, err := io.ReadFull(w.file, valBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, valBuf...)

		rec.Ops = []WALOp{{Op: opBuf[0], Key: string(keyBuf), Value: string(valBuf)}}

	case WALBatch:
		// seqnum
		seqBuf := make([]byte, 8)
		if _, err := io.ReadFull(w.file, seqBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, seqBuf...)
		rec.SeqNum = binary.LittleEndian.Uint64(seqBuf)

		// op_count
		countBuf := make([]byte, 4)
		if _, err := io.ReadFull(w.file, countBuf); err != nil {
			return rec, err
		}
		allBytes = append(allBytes, countBuf...)
		count := binary.LittleEndian.Uint32(countBuf)

		for i := uint32(0); i < count; i++ {
			opBuf := make([]byte, 1)
			if _, err := io.ReadFull(w.file, opBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, opBuf...)

			klBuf := make([]byte, 4)
			if _, err := io.ReadFull(w.file, klBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, klBuf...)
			keyLen := binary.LittleEndian.Uint32(klBuf)
			keyBuf := make([]byte, keyLen)
			if _, err := io.ReadFull(w.file, keyBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, keyBuf...)

			vlBuf := make([]byte, 4)
			if _, err := io.ReadFull(w.file, vlBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, vlBuf...)
			valLen := binary.LittleEndian.Uint32(vlBuf)
			valBuf := make([]byte, valLen)
			if _, err := io.ReadFull(w.file, valBuf); err != nil {
				return rec, err
			}
			allBytes = append(allBytes, valBuf...)

			rec.Ops = append(rec.Ops, WALOp{Op: opBuf[0], Key: string(keyBuf), Value: string(valBuf)})
		}

	default:
		return rec, io.ErrUnexpectedEOF
	}

	// Read and verify CRC
	crcBuf := make([]byte, 4)
	if _, err := io.ReadFull(w.file, crcBuf); err != nil {
		return rec, err
	}
	storedCRC := binary.LittleEndian.Uint32(crcBuf)
	computedCRC := crc32.ChecksumIEEE(allBytes)
	if storedCRC != computedCRC {
		return rec, io.ErrUnexpectedEOF
	}

	return rec, nil
}

func (w *WAL) Truncate() error {
	if err := w.file.Truncate(0); err != nil {
		return err
	}
	_, err := w.file.Seek(0, io.SeekStart)
	return err
}

func (w *WAL) Size() (int64, error) {
	info, err := w.file.Stat()
	if err != nil {
		return 0, err
	}
	return info.Size(), nil
}

func (w *WAL) Close() error {
	return w.file.Close()
}
GOEOF

###############################################################################
# engine/sstable.go — SSTable read/write
###############################################################################
cat > engine/sstable.go << 'GOEOF'
package engine

import (
	"encoding/binary"
	"io"
	"os"
	"sort"
)

const (
	FooterSize      = 76
	MagicNumber     = uint64(0x4C534D5453535400)
	TargetBlockSize = 4096
)

type SSTableEntry struct {
	Key    string
	Value  string
	OpType uint8
	SeqNum uint64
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
	// Sort by key asc, seqnum asc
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

	// Separate range tombstones from point entries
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

	// Build bloom filter for point keys only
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
		n, err := f.Write(blockBuf)
		if err != nil {
			return err
		}
		indexEntries = append(indexEntries, IndexEntry{
			FirstKey:    blockFirstKey,
			BlockOffset: blockStartOffset,
			BlockSize:   uint32(n),
		})
		offset += uint64(n)
		totalDataSize += uint64(n)
		blockBuf = nil
		return nil
	}

	if len(pointEntries) > 0 {
		meta.FirstKey = pointEntries[0].Key
		meta.LastKey = pointEntries[len(pointEntries)-1].Key
	}

	for _, e := range pointEntries {
		// Encode entry: key_len(4) + key + val_len(4) + value + op_type(1) + seqnum(8)
		keyBytes := []byte(e.Key)
		valBytes := []byte(e.Value)

		entrySize := 4 + len(keyBytes) + 4 + len(valBytes) + 1 + 8
		entryBuf := make([]byte, 0, entrySize)

		kl := make([]byte, 4)
		binary.LittleEndian.PutUint32(kl, uint32(len(keyBytes)))
		entryBuf = append(entryBuf, kl...)
		entryBuf = append(entryBuf, keyBytes...)

		vl := make([]byte, 4)
		binary.LittleEndian.PutUint32(vl, uint32(len(valBytes)))
		entryBuf = append(entryBuf, vl...)
		entryBuf = append(entryBuf, valBytes...)

		entryBuf = append(entryBuf, e.OpType)

		seqBuf := make([]byte, 8)
		binary.LittleEndian.PutUint64(seqBuf, e.SeqNum)
		entryBuf = append(entryBuf, seqBuf...)

		if len(blockBuf) == 0 {
			blockFirstKey = e.Key
			blockStartOffset = offset
		}

		blockBuf = append(blockBuf, entryBuf...)

		if len(blockBuf) >= TargetBlockSize {
			if err := flushBlock(); err != nil {
				f.Close()
				os.Remove(path + ".tmp")
				return nil, err
			}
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

	// Atomic rename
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

	// Read index
	if meta.IndexSize > 0 {
		indexBuf := make([]byte, meta.IndexSize)
		if _, err := f.ReadAt(indexBuf, int64(meta.IndexOffset)); err != nil {
			return nil, err
		}
		meta.Index = parseIndex(indexBuf)
	}

	if len(meta.Index) > 0 {
		meta.FirstKey = meta.Index[0].FirstKey
		// Get last key by reading last block
		lastIdx := meta.Index[len(meta.Index)-1]
		blockData := make([]byte, lastIdx.BlockSize)
		if _, err := f.ReadAt(blockData, int64(lastIdx.BlockOffset)); err == nil {
			entries := parseDataBlock(blockData)
			if len(entries) > 0 {
				meta.LastKey = entries[len(entries)-1].Key
			}
		}
	}

	// Read bloom filter
	if meta.BloomSize > 0 {
		bloomBuf := make([]byte, meta.BloomSize)
		if _, err := f.ReadAt(bloomBuf, int64(meta.BloomOffset)); err != nil {
			return nil, err
		}
		meta.Bloom = DeserializeBloomFilter(bloomBuf)
	}

	// Read range tombstones
	if meta.RangeTombSize > 0 {
		rtBuf := make([]byte, meta.RangeTombSize)
		if _, err := f.ReadAt(rtBuf, int64(meta.RangeTombOffset)); err != nil {
			return nil, err
		}
		meta.RangeTombs = parseRangeTombstones(rtBuf)
	}

	return meta, nil
}

func ReadSSTableEntries(path string, meta *SSTableMeta) ([]*SSTableEntry, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	var result []*SSTableEntry
	for _, idx := range meta.Index {
		blockData := make([]byte, idx.BlockSize)
		if _, err := f.ReadAt(blockData, int64(idx.BlockOffset)); err != nil {
			return nil, err
		}
		entries := parseDataBlock(blockData)
		result = append(result, entries...)
	}
	return result, nil
}

func SSTableGet(path string, meta *SSTableMeta, key string, maxSeq uint64) (string, bool, error) {
	if meta.Bloom != nil && !meta.Bloom.MayContain([]byte(key)) {
		// Check range tombstones even if bloom says no point key
		for _, rt := range meta.RangeTombs {
			if key >= rt.StartKey && key <= rt.EndKey && rt.SeqNum <= maxSeq {
				// Range tombstone found, but we need to check if there's a point entry elsewhere
				// We return not-found here; the engine handles tombstone tracking
			}
		}
		return "", false, nil
	}

	f, err := os.Open(path)
	if err != nil {
		return "", false, err
	}
	defer f.Close()

	// Find the right block using index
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
	blockData := make([]byte, idx.BlockSize)
	if _, err := f.ReadAt(blockData, int64(idx.BlockOffset)); err != nil {
		return "", false, err
	}

	entries := parseDataBlock(blockData)
	// Find best entry for key with seqnum <= maxSeq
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

	// Check range tombstones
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
	for pos < len(data) {
		if pos+4 > len(data) {
			break
		}
		kl := binary.LittleEndian.Uint32(data[pos : pos+4])
		pos += 4
		if pos+int(kl) > len(data) {
			break
		}
		key := string(data[pos : pos+int(kl)])
		pos += int(kl)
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
		entries = append(entries, &SSTableEntry{
			Key:    key,
			Value:  value,
			OpType: opType,
			SeqNum: seqNum,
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
GOEOF

###############################################################################
# engine/engine.go — Core engine
###############################################################################
cat > engine/engine.go << 'GOEOF'
package engine

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

const (
	MemTableFlushThreshold = 4096
	L0CompactionThreshold  = 4
	L1TargetSSTableSize    = 65536 // 64KB
)

type Transaction struct {
	ID          uint64
	SnapshotSeq uint64
	WriteBuffer []*Entry
	Active      bool
}

type Engine struct {
	dataDir     string
	memTable    *MemTable
	wal         *WAL
	sstables    []*SSTableMeta // sorted by MaxSeqNum descending (newest first)
	nextSeqNum  uint64
	snapshots   map[uint64]uint64 // snap_id -> seqnum
	nextSnapID  uint64
	transactions map[uint64]*Transaction
	nextTxID    uint64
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
	}

	// Cleanup temp files
	tmpFiles, _ := filepath.Glob(filepath.Join(dataDir, "*.tmp"))
	for _, f := range tmpFiles {
		os.Remove(f)
	}

	// Load existing SSTables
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

	// Open WAL and replay
	wal, err := OpenWAL(dataDir)
	if err != nil {
		return nil, err
	}
	e.wal = wal

	records, _ := wal.Replay()
	for _, rec := range records {
		if rec.SeqNum >= e.nextSeqNum {
			e.nextSeqNum = rec.SeqNum + 1
		}
		for _, op := range rec.Ops {
			e.memTable.Add(&Entry{
				Key:    op.Key,
				Value:  op.Value,
				OpType: op.Op,
				SeqNum: rec.SeqNum,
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

func (e *Engine) Put(key, value string) (uint64, error) {
	seq := e.nextSeqNum
	e.nextSeqNum++

	if err := e.wal.AppendSingle(OpPut, seq, key, value); err != nil {
		return 0, err
	}
	e.memTable.Add(&Entry{Key: key, Value: value, OpType: OpPut, SeqNum: seq})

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

	if err := e.wal.AppendSingle(OpDelete, seq, key, ""); err != nil {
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

	if err := e.wal.AppendSingle(OpDeleteRange, seq, startKey, endKey); err != nil {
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

func (e *Engine) Get(key string) (string, bool) {
	return e.getAt(key, math.MaxUint64)
}

func (e *Engine) getAt(key string, maxSeq uint64) (string, bool) {
	// Check memtable first
	val, found := e.memTable.Get(key, maxSeq)
	if found {
		return val, true
	}

	// Check if memtable has a definitive answer (deleted)
	deleted, rtSeq, entryFound := e.memTable.IsDeletedAt(key, maxSeq)
	if deleted && entryFound {
		return "", false
	}

	// Track the highest range tombstone seqnum that covers this key
	highestRTSeq := rtSeq
	if deleted && !entryFound {
		// Range tombstone with no point entry in memtable
		highestRTSeq = rtSeq
	}

	// Check SSTables from newest to oldest
	for _, meta := range e.sstables {
		// Check range tombstones in this SSTable
		for _, rt := range meta.RangeTombs {
			if key >= rt.StartKey && key <= rt.EndKey && rt.SeqNum <= maxSeq {
				if rt.SeqNum > highestRTSeq {
					highestRTSeq = rt.SeqNum
				}
			}
		}

		// Check bloom filter
		if meta.Bloom != nil && !meta.Bloom.MayContain([]byte(key)) {
			continue
		}

		// Search in data blocks
		entries, err := e.searchSSTableForKey(meta, key, maxSeq)
		if err != nil || entries == nil {
			continue
		}

		// Find best entry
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
				return "", false
			}
			if highestRTSeq > best.SeqNum {
				return "", false
			}
			return best.Value, true
		}
	}
	return "", false
}

func (e *Engine) searchSSTableForKey(meta *SSTableMeta, key string, maxSeq uint64) ([]*SSTableEntry, error) {
	f, err := os.Open(meta.Path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	// Find block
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
	blockData := make([]byte, idx.BlockSize)
	if _, err := f.ReadAt(blockData, int64(idx.BlockOffset)); err != nil {
		return nil, err
	}

	return parseDataBlock(blockData), nil
}

type scanResult struct {
	Key   string
	Value string
}

func (e *Engine) Scan(startKey, endKey string, prefix string, limit int, reverse bool) []scanResult {
	return e.scanAt(startKey, endKey, prefix, limit, reverse, math.MaxUint64)
}

func (e *Engine) scanAt(startKey, endKey string, prefix string, limit int, reverse bool, maxSeq uint64) []scanResult {
	// Collect all entries from memtable and SSTables
	type versioned struct {
		Key    string
		Value  string
		OpType uint8
		SeqNum uint64
	}

	var all []versioned

	// Collect from memtable
	for _, e := range e.memTable.Entries() {
		if e.SeqNum > maxSeq {
			continue
		}
		all = append(all, versioned{
			Key:    e.Key,
			Value:  e.Value,
			OpType: e.OpType,
			SeqNum: e.SeqNum,
		})
	}

	// Collect from SSTables
	for _, meta := range e.sstables {
		// Quick range check for non-range-tombstone entries
		if meta.FirstKey > endKey || meta.LastKey < startKey {
			// Still need range tombstones though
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
					Key:    ent.Key,
					Value:  ent.Value,
					OpType: ent.OpType,
					SeqNum: ent.SeqNum,
				})
			}
		}

		// Add range tombstones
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

	// Separate range tombstones from point entries
	var rangeTombs []versioned
	var pointEntries []versioned
	for _, v := range all {
		if v.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, v)
		} else {
			pointEntries = append(pointEntries, v)
		}
	}

	// Sort by key asc, seqnum desc
	sort.Slice(pointEntries, func(i, j int) bool {
		if pointEntries[i].Key != pointEntries[j].Key {
			return pointEntries[i].Key < pointEntries[j].Key
		}
		return pointEntries[i].SeqNum > pointEntries[j].SeqNum
	})

	// Deduplicate: keep highest seqnum per key
	var deduped []versioned
	for i, v := range pointEntries {
		if i == 0 || v.Key != pointEntries[i-1].Key {
			deduped = append(deduped, v)
		}
	}

	// Filter: range, deletes, range tombstones, prefix
	var results []scanResult
	for _, v := range deduped {
		if v.Key < startKey || v.Key > endKey {
			continue
		}
		if v.OpType == OpDelete {
			continue
		}
		// Check range tombstones
		covered := false
		for _, rt := range rangeTombs {
			if v.Key >= rt.Key && v.Key <= rt.Value && rt.SeqNum > v.SeqNum {
				covered = true
				break
			}
		}
		if covered {
			continue
		}
		if prefix != "" && !strings.HasPrefix(v.Key, prefix) {
			continue
		}
		results = append(results, scanResult{Key: v.Key, Value: v.Value})
	}

	// Sort by key
	sort.Slice(results, func(i, j int) bool {
		return results[i].Key < results[j].Key
	})

	if reverse {
		// Reverse the results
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

	// Use max seqnum from entries for filename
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
	if err := e.wal.Truncate(); err != nil {
		return err
	}
	return nil
}

func (e *Engine) Compact() error {
	return e.fullCompact()
}

func (e *Engine) fullCompact() error {
	// Collect all entries from all SSTables and merge
	var allEntries []*Entry

	// Process oldest to newest
	for i := len(e.sstables) - 1; i >= 0; i-- {
		meta := e.sstables[i]
		entries, err := ReadSSTableEntries(meta.Path, meta)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			allEntries = append(allEntries, &Entry{
				Key:    ent.Key,
				Value:  ent.Value,
				OpType: ent.OpType,
				SeqNum: ent.SeqNum,
			})
		}
		// Include range tombstones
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

	// Find min snapshot seq for GC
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

	// Sort by key asc, seqnum desc
	sort.Slice(allEntries, func(i, j int) bool {
		if allEntries[i].Key != allEntries[j].Key {
			return allEntries[i].Key < allEntries[j].Key
		}
		return allEntries[i].SeqNum > allEntries[j].SeqNum
	})

	// Separate range tombstones
	var rangeTombs []*Entry
	var pointEntries []*Entry
	for _, e := range allEntries {
		if e.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, e)
		} else {
			pointEntries = append(pointEntries, e)
		}
	}

	// Deduplicate point entries with MVCC GC
	// Per spec: An entry with seq S can only be GC'd if:
	// (a) there is a newer entry for the same key, AND
	// (b) S < minSnapSeq, AND
	// (c) there exists a newer entry with seq <= minSnapSeq
	var merged []*Entry
	i := 0
	for i < len(pointEntries) {
		// Collect all entries for this key
		j := i
		for j < len(pointEntries) && pointEntries[j].Key == pointEntries[i].Key {
			j++
		}
		keyEntries := pointEntries[i:j] // sorted by seqnum desc

		// Always keep the newest
		merged = append(merged, keyEntries[0])

		if len(keyEntries) > 1 {
			if !hasSnaps {
				// No snapshots: keep only newest
			} else {
				// Track if we've already kept an entry with seq <= minSnapSeq
				keptBelowSnap := keyEntries[0].SeqNum <= minSnapSeq
				for k := 1; k < len(keyEntries); k++ {
					ent := keyEntries[k]
					if ent.SeqNum >= minSnapSeq {
						// Visible to some snapshot writes, keep
						merged = append(merged, ent)
					} else if !keptBelowSnap {
						// This is what the oldest snapshot sees, keep it
						merged = append(merged, ent)
						keptBelowSnap = true
					}
					// else: GC - a newer version with seq <= minSnapSeq already kept
				}
			}
		}

		i = j
	}

	// Apply range tombstones and remove point tombstones for deepest level compaction
	var final []*Entry
	for _, e := range merged {
		if e.OpType == OpDelete {
			if hasSnaps && e.SeqNum >= minSnapSeq {
				final = append(final, e)
				continue
			}
			// Drop the tombstone in full compaction (no snapshot needs it)
			continue
		}
		// Check range tombstones
		covered := false
		for _, rt := range rangeTombs {
			if e.Key >= rt.Key && e.Key <= rt.Value && rt.SeqNum > e.SeqNum {
				covered = true
				break
			}
		}
		if covered {
			if hasSnaps && e.SeqNum >= minSnapSeq {
				// Snapshot might need to see this entry even though it's covered by a range tombstone
				final = append(final, e)
			} else if hasSnaps {
				// Check if the covering range tombstone is above minSnapSeq
				// If so, snapshots below it need to see this entry
				for _, rt := range rangeTombs {
					if e.Key >= rt.Key && e.Key <= rt.Value && rt.SeqNum > e.SeqNum && rt.SeqNum > minSnapSeq {
						final = append(final, e)
						covered = false
						break
					}
				}
			}
			continue
		}
		final = append(final, e)
	}

	// Keep range tombstones that may still be needed (if snapshots reference them)
	if hasSnaps {
		for _, rt := range rangeTombs {
			if rt.SeqNum >= minSnapSeq {
				final = append(final, rt)
			}
		}
	}

	// Sort final entries
	sort.Slice(final, func(i, j int) bool {
		if final[i].Key != final[j].Key {
			return final[i].Key < final[j].Key
		}
		return final[i].SeqNum < final[j].SeqNum
	})

	// Remove old SSTable files
	for _, meta := range e.sstables {
		os.Remove(meta.Path)
	}
	e.sstables = nil

	if len(final) == 0 {
		return nil
	}

	// Write new L1 SSTables
	fileCounter := e.nextSeqNum
	for len(final) > 0 {
		chunkSize := 0
		chunkEnd := 0
		for i, ent := range final {
			s := len(ent.Key) + len(ent.Value) + 13 // 4+key+4+val+1+8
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

	// Find key range of all L0 tables
	minKey, maxKey := l0Tables[0].FirstKey, l0Tables[0].LastKey
	for _, m := range l0Tables[1:] {
		if m.FirstKey < minKey {
			minKey = m.FirstKey
		}
		if m.LastKey > maxKey {
			maxKey = m.LastKey
		}
	}

	// Find overlapping L1 tables
	var overlapping []*SSTableMeta
	var nonOverlapping []*SSTableMeta
	for _, m := range l1Tables {
		if m.LastKey >= minKey && m.FirstKey <= maxKey {
			overlapping = append(overlapping, m)
		} else {
			nonOverlapping = append(nonOverlapping, m)
		}
	}

	// Collect all entries
	var allEntries []*Entry

	for _, m := range overlapping {
		entries, err := ReadSSTableEntries(m.Path, m)
		if err != nil {
			return err
		}
		for _, ent := range entries {
			allEntries = append(allEntries, &Entry{
				Key: ent.Key, Value: ent.Value, OpType: ent.OpType, SeqNum: ent.SeqNum,
			})
		}
		for _, rt := range m.RangeTombs {
			allEntries = append(allEntries, &Entry{
				Key: rt.StartKey, Value: rt.EndKey, OpType: OpDeleteRange, SeqNum: rt.SeqNum,
			})
		}
	}

	// Sort L0 by MaxSeqNum ascending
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
				Key: ent.Key, Value: ent.Value, OpType: ent.OpType, SeqNum: ent.SeqNum,
			})
		}
		for _, rt := range m.RangeTombs {
			allEntries = append(allEntries, &Entry{
				Key: rt.StartKey, Value: rt.EndKey, OpType: OpDeleteRange, SeqNum: rt.SeqNum,
			})
		}
	}

	// Sort by key, then seqnum desc
	sort.Slice(allEntries, func(i, j int) bool {
		if allEntries[i].Key != allEntries[j].Key {
			return allEntries[i].Key < allEntries[j].Key
		}
		return allEntries[i].SeqNum > allEntries[j].SeqNum
	})

	// Separate range tombstones
	var rangeTombs []*Entry
	var pointEntries []*Entry
	for _, e := range allEntries {
		if e.OpType == OpDeleteRange {
			rangeTombs = append(rangeTombs, e)
		} else {
			pointEntries = append(pointEntries, e)
		}
	}

	// Deduplicate: keep highest seqnum per key
	var deduped []*Entry
	for i, v := range pointEntries {
		if i == 0 || v.Key != pointEntries[i-1].Key {
			deduped = append(deduped, v)
		}
	}

	// Remove tombstones if no deeper levels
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
				// Check range tombstones
				covered := false
				for _, rt := range rangeTombs {
					if ent.Key >= rt.Key && ent.Key <= rt.Value && rt.SeqNum > ent.SeqNum {
						covered = true
						break
					}
				}
				if !covered {
					live = append(live, ent)
				}
			}
		}
		deduped = live
		rangeTombs = nil
	}

	// Add back range tombstones
	deduped = append(deduped, rangeTombs...)

	// Sort for writing
	sort.Slice(deduped, func(i, j int) bool {
		if deduped[i].Key != deduped[j].Key {
			return deduped[i].Key < deduped[j].Key
		}
		return deduped[i].SeqNum < deduped[j].SeqNum
	})

	// Write new L1 SSTables
	var newTables []*SSTableMeta
	remaining := deduped
	fileCounter := e.nextSeqNum
	for len(remaining) > 0 {
		chunkSize := 0
		chunkEnd := 0
		for i, ent := range remaining {
			s := len(ent.Key) + len(ent.Value) + 13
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

	// Remove old files
	for _, m := range l0Tables {
		os.Remove(m.Path)
	}
	for _, m := range overlapping {
		os.Remove(m.Path)
	}

	// Rebuild sstables list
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
	val, found := e.getAt(key, seq)
	return val, found, nil
}

func (e *Engine) SnapScan(snapID uint64, startKey, endKey, prefix string, limit int, reverse bool) ([]scanResult, error) {
	seq, ok := e.snapshots[snapID]
	if !ok {
		return nil, fmt.Errorf("invalid snapshot")
	}
	return e.scanAt(startKey, endKey, prefix, limit, reverse, seq), nil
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

func (e *Engine) TxPut(txID uint64, key, value string) error {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return fmt.Errorf("invalid transaction")
	}
	tx.WriteBuffer = append(tx.WriteBuffer, &Entry{
		Key: key, Value: value, OpType: OpPut, SeqNum: math.MaxUint64,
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

func (e *Engine) TxGet(txID uint64, key string) (string, bool, error) {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return "", false, fmt.Errorf("invalid transaction")
	}

	// Check write buffer (latest first)
	var bestRTSeq uint64
	for i := len(tx.WriteBuffer) - 1; i >= 0; i-- {
		wb := tx.WriteBuffer[i]
		if wb.OpType == OpDeleteRange {
			if key >= wb.Key && key <= wb.Value {
				if wb.SeqNum > bestRTSeq {
					bestRTSeq = wb.SeqNum
				}
			}
			continue
		}
		if wb.Key == key {
			if wb.OpType == OpDelete {
				return "", false, nil
			}
			return wb.Value, true, nil
		}
	}

	if bestRTSeq > 0 {
		// Range tombstone in write buffer covers this key
		return "", false, nil
	}

	// Fall back to snapshot read
	val, found := e.getAt(key, tx.SnapshotSeq)
	return val, found, nil
}

func (e *Engine) TxScan(txID uint64, startKey, endKey, prefix string, limit int, reverse bool) ([]scanResult, error) {
	tx, ok := e.transactions[txID]
	if !ok || !tx.Active {
		return nil, fmt.Errorf("invalid transaction")
	}

	// Get snapshot results
	snapResults := e.scanAt(startKey, endKey, prefix, limit*0+0, false, tx.SnapshotSeq) // get all, no limit yet

	// Build a map from snapshot results
	resultMap := make(map[string]string)
	for _, r := range snapResults {
		resultMap[r.Key] = r.Value
	}

	// Apply write buffer
	var wbRangeTombs []*Entry
	wbOverrides := make(map[string]*Entry)
	for _, wb := range tx.WriteBuffer {
		if wb.OpType == OpDeleteRange {
			wbRangeTombs = append(wbRangeTombs, wb)
			continue
		}
		wbOverrides[wb.Key] = wb
	}

	// Apply range tombstones from write buffer to snapshot results
	for key := range resultMap {
		for _, rt := range wbRangeTombs {
			if key >= rt.Key && key <= rt.Value {
				delete(resultMap, key)
				break
			}
		}
	}

	// Apply point overrides
	for key, wb := range wbOverrides {
		if key >= startKey && key <= endKey {
			if prefix != "" && !strings.HasPrefix(key, prefix) {
				continue
			}
			if wb.OpType == OpDelete {
				delete(resultMap, key)
			} else {
				// Check if covered by wb range tombstone
				covered := false
				for _, rt := range wbRangeTombs {
					if key >= rt.Key && key <= rt.Value {
						covered = true
						break
					}
				}
				if !covered {
					resultMap[key] = wb.Value
				}
			}
		}
	}

	// Build result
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

	// Conflict detection: check if any key in write buffer was written after snapshot
	for _, wb := range tx.WriteBuffer {
		if wb.OpType == OpDeleteRange {
			// Check if any key in range has been modified after snapshot
			if e.hasKeyInRangeAfter(wb.Key, wb.Value, tx.SnapshotSeq) {
				tx.Active = false
				delete(e.transactions, txID)
				return 0, true, nil // CONFLICT
			}
			continue
		}
		if e.hasKeyModifiedAfter(wb.Key, tx.SnapshotSeq) {
			tx.Active = false
			delete(e.transactions, txID)
			return 0, true, nil // CONFLICT
		}
	}

	// No conflict: commit
	seq := e.nextSeqNum
	e.nextSeqNum++

	// Write batch to WAL
	var ops []WALOp
	for _, wb := range tx.WriteBuffer {
		ops = append(ops, WALOp{Op: wb.OpType, Key: wb.Key, Value: wb.Value})
	}
	if len(ops) > 0 {
		if err := e.wal.AppendBatch(seq, ops); err != nil {
			return 0, false, err
		}
	}

	// Add to memtable
	for _, wb := range tx.WriteBuffer {
		e.memTable.Add(&Entry{Key: wb.Key, Value: wb.Value, OpType: wb.OpType, SeqNum: seq})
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
	// Check memtable point entries
	if e.memTable.HasKeyWithSeqGreaterThan(key, afterSeq) {
		return true
	}
	// Check memtable range tombstones
	for _, ent := range e.memTable.Entries() {
		if ent.OpType == OpDeleteRange && ent.SeqNum > afterSeq {
			if key >= ent.Key && key <= ent.Value {
				return true
			}
		}
	}
	// Check SSTables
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
			// Check range tombstones in SSTable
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
		e.memTable.Add(&Entry{Key: op.Key, Value: op.Value, OpType: op.Op, SeqNum: seq})
	}

	if e.memTable.DataSize() >= MemTableFlushThreshold {
		e.flushMemTable()
		e.maybeCompact()
	}

	return seq, nil
}

func (e *Engine) Stats() map[string]string {
	l0Count := 0
	totalSSTCount := len(e.sstables)
	for _, m := range e.sstables {
		if m.Level == 0 {
			l0Count++
		}
	}

	// Count total live keys
	totalKeys := e.countLiveKeys()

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
		"wal_size":            fmt.Sprintf("%d", walSize),
		"current_seqnum":      fmt.Sprintf("%d", currentSeq),
		"open_snapshots":      fmt.Sprintf("%d", len(e.snapshots)),
		"open_transactions":   fmt.Sprintf("%d", len(e.transactions)),
	}
	return stats
}

func (e *Engine) countLiveKeys() int {
	// Use scan with full range to count
	results := e.Scan("", "\xff\xff\xff\xff", "", 0, false)
	return len(results)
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
# cmd/kvstore/main.go — CLI entry point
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

		// Split into tokens
		tokens := strings.Fields(line)
		if len(tokens) == 0 {
			continue
		}
		cmd := strings.ToUpper(tokens[0])

		switch cmd {
		case "PUT":
			// PUT key value (value is everything after the key)
			parts := strings.SplitN(line, " ", 3)
			if len(parts) < 3 {
				fmt.Println("ERROR: wrong number of arguments")
				continue
			}
			key := parts[1]
			value := strings.TrimSpace(parts[2])
			seq, err := eng.Put(key, value)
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
			val, found := eng.Get(tokens[1])
			if found {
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
				"total_keys", "wal_size", "current_seqnum",
				"open_snapshots", "open_transactions",
			}
			for _, k := range keys {
				if v, ok := stats[k]; ok {
					fmt.Printf("%s=%s\n", k, v)
				}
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
			value := strings.TrimSpace(parts[3])
			if err := eng.TxPut(txID, key, value); err != nil {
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
					batchParts := strings.SplitN(batchLine, " ", 3)
					if len(batchParts) >= 3 {
						ops = append(ops, engine.WALOp{
							Op: engine.OpPut, Key: batchParts[1], Value: strings.TrimSpace(batchParts[2]),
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
				}
			}
			seq, err := eng.WriteBatch(ops)
			if err != nil {
				fmt.Printf("ERROR: %v\n", err)
			} else {
				fmt.Printf("OK %d\n", seq)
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
GOEOF

echo "Solution applied successfully"
