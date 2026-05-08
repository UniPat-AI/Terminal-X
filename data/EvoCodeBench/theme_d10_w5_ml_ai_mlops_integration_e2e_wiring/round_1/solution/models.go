package main

import (
	"fmt"
	"math"
	"math/rand"
	"sort"
	"strconv"
	"strings"
)

func TrainModel(ds *Dataset, algorithm, target string, features []string, hp map[string]interface{}) (*TrainedModel, *Dataset, error) {
	targetIdx := colIndex(ds, target)
	if targetIdx < 0 {
		return nil, nil, fmt.Errorf("target column '%s' not found", target)
	}

	if len(features) == 0 {
		for _, c := range ds.Columns {
			if c != target && ds.Types[c] == "numeric" {
				features = append(features, c)
			}
		}
	}

	isClassification := detectClassification(ds, target, algorithm)

	X := extractFeatures(ds, features)
	y := getColumnFloat(ds, target)

	model := &TrainedModel{
		Algorithm:        algorithm,
		Target:           target,
		Features:         features,
		Hyperparams:      hp,
		IsClassification: isClassification,
	}

	var err error
	switch algorithm {
	case "linear-regression":
		err = trainLinearRegression(model, X, y)
	case "logistic-regression":
		err = trainLogisticRegression(model, X, y, hp)
	case "decision-tree":
		err = trainDecisionTree(model, X, y, hp, isClassification)
	case "random-forest":
		err = trainRandomForest(model, X, y, hp, isClassification)
	case "gradient-boost":
		err = trainGradientBoost(model, X, y, hp, isClassification)
	case "knn":
		err = trainKNN(model, X, y, hp)
	default:
		return nil, nil, fmt.Errorf("unknown algorithm: %s", algorithm)
	}

	if err != nil {
		return nil, nil, err
	}

	preds, _ := predictAll(model, X)
	predDS := &Dataset{
		Columns: []string{"prediction"},
		Types:   map[string]string{"prediction": "numeric"},
		Rows:    make([][]string, len(preds)),
	}
	for i, p := range preds {
		predDS.Rows[i] = []string{formatFloat(p)}
	}

	return model, predDS, nil
}

func detectClassification(ds *Dataset, target, algorithm string) bool {
	if algorithm == "linear-regression" {
		return false
	}
	if algorithm == "logistic-regression" {
		return true
	}
	vals := getColumnFloat(ds, target)
	for _, v := range vals {
		if v != 0 && v != 1 {
			return false
		}
	}
	return true
}

func extractFeatures(ds *Dataset, features []string) [][]float64 {
	X := make([][]float64, len(ds.Rows))
	for i, row := range ds.Rows {
		X[i] = make([]float64, len(features))
		for j, f := range features {
			idx := colIndex(ds, f)
			if idx >= 0 && idx < len(row) {
				X[i][j], _ = strconv.ParseFloat(strings.TrimSpace(row[idx]), 64)
			}
		}
	}
	return X
}

func PredictDataset(model *TrainedModel, ds *Dataset) ([]float64, []float64) {
	X := extractFeatures(ds, model.Features)
	return predictAll(model, X)
}

