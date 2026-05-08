/**
 * Auth Route Handler
 * Demonstrates dynamic require() for authentication strategies
 * Has circular dependency with routes/api.js (imports getTasks from api)
 */

const path = require('path');
const crypto = require('crypto');

// Circular dependency: auth references routes/api for task ownership checks
const api = require('../routes/api');

// Dynamic require for auth strategy based on config
// This is a KEY migration challenge: variable path in require()
function loadStrategy(strategyName) {
    const strategyPath = path.join(__dirname, '..', 'strategies', strategyName);
    const strategy = require(strategyPath);
    return strategy;
}

/**
 * Simple JWT-like authentication (simplified for demo)
 * In production, use proper JWT library
 */
function authenticate(req, config) {
    const authHeader = req.headers && req.headers['authorization'];

    if (!authHeader || !authHeader.startsWith('Bearer ')) {
        return { valid: false, error: 'Missing or invalid Authorization header' };
    }

    const token = authHeader.substring(7);

    // Simple token validation (not real JWT - just base64 encoded user info)
    try {
        const decoded = Buffer.from(token, 'base64').toString('utf8');
        const parts = decoded.split(':');
        if (parts.length !== 3) {
            return { valid: false, error: 'Invalid token format' };
        }

        const [user, timestamp, sig] = parts;
        const expectedSig = crypto
            .createHmac('sha256', config.auth.secret)
            .update(`${user}:${timestamp}`)
            .digest('hex')
            .substring(0, 16);

        if (sig !== expectedSig) {
            return { valid: false, error: 'Invalid signature' };
        }

        // Check expiration (24h)
        const tokenAge = Date.now() - parseInt(timestamp, 10);
        if (tokenAge > 86400000) {
            return { valid: false, error: 'Token expired' };
        }

        return { valid: true, user: user, token: token };
    } catch (err) {
        return { valid: false, error: 'Token decode failed' };
    }
}

/**
 * Check if user owns a specific task
 * Demonstrates the circular dependency with routes/api
 */
function userOwnsTask(user, taskId) {
    const tasks = api.getTasks();
    const task = tasks.find(t => t.id === taskId);
    return task && task.createdBy === user;
}

/**
 * Generate a token for a user (utility function)
 */
function generateToken(user, secret) {
    const timestamp = Date.now().toString();
    const sig = crypto
        .createHmac('sha256', secret)
        .update(`${user}:${timestamp}`)
        .digest('hex')
        .substring(0, 16);
    return Buffer.from(`${user}:${timestamp}:${sig}`).toString('base64');
}

module.exports = { authenticate, userOwnsTask, generateToken, loadStrategy };
