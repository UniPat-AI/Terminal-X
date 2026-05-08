#!/usr/bin/env python3
"""
Tests for the GraphQL Project Management API security patches.
Verifies all 5 vulnerabilities are fixed while functional requirements are maintained.
"""
import json
import os
import signal
import subprocess
import time

import pytest
import requests

API_BASE = "http://127.0.0.1:3456"
GRAPHQL_URL = f"{API_BASE}/graphql"

# Known tokens from users.json
ALICE_TOKEN = "token-alice-abc123"   # user1, owns proj1
BOB_TOKEN = "token-bob-def456"       # user2, owns proj2
CHARLIE_TOKEN = "token-charlie-ghi789"  # user3, owns proj3

server_proc = None


def gql(query, variables=None, token=None, headers=None):
    """Send a GraphQL request and return the response."""
    hdrs = {}
    if token:
        hdrs["Authorization"] = f"Bearer {token}"
    if headers:
        hdrs.update(headers)
    payload = {"query": query}
    if variables:
        payload["variables"] = variables
    resp = requests.post(GRAPHQL_URL, json=payload, headers=hdrs, timeout=10)
    return resp


def setup_module(module):
    """Start the API server."""
    global server_proc

    # Reset projects data to original state
    original_projects = [
        {
            "id": "proj1",
            "name": "Alpha Platform",
            "description": "Main platform project",
            "ownerId": "user1",
            "status": "active",
            "tasks": [
                {"id": "task1", "title": "Setup CI/CD", "assigneeId": "user2", "status": "done"},
                {"id": "task2", "title": "Write API docs", "assigneeId": "user1", "status": "in_progress"}
            ]
        },
        {
            "id": "proj2",
            "name": "Beta Service",
            "description": "Microservice for beta features",
            "ownerId": "user2",
            "status": "active",
            "tasks": [
                {"id": "task3", "title": "Implement auth", "assigneeId": "user2", "status": "in_progress"},
                {"id": "task4", "title": "Add logging", "assigneeId": "user3", "status": "todo"}
            ]
        },
        {
            "id": "proj3",
            "name": "Gamma Analytics",
            "description": "Data analytics dashboard",
            "ownerId": "user3",
            "status": "planning",
            "tasks": [
                {"id": "task5", "title": "Design schema", "assigneeId": "user3", "status": "todo"}
            ]
        }
    ]
    with open("/app/data/projects.json", "w") as f:
        json.dump(original_projects, f, indent=2)

    # Kill any existing node server processes
    subprocess.run("pkill -f 'node /app/server.js' 2>/dev/null || true", shell=True)
    subprocess.run("pkill -f 'node.*server' 2>/dev/null || true", shell=True)
    subprocess.run("fuser -k 3456/tcp 2>/dev/null || true", shell=True)
    time.sleep(2)

    # Start the server
    server_proc = subprocess.Popen(
        ["node", "/app/server.js"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )

    # Wait for server to start
    for _ in range(30):
        try:
            resp = requests.get(f"{API_BASE}/health", timeout=2)
            if resp.status_code == 200:
                return
        except Exception:
            pass
        time.sleep(0.5)

    # Try to get error output
    try:
        stderr = server_proc.stderr.read(4096).decode('utf-8', errors='replace')
    except Exception:
        stderr = "unknown"
    raise RuntimeError(f"Server failed to start within 15 seconds. stderr: {stderr}")


def teardown_module(module):
    """Stop the API server."""
    global server_proc
    if server_proc:
        server_proc.terminate()
        try:
            server_proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server_proc.kill()


# ========== Server health ==========
def test_server_health():
    """The server starts and responds on port 3456."""
    resp = requests.get(f"{API_BASE}/health", timeout=5)
    assert resp.status_code == 200
    data = resp.json()
    assert data.get("status") == "ok"


# ========== Introspection disabled ==========
def test_introspection_schema_disabled():
    """__schema introspection query returns an error."""
    query = "{ __schema { queryType { name } } }"
    resp = gql(query)
    data = resp.json()
    has_error = "errors" in data
    has_no_data = data.get("data") is None or data.get("data", {}).get("__schema") is None
    assert has_error or has_no_data, \
        f"Introspection should be blocked. Got: {json.dumps(data)[:300]}"


def test_introspection_types_disabled():
    """__schema { types { name } } does not reveal schema types."""
    query = '{ __schema { types { name } } }'
    resp = gql(query)
    data = resp.json()
    schema_data = (data.get("data") or {}).get("__schema")
    if schema_data and "types" in schema_data:
        assert False, f"Introspection leaked type names: {[t['name'] for t in schema_data['types'][:5]]}"


def test_introspection_type_query_disabled():
    """__type introspection query returns an error."""
    query = '{ __type(name: "Project") { name fields { name } } }'
    resp = gql(query)
    data = resp.json()
    has_error = "errors" in data
    has_no_data = data.get("data") is None or data.get("data", {}).get("__type") is None
    assert has_error or has_no_data, \
        f"__type introspection should be blocked. Got: {json.dumps(data)[:300]}"


# ========== Query depth limiting ==========
def test_depth_limit_exceeded():
    """Deeply nested query (depth >> 10) is rejected."""
    # Build a query with depth ~15 using circular references
    query = """
    {
      projects {
        tasks {
          assignee {
            projects {
              tasks {
                assignee {
                  projects {
                    tasks {
                      assignee {
                        projects {
                          tasks {
                            assignee {
                              username
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data, f"Deep query should be rejected. Got: {json.dumps(data)[:300]}"
    error_msg = data["errors"][0]["message"].lower()
    assert "depth" in error_msg, \
        f"Error should mention 'depth'. Got: {data['errors'][0]['message']}"


def test_depth_within_limit():
    """Query at shallow depth is accepted."""
    query = """
    {
      projects {
        name
        owner {
          username
        }
        tasks {
          title
        }
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"] is not None, \
        f"Normal depth query should succeed. Got: {json.dumps(data)[:300]}"
    assert data["data"]["projects"] is not None


def test_depth_just_over_limit():
    """Query at depth 11 (one over limit of 10) is rejected."""
    # Depth 11 query: projects(1) > owner(2) > projects(3) > tasks(4) >
    # assignee(5) > projects(6) > owner(7) > projects(8) > tasks(9) >
    # assignee(10) > username (leaf at depth 11)
    query = """
    {
      projects {
        owner {
          projects {
            tasks {
              assignee {
                projects {
                  owner {
                    projects {
                      tasks {
                        assignee {
                          username
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data, f"Depth 11 query should be rejected. Got: {json.dumps(data)[:300]}"


# ========== Authorization on mutations ==========
def test_update_project_unauthorized():
    """updateProject returns auth error when user is not the owner."""
    # Bob (user2) tries to update Alice's project (proj1, ownerId=user1)
    query = """
    mutation {
      updateProject(id: "proj1", name: "Hacked Name") {
        id
        name
      }
    }
    """
    resp = gql(query, token=BOB_TOKEN)
    data = resp.json()
    assert "errors" in data, f"Non-owner update should fail. Got: {json.dumps(data)[:300]}"
    error_msg = data["errors"][0]["message"].lower()
    assert any(phrase in error_msg for phrase in ["not authorized", "permission denied", "forbidden", "not the owner"]), \
        f"Error should mention authorization. Got: {data['errors'][0]['message']}"


def test_delete_project_unauthorized():
    """deleteProject returns auth error when user is not the owner."""
    # Alice (user1) tries to delete Bob's project (proj2, ownerId=user2)
    query = """
    mutation {
      deleteProject(id: "proj2") {
        id
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data, f"Non-owner delete should fail. Got: {json.dumps(data)[:300]}"
    error_msg = data["errors"][0]["message"].lower()
    assert any(phrase in error_msg for phrase in ["not authorized", "permission denied", "forbidden", "not the owner"]), \
        f"Error should mention authorization. Got: {data['errors'][0]['message']}"


def test_update_project_authorized():
    """updateProject succeeds when user IS the owner."""
    # Alice (user1) updates her own project (proj1, ownerId=user1)
    query = """
    mutation {
      updateProject(id: "proj1", name: "Alpha Platform Updated") {
        id
        name
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"].get("updateProject") is not None, \
        f"Owner update should succeed. Got: {json.dumps(data)[:300]}"
    assert data["data"]["updateProject"]["name"] == "Alpha Platform Updated"


# ========== Error sanitization ==========
def test_error_no_stack_trace():
    """Error responses do not contain stack traces or file paths."""
    # Trigger an error by querying a non-existent project
    query = """
    {
      project(id: "nonexistent") {
        name
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data, "Should get an error for nonexistent project"

    error_str = json.dumps(data["errors"])
    assert "/app/" not in error_str, f"Error contains file path '/app/': {error_str[:300]}"
    assert "/node_modules/" not in error_str, f"Error contains '/node_modules/': {error_str[:300]}"
    assert ".js:" not in error_str, f"Error contains '.js:' (stack trace reference): {error_str[:300]}"


def test_error_no_internal_details():
    """Error response extensions do not leak internal paths or versions."""
    query = """
    {
      project(id: "nonexistent") {
        name
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data

    for error in data["errors"]:
        extensions = error.get("extensions", {})
        ext_str = json.dumps(extensions)
        assert "serverPath" not in ext_str, f"Extensions leak serverPath: {ext_str[:200]}"
        assert "dataDir" not in ext_str, f"Extensions leak dataDir: {ext_str[:200]}"
        assert "nodeVersion" not in ext_str, f"Extensions leak nodeVersion: {ext_str[:200]}"
        # Also check that process.version info is not in the error
        error_full = json.dumps(error)
        assert "process.version" not in error_full
        assert "v20." not in error_full  # Node version leak


def test_error_no_stack_field():
    """Error objects do not have a 'stack' field."""
    query = """
    {
      project(id: "nonexistent") {
        name
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "errors" in data
    for error in data["errors"]:
        assert "stack" not in error, f"Error object contains 'stack' field: {json.dumps(error)[:300]}"


# ========== Rate limiting on login ==========
def test_login_rate_limit():
    """After 5 login attempts, the 6th is rate-limited."""
    # Make 5 login attempts (should be processed normally)
    for i in range(5):
        query = """
        mutation {
          login(username: "wronguser", password: "wrongpass") {
            token
          }
        }
        """
        resp = gql(query)
        data = resp.json()
        if "errors" in data:
            error_msg = data["errors"][0]["message"].lower()
            assert "rate limit" not in error_msg, \
                f"Attempt {i+1} should NOT be rate-limited. Got: {data['errors'][0]['message']}"

    # 6th attempt should be rate-limited
    query = """
    mutation {
      login(username: "wronguser", password: "wrongpass") {
        token
      }
    }
    """
    resp = gql(query)
    data = resp.json()
    assert "errors" in data, f"6th login attempt should fail. Got: {json.dumps(data)[:300]}"
    error_msg = data["errors"][0]["message"].lower()
    assert "rate limit" in error_msg, \
        f"6th attempt should mention 'rate limit'. Got: {data['errors'][0]['message']}"


def test_login_valid_credentials():
    """Valid login returns a token (using a user who is not rate-limited)."""
    # Use charlie who has not been rate-limited
    query = """
    mutation {
      login(username: "charlie", password: "charlie789") {
        token
        user { username }
      }
    }
    """
    resp = gql(query)
    data = resp.json()
    # Either successful login or rate-limited (if sharing IP counter)
    if "data" in data and data["data"].get("login"):
        login_data = data["data"]["login"]
        assert login_data.get("token") is not None, "Login should return a token"
        assert login_data.get("user", {}).get("username") == "charlie"
    elif "errors" in data:
        # If rate limited, that's acceptable since the previous test consumed the budget
        error_msg = data["errors"][0]["message"].lower()
        assert "rate limit" in error_msg or "invalid" in error_msg


# ========== Functional regression ==========
def test_query_projects():
    """Normal project query returns data for authenticated user."""
    query = """
    {
      projects {
        id
        name
        status
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"] is not None, \
        f"Project query should succeed. Got: {json.dumps(data)[:300]}"
    projects = data["data"]["projects"]
    assert isinstance(projects, list)
    assert len(projects) >= 1


def test_query_single_project():
    """Query a single project by ID returns correct data."""
    query = """
    {
      project(id: "proj1") {
        id
        name
        ownerId
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"].get("project") is not None, \
        f"Single project query should succeed. Got: {json.dumps(data)[:300]}"
    assert data["data"]["project"]["id"] == "proj1"


def test_create_project():
    """createProject mutation works for authenticated user."""
    query = """
    mutation {
      createProject(name: "Test New Project", description: "A test project") {
        id
        name
        description
        ownerId
      }
    }
    """
    resp = gql(query, token=ALICE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"].get("createProject") is not None, \
        f"createProject should succeed. Got: {json.dumps(data)[:300]}"
    created = data["data"]["createProject"]
    assert created["name"] == "Test New Project"
    assert created["ownerId"] == "user1"
    assert created["id"] is not None


# ========== Authentication required ==========
def test_unauthenticated_query_rejected():
    """Unauthenticated request to protected query gets auth error."""
    query = """
    {
      projects {
        id
        name
      }
    }
    """
    resp = gql(query)  # No token
    data = resp.json()
    assert "errors" in data, f"Unauthenticated query should fail. Got: {json.dumps(data)[:300]}"


# ========== Delete works for owner ==========
def test_delete_project_by_owner():
    """deleteProject works for the owner and removes the project."""
    # Charlie (user3) deletes their own project (proj3)
    query = """
    mutation {
      deleteProject(id: "proj3") {
        id
        name
      }
    }
    """
    resp = gql(query, token=CHARLIE_TOKEN)
    data = resp.json()
    assert "data" in data and data["data"].get("deleteProject") is not None, \
        f"Owner delete should succeed. Got: {json.dumps(data)[:300]}"
    assert data["data"]["deleteProject"]["id"] == "proj3"

    # Verify project is actually gone
    check_query = """
    {
      project(id: "proj3") {
        id
      }
    }
    """
    resp2 = gql(check_query, token=CHARLIE_TOKEN)
    data2 = resp2.json()
    if "data" in data2:
        assert data2["data"].get("project") is None, "Deleted project should not be found"
