# Full-Text Document Search Engine

## Overview

Build a full-text document search engine as a multi-package Python project. The engine must index a corpus of 30 JSON documents, support boolean queries with proper operator precedence, TF-IDF and BM25 ranking, phrase queries, field-specific search, wildcard prefix queries, range queries, and faceted aggregation.

## Project Structure

Create the following 5 Python packages under `/app/`:

```
/app/
  main.py              # Entry point, delegates to cli_app
  config.json          # Configuration (already provided)
  corpus/              # 30 JSON documents (already provided)
  tokenizer/
    __init__.py
    tokenizer.py       # Tokenization, stemming, normalization
  indexer/
    __init__.py
    indexer.py          # Inverted index construction & persistence
  query_parser/
    __init__.py
    parser.py           # Boolean query parsing to AST
  ranker/
    __init__.py
    ranker.py           # TF-IDF and BM25 scoring
  cli_app/
    __init__.py
    cli.py              # CLI interface with subcommands
  output/               # Directory for index file and query results
```

## Document Format

Each document in `/app/corpus/` is a JSON file with fields:
- `id` (string): Unique document identifier
- `title` (string): Document title
- `body` (string): Document body text
- `author` (string): Author name
- `tags` (list of strings): Tag keywords
- `year` (int): Publication year
- `category` (string): Category name

## Package Requirements

### 1. tokenizer/ — Text Tokenization and Normalization

- Apply Unicode NFC normalization before tokenization
- Tokenize on word boundaries (split on non-alphanumeric characters)
- Convert to lowercase
- Remove tokens shorter than `min_token_length` from config (default 2)
- Remove stop words listed in `config.json`
- Implement simplified Porter stemming (handle common suffixes: -ing, -tion, -ly, -ed, -er, -est, -ness, -ment, -able, -ible, -ous, -ive, -ful, -less, -ize, -ise, -al, -ial)
  - Only strip suffix if remaining stem has >= 3 characters
  - For -ing: if stem ends in doubled consonant (e.g., "running" -> "runn" -> "run"), remove the double
  - For -ed: if stem ends in doubled consonant, remove the double
  - Apply stemming only when config `stemming` is true
- Detect and preserve special tokens: email addresses (user@domain.tld) and URLs (http/https)
- Generate n-grams (bigrams and trigrams) from token sequences

### 2. indexer/ — Inverted Index Construction and Persistence

- Build an inverted index from all documents in the corpus directory
- **Position-aware indexing**: For each term, store the list of positions where it appears in each document (required for phrase queries)
- **Field-based indexing**: Index `title`, `body`, `tags` (join list with space), and `author` as separate fields
- Store document frequency (df) for each term and total collection statistics (number of documents, average document length per field)
- **Index serialization**: Save index to JSON file and load it back
- **Incremental updates**: Support adding a new document to an existing index (update postings, document frequencies, and collection stats)
- **Document removal**: Support removing a document from the index

### 3. query_parser/ — Boolean Query Parsing

- Parse boolean queries with operators: AND, OR, NOT
- **Operator precedence**: NOT (highest) > AND > OR (lowest)
- Support parentheses for grouping: `python AND (web OR api)`
- **Phrase queries**: `"machine learning"` matches terms appearing consecutively in that order
- **Field-specific queries**: `title:python`, `body:"web framework"`
- **Wildcard prefix queries**: `pyth*` matches all terms starting with "pyth"
- **Range queries**: `year:[2022 TO 2024]` matches documents with year between 2022 and 2024 inclusive
- Parse queries into an AST (Abstract Syntax Tree), then evaluate the AST against the index to produce a set of matching document IDs

### 4. ranker/ — Document Scoring and Ranking

- **TF-IDF scoring**: term frequency * inverse document frequency
  - TF: `1 + log(tf)` if tf > 0, else 0 (log-normalized TF)
  - IDF: `log(N / df)` where N is total documents, df is document frequency
- **BM25 scoring** (default):
  - `score = IDF * (tf * (k1 + 1)) / (tf + k1 * (1 - b + b * dl/avgdl))`
  - IDF for BM25: `log((N - df + 0.5) / (df + 0.5) + 1)`
  - k1 and b from config (defaults: k1=1.2, b=0.75)
- **Field boosting**: Multiply field scores by boost weights from config (title: 3.0, body: 1.0, tags: 2.0, author: 1.5)
- **Score combination**: Sum boosted field scores for final document score
- **Faceted aggregation**: Given a set of matching document IDs and a field name (e.g., "category"), count documents per unique field value

### 5. cli_app/ — CLI Interface

Implement these subcommands via `python3 /app/main.py <subcommand>`:

- **`index`**: `--corpus-dir DIR --index-file FILE [--config FILE]`
  Build index from corpus directory and save to index file.

- **`query`**: `QUERY --index-file FILE [--top N] [--format json|text|csv] [--scorer bm25|tfidf] [--config FILE]`
  Search the index. Default: top 10, text format, bm25 scorer.
  - Text format: one line per result: `rank. [score] title (id)`
  - JSON format: list of objects with rank, score, id, title
  - CSV format: header row then data rows with rank,score,id,title

- **`info`**: `--index-file FILE`
  Show index statistics: total documents, total unique terms, average document length per field.

- **`add`**: `--index-file FILE --doc-file FILE [--config FILE]`
  Add a single document (JSON file) to the existing index. Save updated index.

- **`facets`**: `FIELD --index-file FILE [--query QUERY] [--config FILE]`
  Show faceted counts for a field. If --query is provided, only count matching documents.

## Configuration

The file `/app/config.json` is already provided. Your code must load and respect:
- `stop_words`: list of words to exclude during tokenization
- `stemming`: boolean flag to enable/disable stemming
- `min_token_length`: minimum token length to keep
- `bm25_k1` and `bm25_b`: BM25 parameters
- `field_boosts`: dict mapping field names to boost multipliers

## Output Expectations

After running `python3 /app/main.py index --corpus-dir /app/corpus --index-file /app/output/index.json`:
- `/app/output/index.json` should contain the complete serialized index

Queries should produce correct ranked results. For example:
- `python3 /app/main.py query "python" --index-file /app/output/index.json --top 5 --format json`

## Constraints

- Python 3 standard library only (no external packages like nltk, whoosh, etc.)
- Do not use `eval()` or `exec()` to process user queries
- All source files must use UTF-8 encoding
- Index build for 30 documents must complete in under 10 seconds
- Any single query must return results in under 2 seconds
