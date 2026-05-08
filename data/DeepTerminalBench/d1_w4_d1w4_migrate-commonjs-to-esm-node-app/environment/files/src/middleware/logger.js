/**
 * Logger Middleware
 * Uses __filename for identifying log source
 * Uses module.exports = function pattern
 */

const path = require('path');
const fs = require('fs');

// __filename usage for log source identification
const LOG_SOURCE = path.basename(__filename);
const LOG_MODULE = __filename;

/**
 * Create a logger instance
 * Demonstrates __filename usage and mixed export patterns
 */
function createLogger(options) {
    const level = options && options.level || 'info';
    const levels = { debug: 0, info: 1, warn: 2, error: 3 };
    const currentLevel = levels[level] || 1;

    const logger = {
        source: LOG_SOURCE,
        modulePath: LOG_MODULE,

        log: function(msgLevel, message) {
            if ((levels[msgLevel] || 0) >= currentLevel) {
                const timestamp = new Date().toISOString();
                const entry = `[${timestamp}] [${LOG_SOURCE}] [${msgLevel.toUpperCase()}] ${message}`;
                // In production, write to file; here just collect entries
                logger._entries.push(entry);
            }
        },

        getEntries: function() {
            return logger._entries.slice();
        },

        getSource: function() {
            return LOG_SOURCE;
        },

        getModulePath: function() {
            return LOG_MODULE;
        },

        _entries: []
    };

    return logger;
}

/**
 * Request logging middleware function
 */
function requestLogger(req, res, next) {
    const start = Date.now();
    const originalEnd = res.end;

    res.end = function() {
        const duration = Date.now() - start;
        console.log(`[${LOG_SOURCE}] ${req.method} ${req.url} - ${res.statusCode} (${duration}ms)`);
        originalEnd.apply(res, arguments);
    };

    if (typeof next === 'function') {
        next();
    }
}

// Mixed exports pattern: both module.exports assignment and exports.X
module.exports = { createLogger };
exports.requestLogger = requestLogger;
exports.LOG_SOURCE = LOG_SOURCE;
exports.LOG_MODULE = LOG_MODULE;
