"""Migration 001: Create users table."""

MIGRATION = {
    'id': '001',
    'name': 'create_users',
    'description': 'Create the users table with basic fields',
    'operations': [
        {
            'type': 'create_table',
            'table': 'users',
            'columns': [
                {'name': 'id', 'type': 'INTEGER', 'constraints': 'PRIMARY KEY AUTOINCREMENT'},
                {'name': 'username', 'type': 'TEXT', 'constraints': 'NOT NULL UNIQUE'},
                {'name': 'email', 'type': 'TEXT', 'constraints': 'NOT NULL'},
                {'name': 'password_hash', 'type': 'TEXT', 'constraints': 'NOT NULL'},
                {'name': 'role', 'type': 'TEXT', 'constraints': "DEFAULT 'user'"},
                {'name': 'created_at', 'type': 'TIMESTAMP', 'constraints': 'DEFAULT CURRENT_TIMESTAMP'},
            ],
        }
    ],
    'rollback': ['DROP TABLE IF EXISTS users'],
}
