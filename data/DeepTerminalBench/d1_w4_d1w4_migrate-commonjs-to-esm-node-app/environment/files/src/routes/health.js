/**
 * Health Check Route Handler
 * Simple module re-exported from routes/api.js via module.exports = require(...)
 */

const os = require('os');

function healthCheck(req, res) {
    const health = {
        status: 'ok',
        timestamp: new Date().toISOString(),
        uptime: process.uptime(),
        memory: process.memoryUsage(),
        platform: os.platform(),
        nodeVersion: process.version
    };

    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(health));
}

module.exports = healthCheck;
