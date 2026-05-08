Our batch transaction pipeline went down mid-run. It processes CSV files from `/app/data/transactions/`, does validation + currency conversion on each record, and dumps results into `/app/output/processed/`. There's a checkpoint system under `/app/checkpoints/` — each processed file gets a `.ckpt` file (JSON) tracking how far we got.

Right now the checkpoints are in three states: some files show `"status": "done"` (fully processed), one is `"status": "partial"` with a `last_processed_line` telling us the last data row that was handled, and some files have no checkpoint at all (never started).

Write a Go program to pick up where things left off:

- Look at the checkpoints to figure out what's done, what's partial, and what hasn't started
- For partial files, skip past the already-processed rows (resume from `last_processed_line + 1` in the data, not counting the CSV header)
- Process unstarted files from scratch
- Don't touch completed files

Each CSV row has these fields: `transaction_id,timestamp,account_from,account_to,amount,currency,category`

Validation rules — reject the record if any of these fail:
* `amount` must be a positive number
* `currency` must be exactly 3 uppercase letters and must exist in the exchange rates file
* Neither `account_from` nor `account_to` can be empty

For valid records, convert the amount to USD using the rates in `/app/data/exchange_rates.json` (multiply amount by the rate for that currency). If the USD value exceeds $10,000, mark it as `high_value: true` in the output; otherwise `high_value: false`. Write each processed record as a JSON line to `/app/output/processed/<input_filename>.jsonl`. The output JSON should include: `transaction_id`, `timestamp`, `account_from`, `account_to`, `amount` (original), `currency`, `amount_usd`, `category`, and `high_value`.

Invalid records go to `/app/output/errors/<input_filename>.errors.jsonl` — same original fields plus an `error` string explaining what went wrong.

Once everything's processed, write a summary to `/app/output/pipeline_summary.json`:

```json
{
  "total_files": 3,
  "files_resumed": ...,
  "files_started": ...,
  "files_skipped": ...,
  "total_records": ...,
  "valid_records": ...,
  "invalid_records": ...,
  "high_value_count": ...
}
```

The counts in the summary should reflect only the records processed during this run (not previously-completed files).

One more thing — update the checkpoint for each file to `"status": "done"` once it's fully processed. The tool needs to be idempotent: running it again after completion should just skip everything.
