#!/bin/bash
# Terminal-Bench Canary String, DO NOT REMOVE: terminal-bench-canary-9x8k2m

set -e
cd /app

mkdir -p /app/output/processed /app/output/errors

cat > /app/pipeline_recovery.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

type Checkpoint struct {
	InputFile         string `json:"input_file"`
	Status            string `json:"status"`
	LastProcessedLine int    `json:"last_processed_line,omitempty"`
	RecordsProcessed  int    `json:"records_processed"`
	ValidRecords      int    `json:"valid_records"`
	InvalidRecords    int    `json:"invalid_records"`
	CompletedAt       string `json:"completed_at,omitempty"`
	UpdatedAt         string `json:"updated_at,omitempty"`
}

type Summary struct {
	TotalFiles     int `json:"total_files"`
	FilesResumed   int `json:"files_resumed"`
	FilesStarted   int `json:"files_started"`
	FilesSkipped   int `json:"files_skipped"`
	TotalRecords   int `json:"total_records"`
	ValidRecords   int `json:"valid_records"`
	InvalidRecords int `json:"invalid_records"`
	HighValueCount int `json:"high_value_count"`
}

type OutputRecord struct {
	TransactionID string  `json:"transaction_id"`
	Timestamp     string  `json:"timestamp"`
	AccountFrom   string  `json:"account_from"`
	AccountTo     string  `json:"account_to"`
	Amount        float64 `json:"amount"`
	Currency      string  `json:"currency"`
	AmountUSD     float64 `json:"amount_usd"`
	Category      string  `json:"category"`
	HighValue     bool    `json:"high_value"`
}

type ErrorRecord struct {
	TransactionID string  `json:"transaction_id"`
	Timestamp     string  `json:"timestamp"`
	AccountFrom   string  `json:"account_from"`
	AccountTo     string  `json:"account_to"`
	Amount        float64 `json:"amount"`
	Currency      string  `json:"currency"`
	Category      string  `json:"category"`
	Error         string  `json:"error"`
}

func main() {
	ratesData, err := os.ReadFile("/app/data/exchange_rates.json")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error reading exchange rates: %v\n", err)
		os.Exit(1)
	}
	var rates map[string]float64
	if err := json.Unmarshal(ratesData, &rates); err != nil {
		fmt.Fprintf(os.Stderr, "Error parsing exchange rates: %v\n", err)
		os.Exit(1)
	}

	txFiles, err := filepath.Glob("/app/data/transactions/*.csv")
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error scanning transactions: %v\n", err)
		os.Exit(1)
	}
	sort.Strings(txFiles)

	summary := Summary{TotalFiles: len(txFiles)}

	for _, txFile := range txFiles {
		baseName := filepath.Base(txFile)
		ckptPath := filepath.Join("/app/checkpoints", baseName+".ckpt")

		var ckpt *Checkpoint
		if ckptData, err := os.ReadFile(ckptPath); err == nil {
			ckpt = &Checkpoint{}
			if err := json.Unmarshal(ckptData, ckpt); err != nil {
				ckpt = nil
			}
		}

		if ckpt != nil && ckpt.Status == "done" {
			summary.FilesSkipped++
			continue
		}

		startLine := 0
		if ckpt != nil && ckpt.Status == "partial" {
			startLine = ckpt.LastProcessedLine
			summary.FilesResumed++
		} else {
			summary.FilesStarted++
		}

		valid, invalid, highValue, err := processFile(txFile, baseName, startLine, rates)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error processing %s: %v\n", baseName, err)
			os.Exit(1)
		}

		summary.TotalRecords += valid + invalid
		summary.ValidRecords += valid
		summary.InvalidRecords += invalid
		summary.HighValueCount += highValue

		finalCkpt := Checkpoint{
			InputFile:    baseName,
			Status:       "done",
			CompletedAt:  "2026-03-09T12:00:00",
		}
		if ckpt != nil && ckpt.Status == "partial" {
			finalCkpt.RecordsProcessed = ckpt.RecordsProcessed + valid + invalid
			finalCkpt.ValidRecords = ckpt.ValidRecords + valid
			finalCkpt.InvalidRecords = ckpt.InvalidRecords + invalid
		} else {
			finalCkpt.RecordsProcessed = valid + invalid
			finalCkpt.ValidRecords = valid
			finalCkpt.InvalidRecords = invalid
		}

		ckptJSON, _ := json.MarshalIndent(finalCkpt, "", "  ")
		os.WriteFile(ckptPath, ckptJSON, 0644)
	}

	summaryJSON, _ := json.MarshalIndent(summary, "", "  ")
	os.WriteFile("/app/output/pipeline_summary.json", summaryJSON, 0644)

	fmt.Println("Pipeline recovery complete!")
}

