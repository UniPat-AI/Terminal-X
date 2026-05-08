# NLP Pipeline Framework Enhancement Roadmap

## Overview

This library is an industrial-strength natural language processing framework in Python, providing tokenization, part-of-speech tagging, named entity recognition, and other NLP capabilities through a configurable pipeline architecture. Its development is focused on improving extensibility, compact vector representations, and more flexible pipeline processing.

---

## Goals

Our primary goal for this release is to introduce **floret vector support** — a compact, full-coverage vector representation that combines subword character n-grams with Bloom hashing. Unlike traditional word vectors which have fixed vocabularies (and therefore out-of-vocabulary gaps), floret vectors compute any word's vector on-the-fly from its character n-grams, eliminating OOV words while keeping the vector table small. This is the largest single change in this release and introduces a new mode to the existing `Vectors` class, along with supporting changes in vocabulary management and vector initialization.

In parallel, several independent improvements are ready to land. We plan to allow **Doc objects as direct input** to the processing pipeline (skipping tokenization for pre-tokenized text), add **IETF language code matching** so that `spacy.blank()` accepts a wider range of language codes beyond two-letter ISO codes, introduce a **scorers registry** so that scoring functions for each pipeline component can be customized via config, add **overwrite/extend settings** to control whether pipeline components preserve or replace existing annotations, extend the **morphological feature scorer** to report micro-averaged precision/recall/F-score, and fix **tokenizer prefix/suffix handling** to correctly process overlapping affix patterns.

The following capabilities are planned for this release:

- **Target 1: Floret Vector Support** — Compact, full-coverage word vectors using character n-gram hashing
- **Target 2: Doc Input for Pipelines** — Accept pre-tokenized Doc objects in `nlp()` and `nlp.pipe()`
- **Target 3: IETF Language Code Support** — Broader language code matching for `spacy.blank()`
- **Target 4: Registered Scoring Functions** — Configurable scoring via a scorers registry
- **Target 5: Component Overwrite and Extend Settings** — Control annotation preservation in pipeline components
- **Target 6: Morphological Feature Micro-PRF Scoring** — Micro-averaged scores for morphological features
- **Target 7: Tokenizer Prefix/Suffix Handling Fix** — Correct affix tokenization for overlapping patterns

---

## Target 1: Floret Vector Support

Traditional word vectors use a fixed lookup table mapping word hashes to vector rows. Words not in the table have no vector (OOV). Floret vectors solve this by computing each word's vector from its padded character n-grams: the word is padded with beginning-of-word and end-of-word markers, split into n-grams of configurable lengths, each n-gram is hashed to one or more rows in a compact table, and the corresponding row vectors are averaged. This means every word has a vector, the table can be very small (e.g. 50K rows), and the quality is comparable to or better than traditional vectors for morphologically rich languages.

The `Vectors` class needs a new operating mode alongside the existing default mode: a "floret" mode that stores hash table data instead of per-word vectors, and computes vectors on-the-fly from n-gram hashes.

A typical usage: after loading floret vectors, `nlp.vocab["anyword"].vector` returns a vector computed from "anyword"'s character n-grams — even for words never seen in training.

### Requirements

1. **Mode enum** (`spacy.vectors.Mode`): A string enum (inheriting from both `str` and `Enum`) with two members: `default` and `floret`. Provide a `values()` classmethod that returns a list of member names. This enum is importable from `spacy.vectors`.

