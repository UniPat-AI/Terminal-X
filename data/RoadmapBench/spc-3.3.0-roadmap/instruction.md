# NLP Pipeline Framework Enhancement Roadmap

## Overview

This library is a production-grade Natural Language Processing framework built around trainable pipeline components (tokenizer, tagger, parser, NER, etc.) that process `Doc` objects through a configurable pipeline. Its architecture emphasizes composability — components share a common `Vocab`, operate on token-level annotations, and support serialization for deployment. The framework is evolving to provide richer data structure APIs, better visualization of overlapping annotations, and more accurate morphological analysis through machine learning.

---

## Goals

Our primary goal for this release is to introduce a **trainable lemmatizer** component that replaces the lookup-table approach with a learned model based on edit trees. Edit trees encode the character-level transformations between surface forms and lemmas as a tree structure, enabling the lemmatizer to generalize to unseen word forms. This component integrates into the existing pipeline and training infrastructure (config system, `Example`-based training, serialization).

In parallel, we plan to significantly enhance the `SpanGroup` container to support standard collection operations (item assignment, deletion, concatenation, copying), add a new **span visualization** mode to the built-in visualizer for rendering overlapping span annotations, and improve `Doc.from_docs` to support selective field exclusion and tensor concatenation. Several smaller improvements round out the release: enhanced span comparison semantics, a new debugging method for the span categorizer, and a new tokenizer option for special case handling.

The following capabilities are planned for this release:

- **Target 1: Trainable Edit Tree Lemmatizer** — A new pipeline component that learns character-level transformations between word forms and lemmas using edit trees
- **Target 2: SpanGroup Collection API** — Full mutable collection protocol for span group containers (item access, deletion, concatenation, copying)
- **Target 3: Span Visualization** — A new displaCy rendering mode for overlapping span annotations with support for multiple labeled regions
- **Target 4: Doc and Span Improvements** — Selective field exclusion in `Doc.from_docs`, span serialization in `Doc.to_json`, and richer span comparison semantics
- **Target 5: Pipeline Component Enhancements** — Span categorizer candidate debugging and tokenizer special case handling options

---

## Target 1: Trainable Edit Tree Lemmatizer

Lookup-based lemmatizers require exhaustive word lists and cannot generalize to unseen forms. This target introduces a trainable lemmatizer that learns to predict lemmas by constructing and applying *edit trees* — a tree data structure that encodes the character-level differences between a word form and its lemma. Given a form–lemma pair, an edit tree captures the minimal set of character substitutions needed, organized around the longest common substring. At prediction time, the model scores candidate edit trees and applies the highest-scoring applicable one to produce the lemma.

The component registers as a standard pipeline element and integrates with the existing training infrastructure: it accepts `Example` objects with `"lemmas"` annotations, supports partial annotation (empty strings in the lemma list indicate missing labels), and provides full serialization round-tripping.

**Typical usage:** Add the component with `nlp.add_pipe("trainable_lemmatizer")`, initialize with training examples, train with `nlp.update()`, and predict with `doc = nlp(text)` — each token's `.lemma_` attribute will be set.

### Requirements