func predictAll(model *TrainedModel, X [][]float64) ([]float64, []float64) {
	preds := make([]float64, len(X))
	scores := make([]float64, len(X))

	switch model.Algorithm {
	case "linear-regression":
		coeffs := model.ModelData.([]float64)
		for i, row := range X {
			val := coeffs[0]
			for j, x := range row {
				if j+1 < len(coeffs) {
					val += coeffs[j+1] * x
				}
			}
			preds[i] = val
			scores[i] = val
		}
	case "logistic-regression":
		weights := model.ModelData.([]float64)
		for i, row := range X {
			z := weights[0]
			for j, x := range row {
				if j+1 < len(weights) {
					z += weights[j+1] * x
				}
			}
			s := sigmoid(z)
			scores[i] = s
			if s >= 0.5 {
				preds[i] = 1
			} else {
				preds[i] = 0
			}
		}
	case "decision-tree":
		tree := model.ModelData.(*DecisionTreeNode)
		for i, row := range X {
			val := predictTree(tree, row, model.Features)
			preds[i] = val
			scores[i] = val
		}
	case "random-forest":
		forest := model.ModelData.([]*DecisionTreeNode)
		for i, row := range X {
			var sum float64
			for _, tree := range forest {
				sum += predictTree(tree, row, model.Features)
			}
			avg := sum / float64(len(forest))
			scores[i] = avg
			if model.IsClassification {
				if avg >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = avg
			}
		}
	case "gradient-boost":
		gb := model.ModelData.(*GradientBoostModel)
		for i, row := range X {
			val := gb.InitPred
			for _, tree := range gb.Trees {
				val += gb.LR * predictTree(tree, row, model.Features)
			}
			scores[i] = val
			if model.IsClassification {
				s := sigmoid(val)
				scores[i] = s
				if s >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = val
			}
		}
	case "knn":
		kd := model.ModelData.(*KNNData)
		k := kd.K
		for i, row := range X {
			dists := make([]indexedDist, len(kd.X))
			for j, xj := range kd.X {
				d := euclidean(row, xj)
				dists[j] = indexedDist{j, d}
			}
			sort.Slice(dists, func(a, b int) bool {
				return dists[a].dist < dists[b].dist
			})
			kk := k
			if kk > len(dists) {
				kk = len(dists)
			}
			var sum float64
			for j := 0; j < kk; j++ {
				sum += kd.Y[dists[j].idx]
			}
			avg := sum / float64(kk)
			scores[i] = avg
			if model.IsClassification {
				if avg >= 0.5 {
					preds[i] = 1
				} else {
					preds[i] = 0
				}
			} else {
				preds[i] = avg
			}
		}
	}

	return preds, scores
}

// ---- Linear Regression ----

func trainLinearRegression(model *TrainedModel, X [][]float64, y []float64) error {
	n := len(X)
	if n == 0 {
		return fmt.Errorf("no training data")
	}
	p := len(X[0]) + 1

	Xb := make([][]float64, n)
	for i := range X {
		Xb[i] = make([]float64, p)
		Xb[i][0] = 1
		copy(Xb[i][1:], X[i])
	}

	XtX := matMul(transpose(Xb), Xb)
	Xty := matVecMul(transpose(Xb), y)

	coeffs, err := solveLinearSystem(XtX, Xty)
	if err != nil {
		coeffs = make([]float64, p)
	}

	model.ModelData = coeffs
	return nil
}

// ---- Logistic Regression ----

func trainLogisticRegression(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}) error {
	lr := getFloatParam(hp, "learning_rate", 0.01)
	epochs := getIntParam(hp, "epochs", 1000)
	n := len(X)
	if n == 0 {
		return fmt.Errorf("no training data")
	}
	p := len(X[0]) + 1

	weights := make([]float64, p)

	for epoch := 0; epoch < epochs; epoch++ {
		grad := make([]float64, p)
		for i := range X {
			z := weights[0]
			for j, x := range X[i] {
				z += weights[j+1] * x
			}
			h := sigmoid(z)
			diff := h - y[i]
			grad[0] += diff
			for j, x := range X[i] {
				grad[j+1] += diff * x
			}
		}
		for j := range weights {
			weights[j] -= lr * grad[j] / float64(n)
		}
	}

	model.ModelData = weights
	return nil
}

func sigmoid(z float64) float64 {
	if z > 500 {
		return 1.0
	}
	if z < -500 {
		return 0.0
	}
	return 1.0 / (1.0 + math.Exp(-z))
}

// ---- Decision Tree ----

type DecisionTreeNode struct {
	IsLeaf    bool
	Value     float64
	Feature   int
	Threshold float64
	Left      *DecisionTreeNode
	Right     *DecisionTreeNode
}

