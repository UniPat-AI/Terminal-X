"""
Numerical Solver Module — ODE/PDE solver with multiple integration methods.

Supports:
- ODE: Euler, RK4 (user-defined RHS via string expressions)
- PDE: FTCS for 1D heat equation, upwind for 1D advection
- Boundary conditions: Dirichlet, Neumann (parsed from string expressions)
"""

import numpy as np
import math
import json


class NumericalSolver:
    """Core numerical solver for ODEs and PDEs."""

    def __init__(self, precision="float64"):
        self.precision = precision
        self.dtype = np.float64 if precision == "float64" else np.float32
        self._solution_cache = {}

    def solve_ode(self, rhs_expr, y0, t_span, dt=0.01, method="rk4"):
        """
        Solve ODE dy/dt = f(t, y) where f is given as a string expression.

        Args:
            rhs_expr: String expression for RHS, e.g. "-y + sin(t)"
            y0: Initial condition (scalar or array)
            t_span: (t_start, t_end)
            dt: Time step
            method: 'euler' or 'rk4'

        Returns:
            dict with 't' and 'y' arrays
        """
        t_start, t_end = t_span
        t_values = np.arange(t_start, t_end + dt / 2, dt, dtype=self.dtype)
        y = np.array(y0, dtype=self.dtype)

        if np.isscalar(y0):
            y_values = np.zeros(len(t_values), dtype=self.dtype)
        else:
            y_values = np.zeros((len(t_values), len(y0)), dtype=self.dtype)

        y_values[0] = y

        # Define RHS function from expression string
        def rhs(t, y):
            return eval(rhs_expr, {"__builtins__": {}},
                        {"t": t, "y": y, "sin": math.sin, "cos": math.cos,
                         "exp": math.exp, "sqrt": math.sqrt, "pi": math.pi,
                         "np": np, "abs": abs, "log": math.log})

        for i in range(1, len(t_values)):
            t_cur = t_values[i - 1]
            if method == "euler":
                y = y + dt * np.array(rhs(t_cur, y), dtype=self.dtype)
            elif method == "rk4":
                k1 = np.array(rhs(t_cur, y), dtype=self.dtype)
                k2 = np.array(rhs(t_cur + dt / 2, y + dt / 2 * k1), dtype=self.dtype)
                k3 = np.array(rhs(t_cur + dt / 2, y + dt / 2 * k2), dtype=self.dtype)
                k4 = np.array(rhs(t_cur + dt, y + dt * k3), dtype=self.dtype)
                y = y + (dt / 6) * (k1 + 2 * k2 + 2 * k3 + k4)
            y_values[i] = y

        return {"t": t_values, "y": y_values}

    def solve_heat_1d(self, ic_expr, L=1.0, nx=50, T=0.1, alpha=0.01, dt=None,
                      bc_left="0.0", bc_right="0.0"):
        """
        Solve 1D heat equation u_t = alpha * u_xx using FTCS.

        Args:
            ic_expr: String expression for initial condition u(x,0), e.g. "sin(pi*x)"
            L: Domain length
            nx: Number of spatial points
            T: Final time
            alpha: Thermal diffusivity
            dt: Time step (auto-computed if None)
            bc_left, bc_right: Boundary condition expressions (can depend on t)

        Returns:
            dict with 'x', 't', 'u' arrays
        """
        dx = L / (nx - 1)
        if dt is None:
            dt = 0.4 * dx ** 2 / alpha  # CFL condition

        x = np.linspace(0, L, nx, dtype=self.dtype)
        nt = int(T / dt) + 1

        # Initialize from expression
        u = np.array([
            eval(ic_expr, {"__builtins__": {}},
                 {"x": xi, "sin": math.sin, "cos": math.cos, "pi": math.pi,
                  "exp": math.exp, "np": np})
            for xi in x
        ], dtype=self.dtype)

        r = alpha * dt / dx ** 2
        t_current = 0.0
        history = [u.copy()]

        for n in range(1, nt):
            u_new = u.copy()
            for i in range(1, nx - 1):
                u_new[i] = u[i] + r * (u[i + 1] - 2 * u[i] + u[i - 1])

            # Apply boundary conditions
            t_current = n * dt
            u_new[0] = self._parse_boundary(bc_left, t_current)
            u_new[-1] = self._parse_boundary(bc_right, t_current)
            u = u_new
            history.append(u.copy())

        return {
            "x": x,
            "t": np.linspace(0, T, len(history)),
            "u": np.array(history)
        }

    def _parse_boundary(self, bc_str, t):
        """Parse boundary condition expression. Can depend on time t."""
        return eval(bc_str, {"__builtins__": {}},
                    {"t": t, "sin": math.sin, "cos": math.cos,
                     "pi": math.pi, "exp": math.exp})

    def solve_advection_1d(self, ic_expr, L=1.0, nx=100, T=0.5, c=1.0, dt=None):
        """
        Solve 1D advection equation u_t + c*u_x = 0 using upwind scheme.

        Args:
            ic_expr: String for initial condition
            L: Domain length
            nx: Grid points
            T: Final time
            c: Wave speed
            dt: Time step
        """
        dx = L / (nx - 1)
        if dt is None:
            dt = 0.8 * dx / abs(c)  # CFL

        x = np.linspace(0, L, nx, dtype=self.dtype)
        nt = int(T / dt) + 1

        u = np.array([
            eval(ic_expr, {"__builtins__": {}},
                 {"x": xi, "sin": math.sin, "cos": math.cos, "pi": math.pi,
                  "exp": math.exp, "np": np})
            for xi in x
        ], dtype=self.dtype)

        courant = c * dt / dx
        for n in range(nt):
            u_new = u.copy()
            if c > 0:
                for i in range(1, nx):
                    u_new[i] = u[i] - courant * (u[i] - u[i - 1])
            else:
                for i in range(0, nx - 1):
                    u_new[i] = u[i] - courant * (u[i + 1] - u[i])
            u_new[0] = u_new[-1] = 0.0  # absorbing BC
            u = u_new

        return {"x": x, "u": u}

    def compute_error_norms(self, numerical, analytical):
        """Compute L1, L2, Linf error norms between numerical and analytical solutions."""
        diff = np.abs(numerical - analytical)
        return {
            "L1": float(np.mean(diff)),
            "L2": float(np.sqrt(np.mean(diff ** 2))),
            "Linf": float(np.max(diff))
        }

    def save_solution_json(self, solution, path):
        """Save solution dict to JSON file."""
        out = {}
        for k, v in solution.items():
            if isinstance(v, np.ndarray):
                out[k] = v.tolist()
            else:
                out[k] = v
        with open(path, "w") as f:
            json.dump(out, f)
