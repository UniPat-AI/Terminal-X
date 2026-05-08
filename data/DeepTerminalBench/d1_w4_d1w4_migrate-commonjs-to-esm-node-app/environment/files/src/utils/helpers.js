/**
 * Helper Utilities
 * Demonstrates MIXED exports pattern: both module.exports = X and exports.Y
 * This is a key migration challenge - CJS allows both, ESM needs consolidation
 */

const crypto = require('crypto');

/**
 * Deep clone an object
 */
function deepClone(obj) {
    if (obj === null || typeof obj !== 'object') return obj;
    if (obj instanceof Date) return new Date(obj.getTime());
    if (Array.isArray(obj)) return obj.map(item => deepClone(item));

    const cloned = {};
    for (const key of Object.keys(obj)) {
        cloned[key] = deepClone(obj[key]);
    }
    return cloned;
}

/**
 * Generate a UUID v4
 */
function generateId() {
    return crypto.randomUUID ? crypto.randomUUID() :
        'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function(c) {
            const r = Math.random() * 16 | 0;
            const v = c === 'x' ? r : (r & 0x3 | 0x8);
            return v.toString(16);
        });
}

/**
 * Debounce function
 */
function debounce(fn, delay) {
    let timer = null;
    return function(...args) {
        clearTimeout(timer);
        timer = setTimeout(() => fn.apply(this, args), delay);
    };
}

/**
 * Retry with exponential backoff
 */
async function retry(fn, maxAttempts, baseDelay) {
    let lastError;
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
        try {
            return await fn();
        } catch (err) {
            lastError = err;
            if (attempt < maxAttempts) {
                const delay = baseDelay * Math.pow(2, attempt - 1);
                await new Promise(resolve => setTimeout(resolve, delay));
            }
        }
    }
    throw lastError;
}

/**
 * Flatten a nested object into dot-notation keys
 */
function flatten(obj, prefix) {
    prefix = prefix || '';
    const result = {};
    for (const key of Object.keys(obj)) {
        const fullKey = prefix ? `${prefix}.${key}` : key;
        if (typeof obj[key] === 'object' && obj[key] !== null && !Array.isArray(obj[key])) {
            Object.assign(result, flatten(obj[key], fullKey));
        } else {
            result[fullKey] = obj[key];
        }
    }
    return result;
}

// MIXED EXPORTS PATTERN (key CJS→ESM challenge)
// This combines module.exports assignment with exports.X additions
// In CJS, the last module.exports = ... wins, and exports.X is an alias for module.exports.X
// But ONLY if module.exports hasn't been reassigned to a new object
module.exports = {
    deepClone,
    generateId,
    debounce
};

// These additions work because module.exports is still the same object
exports.retry = retry;
exports.flatten = flatten;
