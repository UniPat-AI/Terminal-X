We've got a project management API built with Express and `express-graphql` that just went through a security audit, and it didn't go well. The server lives at `/app/server.js`, schema and resolvers at `/app/schema.js`, everything runs on port 3456 with a single `/graphql` endpoint. Data is in JSON files under `/app/data/` -- users, projects, that sort of thing. Auth works via `Authorization: Bearer <token>` headers (tokens are in `/app/data/users.json`).

The schema has the usual CRUD stuff: queries for `projects`, `project(id)`, `me`, and mutations for `login`, `createProject`, `updateProject`, `deleteProject`. Project/User/Task types reference each other in circles (project -> owner -> projects -> tasks -> assignee -> ...), which is part of the problem.

Here's what the audit flagged -- all five need to be fixed:

**Introspection is wide open.** Anyone can run `__schema` or `__type` queries and get a full map of every type, field, and mutation in the API. Shut it down entirely -- introspection queries should come back with an error.

**No query depth limit.** Because of those circular type references, someone can craft a query nested dozens of levels deep and basically DoS the server. Anything deeper than 10 levels should be rejected outright. The limit lives in `/app/config/security.json` under `maxQueryDepth`.

**Broken auth on update/delete.** Right now any logged-in user can update or delete any project, not just their own. `updateProject` and `deleteProject` need to verify that the requesting user's ID matches the project's `ownerId`. If it doesn't match, throw an authorization error.

**Error messages leak internals.** When something goes wrong, the response includes full stack traces, file paths like `/app/data/` and `/app/server.js`, even the Node.js version. The error formatter needs to strip all of that and only return a clean error message -- no paths, no stack, no server details.

**Login has no rate limiting.** The `login` mutation can be hammered endlessly with no pushback. It needs to cap attempts at 5 per IP address within a 60-second window (both values are in `/app/config/security.json`). Once the limit is hit, return an error that mentions "rate limit".

Everything that works now should keep working after the fixes -- listing projects, creating new ones, updating your own, logging in (within the rate limit), all of it.
