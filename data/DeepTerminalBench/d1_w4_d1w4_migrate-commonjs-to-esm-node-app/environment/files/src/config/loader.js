/**
 * Configuration Loader
 * Loads JSON config files using require() and __dirname for path resolution
 * Also demonstrates require() for JSON files
 */

const path = require('path');
const fs = require('fs');

// Direct require of JSON file (CJS feature - can require .json files directly)
const defaultConfig = require('../../data/defaults.json');

// __dirname usage for resolving config directory
const CONFIG_DIR = path.resolve(__dirname, '..', '..', 'data');

/**
 * Load configuration from a JSON file path
 * Falls back to defaults.json via require()
 */
function load(configPath) {
    if (!configPath) {
        return Object.assign({}, defaultConfig);
    }

    try {
        // Using require for JSON (CJS pattern)
        if (configPath.endsWith('.json')) {
            const loaded = require(configPath);
            return Object.assign({}, defaultConfig, loaded);
        }
    } catch (err) {
        console.warn(`Failed to load config from ${configPath}: ${err.message}`);
    }

    return Object.assign({}, defaultConfig);
}

/**
 * Resolve a config file path relative to the config directory
 * Uses __dirname
 */
function resolveConfigPath(filename) {
    return path.join(__dirname, '..', '..', 'data', filename);
}

/**
 * Get the config directory path
 */
function getConfigDir() {
    return CONFIG_DIR;
}

module.exports = { load, resolveConfigPath, getConfigDir };
