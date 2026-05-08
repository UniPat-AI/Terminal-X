# NLP Pipeline Framework Enhancement Roadmap

## Overview

This library is an industrial-strength natural language processing framework that provides production-ready pipeline components for tokenization, part-of-speech tagging, dependency parsing, named entity recognition, and text classification. Its architecture is built around a configurable pipeline system where components can be composed, trained, and serialized independently.

---

## Goals

Our primary goal for this release is to introduce the **SpanCategorizer** — a new pipeline component that addresses a long-standing limitation of token-based entity recognition by enabling labeling of arbitrary and potentially overlapping spans of text. Unlike the existing entity recognizer which predicts single token-based tags (BILUO scheme), the span categorizer uses a two-stage architecture: a suggester proposes candidate spans, and a labeler predicts zero or more labels for each candidate. This opens up use cases like nested NER, phrase extraction, and any task where spans may overlap.

Alongside the span categorizer, we plan to enhance the training infrastructure with two important capabilities: (1) allowing pipeline components to set annotations on predicted documents during training, so that downstream components can use upstream predictions as features; and (2) making the text classification architectures resizable, so that new labels can be added to an already-trained classifier without starting over. We will also extend the entity recognizer to accept known incorrect annotations during training — enabling learning from partial or sparse data where only some entity boundaries are known to be wrong.

Finally, we plan to improve the CLI packaging workflow by auto-generating informative README files for pipeline packages, based on metadata from the model's `meta.json`.

The following capabilities are planned for this release:

- **Target 1: Span Categorizer Component** — A new pipeline component for labeling arbitrary, potentially overlapping spans of text
- **Target 2: Predicted Annotations During Training** — Allow components to set annotations on predicted docs during the training loop
- **Target 3: Resizable Text Classification Architectures** — New architecture versions that support adding labels after initialization
- **Target 4: NER Incorrect Span Annotations** — Extend the entity recognizer to learn from known-incorrect annotations
- **Target 5: Pipeline Package README Generation** — Auto-generate a formatted README from pipeline metadata

---

## Target 1: Span Categorizer Component

Named entity recognition works well for proper nouns and self-contained expressions, but it is fundamentally limited to non-overlapping, token-aligned spans using the BILUO tagging scheme. Many applied NLP tasks require extracting longer phrases, nested expressions, or overlapping spans — use cases where a token-level sequence labeler is the wrong tool. The span categorizer addresses this by separating span proposal from span labeling: a **suggester function** proposes candidate spans (which may overlap), and a **labeler model** predicts zero or more labels for each candidate. Predicted spans are stored in the `Doc.spans` container under a configurable key.

A typical usage: register the `"spancat"` factory in the pipeline, configure a suggester (e.g., n-gram based) and labels, train the component, then access predictions via `doc.spans[key]` where each entry is a `Span` with a label.

### Requirements

1. **N-gram Suggester** (`spacy.ngram_suggester.v1`): Register a function in `registry.misc` that, given a list of n-gram `sizes` (e.g. `[1, 2, 3]`), returns a callable `(docs: List[Doc], *, ops=None) -> Ragged`. The callable produces a `Ragged` array with two integer columns `(start, end)` representing candidate span offsets for each document.
   - For each document, generate all contiguous spans of each requested size. For a document of length `L` and a size `S`, generate `max(0, L - S + 1)` spans starting at positions `0, 1, ..., L-S`.
   - Spans for different sizes are concatenated in order (size 1 first, then size 2, etc.).
   - The `lengths` array of the `Ragged` output must contain one entry per document, indicating the total number of candidate spans for that document.
   - Empty documents produce zero spans. An `ops` keyword argument (defaulting to `get_current_ops()` if `None`) controls the backend.

2. **SpanCategorizer pipeline component**: Register a factory `"spancat"` on `Language` that creates and returns a `SpanCategorizer` instance. The factory must be registered with `assigns=["doc.spans"]`.
   - Factory default config:
     - `threshold`: `0.5`
     - `spans_key`: `"sc"`
     - `max_positive`: `None`
     - `model`: the `spacy.SpanCategorizer.v1` architecture (see below)
     - `suggester`: `spacy.ngram_suggester.v1` with `sizes=[1, 2, 3]`
   - Default score weights: `{"spans_sc_f": 1.0, "spans_sc_p": 0.0, "spans_sc_r": 0.0}`

