package engine

import (
	"fmt"
	"math"
	"time"
)

func registerODEExperiments() {
	Register("ode-euler", odeEuler)
	Register("ode-rk4", odeRK4)
	Register("ode-system", odeSystem)
}

// ODEFunc represents a first-order ODE: dy/dt = f(t, y)
type ODEFunc func(t float64, y []float64) []float64

// Predefined ODE systems
var odeSystems = map[string]struct {
	F       ODEFunc
	Y0      []float64
	Desc    string
	Exact   func(t float64) []float64 // exact solution if available
}{
	"exponential_decay": {
		F:    func(t float64, y []float64) []float64 { return []float64{-0.5 * y[0]} },
		Y0:   []float64{1.0},
		Desc: "dy/dt = -0.5*y, y(0)=1",
		Exact: func(t float64) []float64 { return []float64{math.Exp(-0.5 * t)} },
	},
	"harmonic_oscillator": {
		F: func(t float64, y []float64) []float64 {
			return []float64{y[1], -y[0]}
		},
		Y0:   []float64{1.0, 0.0},
		Desc: "dy1/dt=y2, dy2/dt=-y1, y(0)=[1,0]",
		Exact: func(t float64) []float64 {
			return []float64{math.Cos(t), -math.Sin(t)}
		},
	},
	"lorenz": {
		F: func(t float64, y []float64) []float64 {
			sigma := 10.0
			rho := 28.0
			beta := 8.0 / 3.0
			return []float64{
				sigma * (y[1] - y[0]),
				y[0]*(rho-y[2]) - y[1],
				y[0]*y[1] - beta*y[2],
			}
		},
		Y0:   []float64{1.0, 1.0, 1.0},
		Desc: "Lorenz system: sigma=10, rho=28, beta=8/3",
	},
	"van_der_pol": {
		F: func(t float64, y []float64) []float64 {
			mu := 1.0
			return []float64{
				y[1],
				mu*(1-y[0]*y[0])*y[1] - y[0],
			}
		},
		Y0:   []float64{2.0, 0.0},
		Desc: "Van der Pol oscillator: mu=1",
	},
	"stiff_decay": {
		F: func(t float64, y []float64) []float64 {
			return []float64{-1000*y[0] + 3000 - 2000*math.Exp(-t)}
		},
		Y0:   []float64{0.0},
		Desc: "Stiff equation: dy/dt = -1000y + 3000 - 2000*exp(-t)",
	},
}

// odeEuler solves an ODE system using forward Euler method.
// Parameters: system (string mapped via index), t_end (float), steps (int)
func odeEuler(name string, params []Parameter) (*Result, error) {
	sysIdxF, err := RequireParam(params, "system_index")
	if err != nil {
		return nil, err
	}
	tEnd, err := RequireParam(params, "t_end")
	if err != nil {
		return nil, err
	}
	stepsF, err := RequireParam(params, "steps")
	if err != nil {
		return nil, err
	}

	sysIdx := int(sysIdxF)
	steps := int(stepsF)

	sysNames := []string{"exponential_decay", "harmonic_oscillator", "lorenz", "van_der_pol", "stiff_decay"}
	if sysIdx < 0 || sysIdx >= len(sysNames) {
		return nil, fmt.Errorf("system_index must be 0-%d, got %d", len(sysNames)-1, sysIdx)
	}

	sys := odeSystems[sysNames[sysIdx]]
	dt := tEnd / float64(steps)

	y := make([]float64, len(sys.Y0))
	copy(y, sys.Y0)
	t := 0.0

	// Store trajectory at regular intervals
	storeInterval := steps / 20
	if storeInterval < 1 {
		storeInterval = 1
	}

	allValues := []float64{}
	allLabels := []string{}

	for step := 0; step <= steps; step++ {
		if step%storeInterval == 0 || step == steps {
			allValues = append(allValues, t)
			allLabels = append(allLabels, fmt.Sprintf("t_%d", step))
			for i, v := range y {
				allValues = append(allValues, v)
				allLabels = append(allLabels, fmt.Sprintf("y%d_%d", i, step))
			}
		}

		if step < steps {
			dydt := sys.F(t, y)
			for i := range y {
				y[i] += dt * dydt[i]
			}
			t += dt
		}
	}

	// Compute error if exact solution available
	if sys.Exact != nil {
		exact := sys.Exact(tEnd)
		err := 0.0
		for i := range y {
			err += (y[i] - exact[i]) * (y[i] - exact[i])
		}
		allValues = append(allValues, math.Sqrt(err))
		allLabels = append(allLabels, "final_error")
	}

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         allValues,
		Labels:         allLabels,
		Metadata:       map[string]string{"method": "euler", "system": sysNames[sysIdx]},
	}, nil
}

