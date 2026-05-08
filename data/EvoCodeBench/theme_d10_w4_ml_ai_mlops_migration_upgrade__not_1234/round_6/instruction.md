**Corrections:**

1. The `mlpipe stats` command crashes when a CSV file contains non-numeric columns (text, dates, etc.). Fix it to:
   - Skip columns that contain non-numeric values
   - Print a warning line at the top: "warning: skipping non-numeric columns: <col1>, <col2>"
   - Continue computing statistics only for numeric columns
   - If ALL columns are non-numeric, print "error: no numeric columns found" and exit 1

2. The `mlpipe batch` command doesn't check whether the output directory is writable or can be created before processing files. Fix it to:
   - Check/create the output directory before processing any files
   - If the output directory cannot be created, exit 1 with "cannot create output directory"

**Extension:**

Add `mlpipe profile <model>` that reports weight analysis:
- Model name and type
- Format version (v1 or v2)
- Dimensions: `<features> features x <outputs> outputs`
- Total parameters: `<features*outputs + outputs>` (weights + biases)
- Weight file size in bytes
- Weight statistics: min, max, mean (of all weight values, not biases)
- Bias values: list each bias value
- Sparsity: percentage of weight values that are exactly zero, formatted as `X.X%`
- If the model has an activation function (v2), show it

Output format (one field per line):
```
Name:       <name>
Type:       <type>
Format:     v<N>
Activation: <activation>     (only for v2)
Dimensions: <features> x <outputs>
Parameters: <total>
File size:  <bytes> bytes
Weight min: <value>
Weight max: <value>
Weight avg: <value>
Bias:       [<b1>, <b2>, ...]
Sparsity:   <X.X>%
```

Error cases:
- `profile` with nonexistent model: exit 1, "not found"
- `profile` with missing model directory: exit 1, "not found"
