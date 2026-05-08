# C++17 Thread Pool Library Encapsulation and Lightweight Edition Roadmap

## Overview

This library provides a fast, lightweight, and easy-to-use C++17 thread pool contained in a single header file. It includes helper classes for managing collections of futures, synchronized output streams, range-based loop parallelization, and timing utilities. Its development is guided by principles of compactness, portability, ease of use, and performance.

---

## Goals

Our primary goal in this release is to improve encapsulation throughout the public API. Several internal data members are currently exposed as public fields, which limits our ability to evolve the implementation safely. We plan to make these fields private and provide well-defined accessor and mutator methods in their place. Specifically, the thread pool's pause control and the multi-future's underlying storage both need to be hidden behind proper interfaces.

A secondary but important goal is to fix an ODR (One Definition Rule) violation in the stream manipulator objects. The current global-scope definitions cause linker errors when the header is included in multiple translation units, and we plan to relocate them as inline static members of the appropriate class.

Finally, we plan to introduce a stand-alone lightweight edition of the thread pool in a separate header file. Many users only need the core task submission and waiting functionality, without helper classes like `multi_future`, `blocks`, `synced_stream`, or `timer`. The lightweight edition will provide a minimal class with only the five most essential member functions, in a header that is completely independent from the full version.

The following capabilities are planned for this release:

- **Target 1: Thread Pool Pause Encapsulation** — Replace the public `paused` flag with proper accessor/mutator methods
- **Target 2: Multi-Future Encapsulation** — Hide the internal futures vector and provide indexed access, append, and size query methods
- **Target 3: Synced Stream Static Manipulators** — Relocate stream flushing manipulators from global scope to static class members
- **Target 4: Lightweight Thread Pool** — Introduce an independent minimal thread pool header with only core functionality

---

## Target 1: Thread Pool Pause Encapsulation

The `BS::thread_pool` class currently exposes its pause state as a public `std::atomic<bool>` member variable named `paused`. Users directly set `pool.paused = true` to pause and `pool.paused = false` to unpause. This prevents the library from implementing more sophisticated pausing mechanisms in the future and breaks encapsulation.

We want to make `paused` a private member and provide three public methods to control and query the pause state. After this change, users will call `pool.pause()` to pause, `pool.unpause()` to resume, and `pool.is_paused()` to check the current state.

### Requirements

1. **Pause control methods on `BS::thread_pool`**: Add three new public member functions:
   - `pause()` — sets the internal paused flag to `true`. Workers temporarily stop retrieving new tasks from the queue, although any tasks already executing continue to run until finished. Returns `void`.
   - `unpause()` — sets the internal paused flag to `false`. Workers resume retrieving new tasks from the queue. Returns `void`.
   - `is_paused()` — returns `bool` indicating whether the pool is currently paused. Should be marked `[[nodiscard]]` and `const`.

2. **Private encapsulation**: The `paused` member variable must be moved from the public section to the private section of the class. Direct access via `pool.paused` must no longer compile.

3. **Behavioral consistency**: All existing behavior that depends on the pause state (e.g., `wait_for_tasks()` only waiting for running tasks when paused, the destructor note about paused tasks never executing) must continue to work identically through the new methods.

---

## Target 2: Multi-Future Encapsulation

The `BS::multi_future<T>` template class currently exposes its underlying storage as a public member `std::vector<std::future<T>> f`. Users and internal code (like `parallelize_loop()`) directly access `mf.f[i]` and `mf.f.push_back(...)`. This breaks encapsulation and ties the API to a specific storage implementation.

We want to make the internal storage private and provide three public methods that cover the needed access patterns: indexed access, appending, and size querying. All internal code that currently accesses the storage directly must be updated to use the new public interface.

### Requirements

1. **New public methods on `BS::multi_future<T>`**:
   - `operator[](size_t i)` — returns a reference (`std::future<T>&`) to the future at index `i`. Should be marked `[[nodiscard]]`.
   - `push_back(std::future<T> future)` — appends the given future to the internal storage. Returns `void`.
   - `size()` — returns `size_t` indicating the number of futures currently stored. Should be marked `[[nodiscard]]` and `const`.

2. **Private encapsulation**: The internal storage vector must be moved to the private section. Direct access via `mf.f` must no longer compile.

3. **Internal usage update**: Any internal methods of `BS::thread_pool` (such as `parallelize_loop()`) that currently access the storage member directly must be updated to use the new public interface (`operator[]`, `push_back()`, etc.) instead.

4. **Existing methods preserved**: The existing `get()` and `wait()` methods must continue to work correctly with the privatized storage.

---

## Target 3: Synced Stream Static Manipulators

In the current version, explicit casts of `std::endl` and `std::flush` are defined as global variables in the `BS` namespace (`BS::endl` and `BS::flush`). These enable users to pass flushing manipulators to `BS::synced_stream::print()` and `BS::synced_stream::println()`. However, since these are non-inline global variables defined in a header file, including the header in two different translation units causes ODR violations and linker errors.

