package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestRelayAccess(t *testing.T) {
	dial := func(context.Context, string, transcriptionOptions) (*websocket.Conn, error) {
		t.Error("unexpected upstream request")
		return nil, errors.New("unexpected")
	}
	s := httptest.NewServer(handler("local-proof", dial))
	defer s.Close()
	for _, tc := range []struct {
		name, path, auth, origin string
		status                   int
	}{
		{"anonymous", "/answers", "", "", 401}, {"incorrect", "/transcription", "Bearer other", "", 401}, {"unknown", "/other", "Bearer local-proof", "", 404}, {"browser", "/answers", "Bearer local-proof", "https://example.org", 403},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := http.Header{"Authorization": {tc.auth}}
			if tc.origin != "" {
				h.Set("Origin", tc.origin)
			}
			_, resp, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+tc.path, h)
			if err == nil || resp == nil || resp.StatusCode != tc.status {
				t.Fatalf("unexpected response: %v", err)
			}
			resp.Body.Close()
		})
	}
}

func TestHealthRequiresAuthenticationWithoutDialingProvider(t *testing.T) {
	h := handler("local-proof", func(context.Context, string, transcriptionOptions) (*websocket.Conn, error) {
		t.Error("health check attempted to connect to provider")
		return nil, errors.New("unexpected")
	})
	for _, tc := range []struct {
		method string
		auth   string
		status int
	}{
		{http.MethodGet, "", http.StatusUnauthorized},
		{http.MethodGet, "Bearer local-proof", http.StatusNoContent},
		{http.MethodPost, "Bearer local-proof", http.StatusMethodNotAllowed},
	} {
		request := httptest.NewRequest(tc.method, "/health", nil)
		request.Header.Set("Authorization", tc.auth)
		response := httptest.NewRecorder()
		h.ServeHTTP(response, request)
		if response.Code != tc.status {
			t.Errorf("%s with auth %q returned %d, want %d", tc.method, tc.auth, response.Code, tc.status)
		}
	}
}

func TestRelayTranscription(t *testing.T) {
	up := websocket.Upgrader{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("xi-api-key") != "fixture" || r.Header.Get("Authorization") != "" || r.URL.Query().Get("model_id") != "scribe_v2_realtime" || r.URL.Query().Get("language_code") != "en" {
			t.Error("incorrect upstream credentials or model")
		}
		if r.URL.Query().Get("keepalive_interval_ms") != "5000" {
			t.Error("transcription keepalive was not enabled")
		}
		if terms := r.URL.Query()["keyterms"]; len(terms) != 2 || terms[0] != "C++" || terms[1] != "PostgreSQL" {
			t.Errorf("incorrect transcription vocabulary %q", terms)
		}
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		kind, data, err := c.ReadMessage()
		if err == nil {
			c.WriteMessage(kind, data)
		}
	}))
	defer upstream.Close()
	p := newProvider()
	p.key = func(context.Context) string { return "fixture" }
	p.scribe = "ws" + strings.TrimPrefix(upstream.URL, "http")
	s := httptest.NewServer(handler("local", p.dial))
	defer s.Close()
	c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/transcription?keyterms=C%2B%2B&keyterms=PostgreSQL&keyterms=postgresql", http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if err := c.WriteMessage(websocket.TextMessage, []byte("audio frame")); err != nil {
		t.Fatal(err)
	}
	_, data, err := c.ReadMessage()
	if err != nil || string(data) != "audio frame" {
		t.Fatalf("relay response %q, %v", data, err)
	}
}

func TestTranscriptionFillsCaptureGapsWithSilentPCM(t *testing.T) {
	upgrader := websocket.Upgrader{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		socket, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer socket.Close()
		if err := socket.WriteJSON(map[string]string{"message_type": "session_started"}); err != nil {
			return
		}
		for {
			kind, data, err := socket.ReadMessage()
			if err != nil || socket.WriteMessage(kind, data) != nil {
				return
			}
		}
	}))
	defer upstream.Close()
	p := newProvider()
	p.key = func(context.Context) string { return "fixture" }
	p.scribe = "ws" + strings.TrimPrefix(upstream.URL, "http")
	relay := httptest.NewServer(handler("local", p.dial))
	defer relay.Close()
	socket, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(relay.URL, "http")+"/transcription",
		http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	if err := socket.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, _, err := socket.ReadMessage(); err != nil {
		t.Fatal(err)
	}
	var silent struct {
		Type       string `json:"message_type"`
		SampleRate int    `json:"sample_rate"`
		Audio      string `json:"audio_base_64"`
	}
	if err := socket.ReadJSON(&silent); err != nil {
		t.Fatal("idle capture received no silence packet:", err)
	}
	pcm, err := base64.StdEncoding.DecodeString(silent.Audio)
	if err != nil || silent.Type != "input_audio_chunk" || silent.SampleRate != 16000 ||
		!bytes.Equal(pcm, make([]byte, 3200)) {
		t.Fatal("the generated silence is not 100 ms of 16 kHz mono PCM")
	}
	voice := []byte(`{"message_type":"input_audio_chunk","sample_rate":16000,"audio_base_64":"AACAAA=="}`)
	if err := socket.WriteMessage(websocket.TextMessage, voice); err != nil {
		t.Fatal(err)
	}
	for {
		_, data, err := socket.ReadMessage()
		if err != nil {
			t.Fatal("real audio was not forwarded after the gap:", err)
		}
		if bytes.Equal(data, voice) {
			break
		}
	}
}

