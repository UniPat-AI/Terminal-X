# numsim - Numerical Simulation Toolkit

A C library and command-line tool for solving linear systems arising from
scientific and engineering applications.

## Building

```
make
```

## Usage

```
./numsim dense-solve <matrix_file> <rhs_file> [output_file]
```

### File Formats

**Dense matrix** (text):
```
rows cols
a00 a01 ...
a10 a11 ...
```

**Vector** (text):
```
n
v0
v1
...
```

## Architecture

- `include/` - Public headers
- `src/` - Implementation
  - `dense.c` - Dense matrix operations, LU solver
  - `vector.c` - Vector arithmetic (dot, axpy, norm, ...)
  - `io.c` - File I/O for matrices and vectors
  - `main.c` - CLI entry point

## License

MIT
