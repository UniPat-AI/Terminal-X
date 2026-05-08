"""Page Manager for disk-backed B-tree storage.

Manages a flat file of fixed-size 4096-byte pages.
Page 0 is the metadata page (stores root page_id, order, etc.).
"""

import os
import struct

PAGE_SIZE = 4096
META_PAGE_ID = 0

# Metadata page layout:
# offset 0:  root_page_id (4 bytes, unsigned int)
# offset 4:  order (4 bytes, unsigned int)
# offset 8:  num_pages (4 bytes, unsigned int)
# offset 12: next_free (4 bytes, unsigned int, 0 = no free pages)
META_FORMAT = '<III I'
META_SIZE = struct.calcsize(META_FORMAT)


class PageManager:
    """Manages reading/writing fixed-size pages to a file."""

    def __init__(self, filepath, order=64):
        self._filepath = filepath
        self._order = order
        self._cache = {}
        self._free_list = []
        self._num_pages = 0
        self._root_page_id = None
        self._dirty = set()

        if os.path.exists(filepath) and os.path.getsize(filepath) > 0:
            self._load_metadata()
        else:
            # Initialize new file with metadata page
            self._num_pages = 1  # metadata page
            self._root_page_id = 0  # no root yet
            self._save_metadata()

    def _load_metadata(self):
        """Load metadata from page 0."""
        with open(self._filepath, 'rb') as f:
            data = f.read(PAGE_SIZE)
        if len(data) < META_SIZE:
            raise ValueError("Corrupt metadata page")
        root_pid, order, num_pages, next_free = struct.unpack(META_FORMAT, data[:META_SIZE])
        self._root_page_id = root_pid
        self._order = order
        self._num_pages = num_pages
        # Rebuild free list from chain
        self._free_list = []
        if next_free != 0:
            self._rebuild_free_list(next_free)

    def _rebuild_free_list(self, start_page):
        """Rebuild free list from the chain stored in free pages."""
        visited = set()
        current = start_page
        while current != 0 and current not in visited:
            visited.add(current)
            self._free_list.append(current)
            with open(self._filepath, 'rb') as f:
                f.seek(current * PAGE_SIZE)
                page_data = f.read(4)
                if len(page_data) < 4:
                    break
                current = struct.unpack('<I', page_data)[0]

    def _save_metadata(self):
        """Write metadata to page 0."""
        next_free = self._free_list[0] if self._free_list else 0
        meta = struct.pack(META_FORMAT, self._root_page_id or 0,
                           self._order, self._num_pages, next_free)
        page = meta + b'\x00' * (PAGE_SIZE - len(meta))
        self._write_raw_page(META_PAGE_ID, page)

    def _write_raw_page(self, page_id, data):
        """Write raw bytes to a page."""
        assert len(data) == PAGE_SIZE
        mode = 'r+b' if os.path.exists(self._filepath) else 'wb'
        with open(self._filepath, mode) as f:
            f.seek(page_id * PAGE_SIZE)
            f.write(data)
            # Pad file if needed
            file_end = (self._num_pages) * PAGE_SIZE
            current_pos = f.tell()
            if current_pos < file_end:
                pass  # File might be shorter, that's ok for now

    def _read_raw_page(self, page_id):
        """Read raw bytes from a page."""
        with open(self._filepath, 'rb') as f:
            f.seek(page_id * PAGE_SIZE)
            data = f.read(PAGE_SIZE)
        if len(data) < PAGE_SIZE:
            data = data + b'\x00' * (PAGE_SIZE - len(data))
        return data

    def allocate_page(self):
        """Allocate a new page. Reuse from free list if available."""
        if self._free_list:
            page_id = self._free_list.pop(0)
            return page_id
        # Allocate new page at end
        page_id = self._num_pages
        self._num_pages += 1
        # Write empty page
        empty = b'\x00' * PAGE_SIZE
        self._write_raw_page(page_id, empty)
        self._save_metadata()
        return page_id

    def free_page(self, page_id):
        """Mark a page as free for reuse."""
        if page_id == META_PAGE_ID:
            raise ValueError("Cannot free metadata page")
        # BUG-007: Marks page but does NOT add to free_list
        # The bitmap/flag is set, but _free_list is not updated
        # So allocate_page never sees this freed page
        if page_id in self._cache:
            del self._cache[page_id]
        if page_id in self._dirty:
            self._dirty.discard(page_id)
        # Write a "free" marker to the page (next pointer in chain)
        next_free = self._free_list[0] if self._free_list else 0
        free_data = struct.pack('<I', next_free) + b'\x00' * (PAGE_SIZE - 4)
        self._write_raw_page(page_id, free_data)
        self._save_metadata()

    def read_page(self, page_id):
        """Read a page and return raw data."""
        if page_id in self._cache:
            return self._cache[page_id]
        data = self._read_raw_page(page_id)
        self._cache[page_id] = data
        return data

    def write_page(self, page_id, data):
        """Write data to a page."""
        if len(data) > PAGE_SIZE:
            raise ValueError(f"Data too large for page: {len(data)} > {PAGE_SIZE}")
        if len(data) < PAGE_SIZE:
            data = data + b'\x00' * (PAGE_SIZE - len(data))
        self._cache[page_id] = data
        self._dirty.add(page_id)

    def flush(self):
        """Flush all dirty pages to disk."""
        for page_id in self._dirty:
            if page_id in self._cache:
                self._write_raw_page(page_id, self._cache[page_id])
        self._dirty.clear()
        self._save_metadata()

    @property
    def root_page_id(self):
        return self._root_page_id

    @root_page_id.setter
    def root_page_id(self, value):
        self._root_page_id = value
        self._save_metadata()

    @property
    def order(self):
        return self._order

    @property
    def num_pages(self):
        return self._num_pages

    @property
    def free_pages(self):
        return len(self._free_list)

    def get_file_size(self):
        """Return the size of the data file."""
        if os.path.exists(self._filepath):
            return os.path.getsize(self._filepath)
        return 0
