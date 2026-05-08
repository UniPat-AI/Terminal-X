# Industrial NLP Pipeline Framework Development Roadmap

## Overview

This library is a production-grade framework for natural language processing in Python, built on a typed pipeline architecture with Cython-accelerated tokenization, rule-based matching, trainable neural components, and entity linking against knowledge bases. Its development is progressively expanding the rule-based matching system, generalizing internal abstractions for customizability, and adding new CLI tooling for pipeline evaluation.

---

## Goals

We plan to introduce **fuzzy matching** as a first-class capability in the rule-based `Matcher`, allowing patterns to match tokens within a configurable Levenshtein edit distance. This is the marquee feature of this release and touches the core matching engine, the pattern schema, and the rule-based pipeline components (entity ruler, span ruler). Fuzzy matching should compose naturally with existing operators (`IN`, `NOT_IN`) and be configurable via a pluggable comparison function.

In parallel, we are **refactoring the knowledge base** used for entity linking: the current monolithic implementation will be split into an abstract base class defining the interface and a concrete in-memory implementation, enabling users to plug in custom storage backends. A new batch candidate retrieval API will also be added.

Several independent improvements are ready to land alongside these core changes:

- **New CLI commands** — `apply` (batch annotation), `benchmark` (speed profiling with accuracy alias), and `find-threshold` (optimal threshold search for classification components)
- **Text classification scoring improvements** — new v2 scorers that fix threshold handling for single-label classification and add input value validation
- **SpanGroup and Vectors enhancements** — making `SpanGroup` a proper iterable, adding a `doc` parameter to `copy()`, and implementing equality comparison for `Vectors`
- **Training loop callback** — a new `before_update` hook invoked at the start of each training step
- **Vocab serialization fix** — correcting the `exclude` parameter in `Vocab.to_disk`

The following capabilities are planned for this release:

- **Target 1: Fuzzy Matching** — Extend the rule-based Matcher with Levenshtein-based fuzzy operators and composable list matching
- **Target 2: CLI Commands** — Add `apply`, `benchmark`, and `find-threshold` commands for pipeline evaluation and annotation
- **Target 3: Knowledge Base Refactoring** — Split the knowledge base into an abstract interface and a concrete in-memory implementation
- **Target 4: Text Classification Scoring** — Introduce v2 scorers with corrected threshold behavior and input validation
- **Target 5: SpanGroup and Vectors Enhancements** — Add iteration protocol, flexible copying, and vector equality
- **Target 6: Training Callback** — Add a `before_update` callback to the training loop
- **Target 7: Vocab Serialization Fix** — Fix the `exclude` parameter handling in vocabulary disk serialization

---

## Target 1: Fuzzy Matching

The rule-based `Matcher` currently only supports exact token matching (and regex). Users frequently need approximate matching — for example, catching common misspellings of entity names or matching user-generated text with typos. We plan to add fuzzy matching based on Levenshtein edit distance as a native operator in the Matcher's pattern language, composable with existing set operators and configurable through a pluggable comparison function.

A typical usage: given the pattern `[{"LOWER": {"FUZZY": "definitely"}}]`, the Matcher would match tokens like `"definately"` or `"definitly"` that are within the default edit distance of the pattern string.

### Requirements

1. **Levenshtein comparison function** — Implement a comparison function `levenshtein_compare(input_text, pattern_text, fuzzy)` in `spacy.matcher.levenshtein`:
   - This module must also expose a raw `levenshtein(a: str, b: str) -> int` function that returns the integer Levenshtein edit distance between two strings, importable as `from spacy.matcher import levenshtein` (the module itself acts as the callable)
   - When `fuzzy >= 0`, use it directly as the maximum allowed edit distance
   - When `fuzzy == -1` (the default for bare `FUZZY`), compute the maximum as `max(2, round(0.3 * len(pattern_text)))` — at least 2 edits, up to 30% of the pattern string length
   - Return `True` if the Levenshtein distance between `input_text` and `pattern_text` is within the allowed maximum, `False` otherwise
   - Register this function in the registry as `"spacy.levenshtein_compare.v1"` via `@registry.misc`

2. **FUZZY operators in the Matcher** — Add support for `FUZZY`, `FUZZY1`, `FUZZY2`, ..., `FUZZY9` as token pattern operators (10 operators total):
   - `FUZZY` uses the default edit distance calculation (`fuzzy=-1` passed to the comparison function)
   - `FUZZY{N}` (where N is 1-9) uses exactly N as the maximum allowed edit distance
   - These operators work with any string-valued token attribute (`ORTH`, `LOWER`, `TEXT`, custom extension attributes via `_`)
   - The operators must be recognized in the token pattern schema validation