func processFile(filePath, baseName string, startLine int, rates map[string]float64) (int, int, int, error) {
	f, err := os.Open(filePath)
	if err != nil {
		return 0, 0, 0, err
	}
	defer f.Close()

	reader := csv.NewReader(f)

	// Read and skip header
	if _, err := reader.Read(); err != nil {
		return 0, 0, 0, fmt.Errorf("reading header: %v", err)
	}

	// Skip already-processed data lines
	for i := 0; i < startLine; i++ {
		if _, err := reader.Read(); err != nil {
			return 0, 0, 0, fmt.Errorf("skipping line %d: %v", i+1, err)
		}
	}

	outPath := filepath.Join("/app/output/processed", baseName+".jsonl")
	errPath := filepath.Join("/app/output/errors", baseName+".errors.jsonl")

	outFile, err := os.Create(outPath)
	if err != nil {
		return 0, 0, 0, err
	}
	defer outFile.Close()
	outWriter := bufio.NewWriter(outFile)
	defer outWriter.Flush()

	errFile, err := os.Create(errPath)
	if err != nil {
		return 0, 0, 0, err
	}
	defer errFile.Close()
	errWriter := bufio.NewWriter(errFile)
	defer errWriter.Flush()

	valid, invalid, highValue := 0, 0, 0

	for {
		record, err := reader.Read()
		if err == io.EOF {
			break
		}
		if err != nil {
			return valid, invalid, highValue, err
		}

		if len(record) < 7 {
			invalid++
			continue
		}

		txID := strings.TrimSpace(record[0])
		timestamp := strings.TrimSpace(record[1])
		accFrom := strings.TrimSpace(record[2])
		accTo := strings.TrimSpace(record[3])
		amountStr := strings.TrimSpace(record[4])
		currency := strings.TrimSpace(record[5])
		category := strings.TrimSpace(record[6])

		amount, parseErr := strconv.ParseFloat(amountStr, 64)

		var validationError string
		if parseErr != nil {
			validationError = fmt.Sprintf("invalid amount: %s", amountStr)
		} else if amount <= 0 {
			validationError = fmt.Sprintf("amount must be positive: %.2f", amount)
		} else if len(currency) != 3 || currency != strings.ToUpper(currency) {
			validationError = fmt.Sprintf("invalid currency: %s", currency)
		} else if accFrom == "" {
			validationError = "empty account_from"
		} else if accTo == "" {
			validationError = "empty account_to"
		} else if _, ok := rates[currency]; !ok {
			validationError = fmt.Sprintf("unknown currency: %s", currency)
		}

		if validationError != "" {
			errRec := ErrorRecord{
				TransactionID: txID,
				Timestamp:     timestamp,
				AccountFrom:   accFrom,
				AccountTo:     accTo,
				Amount:        amount,
				Currency:      currency,
				Category:      category,
				Error:         validationError,
			}
			errJSON, _ := json.Marshal(errRec)
			outLine := string(errJSON) + "\n"
			errWriter.WriteString(outLine)
			invalid++
			continue
		}

		rate := rates[currency]
		amountUSD := math.Round(amount*rate*100) / 100
		isHighValue := amountUSD > 10000

		outRec := OutputRecord{
			TransactionID: txID,
			Timestamp:     timestamp,
			AccountFrom:   accFrom,
			AccountTo:     accTo,
			Amount:        amount,
			Currency:      currency,
			AmountUSD:     amountUSD,
			Category:      category,
			HighValue:     isHighValue,
		}
		outJSON, _ := json.Marshal(outRec)
		outLine := string(outJSON) + "\n"
		outWriter.WriteString(outLine)
		valid++
		if isHighValue {
			highValue++
		}
	}

	return valid, invalid, highValue, nil
}
GOEOF

go run /app/pipeline_recovery.go
