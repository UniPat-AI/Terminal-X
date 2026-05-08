/**
 * Database Service
 * Demonstrates dynamic require() based on environment variable
 * and module.exports = class pattern
 */

const path = require('path');
const fs = require('fs');
const { deepClone } = require('../utils/helpers');

// Dynamic require: choose DB driver based on config
// This is a KEY migration challenge: the path is computed at runtime
function loadDriver(dbType) {
    const driverMap = {
        'sqlite': '../drivers/sqlite',
        'postgres': '../drivers/postgres',
        'mysql': '../drivers/mysql'
    };
    const driverPath = driverMap[dbType];
    if (!driverPath) {
        throw new Error(`Unsupported database type: ${dbType}`);
    }
    // Dynamic require with variable - can't use static import
    const driver = require(driverPath);
    return driver;
}

class Database {
    constructor(config) {
        this.config = deepClone(config);
        this.type = config.type || 'sqlite';
        this.connected = false;
        this._data = new Map();
    }

    async connect() {
        // In real app, would use the driver
        // For demo, using in-memory Map
        this.connected = true;
        return true;
    }

    async disconnect() {
        this.connected = false;
        this._data.clear();
    }

    async get(key) {
        if (!this.connected) throw new Error('Not connected');
        return this._data.has(key) ? deepClone(this._data.get(key)) : null;
    }

    async set(key, value) {
        if (!this.connected) throw new Error('Not connected');
        this._data.set(key, deepClone(value));
        return true;
    }

    async delete(key) {
        if (!this.connected) throw new Error('Not connected');
        return this._data.delete(key);
    }

    async keys() {
        if (!this.connected) throw new Error('Not connected');
        return Array.from(this._data.keys());
    }

    getStats() {
        return {
            type: this.type,
            connected: this.connected,
            size: this._data.size
        };
    }
}

// module.exports = Class pattern
module.exports = Database;
module.exports.loadDriver = loadDriver;
