package server

import "schema-registry/internal/registry"

type Negotiator struct {
	Registry *registry.Registry
}

func (n *Negotiator) ResolveVersion(clientVersion int) (int, error) {
	return n.Registry.BestVersionForClient(clientVersion)
}
