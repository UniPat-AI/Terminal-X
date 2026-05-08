# Document Similarity & Clustering Pipeline

You are given a partially implemented document similarity and clustering pipeline in `/app/`. The pipeline consists of 5 interconnected Python modules that must work together to ingest documents, build an inverted index with TF-IDF scoring, detect near-duplicates via MinHash + LSH, cluster documents using union-find, and answer boolean queries with ranked retrieval.

## Architecture

The pipeline has these modules:

1. **`tokenizer.py`** — Document ingestion, text normalization, tokenization, stopword removal
2. **`inverted_index.py`** — Inverted index construction with TF-IDF scoring and cosine similarity
3. **`minhash_lsh.py`** — MinHash signature generation and Locality-Sensitive Hashing for near-duplicate detection
4. **`union_find.py`** — Union-Find (disjoint set) data structure with path compression and union-by-rank for document clustering
5. **`pipeline.py`** — Orchestrates: ingest → index → minhash → LSH → cluster → query → report

## Input Format

### Documents Directory
Text files (`*.txt`) in `/app/documents/` directory. Each file is a separate document. The filename (without extension) is the document ID.

### Queries File
JSON file at `/app/queries.json`:
```json
{
  "queries": [
    {"id": "q1", "type": "boolean", "expression": "machine AND learning"},
    {"id": "q2", "type": "boolean", "expression": "python OR java"},
    {"id": "q3", "type": "boolean", "expression": "data AND NOT noise"},
    {"id": "q4", "type": "tfidf", "terms": ["algorithm", "graph", "search"]},
    {"id": "q5", "type": "boolean", "expression": "(neural AND network) OR deep"},
    {"id": "q6", "type": "tfidf", "terms": ["cluster", "similarity"]}
  ]
}
```

## Requirements

### Module 1: Tokenizer (`tokenizer.py`)

- `tokenize_document(text: str) -> list[str]`: Convert to lowercase, split on non-alphanumeric chars, remove stopwords, remove tokens with length <= 1
- Stopwords list: `{"the", "a", "an", "is", "are", "was", "were", "be", "been", "being", "have", "has", "had", "do", "does", "did", "will", "would", "could", "should", "may", "might", "shall", "can", "need", "dare", "ought", "used", "to", "of", "in", "for", "on", "with", "at", "by", "from", "as", "into", "through", "during", "before", "after", "above", "below", "between", "out", "off", "over", "under", "again", "further", "then", "once", "here", "there", "when", "where", "why", "how", "all", "both", "each", "few", "more", "most", "other", "some", "such", "no", "nor", "not", "only", "own", "same", "so", "than", "too", "very", "just", "because", "but", "and", "or", "if", "while", "about", "up", "that", "this", "it", "its", "he", "she", "they", "them", "we", "you", "i", "me", "my", "your", "his", "her", "their", "our", "what", "which", "who", "whom"}`
- `ingest_documents(directory: str) -> dict[str, list[str]]`: Read all `*.txt` files, return `{doc_id: tokens_list}`. Document ID is filename without `.txt` extension.
- **Critical**: Empty documents (empty string or only whitespace) should produce an empty token list `[]`. Documents with only stopwords should also produce `[]`.
- `compute_term_frequencies(tokens: list[str]) -> dict[str, int]`: Count occurrences of each token.

### Module 2: Inverted Index (`inverted_index.py`)

- `InvertedIndex` class:
  - `add_document(doc_id: str, tokens: list[str])`: Add document to index. Skip documents with empty token lists (but still track them as known docs).
  - `get_postings(term: str) -> list[tuple[str, int]]`: Return list of `(doc_id, term_frequency)` pairs for a term, sorted by doc_id.
  - `document_frequency(term: str) -> int`: Number of documents containing the term.
  - `total_documents() -> int`: Total documents added (including empty ones).
  - `vocabulary_size() -> int`: Number of unique terms in the index.
  - `compute_tfidf(doc_id: str, term: str) -> float`: Compute TF-IDF score using:
    - **TF** = `log(1 + raw_term_frequency)`
    - **IDF** = `log(N / df)` where N = total documents, df = document frequency of the term
    - **TF-IDF** = TF * IDF
    - If the term is not in the document or df=0, return 0.0
  - `get_tfidf_vector(doc_id: str) -> dict[str, float]`: Return {term: tfidf_score} for all terms in the document.
  - `cosine_similarity(doc_id1: str, doc_id2: str) -> float`: Compute cosine similarity between L2-normalized TF-IDF vectors of two documents. If either document has no terms, return 0.0.
    - **Critical**: First compute TF-IDF vectors, then compute cosine similarity as `dot(v1, v2) / (||v1|| * ||v2||)`. L2 norm = sqrt(sum of squared values).
  - `boolean_query(expression: str) -> set[str]`: Parse and evaluate boolean expressions supporting AND, OR, NOT, and parentheses.
    - `term1 AND term2`: intersection of posting lists
    - `term1 OR term2`: union of posting lists
    - `NOT term`: all doc_ids minus posting list of term
    - `(expr)`: grouping with parentheses
    - Operator precedence: NOT > AND > OR (standard boolean precedence)
    - Terms are lowercased before lookup
  - `ranked_query(terms: list[str], top_k: int = 10) -> list[tuple[str, float]]`: For each document, sum TF-IDF scores for the given terms. Return top-k documents sorted by score descending, then by doc_id ascending for ties. Return `(doc_id, score)` pairs. Skip documents with score 0.
  - `get_index_stats() -> dict`: Return `{"total_documents": N, "vocabulary_size": V, "avg_document_length": float, "total_tokens": int}` where avg_document_length = total tokens / total documents (including empty docs in denominator).