2. **Extended `Vectors.__init__`**: The constructor gains the following new keyword-only parameters (all with defaults):
   - `strings` (StringStore, default: new empty StringStore) — shared string store
   - `mode` (str, default: `Mode.default`) — `"default"` or `"floret"`
   - `minn` (int, default: 0) — minimum character n-gram length for floret
   - `maxn` (int, default: 0) — maximum character n-gram length for floret
   - `hash_count` (int, default: 1) — number of hash functions (1–4) for floret
   - `hash_seed` (int, default: 0) — seed for MurmurHash
   - `bow` (str, default: `"<"`) — beginning-of-word marker
   - `eow` (str, default: `">"`) — end-of-word marker
   - All floret parameters (`minn`, `maxn`, `hash_count`, `hash_seed`, `bow`, `eow`) are stored as readonly attributes on the instance.
   - `mode` is stored as a readonly string attribute (the enum's `.value`).
   - Validation: if `mode` is not in `Mode.values()`, raise `ValueError`. In floret mode: `maxn < minn` raises `ValueError`; `hash_count < 1` or `hash_count >= 5` raises `ValueError`; `data` is required (None raises `ValueError`); `keys` must be None (non-None raises `ValueError`).
   - In default mode, behavior is unchanged from before except that `strings` is stored.
   - In floret mode, `key2row` remains an empty dict and `_unset` is empty.

3. **Floret-mode behavior changes on existing APIs**:
   - `is_full`: always returns `True` in floret mode.
   - `__contains__`: always returns `True` in floret mode (every word has a vector).
   - `__getitem__`: in floret mode, delegates to `get_batch([key])[0]`. Accepts both string and integer keys.
   - `__setitem__`: in floret mode, emits a `UserWarning` and returns without modification (vectors are read-only).
   - `add()`: in floret mode, emits a `UserWarning` and returns `-1`.
   - `resize()`: in floret mode, emits a `UserWarning` and returns `-1`.
   - `find()`: in floret mode, raises `ValueError` (keys don't map to individual rows).
   - `most_similar()`: in floret mode, raises `ValueError`.
   - `clear()`: in floret mode, raises `ValueError`. In default mode, resets `key2row` to empty dict and syncs the unset markers.
   - `n_keys`: returns the number of keys for default vectors; implementation-defined for floret.

4. **New methods on `Vectors`**:
   - `_get_ngrams(key: str) -> List[str]`: Pads `key` with `bow` and `eow` markers, then returns a list containing the full padded string followed by all substrings of length `minn` through `maxn` (inclusive). For example, with `bow="<"`, `eow=">"`, `minn=2`, `maxn=3`, the word `"der"` produces ngrams: `["<der>", "<d", "de", "er", "r>", "<de", "der", "er>"]`.
   - `_get_ngram_hashes(s: str) -> List[int]`: Computes up to `hash_count` 32-bit hash values for a UTF-8 encoded string using MurmurHash3 x64 128-bit with `hash_seed`. The 128-bit output is treated as four consecutive 32-bit unsigned integers (little-endian byte order). For `hash_count=1`, return the first 32-bit value; for `hash_count=2`, return the first two; and so on up to 4.
   - `get_batch(keys) -> ndarray`: Efficiently retrieves vectors for a batch of keys. In default mode, uses `find(keys=...)` to look up rows. In floret mode, converts keys to strings, collects n-gram hashes for each key, maps hash values to row indices via modulo `data.shape[0]`, retrieves the corresponding rows from `data`, and averages (reduce_mean) per key. Empty string keys return zero vectors.

5. **Serialization**: `Vectors.to_disk`, `from_disk`, `to_bytes`, `from_bytes` now serialize/deserialize:
   - A `strings` component (the StringStore)
   - A `vectors.cfg` JSON file containing mode and floret settings (`mode`, `minn`, `maxn`, `hash_count`, `hash_seed`, `bow`, `eow`)
   - The `exclude` parameter replaces `**kwargs`.
   - `_get_cfg()` returns a dict of the current settings; `_set_cfg(cfg)` restores them.

6. **Vocab integration**: `Vocab.__init__` passes `strings=self.strings` to `Vectors()`. The `Vocab.vectors` property setter syncs `vectors.strings` with `self.strings`. `convert_vectors()` in `spacy.training.initialize` gains a `mode` parameter (default: `"default"`) and supports reading floret `.hashvec` format (header: `bucket dim minn maxn hash_count hash_seed BOW EOW`).

---

## Target 2: Doc Input for Pipelines

Currently, `nlp()` and `nlp.pipe()` only accept raw text strings. Users who need custom tokenization or want to set custom extensions before processing must work around this limitation. We plan to allow passing `Doc` objects directly — when a `Doc` is provided instead of a string, the tokenizer step is skipped and the `Doc` proceeds directly through the pipeline components.

Typical usage: create a `Doc` with custom tokenization via `nlp.make_doc(text)`, optionally set custom attributes, then pass it to `nlp(doc)` to run the remaining pipeline.

### Requirements

1. **`Language.__call__` accepts `Union[str, Doc]`**: When the `text` argument is a `Doc`, skip tokenization and pass it directly to the pipeline. When it is a string, tokenize as before. Any other type raises `ValueError` (error code E866 — add this to the errors module with a message indicating the expected types).

2. **`Language.pipe` accepts `Iterable[Union[str, Doc]]`**: Each element can independently be a string or Doc. Docs skip tokenization; strings are tokenized as before. The `as_tuples=True` mode also works: each element is `(Union[str, Doc], context)`.

3. **Internal helpers**:
   - `_ensure_doc(doc_like)`: returns `doc_like` if it's a `Doc`, calls `self.make_doc(doc_like)` if it's a string, raises `ValueError` (E866) otherwise.
   - `_ensure_doc_with_context(doc_like, context)`: calls `_ensure_doc`, then sets `doc._context = context` and returns the doc.

4. **Context preservation for `as_tuples`**: When `as_tuples=True`, context is stored on `doc._context` (a new attribute on `Doc`), carried through processing (including multiprocessing via pickle), and yielded back with the doc. After yielding, `_context` is reset to `None`. The `Doc` pickle/unpickle functions must preserve `_context`.

---

## Target 3: IETF Language Code Support

Currently, `spacy.blank()` only accepts exact two-letter ISO 639-1 codes that match a `spacy.lang.*` submodule name. Users working with less common language codes (ISO 639-2/3, IETF tags like `"pt-BR"`, obsolete codes like `"iw"` for Hebrew) get an `ImportError`. We plan to add language matching so that a broader range of valid language codes can be resolved to the closest available spaCy language module.

Typical usage: `spacy.blank("fra")` returns a French `nlp` object (mapped to `"fr"`), `spacy.blank("pt-BR")` returns Portuguese, `spacy.blank("no")` returns Norwegian Bokmål (`"nb"`).

### Requirements

1. **`find_matching_language(lang: str) -> Optional[str]`** in `spacy.util`:
   - Given an IETF language code, returns the best matching spaCy language code, or `None` if no match.
   - Uses the `langcodes` library for CLDR-based language matching with `max_distance=9`.
   - Special case: `"xx"` (spaCy's multi-language code) is handled directly — mapped to/from `"mul"` (the standard code for "multiple languages") for matching purposes.
   - Scans `spacy.lang` submodules to discover available languages.
   - Expected mappings include: `"en"` → `"en"`, `"fra"` → `"fr"`, `"iw"` → `"he"`, `"mo"` → `"ro"`, `"mul"` → `"xx"`, `"no"` → `"nb"`, `"pt-BR"` → `"pt"`, `"xx"` → `"xx"`, `"zh-Hans"` → `"zh"`. Codes with no close match (like `"zxx"`, `"zh-Hant"`) return `None`.

2. **`get_lang_class` integration**: When direct import of `spacy.lang.{lang}` fails, call `find_matching_language(lang)`. If a match is found, import `spacy.lang.{match}` instead. If no match, raise `ImportError` as before. Handle `LanguageTagError` from `langcodes` gracefully (treat as no match).

---

## Target 4: Registered Scoring Functions

Currently, each pipeline component's scoring logic is hardcoded as a `score()` method. We plan to make scoring functions configurable via a new `scorers` registry, so users can customize or replace scoring through the config file.

Typical usage: in a config, set `scorer = {"@scorers": "spacy.tagger_scorer.v1"}` to use the default scorer, or provide a custom scorer function.

### Requirements

1. **Scorers registry**: Add `scorers` to `spacy.util.registry` (a `catalogue` registry under `"spacy"`, `"scorers"`).

2. **Scoring functions and registry entries**: Each component type gets a standalone scoring function and a corresponding registry entry:
   - `spacy.tagger_scorer.v1` → calls `Scorer.score_token_attr(examples, "tag", **kwargs)`
   - `spacy.morphologizer_scorer.v1` → calls `Scorer.score_token_attr` for `"pos"` and `"morph"`, plus `Scorer.score_token_attr_per_feat` for `"morph"`, and merges results
   - `spacy.senter_scorer.v1` → calls `Scorer.score_spans(examples, "sents", ...)` with a `has_annotation` check for `SENT_START`, then removes `sents_per_type` from results
   - `spacy.textcat_scorer.v1` → calls `Scorer.score_cats(examples, "cats", multi_label=False, **kwargs)`
   - `spacy.textcat_multilabel_scorer.v1` → calls `Scorer.score_cats(examples, "cats", multi_label=True, **kwargs)`
   - `spacy.spancat_scorer.v1` → calls `Scorer.score_spans` with span-group-specific defaults
   - `spacy.ner_scorer.v1` → calls `get_ner_prf(examples, **kwargs)`
   - `spacy.entity_linker_scorer.v1` → calls `Scorer.score_links(examples, negative_labels=[EntityLinker.NIL], **kwargs)`
   - Each registry entry is a factory function (no arguments) that returns the scoring function.

3. **`scorer` parameter on components**: Every component factory (`tagger`, `morphologizer`, `senter`, `sentencizer`, `entity_linker`, `textcat`, `textcat_multilabel`, `spancat`, `ner`, `beam_ner`) gains a `scorer: Optional[Callable]` parameter with a default config value referencing the appropriate registry entry. The `sentencizer` shares sentence-boundary scoring logic with `senter` and should use `{"@scorers": "spacy.senter_scorer.v1"}` as its default scorer config. The component `__init__` stores `self.scorer = scorer`.

4. **`Pipe.score()` dispatch**: The base `Pipe.score()` method checks for `self.scorer`: if it exists and is not None, delegates scoring to it, passing the examples and any relevant component configuration. Component-specific `score()` methods that previously existed are replaced by this unified dispatch through the base class.

5. **`TrainablePipe` declaration**: Add `scorer` as a public attribute on the `TrainablePipe` Cython extension type declaration.

---

## Target 5: Component Overwrite and Extend Settings

Pipeline components currently always overwrite existing annotations. When composing multiple components or processing pre-annotated documents, users need control over whether existing annotations are preserved. We plan to add an `overwrite` setting (and for the morphologizer, an additional `extend` setting) that controls annotation behavior.

Typical usage: with `overwrite=False`, a tagger will skip tokens that already have a tag; with `extend=True` on the morphologizer, new morphological features are merged with existing ones rather than replacing them.

### Requirements

1. **`overwrite` parameter**: Added to the following components' factories and `__init__`:
   - `tagger`: default `False`
   - `senter` (SentenceRecognizer): default `False`
   - `sentencizer`: default `False`
   - `morphologizer`: default `True`
   - `entity_linker`: default `True`
   - For `TrainablePipe` subclasses (`tagger`, `senter`, `morphologizer`, `entity_linker`): stored in `self.cfg["overwrite"]`. For `Sentencizer` (a `Pipe` subclass without `cfg`): stored as a direct instance attribute `self.overwrite`.

2. **`extend` parameter** (morphologizer only): default `False`, stored in `self.cfg["extend"]`.

3. **Annotation behavior in `set_annotations`**:
   - **Tagger** (`set_annotations`): only set `token.tag` when the token has no existing tag annotation or `overwrite` is True.
   - **SentenceRecognizer** (`set_annotations`): only set `sent_start` when the token has no existing sentence start annotation or `overwrite` is True.
   - **Sentencizer** (`set_annotations`): only set `sent_start` when the token has no existing sentence start annotation or `overwrite` is True.
   - **Morphologizer** (`set_annotations`): morph is set when the token has no existing morph annotation, or `overwrite` is True, or `extend` is True. A token is considered to have an existing morph annotation if its internal morph attribute is non-zero (i.e., not the default unset state); a morph explicitly set to the empty/unspecified value (e.g., `"_"` in CoNLL-U notation) counts as an existing annotation and will not be overwritten when `overwrite` is False. POS is set when the token has no existing POS annotation or `overwrite` is True. When both `overwrite` and `extend` are True, the morphologizer's predicted features overwrite any conflicting existing features while preserving non-conflicting ones. When only `extend` is True (without `overwrite`), existing features are preserved and only new feature types are added. When only `overwrite` is True (without `extend`), existing morph is fully replaced.

---

## Target 6: Morphological Feature Micro-PRF Scoring

The `Scorer.score_morph_per_feat` method currently only returns per-feature PRF scores. We plan to extend it to also compute and return micro-averaged precision, recall, and F-score across all morphological features.

Typical usage: scoring results now include `morph_micro_p`, `morph_micro_r`, and `morph_micro_f` keys alongside the existing `morph_per_feat`.

### Requirements

1. **`Scorer.score_morph_per_feat` (static method `score_token_attr_per_feat`)** now returns additional keys:
   - `{attr}_micro_p`: micro-averaged precision across all feature types
   - `{attr}_micro_r`: micro-averaged recall across all feature types
   - `{attr}_micro_f`: micro-averaged F-score across all feature types
   - These are computed by accumulating a single `PRFScore` object across all feature types (each feature type's predicted and gold sets are scored into the same micro accumulator).
   - When no data is present (all per-feat values are empty), all micro scores are `None`.
   - The existing `{attr}_per_feat` key continues to be returned.

---

## Target 7: Tokenizer Prefix/Suffix Handling Fix

The tokenizer's affix-splitting logic has a bug that causes incorrect results when prefix and suffix patterns overlap — specifically, when a suffix pattern's lookbehind assertion references characters that were matched by a prefix pattern. This can cause the tokenizer to either miss a suffix split or produce incorrect token boundaries.

Typical usage: tokenizing `"a10."` with a prefix rule `a(?=.)` and suffix rules `(?<=\w)\.` and `(?<=a)\d+\.` should correctly produce `["a", "10", "."]` — but currently the overlapping patterns cause an incorrect split.

### Requirements

1. **`Tokenizer._split_affixes` fix**: Fix the suffix matching in the tokenizer's affix-splitting logic so that overlapping prefix and suffix patterns are handled correctly. After the fix, the `Tokenizer.explain()` output must be consistent with the actual tokenization. The fix must not break any existing tokenization behavior for standard prefix/suffix patterns.

---

## Completion Criteria

- All new classes, functions, and enum types importable from their documented paths
- Floret vectors: `Mode` enum, extended `Vectors.__init__`, `get_batch`, `_get_ngrams`, read-only behavior, serialization all working
- `nlp()` and `nlp.pipe()` accept both `str` and `Doc` inputs
- `find_matching_language` resolves IETF codes to spaCy languages
- `scorers` registry populated with all standard scoring functions
- All affected pipeline components accept `scorer` and `overwrite` parameters
- Morphologizer supports `extend` parameter with correct feature merging
- `score_token_attr_per_feat` returns micro PRF scores
- Tokenizer correctly handles overlapping prefix/suffix patterns (e.g., `"a10."` → `["a", "10", "."]`)
- Existing APIs remain unchanged (backward compatibility)
