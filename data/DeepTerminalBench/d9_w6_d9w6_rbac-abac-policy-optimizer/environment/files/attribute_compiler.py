"""Attribute expression compiler — STUB implementation.

Currently evaluates ABAC conditions as raw strings via eval() on each request.
Must be replaced with pre-compiled callable functions.
"""
from typing import Any, Dict, Optional, Callable


class AttributeCompiler:
    """Stub attribute compiler — just wraps eval()."""

    def __init__(self):
        self.compiled_count = 0
        self.compilation_time_ms = 0.0

    def compile_expression(self, expr_str: str) -> Callable:
        """Return a callable that evaluates the expression.

        Currently just wraps eval() — no pre-compilation.
        """
        def evaluator(user_attrs: Dict[str, Any]) -> bool:
            try:
                ctx = {"user": type("Obj", (), user_attrs)()}
                return bool(eval(expr_str, {"__builtins__": {}}, ctx))
            except Exception:
                return False
        return evaluator

    def compile_all(self, policies):
        """Pre-compile all ABAC conditions. Currently a no-op."""
        import time
        t0 = time.monotonic()
        for p in policies:
            if p.conditions:
                self.compiled_count += 1
        self.compilation_time_ms = (time.monotonic() - t0) * 1000
        return {}

    def get_stats(self):
        return {
            "expressions_compiled": self.compiled_count,
            "compilation_time_ms": round(self.compilation_time_ms, 2)
        }
