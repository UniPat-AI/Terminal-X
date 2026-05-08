# Concurrent Thread Pool Library Development Roadmap

## Overview

This library is a header-only C++17/C++20/C++23 thread pool designed for high-performance parallel computing. It provides a single-header implementation with optional features (task priority, pool pausing, deadlock detection) controlled via a bitmask template parameter, along with a suite of parallelization utilities for loops, blocks, and sequences.

---

## Goals

Our primary goal for this release is to introduce **bulk task submission** — a pair of new member functions (`detach_bulk` and `submit_bulk`) that enqueue multiple tasks under a single mutex lock/unlock cycle, dramatically reducing synchronization overhead when submitting large batches of work. Currently, submitting N tasks requires N individual `detach_task`/`submit_task` calls, each acquiring and releasing the queue mutex independently.

To support this efficiently, we plan to replace the existing `function_t` type alias (which wraps `std::function` in C++17) with a proper **move-only callable wrapper** (`move_only_function`). This polyfill for `std::move_only_function` avoids the overhead of `std::shared_ptr` in task management and enables clean move semantics throughout the task pipeline.

In parallel, we will improve the **type safety of the feature flags system** by converting the `tp` enumeration from a plain `enum` to an `enum class` with explicitly defined bitwise operators. We will also fix a **clock type bug** in `multi_future::wait_until` that prevents it from working with arbitrary clock types.

The following capabilities are planned for this release:

- **Target 1: Bulk Task Submission** — Submit multiple tasks with a single lock acquisition for improved throughput
- **Target 2: Move-Only Callable Wrapper** — Type-erased, move-only function wrapper replacing `std::function`-based task storage
- **Target 3: Type-Safe Feature Flags** — Convert `tp` to `enum class` with proper bitwise operator support
- **Target 4: `multi_future::wait_until` Clock Fix** — Use the correct clock type in timeout comparisons

---

## Target 1: Bulk Task Submission

The thread pool's `detach_task()` and `submit_task()` methods each lock the internal task queue mutex individually. When submitting hundreds of small tasks — a common pattern in fine-grained parallelism — this per-task locking becomes a bottleneck. Bulk submission amortizes this cost by locking the mutex once for an entire batch of tasks.

After implementation, users can submit a collection of callables in one call:

```cpp
// Fire-and-forget: submit a vector of tasks
std::vector<task_t> tasks;
for (int i = 0; i < 100; i++)
    tasks.emplace_back([i] { /* process item i */ });
pool.detach_bulk(tasks);
pool.wait();

// With futures: submit and collect results
std::vector<std::function<int()>> computations;
for (int i = 0; i < 10; i++)
    computations.push_back([i]() -> int { return i * i; });
auto futures = pool.submit_bulk(computations);
// futures[i].get() returns i*i
```

### Requirements

1. **`detach_bulk()` — fire-and-forget bulk submission**: Add two member function overloads to the `thread_pool` class template:
   - `template <typename I> void detach_bulk(const I first, const I last, const priority_t priority = 0)` — accepts an iterator range `[first, last)` of callable objects with no arguments and no return value. Each callable is moved from the range into the internal task queue. If `first == last`, the function returns immediately without locking.
   - `template <typename C> void detach_bulk(C& container, const priority_t priority = 0)` — accepts a container (any type with `begin()`/`end()`, or a plain array) and delegates to the iterator-range overload using `std::begin(container)` and `std::end(container)`.
   - The entire batch must be enqueued atomically (i.e., without interleaving with other submissions). After enqueuing, workers should be woken to process the new tasks.

2. **`submit_bulk()` — bulk submission with futures**: Add two member function overloads:
   - `template <typename I, typename F = decltype(*std::declval<I>()), typename R = std::invoke_result_t<std::decay_t<F>>> [[nodiscard]] multi_future<R> submit_bulk(const I first, const I last, const priority_t priority = 0)` — accepts an iterator range of callable objects with no arguments. The return type `R` is deduced from the callable. Returns a `multi_future<R>` with one future per submitted task. Each callable is moved from the range. If the range is empty, returns a default-constructed (empty) `multi_future<R>`.
   - `template <typename C, typename F = decltype(*std::declval<C&>().begin()), typename R = std::invoke_result_t<std::decay_t<F>>> [[nodiscard]] multi_future<R> submit_bulk(C& container, const priority_t priority = 0)` — accepts a container and delegates to the iterator-range overload.

---

## Target 2: Move-Only Callable Wrapper

The library currently uses `function_t<S...>` as a type alias that resolves to either `std::move_only_function<S...>` (C++23) or `std::function<S...>` (C++17). The `std::function` path forces copyability, which requires `submit_task()` to wrap promises in `std::shared_ptr` — an unnecessary allocation.

We plan to replace `function_t` with a dedicated `move_only_function` class that provides move-only callable storage in C++17 mode, eliminating the need for shared pointers. When C++23 is available, it simply aliases `std::move_only_function`.

A typical use of the new type:

