// CueDesk backend owns provider authentication and relays both live WebSockets.
package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"time"

	"github.com/gorilla/websocket"
)

type transcriptionOptions struct {
	language string
	keyterms []string
}

type dialService func(context.Context, string, transcriptionOptions) (*websocket.Conn, error)

type relayFrame struct {
	kind int
	data []byte
}

const (
	audioGap        = 250 * time.Millisecond
	silentPacketGap = 100 * time.Millisecond
)

// A 100 ms packet of 16 kHz, 16-bit mono PCM for gaps when Core Audio stops
// delivering callbacks. The client never sees these packets as captured speech.
var silentAudioPacket = relayFrame{
	kind: websocket.TextMessage,
	data: []byte(`{"message_type":"input_audio_chunk","sample_rate":16000,"audio_base_64":"` +
		base64.StdEncoding.EncodeToString(make([]byte, 3200)) + `"}`),
}

type relayFailure struct {
	Type         string      `json:"type"`
	MessageType  string      `json:"message_type"`
	Message      string      `json:"error"`
	Code         failureCode `json:"code"`
	RetryAfterMS int64       `json:"retry_after_ms,omitempty"`
}

func writeFailure(client *websocket.Conn, code failureCode, message string, retryAfterMS int64) error {
	if err := client.SetWriteDeadline(time.Now().Add(3 * time.Second)); err != nil {
		return err
	}
	return client.WriteJSON(relayFailure{
		Type: "error", MessageType: "error", Message: message, Code: code, RetryAfterMS: retryAfterMS,
	})
}

func writeDialFailure(client *websocket.Conn, err error) {
	var status providerHTTPError
	var configuration configurationError
	switch {
	case errors.As(err, &status):
		_ = writeFailure(client, status.code, status.message, status.retryAfterMS)
	case errors.As(err, &configuration):
		_ = writeFailure(client, failureConfiguration, configuration.Error(), 0)
	default:
		_ = writeFailure(client, failureUnavailable, "The interview service could not connect to ElevenLabs. Try again shortly.", 0)
	}
}

func transcriptionFailure(event string) (failureCode, string) {
	switch event {
	case "auth_error":
		return failureAuthentication, "ElevenLabs denied access for this backend account. Contact the service administrator."
	case "quota_exceeded":
		return failureQuota, "The ElevenLabs transcription quota was reached. Check your billing settings."
	case "rate_limited", "commit_throttled":
		return failureRateLimited, "ElevenLabs transcription rate limits were reached. Try again shortly."
	case "unaccepted_terms":
		return failureConfiguration, "Accept the Scribe terms in your ElevenLabs account to use transcription."
	case "invalid_request", "input_error", "chunk_size_exceeded":
		return failureProvider, "ElevenLabs rejected the transcription input or connection settings."
	case "error", "transcriber_error", "queue_overflow", "resource_exhausted", "session_time_limit_exceeded", "insufficient_audio_activity":
		return failureUnavailable, "The ElevenLabs transcription service ended the connection. Try again shortly."
	default:
		return "", ""
	}
}

func handler(token string, dial dialService) http.Handler {
	return relayHandler(token, dial, 7*time.Second, 20*time.Second, nil)
}