3. **Matcher constructor `fuzzy_compare` parameter** — Add a keyword-only parameter `fuzzy_compare` to `Matcher.__init__`:
   - Signature: `Matcher(vocab, validate=True, *, fuzzy_compare=levenshtein_compare)`
   - The parameter accepts a callable with signature `(str, str, int) -> bool` (input text, pattern text, fuzzy level)
   - This callable is used by all fuzzy predicates created by this Matcher instance
   - The Matcher must be picklable with the `fuzzy_compare` parameter preserved across serialization

4. **FUZZY composing with IN/NOT_IN** — The `FUZZY` and `FUZZY{N}` operators must support nesting with `IN` and `NOT_IN` set operators:
   - `{"ORTH": {"FUZZY": {"IN": ["Google", "Now"]}}}` — matches tokens that fuzzy-match any string in the list
   - `{"ORTH": {"FUZZY2": {"NOT_IN": ["Google", "Now"]}}}` — matches tokens that do NOT fuzzy-match any string in the list
   - Both `IN` and `NOT_IN` can be specified simultaneously at the same level: `{"FUZZY": {"IN": [...]}, "NOT_IN": [...]}`
   - When `FUZZY` wraps `IN`/`NOT_IN`, the fuzzy comparison is applied to each candidate in the list; `NOT_IN` at the same level as `FUZZY` operates as exact (non-fuzzy) exclusion
   - Similarly, `REGEX` operators should also support nesting with `IN`/`NOT_IN` in the same manner

5. **EntityRuler and SpanRuler integration** — Both the `EntityRuler` and `SpanRuler` pipeline components must support the new fuzzy matching:
   - Add a `matcher_fuzzy_compare` configuration parameter to both components, defaulting to `{"@misc": "spacy.levenshtein_compare.v1"}`
   - The parameter must be a `Callable` that is passed through to the internal `Matcher` instance's `fuzzy_compare` parameter
   - When the component is cleared and the Matcher is recreated, the `fuzzy_compare` setting must be preserved

---

## Target 2: CLI Commands

The framework currently provides CLI commands for training, evaluation, and data conversion, but lacks tooling for batch annotation of new documents, speed benchmarking, and threshold optimization for classification components. We plan to add three new CLI commands to fill these gaps, plus a supporting utility function.

A typical usage: `apply` annotates a directory of text files with a trained pipeline and saves the results; `benchmark speed` measures words-per-second throughput; `find-threshold` identifies the optimal classification threshold by running trials across the [0, 1] range.

### Requirements

1. **`apply` command** — Implement a new CLI command `apply` in `spacy.cli.apply`:
   - The `apply` function signature: `apply(data_path: Path, output_file: Path, model: str, json_field: str, batch_size: int, n_process: int)`
   - Supports three input formats: `.spacy` (DocBin), `.jsonl` (one JSON object per line, text extracted from a configurable field), and plain text files (`.txt` or other, one document per file)
   - Processes documents using `nlp.pipe()` and writes all annotated docs to a single `.spacy` (DocBin) output file
   - The output DocBin must be created with `store_user_data=True` so that user data and custom extensions from input documents are preserved in the output
   - When processing `.jsonl` files, custom user data from extra fields should be preserved in `doc.user_data`
   - Must handle empty input directories gracefully (produce an empty DocBin)
   - When input contains mixed file types, process all supported files

2. **`walk_directory` utility** — Implement `walk_directory(path: Path, suffix: Optional[str] = None) -> List[Path]` in `spacy.cli._util`:
   - Recursively walks a directory and returns all file paths
   - When `suffix` is provided (e.g., `"spacy"` — without leading dot), only returns files ending with that suffix
   - When `path` is a single file (not a directory), returns `[path]`

3. **`benchmark` command group** — Create a `benchmark` sub-command group in `spacy.cli._util`:
   - Register `benchmark accuracy` as an alias for the existing `evaluate` command (same function, different entry point)
   - Implement `benchmark speed` in `spacy.cli.benchmark_speed` for measuring pipeline throughput in words per second

4. **`find-threshold` command** — Implement in `spacy.cli.find_threshold`:
   - The core function signature: `find_threshold(model, data_path, pipe_name, threshold_key, scores_key, *, n_trials=11, use_gpu=-1, gold_preproc=False, silent=True) -> Tuple[float, float, Dict[float, float]]`
   - Returns a tuple of `(best_threshold, best_score, results_dict)` where `results_dict` maps each threshold value to its score
   - Runs `n_trials` evaluations across threshold values linearly spaced from 0.0 to 1.0
   - For each trial, temporarily overrides the named pipe's threshold setting, evaluates, and records the specified score
   - Must raise an error if the specified `pipe_name` does not exist in the pipeline

