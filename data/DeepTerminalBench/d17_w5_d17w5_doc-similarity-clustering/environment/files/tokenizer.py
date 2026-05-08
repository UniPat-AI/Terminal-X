"""
Document tokenizer module.
Handles document ingestion, text normalization, tokenization, and stopword removal.
"""
import os
import re

STOPWORDS = {
    "the", "a", "an", "is", "are", "was", "were", "be", "been", "being",
    "have", "has", "had", "do", "does", "did", "will", "would", "could",
    "should", "may", "might", "shall", "can", "need", "dare", "ought",
    "used", "to", "of", "in", "for", "on", "with", "at", "by", "from",
    "as", "into", "through", "during", "before", "after", "above", "below",
    "between", "out", "off", "over", "under", "again", "further", "then",
    "once", "here", "there", "when", "where", "why", "how", "all", "both",
    "each", "few", "more", "most", "other", "some", "such", "no", "nor",
    "not", "only", "own", "same", "so", "than", "too", "very", "just",
    "because", "but", "and", "or", "if", "while", "about", "up", "that",
    "this", "it", "its", "he", "she", "they", "them", "we", "you", "i",
    "me", "my", "your", "his", "her", "their", "our", "what", "which",
    "who", "whom"
}


def tokenize_document(text):
    """
    Convert text to lowercase, split on non-alphanumeric characters,
    remove stopwords, remove tokens with length <= 1.

    Args:
        text: Raw document text
    Returns:
        List of tokens after normalization and filtering
    """
    # TODO: Implement tokenization
    pass


def compute_term_frequencies(tokens):
    """
    Count occurrences of each token.

    Args:
        tokens: List of tokens
    Returns:
        Dict mapping token to count
    """
    # TODO: Implement term frequency counting
    pass


def ingest_documents(directory):
    """
    Read all .txt files from directory, tokenize each.

    Args:
        directory: Path to directory containing .txt files
    Returns:
        Dict mapping doc_id (filename without .txt) to list of tokens
    """
    # TODO: Implement document ingestion
    pass
