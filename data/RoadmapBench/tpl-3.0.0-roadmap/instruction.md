# High-Performance C++ Thread Pool Library Development Roadmap

## Overview

This library provides a lightweight, header-only C++17 thread pool for high-performance scientific computing. It offers automatic task queuing, future-based result retrieval, and loop parallelization, all without external dependencies beyond the C++ standard library.

---

## Goals

We plan to modernize the library's public API by introducing a proper namespace, reorganizing how futures are managed, and improving the internal waiting mechanism. The central theme of this release is **structured concurrency**: every parallel operation should return a handle that the caller can use to wait on or collect results from, rather than silently blocking.

The first step is moving all definitions into a dedicated namespace and renaming the header file to avoid conflicts with other libraries. This is a prerequisite for all subsequent work, as the new types we introduce (a future-aggregation class and a concurrency type alias) will live in this namespace.

Once the namespace is in place, we will introduce a `multi_future` helper class that wraps a vector of `std::future` objects and provides collective `wait()` and `get()` operations. This class is the building block for non-blocking loop parallelization: `parallelize_loop()` will return a `multi_future` instead of blocking internally. In parallel, we will unify the template specializations of `submit()` and `push_task()` and replace the sleep-based worker polling with efficient signaling for dramatically better idle performance.

The following capabilities are planned for this release:

- **Target 1: Namespace and API Reorganization** — Consolidate all definitions under a single namespace with a renamed header to avoid conflicts
- **Target 2: multi_future Helper Class** — Introduce a future-aggregation class for collective waiting and result collection
- **Target 3: Unified Task Submission and Efficient Waiting** — Merge template specializations and replace sleep-based polling with efficient signaling
- **Target 4: Non-blocking Loop Parallelization** — Make `parallelize_loop()` return a `multi_future` instead of blocking

---

## Target 1: Namespace and API Reorganization

The library currently defines all classes and types in the global namespace and uses a header name (`thread_pool.hpp`) that could conflict with other thread pool implementations. Users who integrate multiple libraries risk name collisions. We plan to move every public definition into a dedicated namespace and rename the header file to clearly identify it as belonging to this library.

After this change, users will include the library via `#include "BS_thread_pool.hpp"` and access the thread pool as `BS::thread_pool`, the synchronized stream as `BS::synced_stream`, and the timer as `BS::timer`.

### Requirements

1. **Header file rename**: The library header must be named `BS_thread_pool.hpp`. The old `thread_pool.hpp` file is no longer the entry point.

2. **`BS` namespace**: All public definitions — the thread pool class, the synchronized stream class, the timer class, and any new types or class templates — must reside in `namespace BS`.

3. **`BS::concurrency_t` type alias**: Introduce a type alias `concurrency_t` inside namespace `BS`, defined as the return type of `std::thread::hardware_concurrency()`. The thread pool's `get_thread_count()` method must return `BS::concurrency_t`.

4. **Version macro**: Define a preprocessor macro `BS_THREAD_POOL_VERSION` that expands to a string literal containing the version number and release date. The old `THREAD_POOL_VERSION` macro must not be defined.

5. **Explicit constructors**: The constructors of `BS::thread_pool`, `BS::synced_stream`, and `BS::multi_future` must be declared `explicit` to prevent implicit conversions.

---

## Target 2: multi_future Helper Class

When submitting multiple tasks, users currently have to manually manage a collection of individual `std::future` objects — storing them in a vector, iterating to wait, iterating again to collect results. There is no built-in way to treat a group of futures as a single unit.

We plan to introduce a class template `BS::multi_future<T>` that wraps a `std::vector<std::future<T>>` and provides collective operations. A typical use case: submit several tasks, store their futures in a `multi_future`, then call `.wait()` to block until all complete, or `.get()` to retrieve all return values at once as a `std::vector<T>`.

### Requirements

1. **Class template `BS::multi_future<T>`**: A class template parameterized on the future value type `T`, defined in namespace `BS` inside `BS_thread_pool.hpp`.

2. **Constructor**: `explicit multi_future(size_t num_futures = 0)` — creates the object with a pre-sized internal vector of futures. Default-constructed with 0 futures.

3. **Public member `f`**: A public data member `f` of type `std::vector<std::future<T>>` that stores the individual futures. Users can directly push futures into `f` or access them by index.

