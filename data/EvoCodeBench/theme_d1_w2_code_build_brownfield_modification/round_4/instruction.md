Add hash maps (dictionaries) to the language. Hash maps associate string keys with arbitrary values.

**Literal syntax:**

```
let obj = {"name": "Alice", "age": 30};
let empty = {};
```

Keys must be string literals. Values can be any expression.

**Field access — dot notation:**

```
print obj.name;     // "Alice"
print obj.age;      // 30
```

Dot access works only with literal identifier-style keys.

**Field access — bracket notation:**

```
let key = "name";
print obj[key];     // "Alice"
print obj["age"];   // 30
```

Bracket access evaluates the expression inside brackets and coerces the result to a string key.

**Field assignment:**

```
obj.age = 31;
obj["score"] = 95;
```

Both dot and bracket notation work for assignment. Assigning to a key that doesn't exist creates it.

**`keys(obj)` builtin:**

Returns an array of the hash map's keys (in insertion order):

```
let obj = {"x": 1, "y": 2, "z": 3};
let k = keys(obj);
print len(k);    // 3
print k[0];      // "x"
```

**`delete(obj, key)` builtin:**

Removes a key from the hash map. Returns `true` if the key existed, `false` otherwise:

```
let obj = {"a": 1, "b": 2};
print delete(obj, "a");   // true
print delete(obj, "c");   // false
print len(keys(obj));     // 1
```

**`has(obj, key)` builtin:**

Returns `true` if the hash map contains the given key:

```
let obj = {"x": 10};
print has(obj, "x");   // true
print has(obj, "y");   // false
```

**Iteration with `for..in`:**

`for..in` on a hash map iterates over its keys (strings), consistent with the semantic that `for..in` returns indices/keys:

```
let obj = {"a": 1, "b": 2, "c": 3};
for (k in obj) {
    print k + ": " + obj[k];
}
// prints: a: 1, b: 2, c: 3 (each on separate line)
```

**Nesting:**

Hash maps can contain arrays, closures, or other hash maps as values:

```
let data = {"items": [1, 2, 3], "count": 3};
print data.items[1];   // 2
print data.count;      // 3
```

**Hash map identity:**

Hash maps, like arrays, are reference types. Multiple variables pointing to the same hash map see each other's mutations. Closures that capture a hash map variable hold a reference to the same underlying storage.

**Truthiness:**

A hash map is truthy if it has at least one key, falsy if empty.
