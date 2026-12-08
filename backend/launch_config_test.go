package main

import (
	"context"
	"io"
	"strings"
	"testing"
)

func TestLaunchConfigurationPreservesTheOwnerPipe(t *testing.T) {
	t.Setenv("ELEVENLABS_API_KEY", "")
	t.Setenv("ELEVENLABS_AGENT_ID", "")
	source := strings.NewReader("{\"apiKey\":\"fixture-key\",\"agentID\":\"fixture-agent\"}\nremaining")
	p, owner, err := providerFromLaunch([]string{"--configuration-pipe"}, source)
	if err != nil || p.key(context.Background()) != "fixture-key" || p.configuredAgent != "fixture-agent" {
		t.Fatal("helper settings were not loaded")
	}
	tail, err := io.ReadAll(owner)
	if err != nil || string(tail) != "remaining" {
		t.Fatal("helper configuration consumed bytes from the owner stream")
	}
}

func TestLaunchConfigurationPrefersManagedSettings(t *testing.T) {
	t.Setenv("ELEVENLABS_API_KEY", "managed-key")
	t.Setenv("ELEVENLABS_AGENT_ID", "managed-agent")
	source := strings.NewReader("{\"apiKey\":\"saved-key\",\"agentID\":\"saved-agent\"}\n")
	p, _, err := providerFromLaunch([]string{"--configuration-pipe"}, source)
	if err != nil || p.key(context.Background()) != "managed-key" || p.configuredAgent != "managed-agent" {
		t.Fatal("managed provider settings were overridden")
	}
}

func TestDifferentSavedCredentialsKeepSeparateAgentCaches(t *testing.T) {
	t.Setenv("ELEVENLABS_API_KEY", "")
	t.Setenv("ELEVENLABS_AGENT_ID", "")
	first, _, firstErr := providerFromLaunch([]string{"--configuration-pipe"},
		strings.NewReader("{\"apiKey\":\"first-fixture\"}\n"))
	second, _, secondErr := providerFromLaunch([]string{"--configuration-pipe"},
		strings.NewReader("{\"apiKey\":\"second-fixture\"}\n"))
	if firstErr != nil || secondErr != nil {
		t.Fatal("helper rejected a valid test credential")
	}
	if first.dir == second.dir || strings.Contains(first.dir, "first-fixture") || strings.Contains(second.dir, "second-fixture") {
		t.Fatal("saved credentials did not get private, distinct agent caches")
	}
}

func TestLaunchConfigurationRejectsOversizedAndMalformedPayloads(t *testing.T) {
	for _, line := range []string{
		"invalid\n",
		strings.Repeat("x", 5000) + "\n",
		"{\"agentID\":\"invalid/agent\"}\n",
		"{\"answerProvider\":\"unknown\"}\n",
		"{\"fireworksModel\":\"https://example.invalid/answer\"}\n",
		"{\"fireworksAPIKey\":\"contains whitespace\"}\n",
	} {
		if _, _, err := providerFromLaunch([]string{"--configuration-pipe"}, strings.NewReader(line)); err == nil {
			t.Fatal("helper accepted invalid provider settings")
		}
	}
}

func TestLaunchSelectsConfiguredFireworksAnswerProvider(t *testing.T) {
	for _, test := range []struct {
		name, config, envKey, envModel, wantKey, wantModel string
	}{
		{name: "legacy setup remains ElevenLabs"},
		{name: "environment enables Fireworks", envKey: "fixture", wantKey: "fixture", wantModel: defaultFireworksModel},
		{
			name:    "saved choice enables Fireworks",
			config:  `{"answerProvider":"fireworks","fireworksAPIKey":"saved","fireworksModel":"accounts/example/deployments/custom"}`,
			wantKey: "saved", wantModel: "accounts/example/deployments/custom",
		},
		{
			name:   "explicit ElevenLabs overrides implicit environment choice",
			config: `{"answerProvider":"elevenlabs"}`, envKey: "managed",
		},
		{
			name:   "saved key and model override stale environment values",
			config: `{"answerProvider":"fireworks","fireworksAPIKey":"saved","fireworksModel":"accounts/fireworks/models/test"}`,
			envKey: "managed", envModel: "accounts/fireworks/models/managed",
			wantKey: "saved", wantModel: "accounts/fireworks/models/test",
		},
		{
			name:   "saved key without model uses the default rather than an inherited model",
			config: `{"answerProvider":"fireworks","fireworksAPIKey":"saved"}`,
			envKey: "managed", envModel: "accounts/fireworks/models/managed",
			wantKey: "saved", wantModel: defaultFireworksModel,
		},
		{
			name:   "explicit Fireworks selection without key reports configuration during handshake",
			config: `{"answerProvider":"fireworks"}`, wantModel: defaultFireworksModel,
		},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Setenv("FIREWORKS_API_KEY", test.envKey)
			t.Setenv("FIREWORKS_MODEL", test.envModel)
			var args []string
			if test.config != "" {
				args = []string{"--configuration-pipe"}
			}
			p, _, err := providerFromLaunch(args, strings.NewReader(test.config+"\n"))
			if err != nil {
				t.Fatal(err)
			}
			if test.wantModel == "" {
				if p.fireworks != nil {
					t.Fatal("the answer provider should remain ElevenLabs")
				}
				return
			}
			if p.fireworks == nil || p.fireworks.model != test.wantModel || p.fireworks.key != test.wantKey {
				t.Fatal("the Fireworks provider did not use the expected settings")
			}
		})
	}
}
