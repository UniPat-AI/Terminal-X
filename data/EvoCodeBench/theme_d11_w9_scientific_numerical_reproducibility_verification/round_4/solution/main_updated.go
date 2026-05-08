package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"

	"numeriforge/compare"
	"numeriforge/config"
	"numeriforge/engine"
	"numeriforge/storage"
)

func usage() {
	fmt.Fprintf(os.Stderr, `numeriforge - Scientific Numerical Experiment Platform

Usage:
  numeriforge run --experiment <name> [--param key=value ...] [--seed <int>] [--output-dir <dir>] [--config <file>]
  numeriforge compare <result_id_1> <result_id_2> --store-dir <dir> [--mode exact|tolerance] [--abs-tol <val>] [--rel-tol <val>]
  numeriforge list [--experiment <name>] [--store-dir <dir>]
  numeriforge export <result_id> --store-dir <dir> [--format json|csv]
  numeriforge verify <result_id> --store-dir <dir>
  numeriforge audit <result_id> --store-dir <dir>
  numeriforge audit --all --store-dir <dir>

Commands:
  run       Run an experiment and store the result
  compare   Compare two stored results
  list      List stored experiment results
  export    Export a result to a different format
  verify    Verify result integrity using checksums
  audit     Re-execute and verify reproducibility of a stored result (single or batch)

Available experiments:
`)
	for _, name := range engine.List() {
		fmt.Fprintf(os.Stderr, "  %s\n", name)
	}
}

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(1)
	}

	cmd := os.Args[1]

	switch cmd {
	case "run":
		cmdRun(os.Args[2:])
	case "compare":
		cmdCompare(os.Args[2:])
	case "list":
		cmdList(os.Args[2:])
	case "export":
		cmdExport(os.Args[2:])
	case "verify":
		cmdVerify(os.Args[2:])
	case "audit":
		cmdAudit(os.Args[2:])
	case "help", "--help", "-h":
		usage()
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", cmd)
		usage()
		os.Exit(1)
	}
}

