The analysis parameters in `/app/docs/analysis_rules.md` have been updated. Specifically:

- The gradient norm spike detector now uses a 30-step sliding window (was 50) with a Z-score threshold of 2.5 (was 3.0). The severity boundary for "high" is now Z > 4.0 (was 5.0).
- Training gap detection threshold has been reduced to 3600 seconds (was 7200).
- Timeline gap detection now flags gaps of more than 50 consecutive missing steps (was 100).

Sync the implementation with the corrected analysis rules. Functionality and output structure must not change -- only the threshold values.
