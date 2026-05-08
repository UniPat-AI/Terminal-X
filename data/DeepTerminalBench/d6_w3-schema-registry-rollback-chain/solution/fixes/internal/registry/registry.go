package registry

import (
	"errors"
	"fmt"
	"sort"

	"schema-registry/internal/schema"
)

var ErrNoCompatibleSchema = errors.New("no compatible schema")

type Registry struct {
	schemas map[int]schema.Schema
	order   []int
}

func NewRegistry(initial []schema.Schema) (*Registry, error) {
	r := &Registry{schemas: map[int]schema.Schema{}}
	for _, s := range initial {
		if err := r.insertUnchecked(s); err != nil {
			return nil, err
		}
	}
	return r, nil
}

func (r *Registry) Register(candidate schema.Schema) error {
	if len(r.order) > 0 {
		latest := r.schemas[r.order[len(r.order)-1]]
		if candidate.Version <= latest.Version {
			return fmt.Errorf("version must increase: got %d latest %d", candidate.Version, latest.Version)
		}
		if err := schema.ValidateTransition(latest, candidate); err != nil {
			return err
		}
	}
	return r.insertUnchecked(candidate)
}

func (r *Registry) BestVersionForClient(clientVersion int) (int, error) {
	if len(r.order) == 0 {
		return 0, ErrNoCompatibleSchema
	}
	baselineVersion, ok := r.resolveBaselineVersion(clientVersion)
	if !ok {
		return 0, ErrNoCompatibleSchema
	}
	reachable := map[int]bool{baselineVersion: true}
	versions := r.order

	for _, candidateVersion := range versions {
		if candidateVersion <= baselineVersion {
			continue
		}
		candidate := r.schemas[candidateVersion]
		for _, prevVersion := range versions {
			if prevVersion >= candidateVersion || !reachable[prevVersion] {
				continue
			}
			previous := r.schemas[prevVersion]
			if err := schema.ValidateTransition(previous, candidate); err == nil {
				reachable[candidateVersion] = true
				break
			}
		}
	}

	for i := len(versions) - 1; i >= 0; i-- {
		if reachable[versions[i]] {
			return versions[i], nil
		}
	}
	return 0, ErrNoCompatibleSchema
}

func (r *Registry) resolveBaselineVersion(clientVersion int) (int, bool) {
	if _, ok := r.schemas[clientVersion]; ok {
		return clientVersion, true
	}
	best := 0
	for _, v := range r.order {
		if v <= clientVersion {
			best = v
		}
	}
	if best == 0 {
		return 0, false
	}
	return best, true
}

func (r *Registry) Schema(version int) (schema.Schema, bool) {
	s, ok := r.schemas[version]
	return s, ok
}

func (r *Registry) LatestVersion() (int, bool) {
	if len(r.order) == 0 {
		return 0, false
	}
	return r.order[len(r.order)-1], true
}

func (r *Registry) Versions() []int {
	out := make([]int, len(r.order))
	copy(out, r.order)
	return out
}

func (r *Registry) insertUnchecked(s schema.Schema) error {
	if _, ok := r.schemas[s.Version]; ok {
		return fmt.Errorf("duplicate schema version %d", s.Version)
	}
	r.schemas[s.Version] = s
	r.order = append(r.order, s.Version)
	sort.Ints(r.order)
	return nil
}
