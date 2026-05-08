"""Log merger — merges multiple binary log files into a single sorted stream."""

import heapq
from .log_format import LogRecord


class LogMerger:
    """Merges records from multiple binary log files into a unified sorted stream."""

    def merge(self, all_segments):
        """Merge segments from multiple log sources into a single ordered record list.

        Args:
            all_segments: List of (source_name, segments) tuples, where segments
                         is a list of (segment_id, records) tuples.

        Returns:
            List of LogRecord objects sorted by (timestamp, key).
        """
        # Flatten all records with source info
        heap = []
        for source_name, segments in all_segments:
            for seg_id, records in segments:
                for record in records:
                    # BUG 6: Uses hash() of record as tiebreaker in heapq.
                    # Python's hash() is randomized by PYTHONHASHSEED,
                    # so equal-timestamp records get nondeterministic ordering.
                    entry = (record.timestamp, hash(record), source_name, record)
                    heapq.heappush(heap, entry)

        # Extract sorted records
        merged = []
        while heap:
            ts, h, source, record = heapq.heappop(heap)
            merged.append(record)

        return merged

    def merge_to_segments(self, all_segments, records_per_segment=20):
        """Merge and re-segment records.

        Args:
            all_segments: List of (source_name, segments) tuples
            records_per_segment: Number of records per output segment

        Returns:
            List of (segment_id, records) tuples
        """
        merged_records = self.merge(all_segments)

        output_segments = []
        for i in range(0, len(merged_records), records_per_segment):
            seg_records = merged_records[i:i + records_per_segment]
            output_segments.append((i // records_per_segment, seg_records))

        return output_segments
