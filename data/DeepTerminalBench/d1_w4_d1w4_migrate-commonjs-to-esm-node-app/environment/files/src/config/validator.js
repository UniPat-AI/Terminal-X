/**
 * Configuration Validator
 * Uses conditional require() for optional validation libraries
 */

const fs = require('fs');
const path = require('path');

// Conditional require - only load schema validator if available
let schemaValidator = null;
try {
    schemaValidator = require('ajv');
} catch (e) {
    // ajv not installed, skip JSON schema validation
}

// Dynamic require based on environment variable
const VALIDATOR_TYPE = process.env.VALIDATOR_TYPE || 'basic';

function getValidator() {
    // Dynamic require with variable path - key migration challenge
    const validatorModule = require(`./validators/${VALIDATOR_TYPE}`);
    return validatorModule;
}

/**
 * Validate configuration object
 * @param {Object} config - Configuration to validate
 * @returns {string[]} Array of error messages (empty = valid)
 */
function validateConfig(config) {
    const errors = [];

    if (!config) {
        errors.push('Config is null or undefined');
        return errors;
    }

    if (typeof config.port !== 'number' || config.port < 1 || config.port > 65535) {
        errors.push('Invalid port number');
    }

    if (typeof config.host !== 'string' || config.host.length === 0) {
        errors.push('Invalid host');
    }

    const validLevels = ['debug', 'info', 'warn', 'error'];
    if (!validLevels.includes(config.logLevel)) {
        errors.push(`Invalid log level: ${config.logLevel}`);
    }

    if (config.db) {
        if (!['sqlite', 'postgres', 'mysql'].includes(config.db.type)) {
            errors.push(`Unsupported db type: ${config.db.type}`);
        }
    }

    if (config.cache) {
        if (typeof config.cache.ttl !== 'number' || config.cache.ttl < 0) {
            errors.push('Invalid cache TTL');
        }
    }

    // Use conditional validator if loaded
    if (schemaValidator && config._schema) {
        const ajv = new schemaValidator();
        const validate = ajv.compile(config._schema);
        if (!validate(config)) {
            validate.errors.forEach(e => errors.push(e.message));
        }
    }

    return errors;
}

/**
 * Validate that required files exist
 * Uses __dirname for path resolution
 */
function validatePaths(config) {
    const dataDir = path.resolve(__dirname, '..', '..', 'data');
    const errors = [];

    if (config.db && config.db.path) {
        const dbPath = path.resolve(dataDir, config.db.path);
        // Just check the directory exists, not the file (file may be created at runtime)
        if (!fs.existsSync(path.dirname(dbPath))) {
            errors.push(`Database directory does not exist: ${path.dirname(dbPath)}`);
        }
    }

    return errors;
}

module.exports = { validateConfig, validatePaths };