func cmdRun(args []string) {
	var experimentName, outputDir, configPath, seedStr string
	var paramStrs []string

	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--experiment":
			i++
			if i < len(args) {
				experimentName = args[i]
			}
		case "--output-dir":
			i++
			if i < len(args) {
				outputDir = args[i]
			}
		case "--config":
			i++
			if i < len(args) {
				configPath = args[i]
			}
		case "--param":
			i++
			if i < len(args) {
				paramStrs = append(paramStrs, args[i])
			}
		case "--seed":
			i++
			if i < len(args) {
				seedStr = args[i]
			}
		}
	}

	// Load config file if specified
	if configPath != "" {
		cfg, err := config.ParseINI(configPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "config error: %v\n", err)
			os.Exit(1)
		}
		if experimentName == "" {
			experimentName = cfg.Experiment
		}
		if outputDir == "" {
			outputDir = cfg.OutputDir
		}
		cliParams, _ := config.ParseParams(paramStrs)
		cliParamMap := make(map[string]float64)
		for _, p := range cliParams {
			cliParamMap[p.Name] = p.Value
		}
		for _, p := range cfg.Params {
			if _, exists := cliParamMap[p.Name]; !exists {
				cliParams = append(cliParams, p)
			}
		}
		paramStrs = nil
		for _, p := range cliParams {
			paramStrs = append(paramStrs, fmt.Sprintf("%s=%f", p.Name, p.Value))
		}
	}

	if experimentName == "" {
		fmt.Fprintf(os.Stderr, "error: --experiment is required\n")
		os.Exit(1)
	}
	if outputDir == "" {
		outputDir = "./results"
	}

	params, err := config.ParseParams(paramStrs)
	if err != nil {
		fmt.Fprintf(os.Stderr, "parameter error: %v\n", err)
		os.Exit(1)
	}

	// Inject seed parameter if provided via --seed flag
	if seedStr != "" {
		seedVal, err := strconv.ParseInt(seedStr, 10, 64)
		if err != nil {
			fmt.Fprintf(os.Stderr, "invalid seed: %s\n", seedStr)
			os.Exit(1)
		}
		params = append(params, engine.Parameter{Name: "seed", Value: float64(seedVal)})
	}

	fn, err := engine.Get(experimentName)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	result, err := fn(experimentName, params)
	if err != nil {
		fmt.Fprintf(os.Stderr, "experiment error: %v\n", err)
		os.Exit(1)
	}

	// Inject environment metadata
	engine.InjectEnvironmentMetadata(result)

	store, err := storage.NewStore(outputDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	id, err := store.Save(result)
	if err != nil {
		fmt.Fprintf(os.Stderr, "save error: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("Experiment: %s\n", experimentName)
	fmt.Printf("Result ID: %s\n", id)
	fmt.Printf("Values:\n")
	for i, v := range result.Values {
		label := fmt.Sprintf("[%d]", i)
		if i < len(result.Labels) {
			label = result.Labels[i]
		}
		fmt.Printf("  %s = %.15e\n", label, v)
	}
}

func cmdCompare(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: numeriforge compare <id1> <id2> --store-dir <dir> [--mode exact|tolerance]\n")
		os.Exit(1)
	}

	id1, id2 := args[0], args[1]
	storeDir := "./results"
	mode := compare.ModeExact
	tol := compare.DefaultTolerance()

	for i := 2; i < len(args); i++ {
		switch args[i] {
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		case "--mode":
			i++
			if i < len(args) {
				switch args[i] {
				case "exact":
					mode = compare.ModeExact
				case "tolerance":
					mode = compare.ModeTolerance
				default:
					fmt.Fprintf(os.Stderr, "unknown comparison mode: %s\n", args[i])
					os.Exit(1)
				}
			}
		case "--abs-tol":
			i++
			if i < len(args) {
				fmt.Sscanf(args[i], "%f", &tol.Absolute)
			}
		case "--rel-tol":
			i++
			if i < len(args) {
				fmt.Sscanf(args[i], "%f", &tol.Relative)
			}
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	a, err := store.Load(id1)
	if err != nil {
		fmt.Fprintf(os.Stderr, "load error for %s: %v\n", id1, err)
		os.Exit(1)
	}
	b, err := store.Load(id2)
	if err != nil {
		fmt.Fprintf(os.Stderr, "load error for %s: %v\n", id2, err)
		os.Exit(1)
	}

	cr := compare.Compare(a, b, mode, tol)
	fmt.Print(compare.FormatReport(cr))

	if cr.Match {
		os.Exit(0)
	} else {
		os.Exit(1)
	}
}

func cmdList(args []string) {
	storeDir := "./results"
	experimentFilter := ""

	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		case "--experiment":
			i++
			if i < len(args) {
				experimentFilter = args[i]
			}
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	entries, err := store.ListResults(experimentFilter)
	if err != nil {
		fmt.Fprintf(os.Stderr, "list error: %v\n", err)
		os.Exit(1)
	}

	if len(entries) == 0 {
		fmt.Println("No results found.")
		return
	}

	fmt.Printf("%-40s %-25s %s\n", "ID", "Experiment", "Timestamp")
	fmt.Println(strings.Repeat("-", 80))
	for _, entry := range entries {
		fmt.Printf("%-40s %-25s %s\n", entry.ID, entry.ExperimentName, entry.Timestamp.Format("2006-01-02 15:04:05"))
	}
}

func cmdExport(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: numeriforge export <id> --store-dir <dir> [--format json|csv]\n")
		os.Exit(1)
	}

	id := args[0]
	storeDir := "./results"
	format := "json"

	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	result, err := store.Load(id)
	if err != nil {
		fmt.Fprintf(os.Stderr, "load error: %v\n", err)
		os.Exit(1)
	}

	switch format {
	case "json":
		// Build enhanced export with environment section
		exportData := buildExportJSON(result)
		data, err := json.MarshalIndent(exportData, "", "  ")
		if err != nil {
			fmt.Fprintf(os.Stderr, "marshal error: %v\n", err)
			os.Exit(1)
		}
		fmt.Println(string(data))
	case "csv":
		// Output metadata comment lines at the top
		fmt.Printf("# id: %s\n", result.ID)
		fmt.Printf("# experiment: %s\n", result.ExperimentName)
		fmt.Printf("# timestamp: %s\n", result.Timestamp.Format("2006-01-02T15:04:05Z07:00"))
		if seed, ok := result.Metadata["seed"]; ok && seed != "" {
			fmt.Printf("# seed: %s\n", seed)
		}
		fmt.Println("label,value")
		for i, v := range result.Values {
			label := fmt.Sprintf("value_%d", i)
			if i < len(result.Labels) {
				label = result.Labels[i]
			}
			fmt.Printf("%s,%.15e\n", label, v)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown format: %s\n", format)
		os.Exit(1)
	}
}

// ExportJSON is the enhanced JSON export structure with environment section.
type ExportJSON struct {
	ID             string             `json:"id"`
	ExperimentName string             `json:"experiment_name"`
	Timestamp      string             `json:"timestamp"`
	Parameters     []engine.Parameter `json:"parameters"`
	Values         []float64          `json:"values"`
	Labels         []string           `json:"labels"`
	Metadata       map[string]string  `json:"metadata"`
	Checksum       string             `json:"checksum,omitempty"`
	Environment    *EnvironmentExport `json:"environment,omitempty"`
}

// EnvironmentExport holds the environment section of the export.
type EnvironmentExport struct {
	GoVersion string `json:"go_version,omitempty"`
	OS        string `json:"os,omitempty"`
	Arch      string `json:"arch,omitempty"`
	Hostname  string `json:"hostname,omitempty"`
}

func buildExportJSON(sr *storage.StoredResult) *ExportJSON {
	export := &ExportJSON{
		ID:             sr.ID,
		ExperimentName: sr.ExperimentName,
		Timestamp:      sr.Timestamp.Format("2006-01-02T15:04:05Z07:00"),
		Parameters:     sr.Parameters,
		Values:         sr.Values,
		Labels:         sr.Labels,
		Metadata:       sr.Metadata,
		Checksum:       sr.Checksum,
	}

	// Build environment section from metadata
	env := &EnvironmentExport{}
	hasEnv := false
	if v, ok := sr.Metadata["env_go_version"]; ok {
		env.GoVersion = v
		hasEnv = true
	}
	if v, ok := sr.Metadata["env_os"]; ok {
		env.OS = v
		hasEnv = true
	}
	if v, ok := sr.Metadata["env_arch"]; ok {
		env.Arch = v
		hasEnv = true
	}
	if v, ok := sr.Metadata["env_hostname"]; ok {
		env.Hostname = v
		hasEnv = true
	}
	if hasEnv {
		export.Environment = env
	}

	return export
}

func cmdVerify(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: numeriforge verify <id> --store-dir <dir>\n")
		os.Exit(1)
	}

	id := args[0]
	storeDir := "./results"

	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	ok, msg, err := store.Verify(id)
	if err != nil {
		fmt.Fprintf(os.Stderr, "verify error: %v\n", err)
		os.Exit(1)
	}

	if ok {
		fmt.Printf("VERIFIED: %s\n", id)
		os.Exit(0)
	} else if msg == "NO_CHECKSUM" {
		fmt.Printf("NO_CHECKSUM: %s\n", id)
		os.Exit(2)
	} else {
		fmt.Printf("CORRUPTED: %s (%s)\n", id, msg)
		os.Exit(1)
	}
}

func cmdAudit(args []string) {
	// Check for --all flag
	allMode := false
	storeDir := "./results"
	var singleID string

	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--all":
			allMode = true
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		default:
			// First non-flag argument is the result ID (for single mode)
			if !strings.HasPrefix(args[i], "--") && singleID == "" {
				singleID = args[i]
			}
		}
	}

	if allMode {
		cmdAuditAll(storeDir)
		return
	}

	if singleID == "" {
		fmt.Fprintf(os.Stderr, "usage: numeriforge audit <id> --store-dir <dir>\n")
		fmt.Fprintf(os.Stderr, "       numeriforge audit --all --store-dir <dir>\n")
		os.Exit(1)
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	pass, detail, warnings, err := store.AuditResult(singleID)
	if err != nil {
		fmt.Fprintf(os.Stderr, "audit error: %v\n", err)
		os.Exit(1)
	}

	// Print warnings to stderr
	for _, w := range warnings {
		fmt.Fprintf(os.Stderr, "WARNING: %s\n", w)
	}

	if pass {
		fmt.Printf("AUDIT_PASS: %s\n", singleID)
		os.Exit(0)
	} else {
		fmt.Printf("AUDIT_FAIL: %s\n", singleID)
		if detail != "" {
			fmt.Println(detail)
		}
		os.Exit(1)
	}
}

func cmdAuditAll(storeDir string) {
	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	entries, err := store.ListResults("")
	if err != nil {
		fmt.Fprintf(os.Stderr, "list error: %v\n", err)
		os.Exit(1)
	}

	if len(entries) == 0 {
		fmt.Println("No results found to audit.")
		fmt.Println("Audit Summary: 0 passed, 0 failed out of 0 total")
		os.Exit(0)
	}

	passed := 0
	failed := 0
	total := len(entries)

	for _, entry := range entries {
		pass, detail, warnings, err := store.AuditResult(entry.ID)
		if err != nil {
			fmt.Fprintf(os.Stderr, "audit error for %s: %v\n", entry.ID, err)
			fmt.Printf("AUDIT_FAIL: %s\n", entry.ID)
			failed++
			continue
		}

		// Print warnings to stderr
		for _, w := range warnings {
			fmt.Fprintf(os.Stderr, "WARNING: %s\n", w)
		}

		if pass {
			fmt.Printf("AUDIT_PASS: %s\n", entry.ID)
			passed++
		} else {
			fmt.Printf("AUDIT_FAIL: %s\n", entry.ID)
			if detail != "" {
				fmt.Println(detail)
			}
			failed++
		}
	}

	fmt.Printf("Audit Summary: %d passed, %d failed out of %d total\n", passed, failed, total)

	if failed > 0 {
		os.Exit(1)
	}
	os.Exit(0)
}
