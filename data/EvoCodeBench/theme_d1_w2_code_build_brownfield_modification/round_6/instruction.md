Add **method-call syntax** for strings: `expr.method(args)`. Currently, dot access (`obj.field`) only works on hash maps. Extend it so that when the left-hand side is a string, a set of built-in string methods are available. This also means `str.length` (without parentheses) must return the string's character count.

The key challenge is that `obj.field` currently compiles to `BC_HASHMAP_GET`. You must make the runtime (or a new opcode) distinguish between hash-map field access and string method/property access, and you must extend the parser so that `expr.method(args)` is recognised as a method call rather than a bare dot-access followed by a separate call.

---

### String property

| Expression      | Result |
|-----------------|--------|
| `str.length`    | Integer -- number of characters in the string. This is a **property**, not a method; no parentheses. |

```
let s = "hello";
print s.length;   // 5
print "".length;  // 0
```

---

### String methods

All methods return a **new value**; they never mutate the original string.

| Method | Signature | Description |
|--------|-----------|-------------|
| `split`      | `str.split(delim)` | Split `str` on each occurrence of `delim` (a string). Returns an **array of strings**. If `delim` is `""`, splits into single characters. |
| `slice`      | `str.slice(start, end)` | Return the substring from index `start` (inclusive) to `end` (exclusive). Negative indices are **not** required. |
| `indexOf`    | `str.indexOf(sub)` | Return the index of the first occurrence of `sub` inside `str`, or `-1` if not found. |
| `replace`    | `str.replace(old, new)` | Replace the **first** occurrence of `old` with `new` and return the resulting string. If `old` is not found, return the original string unchanged. |
| `startsWith` | `str.startsWith(prefix)` | Return `true` if `str` begins with `prefix`, else `false`. |
| `endsWith`   | `str.endsWith(suffix)` | Return `true` if `str` ends with `suffix`, else `false`. |
| `toUpper`    | `str.toUpper()` | Return the string with all ASCII letters uppercased. |
| `toLower`    | `str.toLower()` | Return the string with all ASCII letters lowercased. |
| `trim`       | `str.trim()` | Return the string with leading and trailing ASCII whitespace (spaces, tabs, newlines) removed. |

---

### Examples

```
let csv = "a,b,c";
let parts = csv.split(",");
print len(parts);       // 3
print parts[0];          // a
print parts[2];          // c

print "hello world".indexOf("world");  // 6
print "hello world".indexOf("xyz");    // -1

print "hello world".replace("world", "there");  // hello there

print "hello".startsWith("hel");   // true
print "hello".endsWith("xyz");     // false

print "hello".slice(1, 3);         // el

print "Hello".toUpper();           // HELLO
print "Hello".toLower();           // hello

print "  hi  ".trim();             // hi
```

### Chaining

Method calls and property access can be chained:

```
let s = "  Hello, World!  ";
print s.trim().toLower();                // hello, world!
print "a-b-c".split("-")[1];             // b
print "hello".slice(0, 3).toUpper();     // HEL
```

### Interaction with hash maps

Hash-map dot access must continue to work exactly as before. The runtime must check the type of the object:

- If the object is a **string**, dispatch to the appropriate string property/method.
- If the object is a **hash map**, perform hash-map field lookup (existing behaviour).

```
let obj = {"name": "Alice"};
print obj.name;                   // Alice  (hash map access, unchanged)
print obj.name.length;            // 5      (string property on the result)
print obj.name.toUpper();         // ALICE  (string method on the result)
```
