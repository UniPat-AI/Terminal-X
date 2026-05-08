/**
 * API Routes
 * Demonstrates re-exports and circular dependency with middleware/auth.js
 */

const { authenticate } = require('../middleware/auth');
const { formatResponse, formatError } = require('../utils/format');
const { hashToken } = require('../utils/crypto');

// Re-export from sub-module (CJS pattern: module.exports = require(...))
module.exports.healthCheck = require('./health');

// In-memory task store
let tasks = [];
let nextId = 1;

function setupRoutes(config, logger) {
    const routes = {};

    routes['/api/health'] = function(req, res) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(formatResponse({ status: 'ok', uptime: process.uptime() }));
    };

    routes['/api/tasks'] = function(req, res) {
        const authResult = authenticate(req, config);
        if (!authResult.valid) {
            res.writeHead(401);
            res.end(formatError('Unauthorized'));
            return;
        }

        logger.log('info', `Tasks list requested by ${authResult.user}`);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(formatResponse({ tasks: tasks, total: tasks.length }));
    };

    routes['/api/tasks/create'] = function(req, res) {
        const authResult = authenticate(req, config);
        if (!authResult.valid) {
            res.writeHead(401);
            res.end(formatError('Unauthorized'));
            return;
        }

        let body = '';
        req.on('data', chunk => { body += chunk; });
        req.on('end', () => {
            try {
                const data = JSON.parse(body);
                const task = {
                    id: nextId++,
                    title: data.title,
                    status: 'pending',
                    createdBy: authResult.user,
                    tokenHash: hashToken(authResult.token),
                    createdAt: new Date().toISOString()
                };
                tasks.push(task);
                logger.log('info', `Task ${task.id} created by ${authResult.user}`);
                res.writeHead(201, { 'Content-Type': 'application/json' });
                res.end(formatResponse(task));
            } catch (err) {
                res.writeHead(400);
                res.end(formatError('Invalid JSON body'));
            }
        });
    };

    routes['*'] = function(req, res) {
        res.writeHead(404);
        res.end(formatError('Not Found'));
    };

    return routes;
}

// Export the route setup and task store access
module.exports.setupRoutes = setupRoutes;
module.exports.getTasks = function() { return tasks; };
module.exports.resetTasks = function() { tasks = []; nextId = 1; };
