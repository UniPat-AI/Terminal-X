package types

// TimelineEntry represents one log entry from a JSONL shard.
type TimelineEntry struct {
	Epoch    int      `json:"epoch"`
	Step     int      `json:"step"`
	Loss     *float64 `json:"loss,omitempty"`
	Lr       *float64 `json:"lr,omitempty"`
	GradNorm *float64 `json:"grad_norm,omitempty"`
	Acc      *float64 `json:"acc,omitempty"`
	Event    string   `json:"event,omitempty"`
	Ts       string   `json:"ts"`
	Sources  []string `json:"sources,omitempty"`
	Conflict bool     `json:"conflict,omitempty"`
}

// Anomaly represents one detected anomaly in the detect command.
type Anomaly struct {
	ID       string                 `json:"id"`
	Type     string                 `json:"type"`
	Severity string                 `json:"severity"`
	Epoch    *int                   `json:"epoch,omitempty"`
	Step     *int                   `json:"step,omitempty"`
	Details  map[string]interface{} `json:"details,omitempty"`
	Source   string                 `json:"source,omitempty"`
}

// TensorInfo holds metadata for one tensor in a checkpoint.
type TensorInfo struct {
	Name  string   `json:"name"`
	Dtype byte     `json:"dtype"`
	Shape []uint32 `json:"shape"`
	Data  []byte   `json:"-"`
	Hash  [32]byte `json:"-"`   // Stored SHA-256
	Valid bool     `json:"valid"`
}

// Provenance holds the provenance section data from an MLCK checkpoint.
type Provenance struct {
	GitCommit        string  `json:"git_commit"`
	DatasetHash      string  `json:"dataset_hash"`      // hex-encoded raw bytes
	ConfigHash       string  `json:"config_hash"`       // hex-encoded raw bytes
	TrainingTimestamp int64   `json:"training_timestamp"`
	TrainingDuration float64 `json:"training_duration"`
	Framework        string  `json:"framework"`
	FrameworkVersion string  `json:"framework_version"`
	Epoch            uint32  `json:"epoch"`
	GlobalStep       uint64  `json:"global_step"`
	LearningRate     float64 `json:"learning_rate"`
	ParentHash       string  `json:"parent_hash"` // hex SHA-256 of parent file, empty if root
}

// CheckpointFile represents a parsed .mlck checkpoint.
type CheckpointFile struct {
	Path              string            `json:"-"`
	Filename          string            `json:"-"`      // base filename
	Version           uint32            `json:"version"`
	Flags             uint16            `json:"-"`
	NumTensors        uint32            `json:"-"`
	NumMetadataKeys   uint32            `json:"-"`
	CreationTimestamp int64             `json:"-"`      // unix seconds
	HeaderValid       bool              `json:"-"`      // header checksum valid?
	FileHash          string            `json:"file_hash"` // SHA-256 hex of entire file
	Signed            bool              `json:"-"`
	Tensors           []TensorInfo      `json:"tensors"`
	MetadataMap       map[string]string `json:"-"` // key-value pairs from metadata section
	Provenance        *Provenance       `json:"-"`
	HasParent         bool              `json:"has_parent"`
	ParentHex         string            `json:"parent_hash"` // same as Provenance.ParentHash
}
