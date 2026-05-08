#!/bin/bash
set -e
cd /app

########################################
# config.go - Add Retry field to Target struct
########################################
python3 << 'PYEOF'
with open('config.go', 'r') as f:
    content = f.read()

if 'Retry' not in content:
    content = content.replace(
        'PostBuild    []string          `toml:"post_build"`',
        'PostBuild    []string          `toml:"post_build"`\n\tRetry        int               `toml:"retry"`'
    )

    with open('config.go', 'w') as f:
        f.write(content)
PYEOF

########################################
# matrix.go - Preserve Retry in matrix expansion
########################################
python3 << 'PYEOF'
with open('matrix.go', 'r') as f:
    content = f.read()

if 'Retry' not in content:
    content = content.replace(
        'PostBuild:    make([]string, len(t.PostBuild)),',
        'PostBuild:    make([]string, len(t.PostBuild)),\n\t\t\t\tRetry:        t.Retry,'
    )

    with open('matrix.go', 'w') as f:
        f.write(content)
PYEOF

########################################
# executor.go - Rewrite with retry support
########################################
cat > executor.go << 'GOEOF'
package main

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Executor struct {
	dag       *DAG
	cache     *Cache
	configDir string
	parallel  int
	noCache   bool
	keepGoing bool
	halted    int32 // atomic: 0=running, 1=halted
}

type TargetResult struct {
	Name       string `json:"name"`
	Status     string `json:"status"`
	Cached     bool   `json:"cached"`
	DurationMs int64  `json:"duration_ms"`
	CacheKey   string `json:"cache_key"`
	Attempts   int    `json:"attempts"`
}

func NewExecutor(dag *DAG, cache *Cache, configDir string, parallel int, noCache bool, keepGoing bool) *Executor {
	if parallel <= 0 {
		parallel = runtime.NumCPU()
	}
	return &Executor{
		dag:       dag,
		cache:     cache,
		configDir: configDir,
		parallel:  parallel,
		noCache:   noCache,
		keepGoing: keepGoing,
	}
}

func (e *Executor) Execute(targets []string) []TargetResult {
	results := make(map[string]*TargetResult)
	var mu sync.Mutex

	done := make(map[string]chan struct{})
	for _, name := range targets {
		done[name] = make(chan struct{})
	}

	dispatch := make(chan string, len(targets))
	for _, name := range targets {
		dispatch <- name
	}
	close(dispatch)

	var wg sync.WaitGroup
	for i := 0; i < e.parallel; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for name := range dispatch {
				e.processOne(name, done, results, &mu)
			}
		}()
	}

	wg.Wait()

	var ordered []TargetResult
	for _, name := range targets {
		if r, ok := results[name]; ok {
			ordered = append(ordered, *r)
		}
	}
	return ordered
}

func (e *Executor) processOne(name string, done map[string]chan struct{}, results map[string]*TargetResult, mu *sync.Mutex) {
	defer close(done[name])

	target := e.dag.GetTarget(name)

	for _, dep := range target.Dependencies {
		if ch, ok := done[dep]; ok {
			<-ch
		}
	}

	// Check if any dep didn't succeed -> skip
	mu.Lock()
	skip := false
	for _, dep := range target.Dependencies {
		if r, ok := results[dep]; ok {
			if r.Status == "failed" || r.Status == "skipped" || r.Status == "cancelled" {
				skip = true
				break
			}
		}
	}
	mu.Unlock()

	if skip {
		mu.Lock()
		results[name] = &TargetResult{
			Name:     name,
			Status:   "skipped",
			Attempts: 0,
		}
		mu.Unlock()
		return
	}

	// Check if halted (fail-fast) -> cancel
	if atomic.LoadInt32(&e.halted) == 1 {
		mu.Lock()
		results[name] = &TargetResult{
			Name:     name,
			Status:   "cancelled",
			Attempts: 0,
		}
		mu.Unlock()
		return
	}

	cacheKey := e.cache.ComputeKey(target, e.configDir)

	if !e.noCache {
		if _, ok := e.cache.Get(cacheKey); ok {
			mu.Lock()
			results[name] = &TargetResult{
				Name:       name,
				Status:     "cached",
				Cached:     true,
				DurationMs: 0,
				CacheKey:   cacheKey,
				Attempts:   1,
			}
			mu.Unlock()
			return
		}
	}

	// Retry loop: timeout deadline covers all attempts
	maxAttempts := target.Retry + 1
	if maxAttempts < 1 {
		maxAttempts = 1
	}

	deadline := time.Now().Add(time.Duration(target.Timeout) * time.Second)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()

	start := time.Now()
	var lastErr error
	var attempts int

	for attempts = 1; attempts <= maxAttempts; attempts++ {
		// Between retries, check if halted
		if attempts > 1 && atomic.LoadInt32(&e.halted) == 1 {
			dur := time.Since(start)
			mu.Lock()
			results[name] = &TargetResult{
				Name:       name,
				Status:     "cancelled",
				DurationMs: dur.Milliseconds(),
				CacheKey:   cacheKey,
				Attempts:   attempts - 1,
			}
			mu.Unlock()
			return
		}

		lastErr = e.executeTarget(ctx, target)
		if lastErr == nil {
			break
		}

		// If deadline exceeded, stop retrying
		if ctx.Err() != nil {
			break
		}
	}

	dur := time.Since(start)

	if lastErr != nil {
		// Clamp attempts
		if attempts > maxAttempts {
			attempts = maxAttempts
		}
		mu.Lock()
		results[name] = &TargetResult{
			Name:       name,
			Status:     "failed",
			DurationMs: dur.Milliseconds(),
			CacheKey:   cacheKey,
			Attempts:   attempts,
		}
		mu.Unlock()
		fmt.Fprintf(os.Stderr, "FAIL %s: %s\n", name, lastErr)

		if !e.keepGoing {
			atomic.StoreInt32(&e.halted, 1)
		}
	} else {
		_ = e.cache.Put(cacheKey, name, target.Outputs)
		mu.Lock()
		results[name] = &TargetResult{
			Name:       name,
			Status:     "built",
			DurationMs: dur.Milliseconds(),
			CacheKey:   cacheKey,
			Attempts:   attempts,
		}
		mu.Unlock()
	}
}

