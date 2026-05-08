# C++17 Thread Pool Library Enhancement Roadmap

## Overview

This is a header-only C++17 thread pool library designed for high-performance scientific computing. It provides a lightweight thread pool with task submission, parallel loop execution, and synchronized I/O utilities. The library is evolving toward richer loop parallelization primitives and more flexible task submission semantics.

---

## Goals

Our primary goal for this release is to strengthen the loop parallelization subsystem. We plan to introduce a public `blocks` helper class that encapsulates the range-splitting algorithm, and then build a new fire-and-forget `push_loop()` method on top of it. Both `push_loop()` and the existing `parallelize_loop()` will gain convenience overloads for the common case where the loop starts at index zero. Because `blocks` is the foundation that the loop methods depend on, it should be tackled first.

In parallel, we plan to modernize the task submission interface. `push_task()` and `submit()` currently accept tasks by const reference, which prevents submitting class member functions directly. By switching to universal references with perfect forwarding, we can support member function pointers natively — eliminating the need for users to wrap them in lambdas.

Finally, several smaller improvements to the helper classes are ready to land: explicit stream-manipulator objects to work around a template-deduction limitation in `synced_stream`, perfect forwarding in the `print()`/`println()` methods, and a fix so that `multi_future<void>::get()` correctly rethrows stored exceptions.

The following capabilities are planned for this release:

- **Target 1: Range Block Splitter** — A public utility class to divide an index range into evenly-sized blocks
- **Target 2: Fire-and-Forget Loop Parallelization** — A new `push_loop()` method and zero-start overloads for both loop functions
- **Target 3: Member Function Task Submission** — Perfect forwarding in `push_task()` and `submit()` to support member function pointers
- **Target 4: Stream Manipulator Helpers and Void Future Fix** — Explicit `endl`/`flush` objects, forwarding in `print()`/`println()`, and exception propagation for void multi-futures

---

## Target 1: Range Block Splitter

When parallelizing a loop, the pool must divide the index range `[first, last)` into a requested number of blocks. Currently this logic lives inline inside `parallelize_loop()`. Extracting it into a standalone, publicly accessible helper class lets both the pool and advanced users share the same splitting algorithm without reimplementing it.

A user constructing `blocks(0, 100, 4)` should be able to query `start(2)` and `end(2)` to learn the bounds of the third block, and `get_num_blocks()` / `get_total_size()` for summary information.

### Requirements

1. **`BS::blocks` template class** — declared in the `BS` namespace in the main header file, with three template parameters `T1`, `T2`, and `T = std::common_type_t<T1, T2>`. The class should carry the `[[nodiscard]]` attribute.
   - **Constructor** `blocks(T1 first_index, T2 index_after_last, size_t num_blocks)`:
     - Index arguments are promoted to the common type `T`.
     - If `index_after_last < first_index`, the range is treated as if the two were swapped.
     - If more blocks are requested than there are indices in the range, the actual number of blocks is reduced so that each block contains at least one index.
   - **`T start(size_t i) const`** — returns the first index of block `i`. Marked `[[nodiscard]]`.
   - **`T end(size_t i) const`** — returns one past the last index of block `i`. For the final block, this equals `index_after_last`. The range is divided into approximately equal-sized blocks, with the last block absorbing any remainder from uneven division. Marked `[[nodiscard]]`.
   - **`size_t get_num_blocks() const`** — returns the actual number of blocks (may differ from the requested count). Marked `[[nodiscard]]`.
   - **`size_t get_total_size() const`** — returns the total number of indices in the range. Marked `[[nodiscard]]`.

---

## Target 2: Fire-and-Forget Loop Parallelization

`parallelize_loop()` returns a `multi_future` so the caller can wait for completion or collect return values. In performance-critical paths where the loop body returns `void`, creating futures for every block is unnecessary overhead. A new `push_loop()` method should provide the same splitting behavior without creating futures — the caller is responsible for calling `wait_for_tasks()` afterward.

Both `push_loop()` and `parallelize_loop()` should also gain a convenience overload where the first index is omitted and implicitly zero, since looping from 0 is by far the most common case.

A typical usage: `pool.push_loop(1000, [](size_t start, size_t end) { for (size_t i = start; i < end; ++i) process(i); }); pool.wait_for_tasks();`

### Requirements

