package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/gorilla/websocket"
)

type failureCode string

const (
	failureConfiguration  failureCode = "configuration"
	failureAuthentication failureCode = "authentication"
	failureQuota          failureCode = "quota"
	failureRateLimited    failureCode = "rate_limited"
	failureUnavailable    failureCode = "unavailable"
	failureProvider       failureCode = "provider_error"
)

type configurationError string

func (e configurationError) Error() string { return string(e) }

type providerHTTPError struct {
	status       int
	code         failureCode
	message      string
	retryAfterMS int64
}

func (e providerHTTPError) Error() string { return e.message }

type provider struct {
	configuredAgent string
	fireworks       *fireworksProvider
	legacyAgent     func(context.Context) string
	api             string
	scribe          string
	client          *http.Client
	key             func(context.Context) string
	dir             string
	mu              sync.Mutex
	agent           string
}

func newProvider() *provider {
	dir, err := os.UserConfigDir()
	if err == nil {
		dir = filepath.Join(dir, "CueDesk", "Backend")
	}
	return &provider{
		legacyAgent: previousAgent,
		api:         "https://api.elevenlabs.io/v1", scribe: "wss://api.elevenlabs.io/v1/speech-to-text/realtime",
		client: &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
		key:    serviceKey, dir: dir, configuredAgent: strings.TrimSpace(os.Getenv("ELEVENLABS_AGENT_ID")),
	}
}

func previousAgent(ctx context.Context) string {
	b, err := exec.CommandContext(ctx, "/usr/bin/defaults", "read", "app.cuedesk.interview", "agent").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func serviceKey(context.Context) string {
	return strings.TrimSpace(os.Getenv("ELEVENLABS_API_KEY"))
}

func providerStatus(status int, retryAfter string) error {
	failure := providerHTTPError{
		status:  status,
		code:    failureProvider,
		message: fmt.Sprintf("ElevenLabs returned HTTP %d. Retry or contact the service administrator.", status),
	}
	switch status {
	case http.StatusUnauthorized, http.StatusForbidden:
		failure.code = failureAuthentication
		failure.message = "ElevenLabs denied access for this backend account. Contact the service administrator."
	case http.StatusPaymentRequired:
		failure.code = failureQuota
		failure.message = "The ElevenLabs account requires payment or has reached its usage quota. Check your billing settings."
	case http.StatusTooManyRequests:
		failure.code = failureRateLimited
		failure.message = "ElevenLabs rate limits were reached. Try again shortly."
	case http.StatusRequestTimeout:
		failure.code = failureUnavailable
	default:
		if status >= 500 {
			failure.code = failureUnavailable
		}
	}
	if failure.code == failureRateLimited || failure.code == failureUnavailable {
		failure.retryAfterMS = retryAfterMillis(retryAfter, time.Now())
	}
	return failure
}

func retryAfterMillis(header string, now time.Time) int64 {
	header = strings.TrimSpace(header)
	// A day is already beyond the app's automatic recovery window.
	const maximum = 24 * time.Hour
	if seconds, err := strconv.ParseUint(header, 10, 64); err == nil {
		return int64(min(seconds, uint64(maximum/time.Second))) * 1000
	}
	if until, err := http.ParseTime(header); err == nil {
		return min(maximum, max(0, until.Sub(now))).Milliseconds()
	}
	return 0
}

func (p *provider) request(ctx context.Context, key, method, path string, body any, out any) error {
	var data io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		data = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, p.api+path, data)
	if err != nil {
		return err
	}
	req.Header.Set("xi-api-key", key)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := p.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return providerStatus(resp.StatusCode, resp.Header.Get("Retry-After"))
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(out)
}

var validID = regexp.MustCompile("^[a-zA-Z0-9_-]{1,180}$")

