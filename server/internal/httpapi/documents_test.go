package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
)

func TestDocumentModelStreamsTextAndReasoning(t *testing.T) {
	cases := []struct {
		format string
		events []string
	}{
		{"chat_completions", []string{
			`{"choices":[{"delta":{"reasoning_content":"理由"}}]}`,
			`{"choices":[{"delta":{"content":"答"}}]}`,
			`{"choices":[{"delta":{"content":"案"},"finish_reason":"stop"}]}`,
			`[DONE]`,
		}},
		{"responses", []string{
			`{"type":"response.reasoning_summary_text.delta","delta":"理由"}`,
			`{"type":"response.output_text.delta","delta":"答"}`,
			`{"type":"response.output_text.delta","delta":"案"}`,
			`{"type":"response.completed"}`,
		}},
		{"messages", []string{
			`{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"理由"}}`,
			`{"type":"content_block_delta","delta":{"type":"signature_delta","signature":"opaque"}}`,
			`{"type":"content_block_delta","delta":{"type":"text_delta","text":"答"}}`,
			`{"type":"content_block_delta","delta":{"type":"text_delta","text":"案"}}`,
			`{"type":"message_stop"}`,
		}},
	}
	for _, tc := range cases {
		t.Run(tc.format, func(t *testing.T) {
			provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var payload map[string]any
				if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || payload["stream"] != true {
					t.Error("stream not requested", err)
				}
				w.Header().Set("Content-Type", "text/event-stream")
				for _, event := range tc.events {
					fmt.Fprintf(w, "data: %s\r\n\r\n", event)
					w.(http.Flusher).Flush()
				}
			}))
			defer provider.Close()
			endpoint, _ := url.Parse(provider.URL)
			var events []string
			cfg := config.DocumentAI{Model: "test", Format: tc.format}
			result, err := askDocumentModel(context.Background(), endpoint, cfg, "note.md", "source", nil, "question", func(kind string, value any) error {
				events = append(events, fmt.Sprint(kind, ":", value))
				return nil
			})
			if err != nil || result.Answer != "答案" || result.Reasoning != "理由" {
				t.Fatalf("result = %+v, error = %v", result, err)
			}
			if got := fmt.Sprint(events); got != "[reasoning:理由 answer:答 answer:案]" {
				t.Fatalf("unexpected events %s", got)
			}
		})
	}
}
