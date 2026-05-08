"""Binary serialization for B-tree nodes.

Page format (4096 bytes, little-endian):
  Header (16 bytes):
    - is_leaf:   1 byte (0 or 1)
    - num_keys:  2 bytes (BUG-008: signed 'h' instead of unsigned 'H')
    - next_leaf: 4 bytes (page_id, 0 if none)
    - page_id:   4 bytes
    - reserved:  5 bytes

  Key-Value section (leaf nodes):
    For each key:
      - key_len:   2 bytes (unsigned short)
      - key_data:  key_len bytes (UTF-8 encoded string of the key)
      - val_len:   2 bytes (unsigned short)
      - val_data:  val_len bytes (UTF-8 encoded string of the value)

  Key-Children section (internal nodes):
    For each key:
      - key_len:   2 bytes (unsigned short)
      - key_data:  key_len bytes
    For each child (BUG-004: writes len(keys) instead of len(keys)+1):
      - child_page_id: 4 bytes (unsigned int)
"""

import struct
from .node import BTreeNode

HEADER_FORMAT = '<b h I I 5s'  # BUG-008: 'h' is signed short
HEADER_SIZE = struct.calcsize(HEADER_FORMAT)
PAGE_SIZE = 4096


def serialize_node(node):
    """Serialize a BTreeNode to a binary page (4096 bytes)."""
    buf = bytearray(PAGE_SIZE)

    # Pack header
    # BUG-008: num_keys packed as signed short ('h') — wraps at 32768
    next_leaf = node.next_leaf if node.next_leaf is not None else 0
    header = struct.pack(HEADER_FORMAT,
                         1 if node.is_leaf else 0,
                         len(node.keys),  # BUG-008: signed, wraps negative at 32768
                         next_leaf,
                         node.page_id or 0,
                         b'\x00' * 5)
    buf[:HEADER_SIZE] = header
    offset = HEADER_SIZE

    if node.is_leaf:
        # Write key-value pairs
        for i, key in enumerate(node.keys):
            key_bytes = str(key).encode('utf-8')
            val = node.values[i] if i < len(node.values) else ''
            val_bytes = str(val).encode('utf-8')

            struct.pack_into('<H', buf, offset, len(key_bytes))
            offset += 2
            buf[offset:offset + len(key_bytes)] = key_bytes
            offset += len(key_bytes)

            struct.pack_into('<H', buf, offset, len(val_bytes))
            offset += 2
            buf[offset:offset + len(val_bytes)] = val_bytes
            offset += len(val_bytes)
    else:
        # Write keys
        for key in node.keys:
            key_bytes = str(key).encode('utf-8')
            struct.pack_into('<H', buf, offset, len(key_bytes))
            offset += 2
            buf[offset:offset + len(key_bytes)] = key_bytes
            offset += len(key_bytes)

        # Write children page IDs
        # BUG-004: Should write len(keys)+1 children, but only writes len(keys)
        for i in range(len(node.keys)):  
            child_pid = node.children[i] if i < len(node.children) else 0
            struct.pack_into('<I', buf, offset, child_pid)
            offset += 4

    return bytes(buf)


def deserialize_node(data, page_id=None):
    """Deserialize binary page data into a BTreeNode."""
    if len(data) < HEADER_SIZE:
        raise ValueError("Page data too short")

    is_leaf_byte, num_keys, next_leaf, stored_page_id, _ = struct.unpack(
        HEADER_FORMAT, data[:HEADER_SIZE])

    # BUG-008: num_keys is signed, so values >= 32768 appear as negative
    if num_keys < 0:
        raise ValueError(f"Invalid num_keys: {num_keys}")

    node = BTreeNode(is_leaf=bool(is_leaf_byte),
                     page_id=page_id if page_id is not None else stored_page_id)
    node.next_leaf = next_leaf if next_leaf != 0 else None

    offset = HEADER_SIZE

    if node.is_leaf:
        for _ in range(num_keys):
            if offset + 2 > len(data):
                break
            key_len = struct.unpack_from('<H', data, offset)[0]
            offset += 2
            key_str = data[offset:offset + key_len].decode('utf-8')
            offset += key_len

            if offset + 2 > len(data):
                break
            val_len = struct.unpack_from('<H', data, offset)[0]
            offset += 2
            val_str = data[offset:offset + val_len].decode('utf-8')
            offset += val_len

            # Try to convert key to int
            try:
                node.keys.append(int(key_str))
            except ValueError:
                node.keys.append(key_str)
            node.values.append(val_str)
    else:
        # Read keys
        for _ in range(num_keys):
            if offset + 2 > len(data):
                break
            key_len = struct.unpack_from('<H', data, offset)[0]
            offset += 2
            key_str = data[offset:offset + key_len].decode('utf-8')
            offset += key_len
            try:
                node.keys.append(int(key_str))
            except ValueError:
                node.keys.append(key_str)

        # Read children — BUG-004: only reads num_keys children (missing trailing)
        for _ in range(num_keys):  
            if offset + 4 > len(data):
                break
            child_pid = struct.unpack_from('<I', data, offset)[0]
            offset += 4
            node.children.append(child_pid)

    return node
