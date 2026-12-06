package httpapi

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func TestAdminActivityReportsActiveWork(t *testing.T) {
	s := newTestServer(t)
	ctx := context.Background()
	if _, err := s.Store.CreateSession(ctx, store.Session{ID: "s-run", Kind: "claude", State: "running"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Store.CreateSession(ctx, store.Session{ID: "s-idle", Kind: "claude", State: "idle"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Store.UpsertOutbox(ctx, store.OutboxItem{ID: "o1", Path: "/tmp/activity.txt", Name: "activity.txt", Size: 1, SHA256: "x"}); err != nil {
		t.Fatal(err)
	}
	h := s.AdminHandler()
	rec := adminReq(t, h, "GET", "/admin/api/activity", nil)
	if rec.Code != 200 {
		t.Fatalf("activity status=%d body=%s", rec.Code, rec.Body.String())
	}
	var d struct {
		ActiveSessions      []map[string]any `json:"activeSessions"`
		PendingTransfers    int              `json:"pendingTransfers"`
		ActiveDocumentChats int              `json:"activeDocumentChats"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &d); err != nil {
		t.Fatal(err)
	}
	if len(d.ActiveSessions) != 1 || d.ActiveSessions[0]["id"] != "s-run" {
		t.Fatalf("活跃会话异常: %+v", d.ActiveSessions)
	}
	if d.PendingTransfers != 1 {
		t.Fatalf("待发文件数异常: %d", d.PendingTransfers)
	}
}