func relayHandler(token string, dial dialService, pingInterval, pongTimeout time.Duration, fireworks *fireworksProvider) http.Handler {
	upgrader := websocket.Upgrader{HandshakeTimeout: 5 * time.Second, CheckOrigin: func(r *http.Request) bool { return r.Header.Get("Origin") == "" }}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+token)) != 1 {
			http.Error(w, "Unauthorized", http.StatusUnauthorized)
			return
		}
		if r.URL.Path == "/health" {
			if r.Method != http.MethodGet {
				w.Header().Set("Allow", http.MethodGet)
				w.WriteHeader(http.StatusMethodNotAllowed)
				return
			}
			w.WriteHeader(http.StatusNoContent)
			return
		}
		isTranscription := r.URL.Path == "/transcription"
		if !isTranscription && r.URL.Path != "/answers" {
			http.NotFound(w, r)
			return
		}
		var transcription transcriptionOptions
		if isTranscription {
			query := r.URL.Query()
			languages := query["language_code"]
			language := "en"
			if len(languages) == 1 {
				language = languages[0]
			}
			if len(languages) > 1 || !supportedTranscriptionLanguage(language) {
				http.Error(w, "Unsupported transcription language", http.StatusBadRequest)
				return
			}
			transcription = transcriptionOptions{language: language, keyterms: query["keyterms"]}
		}
		client, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer client.Close()
		relay, cancelRelay := context.WithCancel(r.Context())
		defer cancelRelay()
		readLimit := int64(2 << 20)
		queueSize := 2
		upstreamWriteTimeout := 10 * time.Second
		if isTranscription {
			readLimit = 64 << 10
			queueSize = 8
			upstreamWriteTimeout = 2 * time.Second
		}
		client.SetReadLimit(readLimit)
		incoming := make(chan relayFrame, queueSize)
		clientDone := make(chan struct{})
		go func() {
			defer close(clientDone)
			defer cancelRelay()
			for {
				kind, data, err := client.ReadMessage()
				if err != nil {
					return
				}
				select {
				case incoming <- relayFrame{kind, data}:
				case <-relay.Done():
					return
				default:
					// A live connection is no longer useful once its audio queue is stale.
					return
				}
			}
		}()
		defer func() {
			client.Close()
			<-clientDone
		}()
		if !isTranscription && fireworks != nil {
			fireworks.serve(relay, client, incoming)
			return
		}
		// Watch the local socket while dialing so Pause/Stop cancels pending upstream work.
		dialContext, cancelDial := context.WithTimeout(relay, 15*time.Second)
		up, err := dial(dialContext, r.URL.Path, transcription)
		cancelDial()
		if err != nil {
			if relay.Err() == nil {
				writeDialFailure(client, err)
			}
			return
		}
		defer up.Close()
		up.SetReadLimit(4 << 20)
		var pings <-chan time.Time
		var transcriptionReady chan struct{}
		if isTranscription {
			// Pongs and incoming messages prove liveness even when there is no speech.
			if err := up.SetReadDeadline(time.Now().Add(pongTimeout)); err != nil {
				return
			}
			up.SetPongHandler(func(string) error {
				return up.SetReadDeadline(time.Now().Add(pongTimeout))
			})
			ticker := time.NewTicker(pingInterval)
			defer ticker.Stop()
			pings = ticker.C
			transcriptionReady = make(chan struct{})
		}
		finished := make(chan struct{}, 2)
		transfer := func(forward func() error) {
			defer func() {
				cancelRelay()
				finished <- struct{}{}
			}()
			for {
				if err := forward(); err != nil {
					return
				}
			}
		}
		ready := transcriptionReady
		var quietTimer *time.Timer
		var quiet <-chan time.Time
		defer func() {
			if quietTimer != nil {
				quietTimer.Stop()
			}
		}()
		go transfer(func() error {
			select {
			case frame := <-incoming:
				if quietTimer != nil {
					quietTimer.Reset(audioGap)
				}
				return writeFrame(up, frame, upstreamWriteTimeout)
			case <-ready:
				ready = nil
				quietTimer = time.NewTimer(audioGap)
				quiet = quietTimer.C
				return nil
			case <-quiet:
				quietTimer.Reset(silentPacketGap)
				return writeFrame(up, silentAudioPacket, upstreamWriteTimeout)
			case <-pings:
				return up.WriteControl(websocket.PingMessage, nil, time.Now().Add(upstreamWriteTimeout))
			case <-relay.Done():
				return relay.Err()
			}
		})
		transcriptionStarted := false
		go transfer(func() error {
			kind, data, err := up.ReadMessage()
			if err != nil {
				return err
			}
			if isTranscription {
				if err := up.SetReadDeadline(time.Now().Add(pongTimeout)); err != nil {
					return err
				}
				var event struct {
					Type string `json:"message_type"`
				}
				if json.Unmarshal(data, &event) == nil && event.Type == "session_started" && !transcriptionStarted {
					transcriptionStarted = true
					close(transcriptionReady)
				}
				if code, message := transcriptionFailure(event.Type); code != "" {
					if err := writeFailure(client, code, message, 0); err != nil {
						return err
					}
					return io.EOF
				}
			}
			return writeFrame(client, relayFrame{kind, data}, 10*time.Second)
		})
		<-relay.Done()
		// Closing both peers wakes blocked socket reads and writes.
		up.Close()
		client.Close()
		<-finished
		<-finished
	})
}

func writeFrame(connection *websocket.Conn, frame relayFrame, timeout time.Duration) error {
	if err := connection.SetWriteDeadline(time.Now().Add(timeout)); err != nil {
		return err
	}
	return connection.WriteMessage(frame.kind, frame.data)
}

func run() error {
	p, owner, err := providerFromLaunch(os.Args[1:], os.Stdin)
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return err
	}
	token := hex.EncodeToString(secret[:])
	server := http.Server{
		Handler:           relayHandler(token, p.dial, 7*time.Second, 20*time.Second, p.fireworks),
		ReadHeaderTimeout: 4 * time.Second, MaxHeaderBytes: 8192,
	}
	// This handshake travels over an inherited, private pipe. stdout is reserved for it.
	if err := json.NewEncoder(os.Stdout).Encode(map[string]any{"port": listener.Addr().(*net.TCPAddr).Port, "token": token}); err != nil {
		return err
	}
	go func() {
		io.Copy(io.Discard, owner)
		server.Close()
	}()
	err = server.Serve(listener)
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

func main() {
	if err := run(); err != nil {
		os.Exit(1)
	}
}