We plan to remove these global variables and instead define them as `inline static` member references of `BS::synced_stream`. This fixes the ODR issue and makes the code better organized — the manipulators logically belong to the stream class.

### Requirements

1. **Remove global manipulators**: The `BS::endl` and `BS::flush` global variables (the explicit casts of `std::endl` and `std::flush` at namespace scope) must be removed entirely.

2. **Add static member manipulators to `BS::synced_stream`**: Define two `inline static` member references in the public section of `BS::synced_stream`:
   - `BS::synced_stream::endl` — an `inline static` reference to the explicit cast of `std::endl`, typed as `std::ostream& (&)(std::ostream&)`.
   - `BS::synced_stream::flush` — an `inline static` reference to the explicit cast of `std::flush`, typed as `std::ostream& (&)(std::ostream&)`.

3. **Usage migration**: Any code using `BS::endl` or `BS::flush` should now use `BS::synced_stream::endl` or `BS::synced_stream::flush` respectively. These can be passed to `synced_stream::print()` and `synced_stream::println()` just as before.

---

## Target 4: Lightweight Thread Pool

The full library has grown to include many helper classes (`multi_future`, `blocks`, `synced_stream`, `timer`) totaling around 340 lines of code. Many users only need the core thread pool functionality without these extras. We plan to create a completely stand-alone lightweight edition in a separate header file `BS_thread_pool_light.hpp`, containing approximately half the code of the full version.

The lightweight edition provides a single class `BS::thread_pool_light` with only the five most essential member functions. It does not include `multi_future`, `blocks`, `synced_stream`, `timer`, pausing, resetting thread count, or task count queries. Each header file (full and light) is 100% stand-alone — users include only the one they need.

### Requirements

1. **New header file**: Create `BS_thread_pool_light.hpp` as a completely self-contained, stand-alone header (using `#pragma once`). It must not include or depend on `BS_thread_pool.hpp`.

2. **`BS::thread_pool_light` class** (in namespace `BS`): A minimal thread pool class marked `[[nodiscard]]`, with the following public interface:
   - **Constructor**: `thread_pool_light(concurrency_t thread_count_ = 0)` — creates the pool with the given number of threads. If `thread_count_` is 0 (or not provided), uses `std::thread::hardware_concurrency()`. If that also returns 0, defaults to 1 thread.
   - **Destructor**: Waits for all tasks to complete, then destroys all threads.
   - `get_thread_count()` — returns `concurrency_t` (the number of threads). Marked `[[nodiscard]]` and `const`.
   - `push_loop(first_index, index_after_last, loop, num_blocks = 0)` — splits the range `[first_index, index_after_last)` into blocks and submits each block as a task. If `num_blocks` is 0, defaults to the thread count. If `index_after_last < first_index`, the indices are swapped. Template parameters `T1` and `T2` for the index types, with a common type `T` deduced automatically. Also provide a convenience overload `push_loop(index_after_last, loop, num_blocks = 0)` where the first index is implicitly 0.
   - `push_task(task, args...)` — pushes a callable with optional arguments into the task queue. Does not return a future. Supports passing member functions (with object pointer as first argument) as well as lambdas and free functions.
   - `submit(task, args...)` — submits a callable with optional arguments and returns `std::future<R>` where `R` is the return type of the callable. Marked `[[nodiscard]]`. Exceptions thrown by the task are captured in the future and rethrown as-is when `future::get()` is called (i.e., the original exception type and message are preserved).
   - `wait_for_tasks()` — blocks until all tasks (both queued and running) are complete.

3. **`BS::concurrency_t` type alias**: The light header must also define `BS::concurrency_t` as `std::invoke_result_t<decltype(std::thread::hardware_concurrency)>` in the `BS` namespace.

4. **No pausing, no resetting, no task counting**: The light pool does not support `pause()`/`unpause()`/`is_paused()`, `reset()`, `get_tasks_total()`/`get_tasks_running()`/`get_tasks_queued()`, or any of the helper classes from the full version.

5. **Thread safety**: The thread pool must be safe to use from multiple threads concurrently. Task submission and retrieval must be properly synchronized.

---

## Completion Criteria

- `BS::thread_pool` pause state is private, controllable only via `pause()`, `unpause()`, `is_paused()`
- `BS::multi_future<T>` storage is private, accessible only via `operator[]`, `push_back()`, `size()`
- `BS::synced_stream::endl` and `BS::synced_stream::flush` are inline static members; no global `BS::endl`/`BS::flush` exist
- `BS_thread_pool_light.hpp` is a stand-alone header providing `BS::thread_pool_light` with the five documented methods
- All existing functionality in `BS_thread_pool.hpp` remains backward-compatible (aside from the intentionally removed public fields and global variables)
