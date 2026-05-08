package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"

	"schema-registry/internal/registry"
	"schema-registry/internal/schema"
)

func main() {
	if len(os.Args) < 2 {
		die("usage: registryctl <check|normalize|negotiate> ...")
	}

	switch os.Args[1] {
	case "check":
		if len(os.Args) != 4 {
			die("usage: registryctl check <previous-schema.json> <candidate-schema.json>")
		}
		prev, err := schema.LoadSchema(os.Args[2])
		must(err)
		cand, err := schema.LoadSchema(os.Args[3])
		must(err)
		must(schema.ValidateTransition(prev, cand))
		fmt.Println("compatible")
	case "normalize":
		if len(os.Args) != 4 {
			die("usage: registryctl normalize <schema.json> <payload-json>")
		}
		s, err := schema.LoadSchema(os.Args[2])
		must(err)
		var payload map[string]any
		must(json.Unmarshal([]byte(os.Args[3]), &payload))
		norm, err := schema.NormalizePayload(s, payload)
		must(err)
		enc, err := json.Marshal(norm)
		must(err)
		fmt.Println(string(enc))
	case "negotiate":
		if len(os.Args) != 4 {
			die("usage: registryctl negotiate <schema-dir> <client-version>")
		}
		all, err := schema.LoadSchemasFromDir(os.Args[2])
		must(err)
		r, err := registry.NewRegistry(all)
		must(err)
		clientVersion, err := strconv.Atoi(os.Args[3])
		must(err)
		selected, err := r.BestVersionForClient(clientVersion)
		must(err)
		fmt.Println(selected)
	default:
		die("unknown subcommand")
	}
}

func must(err error) {
	if err != nil {
		die(err.Error())
	}
}

func die(msg string) {
	fmt.Fprintln(os.Stderr, msg)
	os.Exit(1)
}