### Module 3: MinHash + LSH (`minhash_lsh.py`)

- `MinHashSignature` class:
  - `__init__(self, num_hashes: int = 128)`: Initialize with `num_hashes` hash functions.
  - Hash function family: `h_i(x) = (a_i * x + b_i) mod p mod num_buckets` where:
    - `p` = 2147483647 (Mersenne prime 2^31 - 1)
    - `a_i` = `(i + 1) * 1000003` (for i from 0 to num_hashes-1)
    - `b_i` = `(i + 1) * 573259`
    - `num_buckets` = 2**31 - 1 (same as p)
    - `x` = hash(token) using Python's built-in `hash()` — BUT since Python hash is non-deterministic across runs, use `hashlib.md5(token.encode()).hexdigest()` converted to int: `int(hashlib.md5(token.encode()).hexdigest(), 16)`
  - `compute_signature(tokens: list[str]) -> list[int]`: For each hash function, compute the minimum hash value across all tokens. For empty token lists, return `[2**31 - 1] * num_hashes` (all max values).
  - `estimate_similarity(sig1: list[int], sig2: list[int]) -> float`: Jaccard similarity estimate = fraction of positions where sig1[i] == sig2[i].

- `LSH` class:
  - `__init__(self, num_hashes: int = 128, num_bands: int = 16)`: Initialize with b bands of r=num_hashes/num_bands rows each. `num_hashes` must be divisible by `num_bands`.
  - Threshold approximation: `t ≈ (1/b)^(1/r)` where b=num_bands, r=rows_per_band.
  - `index_signature(doc_id: str, signature: list[int])`: For each band, hash the sub-signature (tuple of r values) and store in the band's bucket dictionary.
  - `query_candidates(signature: list[int]) -> set[str]`: Return all doc_ids that share at least one bucket in any band. Do NOT include the query document itself if it was indexed.
  - `get_candidate_pairs() -> set[frozenset[str]]`: Return all unique candidate pairs (as frozensets of 2 doc_ids) that share at least one bucket.
  - `get_lsh_stats() -> dict`: Return `{"num_bands": b, "rows_per_band": r, "threshold": float, "total_indexed": int, "candidate_pairs": int}`.

### Module 4: Union-Find (`union_find.py`)

- `UnionFind` class:
  - `__init__(self)`: Initialize empty structure.
  - `make_set(x)`: Create a new set containing only x. If x already exists, do nothing.
  - `find(x) -> x_root`: Find the representative of x's set with **path compression** (every node on the path points directly to root after find).
  - `union(x, y) -> bool`: Merge sets of x and y using **union-by-rank**. Return True if a merge happened, False if x and y were already in the same set. If ranks are equal, the first argument x's root becomes the new root and its rank increases.
  - `connected(x, y) -> bool`: Check if x and y are in the same set.
  - `get_clusters() -> dict[str, list[str]]`: Return `{representative: sorted_members_list}`. Each cluster's members are sorted alphabetically.
  - `num_clusters() -> int`: Number of distinct clusters.
  - `cluster_sizes() -> list[int]`: List of cluster sizes, sorted descending.
  - `get_cluster_of(x) -> list[str]`: Return sorted list of all members in x's cluster.

### Module 5: Pipeline (`pipeline.py`)

- `run_pipeline(documents_dir: str, queries_file: str, output_dir: str, num_hashes: int = 128, num_bands: int = 16, similarity_threshold: float = 0.5)` → writes all output files
- Pipeline steps:
  1. **Ingest**: Read all `.txt` documents, tokenize
  2. **Index**: Build inverted index, compute TF-IDF for all doc-term pairs
  3. **MinHash**: Compute signatures for all documents
  4. **LSH**: Index all signatures, find candidate pairs
  5. **Cluster**: For each candidate pair, compute MinHash similarity. If >= `similarity_threshold`, merge via union-find. Also merge documents with exact same token set.
  6. **Query**: Process all queries from queries_file
  7. **Report**: Write output JSON files

