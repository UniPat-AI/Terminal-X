package engine

import (
	"fmt"
	"math"
	"sort"
	"time"
)

func registerStatsExperiments() {
	Register("stats-ttest", statsTTest)
	Register("stats-chi-squared", statsChiSquared)
	Register("stats-ks-test", statsKSTest)
}

// statsTTest performs a two-sample t-test.
// Parameters: n1 (int), n2 (int), mean1 (float), mean2 (float), std1 (float), std2 (float)
// Generates two samples from normal distributions and tests if means are significantly different.
// TODO: Uses GlobalRand - not reproducible.
func statsTTest(name string, params []Parameter) (*Result, error) {
	n1F, err := RequireParam(params, "n1")
	if err != nil {
		return nil, err
	}
	n2F, err := RequireParam(params, "n2")
	if err != nil {
		return nil, err
	}
	mean1, err := RequireParam(params, "mean1")
	if err != nil {
		return nil, err
	}
	mean2, err := RequireParam(params, "mean2")
	if err != nil {
		return nil, err
	}
	std1, err := RequireParam(params, "std1")
	if err != nil {
		return nil, err
	}
	std2, err := RequireParam(params, "std2")
	if err != nil {
		return nil, err
	}

	n1, n2 := int(n1F), int(n2F)

	// Generate samples
	sample1 := make([]float64, n1)
	for i := range sample1 {
		sample1[i] = GlobalRand.NormFloat64()*std1 + mean1
	}
	sample2 := make([]float64, n2)
	for i := range sample2 {
		sample2[i] = GlobalRand.NormFloat64()*std2 + mean2
	}

	// Compute sample statistics
	sMean1, sVar1 := sampleMeanVar(sample1)
	sMean2, sVar2 := sampleMeanVar(sample2)

	// Welch's t-test
	se := math.Sqrt(sVar1/float64(n1) + sVar2/float64(n2))
	tStat := 0.0
	if se > 1e-300 {
		tStat = (sMean1 - sMean2) / se
	}

	// Welch-Satterthwaite degrees of freedom
	num := math.Pow(sVar1/float64(n1)+sVar2/float64(n2), 2)
	denom := math.Pow(sVar1/float64(n1), 2)/float64(n1-1) + math.Pow(sVar2/float64(n2), 2)/float64(n2-1)
	df := 0.0
	if denom > 1e-300 {
		df = num / denom
	}

	// Approximate p-value using normal distribution for large df
	pValue := 2.0 * normalCDF(-math.Abs(tStat))

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         []float64{tStat, pValue, df, sMean1, sMean2, sVar1, sVar2},
		Labels:         []string{"t_statistic", "p_value", "degrees_of_freedom", "sample_mean1", "sample_mean2", "sample_var1", "sample_var2"},
		Metadata:       map[string]string{"method": "welch_ttest"},
	}, nil
}

// statsChiSquared performs a chi-squared goodness-of-fit test.
// Parameters: n_categories (int), n_observations (int)
// Generates observed counts from a multinomial and tests uniformity.
// TODO: Uses GlobalRand - not reproducible.
func statsChiSquared(name string, params []Parameter) (*Result, error) {
	nCatF, err := RequireParam(params, "n_categories")
	if err != nil {
		return nil, err
	}
	nObsF, err := RequireParam(params, "n_observations")
	if err != nil {
		return nil, err
	}

	nCat := int(nCatF)
	nObs := int(nObsF)

	if nCat < 2 || nCat > 100 {
		return nil, fmt.Errorf("n_categories must be 2-100, got %d", nCat)
	}

	// Generate observed counts (slightly non-uniform to make interesting)
	observed := make([]float64, nCat)
	for i := 0; i < nObs; i++ {
		// Slightly biased: first category gets a bit more weight
		idx := GlobalRand.Intn(nCat)
		if GlobalRand.Float64() < 0.1 {
			idx = 0
		}
		observed[idx]++
	}

	// Expected under uniform
	expected := float64(nObs) / float64(nCat)

	// Chi-squared statistic
	chiSq := 0.0
	for _, obs := range observed {
		diff := obs - expected
		chiSq += diff * diff / expected
	}

	df := float64(nCat - 1)

	// Approximate p-value for chi-squared (using Wilson-Hilferty)
	z := math.Pow(chiSq/df, 1.0/3.0) - (1.0 - 2.0/(9.0*df))
	z /= math.Sqrt(2.0 / (9.0 * df))
	pValue := 1.0 - normalCDF(z)

	allValues := []float64{chiSq, pValue, df}
	allLabels := []string{"chi_squared_statistic", "p_value", "degrees_of_freedom"}
	for i, obs := range observed {
		allValues = append(allValues, obs)
		allLabels = append(allLabels, fmt.Sprintf("observed_%d", i))
	}

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         allValues,
		Labels:         allLabels,
		Metadata:       map[string]string{"method": "chi_squared_gof", "null_hypothesis": "uniform"},
	}, nil
}

