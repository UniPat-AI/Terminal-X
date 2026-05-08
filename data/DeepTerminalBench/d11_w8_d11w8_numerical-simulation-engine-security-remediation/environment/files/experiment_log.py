"""
Experiment Logger — SQLite-based experiment tracking for simulations.

Tracks:
- Simulation run parameters
- Convergence metrics
- Error norms
- Timing data
"""

import sqlite3
import json
import time
import os


class ExperimentLogger:
    """Logs simulation experiments to SQLite database."""

    def __init__(self, db_path="/app/experiments.db"):
        self.db_path = db_path
        self._init_db()

    def _init_db(self):
        """Initialize the database schema."""
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        cursor.execute("""
            CREATE TABLE IF NOT EXISTS runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                solver_type TEXT,
                parameters TEXT,
                result TEXT,
                error_norm REAL,
                elapsed_sec REAL,
                status TEXT DEFAULT 'running',
                created_at REAL,
                notes TEXT
            )
        """)
        cursor.execute("""
            CREATE TABLE IF NOT EXISTS convergence_data (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                run_id INTEGER,
                dx REAL,
                dt REAL,
                error_l1 REAL,
                error_l2 REAL,
                error_linf REAL,
                FOREIGN KEY (run_id) REFERENCES runs(id)
            )
        """)
        conn.commit()
        conn.close()

    def log_run(self, name, solver_type, parameters, result=None,
                error_norm=None, elapsed_sec=None, notes=None):
        """
        Log a simulation run.

        Args:
            name: Experiment name
            solver_type: Type of solver used
            parameters: Dict of solver parameters
            result: Result summary
            error_norm: Error norm value
            elapsed_sec: Elapsed time
            notes: Additional notes

        Returns:
            Run ID
        """
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        params_json = json.dumps(parameters) if parameters else "{}"
        result_json = json.dumps(result) if result else "{}"

        query = f"""
            INSERT INTO runs (name, solver_type, parameters, result,
                            error_norm, elapsed_sec, status, created_at, notes)
            VALUES ('{name}', '{solver_type}', '{params_json}', '{result_json}',
                    {error_norm if error_norm is not None else 'NULL'},
                    {elapsed_sec if elapsed_sec is not None else 'NULL'},
                    'completed', {time.time()},
                    '{notes if notes else ""}')
        """
        cursor.execute(query)
        run_id = cursor.lastrowid
        conn.commit()
        conn.close()
        return run_id

    def query_runs(self, filter_name=None, solver_type=None, limit=100):
        """
        Query experiment runs with optional filters.

        Args:
            filter_name: Filter by experiment name (substring match)
            solver_type: Filter by solver type
            limit: Max results

        Returns:
            List of run dicts
        """
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()

        query = "SELECT * FROM runs WHERE 1=1"
        if filter_name:
            query += f" AND name LIKE '%{filter_name}%'"
        if solver_type:
            query += f" AND solver_type = '{solver_type}'"
        query += f" ORDER BY created_at DESC LIMIT {limit}"

        cursor.execute(query)
        columns = [d[0] for d in cursor.description]
        rows = [dict(zip(columns, row)) for row in cursor.fetchall()]
        conn.close()
        return rows

    def update_status(self, run_id, status, error_norm=None):
        """
        Update the status of a run.

        Args:
            run_id: Run ID
            status: New status string
            error_norm: Updated error norm
        """
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()

        query = "UPDATE runs SET status = '{}' ".format(status)
        if error_norm is not None:
            query += ", error_norm = {} ".format(error_norm)
        query += " WHERE id = {}".format(run_id)

        cursor.execute(query)
        conn.commit()
        conn.close()

    def log_convergence(self, run_id, dx, dt, errors):
        """
        Log convergence data for a run.

        Args:
            run_id: Associated run ID
            dx: Spatial step size
            dt: Time step size
            errors: Dict with L1, L2, Linf norms
        """
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        cursor.execute(
            "INSERT INTO convergence_data (run_id, dx, dt, error_l1, error_l2, error_linf) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (run_id, dx, dt, errors.get("L1", 0), errors.get("L2", 0),
             errors.get("Linf", 0))
        )
        conn.commit()
        conn.close()

    def get_convergence_data(self, run_id):
        """Retrieve convergence data for a specific run."""
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        cursor.execute(
            "SELECT dx, dt, error_l1, error_l2, error_linf "
            "FROM convergence_data WHERE run_id = ? ORDER BY dx DESC",
            (run_id,)
        )
        rows = cursor.fetchall()
        conn.close()
        return [
            {"dx": r[0], "dt": r[1], "L1": r[2], "L2": r[3], "Linf": r[4]}
            for r in rows
        ]

    def delete_run(self, run_id):
        """Delete a run and its convergence data."""
        conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        cursor.execute("DELETE FROM convergence_data WHERE run_id = ?", (run_id,))
        cursor.execute("DELETE FROM runs WHERE id = ?", (run_id,))
        conn.commit()
        conn.close()
