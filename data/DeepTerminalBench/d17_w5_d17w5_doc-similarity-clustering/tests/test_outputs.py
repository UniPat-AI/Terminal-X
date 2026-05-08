"""
Comprehensive tests for Document Similarity & Clustering Pipeline.
Tests validate output files and module behavior without importing solution code.
"""
import json
import math
import os
import sys
import hashlib

import pytest

sys.path.insert(0, "/app")

OUTPUT_DIR = "/app/output"
DOCUMENTS_DIR = "/app/documents"

ALL_DOC_IDS = sorted([
    "algorithms", "algorithms_advanced", "cloud_computing", "data_science",
    "databases", "empty_doc", "machine_learning", "ml_deep",
    "networking", "security", "stopwords_only", "web_dev"
])

NON_EMPTY_DOC_IDS = sorted([
    "algorithms", "algorithms_advanced", "cloud_computing", "data_science",
    "databases", "machine_learning", "ml_deep", "networking",
    "security", "web_dev"
])


def load_json(filename):
    path = os.path.join(OUTPUT_DIR, filename)
    assert os.path.exists(path), f"Output file {filename} does not exist"
    with open(path) as f:
        return json.load(f)


# ============================================================
# Pipeline execution check
# ============================================================

class TestPipelineExecution:
    def test_pipeline_ran(self):
        """Pipeline produced output directory with files."""
        assert os.path.isdir(OUTPUT_DIR), "Output directory does not exist"
        expected_files = ["index_stats.json", "similarity_matrix.json",
                          "clusters.json", "query_results.json"]
        for f in expected_files:
            assert os.path.exists(os.path.join(OUTPUT_DIR, f)), \
                f"Missing output file: {f}"

    def test_all_output_files_valid_json(self):
        """All output files are valid JSON."""
        for f in ["index_stats.json", "similarity_matrix.json",
                   "clusters.json", "query_results.json"]:
            data = load_json(f)
            assert isinstance(data, dict), f"{f} is not a JSON object"


# ============================================================
# Tokenizer tests
# ============================================================

class TestTokenizer:
    def test_tokenizer_module_exists(self):
        from tokenizer import tokenize_document
        assert callable(tokenize_document)

    def test_tokenize_basic(self):
        from tokenizer import tokenize_document
        tokens = tokenize_document("Hello World! This is a test.")
        assert "hello" in tokens
        assert "world" in tokens
        assert "test" in tokens
        # stopwords removed
        assert "this" not in tokens
        assert "is" not in tokens
        assert "a" not in tokens

    def test_tokenize_empty(self):
        from tokenizer import tokenize_document
        tokens = tokenize_document("")
        assert tokens == []

    def test_tokenize_only_stopwords(self):
        from tokenizer import tokenize_document
        tokens = tokenize_document("the a an is are was were")
        assert tokens == []

    def test_tokenize_single_char_removed(self):
        from tokenizer import tokenize_document
        tokens = tokenize_document("I am a big x fan")
        # "I", "a", "x" are length<=1 or stopwords
        assert "x" not in tokens
        assert "big" in tokens
        assert "fan" in tokens

    def test_tokenize_special_chars(self):
        from tokenizer import tokenize_document
        tokens = tokenize_document("data-driven, AI-powered systems!")
        assert "data" in tokens
        assert "driven" in tokens
        assert "ai" in tokens
        assert "powered" in tokens
        assert "systems" in tokens

    def test_compute_term_frequencies(self):
        from tokenizer import compute_term_frequencies
        tokens = ["hello", "world", "hello", "test", "hello"]
        tf = compute_term_frequencies(tokens)
        assert tf["hello"] == 3
        assert tf["world"] == 1
        assert tf["test"] == 1

    def test_ingest_documents_count(self):
        from tokenizer import ingest_documents
        docs = ingest_documents(DOCUMENTS_DIR)
        assert len(docs) == 12, f"Expected 12 documents, got {len(docs)}"
        for doc_id in ALL_DOC_IDS:
            assert doc_id in docs, f"Missing document: {doc_id}"

    def test_ingest_empty_doc(self):
        from tokenizer import ingest_documents
        docs = ingest_documents(DOCUMENTS_DIR)
        assert docs["empty_doc"] == []

    def test_ingest_stopwords_only_doc(self):
        from tokenizer import ingest_documents
        docs = ingest_documents(DOCUMENTS_DIR)
        assert docs["stopwords_only"] == []


# ============================================================
# Inverted Index tests
# ============================================================