func TestRelayTranscriptionLanguages(t *testing.T) {
	upgrader := websocket.Upgrader{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		_ = c.WriteJSON(map[string]string{"language": r.URL.Query().Get("language_code")})
	}))
	defer upstream.Close()
	p := newProvider()
	p.key = func(context.Context) string { return "fixture" }
	p.scribe = "ws" + strings.TrimPrefix(upstream.URL, "http")
	s := httptest.NewServer(handler("local", p.dial))
	defer s.Close()
	endpoint := "ws" + strings.TrimPrefix(s.URL, "http") + "/transcription?language_code="
	headers := http.Header{"Authorization": {"Bearer local"}}
	for _, language := range []string{"es", "fr", "de", "hi"} {
		t.Run(language, func(t *testing.T) {
			c, _, err := websocket.DefaultDialer.Dial(endpoint+language, headers)
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			var event map[string]string
			if err := c.ReadJSON(&event); err != nil || event["language"] != language {
				t.Fatalf("upstream language: got %q, want %q, error %v", event["language"], language, err)
			}
		})
	}
	for _, invalid := range []string{"", "xx", "en&language_code=es"} {
		_, response, err := websocket.DefaultDialer.Dial(endpoint+invalid, headers)
		if err == nil || response == nil || response.StatusCode != http.StatusBadRequest {
			t.Fatalf("invalid query %q was not rejected: %v", invalid, err)
		}
		response.Body.Close()
	}
}

func TestRelayCancelsDialWhenTheClientLeaves(t *testing.T) {
	started := make(chan struct{})
	cancelled := make(chan error, 1)
	s := httptest.NewServer(handler("local", func(ctx context.Context, path string, _ transcriptionOptions) (*websocket.Conn, error) {
		close(started)
		<-ctx.Done()
		cancelled <- ctx.Err()
		return nil, ctx.Err()
	}))
	defer s.Close()
	conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/transcription",
		http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("upstream dial did not start")
	}
	conn.Close()
	select {
	case err := <-cancelled:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("expected local socket close to cancel dial, got %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("client disconnect did not cancel the pending dial")
	}
}

func TestRelayBoundsAudioWhileUpstreamIsConnecting(t *testing.T) {
	cancelled := make(chan struct{}, 1)
	s := httptest.NewServer(handler("local", func(ctx context.Context, _ string, _ transcriptionOptions) (*websocket.Conn, error) {
		<-ctx.Done()
		cancelled <- struct{}{}
		return nil, ctx.Err()
	}))
	defer s.Close()
	conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/transcription",
		http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	for i := 0; i < 9; i++ {
		if err := conn.WriteMessage(websocket.TextMessage, []byte("fixture audio packet")); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case <-cancelled:
	case <-time.After(2 * time.Second):
		t.Fatal("stale audio was accepted while the upstream dial was blocked")
	}
}

