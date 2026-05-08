"""Migration plan generator and DDL builder.

Generates SQL DDL statements from migration definitions.
"""
import sqlite3


class MigrationPlanner:
    """Generates DDL statements from migration definitions."""

    def __init__(self, db_path=None):
        from . import config
        self.db_path = db_path or config.DB_PATH

    def build_create_table(self, table_name, columns):
        """Build a CREATE TABLE DDL statement.

        VULNERABILITY 1: Table and column names are directly interpolated
        into DDL using f-strings without any sanitization.
        """
        col_defs = []
        for col in columns:
            name = col['name']
            col_type = col['type']
            constraints = col.get('constraints', '')
            # Direct f-string interpolation of user-supplied names
            col_defs.append(f"{name} {col_type} {constraints}".strip())

        cols_sql = ', '.join(col_defs)
        # Table name directly interpolated
        ddl = f"CREATE TABLE IF NOT EXISTS {table_name} ({cols_sql})"
        return ddl

    def build_alter_table(self, table_name, operation, column_def=None):
        """Build an ALTER TABLE DDL statement."""
        if operation == 'add_column' and column_def:
            name = column_def['name']
            col_type = column_def['type']
            constraints = column_def.get('constraints', '')
            ddl = f"ALTER TABLE {table_name} ADD COLUMN {name} {col_type} {constraints}".strip()
            return ddl
        elif operation == 'rename_table':
            new_name = column_def.get('new_name', table_name + '_renamed')
            ddl = f"ALTER TABLE {table_name} RENAME TO {new_name}"
            return ddl
        elif operation == 'drop_column':
            col_name = column_def['name']
            ddl = f"ALTER TABLE {table_name} DROP COLUMN {col_name}"
            return ddl
        return None

    def build_create_index(self, index_name, table_name, columns):
        """Build a CREATE INDEX DDL statement."""
        cols = ', '.join(columns)
        ddl = f"CREATE INDEX IF NOT EXISTS {index_name} ON {table_name} ({cols})"
        return ddl

    def build_drop_table(self, table_name):
        """Build a DROP TABLE DDL statement."""
        return f"DROP TABLE IF EXISTS {table_name}"

    def generate_plan(self, migration):
        """Generate a list of DDL statements from a migration definition."""
        plan = []
        operations = migration.get('operations', [])

        for op in operations:
            op_type = op['type']
            if op_type == 'create_table':
                ddl = self.build_create_table(op['table'], op['columns'])
                plan.append(ddl)
            elif op_type == 'alter_table':
                ddl = self.build_alter_table(op['table'], op['operation'], op.get('column'))
                if ddl:
                    plan.append(ddl)
            elif op_type == 'create_index':
                ddl = self.build_create_index(op['index_name'], op['table'], op['columns'])
                plan.append(ddl)
            elif op_type == 'drop_table':
                ddl = self.build_drop_table(op['table'])
                plan.append(ddl)
            elif op_type == 'raw_sql':
                plan.append(op['sql'])

        return plan

    def execute_plan(self, plan, conn=None):
        """Execute a list of DDL statements."""
        if conn is None:
            conn = sqlite3.connect(self.db_path)
        cursor = conn.cursor()
        results = []
        for stmt in plan:
            try:
                cursor.execute(stmt)
                results.append({'sql': stmt, 'status': 'success'})
            except Exception as e:
                results.append({'sql': stmt, 'status': 'error', 'error': str(e)})
        conn.commit()
        return results