- Output files in `/app/output/`:

  **`index_stats.json`**:
  ```json
  {
    "total_documents": 12,
    "vocabulary_size": 345,
    "avg_document_length": 45.2,
    "total_tokens": 542,
    "top_terms": [
      {"term": "data", "df": 8, "total_tf": 24},
      ...
    ],
    "top_tfidf_pairs": [
      {"doc_id": "doc1", "term": "quantum", "tfidf": 2.45},
      ...
    ]
  }
  ```
  - `top_terms`: Top 20 terms by document frequency (ties broken by term alphabetically ascending), each with df and total_tf (sum of tf across all docs).
  - `top_tfidf_pairs`: Top 20 (doc_id, term) pairs by TF-IDF score (ties broken by doc_id then term alphabetically ascending).

  **`similarity_matrix.json`**:
  ```json
  {
    "cosine_similarities": [
      {"doc1": "a", "doc2": "b", "cosine_sim": 0.85, "minhash_sim": 0.78},
      ...
    ],
    "num_pairs": 66,
    "avg_cosine_similarity": 0.32,
    "max_cosine_pair": {"doc1": "a", "doc2": "b", "similarity": 0.85},
    "min_nonzero_cosine_pair": {"doc1": "c", "doc2": "d", "similarity": 0.02}
  }
  ```
  - `cosine_similarities`: ALL document pairs (including zero similarity), sorted by cosine_sim descending, then doc1 ascending, then doc2 ascending. Each pair listed once with doc1 < doc2 alphabetically.
  - Similarities rounded to 6 decimal places.

  **`clusters.json`**:
  ```json
  {
    "num_clusters": 5,
    "clusters": [
      {
        "cluster_id": 0,
        "representative": "doc_a",
        "members": ["doc_a", "doc_b", "doc_c"],
        "size": 3,
        "avg_internal_similarity": 0.72
      },
      ...
    ],
    "cluster_sizes": [3, 2, 1, 1, 1],
    "singleton_count": 3,
    "lsh_stats": {
      "num_bands": 16,
      "rows_per_band": 8,
      "threshold": 0.59,
      "candidate_pairs": 12,
      "total_indexed": 12
    }
  }
  ```
  - Clusters sorted by size descending, then by representative name ascending for ties.
  - `cluster_id`: sequential starting from 0.
  - `avg_internal_similarity`: average MinHash similarity between all pairs within the cluster. For singleton clusters, this is 1.0.
  - `singleton_count`: number of clusters with exactly 1 member.

  **`query_results.json`**:
  ```json
  {
    "results": [
      {
        "query_id": "q1",
        "type": "boolean",
        "expression": "machine AND learning",
        "matching_docs": ["doc1", "doc3"],
        "num_matches": 2
      },
      {
        "query_id": "q4",
        "type": "tfidf",
        "terms": ["algorithm", "graph", "search"],
        "ranked_results": [
          {"doc_id": "doc5", "score": 3.21},
          {"doc_id": "doc2", "score": 1.87}
        ],
        "num_results": 2
      },
      ...
    ]
  }
  ```
  - Boolean query results: `matching_docs` sorted alphabetically, `num_matches` count.
  - TF-IDF query results: `ranked_results` sorted by score descending (top 10), scores rounded to 6 decimal places.

## Input Files

Given documents in `/app/documents/`:
- `algorithms.txt` — Text about sorting algorithms, graph traversal, dynamic programming
- `machine_learning.txt` — Text about neural networks, training, classification
- `databases.txt` — Text about SQL, indexing, query optimization
- `web_dev.txt` — Text about HTML, CSS, JavaScript, frameworks
- `data_science.txt` — Text about statistics, data analysis, machine learning applications
- `algorithms_advanced.txt` — Text about advanced algorithms (very similar to algorithms.txt, ~80% token overlap)
- `ml_deep.txt` — Text about deep learning (similar to machine_learning.txt, ~70% overlap)
- `security.txt` — Text about encryption, authentication, vulnerabilities
- `networking.txt` — Text about protocols, TCP/IP, routing
- `cloud_computing.txt` — Text about cloud services, containers, microservices
- `empty_doc.txt` — Empty file (0 bytes)
- `stopwords_only.txt` — Contains only stopwords: "the a an is are was were"

Queries in `/app/queries.json`.

## Skeleton Code

Each module has class/function signatures with `# TODO` markers. Implement all TODO sections. Do not change existing interfaces (function signatures, class names, dataclass fields).

## Running

```bash
python3 /app/pipeline.py /app/documents/ /app/queries.json /app/output/
```

Processes all documents, builds index, computes similarities, clusters documents, runs queries, and writes all output files.
