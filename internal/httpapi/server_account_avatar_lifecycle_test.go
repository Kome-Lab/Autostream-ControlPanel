package httpapi

import (
	"bytes"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/example/autostream-control-panel/internal/store"
)

func TestCurrentUserAvatarIncompleteImagePreservesExisting(t *testing.T) {
	auth := store.NewMemoryAuthStore()
	if err := auth.AddUser(store.User{ID: "avatar-user", Username: "avatar-user"}, "fixture-password", nil); err != nil {
		t.Fatal(err)
	}
	handler := NewServer(store.NewMemoryStreamStore(), WithAuthStore(auth))
	cookie, csrf := loginForTest(t, handler, "avatar-user", "fixture-password")
	upload := func(body []byte, contentType string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPut, "/auth/avatar", bytes.NewReader(body))
		req.AddCookie(cookie)
		req.Header.Set("Content-Type", contentType)
		req.Header.Set("X-CSRF-Token", csrf)
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, req)
		return response
	}
	var jpegBody bytes.Buffer
	if err := jpeg.Encode(&jpegBody, image.NewRGBA(image.Rect(0, 0, 96, 96)), nil); err != nil {
		t.Fatal(err)
	}
	accepted := upload(jpegBody.Bytes(), "image/jpeg")
	if accepted.Code != http.StatusOK {
		t.Fatalf("valid JPEG upload status = %d", accepted.Code)
	}
	var uploaded struct {
		AvatarURL string `json:"avatar_url"`
	}
	if err := json.NewDecoder(accepted.Body).Decode(&uploaded); err != nil || uploaded.AvatarURL == "" {
		t.Fatalf("valid JPEG upload did not return an avatar reference: %v", err)
	}
	beforeAudit := len(auth.AuditEvents())

	// Simulate an incomplete PNG: its header is readable but the image is not.
	completePNG := testAvatarPNG(t, 96, 96)
	incompletePNG := completePNG[:len(completePNG)-12]
	if _, err := png.DecodeConfig(bytes.NewReader(incompletePNG)); err != nil {
		t.Fatalf("incomplete fixture must retain its metadata: %v", err)
	}
	if _, err := png.Decode(bytes.NewReader(incompletePNG)); err == nil {
		t.Fatal("incomplete fixture must not decode")
	}
	rejected := upload(incompletePNG, "image/png")
	if rejected.Code != http.StatusBadRequest || !strings.Contains(rejected.Body.String(), `"code":"invalid_avatar_image"`) {
		t.Errorf("incomplete PNG upload status = %d, want 400 invalid_avatar_image", rejected.Code)
	}

	req := httptest.NewRequest(http.MethodGet, uploaded.AvatarURL, nil)
	req.AddCookie(cookie)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, req)
	if response.Code != http.StatusOK || response.Header().Get("Content-Type") != "image/jpeg" || !bytes.Equal(response.Body.Bytes(), jpegBody.Bytes()) {
		t.Error("rejected PNG changed the current avatar")
	}
	if len(auth.AuditEvents()) != beforeAudit {
		t.Error("rejected PNG changed the audit count")
	}
}

func TestCurrentUserAvatarLifecycle(t *testing.T) {
	auth := store.NewMemoryAuthStore()
	if err := auth.AddUser(store.User{ID: "user-avatar", Username: "avatar-admin", Email: "avatar@example.jp", Roles: []string{"super_admin"}}, "correct horse battery", nil); err != nil {
		t.Fatal(err)
	}
	handler := NewServer(store.NewMemoryStreamStore(), WithAuthStore(auth))
	cookie, csrfToken := loginForTest(t, handler, "avatar-admin", "correct horse battery")
	avatarBody := testAvatarPNG(t, 96, 96)

	upload := httptest.NewRequest(http.MethodPut, "/auth/avatar", bytes.NewReader(avatarBody))
	upload.AddCookie(cookie)
	upload.Header.Set("Content-Type", "image/png")
	upload.Header.Set("X-CSRF-Token", csrfToken)
	uploadResponse := httptest.NewRecorder()
	handler.ServeHTTP(uploadResponse, upload)
	if uploadResponse.Code != http.StatusOK {
		t.Fatalf("avatar upload status = %d body = %s", uploadResponse.Code, uploadResponse.Body.String())
	}
	if strings.Contains(uploadResponse.Body.String(), "image_data") || strings.Contains(uploadResponse.Body.String(), "iVBOR") {
		t.Fatalf("avatar upload response leaked binary data: %s", uploadResponse.Body.String())
	}
	var uploaded struct {
		AvatarURL   string `json:"avatar_url"`
		ContentType string `json:"content_type"`
		SizeBytes   int64  `json:"size_bytes"`
	}
	if err := json.NewDecoder(uploadResponse.Body).Decode(&uploaded); err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(uploaded.AvatarURL, "/auth/avatar?v=") || uploaded.ContentType != "image/png" || uploaded.SizeBytes != int64(len(avatarBody)) {
		t.Fatalf("unexpected avatar response: %#v", uploaded)
	}

	me := httptest.NewRequest(http.MethodGet, "/auth/me", nil)
	me.AddCookie(cookie)
	meResponse := httptest.NewRecorder()
	handler.ServeHTTP(meResponse, me)
	if meResponse.Code != http.StatusOK || !strings.Contains(meResponse.Body.String(), uploaded.AvatarURL) || !strings.Contains(meResponse.Body.String(), "avatar_updated_at") {
		t.Fatalf("auth me did not expose avatar metadata: status=%d body=%s", meResponse.Code, meResponse.Body.String())
	}

	download := httptest.NewRequest(http.MethodGet, uploaded.AvatarURL, nil)
	download.AddCookie(cookie)
	downloadResponse := httptest.NewRecorder()
	handler.ServeHTTP(downloadResponse, download)
	if downloadResponse.Code != http.StatusOK {
		t.Fatalf("avatar download status = %d body = %s", downloadResponse.Code, downloadResponse.Body.String())
	}
	if !bytes.Equal(downloadResponse.Body.Bytes(), avatarBody) {
		t.Fatal("avatar download bytes did not match upload")
	}
	if got := downloadResponse.Header().Get("Content-Type"); got != "image/png" {
		t.Fatalf("avatar content type = %q", got)
	}
	if got := downloadResponse.Header().Get("Cache-Control"); got != "private, no-cache" {
		t.Fatalf("avatar cache control = %q", got)
	}
	if got := downloadResponse.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("avatar nosniff header = %q", got)
	}

	remove := httptest.NewRequest(http.MethodDelete, "/auth/avatar", nil)
	remove.AddCookie(cookie)
	remove.Header.Set("X-CSRF-Token", csrfToken)
	removeResponse := httptest.NewRecorder()
	handler.ServeHTTP(removeResponse, remove)
	if removeResponse.Code != http.StatusNoContent {
		t.Fatalf("avatar delete status = %d body = %s", removeResponse.Code, removeResponse.Body.String())
	}

	missing := httptest.NewRequest(http.MethodGet, "/auth/avatar", nil)
	missing.AddCookie(cookie)
	missingResponse := httptest.NewRecorder()
	handler.ServeHTTP(missingResponse, missing)
	if missingResponse.Code != http.StatusNotFound {
		t.Fatalf("deleted avatar status = %d body = %s", missingResponse.Code, missingResponse.Body.String())
	}

	events := auth.AuditEvents()
	if len(events) < 3 || !hasAuditAction(events, "auth.avatar.update") || !hasAuditAction(events, "auth.avatar.delete") {
		t.Fatalf("avatar audit actions missing: %#v", events)
	}
}