3. **`SpanCategorizer` class** (subclass of `TrainablePipe`), importable from `spacy.pipeline`:
   - **Constructor** `__init__(self, vocab, model, suggester, name="spancat", *, spans_key="spans", threshold=0.5, max_positive=None)`:
     - Stores configuration in `self.cfg` dict with keys: `"labels"` (initially `[]`), `"spans_key"`, `"threshold"`, `"max_positive"`.
   - **`key`** property: returns `self.cfg["spans_key"]`.
   - **`add_label(label: str) -> int`**: Adds a label. Returns `0` if already present, `1` if newly added. Raises `ValueError` (using `Errors.E187`) if `label` is not a string. Once the component has been initialized (i.e., the model's output dimension is set), calling `add_label` with a new label will raise a `ValueError` because the model is not resizable.
   - **`labels`** property: returns a `tuple` of current labels.
   - **`label_data`** property: returns a `list` of current labels.
   - **`predict(docs)`**: Calls the suggester to get candidate span indices, then the model to get scores. Returns `(indices, scores)`.
   - **`set_annotations(docs, indices_scores)`**: For each doc, creates a `SpanGroup` (named `self.key`) containing spans whose predicted score meets the `threshold`. If `max_positive` is set, only the top-scoring labels per span are kept. Stores the group in `doc.spans[self.key]`.
   - **`update(examples, *, drop, sgd, losses)`**: Standard training update. Validates examples, gets suggestions, computes loss via `get_loss`, and backpropagates.
   - **`get_loss(examples, spans_scores)`**: Computes loss between predicted scores and gold labels from `example.reference.spans[self.key]`. Uses alignment via `get_aligned_spans_y2x` to map gold span boundaries to predicted span indices.
   - **`initialize(get_examples, *, nlp, labels)`**: Initializes the model. If `labels` is provided, adds them directly; otherwise extracts labels from `example.reference.spans[self.key]` in the training data. If no labels are present after initialization (neither provided via `labels` nor extracted from training data), raise a `ValueError`.
   - **`score(examples)`**: Delegates to `Scorer.score_spans` with appropriate settings (`multi_label=True`).

4. **SpanCategorizer architecture** (`spacy.SpanCategorizer.v1`): Register in `registry.architectures`. Takes `tok2vec`, `reducer`, and `scorer` sub-models. The architecture produces per-span feature vectors by combining token representations from `tok2vec` with candidate span indices from the suggester, reducing multi-token spans to fixed-size vectors via `reducer`, then scoring each span with `scorer`.

5. **Supporting layers** (register in `registry.layers`):
   - `spacy.LinearLogistic.v1`: chain of `Linear` → `Logistic`. Parameters: `nO`, `nI`.
   - `spacy.mean_max_reducer.v1`: concatenates `reduce_last`, `reduce_first`, `reduce_mean`, `reduce_max`, then passes through a `Maxout` layer with `hidden_size`, `normalize=True`, `dropout=0.0`.

6. **Extract spans layer** (`spacy.extract_spans.v1`): Register in `registry.layers`. A `Model[Tuple[Ragged, Ragged], Ragged]` that extracts subsequences from source token vectors using `(start, end)` indices. The forward pass indexes into the source array; the backward pass scatters gradients back.

7. **Export**: `SpanCategorizer` must be importable from `spacy.pipeline` (add to `spacy/pipeline/__init__.py`).

---

## Target 2: Predicted Annotations During Training

By default, pipeline components are updated in isolation during training — each component sees a raw `Doc` without predictions from earlier components. This prevents using upstream predictions as features for downstream components (e.g., using predicted dependency labels as input features for a tagger). We need a mechanism to let specified components set their annotations on predicted docs during the training loop.

After this change, passing `annotates=["parser"]` to `nlp.update()` would cause the parser to run inference on the predicted docs after its own update step, so that subsequent components see the parser's predictions as input features.

### Requirements

1. **`Language.update()` — new `annotates` parameter**: Add an `annotates: Iterable[str]` parameter (default: empty `SimpleFrozenList`) to the `update` method signature.
   - If a component's name is in `annotates`, that component must set its predictions on each `example.predicted` doc after being updated, so that downstream components see upstream annotations during training.
   - Annotation must happen in pipeline order.

2. **Training config integration**: Add `annotating_components` (type: `List[str]`, default: `[]`) to the training config schema (`ConfigSchemaTraining`) and to the default config.
   - The training loop must read `annotating_components` from the training config and pass it as `annotates` in every `nlp.update()` call.

---

## Target 3: Resizable Text Classification Architectures

The existing text classification architectures (`TextCatBOW.v1`, `TextCatCNN.v1`) cannot be resized after initialization, which means new labels cannot be added to an already-trained model. We need new architecture versions (`v2`) that wrap the output layer in a resizable container, allowing labels to be added post-training while preserving predictions for existing labels.

### Requirements

1. **New architecture `spacy.TextCatCNN.v2`**: Register in `registry.architectures`. Same signature as `v1` (`tok2vec`, `exclusive_classes`, `nO`). Key differences from `v1`:
   - The output layer must be resizable after initialization, allowing new labels to be added post-training.
   - For `exclusive_classes=True`: newly added labels must start with near-zero probability so that existing predictions are preserved immediately after resizing.
   - For `exclusive_classes=False`: newly added labels should start with neutral initial weights.
   - The model exposes `model.attrs["resize_output"]` — a callable that resizes the model to accommodate the new label count and updates the output dimension.

2. **New architecture `spacy.TextCatBOW.v2`**: Register in `registry.architectures`. Same signature as `v1` (`exclusive_classes`, `ngram_size`, `no_output_layer`, `nO`). Key differences:
   - The output layer must be resizable after initialization, following the same resize behavior as `TextCatCNN.v2`.
   - For `exclusive_classes=True` with output layer: newly added labels start with near-zero probability.
   - Exposes `model.attrs["resize_output"]` like `v2` CNN.
   - Sets `model.set_dim("nO", nO)` explicitly.

3. **Resize helper**: Implement a helper that resizes the output layer to accommodate a new number of labels and updates the model's output dimension accordingly.

4. **`TextCategorizer.add_label` resize integration**: After adding a label, if `self.model` has a `"resize_output"` attribute, call it to resize the model to the new label count. This allows adding labels after `nlp.initialize()`.

5. **Default config update**: Update the default model configs in `textcat.py` and `textcat_multilabel.py` to reference `v2` architectures instead of `v1`.

---

## Target 4: NER Incorrect Span Annotations

The entity recognizer currently requires complete gold-standard annotations — every token must be labeled. This prevents learning from partial or sparse data where only some entity boundaries are known (e.g., knowing that a span is definitely NOT a PERSON, without knowing what it actually is). We need to extend the NER to accept known-incorrect annotations via the `Doc.spans` container.

After this change, the NER can be configured with `incorrect_spans_key` pointing to a span group in `Doc.spans` that contains spans with labels representing **incorrect** annotations (e.g., a `Span` with label `"PERSON"` in the incorrect spans group means "this span is NOT a PERSON entity").

### Requirements

1. **Factory parameter**: Add `incorrect_spans_key: Optional[str] = None` to both the `"ner"` and `"beam_ner"` factory functions and their default configs.
   - Pass this value through to the `EntityRecognizer` constructor.

2. **Transition system integration**: The `BiluoPushDown` transition system (in `spacy/pipeline/_parser_internals/ner.pyx`) must accept an `incorrect_spans_key` parameter and store it as `self.cfg["neg_key"]`.
   - When creating gold states, if `neg_key` is set and the reference doc has spans under that key, those spans define **negative constraints**: the oracle must avoid predicting those specific (start, end, label) combinations.
   - The gold state struct must be extended to hold negative span information alongside the standard NER transitions.

3. **Deprecated format handling**: The old format for negative entities (label prefixed with `"!"`, e.g. `"!PERSON"`) must raise a clear `ValueError` during training, directing users to the new `incorrect_spans_key` approach.

---

## Target 5: Pipeline Package README Generation

The `spacy package` command currently produces a pipeline package without documentation. We want to auto-generate a nicely formatted `README.md` from the pipeline's `meta.json`, including a summary table, label scheme, and accuracy figures.

### Requirements

1. **`generate_readme(meta: Dict) -> str`** function in `spacy/cli/package.py`: Takes a pipeline meta dict and returns a Markdown-formatted README string using `wasabi.MarkdownRenderer`.
   - The README must include a summary table with: Name (`{lang}_{name}`), Version, spaCy version requirement, Default Pipeline, Components, Vectors info (`{keys} keys, {vectors} unique vectors ({width} dimensions)`), Sources, License, Author (linked if URL present).
   - If `meta` contains `"labels"`, append a "Label Scheme" section.
   - If `meta` contains `"performance"`, append an "Accuracy" section.
   - If `meta` contains `"description"`, prepend it before the table.
   - If `meta` contains `"notes"`, append them at the end.

2. **Integration with `package()` function**: After copying the pipeline files, if no `README.md` exists in the output directory, call `generate_readme(meta)` and write the result to both the package root and the inner model directory.

3. **Helper functions**:
   - `_format_sources(data)`: Format the sources list from meta. Each source can be a string or a dict with keys like `"name"`, `"url"`, `"author"`. Returns a formatted string with markdown links where applicable. Returns `"n/a"` if empty.
   - `_format_label_scheme(data)`: Format the label scheme from meta. Creates a markdown table per component showing the available labels. Returns `""` (empty string) if data is `None` or empty.
   - `_format_accuracy(data)`: Format performance metrics from meta. Creates a markdown table with metric names (uppercased) and their values (multiplied by 100, then formatted to 2 decimal places for floats). The `"speed"` key should be excluded from the table.

---

## Completion Criteria

- `SpanCategorizer` importable from `spacy.pipeline`, registered as `"spancat"` factory
- N-gram suggester registered as `spacy.ngram_suggester.v1` in `registry.misc`
- `Language.update()` accepts `annotates` parameter for setting annotations during training
- `annotating_components` available in training config schema
- `TextCatBOW.v2` and `TextCatCNN.v2` architectures registered and resizable
- `TextCategorizer.add_label()` resizes model when `resize_output` attribute is present
- NER factory accepts `incorrect_spans_key` parameter
- `BiluoPushDown` transition system handles negative span annotations
- `generate_readme()` produces valid Markdown README from pipeline meta
- All existing APIs remain unchanged (backward compatibility)