1. **`push_loop(T1 first_index, T2 index_after_last, F&& loop, size_t num_blocks = 0)`** — a `void` member function template of `thread_pool`.
   - Template parameters: `F` (loop function type), `T1`, `T2` (index types), `T = std::common_type_t<T1, T2>`.
   - Splits the range into blocks, each submitted as an independent task. If `num_blocks` is 0, defaults to the pool's thread count. Empty ranges produce no tasks.
   - Does **not** return a future — the caller must use `wait_for_tasks()`.

2. **`push_loop(T index_after_last, F&& loop, size_t num_blocks = 0)`** — zero-start overload that delegates to the full version with `first_index = 0`.

3. **`parallelize_loop(T index_after_last, F&& loop, size_t num_blocks = 0)`** — zero-start overload of the existing `parallelize_loop` that delegates to the full version with `first_index = 0`. Returns `multi_future<R>`. Marked `[[nodiscard]]`.

4. **Existing `parallelize_loop()` update** — the existing `parallelize_loop(first, last, loop, num_blocks)` should accept the loop via forwarding reference (`F&&`). Its range-splitting behavior should be consistent with `push_loop()`.

---

## Target 3: Member Function Task Submission

Currently, `push_task()` and `submit()` accept the task and its arguments by const reference. This makes it impossible to submit a class member function directly — users must wrap it in a lambda. By switching to universal references (`F&&`, `A&&...`), member functions can be submitted with the syntax `push_task(&MyClass::method, &obj, args...)` or `submit(&MyClass::method, &obj, args...)`.

For example, given a class with a method `void set_value(int v)`, a user should be able to write `pool.push_task(&MyClass::set_value, &instance, 42)` and `pool.submit(&MyClass::set_value, &instance, 42).wait()`.

### Requirements

1. **`push_task(F&& task, A&&... args)`** — change the signature from `const F&` / `const A&...` to universal references (`F&&`, `A&&...`).
   - Must support callables of any type: lambdas, function pointers, and member function pointers (with the object pointer as the first argument).

2. **`submit(F&& task, A&&... args)`** — same signature change to universal references.
   - Must support the same callable types as `push_task()`, including member function pointers.
   - Returns `std::future<R>` where `R` is the return type of invoking the task with the given arguments.

---

## Target 4: Stream Manipulator Helpers and Void Future Fix

The `synced_stream` class's `print()` and `println()` methods currently accept arguments by const reference, which prevents passing rvalue temporaries efficiently. Switching to perfect forwarding is a straightforward improvement.

A more subtle issue is that `std::endl` and `std::flush` are overloaded function templates. Passing them directly to `print()` fails because the compiler cannot deduce which specialization to use. The solution is to provide two namespace-level objects, `BS::endl` and `BS::flush`, that are explicit reference casts to the `std::ostream&` specializations of these manipulators.

Separately, `multi_future<T>::get()` currently only works when `T` is non-void. When `T` is `void`, calling `.get()` on each future should still rethrow any stored exception, but the method should return `void` rather than `std::vector<void>` (which is not valid C++).

### Requirements

1. **`BS::endl` and `BS::flush`** — two namespace-scope objects in `BS`, each of type `std::ostream& (&)(std::ostream&)`, referring to the `std::ostream&`-specialization of `std::endl` and `std::flush` respectively so that they can be passed directly to `synced_stream::print()` without template-deduction ambiguity.

2. **`synced_stream::print(T&&... items)`** — change parameter pack from `const T&...` to `T&&...`. Arguments should be perfectly forwarded.

3. **`synced_stream::println(T&&... items)`** — same forwarding change. Appends a newline character after the forwarded items.

4. **`multi_future<T>::get()`** — change the return type to `std::conditional_t<std::is_void_v<T>, void, std::vector<T>>`.
   - When `T` is `void`: rethrows any exception stored in the futures, then returns `void`.
   - When `T` is non-void: behaves as before, returning `std::vector<T>`.

---

## Completion Criteria

- All new classes and functions are declared in the `BS` namespace in the main header file
- `BS::blocks`, `push_loop()`, and the zero-start `parallelize_loop()` overload are fully functional
- `push_task()` and `submit()` accept member function pointers via universal references
- `BS::endl` and `BS::flush` can be passed to `synced_stream::print()` and `println()`
- `multi_future<void>::get()` correctly rethrows exceptions
- Existing APIs remain backward-compatible
