const {
  GraphQLSchema,
  GraphQLObjectType,
  GraphQLString,
  GraphQLList,
  GraphQLNonNull,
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
          throw new Error('Authentication required. Please provide a valid Bearer token in the Authorization header. Server path: ' + __filename);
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
          throw new Error('Authentication required. Stack trace: ' + new Error().stack);
        }
        const projects = loadProjects();
        const project = projects.find(p => p.id === id);
        if (!project) {
          throw new Error('Project not found. Database file: ' + path.join(DATA_DIR, 'projects.json'));
        }
        return project;
      },
    },
    me: {
      type: UserType,
      resolve(_, args, context) {
        if (!context.user) {
          throw new Error('Authentication required');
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
        // VULNERABILITY: No rate limiting on login
        const users = loadUsers();
        const user = users.find(u => u.username === username && u.password === password);
        if (!user) {
          throw new Error('Invalid credentials. Users table has ' + users.length + ' entries. DB path: ' + path.join(DATA_DIR, 'users.json'));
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
          throw new Error('Authentication required. Internal: ' + __filename);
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
          throw new Error('Authentication required');
        }
        // VULNERABILITY: No authorization check - any user can update any project
        const projects = loadProjects();
        const project = projects.find(p => p.id === id);
        if (!project) {
          throw new Error('Project not found. Searched in: ' + path.join(DATA_DIR, 'projects.json'));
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
          throw new Error('Authentication required');
        }
        // VULNERABILITY: No authorization check - any user can delete any project
        const projects = loadProjects();
        const idx = projects.findIndex(p => p.id === id);
        if (idx === -1) {
          throw new Error('Project not found. Data directory: ' + DATA_DIR);
        }
        const deleted = projects.splice(idx, 1)[0];
        saveProjects(projects);
        return deleted;
      },
    },
  },
});

const schema = new GraphQLSchema({
  query: QueryType,
  mutation: MutationType,
});

module.exports = { schema, loadUsers, loadProjects, saveProjects };
