package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestFireworksAnswerSocketStreamsCorrelatedTurns(t *testing.T) {
	requests := make(chan []map[string]string, 2)
	allowFinal := make(chan struct{}, 2)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var request struct {
			Model           string              `json:"model"`
			Messages        []map[string]string `json:"messages"`
			Stream          bool                `json:"stream"`
			ReasoningEffort string              `json:"reasoning_effort"`
		}
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Errorf("decode request: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if r.Method != http.MethodPost || r.URL.Path != "/inference/v1/chat/completions" ||
			r.Header.Get("Authorization") != "Bearer fixture" || r.Header.Get("Accept") != "text/event-stream" ||
			!request.Stream || request.Model != defaultFireworksModel || request.ReasoningEffort != "low" {
			t.Error("Fireworks request used the wrong route, configuration or headers")
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		requests <- request.Messages
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"hidden\"}}]}\n\n")
		fmt.Fprint(w, "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"First\"}}]}\n\n")
		w.(http.Flusher).Flush()
		select {
		case <-allowFinal:
			fmt.Fprint(w, "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\" second\"}}]}\n\n")
			fmt.Fprint(w, "data: {\"choices\":[{\"index\":0,\"finish_reason\":\"stop\"}]}\n\n")
			fmt.Fprint(w, "data: {\"choices\":[],\"usage\":{\"completion_tokens\":4}}\n\ndata: [DONE]\n\n")
		case <-r.Context().Done():
		case <-time.After(2 * time.Second):
			t.Error("answer client did not consume the first delta")
		}
	}))
	defer upstream.Close()
	provider := &fireworksProvider{
		key: "fixture", model: defaultFireworksModel,
		endpoint: upstream.URL + "/inference/v1/chat/completions", client: upstream.Client(),
	}
	client := openFireworksTestSocket(t, provider)
	for index, input := range []string{"first sample prompt", "second sample prompt"} {
		id := fmt.Sprintf("request-%d", index+1)
		if err := client.WriteJSON(map[string]string{"type": "user_message", "id": id, "text": input}); err != nil {
			t.Fatal(err)
		}
		first := readFireworksTestEvent(t, client)
		assertFireworksDelta(t, first, id, index+1, "First")
		allowFinal <- struct{}{}
		second := readFireworksTestEvent(t, client)
		assertFireworksDelta(t, second, id, index+1, " second")
		final := readFireworksTestEvent(t, client)
		payload, ok := final["agent_response_event"].(map[string]any)
		if !ok || final["type"] != "agent_response" || payload["agent_response"] != "First second" ||
			payload["response_id"] != id || payload["event_id"] != float64(index+1) ||
			!reflect.DeepEqual(payload["in_response_to_ids"], []any{id}) {
			t.Fatalf("invalid final answer: %#v", final)
		}
		select {
		case messages := <-requests:
			if !reflect.DeepEqual(messages, []map[string]string{{"role": "user", "content": input}}) {
				t.Fatalf("upstream received extra context: %#v", messages)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("upstream request was not recorded")
		}
	}
}

func TestFireworksCancelsAnswerWhenClientLeaves(t *testing.T) {
	started, canceled := make(chan struct{}), make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if _, err := io.Copy(io.Discard, r.Body); err != nil {
			t.Errorf("read request: %v", err)
		}
		close(started)
		select {
		case <-r.Context().Done():
			close(canceled)
		case <-time.After(3 * time.Second):
			t.Error("the upstream request was not canceled")
		}
	}))
	defer upstream.Close()
	client := openFireworksTestSocket(t, &fireworksProvider{
		key: "fixture", model: defaultFireworksModel, endpoint: upstream.URL, client: upstream.Client(),
	})
	if err := client.WriteJSON(map[string]string{"type": "user_message", "id": "fixture", "text": "sample"}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("the answer request did not start")
	}
	if err := client.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("closing the answer socket did not cancel Fireworks generation")
	}
}