---

## Target 3: Knowledge Base Refactoring

The entity linking system currently uses a single concrete `KnowledgeBase` class that stores all entities and aliases in memory. This makes it impossible to plug in alternative storage backends (e.g., database-backed, distributed). We plan to refactor the knowledge base into an abstract interface and a concrete in-memory implementation, and add batch candidate retrieval.

After the refactoring, users who want the default in-memory behavior use `InMemoryLookupKB` instead of `KnowledgeBase`, while custom implementations can inherit from the abstract `KnowledgeBase` and implement only the required methods.

### Requirements

1. **Abstract `KnowledgeBase`** — Refactor the existing `KnowledgeBase` class in `spacy.kb` into an abstract base class:
   - Constructor: `KnowledgeBase(vocab: Vocab, entity_vector_length: int)` — directly instantiating `KnowledgeBase` itself must raise `TypeError`
   - The `entity_vector_length` attribute must be `readonly`
   - Define the following abstract methods that raise `NotImplementedError` if not overridden:
     - `get_candidates(self, mention: Span) -> Iterable[Candidate]`
     - `get_vector(self, str entity) -> Iterable[float]`
     - `to_bytes(self, **kwargs) -> bytes`
     - `from_bytes(self, bytes_data: bytes, *, exclude: Tuple[str] = tuple())`
     - `to_disk(self, path, exclude: Iterable[str] = ...)`
     - `from_disk(self, path, exclude: Iterable[str] = ...)`
   - Provide default (non-abstract) implementations for batch operations:
     - `get_candidates_batch(self, mentions: Iterable[Span]) -> Iterable[Iterable[Candidate]]` — default implementation calls `self.get_candidates(span)` for each span
     - `get_vectors(self, entities: Iterable[str]) -> Iterable[Iterable[float]]` — default implementation calls `self.get_vector(entity)` for each entity

2. **`InMemoryLookupKB`** — Move all existing concrete implementation from the old `KnowledgeBase` into a new `InMemoryLookupKB` class in `spacy.kb`:
   - Inherits from the abstract `KnowledgeBase`
   - Implement it in a sub-module named `spacy/kb/kb_in_memory.pyx` so that `from spacy.kb.kb_in_memory import InMemoryLookupKB` also works
   - Importable from `spacy.kb` as `from spacy.kb import InMemoryLookupKB`
   - Must implement all abstract methods from `KnowledgeBase`
   - `get_candidates(self, mention: Span)` must return candidates for the mention's text
   - All existing public methods (e.g., `add_entity`, `add_alias`, `set_entities`, `get_alias_candidates`, `append_alias`, `contains_entity`, `contains_alias`, serialization methods) must be preserved with identical signatures and behavior
   - Note: when loading from disk (e.g., via `entity_linker.from_disk`), the system always reconstructs an `InMemoryLookupKB` instance, not the original subclass; subclass-specific fields are not persisted through serialization

3. **`Candidate` extraction and batch API** — Extract the `Candidate` class into its own module within `spacy.kb`:
   - `Candidate` remains importable from `spacy.kb` with unchanged interface
   - Add a new free function `get_candidates_batch(kb: KnowledgeBase, mentions: Iterable[Span]) -> Iterable[Iterable[Candidate]]` that delegates to `kb.get_candidates_batch(mentions)`
   - The existing `get_candidates` free function must delegate to `kb.get_candidates(mention)`

4. **Backward compatibility** — All existing imports from `spacy.kb` must continue to work:
   - `from spacy.kb import KnowledgeBase` — now the abstract class
   - `from spacy.kb import Candidate, get_candidates` — unchanged
   - `from spacy.kb import get_candidates_batch` — new
   - `from spacy.kb import InMemoryLookupKB` — new

---

## Target 4: Text Classification Scoring

The current text classification scorers have two issues: (1) for single-label `textcat`, the threshold parameter incorrectly affects precision/recall/F-score calculation even though the argmax prediction is deterministic, and (2) there is no validation that training labels are exactly 0.0 or 1.0, allowing invalid values to silently corrupt training. We plan to introduce v2 scorers that fix these issues and add input validation.

A typical usage: after upgrading, `textcat` scoring ignores the threshold parameter (since single-label classification always picks the highest-scoring category), and attempting to train with a label value of `2.0` raises a `ValueError`.

### Requirements