4. **`wait()` method**: A `const` method that calls `.wait()` on every future in `f`. After `wait()` returns, all associated tasks have completed.

5. **`get()` method** (for non-void `T`): Returns `std::vector<T>` containing the result of calling `.get()` on each future in `f`, in order. After `get()` returns, the futures are consumed.

6. **`submit()` return type for void callables**: For `multi_future<void>` to work correctly with `pool.submit()`, the `submit()` method for `void`-returning callables must now return `std::future<void>` (instead of the old `std::future<bool>`). This change is a prerequisite for collecting void futures into a `multi_future<void>`.

---

## Target 3: Unified Task Submission and Efficient Waiting

The task submission interface currently has separate template specializations: `submit()` has two overloads (one for functions with return values, one for void functions that returns `std::future<bool>`), and `push_task()` has two overloads (one for no-argument functions, one for functions with arguments). This increases code complexity without benefit. Additionally, the worker threads currently use a sleep-based polling loop (`sleep_duration` microseconds) to check for new tasks, which wastes CPU cycles when idle and introduces latency.

We plan to merge each pair of specializations into a single template and replace sleep-based polling with efficient signaling.

### Requirements

1. **Unified `submit()`**: A single `submit()` template that accepts any callable with zero or more arguments. For functions returning `void`, it returns `std::future<void>` (not `std::future<bool>` as before). For functions returning type `R`, it returns `std::future<R>`. The caller can call `.wait()` or `.get()` on the returned future.

2. **Unified `push_task()`**: A single `push_task()` template that accepts any callable with zero or more arguments. It pushes the task into the queue without returning a future.

3. **Removal of `sleep_duration`**: The public member `sleep_duration` must no longer exist on the thread pool class. Worker threads must not use sleep-based polling.

4. **Efficient task signaling**: Worker threads must wake up promptly when new tasks are available, without sleep-based polling. Pushing a task via `push_task()` or `submit()` must cause at least one idle worker to begin processing. The `wait_for_tasks()` method must block efficiently until all queued and running tasks have completed, without busy-waiting or polling in a loop.

---

## Target 4: Non-blocking Loop Parallelization

Currently, `parallelize_loop()` splits a range into blocks, submits each block as a task, and then **blocks internally** until all blocks finish. This means the calling thread cannot do any other work while the loop executes. Users have no way to start a parallelized loop and continue doing other things.

We plan to make `parallelize_loop()` non-blocking by having it return a `BS::multi_future` object. The caller is then responsible for deciding when to wait. For example, `pool.parallelize_loop(0, n, func).wait()` reproduces the old blocking behavior, while storing the returned `multi_future` allows overlapping the loop with other work.

### Requirements

1. **Return type**: `parallelize_loop()` must return `BS::multi_future<R>`, where `R` is the return type of the loop function. If the loop function returns `void`, it returns `BS::multi_future<void>`.

2. **Non-blocking**: `parallelize_loop()` must return immediately after submitting all blocks. It must not wait for the blocks to finish.

3. **Waiting via multi_future**: The caller can call `.wait()` on the returned `multi_future` to block until all blocks complete.

4. **Return value collection**: When the loop function returns a non-void value, the caller can call `.get()` on the returned `multi_future` to obtain a `std::vector<R>` with one element per block, in block order.

5. **Signature preservation**: The function signature remains `parallelize_loop(first_index, index_after_last, loop, num_blocks = 0)`. The first and last index arguments may be of different integer types; the common type is inferred automatically. If `num_blocks` is 0 (default), the number of threads in the pool is used. If `first_index == index_after_last`, an empty `multi_future` is returned. If `first_index > index_after_last`, the two arguments are swapped internally so the loop always iterates from the smaller to the larger value (e.g., `parallelize_loop(50, -50, f)` is equivalent to `parallelize_loop(-50, 50, f)`).

---

## Completion Criteria

- All classes, types, and templates are importable from `BS_thread_pool.hpp` under namespace `BS`
- `BS::multi_future<T>` supports collective `wait()` and `get()` operations
- `submit()` returns `std::future<void>` for void callables (not `std::future<bool>`)
- `sleep_duration` is removed; workers use condition variables
- `parallelize_loop()` is non-blocking and returns `BS::multi_future<R>`
- Existing public API methods (`get_tasks_queued`, `get_tasks_running`, `get_tasks_total`, `get_thread_count`, `reset`, `wait_for_tasks`, `paused`) remain functional
