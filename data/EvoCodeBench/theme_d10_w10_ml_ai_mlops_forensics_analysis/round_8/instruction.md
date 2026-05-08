Update `/app/docs/analysis_rules.md` and the anomaly detection implementation for more robust baseline estimation. The existing docs may not contain these changes yet, so use the contract below.

1. **Gradient spike detection** now uses Exponential Weighted Moving Average (EWMA) instead of a simple sliding window mean/stddev.

   - Use `grad_norm` values in timeline order.
   - EWMA alpha is `0.1`.
   - Track both EWMA mean and EWMA variance.
   - Minimum warmup remains 30 entries before detection begins.
   - Compute a Z-score using the EWMA baseline.
   - Trigger a `gradient_spike` when `z_score > 2.5`.
   - Severity is `high` when `z_score > 4.0`, otherwise `medium`.
   - The anomaly `details` object for `gradient_spike` must include:
     - `observed`: current `grad_norm`
     - `ewma_mean`: EWMA mean at the detection point
     - `ewma_stddev`: square root of the EWMA variance at the detection point
     - `z_score`: computed Z-score
   - Keep the round 6 `evidence.window_values` behavior for timeline anomalies.

2. **Loss divergence detection** now compares the current loss value against an Exponential Moving Average (EMA) rather than comparing window endpoints.

   - Use `loss` values in timeline order.
   - EMA alpha is `0.05`.
   - Trigger a `loss_divergence` when `current_loss > 2.0 * ema_loss`.
   - Ignore detection when `abs(ema_loss) <= 1e-6`.
   - Severity is `critical` when `current_loss / ema_loss > 5.0`, otherwise `high`.
   - The anomaly `details` object for `loss_divergence` must include:
     - `current_loss`: current loss value
     - `ema_loss`: EMA baseline loss at the detection point
     - `ratio`: `current_loss / ema_loss`
   - Keep the round 6 `evidence.window_values` behavior for timeline anomalies.

All other anomaly types, the round 7 severity system, CSV/filter behavior, and output structure remain unchanged.
