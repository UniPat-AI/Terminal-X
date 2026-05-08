"""API module 12 - external interface and protocol handling."""

import json
import urllib.parse


class ApiEndpoint12:
    """API endpoint handler for resource type 12."""

    VERSION = "1.0.12"
    ALLOWED_METHODS = ("GET", "POST", "PUT", "DELETE")

    def __init__(self, base_url="/api/v1", auth_required=True):
        self.base_url = base_url
        self.auth_required = auth_required
        self._routes = {}
        self._middleware = []
        self._register_defaults()

    def _register_defaults(self):
        """Register default routes for resource 12."""
        self._routes["/resource_12"] = self._list_handler
        self._routes["/resource_12/{id}"] = self._detail_handler

    def _list_handler(self, request):
        """Handle list requests."""
        page = request.get("page", 1)
        per_page = request.get("per_page", 20)
        return {
            "items": [],
            "page": page,
            "per_page": per_page,
            "total": 0,
            "endpoint": 12
        }

    def _detail_handler(self, request):
        """Handle detail requests."""
        item_id = request.get("id")
        return {
            "id": item_id,
            "data": {},
            "endpoint": 12
        }

    def add_middleware(self, middleware_fn):
        """Add middleware to the processing chain."""
        self._middleware.append(middleware_fn)

    def dispatch(self, method, path, body=None):
        """Dispatch a request to the appropriate handler."""
        if method not in self.ALLOWED_METHODS:
            return {"error": "Method " + method + " not allowed", "code": 405}
        handler = self._routes.get(path)
        if handler is None:
            return {"error": "Not Found", "code": 404}
        request = {"method": method, "path": path, "body": body or {}}
        for mw in self._middleware:
            request = mw(request)
        return handler(request)

    def url_for(self, route, **params):
        """Generate URL for a route with parameters."""
        url = self.base_url + route
        if params:
            url += "?" + urllib.parse.urlencode(params)
        return url

    def serialize_response(self, data, format_type="json"):
        """Serialize response data."""
        if format_type == "json":
            return json.dumps(data, indent=2)
        return str(data)

    def get_openapi_spec(self):
        """Return OpenAPI specification for this endpoint."""
        return {
            "openapi": "3.0.0",
            "info": {"title": "API Endpoint 12", "version": self.VERSION},
            "paths": {route: {} for route in self._routes}
        }
