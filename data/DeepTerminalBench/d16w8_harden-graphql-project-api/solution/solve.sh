#!/bin/bash
# Terminal-Bench Canary String, DO NOT REMOVE:
# terminal-bench-canary-9f8e7d6c

set -e
cd /app

# Write the patched server.js with all 5 security fixes
cat > /app/server.js << 'JSEOF'
const express = require('express');
const { graphqlHTTP } = require('express-graphql');
const { GraphQLError, parse, validate, specifiedRules } = require('graphql');
const { schema, loadUsers } = require('./schema');
const fs = require('fs');
const path = require('path');

const app = express();
const PORT = 3456;

// Load security config
const securityConfig = JSON.parse(
  fs.readFileSync(path.join(__dirname, 'config', 'security.json'), 'utf8')
);

const MAX_DEPTH = securityConfig.maxQueryDepth || 10;
const RATE_LIMIT_WINDOW = (securityConfig.rateLimitWindow || 60) * 1000;
const RATE_LIMIT_MAX = securityConfig.rateLimitMaxAttempts || 5;

// Middleware to parse JSON
app.use(express.json());

// ---- FIX 5: Rate limiting for login mutation ----
const loginAttempts = new Map();

function checkRateLimit(ip) {
  const now = Date.now();
  let attempts = loginAttempts.get(ip) || [];
  attempts = attempts.filter(ts => now - ts < RATE_LIMIT_WINDOW);
  loginAttempts.set(ip, attempts);
  if (attempts.length >= RATE_LIMIT_MAX) {
    return false;
  }
  attempts.push(now);
  loginAttempts.set(ip, attempts);
  return true;
}

// Authentication middleware
function getUser(req) {
  const authHeader = req.headers.authorization;
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return null;
  }
  const token = authHeader.slice(7);
  const users = loadUsers();
  return users.find(u => u.token === token) || null;
}

// ---- FIX 2: Query depth calculation ----
function getQueryDepth(selectionSet, depth) {
  if (!selectionSet || !selectionSet.selections) {
    return depth;
  }
  let maxDepth = depth;
  for (const selection of selectionSet.selections) {
    if (selection.selectionSet) {
      const childDepth = getQueryDepth(selection.selectionSet, depth + 1);
      if (childDepth > maxDepth) {
        maxDepth = childDepth;
      }
    }
  }
  return maxDepth;
}

// ---- FIX 1: Introspection blocking validation rule ----
function NoIntrospectionRule(context) {
  return {
    Field(node) {
      const fieldName = node.name.value;
      if (fieldName === '__schema' || fieldName === '__type') {
        context.reportError(
          new GraphQLError('Introspection is disabled in production.')
        );
      }
    },
  };
}

// ---- FIX 2: Depth limit validation rule ----
function DepthLimitRule(context) {
  return {
    Document(node) {
      for (const definition of node.definitions) {
        if (definition.selectionSet) {
          const depth = getQueryDepth(definition.selectionSet, 1);
          if (depth > MAX_DEPTH) {
            context.reportError(
              new GraphQLError(
                'Query depth ' + depth + ' exceeds maximum allowed depth of ' + MAX_DEPTH + '. Please simplify your query.'
              )
            );
          }
        }
      }
    },
  };
}

// ---- FIX 4: Custom error sanitizer ----
function sanitizeError(error) {
  let message = error.message || 'An error occurred';
  const leakPatterns = [
    /\. Server path:.*/i,
    /\. Stack trace:.*/i,
    /\. Database file:.*/i,
    /\. Data directory:.*/i,
    /\. DB path:.*/i,
    /\. Users table has.*/i,
    /\. Internal:.*/i,
    /\. Searched in:.*/i,
  ];
  for (const pattern of leakPatterns) {
    message = message.replace(pattern, '');
  }
  return {
    message: message,
    locations: error.locations,
    path: error.path,
  };
}

// ---- FIX 5: Rate limit middleware for login ----
app.use('/graphql', (req, res, next) => {
  if (req.method === 'POST' && req.body) {
    const source = req.body.query || '';
    const isLoginMutation = source.includes('login') &&
      source.includes('mutation') &&
      source.includes('username') && source.includes('password');

    if (isLoginMutation) {
      const clientIp = req.ip || req.connection.remoteAddress || '127.0.0.1';
      if (!checkRateLimit(clientIp)) {
        return res.json({
          errors: [{
            message: 'Rate limit exceeded. Too many login attempts. Please try again later.',
          }],
        });
      }
    }
  }
  next();
});

// GraphQL endpoint using express-graphql with security rules
app.use('/graphql', graphqlHTTP((req) => ({
  schema: schema,
  graphiql: false,
  context: {
    user: getUser(req),
    req: req,
  },
  // FIX 1 + FIX 2: Add introspection blocking and depth limiting as validation rules
  validationRules: [NoIntrospectionRule, DepthLimitRule],
  // FIX 4: Sanitize error responses to remove internal details
  customFormatErrorFn: sanitizeError,
})));

// Health check
app.get('/health', (req, res) => {
  res.json({ status: 'ok', port: PORT });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log('GraphQL API server running on port ' + PORT);
});

module.exports = app;
JSEOF

# Write the patched schema.js with authorization fixes
cat > /app/schema.js << 'JSEOF'
const {
  GraphQLSchema,
  GraphQLObjectType,
  GraphQLString,
  GraphQLList,
  GraphQLNonNull,
  GraphQLError,
} = require('graphql');
const fs = require('fs');
const path = require('path');

