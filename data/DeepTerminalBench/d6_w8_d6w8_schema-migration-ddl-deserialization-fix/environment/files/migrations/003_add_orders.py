"""Migration 003: Add orders table."""

MIGRATION = {
    'id': '003',
    'name': 'add_orders',
    'description': 'Create the orders table with foreign keys',
    'operations': [
        {
            'type': 'create_table',
            'table': 'orders',
            'columns': [
                {'name': 'id', 'type': 'INTEGER', 'constraints': 'PRIMARY KEY AUTOINCREMENT'},
                {'name': 'user_id', 'type': 'INTEGER', 'constraints': 'NOT NULL REFERENCES users(id)'},
                {'name': 'product_id', 'type': 'INTEGER', 'constraints': 'NOT NULL REFERENCES products(id)'},
                {'name': 'quantity', 'type': 'INTEGER', 'constraints': 'NOT NULL DEFAULT 1'},
                {'name': 'total_price', 'type': 'REAL', 'constraints': 'NOT NULL'},
                {'name': 'status', 'type': 'TEXT', 'constraints': "DEFAULT 'pending'"},
                {'name': 'created_at', 'type': 'TIMESTAMP', 'constraints': 'DEFAULT CURRENT_TIMESTAMP'},
            ],
        },
        {
            'type': 'create_index',
            'index_name': 'idx_orders_user',
            'table': 'orders',
            'columns': ['user_id'],
        },
    ],
    'rollback': [
        'DROP INDEX IF EXISTS idx_orders_user',
        'DROP TABLE IF EXISTS orders',
    ],
}