func TestTranscriptionHeartbeat(t *testing.T) {
	const (
		pingInterval = 20 * time.Millisecond
		pongTimeout  = 300 * time.Millisecond
	)
	for _, replies := range []bool{true, false} {
		name := "without a reply"
		if replies {
			name = "while no speech is sent"
		}
		t.Run(name, func(t *testing.T) {
			pingSeen := make(chan struct{}, 1)
			upgrader := websocket.Upgrader{}
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				c, err := upgrader.Upgrade(w, r, nil)
				if err != nil {
					return
				}
				defer c.Close()
				firstPing := time.Time{}
				c.SetPingHandler(func(data string) error {
					if firstPing.IsZero() {
						firstPing = time.Now()
						pingSeen <- struct{}{}
					}
					if !replies {
						return nil
					}
					if err := c.WriteControl(websocket.PongMessage, []byte(data), time.Now().Add(time.Second)); err != nil {
						return err
					}
					if time.Since(firstPing) > pongTimeout {
						return c.WriteJSON(map[string]string{"message_type": "partial_transcript", "text": ""})
					}
					return nil
				})
				_, _, _ = c.ReadMessage()
			}))
			defer upstream.Close()
			p := newProvider()
			p.key = func(context.Context) string { return "fixture" }
			p.scribe = "ws" + strings.TrimPrefix(upstream.URL, "http")
			s := httptest.NewServer(relayHandler("local", p.dial, pingInterval, pongTimeout, nil))
			defer s.Close()
			c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/transcription", http.Header{"Authorization": {"Bearer local"}})
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			if err := c.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
				t.Fatal(err)
			}
			var event map[string]string
			err = c.ReadJSON(&event)
			select {
			case <-pingSeen:
			default:
				t.Fatal("the relay sent no upstream ping")
			}
			if replies {
				if err != nil || event["message_type"] != "partial_transcript" {
					t.Fatalf("a silent connection with pongs should stay open: %v, %v", event, err)
				}
				return
			}
			var networkError net.Error
			if err == nil || (errors.As(err, &networkError) && networkError.Timeout()) {
				t.Fatalf("the relay should close when the upstream stops answering: %v", err)
			}
		})
	}
}

func TestTranscriptionErrorsUseSanitizedFailureCodes(t *testing.T) {
	upgrader := websocket.Upgrader{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		_ = c.WriteJSON(map[string]string{"message_type": "rate_limited", "error": "private provider detail"})
	}))
	defer upstream.Close()
	p := newProvider()
	p.key = func(context.Context) string { return "fixture" }
	p.scribe = "ws" + strings.TrimPrefix(upstream.URL, "http")
	s := httptest.NewServer(handler("local", p.dial))
	defer s.Close()
	c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/transcription", http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	var event relayFailure
	if err := c.ReadJSON(&event); err != nil || event.MessageType != "error" || event.Code != failureRateLimited ||
		!strings.Contains(event.Message, "rate limits") || strings.Contains(event.Message, "private") {
		t.Fatalf("invalid transcription error: %+v, %v", event, err)
	}
}

func TestProviderFailureMessages(t *testing.T) {
	for _, tc := range []struct {
		name         string
		err          error
		expected     string
		code         failureCode
		retryAfterMS int64
	}{
		{"denied", providerStatus(403, ""), "denied access", failureAuthentication, 0},
		{"quota", providerStatus(402, ""), "billing", failureQuota, 0},
		{"rate limited", providerStatus(429, "3"), "rate limits", failureRateLimited, 3000},
		{"unavailable", providerStatus(503, "4"), "HTTP 503", failureUnavailable, 4000},
		{"provider error", providerStatus(400, ""), "HTTP 400", failureProvider, 0},
		{"configuration", configurationError("Missing configuration"), "configuration", failureConfiguration, 0},
		{"internal", errors.New("private-url-and-credential"), "could not connect", failureUnavailable, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := httptest.NewServer(handler("local", func(context.Context, string, transcriptionOptions) (*websocket.Conn, error) { return nil, tc.err }))
			defer s.Close()
			c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/answers", http.Header{"Authorization": {"Bearer local"}})
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			var event relayFailure
			if err := c.ReadJSON(&event); err != nil || event.Type != "error" || event.MessageType != "error" ||
				event.Code != tc.code || event.RetryAfterMS != tc.retryAfterMS ||
				!strings.Contains(event.Message, tc.expected) || strings.Contains(event.Message, "private-url") {
				t.Fatalf("invalid error event: %+v, %v", event, err)
			}
		})
	}
}

func TestRetryAfter(t *testing.T) {
	now := time.Date(2026, time.December, 8, 9, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		header string
		ms     int64
	}{
		{"4", 4000},
		{now.Add(5 * time.Second).Format(http.TimeFormat), 5000},
		{now.Add(-time.Second).Format(http.TimeFormat), 0},
		{"ignored", 0},
	} {
		if got := retryAfterMillis(tc.header, now); got != tc.ms {
			t.Errorf("Retry-After %q: %d ms, want %d ms", tc.header, got, tc.ms)
		}
	}
}