const envExportPrefix = "BUILDCTL_ENV:"

var envKeyRegex = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func parseEnvExports(output []byte) map[string]string {
	exports := make(map[string]string)
	scanner := bufio.NewScanner(bytes.NewReader(output))
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, envExportPrefix) {
			kv := strings.TrimPrefix(line, envExportPrefix)
			idx := strings.Index(kv, "=")
			if idx > 0 {
				key := kv[:idx]
				val := kv[idx+1:]
				if envKeyRegex.MatchString(key) {
					exports[key] = val
				}
			}
		}
	}
	return exports
}

func (e *Executor) executeTarget(ctx context.Context, target *Target) error {
	baseEnv := os.Environ()
	for k, v := range target.Env {
		baseEnv = append(baseEnv, fmt.Sprintf("%s=%s", k, v))
	}

	// Run pre_build hook chain, accumulating env exports
	preBuildEnv := make(map[string]string)
	for i, hook := range target.PreBuild {
		env := appendEnvMap(baseEnv, preBuildEnv)
		stdout, err := e.runCommandCapture(ctx, hook, env)
		if err != nil {
			if ctx.Err() != nil {
				return fmt.Errorf("timeout after %ds", target.Timeout)
			}
			return fmt.Errorf("pre_build[%d] failed: %w", i, err)
		}
		for k, v := range parseEnvExports(stdout) {
			preBuildEnv[k] = v
		}
	}

	// Run main command with base env + pre_build exports
	mainEnv := appendEnvMap(baseEnv, preBuildEnv)
	if err := e.runCommand(ctx, target.Command, mainEnv); err != nil {
		if ctx.Err() != nil {
			return fmt.Errorf("timeout after %ds", target.Timeout)
		}
		return fmt.Errorf("command failed: %v", err)
	}

	// Run post_build hook chain (starts from base env, NOT pre_build exports)
	postBuildEnv := make(map[string]string)
	for i, hook := range target.PostBuild {
		env := appendEnvMap(baseEnv, postBuildEnv)
		stdout, err := e.runCommandCapture(ctx, hook, env)
		if err != nil {
			if ctx.Err() != nil {
				return fmt.Errorf("timeout after %ds", target.Timeout)
			}
			return fmt.Errorf("post_build[%d] failed: %w", i, err)
		}
		for k, v := range parseEnvExports(stdout) {
			postBuildEnv[k] = v
		}
	}

	return nil
}

func appendEnvMap(base []string, extra map[string]string) []string {
	result := make([]string, 0, len(base)+len(extra))
	for _, entry := range base {
		eqIdx := strings.Index(entry, "=")
		if eqIdx >= 0 {
			key := entry[:eqIdx]
			if _, overridden := extra[key]; overridden {
				continue
			}
		}
		result = append(result, entry)
	}
	for k, v := range extra {
		result = append(result, fmt.Sprintf("%s=%s", k, v))
	}
	return result
}

func (e *Executor) runCommand(ctx context.Context, command string, env []string) error {
	cmd := exec.CommandContext(ctx, "sh", "-c", command)
	cmd.Dir = e.configDir
	cmd.Env = env

	var stderr bytes.Buffer
	var stdout bytes.Buffer
	cmd.Stderr = &stderr
	cmd.Stdout = &stdout

	err := cmd.Run()
	if err != nil {
		stderrStr := stderr.String()
		if stderrStr != "" {
			return fmt.Errorf("%v\n%s", err, stderrStr)
		}
		return err
	}

	return nil
}

func (e *Executor) runCommandCapture(ctx context.Context, command string, env []string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "sh", "-c", command)
	cmd.Dir = e.configDir
	cmd.Env = env

	var stderr bytes.Buffer
	var stdout bytes.Buffer
	cmd.Stderr = &stderr
	cmd.Stdout = &stdout

	err := cmd.Run()
	if err != nil {
		stderrStr := stderr.String()
		if stderrStr != "" {
			return nil, fmt.Errorf("%v\n%s", err, stderrStr)
		}
		return nil, err
	}

	return stdout.Bytes(), nil
}
GOEOF

########################################
# Build
########################################
go build -o buildctl .
