package ccswitch

import (
	"context"
	"encoding/json"
	"errors"
	"strings"

	"github.com/BurntSushi/toml"
	"github.com/ewkzcz/pocketdesk/server/internal/config"
)

func DocumentProvider(ctx context.Context, app, id string) (config.DocumentAI, error) {
	if app != "claude" && app != "codex" {
		return config.DocumentAI{}, ErrNotFound
	}
	p, err := Get(ctx, app, id)
	if err != nil {
		return config.DocumentAI{}, err
	}
	db, err := open()
	if err != nil {
		return config.DocumentAI{}, err
	}
	defer db.Close()
	var raw string
	var meta struct {
		APIFormat string `json:"apiFormat"`
	}
	if db.QueryRowContext(ctx, `SELECT meta FROM providers WHERE app_type=? AND id=?`, app, id).Scan(&raw) == nil {
		_ = json.Unmarshal([]byte(raw), &meta)
	}
	return documentProvider(app, p, meta.APIFormat)
}

func documentProvider(app string, p Provider, apiFormat string) (config.DocumentAI, error) {
	var cfg config.DocumentAI
	switch app {
	case "claude":
		var c claudeConfig
		if err := json.Unmarshal(p.config, &c); err != nil {
			return cfg, err
		}
		env := strMap(c["env"])
		cfg.Format = config.DocumentMessages
		cfg.Endpoint = env["ANTHROPIC_BASE_URL"]
		cfg.Model = env["ANTHROPIC_MODEL"]
		if cfg.Model == "" {
			cfg.Model, _ = c["model"].(string)
		}
		for _, k := range []string{"ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_SMALL_FAST_MODEL"} {
			if cfg.Model == "" {
				cfg.Model = env[k]
			}
		}
		cfg.Key = env["ANTHROPIC_API_KEY"]
		if cfg.Key == "" {
			cfg.Key = env["ANTHROPIC_AUTH_TOKEN"]
			cfg.BearerAuth = cfg.Key != ""
		}
	case "codex":
		var c codexConfig
		if err := json.Unmarshal(p.config, &c); err != nil {
			return cfg, err
		}
		var t struct {
			Model     string `toml:"model"`
			Provider  string `toml:"model_provider"`
			Providers map[string]struct {
				BaseURL     string `toml:"base_url"`
				WireAPI     string `toml:"wire_api"`
				BearerToken string `toml:"experimental_bearer_token"`
			} `toml:"model_providers"`
		}
		if _, err := toml.Decode(c.Config, &t); err != nil {
			return cfg, err
		}
		provider := t.Providers[t.Provider]
		cfg.Endpoint, cfg.Model = provider.BaseURL, t.Model
		cfg.Format = config.DocumentResponses
		if provider.WireAPI == "chat" {
			cfg.Format = config.DocumentCompletions
		}
		cfg.Key, _ = c.Auth["OPENAI_API_KEY"].(string)
		if cfg.Key == "" {
			cfg.Key = provider.BearerToken
		}
	}
	switch apiFormat {
	case "openai_chat":
		cfg.Format = config.DocumentCompletions
	case "openai_responses":
		cfg.Format = config.DocumentResponses
	case "anthropic":
		cfg.Format = config.DocumentMessages
	case "":
	default:
		return config.DocumentAI{}, errors.New("此 CC Switch 供应商的接口格式不受支持")
	}
	cfg.Endpoint = strings.TrimSpace(cfg.Endpoint)
	return cfg, nil
}