func TestPrivateAgentProvisioning(t *testing.T) {
	calls := 0
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		if r.Method != "POST" || r.URL.Path != "/convai/agents/create" || r.Header.Get("xi-api-key") != "fixture" {
			t.Error("unexpected provisioning request")
		}
		var body struct {
			Conversation struct {
				Config struct {
					TextOnly bool `json:"text_only"`
				} `json:"conversation"`
			} `json:"conversation_config"`
			Platform struct {
				Auth struct {
					Enabled bool `json:"enable_auth"`
				} `json:"auth"`
			} `json:"platform_settings"`
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil || !body.Conversation.Config.TextOnly || !body.Platform.Auth.Enabled {
			t.Error("incorrect agent configuration")
		}
		json.NewEncoder(w).Encode(map[string]string{"agent_id": "agent_fixture"})
	}))
	defer s.Close()
	dir := t.TempDir()
	for range 2 {
		p := newProvider()
		p.api = s.URL
		p.dir = dir
		p.agent = ""
		p.configuredAgent = ""
		p.legacyAgent = func(context.Context) string { return "" }
		id, err := p.agentID(context.Background(), "fixture", "")
		if id != "agent_fixture" || err != nil {
			t.Fatalf("agent provisioning: %s, %v", id, err)
		}
	}
	if calls != 1 {
		t.Fatalf("created %d times", calls)
	}
	f, err := os.Stat(filepath.Join(dir, "agent-id"))
	if err != nil || f.Mode().Perm() != 0600 {
		t.Fatalf("invalid private state file: %v", err)
	}
}

func TestSignedURLAndMissingConfiguration(t *testing.T) {
	p := newProvider()
	p.key = func(context.Context) string { return "" }
	if _, err := p.dial(context.Background(), "/answers", transcriptionOptions{}); err == nil {
		t.Fatal("expected missing configuration error")
	}
	p.key = func(context.Context) string { return "fixture" }
	p.configuredAgent = ""
	p.agent = "agent_saved"
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("agent_id") != "agent_saved" || r.Header.Get("xi-api-key") != "fixture" {
			t.Error("incorrect signed URL request")
		}
		http.Error(w, "internal details", 401)
	}))
	defer s.Close()
	p.api = s.URL
	if _, err := p.dial(context.Background(), "/answers", transcriptionOptions{}); err == nil || !strings.Contains(err.Error(), "denied access") {
		t.Fatal("expected account access status")
	}
}

func TestMissingAgentRecovery(t *testing.T) {
	for _, tc := range []struct {
		name       string
		configured string
		legacy     bool
	}{
		{name: "saved agent"},
		{name: "migrated agent", legacy: true},
		{name: "configured agent", configured: "old-agent"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := newProvider()
			p.dir = t.TempDir()
			p.configuredAgent = tc.configured
			p.legacyAgent = func(context.Context) string {
				if tc.legacy {
					return "old-agent"
				}
				// A stale saved ID takes precedence over other legacy preferences.
				return "unverified-legacy-agent"
			}
			path := filepath.Join(p.dir, "agent-id")
			if !tc.legacy {
				if err := os.WriteFile(path, []byte("old-agent\n"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			requests := make(chan string, 10)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/convai/conversation/get-signed-url":
					id := r.URL.Query().Get("agent_id")
					requests <- id
					if id == "old-agent" {
						http.NotFound(w, r)
						return
					}
					json.NewEncoder(w).Encode(map[string]string{"signed_url": "wss://example.test/answers"})
				case "/convai/agents/create":
					requests <- "create"
					json.NewEncoder(w).Encode(map[string]string{"agent_id": "replacement-agent"})
				default:
					http.NotFound(w, r)
				}
			}))
			defer server.Close()
			p.api = server.URL
			endpoint, err := p.answerURL(context.Background(), "fixture")
			if tc.configured != "" {
				if err == nil || !strings.Contains(err.Error(), "ELEVENLABS_AGENT_ID") || len(requests) != 1 {
					t.Fatalf("expected an explicit configuration error, got %v and %d requests", err, len(requests))
				}
				return
			}
			if err != nil || endpoint != "wss://example.test/answers" {
				t.Fatalf("replacement lookup failed: %q, %v", endpoint, err)
			}
			if len(requests) != 3 {
				t.Fatalf("expected one replacement attempt, got %d requests", len(requests))
			}
			for _, want := range []string{"old-agent", "create", "replacement-agent"} {
				if got := <-requests; got != want {
					t.Fatalf("request %q, want %q", got, want)
				}
			}
			if state, err := os.ReadFile(path); err != nil || strings.TrimSpace(string(state)) != "replacement-agent" {
				t.Fatalf("replacement agent was not saved: %q, %v", state, err)
			}
		})
	}
}