func trainDecisionTree(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	maxDepth := getIntParam(hp, "max_depth", 10)
	minSamples := getIntParam(hp, "min_samples_split", 2)

	indices := make([]int, len(X))
	for i := range indices {
		indices[i] = i
	}

	tree := buildTree(X, y, indices, 0, maxDepth, minSamples, isClassification)
	model.ModelData = tree
	return nil
}

func buildTree(X [][]float64, y []float64, indices []int, depth, maxDepth, minSamples int, isClassification bool) *DecisionTreeNode {
	if len(indices) < minSamples || depth >= maxDepth {
		return &DecisionTreeNode{IsLeaf: true, Value: leafValue(y, indices, isClassification)}
	}

	if allSame(y, indices) {
		return &DecisionTreeNode{IsLeaf: true, Value: y[indices[0]]}
	}

	bestFeature, bestThreshold, bestScore := -1, 0.0, math.Inf(1)
	nFeatures := 0
	if len(X) > 0 {
		nFeatures = len(X[0])
	}

	for f := 0; f < nFeatures; f++ {
		vals := make([]float64, len(indices))
		for i, idx := range indices {
			vals[i] = X[idx][f]
		}
		thresholds := uniqueSorted(vals)
		for t := 0; t < len(thresholds)-1; t++ {
			thresh := (thresholds[t] + thresholds[t+1]) / 2
			var leftIdx, rightIdx []int
			for _, idx := range indices {
				if X[idx][f] <= thresh {
					leftIdx = append(leftIdx, idx)
				} else {
					rightIdx = append(rightIdx, idx)
				}
			}
			if len(leftIdx) == 0 || len(rightIdx) == 0 {
				continue
			}

			var score float64
			if isClassification {
				score = (float64(len(leftIdx))*gini(y, leftIdx) + float64(len(rightIdx))*gini(y, rightIdx)) / float64(len(indices))
			} else {
				score = (float64(len(leftIdx))*variance(y, leftIdx) + float64(len(rightIdx))*variance(y, rightIdx)) / float64(len(indices))
			}

			if score < bestScore {
				bestScore = score
				bestFeature = f
				bestThreshold = thresh
			}
		}
	}

	if bestFeature < 0 {
		return &DecisionTreeNode{IsLeaf: true, Value: leafValue(y, indices, isClassification)}
	}

	var leftIdx, rightIdx []int
	for _, idx := range indices {
		if X[idx][bestFeature] <= bestThreshold {
			leftIdx = append(leftIdx, idx)
		} else {
			rightIdx = append(rightIdx, idx)
		}
	}

	return &DecisionTreeNode{
		Feature:   bestFeature,
		Threshold: bestThreshold,
		Left:      buildTree(X, y, leftIdx, depth+1, maxDepth, minSamples, isClassification),
		Right:     buildTree(X, y, rightIdx, depth+1, maxDepth, minSamples, isClassification),
	}
}

func predictTree(node *DecisionTreeNode, x []float64, features []string) float64 {
	if node.IsLeaf {
		return node.Value
	}
	if node.Feature < len(x) && x[node.Feature] <= node.Threshold {
		return predictTree(node.Left, x, features)
	}
	return predictTree(node.Right, x, features)
}

func leafValue(y []float64, indices []int, isClassification bool) float64 {
	if len(indices) == 0 {
		return 0
	}
	if isClassification {
		counts := make(map[float64]int)
		for _, idx := range indices {
			counts[y[idx]]++
		}
		bestVal := 0.0
		bestCount := 0
		for v, c := range counts {
			if c > bestCount {
				bestCount = c
				bestVal = v
			}
		}
		return bestVal
	}
	sum := 0.0
	for _, idx := range indices {
		sum += y[idx]
	}
	return sum / float64(len(indices))
}

func allSame(y []float64, indices []int) bool {
	if len(indices) <= 1 {
		return true
	}
	first := y[indices[0]]
	for _, idx := range indices[1:] {
		if y[idx] != first {
			return false
		}
	}
	return true
}

