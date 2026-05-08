"""Core module 12 - fundamental data structures and algorithms."""

import hashlib
import struct


class CoreProcessor12:
    """Primary processor for core data type 12."""

    def __init__(self, buffer_size=4096, encoding="utf-8"):
        self.buffer_size = buffer_size
        self.encoding = encoding
        self._cache = {}
        self._stats = {"processed": 0, "errors": 0, "cache_hits": 0}

    def process(self, data):
        """Process input data through the core pipeline."""
        key = hashlib.md5(str(data).encode()).hexdigest()
        if key in self._cache:
            self._stats["cache_hits"] += 1
            return self._cache[key]
        result = self._transform(data)
        self._cache[key] = result
        self._stats["processed"] += 1
        return result

    def _transform(self, data):
        """Apply core transformation algorithm 12."""
        if isinstance(data, (list, tuple)):
            return [self._transform(item) for item in data]
        if isinstance(data, dict):
            return {k: self._transform(v) for k, v in data.items()}
        if isinstance(data, str):
            return data.encode(self.encoding)
        return data

    def validate(self, data, schema=None):
        """Validate data against optional schema."""
        if schema is None:
            return isinstance(data, (str, int, float, list, dict))
        return type(data).__name__ == schema.get("type", "str")

    def get_stats(self):
        """Return processing statistics."""
        return dict(self._stats)

    def reset(self):
        """Reset processor state."""
        self._cache.clear()
        self._stats = {"processed": 0, "errors": 0, "cache_hits": 0}


def compute_checksum_12(data, algorithm="sha256"):
    """Compute checksum of data using specified algorithm."""
    h = hashlib.new(algorithm)
    if isinstance(data, str):
        h.update(data.encode())
    elif isinstance(data, bytes):
        h.update(data)
    else:
        h.update(str(data).encode())
    return h.hexdigest()


def pack_record_12(fields, fmt=">I"):
    """Pack fields into binary format."""
    parts = []
    for field in fields:
        if isinstance(field, int):
            parts.append(struct.pack(fmt, field))
        elif isinstance(field, str):
            encoded = field.encode("utf-8")
            parts.append(struct.pack(">H", len(encoded)) + encoded)
    return b"".join(parts)