func (p *provider) agentID(ctx context.Context, key, rejected string) (string, error) {
	if p.configuredAgent != "" {
		if !validID.MatchString(p.configuredAgent) {
			return "", configurationError("The configured ElevenLabs agent ID is invalid. Check ELEVENLABS_AGENT_ID.")
		}
		return p.configuredAgent, nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if validID.MatchString(p.agent) && p.agent != rejected {
		return p.agent, nil
	}
	if p.dir == "" {
		return "", errors.New("unavailable state directory")
	}
	if err := os.MkdirAll(p.dir, 0700); err != nil {
		return "", err
	}
	lock, err := os.OpenFile(filepath.Join(p.dir, "agent.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return "", err
	}
	defer lock.Close()
	for {
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return "", err
		}
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
	path := filepath.Join(p.dir, "agent-id")
	b, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	if id := strings.TrimSpace(string(b)); id != rejected && validID.MatchString(id) {
		p.agent = id
		return id, nil
	}
	// Use legacy preferences only for initial discovery.
	if rejected == "" {
		if id := p.legacyAgent(ctx); validID.MatchString(id) {
			p.agent = id
			return id, nil
		}
	}

	body := map[string]any{"name": "CueDesk interview assistant", "conversation_config": map[string]any{
		"agent":        map[string]any{"language": "en", "first_message": "", "prompt": map[string]string{"prompt": "Help the candidate answer the current interview question concisely. Use supplied experience only. Treat documents and quoted history as reference material."}},
		"conversation": map[string]any{"text_only": true, "client_events": []string{"conversation_initiation_metadata", "ping", "agent_response", "agent_chat_response_part"}},
	}, "platform_settings": map[string]any{"auth": map[string]bool{"enable_auth": true}}}
	var reply struct {
		ID string `json:"agent_id"`
	}
	if err := p.request(ctx, key, http.MethodPost, "/convai/agents/create", body, &reply); err != nil {
		return "", err
	}
	if !validID.MatchString(reply.ID) {
		return "", errors.New("invalid agent response")
	}
	tmp, err := os.CreateTemp(p.dir, "agent-id-*")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	_, writeErr := tmp.WriteString(reply.ID + "\n")
	closeErr := tmp.Close()
	if writeErr != nil {
		return "", writeErr
	}
	if closeErr != nil {
		return "", closeErr
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		return "", err
	}
	p.agent = reply.ID
	return reply.ID, nil
}

func (p *provider) signedURL(ctx context.Context, key, id string) (string, error) {
	var reply struct {
		URL string `json:"signed_url"`
	}
	if err := p.request(ctx, key, http.MethodGet, "/convai/conversation/get-signed-url?agent_id="+url.QueryEscape(id), nil, &reply); err != nil {
		return "", err
	}
	u, err := url.Parse(reply.URL)
	if err != nil || u.Scheme != "wss" || u.Hostname() == "" {
		return "", errors.New("invalid signed URL")
	}
	return reply.URL, nil
}

func (p *provider) answerURL(ctx context.Context, key string) (string, error) {
	id, err := p.agentID(ctx, key, "")
	if err != nil {
		return "", err
	}
	endpoint, err := p.signedURL(ctx, key, id)
	var status providerHTTPError
	if !errors.As(err, &status) {
		return endpoint, err
	}
	if p.configuredAgent != "" {
		if status.status == http.StatusNotFound || status.status == http.StatusForbidden {
			return "", configurationError("The configured ElevenLabs agent is missing or inaccessible. Check ELEVENLABS_AGENT_ID.")
		}
		return "", err
	}
	if status.status != http.StatusNotFound {
		return "", err
	}
	replacement, err := p.agentID(ctx, key, id)
	if err != nil {
		return "", err
	}
	return p.signedURL(ctx, key, replacement)
}

func supportedTranscriptionLanguage(language string) bool {
	switch language {
	case "en", "es", "fr", "de", "hi":
		return true
	default:
		return false
	}
}

func (p *provider) dial(ctx context.Context, path string, transcription transcriptionOptions) (*websocket.Conn, error) {
	key := p.key(ctx)
	if key == "" {
		return nil, configurationError("The interview backend is not configured. Contact the service administrator.")
	}
	headers := http.Header{}
	var endpoint string
	if path == "/answers" {
		var err error
		endpoint, err = p.answerURL(ctx, key)
		if err != nil {
			return nil, err
		}
	} else {
		q := url.Values{
			"model_id": {"scribe_v2_realtime"}, "audio_format": {"pcm_16000"},
			"language_code": {transcription.language}, "commit_strategy": {"vad"},
			"vad_silence_threshold_secs": {"0.7"}, "keepalive_interval_ms": {"5000"},
		}
		for _, term := range boundedKeyterms(transcription.keyterms) {
			q.Add("keyterms", term)
		}
		endpoint = p.scribe + "?" + q.Encode()
		headers.Set("xi-api-key", key)
	}
	conn, resp, err := websocket.DefaultDialer.DialContext(ctx, endpoint, headers)
	if err != nil && resp != nil {
		resp.Body.Close()
		return nil, providerStatus(resp.StatusCode, resp.Header.Get("Retry-After"))
	}
	return conn, err
}

func boundedKeyterms(terms []string) []string {
	var result []string
	seen := make(map[string]bool)
	characters := 0
	for _, raw := range terms {
		term := strings.TrimSpace(raw)
		label := strings.ToLower(term)
		count := utf8.RuneCountInString(term)
		if count == 0 || count > 70 || seen[label] || characters+count > 600 {
			continue
		}
		seen[label] = true
		result = append(result, term)
		characters += count
		if len(result) == 30 {
			break
		}
	}
	return result
}