func gini(y []float64, indices []int) float64 {
	counts := make(map[float64]int)
	for _, idx := range indices {
		counts[y[idx]]++
	}
	n := float64(len(indices))
	sum := 0.0
	for _, c := range counts {
		p := float64(c) / n
		sum += p * p
	}
	return 1 - sum
}

func variance(y []float64, indices []int) float64 {
	if len(indices) == 0 {
		return 0
	}
	m := 0.0
	for _, idx := range indices {
		m += y[idx]
	}
	m /= float64(len(indices))
	v := 0.0
	for _, idx := range indices {
		d := y[idx] - m
		v += d * d
	}
	return v / float64(len(indices))
}

func uniqueSorted(vals []float64) []float64 {
	sort.Float64s(vals)
	var result []float64
	for i, v := range vals {
		if i == 0 || v != vals[i-1] {
			result = append(result, v)
		}
	}
	return result
}

// ---- Random Forest ----

func trainRandomForest(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	nEstimators := getIntParam(hp, "n_estimators", 10)
	maxDepth := getIntParam(hp, "max_depth", 10)
	maxFeaturesStr := getStringParam(hp, "max_features", "sqrt")

	nFeatures := 0
	if len(X) > 0 {
		nFeatures = len(X[0])
	}

	maxFeatCount := nFeatures
	switch maxFeaturesStr {
	case "sqrt":
		maxFeatCount = int(math.Ceil(math.Sqrt(float64(nFeatures))))
	case "log2":
		maxFeatCount = int(math.Ceil(math.Log2(float64(nFeatures))))
	case "all":
		maxFeatCount = nFeatures
	}
	if maxFeatCount < 1 {
		maxFeatCount = 1
	}

	rng := rand.New(rand.NewSource(42))
	trees := make([]*DecisionTreeNode, nEstimators)

	for t := 0; t < nEstimators; t++ {
		bootstrapIdx := make([]int, len(X))
		for i := range bootstrapIdx {
			bootstrapIdx[i] = rng.Intn(len(X))
		}

		featureIdx := rng.Perm(nFeatures)[:maxFeatCount]
		sort.Ints(featureIdx)

		subX := make([][]float64, len(bootstrapIdx))
		for i, idx := range bootstrapIdx {
			subX[i] = make([]float64, maxFeatCount)
			for j, fi := range featureIdx {
				subX[i][j] = X[idx][fi]
			}
		}
		subY := make([]float64, len(bootstrapIdx))
		for i, idx := range bootstrapIdx {
			subY[i] = y[idx]
		}

		indices := make([]int, len(subX))
		for i := range indices {
			indices[i] = i
		}
		tree := buildTree(subX, subY, indices, 0, maxDepth, 2, isClassification)
		tree = remapTreeFeatures(tree, featureIdx)
		trees[t] = tree
	}

	model.ModelData = trees
	return nil
}

func remapTreeFeatures(node *DecisionTreeNode, featureMap []int) *DecisionTreeNode {
	if node == nil || node.IsLeaf {
		return node
	}
	mapped := &DecisionTreeNode{
		Feature:   featureMap[node.Feature],
		Threshold: node.Threshold,
		Left:      remapTreeFeatures(node.Left, featureMap),
		Right:     remapTreeFeatures(node.Right, featureMap),
	}
	return mapped
}

// ---- Gradient Boost ----

type GradientBoostModel struct {
	InitPred float64
	Trees    []*DecisionTreeNode
	LR       float64
}