1. **Edit Trees data structure** (`EditTrees`): A Cython extension type that serves as a deduplicated store of edit trees, addressable by integer ID. It must be importable from `spacy.pipeline._edit_tree_internals.edit_trees`.

   - Constructor: `EditTrees(strings: StringStore)` where `strings` is the spaCy `StringStore` for interning substitution strings.
   - `add(form: str, lemma: str) -> int` — Compute and store the edit tree that transforms `form` into `lemma`. Returns an integer tree ID. The same form–lemma pair always returns the same ID (deduplication). Two pairs that result in no character changes (e.g., `("xyz", "xyz")` and `("", "")`) must map to the same tree ID.
   - `apply(tree_id: int, form: str) -> Optional[str]` — Apply a stored edit tree to `form`. Returns the transformed string, or `None` if the tree is not applicable (e.g., the expected character patterns don't match the form).
   - `tree_to_str(tree_id: int) -> str` — Returns a human-readable S-expression representation. Match nodes use format `(m prefix_len suffix_len left_tree right_tree)` with `()` for null children. Substitution nodes use format `(s 'orig' 'subst')`.
   - `to_bytes() -> bytes`, `from_bytes(data: bytes) -> EditTrees` — Binary serialization round-trip. After deserialization, reinserting the same form–lemma pairs must not increase `len(trees)`.
   - `to_disk(path)`, `from_disk(path) -> EditTrees` — File-based serialization.
   - `__len__() -> int` — Number of stored trees.
   - **Build system**: The Cython module `spacy.pipeline._edit_tree_internals.edit_trees` must be registered in `setup.py`'s `MOD_NAMES` list for compilation.

2. **EditTreeLemmatizer pipeline component**: Registered under the factory name `"trainable_lemmatizer"` (not `"edit_tree_lemmatizer"`). Importable from `spacy.pipeline` as `EditTreeLemmatizer`.

   - Constructor parameters (keyword-only after `name`):
     - `backoff: Optional[str] = "orth"` — Token attribute used as fallback lemma when no edit tree applies. `None` means leave the lemma unset.
     - `min_tree_freq: int = 3` — During `initialize`, prune edit trees appearing fewer than this many times in training data.
     - `overwrite: bool = False` — Whether to overwrite existing lemma annotations.
     - `top_k: int = 1` — Number of highest-scoring edit trees to try during prediction.
     - `scorer` — Scoring callable, default is the lemmatizer accuracy scorer.
   - `trees` — The underlying `EditTrees` instance used to store and apply edit trees. Accessible as a public attribute.
   - `initialize(get_examples, *, nlp=None, labels=None)` — Build the label set from training data. `get_examples` must be a callable returning a non-empty iterable of `Example` objects (not `None`, not a bare list, not an `Example` object directly, and not a callable returning an empty iterable — all of these must raise `TypeError`). If the examples contain no lemma annotations, raises `ValueError`. If `labels` is provided (as returned by `label_data`), uses those directly without scanning examples.
   - `label_data` property — Returns a dict with keys `"trees"` and `"labels"` that can be passed to another instance's `initialize(labels=...)` to reproduce the same label set.
   - Full serialization: `to_disk`/`from_disk`, `to_bytes`/`from_bytes`, and `pickle` must all preserve model predictions.

3. **Validation schemas**: The module `spacy.pipeline._edit_tree_internals.schemas` must define Pydantic schemas for validating edit tree node types (match nodes and substitution nodes) used during serialization.

---

## Target 2: SpanGroup Collection API

The existing `SpanGroup` container (accessible via `doc.spans["key"]`) only supports append-style mutation and basic iteration. This target extends it with a full mutable sequence protocol — item assignment, deletion, concatenation operators, and deep copying — making it behave more like a standard Python collection while maintaining document-ownership validation.

**Typical usage:** Create span groups, then combine them with `merged = group1 + group2`, modify in place with `group[0] = new_span` or `del group[2]`, and create independent copies with `group.copy()`.

### Requirements

1. **Item protocol** on `SpanGroup` (in `spacy/tokens/span_group.pyx`):
   - `__setitem__(self, i, span)` — Replace the span at index `i`. Raises `IndexError` (error code `E856`) for out-of-bounds. Raises `ValueError` (error code `E855`) if the span belongs to a different `Doc`.
   - `__delitem__(self, i)` — Remove the span at index `i`. Raises `IndexError` (`E856`) for out-of-bounds.
   - Both support negative indexing.

2. **Concatenation operators**:
   - `_concat(self, other, *, inplace=False)` — Internal concatenation helper. When `inplace=False`, returns a new `SpanGroup` combining all spans from both groups; when `inplace=True`, appends spans from `other` to `self` in place and returns `self`. Merges attributes from `other` into the result (non-destructive: only adds keys not already present). Raises `ValueError` for cross-doc operands.
   - `__add__(self, other)` — Returns a new `SpanGroup` containing all spans from both groups. Only works between two `SpanGroup` instances (returns `NotImplemented` for other types). The result's `name` comes from the left operand. Uses `_concat` internally.
   - `__iadd__(self, other)` — In-place concatenation. Accepts either a `SpanGroup` or an iterable of `Span` objects. When given a `SpanGroup`, uses `_concat(other, inplace=True)` to merge spans and attributes; when given a plain iterable of spans, directly extends without attribute merging. Raises `ValueError` for cross-doc operands.

3. **Enhanced `extend`**:
   - `extend(spans_or_span_group)` — Now also accepts a `SpanGroup` directly (in addition to `Iterable[Span]`). When given a `SpanGroup`, uses `_concat(other, inplace=True)` to add spans and merge attributes. When given a plain iterable of spans, adds them without attribute merging.

4. **`copy()` method**:
   - `copy() -> SpanGroup` — Returns a deep copy. The copy has the same `name`, deep-copied `attrs`, and copies of all spans. Mutations to the copy do not affect the original.

5. **Error codes**: `E855` for wrong-doc validation ("not from the same doc"), `E856` for out-of-bounds index access. These must be defined in `spacy/errors.py`.

---

## Target 3: Span Visualization

The built-in displaCy visualizer currently supports dependency arcs (`"dep"`) and entity highlights (`"ent"`), but has no way to render overlapping span annotations (e.g., from span categorization). This target adds a new `"span"` rendering style that visualizes spans from `doc.spans` as colored underline bars below each token, with label tags at the start of each span. Multiple overlapping spans are stacked vertically.

**Typical usage:** `displacy.render(doc, style="span", options={"spans_key": "custom"})` renders all spans in `doc.spans["custom"]` as colored bars below the text.

### Requirements

1. **`parse_spans` function** (in `spacy/displacy/__init__.py`):
   - Signature: `parse_spans(doc: Doc, options: Dict[str, Any] = {}) -> Dict[str, Any]`
   - Options: `spans_key` (str, default `"sc"`) — which `doc.spans` key to read; `kb_url_template` (str, optional) — URL template with `{}` placeholder for `kb_id`.
   - Returns a dict with keys: `"text"` (doc text), `"spans"` (list of span dicts), `"tokens"` (list of token texts), `"title"`, `"settings"`.
   - Each span dict contains: `"start"` (start_char), `"end"` (end_char), `"start_token"` (start index), `"end_token"` (end index), `"label"` (string label), `"kb_id"` (string, empty if unset), `"kb_url"` (formatted from template, or `"#"` if no template).
   - Emits warning `W117` if the specified spans key has no spans.

2. **`SpanRenderer` class** (in `spacy/displacy/render.py`):
   - Imported and registered in the `factories` dict under key `"span"`, so `displacy.render(doc, style="span")` works.
   - Produces HTML where each token displays colored underline bars for all spans that contain it, with label text appearing at the start of each span.
   - Constructor accepts an `options` dict.

3. **Span templates** (in `spacy/displacy/templates.py`):
   - New HTML templates for span rendering: an outer container, per-token wrappers, colored underline bars (with RTL variants), and label-start bars (with RTL variants).

4. **Manual mode entity sorting fix**: When `manual=True` and `style="ent"`, entities in the input dict are now automatically sorted by `(start, end)` before rendering, ensuring correct output regardless of input order.

5. **Overlapping arc levels fix**: `DependencyRenderer.get_levels()` must correctly assign separate levels to overlapping arcs between the same token pairs when they have different labels. Duplicate arcs (identical start, end, label, and direction) must be deduplicated before level assignment — they share a single level slot rather than each occupying a new one. The `highest_level` attribute should reflect the actual maximum level assigned across all arcs.

---

## Target 4: Doc and Span Improvements

### Doc.from_docs Enhancements

`Doc.from_docs` currently merges all fields unconditionally, which can cause unexpected memory growth (especially for tensors). This improvement adds an `exclude` parameter for selective field control and adds automatic tensor concatenation.

**Usage:** `Doc.from_docs(docs, exclude=["tensor"])` merges docs without concatenating their tensors.

#### Requirements

1. **`exclude` parameter** on `Doc.from_docs`:
   - Keyword-only parameter: `exclude: Iterable[str] = tuple()`
   - Supported values: `"spans"` (skip span group merging), `"user_data"` (skip user data merging), `"tensor"` (skip tensor concatenation).
   - When `"spans"` is excluded, the merged doc's `doc.spans` remains empty.
   - When `"user_data"` is excluded, the merged doc's `doc.user_data` is `{}`.

2. **Tensor concatenation**: When `"tensor"` is NOT in `exclude` and any input doc has a non-empty tensor, the merged doc's `.tensor` is the vertical stack (`vstack`) of all non-empty doc tensors. When `"tensor"` IS in `exclude`, the tensor remains at its default (shape `(0,)`).

### Doc.to_json Spans

3. **Span serialization**: `Doc.to_json()` now includes a `"spans"` key when `doc.spans` is non-empty. The value is a dict mapping span group names to lists of span dicts, each with keys `"start"` (start_char), `"end"` (end_char), `"label"` (string label), `"kb_id"` (string kb_id).

### Span Comparison Ordering

4. **Rich comparisons**: Span ordering operators (`<`, `<=`, `>`, `>=`) now compare using a tuple of `(start_char, end_char, label, kb_id)` — previously only `start_char` was used. This means two spans at the same position but with different labels or KB IDs now have a deterministic order. Equality (`==`, `!=`) behavior is unchanged (already compared all fields).

---

## Target 5: Pipeline Component Enhancements

### SpanCategorizer Candidate Debugging

The span categorizer's built-in suggester proposes candidate spans, but there's no easy way to inspect what it suggests. This adds a `set_candidates` method for debugging.

#### Requirements

1. **`SpanCategorizer.set_candidates` method** (in `spacy/pipeline/spancat.py`):
   - Signature: `set_candidates(self, docs: Iterable[Doc], *, candidates_key: str = "candidates") -> None`
   - Runs the internal suggester on the given docs and writes the resulting candidate spans into `doc.spans[candidates_key]` for each doc.
   - `candidates_key` is keyword-only, defaults to `"candidates"`.

### Tokenizer Special Case Handling

2. **`faster_heuristics` parameter** on `Tokenizer` (in `spacy/tokenizer.pyx`):
   - New constructor parameter: `faster_heuristics: bool = True`
   - When `True` (default), only special-case rules whose string contains an affix or space are added to the internal Matcher. This is a performance optimization that skips rules for simple strings that can be handled by direct lookup.
   - When `False`, all special-case rules are added to the Matcher (restoring old behavior). This is needed when special cases must be recognized as part of infix substrings (e.g., `"don't"` within `"No--don't"`).
   - The `faster_heuristics` attribute is readable and settable at runtime — setting it triggers a reload of special cases.
   - Serialization (`to_bytes`/`from_bytes`) must round-trip the `faster_heuristics` flag.

3. **Tokenizer.explain special case fix**: `Tokenizer.explain()` must handle initial special cases correctly — when a token matches a special case rule, `explain` and `__call__` should produce the same tokenization result.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- `"trainable_lemmatizer"` factory registered and functional in the pipeline
- Existing APIs remain unchanged (backward compatibility)
- All serialization round-trips (disk, bytes, pickle) preserve behavior
- Build system updated to compile new Cython modules
