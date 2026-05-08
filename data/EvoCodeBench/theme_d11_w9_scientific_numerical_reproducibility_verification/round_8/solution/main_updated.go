package main

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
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
  numeriforge run --experiment <name> [--param key=value ...] [--seed <int>] [--tag key=value ...] [--output-dir <dir>] [--config <file>]
  numeriforge compare <result_id_1> <result_id_2> --store-dir <dir> [--mode exact|tolerance] [--abs-tol <val>] [--rel-tol <val>]
  numeriforge list [--experiment <name>] [--tag key=value] [--store-dir <dir>]
  numeriforge export <result_id> --store-dir <dir> [--format json|csv|markdown]
  numeriforge verify <result_id> --store-dir <dir> [--verbose]
  numeriforge audit <result_id> --store-dir <dir>
  numeriforge audit --all --store-dir <dir>
  numeriforge report --store-dir <dir>

Commands:
  run       Run an experiment and store the result
  compare   Compare two stored results
  list      List stored experiment results
  export    Export a result to a different format
  verify    Verify result integrity using checksums
  audit     Re-execute and verify reproducibility of a stored result
  report    Generate a reproducibility report for all stored results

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
	case "report":
		cmdReport(os.Args[2:])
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
	var tagStrs []string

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
		case "--tag":
			i++
			if i < len(args) {
				tagStrs = append(tagStrs, args[i])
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

	// Inject tags into metadata
	for _, tagStr := range tagStrs {
		parts := strings.SplitN(tagStr, "=", 2)
		if len(parts) == 2 {
			if result.Metadata == nil {
				result.Metadata = make(map[string]string)
			}
			result.Metadata["tag_"+parts[0]] = parts[1]
		}
	}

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
	var tagFilter string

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
		case "--tag":
			i++
			if i < len(args) {
				tagFilter = args[i]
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

	// Apply tag filter if specified
	if tagFilter != "" {
		parts := strings.SplitN(tagFilter, "=", 2)
		if len(parts) == 2 {
			tagKey := "tag_" + parts[0]
			tagVal := parts[1]
			var filtered []storage.IndexEntry
			for _, entry := range entries {
				sr, err := store.Load(entry.ID)
				if err != nil {
					continue
				}
				if sr.Metadata != nil {
					if v, ok := sr.Metadata[tagKey]; ok && v == tagVal {
						filtered = append(filtered, entry)
					}
				}
			}
			entries = filtered
		}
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
		fmt.Fprintf(os.Stderr, "usage: numeriforge export <id> --store-dir <dir> [--format json|csv|markdown]\n")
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
		exportData := buildExportJSON(result)
		data, err := json.MarshalIndent(exportData, "", "  ")
		if err != nil {
			fmt.Fprintf(os.Stderr, "marshal error: %v\n", err)
			os.Exit(1)
		}
		fmt.Println(string(data))
	case "csv":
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
	case "markdown":
		exportMarkdown(result)
	default:
		fmt.Fprintf(os.Stderr, "unknown format: %s\n", format)
		os.Exit(1)
	}
}

func exportMarkdown(sr *storage.StoredResult) {
	// Heading
	fmt.Printf("# %s (%s)\n\n", sr.ExperimentName, sr.ID)

	// Metadata section
	fmt.Printf("**Timestamp:** %s\n\n", sr.Timestamp.Format("2006-01-02T15:04:05Z07:00"))

	if seed, ok := sr.Metadata["seed"]; ok && seed != "" {
		fmt.Printf("**Seed:** %s\n\n", seed)
	}

	// Environment info
	if v, ok := sr.Metadata["env_os"]; ok && v != "" {
		fmt.Printf("**OS:** %s\n\n", v)
	}
	if v, ok := sr.Metadata["env_arch"]; ok && v != "" {
		fmt.Printf("**Arch:** %s\n\n", v)
	}
	if v, ok := sr.Metadata["env_go_version"]; ok && v != "" {
		fmt.Printf("**Go Version:** %s\n\n", v)
	}

	// Results table
	fmt.Println("| Label | Value |")
	fmt.Println("|---|---|")
	for i, v := range sr.Values {
		label := fmt.Sprintf("value_%d", i)
		if i < len(sr.Labels) {
			label = sr.Labels[i]
		}
		fmt.Printf("| %s | %.15e |\n", label, v)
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
	Tags           map[string]string  `json:"tags,omitempty"`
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

	// Build tags section from metadata (tag_ prefix)
	tags := make(map[string]string)
	for k, v := range sr.Metadata {
		if strings.HasPrefix(k, "tag_") {
			tagKey := strings.TrimPrefix(k, "tag_")
			tags[tagKey] = v
		}
	}
	if len(tags) > 0 {
		export.Tags = tags
	}

	return export
}

func cmdVerify(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: numeriforge verify <id> --store-dir <dir> [--verbose]\n")
		os.Exit(1)
	}

	id := args[0]
	storeDir := "./results"
	verbose := false

	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		case "--verbose":
			verbose = true
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	info, err := store.VerifyDetailed(id)
	if err != nil {
		fmt.Fprintf(os.Stderr, "verify error: %v\n", err)
		os.Exit(1)
	}

	if info.OK {
		fmt.Printf("INTEGRITY_OK: %s\n", id)
		if verbose {
			fmt.Printf("Stored checksum: %s\n", info.StoredChecksum)
			fmt.Printf("Computed checksum: %s\n", info.ComputedChecksum)
		}
		os.Exit(0)
	} else if info.Message == "NO_CHECKSUM" {
		fmt.Printf("NO_CHECKSUM: %s\n", id)
		os.Exit(2)
	} else {
		fmt.Printf("INTEGRITY_FAIL: %s (%s)\n", id, info.Message)
		if verbose {
			fmt.Printf("Stored checksum: %s\n", info.StoredChecksum)
			fmt.Printf("Computed checksum: %s\n", info.ComputedChecksum)
		}
		os.Exit(1)
	}
}

func cmdAudit(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: numeriforge audit <id> --store-dir <dir>\n       numeriforge audit --all --store-dir <dir>\n")
		os.Exit(1)
	}

	batchMode := false
	storeDir := "./results"
	id := ""

	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--all":
			batchMode = true
		case "--store-dir":
			i++
			if i < len(args) {
				storeDir = args[i]
			}
		default:
			if id == "" && !strings.HasPrefix(args[i], "--") {
				id = args[i]
			}
		}
	}

	store, err := storage.NewStore(storeDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "storage error: %v\n", err)
		os.Exit(1)
	}

	if batchMode {
		cmdAuditBatch(store)
	} else {
		if id == "" {
			fmt.Fprintf(os.Stderr, "usage: numeriforge audit <id> --store-dir <dir>\n")
			os.Exit(1)
		}
		cmdAuditSingle(store, id)
	}
}