func trainGradientBoost(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}, isClassification bool) error {
	nEstimators := getIntParam(hp, "n_estimators", 100)
	lr := getFloatParam(hp, "learning_rate", 0.1)
	maxDepth := getIntParam(hp, "max_depth", 3)

	var initPred float64
	if isClassification {
		posCount := 0.0
		for _, v := range y {
			posCount += v
		}
		p := posCount / float64(len(y))
		if p <= 0 {
			p = 1e-15
		}
		if p >= 1 {
			p = 1 - 1e-15
		}
		initPred = math.Log(p / (1 - p))
	} else {
		initPred = mean(y)
	}

	preds := make([]float64, len(y))
	for i := range preds {
		preds[i] = initPred
	}

	trees := make([]*DecisionTreeNode, 0, nEstimators)

	for t := 0; t < nEstimators; t++ {
		residuals := make([]float64, len(y))
		if isClassification {
			for i := range y {
				p := sigmoid(preds[i])
				residuals[i] = y[i] - p
			}
		} else {
			for i := range y {
				residuals[i] = y[i] - preds[i]
			}
		}

		indices := make([]int, len(X))
		for i := range indices {
			indices[i] = i
		}
		tree := buildTree(X, residuals, indices, 0, maxDepth, 2, false)
		trees = append(trees, tree)

		for i, row := range X {
			preds[i] += lr * predictTree(tree, row, model.Features)
		}
	}

	model.ModelData = &GradientBoostModel{
		InitPred: initPred,
		Trees:    trees,
		LR:       lr,
	}
	return nil
}

// ---- KNN ----

type KNNData struct {
	X [][]float64
	Y []float64
	K int
}

type indexedDist struct {
	idx  int
	dist float64
}

func trainKNN(model *TrainedModel, X [][]float64, y []float64, hp map[string]interface{}) error {
	k := getIntParam(hp, "k", 5)
	model.ModelData = &KNNData{X: X, Y: y, K: k}
	return nil
}

func euclidean(a, b []float64) float64 {
	sum := 0.0
	for i := range a {
		if i < len(b) {
			d := a[i] - b[i]
			sum += d * d
		}
	}
	return math.Sqrt(sum)
}

// ---- Matrix utilities ----

func transpose(m [][]float64) [][]float64 {
	if len(m) == 0 {
		return nil
	}
	rows, cols := len(m), len(m[0])
	t := make([][]float64, cols)
	for i := range t {
		t[i] = make([]float64, rows)
		for j := range t[i] {
			t[i][j] = m[j][i]
		}
	}
	return t
}

func matMul(a, b [][]float64) [][]float64 {
	if len(a) == 0 || len(b) == 0 {
		return nil
	}
	m, n, p := len(a), len(a[0]), len(b[0])
	result := make([][]float64, m)
	for i := range result {
		result[i] = make([]float64, p)
		for j := 0; j < p; j++ {
			for k := 0; k < n; k++ {
				result[i][j] += a[i][k] * b[k][j]
			}
		}
	}
	return result
}

func matVecMul(m [][]float64, v []float64) []float64 {
	result := make([]float64, len(m))
	for i, row := range m {
		for j, val := range row {
			if j < len(v) {
				result[i] += val * v[j]
			}
		}
	}
	return result
}

func solveLinearSystem(A [][]float64, b []float64) ([]float64, error) {
	n := len(b)
	if n == 0 {
		return nil, fmt.Errorf("empty system")
	}

	aug := make([][]float64, n)
	for i := range aug {
		aug[i] = make([]float64, n+1)
		copy(aug[i], A[i])
		aug[i][n] = b[i]
	}

	for i := 0; i < n; i++ {
		maxRow := i
		maxVal := math.Abs(aug[i][i])
		for k := i + 1; k < n; k++ {
			if math.Abs(aug[k][i]) > maxVal {
				maxVal = math.Abs(aug[k][i])
				maxRow = k
			}
		}
		aug[i], aug[maxRow] = aug[maxRow], aug[i]

		if math.Abs(aug[i][i]) < 1e-12 {
			aug[i][i] = 1e-12
		}

		for k := i + 1; k < n; k++ {
			factor := aug[k][i] / aug[i][i]
			for j := i; j <= n; j++ {
				aug[k][j] -= factor * aug[i][j]
			}
		}
	}

	x := make([]float64, n)
	for i := n - 1; i >= 0; i-- {
		x[i] = aug[i][n]
		for j := i + 1; j < n; j++ {
			x[i] -= aug[i][j] * x[j]
		}
		if math.Abs(aug[i][i]) < 1e-12 {
			x[i] = 0
		} else {
			x[i] /= aug[i][i]
		}
	}

	return x, nil
}