func TestFireworksSanitizesUpstreamFailures(t *testing.T) {
	for _, test := range []struct {
		status int
		code   failureCode
		retry  int64
	}{
		{http.StatusUnauthorized, failureAuthentication, 0},
		{http.StatusForbidden, failureAuthentication, 0},
		{http.StatusPaymentRequired, failureQuota, 0},
		{http.StatusNotFound, failureConfiguration, 0},
		{http.StatusTooManyRequests, failureRateLimited, 2000},
		{http.StatusServiceUnavailable, failureUnavailable, 2000},
	} {
		t.Run(http.StatusText(test.status), func(t *testing.T) {
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Retry-After", "2")
				http.Error(w, "sensitive upstream body", test.status)
			}))
			defer upstream.Close()
			client := openFireworksTestSocket(t, &fireworksProvider{
				key: "fixture", model: defaultFireworksModel, endpoint: upstream.URL, client: upstream.Client(),
			})
			if err := client.WriteJSON(map[string]string{"type": "user_message", "id": "fixture", "text": "sample"}); err != nil {
				t.Fatal(err)
			}
			var failure relayFailure
			if err := client.ReadJSON(&failure); err != nil {
				t.Fatal(err)
			}
			if failure.Type != "error" || failure.Code != test.code || failure.RetryAfterMS != test.retry ||
				!strings.Contains(failure.Message, "Fireworks") || strings.Contains(failure.Message, "sensitive upstream body") {
				t.Fatalf("invalid sanitized failure: %#v", failure)
			}
		})
	}
}

func TestReadFireworksResponseFinishAndBounds(t *testing.T) {
	for _, test := range []struct {
		name string
		body string
		want error
	}{
		{
			name: "truncated stream",
			body: "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n",
			want: errFireworksReplyCutOff,
		},
		{
			name: "token limit",
			body: "data: {\"choices\":[{\"finish_reason\":\"length\",\"delta\":{\"content\":\"partial\"}}]}\n\ndata: [DONE]\n\n",
			want: errFireworksReplyCutOff,
		},
		{
			name: "empty answer",
			body: "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"hidden\"}}]}\n\ndata: [DONE]\n\n",
			want: errFireworksReplyTooShort,
		},
		{
			name: "oversize answer",
			body: "data: {\"choices\":[{\"delta\":{\"content\":\"" + strings.Repeat("a", fireworksReplyLimit+1) + "\"}}]}\n\n",
			want: errFireworksReplyTooLarge,
		},
	} {
		t.Run(test.name, func(t *testing.T) {
			got, err := readFireworksResponse(strings.NewReader(test.body), func(string) error { return nil })
			if got != "" || !errors.Is(err, test.want) {
				t.Fatalf("result = (%d bytes, %v), want no final text and %v", len(got), err, test.want)
			}
		})
	}
}

func openFireworksTestSocket(t *testing.T, provider *fireworksProvider) *websocket.Conn {
	t.Helper()
	server := httptest.NewServer(relayHandler("local", func(context.Context, string, transcriptionOptions) (*websocket.Conn, error) {
		t.Error("Fireworks answer socket unexpectedly dialed ElevenLabs")
		return nil, errors.New("unexpected dial")
	}, time.Second, 3*time.Second, provider))
	t.Cleanup(server.Close)
	client, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http")+"/answers",
		http.Header{"Authorization": {"Bearer local"}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	if err := client.SetReadDeadline(time.Now().Add(4 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := client.WriteJSON(map[string]string{"type": "conversation_initiation_client_data"}); err != nil {
		t.Fatal(err)
	}
	if ready := readFireworksTestEvent(t, client); ready["type"] != "conversation_initiation_metadata" {
		t.Fatalf("unexpected initial event: %#v", ready)
	}
	return client
}

func readFireworksTestEvent(t *testing.T, client *websocket.Conn) map[string]any {
	t.Helper()
	var event map[string]any
	if err := client.ReadJSON(&event); err != nil {
		t.Fatal(err)
	}
	return event
}

func assertFireworksDelta(t *testing.T, event map[string]any, id string, number int, text string) {
	t.Helper()
	payload, ok := event["text_response_part"].(map[string]any)
	if !ok || event["type"] != "agent_chat_response_part" || payload["type"] != "delta" ||
		payload["text"] != text || payload["response_id"] != id || payload["event_id"] != float64(number) ||
		!reflect.DeepEqual(payload["in_response_to_ids"], []any{id}) {
		t.Fatalf("invalid response part: %#v", event)
	}
}