1. **`textcat_scorer.v2`** — Register a new scorer `"spacy.textcat_scorer.v2"` that, when scoring single-label text categorization (`multi_label=False`):
   - Forces the threshold to `0.0` internally, regardless of the configured threshold value — this means the exclusive-class scoring counts the highest-scoring category as the prediction without a threshold cutoff
   - To implement this, modify `Scorer.score_cats` so that when `multi_label=False`, the `threshold` parameter is always overridden to `0.0` (i.e., argmax prediction is always used regardless of the threshold passed by the caller)
   - Filters predictions and gold annotations to only the component's known labels (preventing extra labels from leaking into scoring)
   - This should be the new default scorer for the `textcat` component

2. **`textcat_multilabel_scorer.v2`** — Register a new scorer `"spacy.textcat_multilabel_scorer.v2"`:
   - Respects the threshold parameter (unlike single-label, threshold matters for multi-label)
   - Filters to known labels
   - This should be the new default scorer for the `textcat_multilabel` component

3. **Input value validation** — Both `textcat` and `textcat_multilabel` must validate that category values in training examples are exactly `0.0` or `1.0`:
   - When any category value is not `0.0` or `1.0`, raise a `ValueError`
   - This validation must occur during both `update()` (training step) and `initialize()` (for `textcat_multilabel`)

4. **Legacy scorer compatibility** — The old scorers `"spacy.textcat_scorer.v1"` and `"spacy.textcat_multilabel_scorer.v1"` must remain available and functional for backward compatibility with existing configs

---

## Target 5: SpanGroup and Vectors Enhancements

`SpanGroup` currently supports indexing and length but is not a proper Python iterable — code like `list(span_group)` or `for span in span_group` does not work. The `copy()` method also cannot rebind spans to a different `Doc`. Meanwhile, `Vectors` objects have no equality comparison, making testing and deduplication difficult.

### Requirements

1. **`SpanGroup.__iter__`** — Implement the iteration protocol on `SpanGroup`:
   - `SpanGroup` should yield `Span` objects when iterated
   - `list(span_group)` must produce the same result as `[span_group[i] for i in range(len(span_group))]`
   - The `SpanGroup` type must be accepted by functions that expect iterables of spans (e.g., `filter_spans`)

2. **`SpanGroup.copy(doc=...)`** — Extend the `copy()` method with an optional `doc` parameter:
   - Signature: `copy(self, doc: Optional[Doc] = None) -> SpanGroup`
   - When `doc` is `None`, behaves as before (copies within the same doc)
   - When `doc` is provided, the copy is bound to the specified `Doc` object

3. **`Vectors.__eq__`** — Implement equality comparison for `Vectors` objects:
   - Two `Vectors` objects are equal if they have the same shape, the same key-to-row mapping, and the same stored data
   - `Vectors` with different shapes must compare as not equal
   - `Vectors` with the same data but different keys must compare as not equal

---

## Target 6: Training Callback

The training loop currently provides no hook point for custom logic at the start of each training step. Users who want to implement learning rate warmup, logging, or dynamic data manipulation during training have to modify the loop itself. We plan to add a `before_update` callback parameter.

### Requirements

1. **`before_update` callback** — Add an optional callback to the training loop:
   - The `train_while_improving` function must accept a new keyword parameter `before_update: Optional[Callable]`
   - When provided, the callback is invoked at the start of each training step with two arguments: `(nlp, args)` where `args` is a dictionary containing at least `"step"` (int, 0-indexed) and `"epoch"` (int, 1-indexed)
   - The callback is invoked *before* the model update (before `nlp.update()`)
   - When `before_update` is `None`, no callback is invoked (backward compatible)
   - The `[training]` config section should accept `before_update = null` as a new setting

---

## Target 7: Vocab Serialization Fix

The `Vocab.to_disk` method has a bug where the `exclude` parameter is silently ignored — excluded components (vectors, lookups) are always written to disk regardless of the `exclude` setting. This needs to be fixed.

### Requirements

1. **Fix `Vocab.to_disk` exclude handling** — The `Vocab.to_disk(path, exclude=...)` method must correctly respect the `exclude` parameter:
   - When `"vectors"` is in the `exclude` iterable, the vectors data must NOT be written to the output directory
   - When `"lookups"` is in the `exclude` iterable, the lookups data must NOT be written to the output directory
   - When `exclude` is empty or not provided, all components (strings, vectors, lookups) must be written as before

---

## Completion Criteria

- All new classes, functions, and CLI commands importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- Fuzzy matching operators compose correctly with IN/NOT_IN and work through EntityRuler/SpanRuler
- Knowledge base abstraction allows custom implementations while preserving all existing functionality via InMemoryLookupKB
- Text classification scorers produce corrected scores and reject invalid training values
- SpanGroup iteration and Vectors equality work as standard Python protocols
- Training callback fires at the correct point in the training loop
- Vocab serialization correctly excludes specified components
