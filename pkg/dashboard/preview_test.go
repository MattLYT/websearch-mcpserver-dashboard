package dashboard

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"

	"websearch/pkg/config"
)

func TestPreviewServesEmbeddedDashboard(t *testing.T) {
	conf := config.Config{}
	conf.Dashboard.Brand.Title = `Example </script><script>unsafeTitle</script>`
	conf.Dashboard.Brand.Theme = "blue"
	conf.Dashboard.Brand.Accent = "#ABC"
	conf.Dashboard.Brand.Logo = "local-logo.png"
	h := New(conf, nil, nil, nil)
	mux := http.NewServeMux()
	h.Register(mux, func(next http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			if !IsLoopbackRemote(r) {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			next(w, r)
		}
	})
	get := func(path string, lang string, local bool) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Accept-Language", lang)
		if local {
			req.RemoteAddr = "127.0.0.1:8192"
		}
		resp := httptest.NewRecorder()
		mux.ServeHTTP(resp, req)
		return resp
	}
	page := get(previewPath, "en-US", true)
	if page.Code != http.StatusOK || page.Header().Get("Vary") != "Accept-Language" || page.Header().Get("Cache-Control") != "no-cache" {
		t.Fatalf("unexpected preview response: %d, %v", page.Code, page.Header())
	}
	body := page.Body.String()
	inlineScript := regexp.MustCompile(`<script nonce="([A-Z2-7]+)">\(\(\) => \{ const boot = (.+);\n`).FindStringSubmatch(body)
	if !strings.Contains(body, `<html lang="en"`) || len(inlineScript) != 3 || strings.Contains(body, conf.Dashboard.Brand.Title) {
		t.Fatal("negotiated language or escaped bootstrap missing")
	}
	if !strings.Contains(page.Header().Get("Content-Security-Policy"), "script-src 'self' 'nonce-"+inlineScript[1]+"'") {
		t.Fatal("bootstrap nonce is missing from Content-Security-Policy")
	}
	var boot struct {
		Locale   string                                `json:"locale"`
		Brand    map[string]any                        `json:"brand"`
		Catalogs map[string]map[string]json.RawMessage `json:"catalogs"`
	}
	if err := json.Unmarshal([]byte(inlineScript[2]), &boot); err != nil {
		t.Fatal(err)
	}
	if boot.Locale != "en" || len(boot.Catalogs["en"]) == 0 || len(boot.Catalogs["zh"]) == 0 ||
		boot.Brand["title"] != conf.Dashboard.Brand.Title || boot.Brand["theme"] != "blue" || boot.Brand["accent"] != "#aabbcc" ||
		boot.Brand["logo"] != "/__admin/api/brand/logo" || boot.Brand["footer"] != true {
		t.Fatalf("unexpected preview bootstrap locale or brand: %q, %#v", boot.Locale, boot.Brand)
	}
	if zh := get(previewPath, "zh-CN", true); zh.Code != http.StatusOK || !strings.Contains(zh.Body.String(), `<html lang="zh-CN"`) {
		t.Fatal("Chinese request must preserve the Chinese HTML language")
	}
	var embeddedPaths []string
	base := &url.URL{Path: previewPath}
	for _, match := range regexp.MustCompile(`<(?:link|script)\b[^>]*(?:src|href)="([^"]+)"`).FindAllStringSubmatch(body, -1) {
		reference, err := url.Parse(match[1])
		if err != nil || reference.IsAbs() || reference.Host != "" {
			t.Fatalf("nonlocal asset reference %q", match[1])
		}
		path := base.ResolveReference(reference).Path
		if strings.HasPrefix(path, previewPath+"assets/") {
			embeddedPaths = append(embeddedPaths, path)
		}
		if resp := get(path, "en", true); resp.Code != http.StatusOK || resp.Body.Len() == 0 {
			t.Errorf("embedded asset %s returned %d", path, resp.Code)
		}
	}
	if len(embeddedPaths) == 0 {
		t.Fatal("preview HTML does not reference its embedded assets")
	}
	for _, path := range []string{strings.TrimSuffix(previewPath, "/"), previewPath, embeddedPaths[0]} {
		if resp := get(path, "en", false); resp.Code != http.StatusForbidden {
			t.Errorf("preview path %s did not use the read guard: %d", path, resp.Code)
		}
	}
	if resp := get("/dashboard/dist/", "en", true); resp.Code != http.StatusNotFound {
		t.Error("preview bundle is accessible through the legacy static handler")
	}
	legacy := get("/dashboard/", "en", true)
	if legacy.Code != http.StatusOK || !strings.Contains(legacy.Body.String(), "window.__I18N__ =") || strings.Contains(legacy.Body.String(), "__I18N_CATALOGS__") {
		t.Error("legacy dashboard must retain its own index and locale bootstrap")
	}
}
