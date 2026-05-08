package main

import (
	"math"
	"sort"
)

func ComputeMetrics(predictions, scores, actuals []float64, metricNames []string, thresholds map[string]float64, isClassification bool) *EvalReport {
	report := &EvalReport{
		Metrics: make(map[string]interface{}),
		Pass:    true,
	}

	for _, name := range metricNames {
		var val interface{}
		switch name {
		case "accuracy":
			val = accuracy(predictions, actuals)
		case "precision":
			val = precision(predictions, actuals)
		case "recall":
			val = recall(predictions, actuals)
		case "f1":
			val = f1Score(predictions, actuals)
		case "auc":
			val = aucROC(scores, actuals)
		case "logloss":
			val = logLoss(scores, actuals)
		case "confusion_matrix":
			val = confusionMatrix(predictions, actuals)
		case "mse":
			val = mse(predictions, actuals)
		case "rmse":
			val = rmse(predictions, actuals)
		case "mae":
			val = mae(predictions, actuals)
		case "r2":
			val = r2Score(predictions, actuals)
		case "mape":
			val = mape(predictions, actuals)
		}
		report.Metrics[name] = val

		if thresh, ok := thresholds[name]; ok {
			if fval, ok := val.(float64); ok {
				if fval < thresh {
					report.Pass = false
				}
			}
		}
	}

	return report
}

func accuracy(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	correct := 0
	for i := range preds {
		if preds[i] == actuals[i] {
			correct++
		}
	}
	return float64(correct) / float64(len(preds))
}

func confusionMatrixVals(preds, actuals []float64) (tp, fp, tn, fn int) {
	for i := range preds {
		if actuals[i] == 1 && preds[i] == 1 {
			tp++
		} else if actuals[i] == 0 && preds[i] == 1 {
			fp++
		} else if actuals[i] == 0 && preds[i] == 0 {
			tn++
		} else if actuals[i] == 1 && preds[i] == 0 {
			fn++
		}
	}
	return
}

func precision(preds, actuals []float64) float64 {
	tp, fp, _, _ := confusionMatrixVals(preds, actuals)
	if tp+fp == 0 {
		return 0
	}
	return float64(tp) / float64(tp+fp)
}

func recall(preds, actuals []float64) float64 {
	tp, _, _, fn := confusionMatrixVals(preds, actuals)
	if tp+fn == 0 {
		return 0
	}
	return float64(tp) / float64(tp+fn)
}

func f1Score(preds, actuals []float64) float64 {
	p := precision(preds, actuals)
	r := recall(preds, actuals)
	if p+r == 0 {
		return 0
	}
	return 2 * p * r / (p + r)
}

func aucROC(scores, actuals []float64) float64 {
	if len(scores) == 0 {
		return 0
	}
	type scoredItem struct {
		score  float64
		actual float64
	}
	items := make([]scoredItem, len(scores))
	for i := range scores {
		items[i] = scoredItem{scores[i], actuals[i]}
	}
	sort.Slice(items, func(i, j int) bool {
		return items[i].score > items[j].score
	})

	totalPos := 0.0
	totalNeg := 0.0
	for _, item := range items {
		if item.actual == 1 {
			totalPos++
		} else {
			totalNeg++
		}
	}
	if totalPos == 0 || totalNeg == 0 {
		return 0
	}

	auc := 0.0
	tpCount := 0.0
	fpCount := 0.0
	prevTPR := 0.0
	prevFPR := 0.0

	for i, item := range items {
		if item.actual == 1 {
			tpCount++
		} else {
			fpCount++
		}
		if i == len(items)-1 || items[i].score != items[i+1].score {
			tpr := tpCount / totalPos
			fpr := fpCount / totalNeg
			auc += (fpr - prevFPR) * (tpr + prevTPR) / 2
			prevTPR = tpr
			prevFPR = fpr
		}
	}

	return auc
}

func logLoss(scores, actuals []float64) float64 {
	if len(scores) == 0 {
		return 0
	}
	sum := 0.0
	for i := range scores {
		p := scores[i]
		if p < 1e-15 {
			p = 1e-15
		}
		if p > 1-1e-15 {
			p = 1 - 1e-15
		}
		sum += actuals[i]*math.Log(p) + (1-actuals[i])*math.Log(1-p)
	}
	return -sum / float64(len(scores))
}

func confusionMatrix(preds, actuals []float64) map[string]int {
	tp, fp, tn, fn := confusionMatrixVals(preds, actuals)
	return map[string]int{"tp": tp, "fp": fp, "tn": tn, "fn": fn}
}

func mse(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	sum := 0.0
	for i := range preds {
		d := actuals[i] - preds[i]
		sum += d * d
	}
	return sum / float64(len(preds))
}

func rmse(preds, actuals []float64) float64 {
	return math.Sqrt(mse(preds, actuals))
}

func mae(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	sum := 0.0
	for i := range preds {
		sum += math.Abs(actuals[i] - preds[i])
	}
	return sum / float64(len(preds))
}

func r2Score(preds, actuals []float64) float64 {
	if len(preds) == 0 {
		return 0
	}
	m := mean(actuals)
	ssTot := 0.0
	ssRes := 0.0
	for i := range preds {
		ssRes += (actuals[i] - preds[i]) * (actuals[i] - preds[i])
		ssTot += (actuals[i] - m) * (actuals[i] - m)
	}
	if ssTot == 0 {
		return 0
	}
	return 1 - ssRes/ssTot
}

func mape(preds, actuals []float64) float64 {
	count := 0
	sum := 0.0
	for i := range preds {
		if actuals[i] != 0 {
			sum += math.Abs(actuals[i]-preds[i]) / math.Abs(actuals[i])
			count++
		}
	}
	if count == 0 {
		return 0
	}
	return (sum / float64(count)) * 100
}
