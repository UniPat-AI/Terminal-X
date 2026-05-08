"""Migration 002: Add products table."""

MIGRATION = {
    'id': '002',
    'name': 'add_products',
    'description': 'Create the products table',
    'operations': [
        {
            'type': 'create_table',
            'table': 'products',
            'columns': [
                {'name': 'id', 'type': 'INTEGER', 'constraints': 'PRIMARY KEY AUTOINCREMENT'},
                {'name': 'name', 'type': 'TEXT', 'constraints': 'NOT NULL'},
                {'name': 'description', 'type': 'TEXT'},
                {'name': 'price', 'type': 'REAL', 'constraints': 'NOT NULL'},
                {'name': 'created_by', 'type': 'INTEGER', 'constraints': 'REFERENCES users(id)'},
                {'name': 'created_at', 'type': 'TIMESTAMP', 'constraints': 'DEFAULT CURRENT_TIMESTAMP'},
            ],
        }
    ],
    'rollback': ['DROP TABLE IF EXISTS products'],
}
