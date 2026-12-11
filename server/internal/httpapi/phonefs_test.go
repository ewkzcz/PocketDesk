package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func TestAdminPhonesReportsLiveSocketAndOmitsRevokedDevices(t *testing.T) {
	s := newTestServer(t)
	ctx := context.Background()
	for _, d := range []store.Device{
		{ID: "android-1", Name: "Android", Platform: "android", TokenHash: "android-token"},
		{ID: "ios-1", Name: "iPhone", Platform: "ios", TokenHash: "ios-token"},
		{ID: "computer-1", Name: "Mac", Platform: "darwin", TokenHash: "computer-token"},
	} {
		if _, err := s.Store.CreateDevice(ctx, d); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Store.RevokeDevice(ctx, "ios-1"); err != nil {
		t.Fatal(err)
	}
	handler := s.AdminHandler()
	read := func() map[string]bool {
		t.Helper()
		rec := adminReq(t, handler, http.MethodGet, "/admin/api/phones", nil)
		if rec.Code != http.StatusOK {
			t.Fatalf("phone list status=%d body=%s", rec.Code, rec.Body.String())
		}
		var phones []struct {
			ID     string
			Online bool
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &phones); err != nil {
			t.Fatal(err)
		}
		out := make(map[string]bool, len(phones))
		for _, phone := range phones {
			out[phone.ID] = phone.Online
		}
		return out
	}
	if got := read(); len(got) != 1 || got["android-1"] {
		t.Fatalf("offline phone list = %#v", got)
	}
	sub := s.Hub.Subscribe("android-1", 8)
	defer s.Hub.Unsubscribe(sub)
	if got := read(); len(got) != 1 || !got["android-1"] {
		t.Fatalf("online phone list = %#v", got)
	}
}
