"""
CLI: Command-line interface for the LSM-tree storage engine.
Provides basic interactive commands for testing.
"""

import sys
import os
import json

from lsmtree.engine import LSMTree


def main():
    """Run the LSM-tree CLI."""
    data_dir = os.environ.get("LSM_DATA_DIR", "/app/data")
    output_dir = os.environ.get("LSM_OUTPUT_DIR", "/app/output")
    os.makedirs(output_dir, exist_ok=True)

    memtable_size = int(os.environ.get("LSM_MEMTABLE_SIZE", "1000"))

    engine = LSMTree(data_dir=data_dir, memtable_size=memtable_size)

    if len(sys.argv) > 1:
        # Non-interactive mode: process commands from argv
        cmd = sys.argv[1].lower()

        if cmd == "put" and len(sys.argv) >= 4:
            engine.put(sys.argv[2], sys.argv[3])
            print(f"OK: put {sys.argv[2]}={sys.argv[3]}")

        elif cmd == "get" and len(sys.argv) >= 3:
            value = engine.get(sys.argv[2])
            if value is not None:
                print(f"{sys.argv[2]}={value}")
            else:
                print(f"NOT_FOUND: {sys.argv[2]}")

        elif cmd == "delete" and len(sys.argv) >= 3:
            engine.delete(sys.argv[2])
            print(f"OK: deleted {sys.argv[2]}")

        elif cmd == "flush":
            engine.flush()
            print("OK: memtable flushed")

        elif cmd == "stats":
            try:
                stats = engine.get_statistics()
                print(json.dumps(stats, indent=2))
            except NotImplementedError as e:
                print(f"ERROR: {e}")

        elif cmd == "scan" and len(sys.argv) >= 4:
            try:
                results = engine.range_scan(sys.argv[2], sys.argv[3])
                for k, v in results:
                    print(f"{k}={v}")
            except NotImplementedError as e:
                print(f"ERROR: {e}")

        elif cmd == "batch" and len(sys.argv) >= 3:
            # Read batch file
            batch_file = sys.argv[2]
            try:
                with open(batch_file, 'r') as f:
                    operations = json.load(f)
                engine.batch_write(operations)
                print(f"OK: batch of {len(operations)} operations applied")
            except NotImplementedError as e:
                print(f"ERROR: {e}")
            except Exception as e:
                print(f"ERROR: {e}")

        elif cmd == "recover":
            try:
                count = engine.recover()
                print(f"OK: recovered {count} entries")
            except NotImplementedError as e:
                print(f"ERROR: {e}")

        elif cmd == "info":
            print(f"Data directory: {data_dir}")
            print(f"Memtable size: {engine.memtable.size()}")
            for level, ssts in sorted(engine.sstables.items()):
                print(f"Level {level}: {len(ssts)} SSTables")

        else:
            print(f"Unknown command: {cmd}")
            print("Usage: python3 -m lsmtree.cli <command> [args...]")
            print("Commands: put, get, delete, flush, stats, scan, batch, recover, info")
            sys.exit(1)

        engine.close()
    else:
        # Interactive mode
        print("LSM-Tree Storage Engine v0.5.0")
        print("Type 'help' for available commands, 'quit' to exit.")
        while True:
            try:
                line = input("lsm> ").strip()
            except (EOFError, KeyboardInterrupt):
                break

            if not line:
                continue

            parts = line.split(maxsplit=2)
            cmd = parts[0].lower()

            if cmd == "quit" or cmd == "exit":
                break
            elif cmd == "help":
                print("Commands:")
                print("  put <key> <value>  - Insert/update a key-value pair")
                print("  get <key>          - Look up a key")
                print("  delete <key>       - Delete a key")
                print("  flush              - Flush memtable to disk")
                print("  info               - Show engine status")
                print("  quit               - Exit")
            elif cmd == "put" and len(parts) >= 3:
                engine.put(parts[1], parts[2])
                print("OK")
            elif cmd == "get" and len(parts) >= 2:
                value = engine.get(parts[1])
                if value is not None:
                    print(value)
                else:
                    print("NOT_FOUND")
            elif cmd == "delete" and len(parts) >= 2:
                engine.delete(parts[1])
                print("OK")
            elif cmd == "flush":
                engine.flush()
                print("OK: flushed")
            elif cmd == "info":
                print(f"Memtable: {engine.memtable.size()} entries")
                for level, ssts in sorted(engine.sstables.items()):
                    print(f"Level {level}: {len(ssts)} SSTables")
            else:
                print(f"Unknown command or missing args: {line}")

        engine.close()
        print("Goodbye.")


if __name__ == "__main__":
    main()
