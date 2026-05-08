package main

import (
	"fmt"
	"os"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: mlpipe <command> [args...]")
		fmt.Fprintln(os.Stderr, "Commands: validate, plan, run, report, artifacts")
		os.Exit(1)
	}
	fmt.Fprintf(os.Stderr, "error: command %q is not implemented\n", os.Args[1])
	os.Exit(1)
}