class TestInvertedIndex:
    def test_index_module_exists(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        assert hasattr(idx, "add_document")

    def test_add_and_retrieve(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello", "world", "hello"])
        idx.add_document("doc2", ["hello", "test"])
        postings = idx.get_postings("hello")
        doc_ids = [p[0] for p in postings]
        assert "doc1" in doc_ids
        assert "doc2" in doc_ids

    def test_document_frequency(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello", "world"])
        idx.add_document("doc2", ["hello", "test"])
        idx.add_document("doc3", ["test", "world"])
        assert idx.document_frequency("hello") == 2
        assert idx.document_frequency("world") == 2
        assert idx.document_frequency("test") == 2
        assert idx.document_frequency("nonexistent") == 0

    def test_total_documents_includes_empty(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello"])
        idx.add_document("empty", [])
        assert idx.total_documents() == 2

    def test_vocabulary_size(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello", "world", "hello"])
        idx.add_document("doc2", ["hello", "test"])
        assert idx.vocabulary_size() == 3  # hello, world, test

    def test_tfidf_computation(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["data", "data", "data", "algo"])
        idx.add_document("doc2", ["data", "algo", "algo"])
        # TF("data", doc1) = log(1+3) = log(4)
        # IDF("data") = log(2/2) = 0
        # TF-IDF = log(4) * 0 = 0 -- both docs have "data"
        tfidf_data = idx.compute_tfidf("doc1", "data")
        assert tfidf_data == 0.0, f"Both docs have 'data', IDF=log(2/2)=0"

    def test_tfidf_unique_term(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["unique", "common"])
        idx.add_document("doc2", ["common", "other"])
        # TF("unique", doc1) = log(1+1) = log(2)
        # IDF("unique") = log(2/1) = log(2)
        tfidf = idx.compute_tfidf("doc1", "unique")
        expected = math.log(2) * math.log(2)
        assert abs(tfidf - expected) < 1e-6

    def test_tfidf_missing_term(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello"])
        assert idx.compute_tfidf("doc1", "missing") == 0.0

    def test_cosine_similarity_identical(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello", "world", "unique1"])
        idx.add_document("doc2", ["hello", "world", "unique1"])
        idx.add_document("doc3", ["other", "stuff", "unique2"])
        sim = idx.cosine_similarity("doc1", "doc2")
        assert abs(sim - 1.0) < 1e-6, f"Identical docs should have sim=1.0, got {sim}"

    def test_cosine_similarity_disjoint(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello", "world"])
        idx.add_document("doc2", ["foo", "bar"])
        idx.add_document("doc3", ["baz", "qux"])
        sim = idx.cosine_similarity("doc1", "doc2")
        # disjoint terms, but IDF affects this
        # both terms in doc1 have df=1, N=3 => IDF=log(3)
        # both terms in doc2 have df=1, N=3 => IDF=log(3)
        # no shared terms => dot product = 0
        assert sim == 0.0

    def test_cosine_similarity_empty_doc(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("doc1", ["hello"])
        idx.add_document("empty", [])
        sim = idx.cosine_similarity("doc1", "empty")
        assert sim == 0.0

    def test_boolean_query_and(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["machine", "learning", "data"])
        idx.add_document("d2", ["machine", "tool"])
        idx.add_document("d3", ["learning", "process"])
        result = idx.boolean_query("machine AND learning")
        assert result == {"d1"}

    def test_boolean_query_or(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["python"])
        idx.add_document("d2", ["java"])
        idx.add_document("d3", ["ruby"])
        result = idx.boolean_query("python OR java")
        assert result == {"d1", "d2"}

    def test_boolean_query_not(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["data", "noise"])
        idx.add_document("d2", ["data", "clean"])
        idx.add_document("d3", ["noise", "other"])
        result = idx.boolean_query("data AND NOT noise")
        assert result == {"d2"}

    def test_boolean_query_parentheses(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["neural", "network"])
        idx.add_document("d2", ["deep", "learning"])
        idx.add_document("d3", ["neural", "science"])
        idx.add_document("d4", ["other"])
        result = idx.boolean_query("(neural AND network) OR deep")
        assert result == {"d1", "d2"}

    def test_boolean_query_precedence(self):
        """NOT > AND > OR precedence."""
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["alpha", "beta"])
        idx.add_document("d2", ["alpha", "gamma"])
        idx.add_document("d3", ["beta", "gamma"])
        idx.add_document("d4", ["delta"])
        # "alpha AND beta OR gamma" => (alpha AND beta) OR gamma
        result = idx.boolean_query("alpha AND beta OR gamma")
        # (alpha AND beta) = {d1}, gamma = {d2, d3}
        # union = {d1, d2, d3}
        assert result == {"d1", "d2", "d3"}

    def test_ranked_query_basic(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["algo", "algo", "graph"])
        idx.add_document("d2", ["graph", "search"])
        idx.add_document("d3", ["other", "stuff"])
        results = idx.ranked_query(["algo", "graph"])
        assert len(results) > 0
        # d1 should rank highest (has both terms with higher tf)
        assert results[0][0] == "d1"

    def test_ranked_query_zero_score_excluded(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["hello"])
        idx.add_document("d2", ["world"])
        results = idx.ranked_query(["hello"])
        doc_ids = [r[0] for r in results]
        assert "d1" in doc_ids
        assert "d2" not in doc_ids

    def test_index_stats(self):
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["hello", "world"])
        idx.add_document("d2", ["hello"])
        idx.add_document("d3", [])
        stats = idx.get_index_stats()
        assert stats["total_documents"] == 3
        assert stats["vocabulary_size"] == 2
        assert stats["total_tokens"] == 3
        assert abs(stats["avg_document_length"] - 1.0) < 1e-6  # 3/3


# ============================================================
# MinHash + LSH tests
# ============================================================

class TestMinHashLSH:
    def test_minhash_module_exists(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=16)
        assert hasattr(mh, "compute_signature")

    def test_minhash_signature_length(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=64)
        sig = mh.compute_signature(["hello", "world"])
        assert len(sig) == 64

    def test_minhash_empty_tokens(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=16)
        sig = mh.compute_signature([])
        assert len(sig) == 16
        assert all(v == 2**31 - 1 for v in sig)

    def test_minhash_deterministic(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=32)
        sig1 = mh.compute_signature(["hello", "world", "test"])
        sig2 = mh.compute_signature(["hello", "world", "test"])
        assert sig1 == sig2

    def test_minhash_similarity_identical(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=128)
        tokens = ["hello", "world", "test", "data"]
        sig = mh.compute_signature(tokens)
        sim = mh.estimate_similarity(sig, sig)
        assert sim == 1.0

    def test_minhash_similarity_disjoint(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=128)
        sig1 = mh.compute_signature(["aaa", "bbb", "ccc", "ddd", "eee"])
        sig2 = mh.compute_signature(["fff", "ggg", "hhh", "iii", "jjj"])
        sim = mh.estimate_similarity(sig1, sig2)
        # Disjoint sets should have low similarity
        assert sim < 0.3

    def test_minhash_similarity_overlapping(self):
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=128)
        # 80% overlap
        sig1 = mh.compute_signature(["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"])
        sig2 = mh.compute_signature(["a", "b", "c", "d", "e", "f", "g", "h", "x", "y"])
        sim = mh.estimate_similarity(sig1, sig2)
        # Jaccard = 8/12 = 0.667, estimate should be close
        assert 0.4 < sim < 0.9

    def test_minhash_hash_function_spec(self):
        """Verify hash function uses specified parameters."""
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=4)
        # a_i = (i+1)*1000003, b_i = (i+1)*573259, p = 2^31-1
        token = "test"
        x = int(hashlib.md5(token.encode()).hexdigest(), 16)
        p = 2147483647
        # h_0(x) = (1*1000003*x + 1*573259) mod p mod p
        h0 = (1 * 1000003 * x + 1 * 573259) % p % p
        sig = mh.compute_signature(["test"])
        assert sig[0] == h0, f"Hash function h_0 mismatch: expected {h0}, got {sig[0]}"

    def test_lsh_module_exists(self):
        from minhash_lsh import LSH
        lsh = LSH(num_hashes=16, num_bands=4)
        assert hasattr(lsh, "index_signature")

    def test_lsh_candidate_pairs_similar(self):
        from minhash_lsh import MinHashSignature, LSH
        mh = MinHashSignature(num_hashes=128)
        lsh = LSH(num_hashes=128, num_bands=16)
        # Two very similar token sets
        sig1 = mh.compute_signature(["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"])
        sig2 = mh.compute_signature(["a", "b", "c", "d", "e", "f", "g", "h", "i", "k"])
        lsh.index_signature("d1", sig1)
        lsh.index_signature("d2", sig2)
        pairs = lsh.get_candidate_pairs()
        assert frozenset({"d1", "d2"}) in pairs

    def test_lsh_candidate_pairs_dissimilar(self):
        from minhash_lsh import MinHashSignature, LSH
        mh = MinHashSignature(num_hashes=128)
        lsh = LSH(num_hashes=128, num_bands=16)
        sig1 = mh.compute_signature(["aaa", "bbb", "ccc", "ddd", "eee"])
        sig2 = mh.compute_signature(["fff", "ggg", "hhh", "iii", "jjj"])
        lsh.index_signature("d1", sig1)
        lsh.index_signature("d2", sig2)
        pairs = lsh.get_candidate_pairs()
        # Dissimilar docs unlikely to be candidates (though not impossible)
        # We mainly check the structure
        assert isinstance(pairs, set)

    def test_lsh_stats(self):
        from minhash_lsh import LSH
        lsh = LSH(num_hashes=128, num_bands=16)
        stats = lsh.get_lsh_stats()
        assert stats["num_bands"] == 16
        assert stats["rows_per_band"] == 8
        assert abs(stats["threshold"] - (1/16)**(1/8)) < 0.01

    def test_lsh_query_candidates(self):
        from minhash_lsh import MinHashSignature, LSH
        mh = MinHashSignature(num_hashes=64)
        lsh = LSH(num_hashes=64, num_bands=8)
        sig1 = mh.compute_signature(["alpha", "beta", "gamma"])
        sig2 = mh.compute_signature(["alpha", "beta", "delta"])
        lsh.index_signature("d1", sig1)
        lsh.index_signature("d2", sig2)
        candidates = lsh.query_candidates(sig1, exclude_self="d1")
        assert isinstance(candidates, set)


# ============================================================
# Union-Find tests
# ============================================================

class TestUnionFind:
    def test_uf_module_exists(self):
        from union_find import UnionFind
        uf = UnionFind()
        assert hasattr(uf, "find")

    def test_make_set_and_find(self):
        from union_find import UnionFind
        uf = UnionFind()
        uf.make_set("a")
        uf.make_set("b")
        assert uf.find("a") == "a"
        assert uf.find("b") == "b"

    def test_union_and_connected(self):
        from union_find import UnionFind
        uf = UnionFind()
        uf.make_set("a")
        uf.make_set("b")
        uf.make_set("c")
        assert not uf.connected("a", "b")
        result = uf.union("a", "b")
        assert result is True
        assert uf.connected("a", "b")
        assert not uf.connected("a", "c")

    def test_union_same_set(self):
        from union_find import UnionFind
        uf = UnionFind()
        uf.make_set("a")
        uf.make_set("b")
        uf.union("a", "b")
        result = uf.union("a", "b")
        assert result is False

    def test_path_compression(self):
        from union_find import UnionFind
        uf = UnionFind()
        # Build a chain: a -> b -> c -> d
        for x in ["a", "b", "c", "d"]:
            uf.make_set(x)
        uf.union("a", "b")
        uf.union("b", "c")
        uf.union("c", "d")
        root = uf.find("a")
        # After find, a should point directly to root
        assert uf.find("a") == root
        # Path compression: all intermediate nodes point to root
        assert uf.find("b") == root
        assert uf.find("c") == root

    def test_union_by_rank(self):
        """Union by rank: larger tree absorbs smaller."""
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["a", "b", "c", "d", "e"]:
            uf.make_set(x)
        uf.union("a", "b")
        uf.union("c", "d")
        uf.union("d", "e")
        # {a,b} rank=1, {c,d,e} rank=1
        uf.union("a", "c")
        # When equal rank, first arg root becomes root
        root_a = uf.find("a")
        root_c = uf.find("c")
        assert root_a == root_c

    def test_get_clusters(self):
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["a", "b", "c", "d"]:
            uf.make_set(x)
        uf.union("a", "b")
        uf.union("c", "d")
        clusters = uf.get_clusters()
        assert len(clusters) == 2
        sizes = sorted([len(v) for v in clusters.values()])
        assert sizes == [2, 2]

    def test_cluster_members_sorted(self):
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["charlie", "alice", "bob"]:
            uf.make_set(x)
        uf.union("charlie", "alice")
        uf.union("alice", "bob")
        clusters = uf.get_clusters()
        for members in clusters.values():
            assert members == sorted(members)

    def test_num_clusters(self):
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["a", "b", "c", "d"]:
            uf.make_set(x)
        assert uf.num_clusters() == 4
        uf.union("a", "b")
        assert uf.num_clusters() == 3
        uf.union("c", "d")
        assert uf.num_clusters() == 2
        uf.union("a", "c")
        assert uf.num_clusters() == 1

    def test_cluster_sizes(self):
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["a", "b", "c", "d", "e"]:
            uf.make_set(x)
        uf.union("a", "b")
        uf.union("a", "c")
        sizes = uf.cluster_sizes()
        assert sizes == [3, 1, 1]

    def test_get_cluster_of(self):
        from union_find import UnionFind
        uf = UnionFind()
        for x in ["a", "b", "c"]:
            uf.make_set(x)
        uf.union("a", "b")
        cluster = uf.get_cluster_of("a")
        assert cluster == ["a", "b"]

    def test_make_set_idempotent(self):
        from union_find import UnionFind
        uf = UnionFind()
        uf.make_set("a")
        uf.make_set("b")
        uf.union("a", "b")
        uf.make_set("a")  # should not reset
        assert uf.connected("a", "b")


# ============================================================
# Output file: index_stats.json
# ============================================================

class TestIndexStats:
    def test_index_stats_exists(self):
        data = load_json("index_stats.json")
        assert "total_documents" in data
        assert "vocabulary_size" in data
        assert "avg_document_length" in data
        assert "total_tokens" in data

    def test_total_documents(self):
        data = load_json("index_stats.json")
        assert data["total_documents"] == 12

    def test_vocabulary_positive(self):
        data = load_json("index_stats.json")
        assert data["vocabulary_size"] > 100, \
            f"Vocabulary too small: {data['vocabulary_size']}"

    def test_avg_document_length(self):
        data = load_json("index_stats.json")
        # 12 docs, 2 empty, 10 with content
        # avg should be total_tokens / 12
        assert data["avg_document_length"] > 0
        expected_avg = data["total_tokens"] / 12
        assert abs(data["avg_document_length"] - expected_avg) < 0.01

    def test_top_terms_present(self):
        data = load_json("index_stats.json")
        assert "top_terms" in data
        assert len(data["top_terms"]) <= 20
        assert len(data["top_terms"]) > 0

    def test_top_terms_structure(self):
        data = load_json("index_stats.json")
        for entry in data["top_terms"]:
            assert "term" in entry
            assert "df" in entry
            assert "total_tf" in entry
            assert entry["df"] > 0

    def test_top_terms_sorted_by_df(self):
        data = load_json("index_stats.json")
        terms = data["top_terms"]
        for i in range(len(terms) - 1):
            assert terms[i]["df"] >= terms[i+1]["df"], \
                f"Top terms not sorted by df: {terms[i]} > {terms[i+1]}"

    def test_top_tfidf_pairs_present(self):
        data = load_json("index_stats.json")
        assert "top_tfidf_pairs" in data
        assert len(data["top_tfidf_pairs"]) <= 20
        assert len(data["top_tfidf_pairs"]) > 0

    def test_top_tfidf_pairs_structure(self):
        data = load_json("index_stats.json")
        for entry in data["top_tfidf_pairs"]:
            assert "doc_id" in entry
            assert "term" in entry
            assert "tfidf" in entry
            assert entry["tfidf"] > 0

    def test_top_tfidf_sorted_desc(self):
        data = load_json("index_stats.json")
        pairs = data["top_tfidf_pairs"]
        for i in range(len(pairs) - 1):
            assert pairs[i]["tfidf"] >= pairs[i+1]["tfidf"], \
                "Top TF-IDF pairs not sorted descending"

    def test_empty_docs_not_in_tfidf(self):
        """Empty docs should not appear in top TF-IDF pairs."""
        data = load_json("index_stats.json")
        for entry in data["top_tfidf_pairs"]:
            assert entry["doc_id"] not in ("empty_doc", "stopwords_only")


# ============================================================
# Output file: similarity_matrix.json
# ============================================================

class TestSimilarityMatrix:
    def test_similarity_matrix_exists(self):
        data = load_json("similarity_matrix.json")
        assert "cosine_similarities" in data
        assert "num_pairs" in data

    def test_num_pairs(self):
        data = load_json("similarity_matrix.json")
        n = 12
        expected = n * (n - 1) // 2  # C(12,2) = 66
        assert data["num_pairs"] == expected, \
            f"Expected {expected} pairs, got {data['num_pairs']}"

    def test_similarity_matrix_pair_count(self):
        data = load_json("similarity_matrix.json")
        assert len(data["cosine_similarities"]) == 66

    def test_pair_structure(self):
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            assert "doc1" in pair
            assert "doc2" in pair
            assert "cosine_sim" in pair
            assert "minhash_sim" in pair
            assert pair["doc1"] < pair["doc2"], \
                f"doc1 should be < doc2 alphabetically: {pair['doc1']} >= {pair['doc2']}"

    def test_similarity_range(self):
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            assert -0.001 <= pair["cosine_sim"] <= 1.001
            assert -0.001 <= pair["minhash_sim"] <= 1.001

    def test_algorithms_pair_high_similarity(self):
        """algorithms and algorithms_advanced should have high cosine similarity."""
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            if pair["doc1"] == "algorithms" and pair["doc2"] == "algorithms_advanced":
                assert pair["cosine_sim"] > 0.5, \
                    f"algorithms vs algorithms_advanced should be similar, got {pair['cosine_sim']}"
                return
        pytest.fail("Pair (algorithms, algorithms_advanced) not found")

    def test_ml_pair_high_similarity(self):
        """machine_learning and ml_deep should have meaningful cosine similarity."""
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            if pair["doc1"] == "machine_learning" and pair["doc2"] == "ml_deep":
                assert pair["cosine_sim"] > 0.15, \
                    f"ML pair should be similar, got {pair['cosine_sim']}"
                return
        pytest.fail("Pair (machine_learning, ml_deep) not found")

    def test_empty_doc_zero_similarity(self):
        """empty_doc should have 0.0 cosine similarity with everything."""
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            if pair["doc1"] == "empty_doc" or pair["doc2"] == "empty_doc":
                assert pair["cosine_sim"] == 0.0, \
                    f"empty_doc pair should be 0.0, got {pair['cosine_sim']}"

    def test_stopwords_only_zero_similarity(self):
        """stopwords_only should have 0.0 cosine similarity with everything."""
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            if pair["doc1"] == "stopwords_only" or pair["doc2"] == "stopwords_only":
                assert pair["cosine_sim"] == 0.0, \
                    f"stopwords_only pair should be 0.0, got {pair['cosine_sim']}"

    def test_sorted_by_similarity_desc(self):
        data = load_json("similarity_matrix.json")
        sims = data["cosine_similarities"]
        for i in range(len(sims) - 1):
            assert sims[i]["cosine_sim"] >= sims[i+1]["cosine_sim"], \
                f"Not sorted desc at index {i}"

    def test_avg_cosine_similarity(self):
        data = load_json("similarity_matrix.json")
        sims = [p["cosine_sim"] for p in data["cosine_similarities"]]
        expected_avg = sum(sims) / len(sims)
        assert abs(data["avg_cosine_similarity"] - expected_avg) < 0.001

    def test_max_cosine_pair(self):
        data = load_json("similarity_matrix.json")
        assert "max_cosine_pair" in data
        max_pair = data["max_cosine_pair"]
        assert "doc1" in max_pair
        assert "doc2" in max_pair
        assert "similarity" in max_pair
        # Should be the first entry in sorted list
        assert max_pair["similarity"] == data["cosine_similarities"][0]["cosine_sim"]

    def test_min_nonzero_cosine_pair(self):
        data = load_json("similarity_matrix.json")
        assert "min_nonzero_cosine_pair" in data
        min_pair = data["min_nonzero_cosine_pair"]
        assert min_pair["similarity"] > 0

    def test_similarity_rounded_to_6(self):
        """Similarities should be rounded to 6 decimal places."""
        data = load_json("similarity_matrix.json")
        for pair in data["cosine_similarities"]:
            s = str(pair["cosine_sim"])
            if "." in s:
                decimals = len(s.split(".")[1])
                assert decimals <= 6


# ============================================================
# Output file: clusters.json
# ============================================================

class TestClusters:
    def test_clusters_exists(self):
        data = load_json("clusters.json")
        assert "num_clusters" in data
        assert "clusters" in data
        assert "cluster_sizes" in data
        assert "singleton_count" in data
        assert "lsh_stats" in data

    def test_all_docs_in_clusters(self):
        """Every document should appear in exactly one cluster."""
        data = load_json("clusters.json")
        all_members = set()
        for cluster in data["clusters"]:
            for m in cluster["members"]:
                assert m not in all_members, f"Duplicate: {m}"
                all_members.add(m)
        assert all_members == set(ALL_DOC_IDS), \
            f"Missing docs: {set(ALL_DOC_IDS) - all_members}"

    def test_cluster_structure(self):
        data = load_json("clusters.json")
        for cluster in data["clusters"]:
            assert "cluster_id" in cluster
            assert "representative" in cluster
            assert "members" in cluster
            assert "size" in cluster
            assert "avg_internal_similarity" in cluster
            assert cluster["size"] == len(cluster["members"])
            assert cluster["representative"] in cluster["members"]

    def test_cluster_members_sorted(self):
        data = load_json("clusters.json")
        for cluster in data["clusters"]:
            assert cluster["members"] == sorted(cluster["members"])

    def test_cluster_ids_sequential(self):
        data = load_json("clusters.json")
        for i, cluster in enumerate(data["clusters"]):
            assert cluster["cluster_id"] == i

    def test_clusters_sorted_by_size(self):
        data = load_json("clusters.json")
        clusters = data["clusters"]
        for i in range(len(clusters) - 1):
            if clusters[i]["size"] == clusters[i+1]["size"]:
                assert clusters[i]["representative"] <= clusters[i+1]["representative"]
            else:
                assert clusters[i]["size"] >= clusters[i+1]["size"]

    def test_singleton_count(self):
        data = load_json("clusters.json")
        singletons = sum(1 for c in data["clusters"] if c["size"] == 1)
        assert data["singleton_count"] == singletons

    def test_singleton_avg_similarity_one(self):
        data = load_json("clusters.json")
        for cluster in data["clusters"]:
            if cluster["size"] == 1:
                assert cluster["avg_internal_similarity"] == 1.0

    def test_cluster_sizes_sorted_desc(self):
        data = load_json("clusters.json")
        sizes = data["cluster_sizes"]
        assert sizes == sorted(sizes, reverse=True)
        assert sum(sizes) == 12  # total documents

    def test_algorithms_clustered_together(self):
        """algorithms and algorithms_advanced should be in same cluster or have high similarity."""
        data = load_json("clusters.json")
        for cluster in data["clusters"]:
            if "algorithms" in cluster["members"] and \
               "algorithms_advanced" in cluster["members"]:
                return
        # If not clustered, at least verify they have high minhash similarity
        sim_data = load_json("similarity_matrix.json")
        for pair in sim_data["cosine_similarities"]:
            if pair["doc1"] == "algorithms" and pair["doc2"] == "algorithms_advanced":
                # They share many tokens so minhash_sim should be > 0.3
                assert pair["minhash_sim"] > 0.3, \
                    f"algorithms pair minhash_sim too low: {pair['minhash_sim']}"
                return
        pytest.fail("algorithms and algorithms_advanced pair not found")

    def test_lsh_stats(self):
        data = load_json("clusters.json")
        stats = data["lsh_stats"]
        assert stats["num_bands"] == 16
        assert stats["rows_per_band"] == 8
        assert "threshold" in stats
        assert "candidate_pairs" in stats
        assert "total_indexed" in stats
        assert stats["total_indexed"] == 12

    def test_num_clusters_matches(self):
        data = load_json("clusters.json")
        assert data["num_clusters"] == len(data["clusters"])


# ============================================================
# Output file: query_results.json
# ============================================================

class TestQueryResults:
    def test_query_results_exists(self):
        data = load_json("query_results.json")
        assert "results" in data

    def test_query_count(self):
        data = load_json("query_results.json")
        assert len(data["results"]) == 10

    def test_boolean_query_structure(self):
        data = load_json("query_results.json")
        for result in data["results"]:
            if result["type"] == "boolean":
                assert "matching_docs" in result
                assert "num_matches" in result
                assert result["num_matches"] == len(result["matching_docs"])
                assert result["matching_docs"] == sorted(result["matching_docs"])

    def test_tfidf_query_structure(self):
        data = load_json("query_results.json")
        for result in data["results"]:
            if result["type"] == "tfidf":
                assert "ranked_results" in result
                assert "num_results" in result
                for r in result["ranked_results"]:
                    assert "doc_id" in r
                    assert "score" in r
                    assert r["score"] > 0

    def test_q1_machine_and_learning(self):
        """q1: machine AND learning - should match ML-related docs."""
        data = load_json("query_results.json")
        q1 = next(r for r in data["results"] if r["query_id"] == "q1")
        assert q1["type"] == "boolean"
        # Docs that contain both "machine" and "learning"
        assert "machine_learning" in q1["matching_docs"]
        assert q1["num_matches"] >= 1

    def test_q3_data_and_not_noise(self):
        """q3: data AND NOT noise - docs with 'data' but not 'noise'."""
        data = load_json("query_results.json")
        q3 = next(r for r in data["results"] if r["query_id"] == "q3")
        assert q3["type"] == "boolean"
        # Should not include empty_doc or stopwords_only
        assert "empty_doc" not in q3["matching_docs"]
        assert "stopwords_only" not in q3["matching_docs"]

    def test_q4_tfidf_ranking(self):
        """q4: TF-IDF query for algorithm, graph, search."""
        data = load_json("query_results.json")
        q4 = next(r for r in data["results"] if r["query_id"] == "q4")
        assert q4["type"] == "tfidf"
        assert len(q4["ranked_results"]) > 0
        # algorithms or algorithms_advanced should be top-ranked
        top_doc = q4["ranked_results"][0]["doc_id"]
        assert top_doc in ("algorithms", "algorithms_advanced"), \
            f"Top doc for algo query should be algorithms-related, got {top_doc}"

    def test_q5_neural_and_network_or_deep(self):
        """q5: (neural AND network) OR deep"""
        data = load_json("query_results.json")
        q5 = next(r for r in data["results"] if r["query_id"] == "q5")
        assert q5["type"] == "boolean"
        # ml_deep has "deep", machine_learning has "neural" and "networks"
        assert q5["num_matches"] >= 1

    def test_q7_encryption_or_authentication(self):
        """q7: encryption OR authentication"""
        data = load_json("query_results.json")
        q7 = next(r for r in data["results"] if r["query_id"] == "q7")
        assert "security" in q7["matching_docs"]

    def test_q8_tfidf_database(self):
        """q8: TF-IDF for database, query, index."""
        data = load_json("query_results.json")
        q8 = next(r for r in data["results"] if r["query_id"] == "q8")
        assert q8["type"] == "tfidf"
        assert len(q8["ranked_results"]) > 0
        top_doc = q8["ranked_results"][0]["doc_id"]
        assert top_doc == "databases", \
            f"Top doc for database query should be 'databases', got {top_doc}"

    def test_q9_container_and_docker_or_kubernetes(self):
        """q9: container AND (docker OR kubernetes)"""
        data = load_json("query_results.json")
        q9 = next(r for r in data["results"] if r["query_id"] == "q9")
        assert q9["type"] == "boolean"
        assert "cloud_computing" in q9["matching_docs"]

    def test_q10_not_security(self):
        """q10: NOT security - should exclude docs with 'security' term."""
        data = load_json("query_results.json")
        q10 = next(r for r in data["results"] if r["query_id"] == "q10")
        assert q10["type"] == "boolean"
        # security.txt has "security", but so might others
        # At minimum, most docs should match since they don't have "security"
        assert q10["num_matches"] >= 5

    def test_tfidf_scores_descending(self):
        """TF-IDF query results should be sorted by score descending."""
        data = load_json("query_results.json")
        for result in data["results"]:
            if result["type"] == "tfidf":
                scores = [r["score"] for r in result["ranked_results"]]
                for i in range(len(scores) - 1):
                    assert scores[i] >= scores[i+1]

    def test_no_empty_docs_in_results(self):
        """Empty docs should not appear in boolean query results for content terms."""
        data = load_json("query_results.json")
        for result in data["results"]:
            if result["type"] == "boolean" and result["query_id"] != "q10":
                assert "empty_doc" not in result.get("matching_docs", [])
                assert "stopwords_only" not in result.get("matching_docs", [])


# ============================================================
# Integration tests
# ============================================================

class TestIntegration:
    def test_tfidf_log_formula(self):
        """Verify TF = log(1+tf), IDF = log(N/df) formula."""
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["apple", "apple", "apple", "banana"])
        idx.add_document("d2", ["banana", "cherry"])
        idx.add_document("d3", ["cherry", "date"])
        # TF("apple", d1) = log(1+3) = log(4)
        # IDF("apple") = log(3/1) = log(3)
        expected = math.log(4) * math.log(3)
        actual = idx.compute_tfidf("d1", "apple")
        assert abs(actual - expected) < 1e-6, \
            f"TF-IDF formula wrong: expected {expected}, got {actual}"

    def test_cosine_similarity_formula(self):
        """Verify cosine similarity uses L2 normalization."""
        from inverted_index import InvertedIndex
        idx = InvertedIndex()
        idx.add_document("d1", ["alpha", "beta", "gamma"])
        idx.add_document("d2", ["alpha", "beta", "delta"])
        idx.add_document("d3", ["epsilon"])
        v1 = idx.get_tfidf_vector("d1")
        v2 = idx.get_tfidf_vector("d2")
        # Manual cosine calculation
        shared = set(v1.keys()) & set(v2.keys())
        dot = sum(v1[t] * v2[t] for t in shared)
        norm1 = math.sqrt(sum(v ** 2 for v in v1.values()))
        norm2 = math.sqrt(sum(v ** 2 for v in v2.values()))
        expected = dot / (norm1 * norm2) if norm1 > 0 and norm2 > 0 else 0.0
        actual = idx.cosine_similarity("d1", "d2")
        assert abs(actual - expected) < 1e-6

    def test_minhash_similarity_approximation(self):
        """MinHash similarity should approximate Jaccard similarity."""
        from minhash_lsh import MinHashSignature
        mh = MinHashSignature(num_hashes=256)
        set_a = [f"token_{i}" for i in range(50)]
        set_b = [f"token_{i}" for i in range(25, 75)]
        # Jaccard = |A∩B|/|A∪B| = 25/75 = 0.333
        sig_a = mh.compute_signature(set_a)
        sig_b = mh.compute_signature(set_b)
        est = mh.estimate_similarity(sig_a, sig_b)
        assert 0.15 < est < 0.55, \
            f"MinHash estimate {est} too far from Jaccard 0.333"

    def test_pipeline_end_to_end(self):
        """Pipeline output files are self-consistent."""
        idx_stats = load_json("index_stats.json")
        clusters = load_json("clusters.json")
        queries = load_json("query_results.json")
        sim = load_json("similarity_matrix.json")
        # Total docs consistent
        assert idx_stats["total_documents"] == 12
        assert clusters["lsh_stats"]["total_indexed"] == 12
        assert sim["num_pairs"] == 66
        # All queries processed
        assert len(queries["results"]) == 10


if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])
