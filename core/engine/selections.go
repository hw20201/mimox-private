package engine

import (
	"fmt"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/config"
)

// SelectKey is the top-level key under which the app passes the user's
// choice per group ({group: member}, SPEC §3.6). The app's database is where
// choices live; mihomo's own store (profile.store-selected) is not used then.
const SelectKey = "x-mimox-select"

func extractSelections(configYAML []byte) (map[string]string, error) {
	var raw struct {
		Select map[string]string `yaml:"x-mimox-select"`
	}
	if err := yaml.Unmarshal(configYAML, &raw); err != nil {
		return nil, fmt.Errorf("%s: %w", SelectKey, err)
	}
	return raw.Select, nil
}

// applySelections sets each group's choice on the parsed config, before
// mihomo starts its listeners: the first connection already goes through the
// chosen node, not through the group's first member. Same call as the
// controller's PUT /proxies/{group} (Set, which checks the member exists);
// an unknown group or member keeps the default, and the app's restore after
// start reports it.
func applySelections(cfg *config.Config, sel map[string]string) {
	if sel == nil {
		return
	}
	if cfg.Profile != nil {
		// Otherwise ApplyConfig re-applies mihomo's cached (older) choices
		// over these.
		cfg.Profile.StoreSelected = false
	}
	for group, member := range sel {
		p, ok := cfg.Proxies[group]
		if !ok {
			continue
		}
		if s, ok := p.Adapter().(outboundgroup.SelectAble); ok {
			_ = s.Set(member)
		}
	}
}
