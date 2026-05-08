package main

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	configPath := "/app/data/config.json"
	cfg, err := LoadConfig(configPath)
	if err != nil {
		log.Fatalf("Failed to load config: %v", err)
	}

	// Create data directories
	os.MkdirAll(cfg.DataDir, 0755)
	os.MkdirAll(cfg.ModelStorageDir, 0755)

	// Initialize state
	state := NewAppState(cfg)
	if err := state.LoadState(); err != nil {
		log.Printf("Warning: failed to load state: %v", err)
	}

	// Setup routes
	mux := http.NewServeMux()
	setupRoutes(mux, state)

	// Apply middleware
	handler := loggingMiddleware(authMiddleware(state, mux))

	server := &http.Server{
		Addr:    fmt.Sprintf(":%d", cfg.Port),
		Handler: handler,
	}

	// Graceful shutdown
	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT)
		<-sigCh
		log.Println("Shutting down...")
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		state.SaveState()
		server.Shutdown(ctx)
	}()

	log.Printf("Starting ML Model Serving Gateway on port %d", cfg.Port)
	if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("Server error: %v", err)
	}
}