func cmdAuditSingle(store *storage.Store, id string) {
	pass, detail, err := store.AuditResult(id)
	if err != nil {
		fmt.Fprintf(os.Stderr, "audit error: %v\n", err)
		os.Exit(1)
	}

	if detail == "SKIP:no seed" {
		fmt.Printf("AUDIT_SKIP: %s (no seed)\n", id)
		os.Exit(0)
	}

	if pass {
		fmt.Printf("AUDIT_PASS: %s\n", id)
		os.Exit(0)
	} else {
		fmt.Printf("AUDIT_FAIL: %s\n", id)
		if detail != "" {
			fmt.Println(detail)
		}
		os.Exit(1)
	}
}

func cmdAuditBatch(store *storage.Store) {
	allPass, results, err := store.AuditAll()
	if err != nil {
		fmt.Fprintf(os.Stderr, "batch audit error: %v\n", err)
		os.Exit(1)
	}

	passCount := 0
	failCount := 0
	skipCount := 0
	for _, r := range results {
		if r.Skip {
			fmt.Printf("AUDIT_SKIP: %s (no seed)\n", r.ID)
			skipCount++
		} else if r.Pass {
			fmt.Printf("AUDIT_PASS: %s\n", r.ID)
			passCount++
		} else {
			fmt.Printf("AUDIT_FAIL: %s\n", r.ID)
			if r.Detail != "" {
				fmt.Println(r.Detail)
			}
			failCount++
		}
	}

	total := passCount + failCount + skipCount
	fmt.Printf("Audit Summary: %d passed, %d failed, %d skipped out of %d total\n", passCount, failCount, skipCount, total)

	if allPass {
		os.Exit(0)
	} else {
		os.Exit(1)
	}
}

