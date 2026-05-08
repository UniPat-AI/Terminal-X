const express = require('express');
const { graphqlHTTP } = require('express-graphql');
const { schema, loadUsers } = require('./schema');
const fs = require('fs');
const path = require('path');

const app = express();
const PORT = 3456;

// Load security config
const securityConfig = JSON.parse(
  fs.readFileSync(path.join(__dirname, 'config', 'security.json'), 'utf8')
);

// Middleware to parse JSON
app.use(express.json());

// Authentication middleware - extract user from Bearer token
function getUser(req) {
  const authHeader = req.headers.authorization;
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return null;
  }
  const token = authHeader.slice(7);
  const users = loadUsers();
  return users.find(u => u.token === token) || null;
}

// VULNERABILITY 1: Introspection is enabled (no blocking of __schema / __type)
// VULNERABILITY 2: No query depth limiting
// VULNERABILITY 4: Verbose errors with stack traces and file paths
// VULNERABILITY 5: No rate limiting on login

// GraphQL endpoint using express-graphql
app.use('/graphql', graphqlHTTP((req) => ({
  schema: schema,
  graphiql: false,
  context: {
    user: getUser(req),
    req: req,
  },
  // VULNERABILITY 4: Verbose error formatting exposes internal details
  customFormatErrorFn: (error) => {
    return {
      message: error.message,
      locations: error.locations,
      path: error.path,
      stack: error.stack,
      extensions: {
        code: 'INTERNAL_ERROR',
        serverPath: __filename,
        nodeVersion: process.version,
        dataDir: path.join(__dirname, 'data'),
      },
    };
  },
})));

// Health check
app.get('/health', (req, res) => {
  res.json({ status: 'ok', port: PORT });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log('GraphQL API server running on port ' + PORT);
  console.log('GraphQL endpoint: http://localhost:' + PORT + '/graphql');
});

module.exports = app;
