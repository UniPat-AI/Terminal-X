"""Initialize the SQLite database with seed data for testing."""
import sqlite3
import os
import hashlib


def init_database(db_path='/app/data/app.db'):
    """Create and seed the database."""
    os.makedirs(os.path.dirname(db_path), exist_ok=True)

    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()

    # Create migration state tracking table
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS _migration_history (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
            checksum TEXT,
            status TEXT DEFAULT 'applied'
        )
    ''')

    # Create users table
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            username TEXT NOT NULL UNIQUE,
            email TEXT NOT NULL,
            password_hash TEXT NOT NULL,
            role TEXT DEFAULT 'user',
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        )
    ''')

    # Create products table
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS products (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            description TEXT,
            price REAL NOT NULL,
            created_by INTEGER REFERENCES users(id),
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        )
    ''')

    # Create orders table
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS orders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id INTEGER NOT NULL REFERENCES users(id),
            product_id INTEGER NOT NULL REFERENCES products(id),
            quantity INTEGER NOT NULL DEFAULT 1,
            total_price REAL NOT NULL,
            status TEXT DEFAULT 'pending',
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        )
    ''')

    # Seed users
    users = [
        ('alice', 'alice@example.com', hashlib.sha256(b'alice_pass').hexdigest(), 'admin'),
        ('bob', 'bob@example.com', hashlib.sha256(b'bob_pass').hexdigest(), 'user'),
        ('charlie', 'charlie@example.com', hashlib.sha256(b'charlie_pass').hexdigest(), 'user'),
    ]
    cursor.executemany(
        'INSERT OR IGNORE INTO users (username, email, password_hash, role) VALUES (?, ?, ?, ?)',
        users
    )

    # Seed products
    products = [
        ('Widget A', 'Standard widget', 9.99, 1),
        ('Widget B', 'Premium widget', 19.99, 1),
        ('Gadget X', 'Basic gadget', 14.50, 2),
    ]
    cursor.executemany(
        'INSERT OR IGNORE INTO products (name, description, price, created_by) VALUES (?, ?, ?, ?)',
        products
    )

    conn.commit()
    conn.close()
    return db_path


if __name__ == '__main__':
    db = init_database()
    print(f"Database initialized at {db}")
