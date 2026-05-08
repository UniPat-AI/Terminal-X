/**
 * TaskFlow API - Main Entry Point
 * Uses __dirname for path resolution and require() for module loading
 */

const path = require('path');
const { createServer } = require('http');

const config = require('./src/config/loader');
const { validateConfig } = require('./src/config/validator');
const { setupRoutes } = require('./src/routes/api');
const { createLogger } = require('./src/middleware/logger');
const { formatResponse } = require('./src/utils/format');

// __dirname usage for resolving data directory
const DATA_DIR = path.join(__dirname, 'data');
const LOG_DIR = path.join(__dirname, 'logs');

function startServer() {
    const appConfig = config.load(path.join(__dirname, 'data', 'defaults.json'));
    const errors = validateConfig(appConfig);
    if (errors.length > 0) {
        console.error('Config validation failed:', errors);
        process.exit(1);
    }

    const logger = createLogger({ level: appConfig.logLevel });
    const routes = setupRoutes(appConfig, logger);

    const server = createServer((req, res) => {
        logger.log('request', `${req.method} ${req.url}`);
        const handler = routes[req.url] || routes['*'];
        if (handler) {
            handler(req, res);
        } else {
            res.writeHead(404);
            res.end(formatResponse({ error: 'Not Found' }));
        }
    });

    server.listen(appConfig.port, appConfig.host, () => {
        logger.log('info', `Server started on ${appConfig.host}:${appConfig.port}`);
        logger.log('info', `Data directory: ${DATA_DIR}`);
        logger.log('info', `Log directory: ${LOG_DIR}`);
    });

    return server;
}

// Export for testing
module.exports = { startServer, DATA_DIR, LOG_DIR };

// Auto-start if run directly
if (require.main === module) {
    startServer();
}
