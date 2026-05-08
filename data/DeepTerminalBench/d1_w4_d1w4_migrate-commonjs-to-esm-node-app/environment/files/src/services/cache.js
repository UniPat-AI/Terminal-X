/**
 * Cache Service
 * Demonstrates module.exports = class pattern
 * Also uses __dirname for cache file path resolution
 */

const path = require('path');
const fs = require('fs');

// __dirname for cache directory resolution
const CACHE_DIR = path.join(__dirname, '..', '..', 'data', 'cache');

class CacheService {
    constructor(options) {
        this.ttl = (options && options.ttl) || 300;
        this.maxSize = (options && options.maxSize) || 1000;
        this._store = new Map();
        this._timers = new Map();
        this.cacheDir = CACHE_DIR;
    }

    /**
     * Get a value from cache
     */
    get(key) {
        const entry = this._store.get(key);
        if (!entry) return null;

        if (Date.now() > entry.expiresAt) {
            this.delete(key);
            return null;
        }

        entry.hits++;
        entry.lastAccess = Date.now();
        return entry.value;
    }

    /**
     * Set a value in cache with optional TTL override
     */
    set(key, value, ttl) {
        // Evict if at max size (LRU)
        if (this._store.size >= this.maxSize && !this._store.has(key)) {
            this._evictLRU();
        }

        const effectiveTtl = (ttl || this.ttl) * 1000;
        const entry = {
            value: value,
            createdAt: Date.now(),
            expiresAt: Date.now() + effectiveTtl,
            lastAccess: Date.now(),
            hits: 0
        };

        this._store.set(key, entry);

        // Clear existing timer
        if (this._timers.has(key)) {
            clearTimeout(this._timers.get(key));
        }

        // Set expiration timer
        const timer = setTimeout(() => {
            this.delete(key);
        }, effectiveTtl);

        // Unref so timer doesn't keep process alive
        if (timer.unref) timer.unref();
        this._timers.set(key, timer);

        return true;
    }

    /**
     * Delete a key from cache
     */
    delete(key) {
        this._store.delete(key);
        if (this._timers.has(key)) {
            clearTimeout(this._timers.get(key));
            this._timers.delete(key);
        }
    }

    /**
     * Clear all cached entries
     */
    clear() {
        for (const timer of this._timers.values()) {
            clearTimeout(timer);
        }
        this._store.clear();
        this._timers.clear();
    }

    /**
     * Get cache statistics
     */
    getStats() {
        let totalHits = 0;
        let expired = 0;
        const now = Date.now();

        for (const entry of this._store.values()) {
            totalHits += entry.hits;
            if (now > entry.expiresAt) expired++;
        }

        return {
            size: this._store.size,
            maxSize: this.maxSize,
            totalHits: totalHits,
            expired: expired,
            cacheDir: this.cacheDir
        };
    }

    /**
     * Persist cache to disk (uses __dirname-derived path)
     */
    persist() {
        const data = {};
        for (const [key, entry] of this._store.entries()) {
            if (Date.now() <= entry.expiresAt) {
                data[key] = entry;
            }
        }

        try {
            if (!fs.existsSync(this.cacheDir)) {
                fs.mkdirSync(this.cacheDir, { recursive: true });
            }
            fs.writeFileSync(
                path.join(this.cacheDir, 'cache-snapshot.json'),
                JSON.stringify(data, null, 2)
            );
            return true;
        } catch (err) {
            return false;
        }
    }

    /**
     * Evict least recently used entry
     */
    _evictLRU() {
        let oldestKey = null;
        let oldestAccess = Infinity;

        for (const [key, entry] of this._store.entries()) {
            if (entry.lastAccess < oldestAccess) {
                oldestAccess = entry.lastAccess;
                oldestKey = key;
            }
        }

        if (oldestKey !== null) {
            this.delete(oldestKey);
        }
    }
}

// module.exports = class (key CJS pattern)
module.exports = CacheService;
