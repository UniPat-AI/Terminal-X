package config

import (
	"bufio"
	"fmt"
	"os"
	"strconv"
	"strings"

	"numeriforge/engine"
)

// Config represents parsed experiment configuration.
type Config struct {
	Experiment string
	OutputDir  string
	Params     []engine.Parameter
	Raw        map[string]string
}

// ParseINI reads a simple INI-style configuration file.
// Format:
//   experiment = mc-estimate-pi
//   output_dir = ./results
//   param.samples = 100000
//   param.lower_bound = 0.0
func ParseINI(path string) (*Config, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("cannot open config: %w", err)
	}
	defer f.Close()

	cfg := &Config{
		Raw: make(map[string]string),
	}

	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}

		parts := strings.SplitN(line, "=", 2)
		if len(parts) != 2 {
			continue
		}

		key := strings.TrimSpace(parts[0])
		value := strings.TrimSpace(parts[1])
		cfg.Raw[key] = value

		switch key {
		case "experiment":
			cfg.Experiment = value
		case "output_dir":
			cfg.OutputDir = value
		default:
			if strings.HasPrefix(key, "param.") {
				paramName := strings.TrimPrefix(key, "param.")
				paramValue, err := strconv.ParseFloat(value, 64)
				if err != nil {
					return nil, fmt.Errorf("invalid parameter value for %s: %s", paramName, value)
				}
				cfg.Params = append(cfg.Params, engine.Parameter{
					Name:  paramName,
					Value: paramValue,
				})
			}
		}
	}

	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read error: %w", err)
	}

	if cfg.Experiment == "" {
		return nil, fmt.Errorf("missing required field: experiment")
	}
	if cfg.OutputDir == "" {
		cfg.OutputDir = "./results"
	}

	return cfg, nil
}

// ParseParams converts a param string slice (key=value pairs) into Parameters.
func ParseParams(raw []string) ([]engine.Parameter, error) {
	var params []engine.Parameter
	for _, kv := range raw {
		parts := strings.SplitN(kv, "=", 2)
		if len(parts) != 2 {
			return nil, fmt.Errorf("invalid parameter: %s (expected key=value)", kv)
		}
		val, err := strconv.ParseFloat(parts[1], 64)
		if err != nil {
			return nil, fmt.Errorf("invalid parameter value for %s: %s", parts[0], parts[1])
		}
		params = append(params, engine.Parameter{Name: parts[0], Value: val})
	}
	return params, nil
}