```cpp
BS::move_only_function<int(int, int)> fn = [](int a, int b) { return a + b; };
int result = fn(3, 4); // result == 7

// Move-only: can be moved but not copied
auto fn2 = std::move(fn);  // OK
// auto fn3 = fn2;          // compile error
```

### Requirements

1. **`move_only_function` class template**: In the `BS` namespace, provide a class template `move_only_function<R(Args...)>` (with a forward declaration `template <typename...> class move_only_function;`) when `std::move_only_function` is not available (i.e., `__cpp_lib_move_only_function` is not defined). When it IS available, `using std::move_only_function;` suffices.
   - **Constructors**: default constructor (creates an empty wrapper), move constructor (`noexcept`), converting constructor from any callable `F` (implicit conversion allowed) that satisfies `std::is_invocable_r_v<R, F&, Args...>` and is not `move_only_function` itself.
   - **Assignment**: move assignment (`noexcept`). Copy constructor and copy assignment are `delete`d.
   - **Invocation**: `R operator()(Args... args)` — invokes the stored callable, forwarding arguments.
   - The converting constructor must be constrained to reject `move_only_function` itself and non-invocable types (so that overload resolution works correctly).

2. **Replace `function_t` with `move_only_function`**: Remove the `function_t` type alias template entirely. Update `task_t` to be `move_only_function<void()>`. All internal uses of `function_t` (including any callable-typed member variables) should be updated to use `move_only_function` with the appropriate signature.

---

## Target 3: Type-Safe Feature Flags

The `tp` enumeration that controls optional thread pool features (`priority`, `pause`, `wait_deadlock_checks`) is currently a plain (unscoped) `enum`. This allows implicit conversion to integers and accidental mixing with other integer types. Converting it to a proper `enum class` improves type safety, but requires explicitly defining bitwise operators since `enum class` types do not support them by default.

After implementation, users combine flags with bitwise operators as before, but with stronger type guarantees:

```cpp
// Combine multiple features
BS::tp flags = BS::tp::priority | BS::tp::pause;
flags |= BS::tp::wait_deadlock_checks;  // compound assignment
flags &= ~BS::tp::pause;                // remove a flag

// Use directly as template parameter
BS::thread_pool<BS::tp::priority | BS::tp::pause> pool;
```

### Requirements

1. **Convert `tp` to `enum class`**: Change the `tp` definition from `enum tp : opt_t` to `enum class tp : opt_t`. The values should be:
   - `none = 0`
   - `priority = 1 << 0`
   - `pause = 1 << 1` (note: changed from `1 << 2`)
   - `wait_deadlock_checks = 1 << 2` (note: changed from `1 << 3`)

2. **Define bitwise operators**: Provide the following `constexpr noexcept` free-function operators for `tp`:
   - Binary: `operator&`, `operator|`, `operator^` — each takes two `tp` values and returns `tp` representing the bitwise operation on their underlying values.
   - Compound assignment: `operator&=`, `operator|=`, `operator^=` — each takes a `tp&` and a `tp`, updates in place, and returns the reference.
   - Unary: `operator~` — takes a `tp` value and returns its bitwise complement as `tp`.

3. **Update template parameter type**: Change the `thread_pool` class template from `template <opt_t OptFlags = tp::none>` to `template <tp OptFlags = tp::none>`. All internal code that compares flags against the integer `0` must be updated to use `tp::none` instead, since `enum class` values do not implicitly convert to integers.

---

## Target 4: `multi_future::wait_until` Clock Fix

The `multi_future<T>::wait_until` method accepts a `std::chrono::time_point<C, D>` parameterized by clock type `C`, but the current implementation does not correctly handle clock types other than the one it was originally written for. This causes a compilation error when using a different clock (e.g., `system_clock`), since `time_point` types from different clocks cannot be compared.

After the fix, `wait_until` works correctly with any clock type:

```cpp
BS::multi_future<void> futures = pool.submit_loop(0, 100, [](int) {});
auto deadline = std::chrono::system_clock::now() + std::chrono::seconds(5);
bool finished = futures.wait_until(deadline);  // now compiles and works
```

### Requirements

1. **Fix the clock type comparison**: In `multi_future<T>::wait_until`, the timeout check currently hardcodes a specific clock type instead of using the clock type `C` from the `time_point` template parameter. This causes a compilation error when `C` is any clock other than the hardcoded one (e.g., `system_clock`), since `time_point` types from different clocks cannot be compared. After the fix, the timeout comparison must use `C::now()` so that `wait_until` works correctly with any standard clock type.

---

## Completion Criteria

- All new member functions (`detach_bulk`, `submit_bulk`) and the `move_only_function` class are usable from their documented locations in `include/BS_thread_pool.hpp`
- `tp` is an `enum class` with full bitwise operator support
- Existing APIs (`detach_task`, `submit_task`, `detach_blocks`, `submit_blocks`, `detach_loop`, `submit_loop`, `detach_sequence`, `submit_sequence`, `wait`, `reset`, etc.) remain unchanged in their public signatures and behavior
- `multi_future::wait_until` works with any `std::chrono` clock type, not just the default one
