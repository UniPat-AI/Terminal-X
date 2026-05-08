package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
)

func main() {
	// --- Parse flags ---------------------------------------------------
	format := "json"
	verbose := false
	var positional []string

	for _, arg := range os.Args[1:] {
		switch {
		case arg == "--verbose":
			verbose = true
		case strings.HasPrefix(arg, "--format="):
			format = strings.TrimPrefix(arg, "--format=")
		case arg == "--format":
			// handled below as two-token flag
		default:
			positional = append(positional, arg)
		}
	}

	// Handle "--format json" (two separate tokens)
	for i := 1; i < len(os.Args)-1; i++ {
		if os.Args[i] == "--format" {
			format = os.Args[i+1]
			// Remove the value from positional args
			filtered := positional[:0]
			for _, p := range positional {
				if p != os.Args[i+1] {
					filtered = append(filtered, p)
				}
			}
			positional = filtered
			break
		}
	}

	if format != "json" && format != "text" {
		fmt.Fprintf(os.Stderr, "invalid format %q: must be json or text\n", format)
		os.Exit(1)
	}

	_ = verbose // will be used by command implementations later

	// --- Validate positional args --------------------------------------
	if len(positional) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: mlforge <command> <evidence-dir> [args...]\n")
		os.Exit(1)
	}

	cmd := positional[0]
	dir := positional[1]

	// --- Route to command handler --------------------------------------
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
		if len(positional) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: mlforge query <dir> \"<expression>\"\n")
			os.Exit(1)
		}
		result, err = buildQuery(dir, positional[2])
	case "report":
		result, err = buildReport(dir)
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", cmd)
		os.Exit(1)
	}

	// --- Output --------------------------------------------------------
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	out, marshalErr := json.MarshalIndent(result, "", "  ")
	if marshalErr != nil {
		fmt.Fprintf(os.Stderr, "error marshalling result: %v\n", marshalErr)
		os.Exit(1)
	}
	fmt.Println(string(out))
}

// ---------------------------------------------------------------------------
// Stub builder functions -- each will be replaced with a real implementation.
// ---------------------------------------------------------------------------

func buildIngest(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: ingest")
}

func buildTimeline(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: timeline")
}

func buildVerify(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: verify")
}

func buildDetect(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: detect")
}

func buildLineage(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: lineage")
}

func buildQuery(dir string, expr string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: query")
}

func buildReport(dir string) (interface{}, error) {
	return nil, fmt.Errorf("not implemented: report")
}
