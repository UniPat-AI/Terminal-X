/**
 * Crypto Utilities
 * Demonstrates require.resolve() usage
 */

const crypto = require('crypto');
const path = require('path');

// require.resolve usage - finds the resolved path to a module
// This is a CJS-specific API that has no direct ESM equivalent
const CRYPTO_MODULE_PATH = require.resolve('crypto');
const PATH_MODULE_PATH = require.resolve('path');

/**
 * Hash a token using SHA-256
 */
function hashToken(token) {
    return crypto
        .createHash('sha256')
        .update(token)
        .digest('hex');
}

/**
 * Hash a password with salt
 */
function hashPassword(password, salt) {
    salt = salt || crypto.randomBytes(16).toString('hex');
    const hash = crypto
        .pbkdf2Sync(password, salt, 100000, 64, 'sha512')
        .toString('hex');
    return { hash, salt };
}

/**
 * Verify a password against a hash
 */
function verifyPassword(password, hash, salt) {
    const result = hashPassword(password, salt);
    return result.hash === hash;
}

/**
 * Generate a random string
 */
function randomString(length) {
    return crypto.randomBytes(Math.ceil(length / 2))
        .toString('hex')
        .substring(0, length);
}

/**
 * Get the resolved path of the crypto module
 * Demonstrates require.resolve which doesn't exist in ESM
 */
function getCryptoModulePath() {
    return CRYPTO_MODULE_PATH;
}

/**
 * Check if a module is available (uses require.resolve)
 */
function isModuleAvailable(moduleName) {
    try {
        require.resolve(moduleName);
        return true;
    } catch (e) {
        return false;
    }
}

module.exports = {
    hashToken,
    hashPassword,
    verifyPassword,
    randomString,
    getCryptoModulePath,
    isModuleAvailable,
    CRYPTO_MODULE_PATH,
    PATH_MODULE_PATH
};
