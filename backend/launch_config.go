package main

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode"
)

func providerFromLaunch(args []string, owner io.Reader) (*provider, io.Reader, error) {
	p := newProvider()
	if len(args) == 0 {
		p.fireworks = selectFireworks("", "", "")
		return p, owner, nil
	}
	if len(args) != 1 || args[0] != "--configuration-pipe" {
		return nil, nil, errors.New("invalid helper arguments")
	}

	input := bufio.NewReaderSize(owner, 4096)
	line, err := input.ReadSlice('\n')
	if err != nil {
		return nil, nil, errors.New("could not read helper configuration")
	}
	var config struct {
		APIKey          string `json:"apiKey"`
		AgentID         string `json:"agentID"`
		AnswerProvider  string `json:"answerProvider"`
		FireworksAPIKey string `json:"fireworksAPIKey"`
		FireworksModel  string `json:"fireworksModel"`
	}
	if err := json.Unmarshal(line, &config); err != nil {
		return nil, nil, errors.New("invalid helper configuration")
	}
	if !validLaunchKey(config.APIKey) || !validLaunchKey(config.FireworksAPIKey) ||
		(config.AgentID != "" && !validID.MatchString(config.AgentID)) ||
		(config.AnswerProvider != "" && config.AnswerProvider != "fireworks" && config.AnswerProvider != "elevenlabs") ||
		(config.FireworksModel != "" && (len(config.FireworksModel) > 256 || !validFireworksModel.MatchString(config.FireworksModel))) {
		return nil, nil, errors.New("invalid provider settings")
	}

	if config.APIKey != "" {
		p.key = func(context.Context) string {
			if managed := strings.TrimSpace(os.Getenv("ELEVENLABS_API_KEY")); managed != "" {
				return managed
			}
			return config.APIKey
		}
		if p.dir != "" && strings.TrimSpace(os.Getenv("ELEVENLABS_API_KEY")) == "" {
			// A draft for a different account must never replace the current
			// installation's cached agent. A later save reuses the draft's agent.
			digest := sha256.Sum256([]byte(config.APIKey))
			p.dir = filepath.Join(p.dir, "Credentials", hex.EncodeToString(digest[:]))
			p.legacyAgent = func(context.Context) string { return "" }
		}
	}
	if p.configuredAgent == "" {
		p.configuredAgent = config.AgentID
	}
	p.fireworks = selectFireworks(config.AnswerProvider, config.FireworksAPIKey, config.FireworksModel)
	return p, input, nil
}

func validLaunchKey(key string) bool {
	return len(key) <= 512 && !strings.ContainsFunc(key, func(r rune) bool {
		return unicode.IsControl(r) || unicode.IsSpace(r)
	})
}