// statsKSTest performs a two-sample Kolmogorov-Smirnov test.
// Parameters: n1 (int), n2 (int), dist1_mean (float), dist1_std (float), dist2_mean (float), dist2_std (float)
// TODO: Uses GlobalRand - not reproducible.
func statsKSTest(name string, params []Parameter) (*Result, error) {
	n1F, err := RequireParam(params, "n1")
	if err != nil {
		return nil, err
	}
	n2F, err := RequireParam(params, "n2")
	if err != nil {
		return nil, err
	}
	mean1, err := RequireParam(params, "dist1_mean")
	if err != nil {
		return nil, err
	}
	std1, err := RequireParam(params, "dist1_std")
	if err != nil {
		return nil, err
	}
	mean2, err := RequireParam(params, "dist2_mean")
	if err != nil {
		return nil, err
	}
	std2, err := RequireParam(params, "dist2_std")
	if err != nil {
		return nil, err
	}

	n1, n2 := int(n1F), int(n2F)

	// Generate samples
	sample1 := make([]float64, n1)
	for i := range sample1 {
		sample1[i] = GlobalRand.NormFloat64()*std1 + mean1
	}
	sample2 := make([]float64, n2)
	for i := range sample2 {
		sample2[i] = GlobalRand.NormFloat64()*std2 + mean2
	}

	sort.Float64s(sample1)
	sort.Float64s(sample2)

	// Compute KS statistic
	dMax := 0.0
	i, j := 0, 0
	for i < n1 && j < n2 {
		cdf1 := float64(i+1) / float64(n1)
		cdf2 := float64(j+1) / float64(n2)

		d := math.Abs(cdf1 - cdf2)
		if d > dMax {
			dMax = d
		}

		if sample1[i] <= sample2[j] {
			i++
		} else {
			j++
		}
	}

	// Approximate p-value
	n := float64(n1*n2) / float64(n1+n2)
	lambda := (math.Sqrt(n) + 0.12 + 0.11/math.Sqrt(n)) * dMax
	pValue := 2.0 * math.Exp(-2.0*lambda*lambda)
	if pValue > 1.0 {
		pValue = 1.0
	}

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         []float64{dMax, pValue, float64(n1), float64(n2)},
		Labels:         []string{"ks_statistic", "p_value", "sample_size_1", "sample_size_2"},
		Metadata:       map[string]string{"method": "two_sample_ks"},
	}, nil
}

func sampleMeanVar(data []float64) (float64, float64) {
	n := float64(len(data))
	if n == 0 {
		return 0, 0
	}
	mean := 0.0
	for _, v := range data {
		mean += v
	}
	mean /= n

	variance := 0.0
	for _, v := range data {
		variance += (v - mean) * (v - mean)
	}
	if n > 1 {
		variance /= (n - 1)
	}
	return mean, variance
}

func normalCDF(x float64) float64 {
	return 0.5 * (1.0 + math.Erf(x/math.Sqrt(2.0)))
}
