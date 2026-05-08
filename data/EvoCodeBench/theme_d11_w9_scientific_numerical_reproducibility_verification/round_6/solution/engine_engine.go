package engine

import (
	"fmt"
	"math/rand"
	"os"
	"runtime"
	"time"
)

// ExperimentType enumerates supported experiment categories.
type ExperimentType string

const (
	TypeMonteCarlo ExperimentType = "montecarlo"
	TypeMatrix     ExperimentType = "matrix"
	TypeODE        ExperimentType = "ode"
	TypeStats      ExperimentType = "stats"
)

// Parameter holds a single experiment parameter.
type Parameter struct {
	Name  string
	Value float64
}

// Result holds raw experiment output.
type Result struct {
	ExperimentName string
	Timestamp      time.Time
	Parameters     []Parameter
	Values         []float64
	Labels         []string
	Metadata       map[string]string
}

// ExperimentFunc is the signature for all experiment backends.
// It takes a name, parameters, and returns a Result or error.
type ExperimentFunc func(name string, params []Parameter) (*Result, error)

// Global registry of experiment backends.
var registry = map[string]ExperimentFunc{}

// GlobalRand is the legacy global random source (deprecated - use GetLocalRand instead).
var GlobalRand = rand.New(rand.NewSource(time.Now().UnixNano()))

// Register adds an experiment backend to the registry.
func Register(name string, fn ExperimentFunc) {
	registry[name] = fn
}

// Get retrieves an experiment backend by name.
func Get(name string) (ExperimentFunc, error) {
	fn, ok := registry[name]
	if !ok {
		return nil, fmt.Errorf("unknown experiment: %s", name)
	}
	return fn, nil
}

// List returns all registered experiment names.
func List() []string {
	names := make([]string, 0, len(registry))
	for k := range registry {
		names = append(names, k)
	}
	return names
}

// GetParam finds a parameter by name, returning its value and whether it was found.
func GetParam(params []Parameter, name string) (float64, bool) {
	for _, p := range params {
		if p.Name == name {
			return p.Value, true
		}
	}
	return 0, false
}

// RequireParam finds a parameter by name or returns an error.
func RequireParam(params []Parameter, name string) (float64, error) {
	v, ok := GetParam(params, name)
	if !ok {
		return 0, fmt.Errorf("missing required parameter: %s", name)
	}
	return v, nil
}

// GetLocalRand creates a local random source from the "seed" parameter.
// If no seed is provided, a random seed is generated.
// Returns the local Rand and the seed used.
func GetLocalRand(params []Parameter) (*rand.Rand, int64) {
	seedVal, hasSeed := GetParam(params, "seed")
	var seed int64
	if hasSeed {
		seed = int64(seedVal)
	} else {
		seed = time.Now().UnixNano()
	}
	return rand.New(rand.NewSource(seed)), seed
}

// EnvironmentInfo captures execution environment metadata.
type EnvironmentInfo struct {
	GoVersion string
	OS        string
	Arch      string
	Hostname  string
}

// CaptureEnvironment collects the current execution environment metadata.
func CaptureEnvironment() EnvironmentInfo {
	hostname, _ := os.Hostname()
	return EnvironmentInfo{
		GoVersion: runtime.Version(),
		OS:        runtime.GOOS,
		Arch:      runtime.GOARCH,
		Hostname:  hostname,
	}
}

// InjectEnvironmentMetadata adds environment info to a result's metadata.
func InjectEnvironmentMetadata(result *Result) {
	if result.Metadata == nil {
		result.Metadata = make(map[string]string)
	}
	env := CaptureEnvironment()
	result.Metadata["env_go_version"] = env.GoVersion
	result.Metadata["env_os"] = env.OS
	result.Metadata["env_arch"] = env.Arch
	result.Metadata["env_hostname"] = env.Hostname
}

func init() {
	registerMonteCarloExperiments()
	registerMatrixExperiments()
	registerODEExperiments()
	registerStatsExperiments()
}