// odeRK4 solves an ODE system using the classic 4th-order Runge-Kutta method.
// Parameters: system_index (int), t_end (float), steps (int)
func odeRK4(name string, params []Parameter) (*Result, error) {
	sysIdxF, err := RequireParam(params, "system_index")
	if err != nil {
		return nil, err
	}
	tEnd, err := RequireParam(params, "t_end")
	if err != nil {
		return nil, err
	}
	stepsF, err := RequireParam(params, "steps")
	if err != nil {
		return nil, err
	}

	sysIdx := int(sysIdxF)
	steps := int(stepsF)

	sysNames := []string{"exponential_decay", "harmonic_oscillator", "lorenz", "van_der_pol", "stiff_decay"}
	if sysIdx < 0 || sysIdx >= len(sysNames) {
		return nil, fmt.Errorf("system_index must be 0-%d, got %d", len(sysNames)-1, sysIdx)
	}

	sys := odeSystems[sysNames[sysIdx]]
	dt := tEnd / float64(steps)

	y := make([]float64, len(sys.Y0))
	copy(y, sys.Y0)
	t := 0.0

	storeInterval := steps / 20
	if storeInterval < 1 {
		storeInterval = 1
	}

	allValues := []float64{}
	allLabels := []string{}

	for step := 0; step <= steps; step++ {
		if step%storeInterval == 0 || step == steps {
			allValues = append(allValues, t)
			allLabels = append(allLabels, fmt.Sprintf("t_%d", step))
			for i, v := range y {
				allValues = append(allValues, v)
				allLabels = append(allLabels, fmt.Sprintf("y%d_%d", i, step))
			}
		}

		if step < steps {
			n := len(y)
			k1 := sys.F(t, y)
			y2 := make([]float64, n)
			for i := range y {
				y2[i] = y[i] + 0.5*dt*k1[i]
			}
			k2 := sys.F(t+0.5*dt, y2)
			y3 := make([]float64, n)
			for i := range y {
				y3[i] = y[i] + 0.5*dt*k2[i]
			}
			k3 := sys.F(t+0.5*dt, y3)
			y4 := make([]float64, n)
			for i := range y {
				y4[i] = y[i] + dt*k3[i]
			}
			k4 := sys.F(t+dt, y4)

			for i := range y {
				y[i] += dt / 6.0 * (k1[i] + 2*k2[i] + 2*k3[i] + k4[i])
			}
			t += dt
		}
	}

	if sys.Exact != nil {
		exact := sys.Exact(tEnd)
		errVal := 0.0
		for i := range y {
			errVal += (y[i] - exact[i]) * (y[i] - exact[i])
		}
		allValues = append(allValues, math.Sqrt(errVal))
		allLabels = append(allLabels, "final_error")
	}

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         allValues,
		Labels:         allLabels,
		Metadata:       map[string]string{"method": "rk4", "system": sysNames[sysIdx]},
	}, nil
}

// odeSystem solves a coupled system with noise injection for uncertainty quantification.
// Parameters: system_index (int), t_end (float), steps (int), noise_amplitude (float)
// TODO: Uses GlobalRand for noise injection - not reproducible.
func odeSystem(name string, params []Parameter) (*Result, error) {
	sysIdxF, err := RequireParam(params, "system_index")
	if err != nil {
		return nil, err
	}
	tEnd, err := RequireParam(params, "t_end")
	if err != nil {
		return nil, err
	}
	stepsF, err := RequireParam(params, "steps")
	if err != nil {
		return nil, err
	}
	noiseAmp, _ := GetParam(params, "noise_amplitude")
	if noiseAmp == 0 {
		noiseAmp = 0.01
	}

	sysIdx := int(sysIdxF)
	steps := int(stepsF)

	sysNames := []string{"exponential_decay", "harmonic_oscillator", "lorenz", "van_der_pol", "stiff_decay"}
	if sysIdx < 0 || sysIdx >= len(sysNames) {
		return nil, fmt.Errorf("system_index must be 0-%d, got %d", len(sysNames)-1, sysIdx)
	}

	sys := odeSystems[sysNames[sysIdx]]
	dt := tEnd / float64(steps)

	y := make([]float64, len(sys.Y0))
	copy(y, sys.Y0)
	t := 0.0

	for step := 0; step < steps; step++ {
		n := len(y)
		k1 := sys.F(t, y)
		y2 := make([]float64, n)
		for i := range y {
			y2[i] = y[i] + 0.5*dt*k1[i]
		}
		k2 := sys.F(t+0.5*dt, y2)
		y3 := make([]float64, n)
		for i := range y {
			y3[i] = y[i] + 0.5*dt*k2[i]
		}
		k3 := sys.F(t+0.5*dt, y3)
		y4 := make([]float64, n)
		for i := range y {
			y4[i] = y[i] + dt*k3[i]
		}
		k4 := sys.F(t+dt, y4)

		for i := range y {
			y[i] += dt/6.0*(k1[i]+2*k2[i]+2*k3[i]+k4[i]) + noiseAmp*GlobalRand.NormFloat64()*math.Sqrt(dt)
		}
		t += dt
	}

	allValues := make([]float64, 0, len(y)+2)
	allLabels := make([]string, 0, len(y)+2)
	allValues = append(allValues, t)
	allLabels = append(allLabels, "final_t")
	for i, v := range y {
		allValues = append(allValues, v)
		allLabels = append(allLabels, fmt.Sprintf("y%d_final", i))
	}

	if sys.Exact != nil {
		exact := sys.Exact(tEnd)
		errVal := 0.0
		for i := range y {
			errVal += (y[i] - exact[i]) * (y[i] - exact[i])
		}
		allValues = append(allValues, math.Sqrt(errVal))
		allLabels = append(allLabels, "final_error_with_noise")
	}

	return &Result{
		ExperimentName: name,
		Timestamp:      time.Now(),
		Parameters:     params,
		Values:         allValues,
		Labels:         allLabels,
		Metadata:       map[string]string{"method": "rk4_with_noise", "system": sysNames[sysIdx]},
	}, nil
}