func cmdReport(args []string) {
	storeDir := "./results"

	for i := 0; i < len(args); i++ {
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

	entries, err := store.ListResults("")
	if err != nil {
		fmt.Fprintf(os.Stderr, "list error: %v\n", err)
		os.Exit(1)
	}

	// If index is empty, try scanning
	if len(entries) == 0 {
		fmt.Println("No results found.")
		os.Exit(0)
	}

	fmt.Println("=== NumeriForge Reproducibility Report ===")
	fmt.Println()

	// Group by experiment
	type experimentGroup struct {
		Name    string
		Count   int
		Entries []storage.IndexEntry
	}
	groupMap := make(map[string]*experimentGroup)
	var groupOrder []string

	for _, entry := range entries {
		g, exists := groupMap[entry.ExperimentName]
		if !exists {
			g = &experimentGroup{Name: entry.ExperimentName}
			groupMap[entry.ExperimentName] = g
			groupOrder = append(groupOrder, entry.ExperimentName)
		}
		g.Count++
		g.Entries = append(g.Entries, entry)
	}

	sort.Strings(groupOrder)

	fmt.Println("--- Experiments ---")
	for _, name := range groupOrder {
		g := groupMap[name]
		earliest := g.Entries[0].Timestamp
		latest := g.Entries[0].Timestamp
		for _, e := range g.Entries {
			if e.Timestamp.Before(earliest) {
				earliest = e.Timestamp
			}
			if e.Timestamp.After(latest) {
				latest = e.Timestamp
			}
		}
		fmt.Printf("  %s: %d results (%s to %s)\n", name, g.Count,
			earliest.Format("2006-01-02"), latest.Format("2006-01-02"))
	}
	fmt.Println()

	// Environment summary
	fmt.Println("--- Environment Summary ---")
	envSet := make(map[string]bool)
	for _, entry := range entries {
		sr, err := store.Load(entry.ID)
		if err != nil {
			continue
		}
		osName := sr.Metadata["env_os"]
		arch := sr.Metadata["env_arch"]
		if osName != "" || arch != "" {
			key := osName + "/" + arch
			envSet[key] = true
		}
	}

	if len(envSet) == 0 {
		fmt.Println("  No environment metadata found.")
	} else {
		envKeys := make([]string, 0, len(envSet))
		for k := range envSet {
			envKeys = append(envKeys, k)
		}
		sort.Strings(envKeys)
		for _, k := range envKeys {
			fmt.Printf("  %s\n", k)
		}
	}
	fmt.Println()

	// Integrity summary
	fmt.Println("--- Integrity Summary ---")
	okCount := 0
	failCount := 0
	noChecksumCount := 0
	for _, entry := range entries {
		info, err := store.VerifyDetailed(entry.ID)
		if err != nil {
			failCount++
			continue
		}
		if info.OK {
			okCount++
		} else if info.Message == "NO_CHECKSUM" {
			noChecksumCount++
		} else {
			failCount++
		}
	}
	fmt.Printf("  OK: %d, FAIL: %d, NO_CHECKSUM: %d\n", okCount, failCount, noChecksumCount)
	fmt.Println()

	// Final summary
	totalResults := len(entries)
	totalExperiments := len(groupOrder)
	fmt.Printf("Report complete: %d results across %d experiments\n", totalResults, totalExperiments)
}