const DATA_DIR = path.join(__dirname, 'data');

function loadUsers() {
  return JSON.parse(fs.readFileSync(path.join(DATA_DIR, 'users.json'), 'utf8'));
}

function loadProjects() {
  return JSON.parse(fs.readFileSync(path.join(DATA_DIR, 'projects.json'), 'utf8'));
}

function saveProjects(projects) {
  fs.writeFileSync(path.join(DATA_DIR, 'projects.json'), JSON.stringify(projects, null, 2));
}

const TaskType = new GraphQLObjectType({
  name: 'Task',
  fields: () => ({
    id: { type: GraphQLString },
    title: { type: GraphQLString },
    status: { type: GraphQLString },
    assigneeId: { type: GraphQLString },
    assignee: {
      type: UserType,
      resolve(task) {
        const users = loadUsers();
        return users.find(u => u.id === task.assigneeId) || null;
      },
    },
  }),
});

const UserType = new GraphQLObjectType({
  name: 'User',
  fields: () => ({
    id: { type: GraphQLString },
    username: { type: GraphQLString },
    role: { type: GraphQLString },
    projects: {
      type: new GraphQLList(ProjectType),
      resolve(user) {
        const projects = loadProjects();
        return projects.filter(p => p.ownerId === user.id);
      },
    },
  }),
});

const ProjectType = new GraphQLObjectType({
  name: 'Project',
  fields: () => ({
    id: { type: GraphQLString },
    name: { type: GraphQLString },
    description: { type: GraphQLString },
    status: { type: GraphQLString },
    ownerId: { type: GraphQLString },
    owner: {
      type: UserType,
      resolve(project) {
        const users = loadUsers();
        return users.find(u => u.id === project.ownerId) || null;
      },
    },
    tasks: {
      type: new GraphQLList(TaskType),
      resolve(project) {
        return project.tasks || [];
      },
    },
  }),
});

const QueryType = new GraphQLObjectType({
  name: 'Query',
  fields: {
    projects: {
      type: new GraphQLList(ProjectType),
      resolve(_, args, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        return loadProjects();
      },
    },
    project: {
      type: ProjectType,
      args: {
        id: { type: new GraphQLNonNull(GraphQLString) },
      },
      resolve(_, { id }, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        const projects = loadProjects();
        const project = projects.find(p => p.id === id);
        if (!project) {
          throw new GraphQLError('Project not found');
        }
        return project;
      },
    },
    me: {
      type: UserType,
      resolve(_, args, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        return context.user;
      },
    },
  },
});

const MutationType = new GraphQLObjectType({
  name: 'Mutation',
  fields: {
    login: {
      type: new GraphQLObjectType({
        name: 'LoginResult',
        fields: {
          token: { type: GraphQLString },
          user: { type: UserType },
        },
      }),
      args: {
        username: { type: new GraphQLNonNull(GraphQLString) },
        password: { type: new GraphQLNonNull(GraphQLString) },
      },
      resolve(_, { username, password }) {
        const users = loadUsers();
        const user = users.find(u => u.username === username && u.password === password);
        if (!user) {
          throw new GraphQLError('Invalid credentials');
        }
        return { token: user.token, user };
      },
    },
    createProject: {
      type: ProjectType,
      args: {
        name: { type: new GraphQLNonNull(GraphQLString) },
        description: { type: GraphQLString },
        status: { type: GraphQLString },
      },
      resolve(_, { name, description, status }, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        const projects = loadProjects();
        const newProject = {
          id: 'proj' + (projects.length + 1) + '_' + Date.now(),
          name,
          description: description || '',
          status: status || 'planning',
          ownerId: context.user.id,
          tasks: [],
        };
        projects.push(newProject);
        saveProjects(projects);
        return newProject;
      },
    },
    updateProject: {
      type: ProjectType,
      args: {
        id: { type: new GraphQLNonNull(GraphQLString) },
        name: { type: GraphQLString },
        description: { type: GraphQLString },
        status: { type: GraphQLString },
      },
      resolve(_, { id, name, description, status }, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        const projects = loadProjects();
        const project = projects.find(p => p.id === id);
        if (!project) {
          throw new GraphQLError('Project not found');
        }
        // FIX 3: Authorization check - only owner can update
        if (project.ownerId !== context.user.id) {
          throw new GraphQLError('Not authorized: you can only update your own projects');
        }
        if (name !== undefined) project.name = name;
        if (description !== undefined) project.description = description;
        if (status !== undefined) project.status = status;
        saveProjects(projects);
        return project;
      },
    },
    deleteProject: {
      type: ProjectType,
      args: {
        id: { type: new GraphQLNonNull(GraphQLString) },
      },
      resolve(_, { id }, context) {
        if (!context.user) {
          throw new GraphQLError('Authentication required');
        }
        const projects = loadProjects();
        const idx = projects.findIndex(p => p.id === id);
        if (idx === -1) {
          throw new GraphQLError('Project not found');
        }
        // FIX 3: Authorization check - only owner can delete
        if (projects[idx].ownerId !== context.user.id) {
          throw new GraphQLError('Not authorized: you can only delete your own projects');
        }
        const deleted = projects.splice(idx, 1)[0];
        saveProjects(projects);
        return deleted;
      },
    },
  },
});

const gqlSchema = new GraphQLSchema({
  query: QueryType,
  mutation: MutationType,
});

module.exports = { schema: gqlSchema, loadUsers, loadProjects, saveProjects };
JSEOF

echo "Solution files written. Server will be started by the test harness."

