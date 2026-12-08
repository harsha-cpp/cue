package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const defaultFireworksModel = "accounts/fireworks/models/glm-5p3-flash"

const (
	fireworksPromptLimit = 256 << 10
	fireworksReplyLimit  = 80_000 // Keep aligned with Swift's AnswerChannel limit.
	fireworksSSELimit    = 256 << 10
)

var validFireworksModel = regexp.MustCompile(`^accounts/[A-Za-z0-9_.-]+/(models|deployments)/[A-Za-z0-9_.-]+$`)

var (
	errFireworksReplyTooLarge = errors.New("Fireworks answer exceeded reply limit")
	errFireworksReplyTooShort = errors.New("Fireworks returned no answer")
	errFireworksReplyCutOff   = errors.New("Fireworks stopped before finishing its answer")
)

type fireworksProvider struct {
	endpoint string
	client   *http.Client
	key      string
	model    string
}

func selectFireworks(answerProvider, savedKey, savedModel string) *fireworksProvider {
	key, model := savedKey, savedModel
	if key == "" {
		key = strings.TrimSpace(os.Getenv("FIREWORKS_API_KEY"))
		if model == "" {
			model = strings.TrimSpace(os.Getenv("FIREWORKS_MODEL"))
		}
	}
	if answerProvider == "elevenlabs" || (answerProvider == "" && key == "") {
		return nil
	}
	if model == "" {
		model = defaultFireworksModel
	}
	return &fireworksProvider{
		endpoint: "https://api.fireworks.ai/inference/v1/chat/completions",
		client: &http.Client{
			Timeout:       42 * time.Second,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		key: key, model: model,
	}
}

func (p *fireworksProvider) serve(ctx context.Context, client *websocket.Conn, incoming <-chan relayFrame) {
	if p.key == "" {
		// The connection is closing after this terminal configuration error.
		_ = writeFailure(client, failureConfiguration, "Enter a Fireworks API key in Provider settings.", 0)
		return
	}
	if len(p.model) > 256 || !validFireworksModel.MatchString(p.model) {
		_ = writeFailure(client, failureConfiguration, "Enter a valid Fireworks model path in Provider settings.", 0)
		return
	}
	initialized := false
	eventID := 0
	for {
		select {
		case <-ctx.Done():
			return
		case frame := <-incoming:
			if ctx.Err() != nil {
				return
			}
			var message struct {
				Type string `json:"type"`
				ID   string `json:"id"`
				Text string `json:"text"`
			}
			if json.Unmarshal(frame.data, &message) != nil {
				_ = writeFailure(client, failureProvider, "CueDesk sent an invalid answer message.", 0)
				return
			}
			switch message.Type {
			case "conversation_initiation_client_data":
				if !initialized {
					if err := writeFireworksEvent(client, map[string]any{
						"type":                                   "conversation_initiation_metadata",
						"conversation_initiation_metadata_event": map[string]string{"provider": "fireworks"},
					}); err != nil {
						return
					}
					initialized = true
				}
			case "user_message":
				if !initialized || !validID.MatchString(message.ID) || len(message.Text) > fireworksPromptLimit || strings.TrimSpace(message.Text) == "" {
					_ = writeFailure(client, failureProvider, "Fireworks needs a valid, nonempty prompt. Try a shorter question.", 0)
					return
				}
				eventID++
				origins := []string{message.ID}
				answer, err := p.stream(ctx, message.Text, func(delta string) error {
					return writeFireworksEvent(client, map[string]any{
						"type": "agent_chat_response_part",
						"text_response_part": map[string]any{
							"type": "delta", "text": delta, "event_id": eventID,
							"response_id": message.ID, "in_response_to_ids": origins,
						},
					})
				})
				if err != nil {
					if ctx.Err() == nil {
						// The client closes this answer channel after an error.
						_ = writeFireworksFailure(client, err)
					}
					return
				}
				if err := writeFireworksEvent(client, map[string]any{
					"type": "agent_response",
					"agent_response_event": map[string]any{
						"agent_response": answer, "event_id": eventID,
						"response_id": message.ID, "in_response_to_ids": origins,
					},
				}); err != nil {
					return
				}
			}
		}
	}
}

func writeFireworksEvent(client *websocket.Conn, event map[string]any) error {
	if err := client.SetWriteDeadline(time.Now().Add(3 * time.Second)); err != nil {
		return err
	}
	return client.WriteJSON(event)
}

func (p *fireworksProvider) stream(ctx context.Context, prompt string, publish func(string) error) (string, error) {
	request := struct {
		Model           string              `json:"model"`
		Messages        []map[string]string `json:"messages"`
		Stream          bool                `json:"stream"`
		MaxTokens       int                 `json:"max_tokens"`
		ReasoningEffort string              `json:"reasoning_effort,omitempty"`
	}{
		Model:     p.model,
		Messages:  []map[string]string{{"role": "user", "content": prompt}},
		Stream:    true,
		MaxTokens: 4096,
	}
	if p.model == defaultFireworksModel {
		request.ReasoningEffort = "low"
	}
	body, err := json.Marshal(request)
	if err != nil {
		return "", fmt.Errorf("encode Fireworks request: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.endpoint, bytes.NewReader(body))
	if err != nil {
		return "", fmt.Errorf("create Fireworks request: %w", err)
	}
	req.Header.Set("Authorization", "Bearer "+p.key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	resp, err := p.client.Do(req)
	if err != nil {
		return "", fmt.Errorf("send Fireworks request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fireworksStatus(resp.StatusCode, resp.Header.Get("Retry-After"))
	}
	return readFireworksResponse(resp.Body, publish)
}

func readFireworksResponse(body io.Reader, publish func(string) error) (string, error) {
	scanner := bufio.NewScanner(body)
	scanner.Buffer(make([]byte, 4096), fireworksSSELimit)
	var answer, event strings.Builder
	sawStop := false
	add := func(data string) (bool, error) {
		if data == "[DONE]" {
			return true, nil
		}
		var chunk struct {
			Choices []struct {
				Index        int    `json:"index"`
				FinishReason string `json:"finish_reason"`
				Delta        struct {
					Content string `json:"content"`
				} `json:"delta"`
			} `json:"choices"`
			Error json.RawMessage `json:"error"`
		}
		if err := json.Unmarshal([]byte(data), &chunk); err != nil {
			return false, fmt.Errorf("decode Fireworks stream: %w", err)
		}
		if len(chunk.Error) != 0 && string(chunk.Error) != "null" {
			return false, errFireworksReplyCutOff
		}
		for _, choice := range chunk.Choices {
			if choice.Index != 0 {
				continue
			}
			delta := choice.Delta.Content
			if answer.Len()+len(delta) > fireworksReplyLimit {
				return false, errFireworksReplyTooLarge
			}
			if delta != "" {
				if err := publish(delta); err != nil {
					return false, fmt.Errorf("publish Fireworks answer: %w", err)
				}
				answer.WriteString(delta)
			}
			switch choice.FinishReason {
			case "": // More deltas follow.
			case "stop":
				sawStop = true
			default:
				return false, errFireworksReplyCutOff
			}
		}
		return false, nil
	}
	finish := func() (string, error) {
		if strings.TrimSpace(answer.String()) == "" {
			return "", errFireworksReplyTooShort
		}
		return answer.String(), nil
	}
	for scanner.Scan() {
		line := scanner.Text()
		if line == "" && event.Len() > 0 {
			done, err := add(event.String())
			if err != nil {
				return "", err
			}
			if done {
				return finish()
			}
			event.Reset()
		} else if data, ok := strings.CutPrefix(line, "data:"); ok {
			if event.Len()+len(data)+1 > fireworksSSELimit {
				return "", errFireworksReplyTooLarge
			}
			if event.Len() > 0 {
				event.WriteByte('\n')
			}
			event.WriteString(strings.TrimPrefix(data, " "))
		}
	}
	if err := scanner.Err(); err != nil {
		return "", fmt.Errorf("read Fireworks stream: %w", err)
	}
	if event.Len() > 0 {
		done, err := add(event.String())
		if err != nil {
			return "", err
		}
		if done {
			return finish()
		}
	}
	if sawStop {
		return finish()
	}
	return "", errFireworksReplyCutOff
}

func fireworksStatus(status int, retryAfter string) error {
	failure := providerHTTPError{status: status, code: failureProvider, message: "Fireworks rejected the answer request. Check the configured model and try again."}
	switch status {
	case http.StatusUnauthorized:
		failure.code = failureAuthentication
		failure.message = "Fireworks rejected the API key (401). Check it in Provider connections."
	case http.StatusForbidden:
		failure.code = failureAuthentication
		failure.message = "Fireworks denied access (403). Check the key and model in Provider connections."
	case http.StatusPaymentRequired:
		failure.code = failureQuota
		failure.message = "Fireworks requires payment or has reached its usage quota. Check your Fireworks billing settings."
	case http.StatusNotFound:
		failure.code = failureConfiguration
		failure.message = "The configured Fireworks model is unavailable. Check the model path and account access."
	case http.StatusTooManyRequests:
		failure.code = failureRateLimited
		failure.message = "Fireworks rate limits were reached. Try again shortly."
	default:
		if status == http.StatusRequestTimeout || status >= 500 {
			failure.code = failureUnavailable
			failure.message = "Fireworks is temporarily unavailable. Try again shortly."
		}
	}
	if failure.code == failureRateLimited || failure.code == failureUnavailable {
		failure.retryAfterMS = retryAfterMillis(retryAfter, time.Now())
	}
	return failure
}

func writeFireworksFailure(client *websocket.Conn, err error) error {
	var status providerHTTPError
	switch {
	case errors.As(err, &status):
		return writeFailure(client, status.code, status.message, status.retryAfterMS)
	case errors.Is(err, errFireworksReplyTooLarge):
		return writeFailure(client, failureProvider, "The Fireworks answer was too large. Try a shorter question.", 0)
	case errors.Is(err, errFireworksReplyTooShort):
		return writeFailure(client, failureProvider, "Fireworks returned an empty answer. Try again.", 0)
	default:
		return writeFailure(client, failureUnavailable, "The Fireworks answer stream stopped. Try again to finish the answer.", 0)
	}
}
